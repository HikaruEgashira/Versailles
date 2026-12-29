import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// A busy computer reads the end of a sentence late. Complete known orders still run when the limit expires; incomplete ones ask again.
@Suite("A sentence whose end is read late")
struct LateFinalTests {
    let clock = ManualWakeClock()

    private static let knownOrders: Set<String> = ["pausa", "pause", "abre o safari", "open safari"]

    /// The sentence is over, and the recognizer was asked for its end.
    private func over(
        after partial: String?,
        asksTheSound: Bool = false,
        nameScore: Float? = nil,
        heldAudio: Duration = .zero,
        mayRunAtAPause: (@Sendable (_ request: String, _ isCalled: Bool) -> Bool)? = nil
    ) -> WakeListeningMachine {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: false, preferredLanguages: ["pt-BR"]),
            clock: clock,
            mayRunAtAPause: mayRunAtAPause ?? { request, _ in Self.knownOrders.contains(WakeText.normalize(request)) }
        )
        machine.asksTheSound = asksTheSound
        _ = machine.start()
        if heldAudio > .zero { machine.noteHeldAudio(heldAudio) }
        _ = machine.handle(.voiceStarted)
        if let nameScore { _ = machine.handle(.nameScored(nameScore)) }
        if let partial { _ = machine.handle(.transcript(partial, isFinal: false)) }
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        machine.readingBegan()
        return machine
    }

    /// What the ticks of this long brought.
    private func ticks(_ machine: inout WakeListeningMachine, for duration: Duration) -> [WakeEffect] {
        var effects: [WakeEffect] = [], left = duration
        while left > .zero {
            let step = min(left, .milliseconds(200))
            clock.advance(by: step)
            effects += machine.handle(.tick)
            left -= step
        }
        return effects
    }

    private func call(_ request: String?, phrase: String? = "Versailles", isNotUnderstood: Bool = false) -> WakeEffect {
        var call = WakeActivation(source: .wakePhrase, phrase: phrase, request: request)
        call.isNotUnderstood = isNotUnderstood
        return .openVoiceMode(call)
    }

    // MARK: Item 1 — wait while reading or final is on the way, scaled by held audio

    @Test func theWholeSentenceIsDoneThoughItsEndComesLate() {
        var machine = over(after: "Versailles abre")
        #expect(ticks(&machine, for: .seconds(4)).isEmpty)
        #expect(machine.handle(.transcript("Versailles abre a calculadora", isFinal: true)).contains(call("abre a calculadora")))
    }

    @Test func aFinalAlreadyArrivedDuringTheWaitStillCompletes() {
        var machine = over(after: "Versailles abre")
        machine.readingEnded()
        machine.finalArrived()
        #expect(ticks(&machine, for: .seconds(2)).isEmpty)
        #expect(machine.handle(.transcript("Versailles abre a calculadora", isFinal: true)).contains(call("abre a calculadora")))
    }

    @Test func heldAudioExtendsTheReadingLimit() {
        var machine = over(after: "Versailles abre", heldAudio: .seconds(4))
        #expect(ticks(&machine, for: .seconds(7)).isEmpty)
        #expect(machine.handle(.transcript("Versailles abre a calculadora", isFinal: true)).contains(call("abre a calculadora")))

        var timedOut = over(after: "Versailles abre", heldAudio: .seconds(4))
        #expect(ticks(&timedOut, for: .milliseconds(8_800)).isEmpty)
        #expect(ticks(&timedOut, for: .milliseconds(200)) == [.cancelRecognizer, .stopListening, call(nil, isNotUnderstood: true)])
    }

    // MARK: Item 2 — at the limit, run complete known partials; warn on incomplete ones

    @Test("a complete known partial runs when reading times out", arguments: ["pausa", "pause", "abre o Safari", "open Safari"])
    func aCompleteKnownPartialRunsWhenReadingTimesOut(order: String) {
        var machine = over(after: "Versailles, \(order)")
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer, .stopListening, call(order)])
    }

    @Test func anIncompletePartialAsksAgainInsteadOfRunning() {
        var machine = over(after: "Versailles abre")
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer, .stopListening, call(nil, isNotUnderstood: true)])
    }

    // MARK: Item 3 — no text: warn when called, stay silent on noise

    @Test func noTextWithTheNameInSoundAsksAgain() {
        var machine = over(after: nil, asksTheSound: true, nameScore: 0.95)
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer, .stopListening, call(nil, phrase: nil, isNotUnderstood: true)])
    }

    @Test func noTextWithThePillShownAsksAgain() {
        var machine = over(after: "Versailles")
        _ = machine.handle(.transcript("", isFinal: false))
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer, .stopListening, call(nil, isNotUnderstood: true)])
    }

    @Test func aSoundThatNamedNobodyIsDroppedInSilence() {
        var machine = over(after: nil)
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer])
        #expect(machine.state == .dormant)
    }

    // MARK: Item 5 — no slowdown when reading finishes or final arrives

    @Test func withNothingLeftToReadTheWaitIsWhatItWas() {
        var machine = over(after: "Versailles fecha a aba")
        machine.readingEnded()
        clock.advance(by: .milliseconds(799))
        #expect(machine.handle(.tick).isEmpty)
        clock.advance(by: .milliseconds(1))
        #expect(machine.handle(.tick).contains(call("fecha a aba")))
    }

    @Test func theFinalReadLateHasTheUsualWaitToArrive() {
        var machine = over(after: "Versailles abre")
        #expect(ticks(&machine, for: .seconds(2)).isEmpty)
        machine.readingEnded()
        #expect(ticks(&machine, for: .milliseconds(600)).isEmpty)
        #expect(machine.handle(.transcript("Versailles abre a calculadora", isFinal: true)).contains(call("abre a calculadora")))
    }

    // MARK: Item 6 — saying "para" still works during the wait

    @Test("saying stop works during the wait, both as final and as partial at the limit", arguments: ["para", "stop"])
    func sayingStopStillWorksDuringTheWait(word: String) {
        var finalMachine = over(after: "Versailles")
        #expect(ticks(&finalMachine, for: .seconds(2)).isEmpty)
        #expect(finalMachine.handle(.transcript("Versailles, \(word)", isFinal: true)).contains(call(word)))

        var partialMachine = over(after: "Versailles, \(word)", mayRunAtAPause: { _, _ in false })
        #expect(ticks(&partialMachine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&partialMachine, for: .milliseconds(200)) == [.cancelRecognizer, .stopListening, call(word)])
    }

    @Test func theShortcutEndsTheWait() {
        var machine = over(after: "Versailles abre")
        #expect(ticks(&machine, for: .seconds(2)).isEmpty)
        #expect(machine.handle(.requestStarted) == [.cancelRecognizer, .dismissPreparedVoiceMode, .stopListening])
        #expect(ticks(&machine, for: .seconds(4)).isEmpty)
    }

    // MARK: A request already made before a pause: silent, unless words came after it

    private func restingMachine() -> WakeListeningMachine {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: false, preferredLanguages: ["pt-BR"]),
            clock: clock
        )
        _ = machine.start()
        return machine
    }

    /// "Versailles, pausa" ran at the pause, and the voice went on after it: the sentence is read again from its first word.
    private func requestMadeAtAPause() -> WakeListeningMachine {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: false, preferredLanguages: ["pt-BR"]),
            clock: clock,
            mayRunAtAPause: { request, _ in Self.knownOrders.contains(WakeText.normalize(request)) }
        )
        _ = machine.start()
        machine.isKnownToBeQuiet = true
        _ = machine.handle(.voiceStarted)
        clock.advance(by: .milliseconds(1_500))
        _ = machine.handle(.transcript("Versailles, pausa", isFinal: false))
        #expect(machine.handle(.voicePaused) == [.finishRecognizer])
        #expect(machine.handle(.transcript("Versailles, pausa", isFinal: true)).contains(call("pausa")))
        _ = machine.handle(.requestFinished)
        machine.voiceGoesOnWithTheSentence(true)
        _ = machine.handle(.voiceStarted)
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        machine.readingBegan()
        return machine
    }

    @Test func aRequestMadeAtAPauseEndsInSilenceWhenNoWordIsWrittenAfterIt() {
        var machine = requestMadeAtAPause()
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer])
        #expect(machine.state == .dormant)
    }

    @Test func aCallBegunBeforeAPauseEndsInSilenceWhenNoWordIsWrittenAfterIt() {
        var machine = WakeListeningMachine(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: false, preferredLanguages: ["pt-BR"]),
            clock: clock,
            mayRunAtAPause: { _, _ in false }
        )
        _ = machine.start()
        machine.isKnownToBeQuiet = true
        _ = machine.handle(.voiceStarted)
        _ = machine.handle(.transcript("Versailles abre", isFinal: false))
        clock.advance(by: .milliseconds(1_500))
        #expect(machine.handle(.voicePaused) == [.finishRecognizer])
        _ = machine.handle(.transcript("Versailles abre", isFinal: true))
        _ = machine.handle(.voiceWentOn)
        #expect(machine.handle(.voiceEnded) == [.finishRecognizer])
        machine.readingBegan()
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer, .dismissPreparedVoiceMode])
        #expect(machine.state == .dormant)
    }

    @Test func wordsWrittenAfterARequestMadeAtAPauseAreStillAskedAbout() {
        var machine = requestMadeAtAPause()
        _ = machine.handle(.transcript("Versailles, pausa e abre", isFinal: false))
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer, .stopListening, call(nil, isNotUnderstood: true)])
    }

    // MARK: Held audio is owed to the next reading only while it is still pending

    @Test func heldAudioLeftWhenTheMachineRestsIsNotCountedForTheNextVoice() {
        var machine = restingMachine()
        machine.noteHeldAudio(.seconds(4))
        _ = machine.handle(.requestStarted)
        _ = machine.handle(.requestFinished)
        _ = machine.handle(.voiceStarted)
        #expect(machine.state == .recognizing)
        #expect(machine.readingWaitLimit == .seconds(5))
    }

    @Test func heldAudioIsForgottenWithTheReadingThatWasForgotten() {
        var machine = restingMachine()
        machine.noteHeldAudio(.seconds(4))
        machine.readingForgotten()
        _ = machine.handle(.voiceStarted)
        #expect(machine.state == .recognizing)
        #expect(machine.readingWaitLimit == .seconds(5))
    }

    // MARK: WakeListener integration — buffered audio extends pill reading notice

    @Test func listenerTellsThePillHowLongBufferedAudioMayTake() async throws {
        let audio = FakeWakeAudio(), recognizer = FakeWakeRecognizer(), handler = FakeWakeHandler()
        let settings = WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: false, preferredLanguages: ["pt-BR"])
        let configuration = WakeListenerConfiguration(
            gate: WakeVoiceGateConfiguration(minimumVoiceDuration: .zero, hangover: .zero, settle: .zero),
            tickInterval: nil
        )
        let listener = WakeListener(
            settings: settings, audio: audio, recognizer: recognizer, handler: handler,
            locale: "pt-BR", configuration: configuration, clock: clock, soundPlaying: { false }
        )
        await listener.start()
        #expect(await SignalWait.poll(limit: .seconds(5)) { audio.isOpen })

        var time: UInt64 = 0
        for _ in 0..<4 {
            audio.send(level: 0.001, at: time, age: .seconds(3))
            await audio.allTaken()
            clock.advance(by: .milliseconds(20))
            time += 20_000_000
        }
        for _ in 0..<4 {
            audio.send(level: 0.3, at: time, age: .seconds(3))
            await audio.allTaken()
            clock.advance(by: .milliseconds(20))
            time += 20_000_000
        }
        try #require(await SignalWait.poll(limit: .seconds(5)) { !recognizer.sessions.value.isEmpty })
        let session = try #require(recognizer.sessions.value.first)
        session.isSlow.value = true
        defer { session.isSlow.value = false }
        session.say("Versailles abre", isFinal: false)
        await session.allTaken()
        #expect(await SignalWait.poll(limit: .seconds(5)) { !handler.prepared.value.isEmpty })

        for _ in 0..<4 {
            audio.send(level: 0.001, at: time)
            await audio.allTaken()
            clock.advance(by: .milliseconds(20))
            time += 20_000_000
        }
        #expect(await SignalWait.poll(limit: .seconds(5)) { session.finished.value })
        #expect(await SignalWait.poll(limit: .seconds(5)) { !handler.reading.value.isEmpty })
        #expect(handler.reading.value.last.map { $0 >= .seconds(8) } == true)

        session.isSlow.value = false
        await listener.shutdown()
    }
}
