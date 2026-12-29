import Foundation
import VersaillesCore

/// How a `ScreenIntent` closes on the screen in front, without asking a model.
public enum ScreenIntentResolution: Hashable, Sendable {
    /// Ordinary steps, run by the executor behind the safety gate like any FastPath step.
    case actions([Action])
    /// Press the first enabled item of the front app's menu bar whose title is one of `titles` (in the system's
    /// language); when no such item is found, run `fallback` instead.
    case menu(titles: [String], fallback: [Action])
    /// The screen already shows the asked state (asked to pause, and the player offers Play): nothing to do.
    case alreadyDone
    /// The player says its media has no captions ("Legendas indisponíveis"): the person is told, and nothing is pressed.
    case noCaptions
    /// More than one control fits as well as the other, or none fits where guessing would be wrong (a seek with no
    /// progress slider): the decision model chooses. `candidates` are the controls that fit, in snapshot order.
    case needsDecision(candidates: [ElementID])
    /// The screen does not settle it and a choice among its controls would not either: the planner looks and acts.
    case needsPlanner
    /// Not a one-shot screen command (continuous scrolling has its own runner).
    case notScreenResolvable
}

/// What pressing a menu item by title came to.
public enum MenuCommandOutcome: String, Hashable, Sendable {
    /// The item was found enabled and pressed.
    case pressed
    /// The press was sent and the app's answer does not prove it was refused: it may have happened, so it is never
    /// followed by a fallback key that could undo it.
    case unconfirmed
    /// Nothing was pressed: no such item, the item is disabled, no menu bar, no permission or no time left.
    case notPressed
}

/// Why a window did not go to the place it was asked for, when the system can tell.
public enum WindowPlacementFailure: String, Hashable, Sendable {
    /// The window or the system refused: it will not move, be resized, or take the size asked.
    case refused
    /// The time ran out before the window got there, and it never refused.
    case timedOut
    /// The person took the window in the hand meanwhile: nothing more was done to it, and nothing is said of it.
    case taken
}

/// Presses an item of an app's menu bar by its title, in the system's language (`AXMenuCommand` on the Mac).
public protocol MenuCommandPressing: Sendable {
    /// Presses the first enabled direct item of the app's top menus (never the Apple menu) whose title is one of
    /// `titles`, compared without case, accents or a trailing ellipsis. Returns within `timeout`.
    /// Throws `ScreenOutOfReach`, with nothing pressed, when the screen cannot be reached now.
    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async throws -> MenuCommandOutcome

    /// The same, for an item of a submenu: the first of the top menus' items, from the last menu to the first, whose title is
    /// one of `submenus`.
    func pressMenuItem(
        titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
    ) async throws -> MenuCommandOutcome

    /// Whether an enabled direct item of the app's top menus has a title that begins with one of `beginnings` ("Desfazer Apagar Lembrete").
    /// Presses nothing.
    func offersMenuItem(beginningWithAnyOf beginnings: [String], in app: AppRef, timeout: Duration) async -> Bool

    /// Moves the window in front of `app` to `place` by itself, with no menu. Whether it is there at the end; when it is not, it is as it was before.
    /// Nil when it was left alone on its way, because the person took it or said to stop. No key and no button is pressed, so a question of the system
    /// elsewhere on the screen is no reason not to; its own window never moves, and none does while a password is asked for.
    func moveWindow(of app: AppRef, to place: WindowPlace) async -> Bool?

    /// Asked before the window in front of `app` is placed. False with a question of the system about a password or a permission in front: it is for
    /// the person alone, and no menu is pressed behind it. What an earlier placement of that window still had to look at ends here.
    func mayPlaceWindow(of app: AppRef) async -> Bool

    /// The item for `place` was pressed in `app`. Comes back at once: where the window stops is looked at behind (`WindowPlace.check`), and
    /// the next request does not wait for it.
    func watchWindow(of app: AppRef, goingTo place: WindowPlace) async

    /// Whether the window in front of `app` stopped at `place`, once it rests. Nil when nobody can tell, or somebody else moved it meanwhile.
    func windowRests(at place: WindowPlace, of app: AppRef) async -> Bool?

    /// An application that has just opened may still show its window, or put it back where it was the last time. Its window is looked at for some
    /// seconds behind the request, and put in `place` again, once, unless the person touched anything. `isThere`: whether it was placed already.
    /// False for one that was open before: its window is only looked at for a moment, and goes by the item of the menu if it did not stay.
    func keepWindow(of app: AppRef, at place: WindowPlace, isThere: Bool) async -> Bool

    /// The person said to stop, or asked for something else of a window: no window is looked at any more (`watchWindow`), and none is moved behind that.
    func forgetWindows() async

    /// Whether that ends as the item of the menu does for `app`, so that it comes first: it is the faster of the two.
    func movesWindowsFirst(of app: AppRef) async -> Bool

    /// Whether `app` has a window of its own now: nil when the platform cannot tell, false for one running with none (a program in the tray,
    /// a Mac app closed to the Dock). One with no window gets one before a place is tried (`ActionExecutor`), and the router leaves the place
    /// for the loop instead of pressing a menu that has no window to act on.
    func hasWindow(of app: AppRef) async -> Bool?
    /// Why the last window placement failed, when the system can tell. Nil when it went, when nobody knows, and `.taken` when the person
    /// took the window in the hand: that is not a failure to tell of (`WindowPlace.place`).
    func lastPlacementFailure() async -> WindowPlacementFailure?
}

extension MenuCommandPressing {
    public func pressMenuItem(
        titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
    ) async -> MenuCommandOutcome { .notPressed }

    public func offersMenuItem(beginningWithAnyOf beginnings: [String], in app: AppRef, timeout: Duration) async -> Bool { false }

    public func moveWindow(of app: AppRef, to place: WindowPlace) async -> Bool? { false }

    public func mayPlaceWindow(of app: AppRef) async -> Bool { true }

    public func watchWindow(of app: AppRef, goingTo place: WindowPlace) async {}

    public func windowRests(at place: WindowPlace, of app: AppRef) async -> Bool? { nil }

    public func keepWindow(of app: AppRef, at place: WindowPlace, isThere: Bool) async -> Bool { false }

    public func forgetWindows() async {}

    public func movesWindowsFirst(of app: AppRef) async -> Bool { false }

    public func hasWindow(of app: AppRef) async -> Bool? { nil }

    public func lastPlacementFailure() async -> WindowPlacementFailure? { nil }
}

