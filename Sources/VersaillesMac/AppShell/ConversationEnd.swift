import Foundation
import VersaillesRuntime

/// Forgets what was just said and answered when nobody is at this Mac any more (locked, asleep, another user) and when the
/// call by voice is turned off. Only notifications of the system: nothing runs while it waits.
@MainActor
public final class ConversationEnd {
    private let conversation: RecentConversation
    private let presence: SessionPresence
    private let defaults: UserDefaults
    private let personLeft: @MainActor () -> Void
    private var wasOn = false
    private var settings: (any NSObjectProtocol)?

    /// `personLeft`: what was asked for goes too.
    public convenience init(of conversation: RecentConversation, personLeft: @escaping @MainActor () -> Void) {
        self.init(of: conversation, presence: SessionPresence(), defaults: .standard, personLeft: personLeft)
    }

    init(of conversation: RecentConversation, presence: SessionPresence, defaults: UserDefaults,
         personLeft: @escaping @MainActor () -> Void = {}) {
        self.conversation = conversation
        self.presence = presence
        self.defaults = defaults
        self.personLeft = personLeft
    }

    public var personIsAway: Bool { presence.hasLeft }

    public func start() {
        guard settings == nil else { return }
        presence.start(changed: { _ in }, personLeft: { [conversation, personLeft] in
            conversation.personLeft()
            personLeft()
        })
        wasOn = WakeSettings.load(from: defaults).isActive
        settings = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
    }

    private func settingsChanged() {
        let isOn = WakeSettings.load(from: defaults).isActive
        if wasOn, !isOn { conversation.forget() }
        wasOn = isOn
    }
}
