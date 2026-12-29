import Foundation
import VersaillesCore
import VersaillesPlatform

/// A pause made by the media key is good for one press, across sessions.
final class PendingPause: @unchecked Sendable {
    private let lock = NSLock()
    private var programs: Set<Int32> = []
    private var expires: ContinuousClock.Instant?
    private var request: UUID?
    private var soundUntil: ContinuousClock.Instant?

    func keep(_ programs: Set<Int32>, at time: ContinuousClock.Instant, heard: Bool = false) {
        lock.withLock {
            request = nil
            button = nil
            self.programs = programs
            // Longest output tail observed in Safari and Chrome was 10,060 ms. Allow 20% more, until the first silence.
            soundUntil = heard ? time.advanced(by: .milliseconds(12_072)) : nil
            expires = time.advanced(by: .seconds(30 * 60))
        }
    }

    func heardSilence() { lock.withLock { soundUntil = nil } }

    /// Drops only an in-flight resume attempt so a pause that did nothing keeps the pause before it.
    func invalidateAttempt() { lock.withLock { request = nil } }

    func spend() { lock.withLock { request = nil; programs = []; button = nil } }

    private var button: PauseButton?

    var previousButton: PauseButton? { lock.withLock { button } }

    /// Only a successful press of the player's own Pause control can establish a change of label.
    func pressed(_ action: Action, target: ScreenElement?, on screen: AccessibilitySnapshot?) {
        guard let screen, AfterStep.isClick(action) else { return }
        let id: ElementID?
        switch action {
        case let .performElementAction(element, _), let .click(.element(element), _, _): id = element
        case .click: id = target?.id
        default: return
        }
        guard let id, let control = target ?? screen.elements.first(where: { $0.id == id }),
              !ScreenIntentResolver.buttons(in: [control], named: ScreenControlVocabulary.pause.union(ScreenControlVocabulary.play)).isEmpty else { return }
        if let paused = PauseButton(on: screen, named: ScreenControlVocabulary.pause, pressed: id) {
            lock.withLock {
                request = nil
                programs = []
                button = paused
            }
        } else if PauseButton(on: screen, named: ScreenControlVocabulary.play, pressed: id) != nil {
            spend()
        }
    }

    /// Only the latest request can press. A failed reading leaves the pause available for another try. An expired pause still explains the words, so the router can answer.
    func held(open: Set<Int32>?, player: OpenPlayer?, now: @escaping @Sendable () -> ContinuousClock.Instant) -> MediaKeyPause? {
        lock.withLock {
            request = nil
            guard !programs.isEmpty, let expires else { return nil }
            if player == .playing || open.map({ !programs.isSubset(of: $0) }) == true {
                programs = []
                return nil
            }
            let id = UUID()
            request = id
            return MediaKeyPause(programs: programs, allows: { [weak self] playing in
                guard let self, let playing else { return false }
                return self.lock.withLock {
                    guard self.request == id else { return false }
                    if !playing { self.soundUntil = nil; return true }
                    return self.soundUntil.map { now() <= $0 } == true
                }
            }) { [weak self] consume in
                guard let self else { return false }
                return self.lock.withLock {
                    guard self.request == id else { return false }
                    let expired = now() > expires
                    if expired || consume {
                        self.programs = []
                        self.request = nil
                    }
                    return !expired && open != nil
                }
            }
        }
    }
}

/// Observe the session's existing readings. Once the output goes quiet, any later sound is new.
struct PlaybackAfterPause: MediaPlaybackProbing {
    let probe: any MediaPlaybackProbing
    let pause: PendingPause

    var saysWhatPlays: Bool { probe.saysWhatPlays }
    func isAnySoundPlaying() async -> Bool? { await probe.isAnySoundPlaying() }
    func isInACall() async -> Bool? { await probe.isInACall() }

    func isAudioPlaying() async -> Bool? {
        let playing = await probe.isAudioPlaying()
        if playing == false { pause.heardSilence() }
        return playing
    }
}

/// Keep only the identity of the visible player and its control, never the screen.
struct PauseButton: Equatable, Sendable {
    private let pid: Int32
    private let window, page: UInt64?
    private let title: Int?
    private let player, control: Rect
    private let stableID: ElementID?
    private let duration: Int?

    init?(on screen: AccessibilitySnapshot, named name: Set<String>, pressed: ElementID? = nil) {
        guard let frame = PlayerControls.player(in: screen)?.frame else { return nil }
        let controls = screen.elements.filter { PlayerControls.isOnThePlayer($0, frame) && $0.subrole != ScreenElement.floatingPlayerSubrole }
        let buttons = ScreenIntentResolver.buttons(in: controls, named: name)
        guard buttons.count == 1, let button = buttons.first, pressed == nil || pressed == button.id,
              button.role == .button, let place = button.frame,
              screen.pageFingerprint != nil || screen.windowTitle?.isEmpty == false else { return nil }
        (pid, window, page) = (screen.app.pid, screen.windowIdentity, screen.pageFingerprint)
        // Chrome drops the tab's audio indicator from the window title a few seconds after pausing.
        title = screen.windowTitle.map { PageName.lastingTitle(of: $0, in: screen.app).hashValue }
        (player, control) = (frame, place)
        // AX numbers elements in reading order. A new item above the video renumbers the same control.
        let raw = button.id.rawValue
        stableID = raw.first == "e" && Int(raw.dropFirst()) != nil ? nil : button.id
        var own = screen
        own.elements = controls
        duration = ScreenIntentResolver.mediaTime(in: own)?.total
    }
}

/// A button called Play may keep that name while its video plays, and pressing it then stops it: what says it is stopped.
enum VideoPlayback: Hashable, Sendable {
    /// No play button of a video in sight: for whoever reads the screen.
    case noButton
    case unproven, playing, stopped(ElementID), silent(ElementID)

