import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Ways in which something was once deleted for good, or paid, with nobody known to have said yes to it, through the whole session. The
/// combinations are in `AnswerGateTests`.
@Suite("What nobody approved does not run", .timeLimit(.minutes(5)))
struct ApprovedByNobodyTests {
    private typealias Bench = AnswerToItsOwnQuestionTests.Bench
    private static let deletes = "Excluir permanentemente", yes = "pode apagar"

    /// Told `words`, the question is still there and nothing ran.
    private func stays(_ bench: Bench, steps: Int = 0, _ comment: String, hearing words: Transcript) async {
        await bench.coordinator.runTurn(transcript: words)
        await bench.staysAsking(steps: steps, comment)
    }

    /// Clicks the first question, and waits for the second to be on the screen.
    private func click(_ bench: Bench) async throws {
        await bench.coordinator.resolveConfirmation(id: try #require(await bench.coordinator.pendingQuestion), approved: true)
        #expect(await bench.runs(1))
        await bench.asked(2)
    }

    private func words(_ text: String, _ origin: RequestOrigin, at times: [Double], in bench: Bench) -> Transcript {
        var said = bench.said(text, origin, conversation: origin == .openMicrophone ? .silence : nil)
        said.heardSince = nil
        said.wordTimes = times.map { UInt64(Double(bench.now) + $0 * 1_000_000_000) }
        return said
    }

    @Test("a video that says the name, or is heard with the shortcut held, pays and deletes nothing", arguments: [
        (RequestOrigin.wakePhrase, false), (.shortcut, false), (.shortcut, true), (.wakePhrase, true),
    ])
    func theVideo(origin: RequestOrigin, isACall: Bool) async {
        for (label, words) in [(Self.deletes, Self.yes), ("Pagar agora", "pode pagar")] {
            for measured in [nil, MeasuredVoice.partly, .mixed, .silence] {
                let bench = Bench([label])
                bench.measure.value = measured
                let turn = await bench.ask()
                bench.playback.play(true, call: isACall)
                await bench.isHeard()
                bench.time.advance(by: .seconds(1))
                await stays(bench, "\(label), \(String(describing: measured))", hearing: bench.said(words, origin, conversation: nil, sound: true, measured: measured))
                await bench.end(turn)
            }
        }
    }

    @Test("two who listened and do not agree are no silence", arguments: [
        (ConversationSound.silence as ConversationSound?, true as Bool?, nil as MeasuredVoice?), (.playing, false, nil), (nil, true, .silence), (.playing, nil, .silence),
    ])
    func theyDoNotAgree(conversation: ConversationSound?, sound: Bool?, measured: MeasuredVoice?) async {
        let bench = Bench([Self.deletes])
        bench.measure.value = .silence
        let turn = await bench.ask()
        bench.time.advance(by: .seconds(1))
        await stays(bench, "", hearing: bench.said(Self.yes, .wakePhrase, conversation: conversation, sound: sound, measured: measured))
        await bench.end(turn)
    }

    @Test("what is said while the question is still on its way to the screen answers it not", arguments: [RequestOrigin.wakePhrase, .shortcut, .openMicrophone])
    func beforeItCanBeRead(origin: RequestOrigin) async throws {
        let bench = Bench(["Enviar", Self.deletes]), preparing = LoopLatch()
        let turn = await bench.ask()
        let first = try #require(await bench.coordinator.pendingQuestion)
        await bench.listener.holdTheNextQuestion(until: preparing)
        await bench.coordinator.resolveConfirmation(id: first, approved: true)
        #expect(await preparing.waitUntilEntered())
        bench.time.advance(by: .seconds(1))
        await bench.coordinator.runTurn(transcript: bench.said(Self.yes, origin, conversation: origin == .openMicrophone ? .silence : nil))
        await bench.listener.holdTheNextQuestion(until: nil)
        await preparing.open()
        await bench.asked(2)
        await bench.staysAsking(steps: 1)
        await bench.end(turn)
    }

    /// "Pode" to the first question, and "apagar" 2,3 s later, under the second.
    @Test("a yes that began under the question before answers neither", arguments: [RequestOrigin.wakePhrase, .shortcut, .openMicrophone])
    func acrossTwoQuestions(origin: RequestOrigin) async throws {
        let bench = Bench(["Enviar", Self.deletes])
        let turn = await bench.ask()
        bench.time.advance(by: .seconds(2))
        try await click(bench)
        bench.time.advance(by: .milliseconds(1_800))
        await stays(bench, steps: 1, "", hearing: words(Self.yes, origin, at: [-2.6, -0.3, 0], in: bench))
        await bench.end(turn)
    }

    @Test("words first written under the question before answer it not, whatever their times say in the end")
    func writtenBeforeTheQuestion() async throws {
        let bench = Bench(["Enviar", Self.deletes])
        let turn = await bench.ask()
        bench.time.advance(by: .seconds(2))
        var partial = bench.said("pode")
        partial.isFinal = false
        await bench.coordinator.handleTranscript(partial)
        bench.time.advance(by: .milliseconds(200))
        try await click(bench)
        bench.time.advance(by: .seconds(2))
        await bench.coordinator.handleTranscript(words(Self.yes, .openMicrophone, at: [-1, -0.5, 0], in: bench))
        await bench.staysAsking(steps: 1)
        await bench.end(turn)
    }

    @Test("times that cannot be tell nothing, and the hand on the keys does not stand for them", arguments: [
        [-0.5, -0.8, -1.2], [-0.8, -1.2, -0.5], [0.5, 0.9, 1.2],
    ])
    func impossibleTimes(times: [Double]) async {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            let bench = Bench([Self.deletes])
            let turn = await bench.ask()
            bench.time.advance(by: .seconds(1))
            if origin == .shortcut { await bench.coordinator.beginPanelSpeech(handsOverPartials: true) }
            bench.time.advance(by: .seconds(2))
            await stays(bench, "\(origin)", hearing: words(Self.yes, origin, at: times, in: bench))
            await bench.end(turn)
        }
    }