/// Resolves a screen command ("tela cheia", "pausa o vídeo", "pula pra metade") on an accessibility snapshot.
///
/// Pure: no accessibility call, no clock. Generic mechanisms only, never a site or an app by name:
/// 1. the player's own button, by its accessible name in Portuguese or English ("Tela cheia (f)", "Pause");
/// 2. the front app's menu item, by title ("Entrar em Tela Cheia" / "Enter Full Screen"), pressed by the caller;
/// 3. a fallback key: Control-Command-F, Escape, or the system's play/pause media key.
///
/// A seek clicks the progress slider at the asked fraction of its width: the only slider named like a progress
/// bar, or else the clearly widest horizontal one. Two that fit alike go to the decision model: never a guess.
public struct ScreenIntentResolver: Sendable {
    let system: HostSystem

    public init(on system: HostSystem = .current) {
        self.system = system
    }

    /// `namesWhatIsHeard`: the request said "música" or "som", so what sounds is meant, not what is on screen.
    /// `audioPlaying`: whether another process is sending sound out right now; nil when that cannot be known.
    /// `namesTheMedia`: "next" or "previous" came with "vídeo", "música"…, not alone.
    /// `mediaPosition`: where a time forward or back starts from, when the bar on `snapshot` is late (`RecentRequest`).
    public func resolve(
        _ intent: ScreenIntent, on snapshot: AccessibilitySnapshot?, audioPlaying: Bool? = nil,
        namesWhatIsHeard: Bool = false, namesWhatIsSeen: Bool = false, namesTheMedia: Bool = false, mediaPosition: Int? = nil
    ) -> ScreenIntentResolution {
        var elements = snapshot?.elements ?? []
        // The floating window of a video whose tab is not in front: only "pause" looks at it, and presses its button.
        let floating = elements.filter { $0.subrole == ScreenElement.floatingPlayerSubrole }
        elements.removeAll { $0.subrole == ScreenElement.floatingPlayerSubrole }
        // "O vídeo" is the one of the page in front while it plays, whatever else is heard or floats over it.
        if intent == .media(.pause), namesWhatIsSeen, let button = Self.pauseButton(ofThePlayerAmong: elements) {
            return .actions([Self.press(button)])
        }
        if intent == .media(.pause), !(namesWhatIsHeard && audioPlaying == true),
           let button = Self.buttons(in: floating, named: ScreenControlVocabulary.pause).first {
            return .actions([Self.press(button)])
        }
        switch intent {
        case let .fullScreen(enter):
            return fullScreen(enter: enter, elements: elements, on: snapshot)
        case let .captions(on):
            return captions(on: on, elements: elements)
        case let .media(command):
            // A Pause button on screen may belong to a muted video of a feed: the key reaches what is sounding.
            if command == .pause, namesWhatIsHeard, audioPlaying == true { return .actions([Self.mediaKey]) }
            if command == .next || command == .previous {
                return track(forward: command == .next, elements: elements, audioPlaying: audioPlaying,
                             namesWhatIsHeard: namesWhatIsHeard, namesTheMedia: namesTheMedia, unread: snapshot == nil)
            }
            return media(command, elements: elements, audioPlaying: audioPlaying)
        case let .seek(fraction):
            return seek(fraction: fraction, elements: elements)
        case let .seekTo(seconds):
            return seek(toSecond: seconds, elements: elements)
        case let .skip(seconds):
            return skip(seconds: seconds, from: mediaPosition, elements: elements)
        case .volume, .mute:
            return .actions(Self.systemKeys(for: intent, audioPlaying: audioPlaying))
        case .leaveMedia:
            var actions = [Self.escape]
            let back = Self.buttons(in: elements, named: ScreenControlVocabulary.back)
            if back.count == 1 { actions.append(Self.press(back[0])) }
            return .actions(actions)
        case .scrollContinuously:
            return .notScreenResolvable
        case let .tab(target):
            return selectTab(target, on: snapshot)
        case let .closeTab(name):
            return closeTab(named: name, on: snapshot)
        case let .close(asked):
            guard let snapshot, case let .actions(actions, _)? = NamedCloseFinder.find(asked, on: snapshot) else { return .needsPlanner }
            return .actions(actions)
        case .item:
            // Which item is in the request and in where the person points (`TurnRouterEngine.itemDecision`).
            return .needsPlanner
        }
    }

    /// The system keys that do `intent` whatever is on screen (`ScreenIntent.needsNoScreen`); empty when what was
    /// asked is already so. The play/pause key toggles: a pause presses it only unless nothing is known to play.
    public static func systemKeys(for intent: ScreenIntent, audioPlaying: Bool?) -> [Action] {
        switch intent {
        case let .volume(steps): Array(repeating: steps > 0 ? volumeUpKey : volumeDownKey, count: abs(steps))
        case .mute: [muteKey]
        case .media(.next): [nextKey]
        case .media(.previous): [previousKey]
        case .media(.pause): audioPlaying == false ? [] : [mediaKey]
        case .media, .fullScreen, .captions, .seek, .seekTo, .skip, .scrollContinuously, .leaveMedia, .tab, .closeTab, .close, .item: []
        }
    }

    /// The click that puts a horizontal slider at `fraction` of the way its thumb goes, on its vertical centre, kept one point
    /// inside its ends. A thumb read among `elements` stops with its middle half its width short of each end, as in a Safari
    /// player, where the whole width would fall short by a second on a two-minute video. Nil without a frame or with a fraction
    /// that is not a number.
    public static func seekClick(on element: ScreenElement, fraction: Double, among elements: [ScreenElement] = []) -> Action? {
        guard fraction.isFinite, let frame = element.frame, frame.size.width > 2 else { return nil }
        let clamped = min(max(fraction, 0), 1)
        let thumb = elements.first { $0.parent == element.id && $0.rawRole == "AXValueIndicator" }?.frame
        let end = thumb.map { min($0.size.width, frame.size.width / 4) / 2 } ?? 0
        let x = min(max(frame.minX + end + clamped * (frame.size.width - 2 * end), frame.minX + 1), frame.maxX - 1)
        let y = frame.minY + frame.size.height / 2
        return .click(target: .point(Point(x: x, y: y)), button: .left, count: 1)
    }

