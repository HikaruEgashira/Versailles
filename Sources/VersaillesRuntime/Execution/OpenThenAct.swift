import Foundation
import VersaillesCore

/// "Abre o vídeo do gato astronauta e pausa", "… e coloca em tela cheia", "… e avança 1 minuto": one of the videos the page in front lists is
/// opened, and what comes after it is done on the player of the page that opens, once it is there. A key sent before that goes to a page with
/// nothing to pause, and its video then plays after all.
struct OpenThenAct {
    /// The video, by what was said of it.
    let play: PlayByName
    /// The first part of the request, as written.
    let first: Transcript
    /// What is asked of the player, as written, and as the grammar reads it.
    let rest: Transcript
    let intent: ScreenIntent

    /// The mark of the step that opens the video: the loop does the rest behind it.
    static let rationale = "open then act"
    /// The longest the page is given to have a player at all, and its player to start by itself once it is there.
    static let pageWait: Duration = .seconds(5)
    static let startWait: Duration = .seconds(3)

    /// Nil unless the words are just these two parts. What a search would have to find is no video of this page.
    init?(_ transcript: Transcript, front: AppRef?, windowTitle: String? = nil) {
        func part(_ text: String) -> Transcript {
            var part = transcript
            part.text = text
            return part
        }
        var opening: (words: Transcript, play: PlayByName)?
        guard let orders = NextOrder.after(transcript.text, firstPart: { text in
            // "Toca … e pausa" asks for two things that undo each other: whoever reads it all decides.
            guard AskedToWatch.plain(text) != nil, let play = PlayByName.read(part(text), front: front, windowTitle: windowTitle) else { return false }
            opening = (part(text), play)
            return true
        }), let opening else { return nil }
        guard let intent = PlayerGoal.intent(of: orders, in: transcript) else { return nil }
        switch intent {
        case .media(.pause): guard !FastPathEngine().namesWhatIsHeard(part(orders)) else { return nil }
        case .fullScreen(enter: true), .seekTo: break
        case let .skip(seconds): guard seconds > 0 else { return nil }
        default: return nil
        }
        (play, first, rest, self.intent) = (opening.play, opening.words, part(orders), intent)
    }

    var pauses: Bool { intent == .media(.pause) }

    /// Whether the page that opened has a player: not the one of the page before it, nor a video its list plays by itself.
    static func isOpen(_ now: AccessibilitySnapshot, since before: AccessibilitySnapshot?) -> Bool {
        AskedHere.hasAPlayer(now) && before.map { PlaybackRequest.isAnotherScreen(now, than: $0) || !AskedHere.hasAPlayer($0) } != false
    }

    /// Whether the player on `snapshot` has the control that does it. Its own: the window has a full screen too, which is not the video's.
    func hasItsControl(_ snapshot: AccessibilitySnapshot) -> Bool {
        if case .actions = ScreenIntentResolver().resolve(intent, on: snapshot) { return true }
        return false
    }

    static func alreadyStoppedMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.isPortuguese(preferredLanguages) ? "Abri. O vídeo já está parado." : "Opened. The video is already stopped."
    }
}

extension TurnRouterEngine {
    /// The press on the one video in sight that the first part of the request names; what comes after it is the loop's. Nil when the page
    /// lists none, or more than one that may be it.
    func openThenActStep(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, pointer: Point? = nil, generation: UInt64?) -> ActionStep? {
        guard let chain = OpenThenAct(transcript, front: snapshot.app, windowTitle: snapshot.windowTitle), chain.play.mayBeListed(on: snapshot) else { return nil }
        let opening = fastPath.evaluate(transcript: chain.first, sessionOpen: true, snapshot: snapshot, lastActionLine: nil)
        // The video in a post plays where it is: no page opens.
        guard !opening.stop, opening.intent == nil, chain.play.covers(opening.actions),
              VideosOnScreen.request(in: chain.first).flatMap({ VideosOnScreen(snapshot).find($0, pointer: pointer) }) == nil,
              case let .one(video) = ShownByName(snapshot).find(chain.play) else { return nil }
        let action = Action.click(target: .element(video.element.id), button: .left, count: 1)
        return ActionStep(id: UUID(), action: action, rationale: OpenThenAct.rationale, origin: .planner,
                          provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation))
    }
}
