import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

private struct OpenApps: FastPathApplicationResolving {
    static let names = ["Notas", "Mail"]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.names.first { TextNormalizer.normalize($0) == TextNormalizer.normalize(name) }
            .map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
    }
    func isApplicationNameContinued(_ name: String) -> Bool? { false }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

/// The start of a sentence ran at a short pause, and the person went on.
@Suite("Wake: the rest of a sentence whose start ran", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct RestOfTheSentenceTests {
    private func controller(for session: ScriptedPresence, soundPlaying: Bool? = false, tail: MicrophoneTail? = nil,
                            status: WakeStatusModel = WakeStatusModel()) -> WakeController {
        WakeController(status: status, environment: .init(
            makeAudio: { ScriptedWakeAudio() }, makeRecognizer: { ScriptedWakeRecognizer() }, unavailability: { _ in nil },
            requestMicrophoneOpened: {}, assistantIsSpeaking: { false }, soundPlaying: { soundPlaying },
            requestAtAPause: {
                RequestAtAPause(fastPath: FastPathEngine(appResolver: OpenApps()), applicationNames: { OpenApps.names }, locale: "pt-BR")
            }, clock: SteppedClock(), tail: tail), presence: session.presence)
    }

    /// Called with "aumenta o volume", which ran at the pause.
    private func wentOn(with rest: String, isBack: Bool, answers: Set<String> = []) async -> (calls: [WakeActivation], takenBack: Int) {
        let session = ScriptedPresence(), controller = controller(for: session)
        var calls: [WakeActivation] = [], takenBack = 0
        controller.open = { calls.append($0); return true }
        controller.isAnswerToTheLastRequest = { answers.contains($0) }
        controller.takeBackTheLastRequest = {
            #expect(calls.isEmpty, "before anything of the whole sentence")
            takenBack += 1
            return isBack
        }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        var call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "aumenta o volume " + rest, soundWhileSaid: false)
        call.goesOnWith = "aumenta o volume"
        await controller.called(call)
        controller.shutdown()
        await controller.settleForTesting()
        withExtendedLifetime(session) {}
        return (calls, takenBack)
    }

    @Test("what is no other request takes back what ran, and is asked whole", arguments: ["em 5", "da televisão", "não"], [true, false])
    func takesItBack(rest: String, isBack: Bool) async {
        let (calls, takenBack) = await wentOn(with: rest, isBack: isBack)
        #expect(takenBack == 1 && calls.map(\.request) == ["aumenta o volume " + rest])
        // Only what stayed done is told.
        #expect(calls.first?.continuesLastAction == !isBack && (calls.first?.goesOnWith == nil) == isBack)
    }

    /// The last request asked something, and this is for its question: nothing is undone, and nothing asked again.
    @Test("an answer is not the rest of the sentence", arguments: ["sim", "não"])
    func anAnswer(words: String) async {
        let (calls, takenBack) = await wentOn(with: words, isBack: true, answers: ["sim", "não"])
        #expect(takenBack == 0 && calls.isEmpty)
        #expect(await wentOn(with: "da televisão", isBack: true, answers: ["sim", "não"]).takenBack == 1)
    }

    @Test func anotherRequestTakesNothingBack() async {
        let (calls, takenBack) = await wentOn(with: "e abre o Mail", isBack: true)
        #expect(takenBack == 0 && calls.map(\.request) == ["e abre o Mail"])
    }

    private func opened(by rest: String, after done: String = "abre o Notas", source: WakeActivationSource = .wakePhrase,
                        soundWhileSaid: Bool? = false, hasOpened: Bool = true) async -> (calls: [WakeActivation], isFree: Bool) {
        let session = ScriptedPresence(), controller = controller(for: session, soundPlaying: soundWhileSaid)
        var calls: [WakeActivation] = []
        controller.open = { calls.append($0); return true }
        controller.isForTheAssistant = { words, _ in words.contains("Mail") }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, followUpSeconds: 60, preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        var call = WakeActivation(source: source, phrase: source == .wakePhrase ? "Versailles" : nil, request: "\(done) \(rest)", soundWhileSaid: soundWhileSaid)
        call.goesOnWith = done
        controller.lastRequestOpened = hasOpened
        await controller.called(call)
        let isFree = !controller.requestRunning
        controller.shutdown()
        await controller.settleForTesting()
        withExtendedLifetime(session) {}
        return (calls, isFree)
    }

    @Test("what is left is a request of the same call", arguments: [
        ("abre o Notas", "e fecha o Mail", "e fecha o Mail"), ("open Notas", "and close Mail", "and close Mail"),
    ])
    func whatIsLeft(done: String, rest: String, request: String) async {
        let (calls, _) = await opened(by: rest, after: done)
        #expect(calls.map(\.request) == [request])
        #expect(calls.first?.origin == .wakePhrase && calls.first?.continuesLastAction == false)
    }

    @Test("what asks for nothing more opens nothing, and the listening comes back", arguments: [
        ("abre o Notas", "por favor"), ("open Notas", "please"), ("rola pra baixo", "um pouco"),
    ])
    func nothingLeft(done: String, rest: String) async {
        let (calls, isFree) = await opened(by: rest, after: done)
        #expect(calls.isEmpty && isFree)
    }

    @Test func aChangeOfMindIsReadWhole() async {
        let (calls, _) = await opened(by: "não, o Mail")
        #expect(calls.map(\.request) == ["abre o Notas não, o Mail"])
    }

    @Test("an app that did not open is asked for again, with what is to be done in it", arguments: [
        ("abre o Notas", "e escreve comprar leite", ["abre o Notas e escreve comprar leite"]), ("abre o Notas", "por favor", []),
        ("rola pra baixo", "e abre o Mail", ["e abre o Mail"]),
    ])
    func whatDidNotOpen(done: String, rest: String, requests: [String]) async {
        let (calls, _) = await opened(by: rest, after: done, hasOpened: false)
        #expect(calls.map(\.request) == requests)
    }

    @Test func whatChangesTheActionSaysSo() async {
        let (calls, _) = await opened(by: "daqui a dez minutos", after: "pausa o vídeo")
        #expect(calls.first?.continuesLastAction == true)
    }

    /// The name was said in silence. A video that began with the action could say the rest.
    @Test("over a sound of this Mac the rest is judged as in the open window", arguments: [true, nil] as [Bool?])
    func overSound(soundWhileSaid: Bool?) async {
        let (calls, _) = await opened(by: "e apaga essa linha", soundWhileSaid: soundWhileSaid)
        #expect(calls.isEmpty)
    }

    // MARK: Orders of a sentence still being said

    private func whileSaid(_ order: String, source: WakeActivationSource = .wakePhrase, phrase: String? = "Versailles") -> WakeActivation {
        var call = WakeActivation(source: source, phrase: phrase, request: order, soundWhileSaid: false)
        call.isStillBeingSaid = true
        return call
    }

    /// `orders`: handed over while it is said. `runs`: what the app does with each one: nil refuses it, false means that the app it asked for did not come.
    private func said(_ sentence: String, orders: [String], runs: [Bool?], endsBeforeTheLast: Bool = false,
                      isStopped: Bool = false, madeRequest: Bool = true, isTyped: Bool = false,
                      source: WakeActivationSource = .wakePhrase, beforeTheEnd: (WakeController) -> Void = { _ in }) async -> (calls: [String?], stillSaid: [Bool], isFree: Bool) {
        let session = ScriptedPresence(), controller = controller(for: session, tail: isTyped ? MicrophoneTail(now: { 0 }) : nil)
        var calls: [WakeActivation] = [], runs = runs
        controller.open = { [weak controller] call in
            calls.append(call)
            guard call.isStillBeingSaid else { return true }
            guard let opens = runs.removeFirst() else { return false }
            controller?.requestStarted(opensMicrophone: false, isStillBeingSaid: true)
            controller?.lastRequestOpened = opens
            return true
        }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        if isTyped {
            controller.requestStarted(opensMicrophone: false)
            controller.requestIsTyped()
            await waitWhile { controller.requestRunning }
            await controller.settleForTesting()
        }
        for (index, order) in orders.enumerated() {
            controller.runWhileSaid(whileSaid(order, source: source))
            controller.lastRequestWasStopped = isStopped
            if controller.requestRunning, !(endsBeforeTheLast && index == orders.count - 1) { controller.requestEnded(madeRequest: madeRequest) }
        }
        beforeTheEnd(controller)
        var call = WakeActivation(source: source, phrase: "Versailles", request: sentence, soundWhileSaid: false)
        (call.goesOnWith, call.hadOrdersWhileSaid) = (orders.joined(separator: ", "), true)
        if endsBeforeTheLast {
            let whole = call
            async let end: Void = controller.called(whole)
            await Task.yield()
            #expect(calls.count == orders.count, "the rest waits for the order that runs")
            controller.requestEnded(madeRequest: true)
            await end
        } else {
            await controller.called(call)
        }
        let isFree = !controller.requestRunning
        controller.shutdown()
        await controller.settleForTesting()
        withExtendedLifetime(session) {}
        return (calls.map(\.request), calls.map(\.isStillBeingSaid), isFree)
    }

    /// The end comes to whoever called by name only once, and the side with it.
    @Test("the side of a window said after its application opened is asked for", arguments: [
        ("abre o Notas na direita", ["abre o Notas", "põe Notas na direita"]), ("abre o Notas na direita e o Mail na esquerda", ["abre o Notas", "põe Notas na direita e o Mail na esquerda"]),
        ("abre o Notas na direita e fecha o Mail", ["abre o Notas", "põe Notas na direita e fecha o Mail"]), ("abre o Notas na", ["abre o Notas"]),
    ])
    func theSideAfterTheName(sentence: String, asked: [String]) async {
        let (calls, _, isFree) = await said(sentence, orders: ["abre o Notas"], runs: [true])
        #expect(calls == asked)
        #expect(isFree == (asked.count == 1))
    }

    @Test("each order runs once, and the end asks for the rest", arguments: [false, true])
    func theRestAfterOrders(endsBeforeTheLast: Bool) async {
        let (calls, stillSaid, _) = await said("abre o Notas e rola pra baixo e fecha o Mail", orders: ["abre o Notas", "rola pra baixo"], runs: [true, false],
                                               endsBeforeTheLast: endsBeforeTheLast)
        #expect(calls == ["abre o Notas", "rola pra baixo", "e fecha o Mail"])
        #expect(stillSaid == [true, true, false])
    }

    /// The session closes the app: it has to know which.
    @Test func anOpeningTakenBackIsToldFromItOn() async {
        let (calls, _, _) = await said("rola pra baixo e abre o Notas, não, o Mail", orders: ["rola pra baixo", "abre o Notas"], runs: [true, true])
        #expect(calls == ["rola pra baixo", "abre o Notas", "abre o Notas, não, o Mail"])
    }

    @Test func aSentenceWithNothingLeftOpensNothingMore() async {
        let (calls, _, isFree) = await said("abre o Notas e abre o Mail", orders: ["abre o Notas", "abre o Mail"], runs: [true, true])
        #expect(calls == ["abre o Notas", "abre o Mail"] && isFree)
    }

    /// Saving any setting closes the window too, and a sentence said outside it goes on.
    @Test("the window closed ends the sentence said in it, and no other", arguments: [
        (WakeActivationSource.wakePhrase, ["abre o Notas", "e fecha o Mail"]), (.followUp, ["abre o Notas"]),
    ])
    func theWindowClosedMeanwhile(source: WakeActivationSource, asked: [String]) async {
        let (calls, _, _) = await said("abre o Notas e fecha o Mail", orders: ["abre o Notas"], runs: [true], source: source) { $0.endWindow() }
        #expect(calls == asked)
    }

    @Test("what nobody knows to have run is not done again") func forgotten() async {
        let (calls, _, isFree) = await said("abre o Notas e fecha o Mail", orders: ["abre o Notas"], runs: [true]) { $0.wordsInDoubtTaken() }
        #expect(calls == ["abre o Notas"] && !isFree, "the words that were in doubt are the request now")
    }

    /// A controller that listens, with what it opened. `starts`: whether the app takes each order.
    private func listening(_ session: ScriptedPresence, starts: Bool = true,
                           status: WakeStatusModel = WakeStatusModel()) async -> (controller: WakeController, calls: Calls) {
        let controller = controller(for: session, status: status), calls = Calls()
        controller.open = { [weak controller] in
            calls.all.append($0)
            if starts { controller?.requestStarted(opensMicrophone: false, isStillBeingSaid: $0.isStillBeingSaid) }
            return true
        }
        controller.isForTheAssistant = { _, _ in true }
        controller.lastRequestOpened = true
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        return (controller, calls)
    }

    @MainActor private final class Calls {
        var all: [WakeActivation] = []
        var requests: [String?] { all.map(\.request) }
    }

    private func end(of sentence: String, after order: String) -> WakeActivation {
        var call = WakeActivation(source: .wakePhrase, phrase: "Versailles", request: sentence, soundWhileSaid: false)
        (call.goesOnWith, call.hadOrdersWhileSaid) = (order, true)
        return call
    }

    private func close(_ controller: WakeController, _ session: ScriptedPresence) async {
        controller.shutdown()
        await controller.settleForTesting()
        withExtendedLifetime(session) {}
    }

    /// "…e abre o Mail e… não": kept for when the first is over, it would open after the "não".
    @Test("an order that comes while another runs waits for the end of the sentence") func oneAtATime() async {
        let session = ScriptedPresence(), (controller, calls) = await listening(session)
        for order in ["abre o Notas", "abre o Mail"] { controller.runWhileSaid(whileSaid(order)) }
        controller.requestEnded(madeRequest: true)
        for _ in 0..<10 { await Task.yield() }
        #expect(calls.requests == ["abre o Notas"] && !controller.requestRunning)
        await controller.called(end(of: "abre o Notas e abre o Mail", after: "abre o Notas, abre o Mail"))
        #expect(calls.requests == ["abre o Notas", "e abre o Mail"])
        await close(controller, session)
    }

    @Test("the test of the settings, turned on meanwhile, ends the sentence for the next one too") func theTestMeanwhile() async {
        let session = ScriptedPresence(), status = WakeStatusModel(), (controller, calls) = await listening(session, status: status)
        controller.runWhileSaid(whileSaid("abre o Notas"))
        controller.requestEnded(madeRequest: true)
        status.isTesting = true
        await controller.called(end(of: "abre o Notas e fecha o Mail", after: "abre o Notas"))
        status.isTesting = false
        await controller.settleForTesting()
        controller.runWhileSaid(whileSaid("rola pra baixo"))
        controller.requestEnded(madeRequest: true)
        await controller.called(end(of: "rola pra baixo e fecha o Mail", after: "rola pra baixo"))
        #expect(calls.requests == ["abre o Notas", "rola pra baixo", "e fecha o Mail"])
        await close(controller, session)
    }

    @Test("nothing runs with the screen locked, even before the system tells") func locked() async {
        let session = ScriptedPresence(), (controller, calls) = await listening(session)
        session.facts.locked = true
        controller.runWhileSaid(whileSaid("abre o Notas"))
        #expect(calls.requests.isEmpty)
        await close(controller, session)
    }

    @Test("with no name, an order is as much a request as at the end of the sentence", arguments: [true, false])
    func isJudged(hasName: Bool) async {
        let session = ScriptedPresence(), (controller, calls) = await listening(session)
        controller.runWhileSaid(whileSaid("abre o Notas", source: .followUp, phrase: hasName ? "Versailles" : nil))
        #expect(calls.all.map(\.isJudgedRequest) == [!hasName])
        await close(controller, session)
    }

    @Test("an order the app gave up before it began is asked again with the rest") func givenUp() async {
        let session = ScriptedPresence(), (controller, calls) = await listening(session, starts: false)
        controller.runWhileSaid(whileSaid("abre o Notas"))
        controller.callGivenUp()
        await controller.called(end(of: "abre o Notas e fecha o Mail", after: "abre o Notas"))
        #expect(calls.requests == ["abre o Notas", "abre o Notas e fecha o Mail"])
        await close(controller, session)
    }

    @Test("a shortcut pressed with an order on its way is its own request, and ends the sentence")
    func aShortcutMeanwhile() async {
        let session = ScriptedPresence(), controller = controller(for: session)
        controller.open = { _ in true }
        controller.apply(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await controller.settleForTesting()
        controller.runWhileSaid(whileSaid("abre o Notas"))
        controller.requestStarted(opensMicrophone: false)
        await controller.settleForTesting()
        #expect(await controller.listenerForTesting?.state == .busy)
        controller.shutdown()
        await controller.settleForTesting()
        withExtendedLifetime(session) {}
    }

    @Test("over the typing field an order waits for the end of the sentence")
    func overTheTypingField() async {
        let (calls, _, _) = await said("abre o Notas e abre o Mail", orders: ["abre o Notas"], runs: [true], isTyped: true)
        #expect(calls == ["abre o Notas e abre o Mail"])
    }

    @Test("an order the person stopped, or closed before it was made, takes the rest of the sentence with it", arguments: [true, false])
    func aStopIsOfTheWholeSentence(isStopped: Bool) async {
        let (calls, _, isFree) = await said("abre o Notas e abre o Mail e escreve bom dia", orders: ["abre o Notas", "abre o Mail"], runs: [true, true],
                                            isStopped: isStopped, madeRequest: isStopped)
        #expect(calls == ["abre o Notas"] && isFree)
    }

    @Test("what was refused, or did not come, is asked again whole, and nothing after it ran", arguments: [nil, false])
    func whatDidNotRun(first: Bool?) async {
        let whole = "abre o Notas e abre o Mail e escreve bom dia"
        let (calls, _, _) = await said(whole, orders: ["abre o Notas", "abre o Mail"], runs: [first, true])
        #expect(calls == ["abre o Notas", whole])
    }
}