    /// The bar `element` is drawn as a part of, when the place clicked is on that bar; else `element`. A click there is a click on the bar, and
    /// the hit test answers with the bar, so a part held as the target would read as covered by it. A part is inside the bar (its thumb) or, in a
    /// Safari player, a nameless box beside it in the same holder, within its frame (the track drawn under it). Whether something really is over
    /// the bar is still the live hit test's to say.
    public static func bar(holding element: ScreenElement, at point: Point, among elements: [ScreenElement]) -> ScreenElement {
        let drawn: Set<ElementRole> = [.image, .staticText, .group, .other]
        var (part, seen) = (element, Set<ElementID>())
        while drawn.contains(part.role), seen.insert(part.id).inserted, let parent = part.parent, let holder = elements.first(where: { $0.id == parent }) {
            if holder.role == .slider { return holder.frame?.contains(point) == true ? holder : element }
            part = holder
        }
        guard drawn.contains(element.role), element.role != .staticText, names(of: element).isEmpty, let box = element.frame, let holder = element.parent
        else { return element }
        return elements.first { bar in
            guard bar.role == .slider, bar.parent == holder, let frame = bar.frame, frame.contains(point) else { return false }
            return box.minX >= frame.minX - barOverhang && box.maxX <= frame.maxX + barOverhang
                && box.minY >= frame.minY - barOverhang && box.maxY <= frame.maxY + barOverhang
        } ?? element
    }

    /// How far past its bar a part is drawn, in points: the thumb at an end of it.
    private static let barOverhang: Double = 4

    /// A control or menu title as the resolver compares it: lower case, no accents, no trailing shortcut hint
    /// ("Pausar (k)") or ellipsis, single spaces.
    public static func normalizedName(_ text: String) -> String {
        ScreenControlVocabulary.normalize(text)
    }

    /// Menu titles tried for full screen, as macOS and common apps write them in Portuguese and English.
    public static func fullScreenMenuTitles(enter: Bool) -> [String] {
        enter ? ["Enter Full Screen", "Entrar em Tela Cheia", "Usar Tela Cheia"]
            : ["Exit Full Screen", "Sair da Tela Cheia", "Sair do Modo Tela Cheia"]
    }

    // MARK: - Intents

    private func fullScreen(enter: Bool, elements: [ScreenElement], on snapshot: AccessibilitySnapshot?) -> ScreenIntentResolution {
        let wanted = Self.buttons(in: elements, named: enter ? ScreenControlVocabulary.enterFullScreen : ScreenControlVocabulary.exitFullScreen)
        if wanted.count == 1 { return .actions([Self.press(wanted[0])]) }
        if wanted.count > 1 {
            // Of more than one player, the one that is looked at.
            if let button = snapshot.flatMap({ VideosOnScreen($0).inFront(of: wanted) }) { return .actions([Self.press(button)]) }
            return .needsDecision(candidates: wanted.map(\.id))
        }
        // The player offers only the way out: the video is already full screen.
        if enter, !Self.buttons(in: elements, named: ScreenControlVocabulary.exitFullScreen).isEmpty { return .alreadyDone }
        let fallback: Action = enter ? Self.fullScreenKey(on: system) : Self.escape
        return .menu(titles: Self.fullScreenMenuTitles(enter: enter), fallback: [fallback])
    }

    /// The captions button of a player on screen; without one, whoever reads the screen decides. Whether the captions show is
    /// read from what the button offers or from its own state; when neither says, it is pressed.
    private func captions(on: Bool, elements: [ScreenElement]) -> ScreenIntentResolution {
        guard Self.showsAPlayer(elements) else { return .notScreenResolvable }
        let buttons = elements.compactMap { element -> (element: ScreenElement, isOn: Bool?)? in
            guard element.role == .button || element.role == .checkbox, element.isEnabled else { return nil }
            let named = [element.label, element.title].compactMap { $0 }.filter { !$0.isEmpty }
            let names = named.isEmpty ? [element.help].compactMap { $0 } : named
            guard let name = names.lazy.compactMap({ ScreenControlVocabulary.captionsButton(ScreenControlVocabulary.nameWithoutKey($0)) }).first
            else { return nil }
            return (element, name.isOn ?? Self.isPressed(element))
        }
        guard let first = buttons.first else {
            // Often a disabled button: its name is all it is read for. Outside of the player, it speaks of another video.
            let player = PlayerControls.player(among: elements)?.frame
            let saysNone = elements.contains { element in
                (element.role == .button || element.role == .checkbox) && PlayerControls.isOnThePlayer(element, player)
                    && [element.label, element.title, element.help].compactMap { $0 }
                        .contains { ScreenControlVocabulary.saysNoCaptions(ScreenControlVocabulary.nameWithoutKey($0)) }
            }
            return saysNone ? .noCaptions : .notScreenResolvable
        }
        guard buttons.count == 1 else { return .needsDecision(candidates: buttons.map(\.element.id)) }
        return first.isOn == on ? .alreadyDone : .actions([Self.press(first.element)])
    }

    /// What a button that stays down says of itself; nil for one that says nothing.
    private static func isPressed(_ element: ScreenElement) -> Bool? {
        switch element.value?.lowercased() {
        case "1", "true": true
        case "0", "false": false
        default: element.isSelected ? true : nil
        }
    }

    /// Whether something is playing that a bare "pausa" may pause: the screen offers Pause, a tab other than
    /// the one in front says it is sounding, or the system says some app is sending sound out.
    public static func somethingIsPlaying(on snapshot: AccessibilitySnapshot?, audioPlaying: Bool?) -> Bool {
        let elements = snapshot?.elements ?? []
        return audioPlaying == true || !buttons(in: elements, named: ScreenControlVocabulary.pause).isEmpty
            || anotherTabIsSounding(elements)
    }

    /// Whether what is on `snapshot` is a player that is stopped: it offers Play and nothing there offers Pause. With neither, what the system
    /// says of the sound tells, unless a player is there with its controls hidden.
    static func isStopped(on snapshot: AccessibilitySnapshot?, audioPlaying: Bool?) -> Bool {
        let elements = (snapshot?.elements ?? []).filter { $0.subrole != ScreenElement.floatingPlayerSubrole }
        guard buttons(in: elements, named: ScreenControlVocabulary.pause).isEmpty else { return false }
        if !buttons(in: elements, named: ScreenControlVocabulary.play).filter(isOnScreen).isEmpty { return true }
        return audioPlaying == false && PlayerControls.player(among: elements) == nil
    }

    /// The play button of the player on `snapshot`, when it is stopped: the only one there, or the only one drawn on the player.
    static func playButton(on snapshot: AccessibilitySnapshot?) -> ScreenElement? {
        guard let snapshot, isStopped(on: snapshot, audioPlaying: nil) else { return nil }
        let all = buttons(in: snapshot.elements, named: ScreenControlVocabulary.play)
            .filter { $0.subrole != ScreenElement.floatingPlayerSubrole && isOnScreen($0) }
        let its = all.count > 1 ? all.filter { PlayerControls.isOnThePlayer($0, PlayerControls.player(in: snapshot)?.frame) } : all
        return its.count == 1 ? its[0] : nil
    }

