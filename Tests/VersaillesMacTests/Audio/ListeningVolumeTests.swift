import CoreAudio
import Foundation
import os
import Testing
import VersaillesPlatform
@testable import VersaillesMac
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Outputs that remember every volume they were given.
private final class FakeOutputs: SoundOutput {
    struct State {
        var current: String? = "speakers"
        var volumes: [String: Float] = ["speakers": 0.5]
        var ignoresWrites = false
        var muted = false
        var history: [Float] = []
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func currentOutput() -> String? { state.withLock { $0.current } }
    func isMuted(_ output: String) -> Bool { state.withLock { $0.muted } }
    func setMuted(_ isMuted: Bool, of output: String) -> Bool {
        state.withLock {
            if !$0.ignoresWrites { $0.muted = isMuted }
            return true
        }
    }
    func outputToLower() -> String? { state.withLock { $0.current } }
    func volume(of output: String) -> Float? { state.withLock { $0.volumes[output] } }
    func setVolume(_ volume: Float, of output: String) -> Bool {
        state.withLock {
            guard $0.volumes[output] != nil else { return false }
            if !$0.ignoresWrites { $0.volumes[output] = volume }
            $0.history.append(volume)
            return true
        }
    }
    /// The person, or the Mac, does something.
    func change(_ body: @Sendable (inout State) -> Void) { state.withLock { body(&$0) } }
    var speakers: Float? { volume(of: "speakers") }
    var history: [Float] { state.withLock { $0.history } }
}

@Suite struct ListeningVolumeTests {
    private let outputs = FakeOutputs()
    private let written = OSAllocatedUnfairLock(initialState: [String: ListeningVolume.Lowered]())
    private let waits = OSAllocatedUnfairLock(initialState: [Duration]())

    /// `during`: what happens in each wait, by its number from 1.
    private func make(audible: Bool? = true, enabled: Bool = true, isInACall: Bool? = false,
                      during: @escaping @Sendable (Int, Duration) async -> Void = { _, _ in }) -> ListeningVolume {
        ListeningVolume(output: outputs, anotherAppIsAudible: { audible }, isInACall: { isInACall }, isEnabled: { enabled },
                        record: .init(load: { [written] in written.withLock { $0 } },
                                      save: { [written] all in written.withLock { $0 = all } }),
                        sleep: { [waits] time in
                            let count = waits.withLock { $0.append(time); return $0.count }
                            await during(count, time)
                        })
    }

