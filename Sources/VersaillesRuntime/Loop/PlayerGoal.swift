import Foundation
import VersaillesCore

/// What a request about a player leaves it at, read on the player itself before the request is called done. A key sent is no proof: on some
/// pages Space scrolls, and an arrow moves the media by five seconds or by none.
struct PlayerGoal: Sendable {
    enum End: Equatable, Sendable {
        case playing, stopped
        /// So many seconds into the media, plus what it played since.
        case at(Int)
        /// A time was asked for and where the media was is not known: short of so many seconds it is wrong, and nothing proves it right.
        case unseen(atLeast: Int)
        /// In full screen, or out of it: its button then offers the other way.
        case fullScreen(Bool)
    }

    enum Reading: Equatable, Sendable {
        case so, notSo
        /// The player does not say, or there is none.
        case untold
        /// What it says proves neither: nothing is pressed on it, and the person is told that it is not known.
        case unsure
    }

    let end: End
    /// A time forward or back: from where, by how much, and whether the bar it was read on may have been old.
    private var skip: (from: Int, seconds: Int, mayBeOld: Bool)?
    /// It stood stopped when the words were said: what went by since is no time that it played.
    private var stoodStopped = false
    /// The button was called that way before anything was done: its name alone proves nothing.
    private var wasCalledSo = false
    /// The player's own button was pressed for it, or its bar: once is all there is, for one more press could undo what is only late.
    private(set) var isPressed = false
    /// The button that was pressed for it: of two players, the one it is on.
    private(set) var place: Rect?
    /// Whether that button, or the one of the player in front, was down then. Some are called the same whether it plays or not.
    private var pressed: String?
    /// Whether anything sounded when it was asked.
    var heard: Bool?
    private let since: ContinuousClock.Instant

    /// Not `isNameProof`: only its time, or a sound that comes or goes, tells it.
    init(_ end: End, heard: Bool? = nil, isNameProof: Bool = true, at now: ContinuousClock.Instant) {
        (self.end, self.heard, wasCalledSo, since) = (end, heard, !isNameProof, now)
    }

    /// The button that `transcript`, a play, a pause or a full screen and nothing else, was answered with. Nil for any other step.
    init?(_ transcript: Transcript, pressed action: Action, on snapshot: AccessibilitySnapshot?, at now: ContinuousClock.Instant) {
        guard case let .performElementAction(id, _) = action, let button = snapshot?.elements.first(where: { $0.id == id }), let frame = button.frame else { return nil }
        // The words are read for it only on a button of full screen: the reading runs the whole grammar.
        if VideosOnScreen.does(button, .fullScreen) || VideosOnScreen.does(button, .leavingFullScreen),
           case let .fullScreen(enter)? = Self.order(in: transcript)?.intent, VideosOnScreen.does(button, enter ? .fullScreen : .leavingFullScreen) {
            (end, place, isPressed, since) = (.fullScreen(enter), frame, true, now)
            return
        }
        // Which of the two it is, the button says: "coloca o vídeo de novo" plays, and so does "volta".
        let isPause = VideosOnScreen.does(button, .pause)
        guard isPause || VideosOnScreen.does(button, .play), PlayerControls.playsOrPauses(transcript) || VideosOnScreen.request(in: transcript) != nil else { return nil }
        (end, place, pressed, isPressed, since) = (isPause ? .stopped : .playing, frame, Self.state(of: button), true, now)
    }

