import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

@Suite("Index 01 drafts") @MainActor
struct IndexDraftInboxTests {
    private let id = String(repeating: "a1", count: 32)

    private func line(_ number: Int, text: String = "Sample") throws -> Data {
        var data = try JSONEncoder().encode(["id": String(format: "%064x", number), "text": text])
        data.append(10)
        return data
    }

    @Test func oneUTF8LineWithAnIDAndNonblankText() throws {
        let inbox = IndexDraftInbox()
        let frame = try line(5)
        for malformed in [
            Data(), Data(frame.dropLast()), frame + frame, Data([0xff, 10]),
            Data("{\"id\":\"\(id)\",\"text\":0}\n".utf8),
            Data("{\"id\":\"\(id)\",\"text\":\"X\",\"submit\":\"yes\"}\n".utf8),
            Data("{\"id\":\"\(id.uppercased())\",\"text\":\"X\"}\n".utf8),
            Data("{\"id\":\"\(id.dropLast())\",\"text\":\"X\"}\n".utf8),
            Data("{\"id\":\"\(id.dropLast())z\",\"text\":\"X\"}\n".utf8),
            try line(0, text: ""), try line(1, text: " \t\n"),
            try line(2, text: String(repeating: "🪴", count: 4096) + "x"),
            Data(repeating: 32, count: IndexDraftInbox.frameLimit) + frame,
        ] {
            #expect(inbox.receive(malformed) == .invalid)
        }
        #expect(inbox.count == 0)
        #expect(inbox.receive(try line(2, text: String(repeating: "🪴", count: 4096))) == .ok)
    }

    @Test func aFullInboxRemembersAcceptedIDsAndCanRetryABusyOne() throws {
        let inbox = IndexDraftInbox()
        let model = InvocationPanelModel()
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        for n in 0..<IndexDraftInbox.capacity {
            #expect(inbox.receive(try line(n, text: "Sample \(n)")) == .ok)
        }
        #expect(inbox.receive(try line(0)) == .duplicate)
        #expect(inbox.receive(try line(1000)) == .busy)
        #expect(inbox.count == IndexDraftInbox.capacity)
        for n in 0..<IndexDraftInbox.capacity {
            inbox.fillEmptyField(model)
            #expect(model.draft == "Sample \(n)")
            model.resetComposer()
        }
        #expect(inbox.receive(try line(0)) == .duplicate)
        #expect(inbox.receive(try line(1000)) == .ok)
        inbox.fillEmptyField(model)
        for n in 1...IndexDraftInbox.historyLimit {
            model.resetComposer()
            #expect(inbox.receive(try line(1000 + n)) == .ok)
            inbox.fillEmptyField(model)
        }
        #expect(inbox.receive(try line(1000)) == .ok)
        #expect(inbox.count == 1)
    }

    @Test func onlyAnEmptyNewTextFieldCanTakeTheFirstDraft() throws {
        let inbox = IndexDraftInbox()
        let model = InvocationPanelModel()
        #expect(!inbox.canOpen(in: model))
        #expect(inbox.receive(try line(0)) == .ok)
        #expect(inbox.canOpen(in: model))
        for phase in [InvocationPanelModel.Phase.hidden, .failed, .submitting, .ready, .listening] {
            model.update(phase: phase, mode: .textOnly, announcement: nil, audioLevel: 0)
            inbox.fillEmptyField(model)
            #expect(model.draft.isEmpty && inbox.count == 1)
        }
        model.update(phase: .typing, mode: .unified, announcement: nil, audioLevel: 0)
        inbox.fillEmptyField(model)
        #expect(model.draft.isEmpty && inbox.count == 1)
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        model.showQuestion("Which sample?")
        inbox.fillEmptyField(model)
        #expect(model.draft.isEmpty && inbox.count == 1)
        model.showQuestion(nil)
        model.draft = "Local"
        inbox.fillEmptyField(model)
        #expect(model.draft == "Local" && inbox.count == 1)
        model.update(phase: .hidden, mode: .textOnly, announcement: nil, audioLevel: 0)
        #expect(!inbox.canOpen(in: model))
    }

    @Test func arrivalDoesNotPresentAndOpeningDoesNotSubmit() async throws {
        let inbox = IndexDraftInbox()
        let model = InvocationPanelModel()
        let probe = Probe()
        var presentations = 0
        let controller = InvocationPanelController(
            model: model, voice: probe, coordinator: probe, idleTimeout: UnexercisedClocks.idleTimeout,
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: { presentations += 1 },
            dismiss: {}, announce: { _ in }, frontmostApplication: { nil })
        let sample = "Sample 一\nSample 二"
        #expect(inbox.receive(try line(4, text: sample)) == .ok)
        #expect(presentations == 0 && model.phase == .hidden && model.draft.isEmpty)
        controller.open(mode: .textOnly)
        inbox.fillEmptyField(model)
        #expect(presentations == 1 && model.phase == .typing)
        #expect(model.draft == sample && model.composer.rawText == sample)
        #expect(model.mentionedApplications.isEmpty)
        model.draft = "Edited"
        #expect(inbox.receive(try line(5)) == .ok)
        #expect(!inbox.canOpen(in: model))
        #expect(presentations == 1 && model.draft == "Edited")
        controller.escapePressed()
        await controller.shutdown()
        #expect(model.phase == .hidden && model.draft.isEmpty && inbox.count == 1)
    }

    private struct Probe: InvocationVoiceControlling, InvocationTurnCoordinating {
        let events = AsyncStream<VoiceEvent> { _ in }
        let errors = AsyncStream<VersaillesError> { _ in }
        let level = AsyncStream<Float> { _ in }
        func startListening(locale: String, format: AudioFormat) async throws { Issue.record("Opened the microphone") }
        func stopListening() async {}
        func interrupt() async {}
        func isComing(_ transcript: Transcript) { Issue.record("Submitted a draft") }
        func runTurn(transcript: Transcript) async { Issue.record("Ran a draft") }
    }
}
