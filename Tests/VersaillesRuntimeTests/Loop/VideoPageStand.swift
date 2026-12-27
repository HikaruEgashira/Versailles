import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Time that passes only by being waited for: every short wait is over at once, and what plays has played that long.
final class PassingTime: @unchecked Sendable {
    private let lock = NSLock()
    private let start = ContinuousClock.now
    private var offset = Duration.zero

    var elapsed: Duration { lock.withLock { offset } }
    func pass(_ time: Duration) { lock.withLock { offset += time } }

    var source: TextModelWaitClock {
        TextModelWaitClock(
            now: { [self] in lock.withLock { start.advanced(by: offset) } },
            sleep: { [self] deadline in
                let isShort = lock.withLock { () -> Bool in
                    let wake = start.duration(to: deadline)
                    guard wake - offset <= .seconds(1) else { return false }
                    offset = max(offset, wake)
                    return true
                }
                // A limit of the whole turn is never what a test here is about.
                guard isShort else { return try await Task.sleep(for: .seconds(3_600)) }
                await Task.yield()
                try Task.checkCancellation()
            })
    }
}

/// How the two browsers show a plain `<video controls>` to accessibility, in two languages.
struct VideoBrowser: Sendable, CustomTestStringConvertible {
    enum Kind: Sendable { case safari, chrome }
    let kind: Kind
    let english: Bool

    static let all = [VideoBrowser(kind: .safari, english: false), .init(kind: .safari, english: true),
                      .init(kind: .chrome, english: false), .init(kind: .chrome, english: true)]

    var testDescription: String { "\(kind) \(english ? "en" : "pt")" }
    var app: AppRef {
        kind == .safari ? AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 101) : AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 102)
    }
    var play: String { english ? "Play" : "Reproduzir" }
    var pause: String { english ? "Pause" : "Pausar" }
    var enterFullScreen: String { english ? "Enter Full Screen" : "Entrar em tela cheia" }
    var exitFullScreen: String { english ? "Exit Full Screen" : "Sair da tela cheia" }

    /// "10 minutes, 27 seconds"; past an hour only the two largest units, "1 hour, 2 minutes".
    func inWords(_ seconds: Int) -> String {
        let units = [(seconds / 3600, "hora", "hour"), (seconds / 60 % 60, "minuto", "minute"), (seconds % 60, "segundo", "second")]
        let said = units.drop { $0.0 == 0 }.prefix(2).filter { $0.0 > 0 }.map { "\($0.0) \(english ? $0.2 : $0.1)\($0.0 == 1 ? "" : "s")" }
        guard !said.isEmpty else { return english ? "0 seconds" : "0 segundo" }
        return said.joined(separator: english ? ", " : " e ")
    }

    static func clock(_ seconds: Int) -> String { "\(seconds / 60):" + (seconds % 60 < 10 ? "0" : "") + "\(seconds % 60)" }

    /// The player at `frame`, with its controls. Safari's bar has no name, ends at 1, and says in words only how much went by; the times beside it say
    /// what they are. Chrome's says its name and counts in seconds.
    func player(_ id: String, _ frame: Rect, second: Int, of total: Int, playing: Bool, shows: Bool, fullScreen: Bool) -> [ScreenElement] {
        let foot = frame.maxY - 30
        func control(_ name: String, _ role: ElementRole, _ label: String?, x: Double, width: Double, value: String? = nil) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: "\(id)-\(name)"), role: role, rawRole: role == .slider ? "AXSlider" : role == .button ? "AXButton" : "AXStaticText",
                          label: label, value: value, frame: Rect(x: frame.minX + x, y: foot, width: width, height: 16), isEnabled: true,
                          actions: role == .button ? ["AXPress"] : [], depth: 4, app: app)
        }
        var surface = ScreenElement(id: ElementID(rawValue: id), role: .group, rawRole: "AXGroup", frame: frame, isEnabled: true, depth: 3, app: app)
        surface.subrole = "AXVideo"
        guard shows else { return [surface] }
        let barWidth = frame.size.width - 260
        let button = control("play", .button, playing ? pause : play, x: 10, width: 30)
        let full = control("full", .button, fullScreen ? exitFullScreen : enterFullScreen, x: frame.size.width - 40, width: 30)
        switch kind {
        case .safari:
            var bar = control("bar", .slider, nil, x: 110, width: barWidth, value: String(Double(second) / Double(total)))
            (bar.valueDescription, bar.minValue, bar.maxValue) = (inWords(second), 0, 1)
            let left = total - second
            return [surface, button,
                    control("elapsed", .staticText, nil, x: 50, width: 50, value: (english ? "Elapsed: " : "Decorrido: ") + inWords(second)), bar,
                    control("remaining", .staticText, nil, x: 120 + barWidth, width: 50, value: (english ? "Remaining: " : "Restante: ") + inWords(left)), full]
        case .chrome:
            var bar = control("bar", .slider, english ? "video time scrubber" : "barra de progressão de vídeo", x: 110, width: barWidth, value: String(second))
            (bar.valueDescription, bar.minValue, bar.maxValue) = ((english ? "elapsed time: " : "tempo decorrido: ") + Self.clock(second), 0, Double(total))
            return [surface, button, bar, full]
        }
    }

    func page(_ title: String, _ elements: [ScreenElement]) -> AccessibilitySnapshot {
        let window = ScreenElement(id: ElementID(rawValue: "window"), role: .window, rawRole: "AXWindow", label: title, frame: Rect(x: 0, y: 0, width: 1_300, height: 900),
                                   isEnabled: true, depth: 0, app: app)
        let address = ScreenElement(id: ElementID(rawValue: "address"), role: .textField, rawRole: "AXTextField", label: english ? "Address" : "Endereço",
                                    value: "localhost", frame: Rect(x: 100, y: 30, width: 700, height: 28), isEnabled: true, depth: 1, app: app)
        let web = ScreenElement(id: ElementID(rawValue: "web"), role: .other, rawRole: "AXWebArea", label: title, frame: Rect(x: 0, y: 80, width: 1_300, height: 820),
                                isEnabled: true, isFocused: true, depth: 1, app: app)
        return AccessibilitySnapshot(app: app, windowTitle: title, elements: [window, address, web] + elements, capturedAt: Date(timeIntervalSince1970: 1_000),
                                     focusedElement: web.id)
    }

    func link(_ id: String, _ label: String, _ frame: Rect) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: .link, rawRole: "AXLink", label: label, frame: frame, isEnabled: true, actions: ["AXPress"], depth: 4, app: app)
    }

    func text(_ id: String, _ value: String, _ frame: Rect) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: .staticText, rawRole: "AXStaticText", value: value, frame: frame, isEnabled: true, depth: 4, app: app)
    }
}