    /// What the words leave the player in front at, or the last of their parts does ("abre o vídeo … e pausa"). Nil when they name what is heard, which may
    /// be no player of the screen, and for a bare "pausa" with nothing `heard`: whoever took it chose what to stop.
    /// `order`: what `order(in:)` read in `transcript`, read once by whoever asks. `position`: where the media is, when the bar is known to be behind.
    init?(_ transcript: Transcript, order: (intent: ScreenIntent, isAll: Bool)?, on snapshot: AccessibilitySnapshot?, heard: Bool?, position: Int? = nil,
          at now: ContinuousClock.Instant) {
        guard let order else { return nil }
        (since, self.heard) = (now, heard)
        switch order.intent {
        case let .media(command) where command == .play || command == .pause:
            let grammar = FastPathEngine()
            guard !grammar.namesWhatIsHeard(transcript), Self.onlyHeard.isDisjoint(with: Self.words(transcript.text)),
                  grammar.namesWhatIsSeen(transcript) || command == .pause && heard == true else { return nil }
            end = command == .play ? .playing : .stopped
        case let .skip(seconds):
            // After another part, where the media was then is not known, nor is it with a player that does not say.
            if order.isAll, let start = position ?? ScreenIntentResolver.mediaPosition(in: snapshot) {
                end = .at(max(start + seconds, 0))
                skip = (start, seconds, position == nil && ScreenIntentResolver.progressBarMayBeOld(on: snapshot))
            } else {
                // With nothing that looks like a player, the words may be of something else.
                guard !order.isAll || snapshot.flatMap(PlayerControls.player(in:)) != nil else { return nil }
                end = .unseen(atLeast: max(seconds, 0))
            }
        case let .seekTo(seconds): end = .at(max(seconds, 0))
        case let .fullScreen(enter):
            // With no button of a player in sight, it may be the window that is meant.
            guard snapshot?.elements.contains(where: { VideosOnScreen.does($0, .fullScreen) || VideosOnScreen.does($0, .leavingFullScreen) }) == true else { return nil }
            end = .fullScreen(enter)
        default: return nil
        }
        guard let snapshot else { return }
        pressed = (pause(on: snapshot) + play(on: snapshot)).only.flatMap(Self.state)
        wasCalledSo = [.playing, .stopped].contains(end) && reading(on: snapshot, at: now) == .so
        // One that stands stopped stays where its bar says.
        stoodStopped = heard != true && isShownStopped(on: snapshot)
        if stoodStopped { skip?.mayBeOld = false }
    }

    /// The player's own control is pressed for it: `button`, or its bar when there is none, with this sound just before.
    mutating func press(_ button: ScreenElement?, heard: Bool?) {
        isPressed = true
        guard let button else { return }
        (place, pressed, self.heard) = (button.frame, Self.state(of: button), heard)
    }

    /// A press of the model on that button is the one press there is.
    mutating func count(_ steps: [RepeatedStepGuard.Worked], on snapshot: AccessibilitySnapshot?) {
        guard !isPressed, end == .playing || end == .stopped else { return }
        for step in steps where PlaybackRequest.isAClick(step.action) {
            if let role = step.scene.targetRole, let name = step.scene.targetName, let frame = step.scene.targetFrame, let app = snapshot?.app {
                let target = ScreenElement(id: ElementID(rawValue: "pressed"), role: role, rawRole: "", label: name, frame: frame, isEnabled: true, app: app)
                if VideosOnScreen.does(target, .play) || VideosOnScreen.does(target, .pause) { (place, isPressed) = (frame, true) }
            } else if case let .click(.point(point), _, _) = step.action, let snapshot,
                      let button = (play(on: snapshot) + pause(on: snapshot)).first(where: { $0.frame?.contains(point) == true }) {
                (place, isPressed) = (button.frame, true)
            }
        }
    }

    /// The order for a player in the words: all of them, or their last part.
    static func order(in transcript: Transcript) -> (intent: ScreenIntent, isAll: Bool)? {
        if let whole = intent(of: transcript.text, in: transcript) { return (whole, true) }
        return NextOrder.after(transcript.text, firstPart: { writing.isDisjoint(with: words($0)) }).flatMap { intent(of: $0, in: transcript) }.map { ($0, false) }
    }