    /// An explicit state or a change of label proves a pause immediately. An advancing clock proves playback,
    /// but a stationary reading cannot rule out a slow, muted or buffering video.
    static func read(
        on snapshot: AccessibilitySnapshot, audioPlaying: Bool?, system: HostSystem, clock: TextModelWaitClock, previous: PauseButton? = nil,
        read: () async -> AccessibilitySnapshot?, isolation: isolated (any Actor)? = #isolation
    ) async -> Self {
        guard let frame = PlayerControls.player(in: snapshot)?.frame,
              case let .actions(actions) = ScreenIntentResolver(on: system).resolve(.media(.play), on: snapshot, audioPlaying: audioPlaying),
              case let .performElementAction(id, _)? = actions.first, let button = snapshot.elements.first(where: { $0.id == id }),
              PlayerControls.isOnThePlayer(button, frame) else { return .noButton }
        if let state = declared(by: button, as: id) { return state }
        if let previous, stillPaused(button), previous == PauseButton(on: snapshot, named: ScreenControlVocabulary.play) {
            return .stopped(id)
        }

        if audioPlaying == false, stillPaused(button), !offersMoreThanPlay(on: snapshot, frame) { return .silent(id) }

        // Another player's clock cannot vouch for this button.
        func time(on page: AccessibilitySnapshot) -> (second: Int, total: Int)? {
            var player = page
            player.elements = page.elements.filter { PlayerControls.isOnThePlayer($0, frame) }
            guard let time = ScreenIntentResolver.mediaTime(in: player), time.isToTheSecond else { return nil }
            return (time.current, time.total)
        }

        guard let first = time(on: snapshot) else { return .unproven }
        let needed = PlayerGoal.longEnough
        let deadline = clock.now().advanced(by: needed)
        while true {
            guard let page = await read(), FrontWindow.isTheSame(page, as: snapshot) != false, page.pageFingerprint == snapshot.pageFingerprint,
                  FrontWindow.hasTheSameTitle(page, as: snapshot), PlayerControls.player(in: page)?.frame == frame,
                  let current = page.elements.first(where: { $0.role == button.role && $0.frame == button.frame }) else { return .unproven }
            if let state = declared(by: current, as: id) { return state }
            if !ScreenIntentResolver.buttons(in: [current], named: ScreenControlVocabulary.pause).isEmpty { return .playing }
            guard let now = time(on: page), now.total == first.total, now.second >= first.second else { return .unproven }
            if now.second > first.second { return .playing }
            let since = Duration.seconds(page.capturedAt.timeIntervalSince(snapshot.capturedAt))
            // A date holds no exact fraction of a second.
            if since > needed - .milliseconds(10) { return .unproven }
            let time = clock.now()
            guard time < deadline, (try? await clock.sleep(min(deadline, time.advanced(by: min(needed - since, .milliseconds(200)))))) != nil
            else { return .unproven }
        }
    }

    private static func declared(by button: ScreenElement, as id: ElementID) -> Self? {
        guard button.role == .checkbox else { return nil }
        return switch button.value {
        case "1": .playing
        case "0": .stopped(id)
        default: nil
        }
    }

    /// The pinned control has already passed the reader's identity check. Its pressed value can change
    /// without changing that identity, even when the accessible name is the same.
    static func stillPaused(_ button: ScreenElement) -> Bool {
        guard button.isEnabled, !ScreenIntentResolver.buttons(in: [button], named: ScreenControlVocabulary.play).isEmpty,
              ScreenIntentResolver.buttons(in: [button], named: ScreenControlVocabulary.pause).isEmpty else { return false }
        return button.role == .button || declared(by: button, as: button.id) == .stopped(button.id)
    }

    static func position(on page: AccessibilitySnapshot, in frame: Rect) -> Int? {
        var player = page
        player.elements = page.elements.filter { PlayerControls.isOnThePlayer($0, frame) }
        return ScreenIntentResolver.mediaPosition(in: player)
    }

    /// A recent view of the controls still needs a live button and fresh silence, but no second page walk.
    static func recent(_ reading: Date?, at now: Date = Date()) -> Bool {
        guard let reading else { return false }
        return (0..<0.250).contains(now.timeIntervalSince(reading))
    }

    /// A controls-only reading can omit the video surface. Use its original bounds and leave the pinned references intact.
    static func stillOffersPlay(on button: ScreenElement?, frame: Rect, from start: Int?, reader: any AccessibilityReader) async -> Bool {
        guard let button else { return false }
        var query = AccessibilityQuery(app: button.app, maxElements: 500, maxDepth: 32, interactiveOnly: false, includeOffscreen: false)
        query.controlsOnly = true
        query.record = .nothing
        guard let page = try? await reader.snapshot(query) else { return true }
        if offersMoreThanPlay(on: page, frame) { return false }
        if let start, let current = position(on: page, in: frame), current > start { return false }
        return true
    }

    /// A button to pause, or a sign that the player is muted: its button to take the sound back, or its volume at nothing. Silence
    /// then says nothing of whether it plays.
    private static func offersMoreThanPlay(on snapshot: AccessibilitySnapshot, _ frame: Rect) -> Bool {
        let its = snapshot.elements.filter { $0.subrole != ScreenElement.floatingPlayerSubrole && PlayerControls.isOnThePlayer($0, frame) }
        return !ScreenIntentResolver.buttons(in: its, named: ScreenControlVocabulary.pause.union(ScreenControlVocabulary.unmute)).isEmpty
            || its.contains { element in
                element.role == .slider && ScreenControlVocabulary.mentions(ScreenControlVocabulary.volumeWords, in: ScreenIntentResolver.names(of: element))
                    && element.value.flatMap(Double.init) == 0
            }
    }
}
