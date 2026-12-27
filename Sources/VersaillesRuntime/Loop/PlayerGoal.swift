import Foundation
import VersaillesCore

/// What a request about a player leaves it at, read on the player itself before the request is called done. A key sent is no proof: on some
/// pages Space scrolls, and an arrow moves the media by five seconds or by none.
struct PlayerGoal: Equatable, Sendable {
    enum End: Equatable, Sendable {
        case playing, stopped
        /// So many seconds into the media, plus what it played since.
        case at(Int)
    }

    enum Reading: Equatable, Sendable {
        case so, notSo
        /// The player does not say, or there is none.
        case untold
    }

    let end: End
    /// The button that was pressed for it: of two players, the one it is on.
    var place: Rect?
    /// Whether anything sounded when it was asked.
    var heard: Bool?
    private let since: ContinuousClock.Instant

    /// The button that `transcript`, a play or a pause and nothing else, was answered with. Nil for any other step.
    init?(_ transcript: Transcript, pressed action: Action, on snapshot: AccessibilitySnapshot?, at now: ContinuousClock.Instant) {
        guard case let .performElementAction(id, _) = action, let button = snapshot?.elements.first(where: { $0.id == id }), let frame = button.frame else { return nil }
        // Which of the two it is, the button says: "coloca o vídeo de novo" plays, and so does "volta".
        let isPause = VideosOnScreen.does(button, .pause)
        guard isPause || VideosOnScreen.does(button, .play), PlayerControls.playsOrPauses(transcript) || VideosOnScreen.request(in: transcript) != nil else { return nil }
        (end, place, since) = (isPause ? .stopped : .playing, frame, now)
    }

    /// What the words leave the player in front at, or the last of their parts does ("abre o vídeo … e pausa"). Nil when they name what is heard, which may
    /// be no player of the screen, and for a bare "pausa" with nothing `heard`: whoever took it chose what to stop.
    init?(_ transcript: Transcript, on snapshot: AccessibilitySnapshot?, heard: Bool?, at now: ContinuousClock.Instant) {
        guard let order = Self.order(in: transcript) else { return nil }
        (since, self.heard) = (now, heard)
        switch order.intent {
        case let .media(command) where command == .play || command == .pause:
            let grammar = FastPathEngine()
            guard !grammar.namesWhatIsHeard(transcript), grammar.namesWhatIsSeen(transcript) || command == .pause && heard == true else { return nil }
            end = command == .play ? .playing : .stopped
        case let .skip(seconds):
            // After another part, where the media was then is not known.
            guard order.isAll, let start = ScreenIntentResolver.mediaPosition(in: snapshot) else { return nil }
            end = .at(max(start + seconds, 0))
        case let .seekTo(seconds): end = .at(max(seconds, 0))
        default: return nil
        }
    }

    /// The order for a player in the words: all of them, or their last part.
    static func order(in transcript: Transcript) -> (intent: ScreenIntent, isAll: Bool)? {
        if let whole = intent(of: transcript.text, in: transcript) { return (whole, true) }
        return NextOrder.after(transcript.text, firstPart: { _ in true }).flatMap { intent(of: $0, in: transcript) }.map { ($0, false) }
    }

    /// What one part of a request asks of the screen, when it asks for nothing else.
    static func intent(of text: String, in transcript: Transcript) -> ScreenIntent? {
        // Alone, "pausa" stops the assistant; after something that was opened, or left to a model, it is of what plays.
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        if let verb = words.first, ["pausa", "pausar", "pause"].contains(verb), words.dropFirst().allSatisfy(onlyPoints.contains) { return .media(.pause) }
        var part = transcript
        part.text = text
        let read = FastPathEngine().evaluate(transcript: part, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        return read.stop || read.remainder != nil || read.clarification != nil || !read.actions.isEmpty ? nil : read.intent
    }

    private static let onlyPoints: Set<String> = ["ele", "ela", "it", "isso", "ai", "agora", "now", "logo", "por", "favor", "please"]

    func reading(on snapshot: AccessibilitySnapshot, at now: ContinuousClock.Instant) -> Reading {
        switch end {
        case .playing: play(on: snapshot).isEmpty ? (pause(on: snapshot).isEmpty ? .untold : .so) : (pause(on: snapshot).isEmpty ? .notSo : .untold)
        case .stopped: pause(on: snapshot).isEmpty ? (play(on: snapshot).isEmpty ? .untold : .so) : (pause(on: snapshot).count == 1 ? .notSo : .untold)
        case let .at(second):
            ScreenIntentResolver.mediaTime(in: snapshot).map { time in
                // Whether it played meanwhile is not known for one with no sound: both are right.
                let goal = min(second, time.total), slack = time.isToTheSecond ? Self.slack : max(Self.slack, time.total / 500)
                return time.current >= goal - slack && time.current <= goal + played(until: now) + slack ? .so : .notSo
            } ?? .untold
        }
    }

    /// The player's own control that does it.
    func action(on snapshot: AccessibilitySnapshot, at now: ContinuousClock.Instant) -> Action? {
        switch end {
        case .playing: play(on: snapshot).only.map { .performElementAction($0.id, name: "AXPress") }
        case .stopped: pause(on: snapshot).only.map { .performElementAction($0.id, name: "AXPress") }
        case let .at(second):
            if case let .actions(actions) = ScreenIntentResolver().resolve(.seekTo(seconds: second), on: snapshot) { actions.only } else { nil }
        }
    }

    var intent: ScreenIntent {
        switch end {
        case .playing: .media(.play)
        case .stopped: .media(.pause)
        case let .at(second): .seekTo(seconds: second)
        }
    }

    /// Its buttons tell it, and none was pressed where they are.
    var mayHideItsButtons: Bool { place == nil && [.playing, .stopped].contains(end) }

    /// What the sound tells of a player with its buttons away: it went with the request, or came.
    func isHeard(_ sound: Bool?) -> Bool { heard != nil && sound != nil && sound != heard && sound == (end == .playing) }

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
    /// A player writes the new state a moment after the press: only one that stays as it was, each time the screen settled, is held against it.
    static let looks = 4
    /// The longest a page that opened is given to start its video.
    static let startWait: Duration = .seconds(3)

    func message(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let pt = SpokenMessages.isPortuguese(preferredLanguages)
        return switch end {
        case .playing: PlaybackRequest.notPlayingMessage(opened: false, preferredLanguages: preferredLanguages)
        case .stopped: pt ? "Não consegui pausar: continua tocando." : "I couldn't pause it: it is still playing."
        case .at: pt ? "Não consegui levar o vídeo até esse ponto." : "I couldn't move the video to that point."
        }
    }
}

private extension Array {
    var only: Element? { count == 1 ? self[0] : nil }
}