    /// The pause button of the player of the page: the only one drawn on it.
    static func pauseButton(ofThePlayerAmong elements: [ScreenElement]) -> ScreenElement? {
        guard let player = PlayerControls.player(among: elements)?.frame else { return nil }
        let its = buttons(in: elements, named: ScreenControlVocabulary.pause).filter {
            $0.subrole != ScreenElement.floatingPlayerSubrole && isOnScreen($0) && PlayerControls.isOnThePlayer($0, player)
        }
        return its.count == 1 ? its[0] : nil
    }

    /// Whether something else than the page in front may be what the media key reaches: a tab behind that sounds, or the floating player.
    static func anotherMayTakeTheKey(on snapshot: AccessibilitySnapshot) -> Bool {
        anotherTabIsSounding(snapshot.elements) || !buttons(
            in: snapshot.elements.filter { $0.subrole == ScreenElement.floatingPlayerSubrole }, named: ScreenControlVocabulary.pause).isEmpty
    }

    /// What `transcript`, which the grammar reads as `intent`, is on the screen in front: "coloca a música de novo", with the player stopped,
    /// is to play on and not to go back.
    static func asked(_ intent: ScreenIntent, by transcript: Transcript, on snapshot: AccessibilitySnapshot?, audioPlaying: Bool?) -> ScreenIntent {
        // "Volta a música", with none playing.
        if intent == .media(.previous), FastPathEngine().bringsTheMusicBack(transcript), audioPlaying == false || isStopped(on: snapshot, audioPlaying: audioPlaying) { return .media(.play) }
        guard case .seek = intent, FastPathEngine().whenStopped(transcript) == .playsOn, isStopped(on: snapshot, audioPlaying: audioPlaying) else { return intent }
        return .media(.play)
    }

    /// Which player: what is sounding wins over what is muted or plays by itself in a feed. When the one on
    /// screen is muted, or a tab behind is the one sounding, the system's media key goes to the active media
    /// session. The key toggles, so it is only pressed with a sign that something is playing (or, with no
    /// player on screen at all, when that cannot be known).
    private func media(
        _ command: ScreenIntent.MediaCommand, elements: [ScreenElement], audioPlaying: Bool?
    ) -> ScreenIntentResolution {
        let pause = Self.buttons(in: elements, named: ScreenControlVocabulary.pause)
        let play = Self.buttons(in: elements, named: ScreenControlVocabulary.play)
        func pressOne(_ buttons: [ScreenElement]) -> ScreenIntentResolution? {
            if buttons.count == 1 { return .actions([Self.press(buttons[0])]) }
            if buttons.count > 1 { return .needsDecision(candidates: buttons.map(\.id)) }
            return nil
        }
        let tabBehind = Self.anotherTabIsSounding(elements)
        let muted = !Self.buttons(in: elements, named: ScreenControlVocabulary.unmute).isEmpty
        switch command {
        case .pause:
            // The one on screen is not what is heard: a tab behind, a muted video, two that offer Pause, or one that is not of the player,
            // which hides its own.
            let player = PlayerControls.player(among: elements)?.frame
            if tabBehind || (audioPlaying == true && (muted || pause.count > 1 || pause.contains { !PlayerControls.isOnThePlayer($0, player) })) {
                return .actions([Self.mediaKey])
            }
            if let resolved = pressOne(pause) { return resolved }
            if !play.isEmpty || audioPlaying == false { return .alreadyDone }
        case .play:
            // A stopped player in front is the one meant, whatever plays behind it.
            if let resolved = pressOne(play.filter(Self.isOnScreen)) { return resolved }
            // Something is heard already: the key would pause it.
            if tabBehind { return .alreadyDone }
            if muted, let audioPlaying { return audioPlaying ? .alreadyDone : .actions([Self.mediaKey]) }
            // Something is heard and no player says it is stopped: the key would pause it.
            if !pause.isEmpty || audioPlaying == true { return .alreadyDone }
        case .playPause:
            if let resolved = pressOne(pause) ?? pressOne(play) { return resolved }
        case .next, .previous:
            break
        }
        return .actions([Self.mediaKey])
    }

    /// Whether `action`, which `resolve` gave for `intent`, acts on a player's own control, so the safety gate need not know
    /// it by name (`ActionStep.movesThePlayer`). A button counts when no name it has says more than a player's control and a
    /// key: "Reproduzir (pago)" is found, and the gate reads it. A bar counts by being the one the media moves on.
    static func movesThePlayer(_ action: Action, for intent: ScreenIntent, on snapshot: AccessibilitySnapshot?) -> Bool {
        let isAboutTheMedia = switch intent {
        case .fullScreen, .captions, .media, .skip, .seek, .seekTo: true
        case .volume, .mute, .scrollContinuously, .leaveMedia, .tab, .closeTab, .close, .item: false
        }
        guard isAboutTheMedia, let elements = snapshot?.elements else { return false }
        switch action {
        case let .click(.point(point), .left, 1):
            guard case let .chosen(bar) = progressSlider(in: elements), bar.frame?.contains(point) == true else { return false }
            return !names(of: bar).isEmpty || !playerButtons(in: elements).isEmpty
        case let .performElementAction(id, _):
            guard let button = elements.first(where: { $0.id == id }) else { return false }
            let names = [button.title, button.label, button.help].compactMap { $0 }.map(ScreenControlVocabulary.nameWithoutKey).filter { !$0.isEmpty }
            return !names.isEmpty && names.allSatisfy(ScreenControlVocabulary.isOnlyAPlayersControl)
        default:
            return false
        }
    }

    private static func isOnScreen(_ element: ScreenElement) -> Bool {
        element.frame.map { $0.size.width > 0 && $0.size.height > 0 } ?? true
    }

    private static func playerButtons(in elements: [ScreenElement]) -> [ScreenElement] {
        buttons(in: elements, named: ScreenControlVocabulary.pause.union(ScreenControlVocabulary.play))
    }

    /// A player on screen: its play or pause button, or its progress bar, which stays when the buttons hide.
    static func showsAPlayer(_ elements: [ScreenElement]) -> Bool { PlayerOnScreen.showsControls(elements) }