/// A page with one player, or two, or the list of videos that opens it. What was done to it is written down, and it answers as such a page does.
actor VideoStand: Observer {
    struct Page: Sendable {
        var browser: VideoBrowser
        /// The list first; a click on a video opens its player.
        var isList = false
        var second = 0
        var total = 632
        var plays = true
        /// Another player on the page, smaller, and whether it plays.
        var another: Bool?
        /// What a page that opened takes to have its player, and whether it starts by itself.
        var takes: Duration = .zero
        var startsByItself = true
        /// What a key does here: Space may scroll the page, and an arrow moves by so many seconds.
        var spacePauses = false
        var arrow = 5
        /// Whether the controls do what they say.
        var obeys = true
        /// In sight only under the pointer.
        var hidesControls = false
        /// The media key goes to what else sounds.
        var keyReachesIt = true
        /// Its button has one name for good: true for the one that plays. Whether it says that it is down, as a page does with `aria-pressed`.
        var alwaysSaysPlay: Bool?
        var saysItIsDown = false
        /// Whether it has a bar and a time.
        var tellsTime = true
        /// How long its sound stays open after a pause.
        var soundStays: Duration = .zero
        /// For how long after something is done to it the readings have the page and place nothing of it.
        var isUnreadFor: Duration = .zero
    }

    private(set) var page: Page
    private let time: PassingTime
    private var since: Duration = .zero
    private var arrives: Duration = .zero
    private var hovers = false
    private(set) var isFullScreen = false
    private(set) var anotherPlays: Bool
    private(set) var done: [String] = []

    static let frame = Rect(x: 0, y: 140, width: 960, height: 540)
    static let title = "Gato astronauta aprende a miar em órbita"

    init(_ page: Page, time: PassingTime) { (self.page, self.time, anotherPlays) = (page, time, page.another == true) }

    var isThere: Bool { !page.isList && time.elapsed >= arrives }
    var plays: Bool { page.plays }
    var isList: Bool { page.isList }
    var sounds: Bool { isThere && (page.plays || stoppedAt.map { time.elapsed - $0 < page.soundStays } == true) }
    private var stoppedAt: Duration?
    /// Readings since the last thing done to the page, and how long after it the last one was.
    private(set) var readings = 0
    private var doneAt: Duration = .zero
    private(set) var readAfter: Duration = .zero
    /// What happens during the first reading after something was done.
    private var meanwhile: (@Sendable () async -> Void)?
    private var isUnderWay: Task<Void, Never>?
    func whenDone(_ meanwhile: @escaping @Sendable () async -> Void) { self.meanwhile = meanwhile }
    func meanwhileIsOver() async { await isUnderWay?.value }
    var second: Int {
        guard page.plays, time.elapsed > max(since, arrives) else { return page.second }
        return min(page.second + Int((time.elapsed - max(since, arrives)) / .seconds(1)), page.total)
    }

    private func move(to second: Int) { (page.second, since) = (min(max(second, 0), page.total), time.elapsed) }
    private func toggle() {
        move(to: second)
        page.plays.toggle()
        stoppedAt = page.plays ? nil : time.elapsed
    }

    func act(_ action: Action) {
        (readings, doneAt, readAfter) = (0, time.elapsed, .zero)
        switch action {
        case .moveMouse: hovers = true
        case let .wait(milliseconds): time.pass(.milliseconds(milliseconds))
        case let .performElementAction(id, _), let .click(.element(id), _, _): press(id.rawValue)
        case let .click(.point(point), _, _):
            done.append("bar")
            let start = Self.frame.minX + 110, width = Self.frame.size.width - 260
            if page.obeys, isThere, point.x >= start, point.x <= start + width { move(to: Int(((point.x - start) / width * Double(page.total)).rounded())) }
        case ScreenIntentResolver.mediaKey:
            done.append("media key")
            if page.keyReachesIt, isThere { toggle() }
        case let .press(combo):
            done.append("key \(combo.key)")
            guard isThere else { return }
            if combo == Self.space, page.spacePauses { toggle() }
            if combo == Self.right { move(to: second + page.arrow) }
        default: done.append("other")
        }
    }

    static let space = key("press space"), right = key("press right")
    private static func key(_ line: String) -> KeyCombo? { if case let .press(combo)? = Action(line: line) { combo } else { nil } }

    private func press(_ id: String) {
        done.append(id)
        if page.isList {
            guard id == "title0" || id == "cover0" else { return }
            (page.isList, page.plays, page.second, hovers) = (false, page.startsByItself, 0, false)
            arrives = time.elapsed + page.takes
            since = arrives
        } else if page.obeys, id == "video-play" {
            toggle()
        } else if page.obeys, id == "video-full" {
            isFullScreen.toggle()
        } else if id == "another-play" {
            anotherPlays.toggle()
        }
    }

    var snapshot: AccessibilitySnapshot {
        var screen = placed
        if !done.isEmpty, time.elapsed - doneAt < page.isUnreadFor, let web = screen.elements.firstIndex(where: { $0.rawRole == "AXWebArea" }) {
            for index in screen.elements.indices where index > web { screen.elements[index].frame = nil }
        }
        return screen
    }

    private var placed: AccessibilitySnapshot {
        let browser = page.browser
        if page.isList {
            let titles = [Self.title, "Pão de ervas sem sovar em vinte minutos", "Como montar um telescópio caseiro", "O jardim que cresce na janela",
                          "Gatos que odeiam segunda-feira", "Dez dobraduras fáceis de papel"]
            return browser.page(browser.english ? "Home" : "Início", titles.enumerated().flatMap { index, title in
                let x = 24.0 + Double(index % 3) * 320, y = 160.0 + Double(index / 3) * 230
                return [browser.link("cover\(index)", browser.inWords(300 + index * 61), Rect(x: x, y: y, width: 300, height: 169)),
                        browser.link("title\(index)", title, Rect(x: x, y: y + 172, width: 300, height: 20)),
                        browser.link("channel\(index)", "Canal \(index)", Rect(x: x, y: y + 196, width: 140, height: 16))]
            })
        }
        guard isThere else { return browser.page(Self.title, []) }
        let shows = !page.hidesControls || hovers || !page.plays
        var elements = browser.player("video", Self.frame, second: second, of: page.total, playing: page.plays, shows: shows, fullScreen: isFullScreen)
        if let name = page.alwaysSaysPlay, let at = elements.firstIndex(where: { $0.id.rawValue == "video-play" }) {
            elements[at].label = name ? browser.play : browser.pause
            if page.saysItIsDown { (elements[at].role, elements[at].value) = (.checkbox, page.plays ? "1" : "0") }
        }
        if !page.tellsTime { elements.removeAll { ["video-bar", "video-elapsed", "video-remaining"].contains($0.id.rawValue) } }
        elements.append(browser.text("name", Self.title, Rect(x: 20, y: 700, width: 600, height: 24)))
        if page.another != nil {
            elements += browser.player("another", Rect(x: 980, y: 140, width: 304, height: 171), second: 12, of: 90, playing: anotherPlays, shows: true, fullScreen: false)
        }
        return browser.page(Self.title, elements)
    }

    private func reading() -> ObservationUpdate {
        (readings, readAfter) = (readings + 1, time.elapsed - doneAt)
        return ObservationUpdate(snapshot: snapshot, generation: 1)
    }
    func currentObservation() async throws -> ObservationUpdate { reading() }
    func reobserve(after action: Action) async throws -> ObservationUpdate {
        // Nothing settled any sooner.
        time.pass(.milliseconds(450))
        return reading()
    }
    func readNow() async throws -> ObservationUpdate {
        if !done.isEmpty, let meanwhile {
            self.meanwhile = nil
            let task = Task { await meanwhile() }
            isUnderWay = task
            // The reading comes back only after it.
            await task.value
        }
        return reading()
    }
}