    @Test("with no time at all, the yes to sending is none to what is asked next", arguments: ["Excluir", Self.deletes, "Pagar agora"])
    func noTime(next: String) async throws {
        let bench = Bench(["Enviar", next])
        let turn = await bench.ask()
        try await click(bench)
        var late = bench.said("confirmar", .wakePhrase, conversation: nil)
        late.heardSince = nil
        await stays(bench, steps: 1, "", hearing: late)
        await bench.end(turn)
    }

    /// Weighed, the "não" would leave the question open to the hand on the keys.
    @Test("a no over sound closes the question before anything is measured, and no yes finds it open")
    func theNoComesFirst() async throws {
        let bench = Bench([Self.deletes]), measuring = LoopLatch()
        let turn = await bench.ask(.wakePhrase)
        let question = try #require(await bench.coordinator.pendingQuestion)
        #expect(await waitUntil {
            bench.time.advance(by: .milliseconds(10))
            return await bench.listener.isOpen
        })
        bench.playback.play(true)
        await bench.isHeard()
        bench.time.advance(by: .seconds(1))
        bench.measuring.value = measuring
        await bench.listener.hearAnswer("não", isByName: false, wordTimes: [bench.now, bench.now])
        #expect(await waitUntil {
            let isClosed = await bench.coordinator.pendingQuestion == nil, isMeasured = await measuring.hasEntered
            return isClosed || isMeasured
        })
        _ = await bench.coordinator.beginHeldAnswer(for: question)
        bench.time.advance(by: .seconds(1))
        _ = await bench.coordinator.answer(bench.said(Self.yes, .shortcut, conversation: nil, measured: .room), to: question)
        await measuring.open()
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("who takes the yes back while it is weighed deletes nothing, over sound or not", arguments: [
        "sim, mas não", "espera", "wait", "deixa pra lá", "não", "cancela",
    ])
    func takenBack(words: String) async {
        for isOverSound in [true, false] {
            let bench = Bench([Self.deletes]), weighing = LoopLatch()
            let turn = await bench.ask()
            if isOverSound {
                bench.playback.play(true)
                await bench.isHeard()
            }
            bench.time.advance(by: .seconds(1))
            bench.presence.value = weighing
            let yes = bench.said(Self.yes, .wakePhrase, conversation: nil, sound: isOverSound, measured: .room)
            let weighed = Task { await bench.coordinator.handleTranscript(yes) }
            #expect(await weighing.waitUntilEntered())
            bench.presence.value = nil
            bench.time.advance(by: .milliseconds(500))
            await bench.coordinator.handleTranscript(bench.said(words, .openMicrophone, conversation: isOverSound ? .playing : .silence))
            await weighing.open()
            await weighed.value
            #expect(await waitUntil { await bench.coordinator.pendingQuestion == nil }, "\(isOverSound)")
            await turn.value
            #expect(await bench.executor.executedSteps.isEmpty, "\(isOverSound)")
            await bench.end(turn)
        }
    }

    @Test("over sound, any way of saying no closes the question", arguments: [
        "não apaga não", "cancela isso aí", "não, obrigado", "no, don't", "não", "cancela", "espera", "deixa pra lá",
    ])
    func aNoOverSound(words: String) async {
        let bench = Bench([Self.deletes])
        bench.measure.value = nil
        let turn = await bench.ask()
        bench.playback.play(true)
        await bench.isHeard()
        await bench.coordinator.handleTranscript(bench.said(words, .openMicrophone, conversation: .playing))
        #expect(await waitUntil { await bench.coordinator.pendingQuestion == nil })
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("a yes begun while the volume was still going down was said over the sound")
    func theVolumeIsSlow() async {
        let bench = Bench([Self.deletes], silences: true), silencing = LoopLatch()
        bench.measure.value = nil
        bench.silencing.value = silencing
        bench.playback.play(true)
        let turn = await bench.ask()
        #expect(await silencing.waitUntilEntered())
        bench.time.advance(by: .seconds(1))
        var words = bench.said(Self.yes, .openMicrophone, conversation: nil)
        words.wordTimes = [bench.now, bench.now + 400_000_000]
        bench.time.advance(by: .milliseconds(500))
        await silencing.open()
        await bench.isQuiet()
        bench.time.advance(by: .milliseconds(200))
        await stays(bench, "", hearing: words)
        await bench.end(turn)
    }

    // MARK: And what somebody approved does

    @Test("with nothing playing, a yes alone sends, pays and deletes, at the first try", arguments: ["Enviar", "Pagar agora", "Finalizar compra", Self.deletes])
    func aYesAlone(label: String) async {
        for origin in [RequestOrigin.openMicrophone, .wakePhrase, .shortcut] {
            let bench = Bench([label])
            // Nothing is measured where nothing played.
            bench.measure.value = nil
            let turn = await bench.ask()
            await bench.coordinator.handleTranscript(bench.said("sim", origin, conversation: origin == .openMicrophone ? .silence : nil))
            #expect(await bench.runs(), "\(origin)")
            #expect(await bench.overlay.hints.isEmpty, "\(origin)")
            #expect(await bench.overlay.confirmationRequests.count == 1, "\(origin): nothing more is asked")
            await bench.end(turn)
        }
    }

    @Test("what began to play after the last word says nothing of a yes that comes late")
    func soundAfterTheYes() async {
        let bench = Bench([Self.deletes])
        bench.measure.value = nil
        let turn = await bench.ask()
        bench.time.advance(by: .seconds(2))
        let yes = words(Self.yes, .openMicrophone, at: [-0.8, -0.4, 0], in: bench)
        bench.time.advance(by: .milliseconds(1_380))
        await bench.isQuiet()
        bench.playback.play(true)
        await bench.isHeard()
        await bench.coordinator.handleTranscript(yes)
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("with the call over and music left, the sound is taken away, and the next yes counts")
    func afterTheCall() async {
        let bench = Bench([Self.deletes], silences: true)
        bench.measure.value = nil
        bench.playback.play(true, call: true)
        let turn = await bench.ask()
        await bench.isHeard()
        bench.playback.play(true)
        #expect(await waitUntil { await bench.playback.isAnySoundPlaying() == false })
        bench.time.advance(by: .seconds(1))
        await bench.coordinator.handleTranscript(bench.said("sim"))
        #expect(await bench.runs())
        await bench.end(turn)
    }
}
