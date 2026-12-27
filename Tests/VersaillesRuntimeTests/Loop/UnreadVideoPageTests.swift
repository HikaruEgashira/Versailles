import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Two things read the screen again before a request about a video is called done: the page that was not read yet, and the player that was pressed.
/// They share one wait, and what one of them knows is not lost to the other.
@Suite("A video whose page is not read after the press", .timeLimit(.minutes(5)))
struct UnreadVideoPageTests {
    private static let never: Duration = .seconds(1_000)
    private static let space = Action(line: "press space") ?? .wait(milliseconds: 0)
    private static let title = Action.performElementAction(ElementID(rawValue: "title0"), name: "AXPress")

    /// A page that says nothing for a moment is not a player that did as asked.
    @Test("is looked at until it shows its player", arguments: VideoBrowser.all)
    func showsItsPlayerLater(browser: VideoBrowser) async {
        for (text, plays) in [("pausa o vídeo", false), ("dá play no vídeo", true)] {
            let page = VideoStand.Page(browser: browser, second: 60, plays: !plays, isUnreadFor: .milliseconds(800))
            let did = await VideoSession.say(text, page)
            #expect(did.done == ["video-play"] && did.plays == plays && did.errors.isEmpty, "\(text) \(did)")
            var broken = page
            (broken.obeys, broken.keyReachesIt) = (false, false)
            let not = await VideoSession.say(text, broken)
            #expect(not.plays == !plays && not.errors.count == 1, "\(text) \(not)")
        }
    }

    /// The page never comes back: it is waited for once, by whichever looks first.
    @Test("is waited for once", arguments: VideoBrowser.all)
    func isWaitedForOnce(browser: VideoBrowser) async {
        for model in [nil, [Self.space]] {
            let did = await VideoSession.say("pausa o vídeo", .init(browser: browser, second: 60, spacePauses: true, isUnreadFor: Self.never), model: model, soundIsKnown: false)
            #expect(did.done.count == 1 && !did.plays && did.took < .milliseconds(2_800), "\(String(describing: model)) \(did)")
        }
    }

    /// The sound that stopped is proof enough, with no page to wait for.
    @Test("a pause that is heard waits for no page", arguments: VideoBrowser.all)
    func isHeard(browser: VideoBrowser) async {
        let did = await VideoSession.say("pausa o vídeo", .init(browser: browser, second: 60, spacePauses: true, isUnreadFor: Self.never), model: [Self.space])
        #expect(did.done == ["key space"] && !did.plays && did.errors.isEmpty && did.took < .seconds(1), "\(did)")
        #expect(!did.shown.contains(SpokenMessages.pageNotRead(acted: true)), "\(did)")
    }

    /// The page that opens takes its time to be read out of what its video is given to start.
    @Test("one that opens is given one wait to be read and to start", arguments: VideoBrowser.all)
    func opens(browser: VideoBrowser) async {
        let text = "abre o vídeo do gato astronauta e pausa"
        func took(_ unread: Duration) async -> VideoSession.Outcome {
            await VideoSession.say(text, .init(browser: browser, isList: true, startsByItself: false, isUnreadFor: unread), model: [Self.title])
        }
        let read = await took(.zero), late = await took(.milliseconds(1_200))
        #expect(!late.plays && !late.isList && late.errors.isEmpty, "\(late)")
        #expect(late.took <= read.took + .milliseconds(300), "\(read.took) \(late.took) \(late)")
        // One that starts by itself is still stopped.
        let starts = await VideoSession.say(text, .init(browser: browser, isList: true, isUnreadFor: .milliseconds(1_200)), model: [Self.title])
        #expect(!starts.plays && !starts.isList && starts.errors.isEmpty, "\(starts)")
    }
}