/// A request said to that page, with the app's own decisions. What the model would do is given, and every call of it counted.
struct VideoSession {
    private struct Sound: MediaPlaybackProbing {
        let stand: VideoStand
        let elsewhere: Bool
        let isKnown: Bool
        func isAudioPlaying() async -> Bool? { isKnown ? await stand.sounds || elsewhere : nil }
        func isAnySoundPlaying() async -> Bool? { await isAudioPlaying() }
    }

    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        var all: [String] { lock.withLock { lines } }
        func add(_ line: String) { lock.withLock { lines.append(line) } }
    }

    struct Outcome: Sendable {
        var done: [String]
        var second: Int
        var plays: Bool
        var isList: Bool
        var isFullScreen: Bool
        var anotherPlays: Bool
        /// Requests that reached the model, and rounds after the first.
        var asked: Int
        var errors: [String]
        var shown: [String]
        var took: Duration
        /// Readings after the last thing that was done, and how long after it the last one was.
        var readings: Int
        var after: Duration
        var lines: [String]
    }

    /// The app's own router; what is asked of a model is written down.
    private struct Router: TurnRouter, ScreenlessRouting, LeftoverRouting {
        let engine: TurnRouterEngine
        let model: [PlannedStep]?
        let asked: Lines
        let locksAfterOpening: VideoStand?

        func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed { engine.screenNeed(transcript, context: context) }
        func settles(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
            engine.settles(transcript, on: snapshot, context: context)
        }
        func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
            engine.needsNoModel(transcript, on: snapshot, context: context)
        }
        func hasLocalPath(_ transcript: Transcript) -> Bool { engine.hasLocalPath(transcript) }
        func warmUp() async {}
        func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
        func cancelSpeculation() async {}
        func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
            if let locksAfterOpening, await locksAfterOpening.isThere { throw ScreenOutOfReach.locked }
            if let model { return .planner(stream: makePlannedStream(model)) }
            let route = try await engine.route(transcript: transcript, context: context)
            if case .planner = route { asked.add("planner") }
            return route
        }
        func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
            asked.add("round")
            return makePlannedStream([.control(.done)])
        }
    }

    /// `model`: the steps it answers with, for a request that goes to it whatever the app would have decided.
    static func say(
        _ text: String, _ page: VideoStand.Page, model: [Action]? = nil, soundElsewhere: Bool = false, soundIsKnown: Bool = true,
        locksAfterOpening: Bool = false, then next: String? = nil
    ) async -> Outcome {
        let time = PassingTime(), stand = VideoStand(page, time: time), engine = TurnRouterEngine(), asked = Lines(), lines = Lines(), overlay = LoopFakeOverlay()
        let steps = (model ?? []).map { PlannedStep.action(LoopTestFixtures.step($0)) } + [.control(.done)]
        let router = Router(engine: engine, model: model == nil ? nil : steps, asked: asked, locksAfterOpening: locksAfterOpening ? stand : nil)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: FakeStepGate(),
                executor: FakeStepExecutor(customHandler: { step in
                    await stand.act(step.action)
                    return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                }),
                observer: stand, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                diagnostics: { lines.add($0) }, mediaPlayback: Sound(stand: stand, elsewhere: soundElsewhere, isKnown: soundIsKnown)),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            timeSource: time.source)
        if let next {
            // Said, and done, before the first reading behind the press comes back.
            await stand.whenDone { await coordinator.runTurn(transcript: LoopTestFixtures.asked(next)) }
        }
        await coordinator.runTurn(transcript: LoopTestFixtures.asked(text))
        await stand.meanwhileIsOver()
        let took = time.elapsed, readings = await stand.readings, after = await stand.readAfter
        await coordinator.stop()
        let states = await overlay.states
        return await Outcome(
            done: stand.done, second: stand.second, plays: stand.plays, isList: stand.isList, isFullScreen: stand.isFullScreen, anotherPlays: stand.anotherPlays,
            asked: asked.all.count, errors: states.filter { $0.0 == .error }.compactMap(\.1), shown: states.compactMap(\.1), took: took, readings: readings, after: after, lines: lines.all)
    }
}