    /// What one part of a request asks of the screen, when it asks for nothing else.
    static func intent(of text: String, in transcript: Transcript) -> ScreenIntent? {
        // Alone, "pausa" stops the assistant; after something that was opened, or left to a model, it is of what plays.
        let words = words(text)
        if let verb = words.first, ["pausa", "pausar", "pause"].contains(verb), words.dropFirst().allSatisfy(onlyPoints.contains) { return .media(.pause) }
        var part = transcript
        part.text = text
        let read = FastPathEngine().evaluate(transcript: part, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        return read.stop || read.remainder != nil || read.clarification != nil || !read.actions.isEmpty ? nil : read.intent
    }

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    /// After any of these, what sounds like an order may be the end of what is to be written: "manda mensagem dizendo que já volto e vai pro minuto 5".
    private static let writing: Set<String> = [
        "dizendo", "falando", "avisando", "perguntando", "manda", "mande", "envia", "envie", "escreve", "escreva", "digita", "digite", "responde", "responda",
        "comenta", "comente", "anota", "anote", "diz", "diga", "avisa", "avise", "saying", "telling", "asking", "send", "write", "type", "reply", "comment", "say",
        "tell", "text", "note",
    ]
    /// Media with nothing to see, which the player of the page may not be.
    private static let onlyHeard: Set<String> = ["podcast", "audio", "faixa", "track"]
    private static let onlyPoints: Set<String> = ["ele", "ela", "it", "isso", "ai", "agora", "now", "logo", "por", "favor", "please"]

    func reading(on snapshot: AccessibilitySnapshot, at now: ContinuousClock.Instant) -> Reading {
        switch end {
        case .playing: play(on: snapshot).isEmpty ? (pause(on: snapshot).isEmpty ? .untold : wasCalledSo ? .unsure : .so) : (pause(on: snapshot).isEmpty ? .notSo : .untold)
        case .stopped: pause(on: snapshot).isEmpty ? (play(on: snapshot).isEmpty ? .untold : wasCalledSo ? .unsure : .so) : (pause(on: snapshot).count == 1 ? .notSo : .untold)
        case let .at(second): place(second, on: snapshot, at: now)
        case let .unseen(second):
            ScreenIntentResolver.mediaTime(in: snapshot).map { $0.current < min(second, $0.total) - Self.slack } == true ? .notSo : .unsure
        case let .fullScreen(enter):
            // Its controls may be away in full screen: only the same way offered again says that nothing changed.
            snapshot.elements.contains { VideosOnScreen.does($0, enter ? .leavingFullScreen : .fullScreen) } ? .so
                : snapshot.elements.contains { VideosOnScreen.does($0, enter ? .fullScreen : .leavingFullScreen) } ? .notSo : .untold
        }
    }

    private func isShownStopped(on snapshot: AccessibilitySnapshot) -> Bool { pause(on: snapshot).isEmpty && !play(on: snapshot).isEmpty }

    private func place(_ second: Int, on snapshot: AccessibilitySnapshot, at now: ContinuousClock.Instant) -> Reading {
        guard let time = ScreenIntentResolver.mediaTime(in: snapshot) else { return .untold }
        if wentOnlyByItself(time, on: snapshot, at: now) { return .notSo }
        // Stopped then and stopped now, the time asked for is the one. Otherwise whether it played meanwhile is not known
        // for one with no sound: both are right.
        let goal = min(second, time.total), latest = goal + (stoodStopped && isShownStopped(on: snapshot) ? 0 : played(until: now)), slack = time.isToTheSecond ? Self.slack : max(Self.slack, time.total / 500)
        func isWithin(_ slack: Int) -> Bool { time.current >= goal - slack && time.current <= latest + slack }
        if isWithin(slack) { return .so }
        if !time.isToTheSecond, isWithin(Self.roundedAway) { return .unsure }
        // It moved, and not from where its bar said: how far it went is not known.
        guard let skip, skip.mayBeOld else { return .notSo }
        // Its own bar was brought up to date for the click, and checked after it.
        return isPressed ? .so : .unsure
    }

    /// Nothing moved it: it is where it was, or no further than what it played since.
    private func wentOnlyByItself(_ time: (current: Int, total: Int, isToTheSecond: Bool), on snapshot: AccessibilitySnapshot, at now: ContinuousClock.Instant) -> Bool {
        guard let skip, time.isToTheSecond, abs(skip.seconds) > Self.slack, time.current < time.total else { return false }
        let went = time.current - skip.from
        return went == 0 || !pause(on: snapshot).isEmpty && abs(went - played(until: now)) <= 1
    }

    /// The player's own control that does it.
    func action(on snapshot: AccessibilitySnapshot, at now: ContinuousClock.Instant) -> Action? {
        switch end {
        case .playing: play(on: snapshot).only.map { .performElementAction($0.id, name: "AXPress") }
        case .stopped: pause(on: snapshot).only.map { .performElementAction($0.id, name: "AXPress") }
        // Where to is not known: nothing of the player is pressed for it.
        case .unseen, .fullScreen: nil
        case .at:
            if case let .actions(actions) = ScreenIntentResolver().resolve(intent(on: snapshot, at: now), on: snapshot) { actions.only } else { nil }
        }
    }

    /// Its button, for a play or a pause.
    func button(on snapshot: AccessibilitySnapshot) -> ScreenElement? {
        switch end {
        case .playing: play(on: snapshot).only
        case .stopped: pause(on: snapshot).only
        case .at, .unseen, .fullScreen: nil
        }
    }

    func intent(on snapshot: AccessibilitySnapshot, at now: ContinuousClock.Instant) -> ScreenIntent {
        switch end {
        case .playing: .media(.play)
        case .stopped: .media(.pause)
        case let .at(second):
            // Counted from where it is by then, on a bar that is brought up to date first.
            if let skip, let time = ScreenIntentResolver.mediaTime(in: snapshot), wentOnlyByItself(time, on: snapshot, at: now) {
                .skip(seconds: skip.seconds)
            } else { .seekTo(seconds: second) }
        case let .unseen(second): .seekTo(seconds: second)
        case let .fullScreen(enter): .fullScreen(enter: enter)
        }
    }

    /// Its buttons tell it, and none was pressed where they are.
    var mayHideItsButtons: Bool { place == nil && [.playing, .stopped].contains(end) }

    /// The button is called what it was, and it went down or up since.
    func isSwitched(on snapshot: AccessibilitySnapshot) -> Bool {
        guard let pressed, end == .playing || end == .stopped, let now = (pause(on: snapshot) + play(on: snapshot)).only.flatMap(Self.state) else { return false }
        return now != pressed
    }

    private static func state(of button: ScreenElement) -> String? { button.role == .checkbox ? button.value : nil }

    /// What the time of the media says when no button does: whether it goes on, nil when no time could be read for long enough. Without it nothing is
    /// known: the name of a button may be the same for good, browsers keep their sound open for some seconds after a pause, and another sound tells
    /// nothing of this player. `isKept`: the bar is known to go on with the media, and one that stands still stopped with it.
    func verdict(goesOn: Bool?, isKept: Bool) -> Reading {
        guard let goesOn, end == .playing || goesOn || isKept else { return .unsure }
        return goesOn == (end == .playing) ? .so : .notSo
    }

    /// Whether the sound went with the request, or came. One that was there for something else proves nothing.
    func isHeard(_ sound: Bool?) -> Bool {
        guard let heard, let sound, end == .playing || end == .stopped else { return false }
        return sound != heard && sound == (end == .playing)
    }

    /// The media stands stopped after its start: it played, and somebody stopped it.
    static func wasStoppedOnTheWay(on snapshot: AccessibilitySnapshot) -> Bool {
        ScreenIntentResolver.playButton(on: snapshot) != nil && ScreenIntentResolver.mediaPosition(in: snapshot).map { $0 > 0 } == true
    }

    private func play(on snapshot: AccessibilitySnapshot) -> [ScreenElement] { buttons(.play, on: snapshot) }
    private func pause(on snapshot: AccessibilitySnapshot) -> [ScreenElement] { buttons(.pause, on: snapshot) }

    private func buttons(_ control: VideosOnScreen.Control, on snapshot: AccessibilitySnapshot) -> [ScreenElement] {
        let player = place == nil ? PlayerControls.player(in: snapshot)?.frame : nil
        return snapshot.elements.filter { element in
            guard element.subrole != ScreenElement.floatingPlayerSubrole, VideosOnScreen.does(element, control), let center = element.frame?.center else { return false }
            return place?.contains(center) ?? PlayerControls.isOnThePlayer(element, player)
        }
    }

    private func played(until now: ContinuousClock.Instant) -> Int { max(Int(since.duration(to: now) / .seconds(1)), 0) }

    private static let slack = 3
    /// The times beside the bar, in words with no seconds, leave out up to a minute each.
    private static let roundedAway = 120
    /// How long a time has to stand still to be stopped: it is written in whole seconds.
    static let longEnough: Duration = .milliseconds(1_200)
    /// A player may take seconds to do as asked, and a second press would undo the first: only one that is as it was after this long is held against it.
    static let patience: Duration = .seconds(4)
    /// The most it is looked at, however soon each reading comes.
    static let looks = 40
    /// The longest a page that opened is given to start its video.
    static let startWait: Duration = .seconds(3)

    func message(isKnown: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = SpokenMessages.isPortuguese(preferredLanguages)
        guard isKnown else {
            return switch end {
            case .playing: pt ? "Não consegui confirmar se está tocando." : "I couldn't confirm that it is playing."
            case .stopped: pt ? "Não consegui confirmar se pausou." : "I couldn't confirm that it paused."
            case .at, .unseen: pt ? "Não consegui confirmar se o vídeo chegou a esse ponto." : "I couldn't confirm that the video got to that point."
            case .fullScreen: pt ? "Não consegui confirmar se a tela cheia mudou." : "I couldn't confirm that full screen changed."
            }
        }
        return switch end {
        case .playing: PlaybackRequest.notPlayingMessage(opened: false, preferredLanguages: preferredLanguages)
        case .stopped: pt ? "Não consegui pausar: continua tocando." : "I couldn't pause it: it is still playing."
        case .at, .unseen: pt ? "Não consegui levar o vídeo até esse ponto." : "I couldn't move the video to that point."
        case let .fullScreen(enter):
            enter ? (pt ? "Não consegui colocar o vídeo em tela cheia." : "I couldn't make the video full screen.")
                : (pt ? "Não consegui sair da tela cheia." : "I couldn't leave full screen.")
        }
    }
}

private extension Array {
    var only: Element? { count == 1 ? self[0] : nil }
}