    /// The player's own next or previous button, or the system's key: one press, either way. "Next" alone on a screen
    /// whose "next" is no player's (a form, a list of pages), or with nothing that plays, is not closed here.
    private func track(
        forward: Bool, elements: [ScreenElement], audioPlaying: Bool?, namesWhatIsHeard: Bool, namesTheMedia: Bool,
        unread: Bool
    ) -> ScreenIntentResolution {
        let key = forward ? Self.nextKey : Self.previousKey
        let player = Self.playerButtons(in: elements)
        // With no screen read there is nothing in front to take the word for.
        let hasPlayer = unread || Self.showsAPlayer(elements)
        // What is heard is not the page in front. With no player here, "next" alone is about what is in front (slides,
        // a calendar, a form): only the media named makes it the song's.
        if namesTheMedia || hasPlayer,
           Self.anotherTabIsSounding(elements) || (namesWhatIsHeard && audioPlaying == true) {
            return .actions([key])
        }
        let named = forward ? ScreenControlVocabulary.nextMedia : ScreenControlVocabulary.previousMedia
        let bare = forward ? ScreenControlVocabulary.next : ScreenControlVocabulary.previous
        let controls = elements.filter { element in
            (element.role == .button || element.role == .link) && element.isEnabled
                && !Self.windowButtonSubroles.contains(element.subrole ?? "")
        }
        func called(_ names: Set<String>) -> [ScreenElement] {
            controls.filter { element in Self.names(of: element).contains { names.contains($0) } }
        }
        let beside = called(named.union(bare)).filter { control in
            guard let frame = control.frame else { return false }
            return player.contains { button in
                guard let other = button.frame else { return false }
                return abs(other.center.y - frame.center.y) <= max(other.size.height, frame.size.height)
                    && abs(other.center.x - frame.center.x) <= Self.playerReach
            }
        }
        if beside.count == 1 { return .actions([Self.press(beside[0])]) }
        let specific = called(named)
        if specific.count == 1 { return .actions([Self.press(specific[0])]) }
        if specific.count > 1 { return .needsDecision(candidates: specific.map(\.id)) }
        if !namesTheMedia, !hasPlayer {
            // The screen's own next button, if there is one; else whoever reads the screen decides.
            let own = called(bare)
            if own.count == 1 { return .actions([Self.press(own[0])]) }
            return own.isEmpty ? .notScreenResolvable : .needsDecision(candidates: own.map(\.id))
        }
        if !namesTheMedia, !called(bare).isEmpty { return .notScreenResolvable }
        return .actions([key])
    }

    /// A time forward or back: the click on the progress bar that the time on screen puts there, or, with no time
    /// to read, the player's own skip button pressed as many times as fit. With neither, whoever reads the screen
    /// decides.
    private func skip(seconds: Int, from position: Int?, elements: [ScreenElement]) -> ScreenIntentResolution {
        guard seconds != 0 else { return .alreadyDone }
        if case let .chosen(slider) = Self.progressSlider(in: elements),
           let time = Self.timeShown(by: slider, in: elements) {
            return click(slider, atSecond: (position ?? time.current) + seconds, of: time.total, among: elements)
        }
        let buttons = elements.compactMap { element -> (element: ScreenElement, step: Int)? in
            guard element.role == .button, element.isEnabled,
                  let step = Self.names(of: element).lazy.compactMap({ Self.skipStep($0, forward: seconds > 0) }).first,
                  abs(seconds) % step == 0, abs(seconds) / step <= Self.maximumSkipPresses else { return nil }
            return (element, step)
        }
        // The largest step that fits takes the fewest presses.
        guard let largest = buttons.map(\.step).max() else { return .notScreenResolvable }
        let fit = buttons.filter { $0.step == largest }
        guard fit.count == 1 else { return .needsDecision(candidates: fit.map(\.element.id)) }
        return .actions(Array(repeating: Self.press(fit[0].element), count: abs(seconds) / largest))
    }

    private func seek(toSecond second: Int, elements: [ScreenElement]) -> ScreenIntentResolution {
        guard case let .chosen(slider) = Self.progressSlider(in: elements),
              let time = Self.timeShown(by: slider, in: elements) else { return .notScreenResolvable }
        return click(slider, atSecond: second, of: time.total, among: elements)
    }

    private func click(_ slider: ScreenElement, atSecond second: Int, of total: Int, among elements: [ScreenElement]) -> ScreenIntentResolution {
        let target = min(max(second, 0), total)
        guard let click = Self.seekClick(on: slider, fraction: Double(target) / Double(total), among: elements) else {
            return .notScreenResolvable
        }
        return .actions([click])
    }

    // MARK: - Reading the time of the media

    private static let seekMark = "versailles.seek "
    /// A part of the whole ("metade"): known in seconds too, but a click there is not read back.
    private static let placeMark = "versailles.place "

    /// Marks a click that moves the media to a time, when the bar can be read back to check it.
    static func seekRationale(
        for intent: ScreenIntent, on snapshot: AccessibilitySnapshot?, from mediaPosition: Int? = nil
    ) -> String? {
        let elements = snapshot?.elements ?? []
        guard case let .chosen(slider) = progressSlider(in: elements),
              let time = clock(of: slider, in: elements), time.isToTheSecond,
              let read = position(of: slider), abs(read - time.current) <= 2,
              let goal = goal(of: intent, from: mediaPosition ?? time.current, total: time.total) else { return nil }
        if case .seek = intent { return placeMark + String(goal) }
        if case let .skip(seconds) = intent, mediaPosition == nil, mayBeOld(slider) {
            return seekMark + String(goal) + fromHereMark + String(seconds)
        }
        return seekMark + String(goal)
    }

    /// A bar that says in words where it is is kept up to date by its page; the browser's own may be old while the media plays.
    private static func mayBeOld(_ slider: ScreenElement) -> Bool {
        timePair(slider.valueDescription ?? "") == nil && timePair(slider.value ?? "") == nil
    }

    static func progressBarMayBeOld(on snapshot: AccessibilitySnapshot?) -> Bool {
        if case let .chosen(slider) = progressSlider(in: snapshot?.elements ?? []) { mayBeOld(slider) } else { false }
    }

    private static let fromHereMark = " from here "
    /// So many seconds from where the media is, which the bar may not say yet. Nil for a time said as such.
    static func secondsFromHere(_ rationale: String?) -> Int? {
        guard let rationale, rationale.hasPrefix(seekMark), let mark = rationale.range(of: fromHereMark) else { return nil }
        return Int(rationale[mark.upperBound...])
    }
    static func seekRationale(to second: Int) -> String { seekMark + String(second) }

    /// The second `intent` leaves the media at; nil for one that is no time of it.
    private static func goal(of intent: ScreenIntent, from current: Int, total: Int) -> Int? {
        switch intent {
        case let .seekTo(seconds): min(max(seconds, 0), total)
        case let .skip(seconds): min(max(current + seconds, 0), total)
        case let .seek(fraction) where fraction.isFinite: Int((min(max(fraction, 0), 1) * Double(total)).rounded())
        default: nil
        }
    }

