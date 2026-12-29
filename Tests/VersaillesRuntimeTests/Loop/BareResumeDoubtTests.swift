import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Continua" and "toca" where the name of the button, the sound or what was paused before say one thing and the player another.
@Suite("Going on, said alone, where the clues disagree", .timeLimit(.minutes(5)))
struct BareResumeDoubtTests {
    static let words = ["continua", "toca", "continue"]

    private static func leftAlone(_ did: VideoSession.Outcome, said: String = SpokenMessages.alreadyPlaying()) -> Bool {
        did.done.isEmpty && did.plays && did.errors.isEmpty
            && did.lines.contains { $0.contains("actions=[answer] chars=\(said.count)") }
    }

    @Test("a video that plays behind a button called Play for good is not stopped", arguments: VideoBrowser.all, [false, true])
    func oneNameForPlaying(browser: VideoBrowser, saysItIsDown: Bool) async {
        for text in Self.words {
            let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: true, alwaysSaysPlay: true, saysItIsDown: saysItIsDown))
            #expect(Self.leftAlone(did), "\(text) \(did)")
        }
    }

    @Test("with no time to read, one that sounds is left as it is", arguments: VideoBrowser.all)
    func noTime(browser: VideoBrowser) async {
        let did = await VideoSession.say("continua", .init(browser: browser, second: 60, plays: true, alwaysSaysPlay: true, tellsTime: false))
        #expect(Self.leftAlone(did, said: SpokenMessages.pauseUnknown()), "\(did)")
    }

    @Test("the button that says it is down says so with no sound either", arguments: VideoBrowser.all)
    func downAndSilent(browser: VideoBrowser) async {
        let did = await VideoSession.say("continua", .init(browser: browser, second: 60, plays: true, alwaysSaysPlay: true, saysItIsDown: true, muted: true))
        #expect(Self.leftAlone(did), "\(did)")
    }

    @Test("a stopped clock cannot prove a pause while something else sounds", arguments: VideoBrowser.all, [nil, true] as [Bool?])
    func stoppedWithSoundElsewhere(browser: VideoBrowser, oneName: Bool?) async {
        for text in Self.words {
            let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: false, alwaysSaysPlay: oneName, barSaysTheWhole: true), soundElsewhere: true)
            #expect(did.done.isEmpty && !did.plays && did.errors.isEmpty && did.answers == [SpokenMessages.pauseUnknown()], "\(text) \(did)")
        }
    }

    @Test("after a pause by voice it goes on, its sound still open or not", arguments: VideoBrowser.all, [Duration.zero, .seconds(5)])
    func afterAPause(browser: VideoBrowser, soundStays: Duration) async {
        for text in Self.words {
            let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: true, soundStays: soundStays, barSaysTheWhole: true), after: ["pausa o vídeo"])
            #expect(did.done == ["video-play", "video-play"] && did.plays && did.errors.isEmpty, "\(text) \(did)")
        }
    }

    @Test(arguments: VideoBrowser.all)
    func shortPauseRecordsTheButton(browser: VideoBrowser) async {
        let did = await VideoSession.say(browser.english ? "continue" : "continua",
                                         .init(browser: browser, second: 60, plays: true, soundStays: .seconds(8)),
                                         after: [browser.english ? "pause" : "pausa"])
        #expect(did.done == ["video-play", "video-play"] && did.plays && did.errors.isEmpty)
        let playing = await VideoStand(.init(browser: browser, second: 60), time: PassingTime()).snapshot
        let previous = PauseButton(on: playing, named: ScreenControlVocabulary.pause)
        // The sound of the video is still open: the button recorded at the pause says it all the same.
        #expect(await VideoStand.Page(browser: browser, second: 60, plays: false).settledAtOnce(audioPlaying: true, previous: previous)
            == .stopped(ElementID(rawValue: "video-play")))
    }

    @Test(arguments: VideoBrowser.all)
    func aPressByNameCanProveThePause(browser: VideoBrowser) async {
        let screen = await VideoStand(.init(browser: browser, second: 60), time: PassingTime()).snapshot
        let id = ElementID(rawValue: "video-play")
        let click = Action.click(target: .element(id), button: .left, count: 1)
        for action in [click, .performElementAction(id, name: "AXPress")] {
            let pause = PendingPause()
            pause.pressed(.performElementAction(ElementID(rawValue: "other"), name: "AXPress"), target: nil, on: screen)
            #expect(pause.previousButton == nil)
            pause.pressed(action, target: nil, on: screen)
            #expect(pause.previousButton != nil)
            let did = await state(.init(browser: browser, second: 60, plays: false), sound: true, previous: pause.previousButton)
            #expect(did == (Self.button, .zero, 0))
        }
    }

    // MARK: - What it takes to say it is stopped

    private actor Reads {
        private(set) var count = 0
        func add() { count += 1 }
    }

    private func state(_ page: VideoStand.Page, sound: Bool?, age: Duration = .zero, previous: PauseButton? = nil,
                       edit: (inout AccessibilitySnapshot) -> Void = { _ in })
        async -> (VideoPlayback, waited: Duration, reads: Int) {
        let time = PassingTime(), stand = VideoStand(page, time: time), reads = Reads()
        var first = await stand.snapshot
        time.pass(age)
        let start = time.elapsed
        edit(&first)
        let state = await VideoPlayback.read(on: first, audioPlaying: sound, system: .mac, clock: time.source, previous: previous, read: {
            await reads.add()
            return await stand.snapshot
        })
        return (state, time.elapsed - start, await reads.count)
    }

    private static let button = VideoPlayback.stopped(ElementID(rawValue: "video-play"))

    /// No wait and no reading stands between the words and the press: the common case.
    @Test(arguments: VideoBrowser.all, [false, true])
    func atOnce(browser: VideoBrowser, declared: Bool) async {
        let playing = await VideoStand(.init(browser: browser, second: 60), time: PassingTime()).snapshot
        let previous = declared ? nil : PauseButton(on: playing, named: ScreenControlVocabulary.pause)
        let did = await state(.init(browser: browser, second: 60, plays: false, alwaysSaysPlay: declared ? true : nil, saysItIsDown: declared),
                              sound: declared ? true : false, previous: previous)
        #expect(did == (Self.button, .zero, 0), "\(did)")
    }

    /// Silent, but the player says it is muted: its silence proves nothing.
    @Test(arguments: VideoBrowser.all, [false, true])
    func aMutedPlayerWithAStationaryClockIsUnproven(browser: VideoBrowser, byTheVolume: Bool) async {
        let knob = ScreenElement(id: ElementID(rawValue: "knob"), role: .slider, rawRole: "AXSlider", label: "Volume", value: "0",
                                 frame: Rect(x: 60, y: VideoStand.frame.maxY - 60, width: 40, height: 10), isEnabled: true, depth: 4, app: browser.app)
        let did = await state(.init(browser: browser, second: 60, plays: false, barSaysTheWhole: true, offersSound: !byTheVolume), sound: false) {
            if byTheVolume { $0.elements.append(knob) }
        }
        #expect(did.0 == .unproven && did.waited == PlayerGoal.longEnough, "\(did)")
    }

    /// The reading of the start of the request is one end of the proof: nothing of what went by is waited for again.
    @Test(arguments: VideoBrowser.all, [(Duration.zero, Duration.milliseconds(1_200)), (.milliseconds(900), .milliseconds(300)), (.seconds(3), .zero)])
    func whatWentByIsNotWaitedForAgain(browser: VideoBrowser, times: (age: Duration, waited: Duration)) async {
        let did = await state(.init(browser: browser, second: 60, plays: false, barSaysTheWhole: true), sound: nil, age: times.age)
        // A date holds no exact fraction of a second.
        #expect(did.0 == .unproven && abs((did.waited - times.waited) / .milliseconds(1)) < 1, "\(did)")
    }

    @Test(arguments: VideoBrowser.all)
    func oneThatWentOnSinceTheStartPlays(browser: VideoBrowser) async {
        let did = await state(.init(browser: browser, second: 60, alwaysSaysPlay: true, muted: true, offersSound: true), sound: false, age: .seconds(3))
        #expect(did == (.playing, .zero, 1), "\(did)")
    }

    @Test(arguments: VideoBrowser.all)
    func anOldBarThatStandsProvesNothing(browser: VideoBrowser) async {
        let did = await state(.init(browser: browser, second: 60, alwaysSaysPlay: true, barStaysOld: true), sound: true, age: .seconds(3))
        #expect(did == (.unproven, .zero, 1), "\(did)")
    }

    /// A video with no visible play button cannot be resumed safely.
    @Test(arguments: VideoBrowser.all, [true, false])
    func withNoButtonInSightThereIsNoPress(browser: VideoBrowser, sound: Bool) async throws {
        var screen = browser.page("Vídeo", browser.player("video", VideoStand.frame, second: 60, of: 600, playing: false, shows: false, fullScreen: false))
        screen.elements.removeAll { $0.role == .button }
        var context = RouterSessionContext(sessionOpen: true, audioPlaying: sound ? nil : false)
        context.openPlayer = .open
        let decision = try await TurnRouterEngine().route(
            transcript: LoopTestFixtures.transcript("continua"), snapshot: screen, screenImage: nil, context: context, speculated: nil)
        guard case let .planned(stream, _) = decision else { Issue.record("\(decision)"); return }
        var said: String?
        for try await step in stream {
            if case let .control(.answer(answer)) = step { said = answer.text }
        }
        #expect(said == SpokenMessages.pauseUnknown())
    }

    // MARK: - What was paused

    private actor Speakers: MediaPlaybackProbing {
        var playing: Bool
        init(_ playing: Bool) { self.playing = playing }
        func set(_ playing: Bool) { self.playing = playing }
        func toggle() { playing.toggle() }
        func isAudioPlaying() -> Bool? { playing }
        func isAnySoundPlaying() -> Bool? { playing }
    }

    private static let blank = AccessibilitySnapshot(
        app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 101), windowTitle: "Página",
        elements: [ScreenElement(id: ElementID(rawValue: "window"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 900, height: 600), depth: 0)],
        capturedAt: Date(timeIntervalSince1970: 0))

    private static let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 7)
    private static let spotify = AppRef(bundleID: "com.spotify.client", name: "Spotify", pid: 8)

    /// The whole loop on a page with no video, and how many times the key went.
    private struct Desk {
        let speakers: Speakers
        let applications: FakeApplicationController
        let harness: LoopTestHarness

        init(sound: Bool, running: [AppRef], deferResume: Bool = false, system: HostSystem = .mac) {
            let engine = TurnRouterEngine(), speakers = Speakers(sound)
            self.speakers = speakers
            applications = FakeApplicationController(runningApplications: running)
            harness = LoopTestHarness(
                observer: FakeObserver(snapshot: BareResumeDoubtTests.blank),
                router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) }),
                executor: FakeStepExecutor(customHandler: { step in
                    if deferResume, step.resumesAPause != nil {
                        return ActionExecutionResult(step: step, outcome: .cancelled, duration: .zero, effectApplied: false)
                    }
                    if step.action == ScreenIntentResolver.mediaKey { await speakers.toggle() }
                    return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                }),
                mediaPlayback: speakers, applications: applications, system: system)
        }

        func say(_ text: String) async -> Int {
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked(text))
            return await harness.executor.executedSteps.filter { $0.action == ScreenIntentResolver.mediaKey }.count
        }
    }

    /// Music in a tab of a browser, which no player tells of.
    @Test(arguments: ["continua", "toca", "continue"])
    func theKeyResumesOnlyOnce(text: String) async {
        let desk = Desk(sound: true, running: [Self.chrome])
        #expect(await desk.say("pausa a música") == 1)
        #expect(await desk.say(text) == 2)
        // The music ended: the old pause is no reason for another press.
        await desk.speakers.set(false)
        #expect(await desk.say(text) == 2)
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: ["continua", "toca"])
    func aKeyThatPlayedIsNoPause(text: String) async {
        let desk = Desk(sound: false, running: [Self.chrome])
        let keys = await desk.say("toca a música")
        await desk.speakers.set(false)
        #expect(keys == 1)
        #expect(await desk.say(text) == keys)
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: ["continua", "continue", "toca"], [true, false])
    func aProgramClosedTookThePauseWithIt(text: String, isAPlayer: Bool) async throws {
        let played = isAPlayer ? Self.spotify : Self.chrome
        let desk = Desk(sound: true, running: isAPlayer ? [Self.spotify, Self.chrome] : [Self.chrome])
        #expect(await desk.say("pausa a música") == 1)
        try await desk.applications.quit(played, launchedSince: .distantPast)
        #expect(await desk.say(text) == 1)
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: ["continua", "toca"])
    func nothingKnownOpenHoldsNoPause(text: String) async {
        let desk = Desk(sound: true, running: [])
        #expect(await desk.say("pausa a música") == 1)
        #expect(await desk.say(text) == 1)
        await desk.harness.coordinator.stop()
    }

    private actor Playing: PlayerTelling {
        func openPlayer() -> OpenPlayer? { .playing }
        func play() -> PlayResult { .alreadyPlaying }
    }

    @Test(arguments: ["continua", "continue"], [1_799, 1_800, 1_801])
    func thePauseLastsThirtyMinutes(text: String, seconds: Int) async {
        let desk = Desk(sound: true, running: [Self.chrome])
        #expect(await desk.say(text == "continue" ? "pause the music" : "pausa a música") == 1)
        desk.harness.time.advance(by: .seconds(seconds))
        #expect(await desk.say(text) == (seconds <= 1_800 ? 2 : 1))
        if seconds > 1_800 { #expect(await desk.harness.overlay.answers.last?.text == SpokenMessages.pauseUnknown()) }
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: ["continua", "continue"], [HostSystem.mac, .windows, .linux])
    func aRepeatedPauseWithNoEffectKeepsThePause(text: String, system: HostSystem) async {
        let browser = switch system {
        case .mac: Self.chrome
        case .windows: AppRef(bundleID: "chrome.exe", name: "Chrome", pid: 7)
        case .linux: AppRef(bundleID: "google-chrome", name: "Google Chrome", pid: 7)
        }
        let desk = Desk(sound: true, running: [browser], system: system)
        let pause = text == "continue" ? "pause the music" : "pausa a música"
        let barePause = text == "continue" ? "pause" : "pausa"
        #expect(await desk.say(pause) == 1)
        #expect(await desk.say(pause) == 1)
        #expect(await desk.say(barePause) == 1)
        #expect(await desk.say(text) == 2)
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: ["continua", "continue"])
    func anotherMediaRequestThatActsSpendsThePause(text: String) async {
        let desk = Desk(sound: true, running: [Self.chrome])
        let pause = text == "continue" ? "pause the music" : "pausa a música"
        let next = text == "continue" ? "next song" : "próxima música"
        #expect(await desk.say(pause) == 1)
        _ = await desk.say(next)
        #expect(await desk.say(text) == 1)
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: ["continua", "continue"])
    func aBriefSoundDoesNotSpendThePause(text: String) async {
        let desk = Desk(sound: true, running: [Self.chrome])
        #expect(await desk.say(text == "continue" ? "pause the music" : "pausa a música") == 1)
        desk.harness.time.advance(by: .seconds(16))
        await desk.speakers.set(true)
        #expect(await desk.say(text) == 1)
        await desk.speakers.set(false)
        #expect(await desk.say(text) == 2)
        await desk.speakers.set(false)
        #expect(await desk.say(text) == 2)
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: ["continua", "continue"], [1_000, 3_000, 5_000, 8_000, 10_060, 12_072, 12_073])
    func theAudioOutputCanStayOpenAfterTheKey(text: String, milliseconds: Int) async {
        let desk = Desk(sound: true, running: [Self.chrome])
        #expect(await desk.say(text == "continue" ? "pause" : "pausa") == 1)
        desk.harness.time.advance(by: .milliseconds(milliseconds))
        await desk.speakers.set(true)
        #expect(await desk.say(text) == (milliseconds <= 12_072 ? 2 : 1))
        await desk.speakers.set(false)
        #expect(await desk.say(text) == 2)
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: ["continua", "continue"])
    func silenceEndsTheGracePeriodEvenIfNoKeyWentOut(text: String) async {
        let desk = Desk(sound: true, running: [Self.chrome], deferResume: true)
        #expect(await desk.say(text == "continue" ? "pause" : "pausa") == 1)
        #expect(await desk.say(text) == 2)
        await desk.speakers.set(true)
        #expect(await desk.say(text) == 2)
        await desk.speakers.set(false)
        #expect(await desk.say(text) == 3)
        await desk.harness.coordinator.stop()
    }

    @Test(arguments: VideoBrowser.all)
    func aVisiblePauseButtonRulesOutTheKey(browser: VideoBrowser) async throws {
        let screen = await VideoStand(.init(browser: browser, second: 60), time: PassingTime()).snapshot
        let pause = PendingPause()
        let now = ContinuousClock.now
        pause.keep([screen.app.pid], at: now, heard: true)
        var context = RouterSessionContext(sessionOpen: true, audioPlaying: true)
        context.mediaKeyPause = pause.held(open: [screen.app.pid], player: nil, now: { now })
        #expect(context.mediaKeyPause?.allows(true) == true)
        let decision = try await TurnRouterEngine().route(transcript: LoopTestFixtures.transcript(browser.english ? "continue" : "continua"),
                                                          snapshot: screen, screenImage: nil, context: context, speculated: nil)
        guard case let .planned(stream, _) = decision else { Issue.record("Expected no key"); return }
        var said: String?
        for try await step in stream {
            if case let .control(.answer(answer)) = step { said = answer.text }
        }
        #expect(said == SpokenMessages.alreadyPlaying())
    }

    @Test func aMissingProgramReadingBlocksOnlyThatAttempt() {
        let pause = PendingPause()
        let now = ContinuousClock.now
        pause.keep([7], at: now, heard: true)
        let failed = pause.held(open: nil, player: nil, now: { now })
        #expect(failed?.isCurrent == false)
        let retry = pause.held(open: [7], player: nil, now: { now })
        #expect(failed?.take() == false)
        #expect(retry?.allows(true) == true)
        #expect(retry?.take() == true)
    }

    @Test func onlyTheLatestAttemptCanUseThePause() throws {
        let pause = PendingPause()
        let now = ContinuousClock.now
        pause.keep([7], at: now)
        func held() -> MediaKeyPause? { pause.held(open: [7], player: nil, now: { now }) }
        let first = try #require(held())
        let second = try #require(held())
        #expect(!first.take())
        #expect(second.take())
        #expect(!second.take())
        #expect(held() == nil)
    }

    private struct CancelAtSilence: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? {
            withUnsafeCurrentTask { $0?.cancel() }
            return false
        }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    enum Change: CaseIterable { case none, closed, sounds, unknown, playerPlays, expired, anotherRequest, cancelled }

    @Test(arguments: ["continua", "continue"], Change.allCases)
    func checkAgainAtTheKey(text: String, change: Change) async throws {
        let desk = Desk(sound: true, running: [Self.blank.app, Self.chrome], deferResume: true)
        let pause = text == "continue" ? "pause the music" : "pausa a música"
        #expect(await desk.say(pause) == 1)
        desk.harness.time.advance(by: .seconds(1_800))
        #expect(await desk.say(text) == 2)
        guard let step = await desk.harness.executor.executedSteps.last, step.resumesAPause != nil else {
            Issue.record("Expected a resume of the app's own pause")
            await desk.harness.coordinator.stop()
            return
        }
        if change == .closed { try await desk.applications.quit(Self.chrome, launchedSince: .distantPast) }
        if change == .expired { desk.harness.time.advance(by: .milliseconds(1)) }
        if change == .anotherRequest { _ = await desk.say(pause) }
        var page = Self.blank.elements[0]
        page.app = Self.blank.app
        let input = FakeInputDriver()
        let executor = ActionExecutor(
            input: input, applications: desk.applications, accessibility: FakeAccessibilityReader(snapshots: [Self.blank], frontmost: Self.blank.app),
            players: change == .playerPlays ? Playing() : nil, mediaPlayback: change == .cancelled ? CancelAtSilence() :
                (change == .unknown ? nil : FakeMediaPlayback(playing: change == .sounds)))
        let result = await executor.executeStep(step, approvedTarget: page)
        #expect(input.recordedPrimitives().count == (change == .none ? 1 : 0))
        #expect(result.effectApplied == (change == .none))
        if change == .cancelled { #expect(step.resumesAPause?.isCurrent == true) }
        if [.unknown, .sounds, .cancelled].contains(change) {
            #expect(await desk.say(text) == 3)
            #expect(step.resumesAPause?.take() == false)
        } else if change == .playerPlays || change == .none {
            #expect(await desk.say(text) == 2)
        }
        await desk.harness.coordinator.stop()
    }

    private func route(_ text: String, sound: Bool, player: OpenPlayer) async throws -> (keys: Int, said: String?, asksThePlayer: Bool) {
        var context = RouterSessionContext(sessionOpen: true, audioPlaying: sound)
        context.openPlayer = player
        context.mediaKeyPause = MediaKeyPause(programs: [7]) { _ in true }
        let decision = try await TurnRouterEngine().route(
            transcript: LoopTestFixtures.transcript(text), snapshot: Self.blank, screenImage: nil, context: context, speculated: nil)
        switch decision {
        case let .steps(steps, _, _): return (steps.count, nil, steps.contains(where: \.resumesAPlayer))
        case let .planned(stream, _):
            for try await step in stream {
                if case let .control(.answer(answer)) = step { return (0, answer.text, false) }
            }
            return (0, nil, false)
        default: return (0, nil, false)
        }
    }

    /// What a player says of itself comes before what was paused.
    @Test(arguments: ["continua", "toca"])
    func thePlayerComesBeforeThePause(text: String) async throws {
        let playing = try await route(text, sound: false, player: .playing)
        #expect(playing.keys == 0 && playing.said == SpokenMessages.alreadyPlaying(), "\(playing)")
        let stopped = try await route(text, sound: false, player: .stopped)
        #expect(stopped.keys == 1 && stopped.asksThePlayer, "\(stopped)")
    }
}