    @Test func exactVolumeReplacesDuckingAndChecksTheOutput() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        #expect(await volume.setVolume(percent: 20) == .changed)
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.2)
        let before = outputs.history
        #expect(await volume.setVolume(percent: 20) == .already)
        #expect(outputs.history == before)
        #expect(await volume.setVolume(percent: 0) == .changed)
        #expect(outputs.speakers == 0)
        outputs.change { $0.ignoresWrites = true }
        #expect(await volume.setVolume(percent: 100) == .failed)
        outputs.change { $0.current = nil }
        #expect(await volume.setVolume(percent: 30) == .unavailable)
    }

    @Test func aNamedLevelTakesTheMuteOffAndZeroLeavesIt() async {
        let volume = make()
        outputs.change { $0.muted = true }
        #expect(await volume.setVolume(percent: 0) == .changed)
        #expect(outputs.isMuted("speakers"))
        #expect(await volume.setVolume(percent: 0) == .already)
        // Already at the level, and muted: it is heard only after this.
        outputs.change { $0.volumes["speakers"] = 0.5 }
        #expect(await volume.setVolume(percent: 50) == .changed)
        #expect(!outputs.isMuted("speakers") && outputs.speakers == 0.5)
        #expect(await volume.setVolume(percent: 50) == .already)
        outputs.change { ($0.muted, $0.ignoresWrites) = (true, true) }
        #expect(await volume.setVolume(percent: 50) == .failed)
    }

    /// The wiring of the app: without it the request would go to the model.
    @Test func theAppSetsTheVolumeItself() async throws {
        let router = await RoutingServices(registry: ProviderRegistry()).makeRouter()
        let now = Date()
        let route = try await router.route(
            transcript: Transcript(id: UUID(), text: "volume em 50", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                   providerID: FastPathEngine.typedProviderID),
            context: RoutingContext(sessionOpen: true))
        guard case let .local(steps, _) = route else {
            Issue.record("\(route)")
            return
        }
        #expect(steps.compactMap { try? $0.action.line } == ["press volume-50"])
    }

    private func near(_ value: Float?, _ expected: Float) -> Bool { value.map { abs($0 - expected) < 0.001 } ?? false }

    /// A volume that asks the rule of the app, with the choice and the permission of the test.
    private func ruled(by defaults: UserDefaults, separatesVoice: @escaping @Sendable () -> Bool) -> ListeningVolume {
        ListeningVolume(output: outputs, anotherAppIsAudible: { true },
                        isEnabled: ListeningVolume.rule(defaults: defaults, separatesVoice: separatesVoice),
                        record: .init(load: { [written] in written.withLock { $0 } },
                                      save: { [written] all in written.withLock { $0 = all } }),
                        sleep: { _ in })
    }

    /// Whether a listening lowered the sound; it is given back before this returns.
    private func lowersOnce(_ volume: ListeningVolume) async -> Bool {
        let before = outputs.history.count
        volume.listeningBegan()
        await volume.settled()
        let lowered = outputs.history.count > before
        volume.listeningEnded()
        await volume.settled()
        return lowered
    }

    @Test(arguments: [true, false, nil] as [Bool?], [true, false])
    func theChoiceRulesAndWithoutOneThePermissionDoes(choice: Bool?, separatesVoice: Bool) async throws {
        let suite = "Versailles.ListeningVolumeTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        if let choice { defaults.set(choice, forKey: ListeningVolume.enabledKey) }
        let asked = OSAllocatedUnfairLock(initialState: 0)
        let volume = ruled(by: defaults) { asked.withLock { $0 += 1 }; return separatesVoice }

        #expect(await lowersOnce(volume) == (choice ?? !separatesVoice))
        #expect(outputs.speakers == 0.5)
        #expect(asked.withLock { $0 } == (choice == nil ? 1 : 0), "asked as the listening begins, and only if needed")
    }

    @Test func thePermissionIsAskedAgainAtEachListening() async throws {
        let suite = "Versailles.ListeningVolumeTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let allowed = OSAllocatedUnfairLock(initialState: false)
        let volume = ruled(by: defaults) { allowed.withLock { $0 } }

        #expect(await lowersOnce(volume))
        allowed.withLock { $0 = true }
        #expect(await !lowersOnce(volume))
        allowed.withLock { $0 = false }
        #expect(await lowersOnce(volume))
    }

    @Test func goesDownToAFifthInSmallStepsAndBack() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        #expect(near(outputs.speakers, 0.1))
        #expect(written.withLock { $0["speakers"] } == .init(before: 0.5, put: 0.1, moving: false))
        let down = outputs.history
        #expect(down.count == 5 && down == down.sorted(by: >))

        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        let up = Array(outputs.history.dropFirst(down.count))
        #expect(up.count == 15 && up == up.sorted())
        #expect(written.withLock { $0.isEmpty })
        #expect(waits.withLock { $0.allSatisfy { $0 == ListeningVolume.step } })
    }

    @Test(arguments: [false, nil] as [Bool?]) func doesNothingWithNoOtherAppHeard(audible: Bool?) async {
        let volume = make(audible: audible)
        volume.listeningBegan()
        await volume.settled()
        #expect(outputs.history.isEmpty)
    }

    @Test func doesNothingTurnedOffOrWithAnOutputThatIsNotToBeLowered() async {
        let off = make(enabled: false)
        off.listeningBegan()
        await off.settled()
        outputs.change { $0.current = nil }
        let worn = make()
        worn.listeningBegan()
        await worn.settled()
        #expect(outputs.history.isEmpty)
        #expect(written.withLock { $0.isEmpty })
    }

    /// A tap ends before the wait does.
    @Test func aTapNeverTouchesTheVolume() async {
        let box = OSAllocatedUnfairLock<ListeningVolume?>(initialState: nil)
        let volume = make { _, time in
            #expect(time == ShortcutHold.tapLimit)
            let volume = box.withLock { $0 }
            volume?.listeningEnded()
            // Until it was heard.
            await withCheckedContinuation { heard in volume?.queue.async { heard.resume() } }
        }
        box.withLock { $0 = volume }
        volume.listeningBegan(after: ShortcutHold.tapLimit)
        await volume.settled()
        #expect(waits.withLock { $0.count } == 1)
        #expect(outputs.history.isEmpty)
        box.withLock { $0 = nil }
    }

    @Test func aVolumeThePersonChoseStays() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        outputs.change { $0.volumes["speakers"] = 0.3 }
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.3)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test func aVolumeChosenWhileItComesBackStays() async {
        let outputs = outputs
        let volume = make { count, _ in
            if count == 10 { outputs.change { $0.volumes["speakers"] = 0.9 } }
        }
        volume.listeningBegan()
        await volume.settled()
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.9)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test func theOutputThatWasLoweredGetsItsVolumeBackNotTheNewOne() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        outputs.change { $0.current = "display"; $0.volumes["display"] = 0.8 }
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        #expect(outputs.volume(of: "display") == 0.8)
    }

    @Test func anOutputUnpluggedMeanwhileGetsItsVolumeBackWhenItReturns() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        outputs.change { $0.current = "display"; $0.volumes = ["display": 0.8] }
        volume.listeningEnded()
        await volume.settled()
        #expect(written.withLock { $0["speakers"] } != nil)
        outputs.change { $0.volumes["speakers"] = 0.1 }
        volume.recover()
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        #expect(written.withLock { $0.isEmpty })
    }

    /// The next request comes before the volume was all the way back: the volume of before is still the first one.
    @Test func speakingAgainBeforeItIsBackKeepsTheFirstVolume() async {
        let box = OSAllocatedUnfairLock<ListeningVolume?>(initialState: nil)
        let volume = make { count, _ in
            // The fourth wait ends the way down; the tenth is on the way up.
            if count == 10 { box.withLock { $0 }?.listeningBegan() }
        }
        box.withLock { $0 = volume }
        volume.listeningBegan()
        await volume.settled()
        volume.listeningEnded()
        // The way up, then what it was replaced by.
        for _ in 0..<3 { await volume.settled() }
        #expect(near(outputs.speakers, 0.1))
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        box.withLock { $0 = nil }
    }

    @Test func beingToldTwiceThatItEndedDoesNotStartOver() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        volume.listeningEnded()
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.history.count == 5 + 15)
        #expect(outputs.speakers == 0.5)
    }

    @Test(DesktopSession.eventSource) func aRequestAboutTheVolumeStartsFromTheOneOfBefore() async throws {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        let seen = OSAllocatedUnfairLock<[Float?]>(initialState: [])
        let driver = CGEventInputDriver(canPost: { true }, modifierState: { [] },
                                        sink: { [outputs] _ in seen.withLock { $0.append(outputs.speakers) } },
                                        beforeVolumeKey: { await volume.giveBackNow() })
        try await driver.execute(.press(.init(key: "volume-down")))
        #expect(seen.withLock { !$0.isEmpty && $0.allSatisfy { $0 == 0.5 } })
        #expect(written.withLock { $0.isEmpty })
        // The key's own change is not undone when the listening ends.
        outputs.change { $0.volumes["speakers"] = 0.44 }
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0.44)
    }

    @Test func quittingReturnsWithTheVolumeBack() async {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        volume.giveBackBeforeQuitting()
        #expect(outputs.speakers == 0.5)
        #expect(written.withLock { $0.isEmpty })
    }

    // MARK: The launch after a crash

    @Test(arguments: [
        // Still where it was put; changed since by the person; stopped halfway; raised above since.
        (ListeningVolume.Lowered(before: 0.5, put: 0.1, moving: false), Float(0.1), Float(0.5)),
        (.init(before: 0.5, put: 0.1, moving: false), 0.3, 0.3),
        (.init(before: 0.5, put: 0.1, moving: true), 0.3, 0.5),
        (.init(before: 0.5, put: 0.1, moving: true), 0.7, 0.7),
    ])
    func theNextLaunchGivesBackOnlyWhatWasLeftLow(left: ListeningVolume.Lowered, now: Float, expected: Float) async {
        written.withLock { $0 = ["speakers": left] }
        outputs.change { $0.volumes["speakers"] = now }
        let volume = make()
        volume.recover()
        await volume.settled()
        #expect(outputs.speakers == expected)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test func whatWasLoweredIsWrittenDownBeforeItIsTouched() async {
        let outputs = outputs, written = written
        let volume = make { count, _ in
            if count == 1 {
                #expect((outputs.speakers ?? 0) < 0.5)
                #expect(written.withLock { $0["speakers"] }?.before == 0.5)
            }
        }
        volume.listeningBegan()
        await volume.settled()
        #expect(near(outputs.speakers, 0.1))
    }

    // MARK: A question only the room may answer

    @Test("the sound goes away whole while the question waits, also with the lowering turned off, and comes back")
    func silentForAQuestion() async {
        let volume = make(enabled: false), question = UUID()
        #expect(await volume.silence(for: question) == .silent)
        #expect(outputs.speakers == 0)
        #expect(written.withLock { $0["speakers"] } == .init(before: 0.5, put: 0, moving: false), "written down, in case the app ends here")
        await volume.giveBack(after: UUID())
        await volume.settled()
        #expect(outputs.speakers == 0, "another question's end is not this one's")
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test("the app ends with the sound at nothing, and the next launch gives it back", arguments: [0, 1, 2, 4])
    func theNextLaunchAfterASilence(stoppedAtStep: Int) async {
        // The app that ends keeps nothing but what was written down; it may end halfway down.
        let left = OSAllocatedUnfairLock<(Float?, [String: ListeningVolume.Lowered])?>(initialState: nil)
        let outputs = outputs, written = written
        let dying = make { count, _ in
            if count == stoppedAtStep { left.withLock { $0 = (outputs.speakers, written.withLock { $0 }) } }
        }
        #expect(await dying.silence(for: UUID()) == .silent)
        let (volume, record) = left.withLock { $0 } ?? (outputs.speakers, written.withLock { $0 })
        outputs.change { $0.volumes["speakers"] = volume }
        written.withLock { $0 = record }

        let next = make()
        next.recover()
        await next.settled()
        #expect(outputs.speakers == 0.5)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test("quitting over the question returns with the sound back")
    func quittingOverAQuestion() async {
        let volume = make()
        #expect(await volume.silence(for: UUID()) == .silent)
        volume.giveBackBeforeQuitting()
        #expect(outputs.speakers == 0.5)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test("a volume the person chooses during the question stays, and is not touched at the next launch either")
    func chosenDuringTheQuestion() async {
        let volume = make(), question = UUID()
        #expect(await volume.silence(for: question) == .silent)
        outputs.change { $0.volumes["speakers"] = 0.3 }
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(outputs.speakers == 0.3)
        #expect(written.withLock { $0.isEmpty })
        let next = make()
        next.recover()
        await next.settled()
        #expect(outputs.speakers == 0.3)
    }

    @Test("a call, or a system that does not say, is left as it is", arguments: [(true as Bool?, SoundSilence.inACall), (nil, .impossible)])
    func aCallIsLeftAlone(isInACall: Bool?, expected: SoundSilence) async {
        #expect(await make(isInACall: isInACall).silence(for: UUID()) == expected)
        #expect(outputs.history.isEmpty && written.withLock { $0.isEmpty })
    }

    @Test("an output with no volume of its own is left as it is")
    func noVolumeToLower() async {
        outputs.change { $0.current = nil }
        #expect(await make().silence(for: UUID()) == .impossible)
        #expect(outputs.history.isEmpty)
    }

    @Test("a question that comes while the person speaks takes the rest away, and gives back what there was before both")
    func overAListening() async {
        let volume = make(), question = UUID()
        volume.listeningBegan()
        await volume.settled()
        #expect(near(outputs.speakers, 0.1))
        #expect(await volume.silence(for: question) == .silent)
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.speakers == 0, "the question still waits")
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(outputs.speakers == 0.5)
    }

    /// `overAListening`: the volume was lowered for the person's voice; else for the question before.
    @Test("with another output from one lowering to the next, both get back what they had, and the question is still the same", arguments: [true, false])
    func anotherOutput(overAListening: Bool) async {
        let volume = make(), before = UUID(), question = UUID()
        if overAListening {
            volume.listeningBegan()
            await volume.settled()
            #expect(near(outputs.speakers, 0.1))
        } else {
            #expect(await volume.silence(for: before) == .silent)
        }
        outputs.change { ($0.current, $0.volumes["screen"]) = ("screen", 0.8) }
        #expect(await volume.silence(for: question) == .silent)
        #expect(outputs.speakers == 0.5, "nothing is asked of it any more")
        #expect(outputs.volume(of: "screen") == 0)
        await volume.giveBack(after: before)
        volume.listeningEnded()
        await volume.settled()
        #expect(outputs.volume(of: "screen") == 0, "the question still waits")
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(outputs.speakers == 0.5)
        #expect(outputs.volume(of: "screen") == 0.8)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test("sound heard again during the question: another output goes down too, and one the person turned up is left")
    func askedAgain() async {
        let volume = make(), question = UUID()
        #expect(await volume.silence(for: question) == .silent)
        outputs.change { ($0.current, $0.volumes["screen"]) = ("screen", 0.8) }
        #expect(await volume.silence(for: question) == .silent)
        #expect(outputs.speakers == 0.5 && outputs.volume(of: "screen") == 0)
        #expect(await volume.silence(for: question) == .silent, "nothing changed")
        outputs.change { $0.volumes["screen"] = 0.3 }
        #expect(await volume.silence(for: question) == .impossible)
        #expect(outputs.volume(of: "screen") == 0.3)
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(outputs.speakers == 0.5 && outputs.volume(of: "screen") == 0.3)
        #expect(written.withLock { $0.isEmpty })
    }

    @Test("a volume asked for during the question stays as asked until it ends, and the next question silences it again")
    func askedDuringTheQuestion() async {
        let volume = make(), question = UUID(), next = UUID()
        #expect(await volume.silence(for: question) == .silent)
        #expect(await volume.setVolume(percent: 30) == .changed)
        #expect(await volume.silence(for: question) == .impossible)
        #expect(outputs.speakers == 0.3)
        outputs.change { ($0.current, $0.volumes["screen"]) = ("screen", 0.8) }
        #expect(await volume.silence(for: question) == .silent, "nobody asked anything of this one")
        #expect(outputs.speakers == 0.3 && outputs.volume(of: "screen") == 0)
        await volume.giveBack(after: question)
        await volume.settled()
        outputs.change { $0.current = "speakers" }
        #expect(await volume.silence(for: next) == .silent)
        #expect(outputs.speakers == 0)
        await volume.giveBack(after: next)
        await volume.settled()
        #expect(outputs.speakers == 0.3 && outputs.volume(of: "screen") == 0.8)
        #expect(written.withLock { $0.isEmpty })
    }

    // MARK: Taken back

    @Test("the sound goes back to where it was, at an end of the scale and muted too", arguments: [Float(1), 0.5, 0], [true, false])
    func goesBack(before: Float, isMuted: Bool) async throws {
        outputs.change { ($0.volumes["speakers"], $0.muted) = (before, isMuted) }
        let volume = make(), level = try #require(await volume.level())
        outputs.change { ($0.volumes["speakers"], $0.muted) = (0.7, false) }
        let left = try #require(await volume.level())
        #expect(await volume.restore(level, from: left))
        #expect(near(outputs.speakers, before) && outputs.isMuted("speakers") == isMuted)
    }

    /// They moved it after the request did: neither the volume nor the mute goes back.
    @Test("what the person chose since stays", arguments: [(Float(0.3), false), (0.7, true), (0.3, true)])
    func whatThePersonChoseStays(volume chosen: Float, isMuted: Bool) async throws {
        let volume = make(), level = try #require(await volume.level())
        outputs.change { $0.volumes["speakers"] = 0.7 }
        let left = try #require(await volume.level())
        outputs.change { ($0.volumes["speakers"], $0.muted) = (chosen, isMuted) }
        #expect(!(await volume.restore(level, from: left)))
        #expect(near(outputs.speakers, chosen) && outputs.isMuted("speakers") == isMuted)
    }

    /// Nobody chose the volume this put it at while they spoke.
    @Test func whatWasLoweredToHearIsNotTheLevel() async throws {
        let volume = make()
        volume.listeningBegan()
        await volume.settled()
        #expect(near(outputs.speakers, 0.1))
        #expect(near(try #require(await volume.level()).volume, 0.5))
        #expect(near(outputs.speakers, 0.5))
    }

    /// The request before is still being looked at as the question comes.
    @Test("looked at under a question, the sound is what comes back after it, and the silence stays")
    func lookedAtUnderAQuestion() async throws {
        let volume = make(), question = UUID()
        #expect(await volume.silence(for: question) == .silent)
        #expect(near(try #require(await volume.level()).volume, 0.5))
        #expect(outputs.speakers == 0)
        #expect(await volume.silence(for: question) == .silent)
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(outputs.speakers == 0.5)
    }

    /// The question had put it at zero: that is neither where the request left it nor the choice of anybody.
    @Test("taken back under a question, it goes to where it was before the request, unless the person moved it", arguments: [nil, Float(0.3)])
    func takenBackUnderAQuestion(chosen: Float?) async throws {
        let volume = make(), question = UUID(), before = try #require(await volume.level())
        outputs.change { $0.volumes["speakers"] = 0.7 }
        #expect(await volume.silence(for: question) == .silent)
        let left = try #require(await volume.level())
        if let chosen { outputs.change { $0.volumes["speakers"] = chosen } }
        #expect(await volume.restore(before, from: left) == (chosen == nil))
        #expect(near(outputs.speakers, chosen ?? 0.5))
        await volume.giveBack(after: question)
        await volume.settled()
        #expect(near(outputs.speakers, chosen ?? 0.5))
        #expect(written.withLock { $0.isEmpty })
    }

    /// The headphones were taken off: the loudspeakers never had that level.
    @Test func anOutputThatIsGoneTakesNothing() async throws {
        let volume = make(), level = try #require(await volume.level())
        outputs.change { ($0.current, $0.volumes, $0.muted) = ("others", ["others": 0.3], false) }
        #expect(!(await volume.restore(level, from: level)))
        #expect(near(outputs.volume(of: "others"), 0.3))
    }

    // MARK: What is worn

    @Test func headphonesAreToldFromLoudspeakers() {
        let builtIn = kAudioDeviceTransportTypeBuiltIn, bluetooth = kAudioDeviceTransportTypeBluetooth
        let usb = kAudioDeviceTransportTypeUSB, hdmi = kAudioDeviceTransportTypeHDMI
        let internalSpeakers = SystemSoundOutput.fourCharacters("ispk"), jack = SystemSoundOutput.fourCharacters("hdpn")
        #expect(!SystemSoundOutput.isWorn(transport: builtIn, source: internalSpeakers, terminals: [0x0301]))
        #expect(SystemSoundOutput.isWorn(transport: builtIn, source: jack, terminals: [0x0301]))
        #expect(SystemSoundOutput.isWorn(transport: builtIn, source: nil, terminals: [0x0302]))
        #expect(SystemSoundOutput.isWorn(transport: usb, source: nil, terminals: [0x0402]))
        #expect(SystemSoundOutput.isWorn(transport: bluetooth, source: nil, terminals: []))
        #expect(SystemSoundOutput.isWorn(transport: bluetooth, source: nil, terminals: [kAudioStreamTerminalTypeHeadphones]))
        #expect(!SystemSoundOutput.isWorn(transport: bluetooth, source: nil, terminals: [kAudioStreamTerminalTypeSpeaker]))
        #expect(!SystemSoundOutput.isWorn(transport: hdmi, source: nil, terminals: []))
    }

    /// Reads only: whatever this Mac plays through, the readings agree with each other.
    @Test func theOutputOfThisMacIsReadable() {
        let system = SystemSoundOutput()
        #expect(system.volume(of: "no such output") == nil)
        #expect(!system.setVolume(0.5, of: "no such output"))
        guard let output = system.outputToLower() else { return }
        #expect(system.volume(of: output).map { (0...1).contains($0) } == true)
    }
}