    /// Where a click for `intent` leaves the media, and what the bar on `snapshot` said before it.
    static func seek(for intent: ScreenIntent, on snapshot: AccessibilitySnapshot?, from mediaPosition: Int?) -> RecentRequest.Seek? {
        let elements = snapshot?.elements ?? []
        guard case let .chosen(slider) = progressSlider(in: elements), let time = timeShown(by: slider, in: elements),
              let goal = goal(of: intent, from: mediaPosition ?? time.current, total: time.total) else { return nil }
        return .init(to: goal, before: [time.current])
    }

    /// Where the one progress bar on screen says the media is.
    static func mediaPosition(in snapshot: AccessibilitySnapshot?) -> Int? { mediaTime(in: snapshot)?.current }

    /// The same, how long the media is, and whether the seconds are told or only worked out from how far along the bar is.
    static func mediaTime(in snapshot: AccessibilitySnapshot?) -> (current: Int, total: Int, isToTheSecond: Bool)? {
        let elements = snapshot?.elements ?? []
        guard case let .chosen(slider) = progressSlider(in: elements) else { return nil }
        return clock(of: slider, in: elements)
    }

    static func seekTarget(of rationale: String?) -> Int? {
        rationale.flatMap { $0.hasPrefix(seekMark) ? Int($0.dropFirst(seekMark.count).prefix { $0 != " " }) : nil }
    }

    /// The second a click on the bar is for, whether or not it is read back.
    static func barGoal(of rationale: String?) -> Int? {
        seekTarget(of: rationale) ?? rationale.flatMap { $0.hasPrefix(placeMark) ? Int($0.dropFirst(placeMark.count)) : nil }
    }

    /// Where a progress bar says the media is, in seconds: in its own words, or by its number between its ends.
    static func position(of slider: ScreenElement) -> Int? {
        for text in [slider.valueDescription, slider.value].compactMap({ $0 }) {
            if let pair = timePair(text) { return pair.current }
        }
        // A share of the whole is no time, and the words beside it are: "0.016" and "10 seconds".
        guard slider.maxValue != 1 else {
            return [slider.valueDescription, slider.value].compactMap { $0.flatMap(timeAlone) }.first.flatMap { $0.isToTheSecond ? $0.seconds : nil }
        }
        guard let value = slider.value.flatMap(Double.init), value.isFinite, value >= 0, value <= 86_400 else {
            return nil
        }
        return Int(value - (slider.minValue ?? 0))
    }

