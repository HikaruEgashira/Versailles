import Foundation
import VersaillesCore

/// The first readings of a browser just opened have the things of its page and place none of them (`AccessibilitySnapshot.isPageUnread`).
/// Taken for the page, that says "no video here", "stopped already" or "done". A request decided by what the page shows reads it again
/// first, and stops at the first reading that shows something. A page already read costs nothing here.
enum UnreadPage {
    /// The page never showed anything: the person is told, and nothing is done on it.
    struct NotRead: Error {}

    /// How long the page is read again for, and the rest between two readings. A page nobody can see ends here too.
    static let ceiling: Duration = .milliseconds(1_500)
    static let rest: Duration = .milliseconds(40)

    /// Whether what the page shows decides `transcript`: a video, the media, something pressed by its name or its place. What the words settle by
    /// themselves, and what only a model reads, goes on as it was.
    static func decides(_ transcript: Transcript) -> Bool {
        if VideosOnScreen.request(in: transcript) != nil || PlayerControls.playsOrPauses(transcript) || PlayerControls.need(of: transcript) != nil { return true }
        let decision = FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard !decision.stop, decision.route != .ignore else { return false }
        if case .item? = decision.intent { return true }
        return decision.actions.isEmpty && AskedHere(transcript, on: nil)?.isOnlyHere == true
    }

    /// Whether a model may not press the play key for `transcript` over a page that was not read. The key goes to whatever plays media in the system,
    /// not to the page: with nothing playing, it opens the music application. It stays for the music or the sound, by its name, and for a pause of
    /// what is heard.
    static func refusesThePlayKey(for transcript: Transcript, audioPlaying: Bool?) -> Bool {
        let words = FastPathEngine()
        guard decides(transcript), !words.namesWhatIsHeard(transcript) else { return false }
        let intent = words.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil).intent
        return !(intent == .media(.pause) && audioPlaying == true)
    }

    static let playKeyNote = "Your press of the play key was not run: the page in front was not read, and that key goes to any application that plays "
        + "media, not to this page. Act on the player you see on this screen, or say it cannot be done."

    /// The first reading that shows something of the page. Nil when none does before the ceiling.
    static func read(on clock: TextModelWaitClock, by observer: any Observer) async throws -> ObservationUpdate? {
        let end = clock.now().advanced(by: ceiling)
        while true {
            let update = try await observer.readNow()
            if !update.snapshot.isPageUnread { return update }
            guard clock.now() < end else { return nil }
            try await clock.sleep(min(end, clock.now().advanced(by: rest)))
        }
    }
}
