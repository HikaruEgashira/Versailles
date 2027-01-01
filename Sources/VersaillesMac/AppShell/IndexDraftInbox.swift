import Foundation

/// The bridge can add a draft, but has no reference to a window, a microphone or a running session.
@MainActor
package final class IndexDraftInbox {
    enum Reply: String {
        case ok = "ok\n"
        case duplicate = "duplicate\n"
        case busy = "busy\n"
        case invalid = "invalid\n"
    }

    static let capacity = 16
    static let historyLimit = 128
    private static let textLimit = 16_384
    // A JSON escape can take six bytes for one byte of text. Also bound the envelope, including its LF.
    static let frameLimit = 6 * textLimit + 512

    private var waiting: [String] = []
    private var recentIDs: [String] = []

    package init() {}
    package var count: Int { waiting.count }

    func receive(_ frame: Data) -> Reply {
        guard frame.count <= Self.frameLimit, frame.last == 10, !frame.dropLast().contains(10),
              !frame.contains(0), String(data: frame, encoding: .utf8) != nil,
              let fields = try? JSONDecoder().decode([String: String].self, from: frame), fields.count == 2,
              let id = fields["id"], id.utf8.count == 64,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let text = fields["text"], text.utf8.count <= Self.textLimit,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .invalid }
        // A lost reply may be retried even after the person has opened the draft or the inbox has filled up.
        if recentIDs.contains(id) { return .duplicate }
        guard count < Self.capacity else { return .busy }
        waiting.append(text)
        recentIDs.append(id)
        if recentIDs.count > Self.historyLimit { recentIDs.removeFirst() }
        return .ok
    }

    package func canOpen(in model: InvocationPanelModel) -> Bool {
        !waiting.isEmpty && model.phase == .hidden && model.draft.isEmpty && model.question == nil
    }

    /// Only after the menu action and a successful opening. A failed preparation leaves the first draft in place.
    package func fillEmptyField(_ model: InvocationPanelModel) {
        guard model.phase == .typing, model.mode == .textOnly, model.draft.isEmpty, model.question == nil,
              !waiting.isEmpty else { return }
        model.draft = waiting.removeFirst()
    }
}