    /// One time and nothing else: "0:10", "-9:20", or in words, with or without what it is of ("Elapsed: 10 seconds"). Past an hour the words
    /// may leave the seconds out ("1 hour, 2 minutes").
    static func timeAlone(_ text: String) -> (seconds: Int, isToTheSecond: Bool)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let clock = seconds(text) { return (clock, true) }
        let said = text.range(of: ": ").map { String(text[$0.upperBound...]) } ?? text
        if let clock = seconds(said) { return (clock, true) }
        let words = TextNormalizer.words(TextNormalizer.normalize(said))
        return spokenSeconds(words).map { ($0, $0 < 3600 || words.last?.hasPrefix("se") == true) }
    }

    /// "1:12 / 4:03", "1 minuto e 12 segundos de 4 minutos e 3 segundos": where the media is, and how long it is.
    static func timePair(_ text: String) -> (current: Int, total: Int)? {
        let clocks = text.split(separator: "/").map(String.init)
        var sides = clocks.count == 2 ? clocks.compactMap(seconds) : []
        if sides.count != 2 {
            let words = TextNormalizer.words(TextNormalizer.normalize(text))
            let halves = words.split(whereSeparator: { $0 == "de" || $0 == "of" })
            sides = halves.count == 2 ? halves.compactMap { spokenSeconds(Array($0)) } : []
        }
        if sides.count != 2 {
            sides = text.components(separatedBy: " de ").flatMap { $0.components(separatedBy: " of ") }
                .compactMap(seconds)
        }
        guard sides.count == 2, sides[0] >= 0, sides[1] > 0, sides[0] <= sides[1] else { return nil }
        return (sides[0], sides[1])
    }

    /// The whole of "1 hora, 2 minutos e 3 segundos", or nil.
    private static func spokenSeconds(_ words: [String]) -> Int? {
        let units = ["hora": 3600, "horas": 3600, "hour": 3600, "hours": 3600, "minuto": 60, "minutos": 60,
                     "minute": 60, "minutes": 60, "segundo": 1, "segundos": 1, "second": 1, "seconds": 1]
        var total = 0, index = 0, parts = 0
        while index < words.count {
            if ["e", "and"].contains(words[index]), parts > 0 { index += 1 }
            guard index + 1 < words.count, let unit = units[words[index + 1]],
                  let count = ["um", "uma", "one"].contains(words[index]) ? 1 : Int(words[index]) else { return nil }
            total += count * unit
            parts += 1
            index += 2
        }
        return parts > 0 ? total : nil
    }

    /// The seconds a button named `name` skips in the asked direction ("avancar 10 segundos", "skip back 30
    /// seconds"), or nil.
    static func skipStep(_ name: String, forward: Bool) -> Int? {
        let words = name.split(separator: " ").map(String.init)
        let directions: Set<String> = forward
            ? ["avancar", "adiantar", "pular", "forward", "ahead", "skip"]
            : ["voltar", "retroceder", "back", "rewind", "replay"]
        let opposite: Set<String> = forward
            ? ["voltar", "retroceder", "back", "backward", "rewind", "replay"]
            : ["avancar", "adiantar", "forward", "ahead"]
        guard words.contains(where: directions.contains), !words.contains(where: opposite.contains),
              let unit = words.firstIndex(where: { ["s", "segundos", "seconds", "second", "segundo"].contains($0) }),
              unit > 0, let step = Int(words[unit - 1]), step > 0 else { return nil }
        return step
    }

    /// Where the media is and how long it is: from what the progress bar says of itself, its ends, the line or
    /// button beside it that says both ("1:05 / 10:25", "3 segundos de 4 minutos"), or two times side by side (the
    /// second may be the time left, "-9:20").
    static func timeShown(by slider: ScreenElement, in elements: [ScreenElement]) -> (current: Int, total: Int)? {
        clock(of: slider, in: elements).map { ($0.current, $0.total) }
    }

    /// The same, and whether it says the seconds.
    private static func clock(of slider: ScreenElement, in elements: [ScreenElement]) -> (current: Int, total: Int, isToTheSecond: Bool)? {
        for text in [slider.valueDescription, slider.value, slider.label, slider.title].compactMap({ $0 }) {
            if let pair = timePair(text) { return (pair.current, pair.total, true) }
        }
        // Ends of 0 to 1 or to 100 are a share of the whole, which says no time.
        if let value = slider.value.flatMap(Double.init), let low = slider.minValue, let high = slider.maxValue,
           high > low, high != 1, high != 100, high <= 86_400, (low...high).contains(value) {
            return (Int(value - low), Int(high - low), true)
        }
        guard let bar = slider.frame else { return nil }
        let beside = elements.filter { element in
            guard element.role != .slider, let frame = element.frame else { return false }
            return abs(frame.center.y - bar.center.y) <= timeReach
                && frame.center.x >= bar.minX - timeReach && frame.center.x <= bar.maxX + timeReach
        }
        for element in beside {
            for text in [element.value, element.label, element.title].compactMap({ $0 }) {
                if let pair = timePair(text) { return (pair.current, pair.total, true) }
            }
        }
        let near = beside.compactMap { element -> (x: Double, text: String)? in
            guard element.role == .staticText, let frame = element.frame,
                  let text = element.value ?? element.label ?? element.title else { return nil }
            return (frame.center.x, text.trimmingCharacters(in: .whitespacesAndNewlines))
        }.sorted { $0.x < $1.x }
        let times = near.compactMap { timeAlone($0.text) }
        guard times.count == 2, times[0].seconds >= 0 else { return nil }
        let (first, last) = (times[0].seconds, times[1].seconds), isToTheSecond = times.allSatisfy(\.isToTheSecond)
        var (current, total) = (first, last < 0 ? first - last : last)
        // In words, what is left has no sign ("Remaining: 9 minutes"): how far along the bar is tells it from the whole.
        if let share = slider.value.flatMap(Double.init), slider.minValue ?? 0 == 0, slider.maxValue == 1, (0...1).contains(share), first + abs(last) > 0 {
            func away(_ total: Int) -> Double { total > 0 ? abs(Double(first) / Double(total) - share) : .infinity }
            if last > 0, away(first + last) < away(last) { total = first + last }
            if !isToTheSecond { current = Int((share * Double(total)).rounded()) }
        }
        return total > 0 && current <= total ? (current, total, isToTheSecond) : nil
    }

    /// "1:05", "1:02:03", "-9:20" in seconds.
    private static func seconds(_ text: String) -> Int? {
        var text = text.trimmingCharacters(in: .whitespaces)
        let negative = text.hasPrefix("-") || text.hasPrefix("−")
        if negative { text.removeFirst() }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isNumber) }) else { return nil }
        let value = parts.reduce(0) { $0 * 60 + (Int($1) ?? 0) }
        return negative ? -value : value
    }

    private enum SliderChoice {
        case chosen(ScreenElement)
        case among([ScreenElement])
    }

    private static func progressSlider(in elements: [ScreenElement]) -> SliderChoice {
        let horizontal = elements.filter { element in
            guard element.role == .slider, element.isEnabled, let frame = element.frame else { return false }
            return frame.size.width >= Self.minimumSeekWidth && frame.size.width >= 2 * frame.size.height
        }
        let notVolume = horizontal.filter { !ScreenControlVocabulary.mentions(ScreenControlVocabulary.volumeWords, in: Self.names(of: $0)) }
        let labelled = notVolume.filter { ScreenControlVocabulary.mentions(ScreenControlVocabulary.progressWords, in: Self.names(of: $0)) }
        if labelled.count == 1 {
            return .chosen(labelled[0])
        } else if labelled.count > 1 {
            return .among(labelled)
        } else {
            // No slider is named like a progress bar: only the clearly widest unnamed one counts.
            let unnamed = notVolume.filter { Self.names(of: $0).isEmpty }
            guard let widest = unnamed.map({ $0.frame?.size.width ?? 0 }).max(), widest > 0 else { return .among([]) }
            let alike = unnamed.filter { ($0.frame?.size.width ?? 0) >= widest * Self.similarWidthRatio }
            return alike.count == 1 ? .chosen(alike[0]) : .among(alike)
        }
    }

    private func seek(fraction: Double, elements: [ScreenElement]) -> ScreenIntentResolution {
        guard fraction.isFinite else { return .needsDecision(candidates: []) }
        switch Self.progressSlider(in: elements) {
        case let .among(candidates):
            return .needsDecision(candidates: candidates.map(\.id))
        case let .chosen(slider):
            guard let click = Self.seekClick(on: slider, fraction: fraction, among: elements) else { return .needsDecision(candidates: []) }
            return .actions([click])
        }
    }

    // MARK: - Matching

    /// A progress bar is wide; anything narrower is a volume knob or a small control.
    static let minimumSeekWidth: Double = 80
    /// A second slider at least this fraction as wide as the widest one makes the choice a guess.
    static let similarWidthRatio: Double = 0.7

    /// How far from a Play or Pause button a "next" still belongs to the same player, in points.
    static let playerReach: Double = 200
    /// How far from the progress bar its times are written.
    static let timeReach: Double = 60
    /// More presses than this and the skip button is the wrong tool.
    static let maximumSkipPresses = 6

    /// Window buttons of macOS itself (the green full-screen button acts on the window, not the video).
    private static let windowButtonSubroles = PlayerOnScreen.windowButtonSubroles

    /// A browser marks a sounding tab in the tab's accessible name. One that is not the selected tab means
    /// what is heard is behind the page in front.
    static func anotherTabIsSounding(_ elements: [ScreenElement]) -> Bool {
        elements.contains { element in
            (element.role == .tab || element.role == .radio) && !element.isSelected && element.value != "1"
                && ScreenControlVocabulary.mentions(ScreenControlVocabulary.soundingTabWords, in: names(of: element))
        }
    }

    /// Enabled buttons whose accessible name, once normalized, is exactly one of `names`.
    static func buttons(in elements: [ScreenElement], named vocabulary: Set<String>) -> [ScreenElement] {
        PlayerOnScreen.buttons(in: elements, named: vocabulary)
    }

    /// The element's accessible names, normalized: label and title, or its help text when both are empty.
    static func names(of element: ScreenElement) -> [String] { ControlName.all(of: element) }

    private static func press(_ element: ScreenElement) -> Action {
        .performElementAction(element.id, name: "AXPress")
    }

    // Valid canonical keys; the force-unwrap-free fallbacks below never run.
    static let escape: Action = Action(line: "press escape") ?? .wait(milliseconds: 0)
    static func fullScreenKey(on system: HostSystem) -> Action {
        Action(line: system == .windows ? "press f11" : "press ctrl+cmd+f") ?? .wait(milliseconds: 0)
    }
    static let mediaKey: Action = Action(line: "press media-play-pause") ?? .wait(milliseconds: 0)
    static let nextKey: Action = Action(line: "press media-next") ?? .wait(milliseconds: 0)
    static let previousKey: Action = Action(line: "press media-previous") ?? .wait(milliseconds: 0)
    static let volumeUpKey: Action = Action(line: "press volume-up") ?? .wait(milliseconds: 0)
    static let volumeDownKey: Action = Action(line: "press volume-down") ?? .wait(milliseconds: 0)
    static let muteKey: Action = Action(line: "press volume-mute") ?? .wait(milliseconds: 0)
}

