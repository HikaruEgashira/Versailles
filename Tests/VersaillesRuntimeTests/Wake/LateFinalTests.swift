import Testing
@testable import VersaillesRuntime

/// A busy computer reads the end of a sentence for seconds. Half of it is neither done nor dropped.
@Suite("A sentence whose end is read late")
struct LateFinalTests {
    let clock = ManualWakeClock()

    /// The sentence is over, and the recognizer was asked for its end.
    private func over(after partial: String?) -> WakeListeningMachine {
        var machine = WakeListeningMachine(settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: false,
                                                                  preferredLanguages: ["pt-BR"]), clock: clock)
        _ = machine.start()
        _ = machine.handle(.voiceStarted)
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

    private func call(_ request: String?, isNotUnderstood: Bool = false) -> WakeEffect {
        var call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: request)
        call.isNotUnderstood = isNotUnderstood
        return .openVoiceMode(call)
    }

    @Test func theWholeSentenceIsDoneThoughItsEndComesLate() {
        var machine = over(after: "Versailles abre")
        #expect(ticks(&machine, for: .seconds(4)).isEmpty)
        #expect(machine.handle(.transcript("Versailles abre a calculadora", isFinal: true)).contains(call("abre a calculadora")))
    }

    @Test func whatIsNotReadInFiveSecondsIsNotUnderstoodAndNotDone() {
        var machine = over(after: "Versailles abre")
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer, .stopListening, call(nil, isNotUnderstood: true)])
    }

    @Test func aSoundThatNamedNobodyIsDroppedAtTheLimit() {
        var machine = over(after: nil)
        #expect(ticks(&machine, for: .milliseconds(4_800)).isEmpty)
        #expect(ticks(&machine, for: .milliseconds(200)) == [.cancelRecognizer])
        #expect(machine.state == .dormant)
    }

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

    @Test func theShortcutEndsTheWait() {
        var machine = over(after: "Versailles abre")
        #expect(ticks(&machine, for: .seconds(2)).isEmpty)
        #expect(machine.handle(.requestStarted) == [.cancelRecognizer, .dismissPreparedVoiceMode, .stopListening])
        #expect(ticks(&machine, for: .seconds(4)).isEmpty)
    }
}