/// Accessible names of player controls in Portuguese and English, compared after `normalize`.
enum ScreenControlVocabulary {
    static let enterFullScreen: Set<String> = [
        "tela cheia", "modo tela cheia", "entrar em tela cheia", "entrar no modo tela cheia", "ativar tela cheia",
        "tela inteira", "modo tela inteira", "entrar em tela inteira",
        "full screen", "fullscreen", "enter full screen", "enter fullscreen", "full screen mode"
    ]
    static let exitFullScreen: Set<String> = [
        "sair da tela cheia", "sair do modo tela cheia", "desativar tela cheia",
        "sair da tela inteira", "sair do modo tela inteira",
        "exit full screen", "exit fullscreen", "exit full screen mode", "leave full screen"
    ]
    static let pause = PlayerOnScreen.pause
    static let play = PlayerOnScreen.play
    static let back: Set<String> = ["voltar", "back", "go back"]
    static let next: Set<String> = ["proximo", "proxima", "next", "seguinte"]
    static let previous: Set<String> = ["anterior", "previous"]
    static let nextMedia: Set<String> = [
        "proximo video", "proxima musica", "proxima faixa", "proxima cancao", "proximo episodio", "next video",
        "next song", "next track", "next episode",
    ]
    static let previousMedia: Set<String> = [
        "video anterior", "musica anterior", "faixa anterior", "cancao anterior", "episodio anterior", "previous video",
        "previous song", "previous track", "previous episode",
    ]
    /// The button a muted player offers.
    static let unmute: Set<String> = [
        "ativar som", "ativar o som", "ativar audio", "ativar o audio", "reativar som", "reativar o som",
        "unmute", "turn on sound", "turn sound on"
    ]
    static let soundingTabWords: [String] = [
        "audio playing", "playing audio", "reproduzindo audio", "reproducao de audio", "audio em reproducao",
        "tocando audio"
    ]
    static let progressWords = PlayerOnScreen.progressWords
    static let volumeWords = PlayerOnScreen.volumeWords

    /// What only a player has.
    static let player = enterFullScreen.union(exitFullScreen).union(pause).union(play).union(nextMedia).union(previousMedia)

    struct CaptionsButton: Equatable {
        /// Whether the captions show, when the name tells.
        var isOn: Bool?
    }

    private static let captionWords: Set<String> = [
        "legenda", "legendas", "caption", "captions", "subtitle", "subtitles", "cc",
    ]

    /// A button that turns the captions on or off, by its whole name (`nameWithoutKey`): "legendas legendas ocultas",
    /// "subtitles closed captions", "cc", "desativar legendas". Nil for any other name: "audio e legendas" opens a menu,
    /// "legendas ocultas indisponiveis" does nothing.
    static func captionsButton(_ name: String) -> CaptionsButton? {
        var words = name.split(separator: " ").map(String.init)
        var isOn: Bool?
        for (phrase, shows) in captionStates where words.starts(with: phrase) || words.suffix(phrase.count) == phrase[...] {
            isOn = shows
            words = words.starts(with: phrase) ? Array(words.dropFirst(phrase.count)) : Array(words.dropLast(phrase.count))
            break
        }
        guard words.contains(where: captionWords.contains),
              words.allSatisfy({ captionWords.contains($0) || ["ocultas", "closed", "as", "the"].contains($0) }) else { return nil }
        return CaptionsButton(isOn: isOn)
    }

    /// The captions button of a media that has none: "legendas legendas ocultas indisponiveis", "subtitles closed captions
    /// unavailable", "no captions available". Any other word, and it is about something else.
    static func saysNoCaptions(_ name: String) -> Bool {
        let words = name.split(separator: " ").map(String.init)
        guard words.contains(where: captionWords.contains) else { return false }
        let saysNot = words.contains { ["indisponivel", "indisponiveis", "unavailable"].contains($0) }
            || words.contains { ["nao", "not", "no", "sem", "nenhuma"].contains($0) }
                && words.contains { ["disponivel", "disponiveis", "available"].contains($0) }
        let filler: Set<String> = [
            "indisponivel", "indisponiveis", "unavailable", "nao", "not", "no", "sem", "nenhuma", "disponivel", "disponiveis", "available",
            "ocultas", "closed", "as", "the", "are", "is", "estao", "esta", "para", "for", "este", "this", "video", "ou", "or",
        ]
        return saysNot && words.allSatisfy { captionWords.contains($0) || filler.contains($0) }
    }

    /// What a button offers to do says how things are now: with "Desativar legendas" they show.
    private static let captionStates: [(phrase: [String], isOn: Bool)] = [
        (["turn", "off"], true), (["turn", "on"], false), (["disable"], true), (["enable"], false), (["hide"], true), (["show"], false),
        (["desativar"], true), (["ativar"], false), (["desligar"], true), (["ligar"], false), (["ocultar"], true), (["esconder"], true),
        (["mostrar"], false), (["exibir"], false),
        (["ativadas"], true), (["ativada"], true), (["enabled"], true), (["desativadas"], false), (["desativada"], false),
    ]

    private static let skipWords: Set<String> = [
        "avancar", "adiantar", "pular", "voltar", "retroceder", "forward", "ahead", "skip", "seek", "back", "backward", "rewind", "replay",
        "s", "segundo", "segundos", "second", "seconds",
    ]

    /// `name`, from `nameWithoutKey`, says a player's control and nothing else: "avancar 10 segundos", not "pular 10 segundos e assinar".
    static func isOnlyAPlayersControl(_ name: String) -> Bool {
        if player.contains(name) || captionsButton(name) != nil { return true }
        let words = name.split(separator: " ").map(String.init)
        return words.contains { $0.allSatisfy(\.isNumber) } && words.allSatisfy { skipWords.contains($0) || $0.allSatisfy(\.isNumber) }
    }

    static func normalize(_ text: String) -> String { ControlName.normalized(text) }

    /// The same with the aside kept: "reproduzir pago".
    static func nameWithoutKey(_ text: String) -> String { ControlName.withoutKey(text) }

    static func mentions(_ words: [String], in names: [String]) -> Bool { ControlName.mentions(words, in: names) }
}
