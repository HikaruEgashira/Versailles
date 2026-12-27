import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A plain video of a page, moved by the time that was said and by no model, and never called done before the player shows it.
@Suite("A video on the page", .timeLimit(.minutes(5)))
struct VideoOnThePageTests {
    @Test("goes by the time that was said", arguments: VideoBrowser.all)
    func moves(browser: VideoBrowser) async {
        let requests = [
            ("avança 10 segundos no vídeo", 70), ("avança 10 segundos", 70), ("volta 30 segundos", 30), ("pula 1 minuto", 120), ("vai pro minuto 5", 300),
            ("skip 10 seconds", 70), ("go back 30 seconds", 30), ("skip ahead 1 minute", 120), ("go to minute 5", 300)
        ]
        for (text, goal) in requests {
            for plays in [true, false] {
                let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: plays))
                #expect(did.asked == 0 && did.done == ["bar"] && abs(did.second - goal) <= 2 && did.plays == plays && did.errors.isEmpty, "\(text) \(plays) \(did)")
            }
        }
    }

    /// The words of Safari leave the seconds out past an hour, and the bar still tells them.
    @Test("goes by the time that was said in a long one", arguments: VideoBrowser.all)
    func movesALongOne(browser: VideoBrowser) async {
        for (text, goal) in [("avança 2 minutos", 4_120), ("go back 5 minutes", 3_700)] {
            let did = await VideoSession.say(text, .init(browser: browser, second: 4_000, total: 7_800))
            #expect(did.asked == 0 && did.done == ["bar"] && abs(did.second - goal) <= 8 && did.errors.isEmpty, "\(text) \(did)")
        }
    }

    @Test("its hidden controls are brought up first", arguments: VideoBrowser.all)
    func movesWithItsControlsAway(browser: VideoBrowser) async {
        let did = await VideoSession.say("avança 10 segundos no vídeo", .init(browser: browser, second: 60, hidesControls: true))
        #expect(did.asked == 0 && did.done == ["bar"] && abs(did.second - 70) <= 2 && did.errors.isEmpty, "\(did)")
    }

    /// The model's arrow goes half the way: the bar takes it the rest.
    @Test("an arrow that went too little is made up for", arguments: VideoBrowser.all)
    func theModelsArrow(browser: VideoBrowser) async {
        for text in ["avança 10 segundos no vídeo", "skip the video 10 seconds"] {
            for (arrow, done) in [(5, ["key right", "bar"]), (0, ["key right", "bar"]), (10, ["key right"])] {
                let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: false, arrow: arrow), model: [Self.right])
                #expect(did.done == done && abs(did.second - 70) <= 2 && did.errors.isEmpty, "\(text) \(arrow) \(did)")
            }
        }
    }

    /// Past an hour the seconds are only worked out: too little to hold ten of them against the model.
    @Test("an arrow in a long one is not doubted", arguments: VideoBrowser.all)
    func theModelsArrowInALongOne(browser: VideoBrowser) async {
        let did = await VideoSession.say("avança 10 segundos no vídeo", .init(browser: browser, second: 4_000, total: 7_800, arrow: 10), model: [Self.right])
        #expect(did.done == ["key right"] && abs(did.second - 4_010) <= 2 && did.errors.isEmpty, "\(did)")
    }

    /// Space scrolls this page: its own button, once.
    @Test("a pause that the model's key did not make is made", arguments: VideoBrowser.all)
    func theModelsSpace(browser: VideoBrowser) async {
        for text in ["pausa o vídeo", "dá um jeito e pausa o vídeo", "pause the video"] {
            let did = await VideoSession.say(text, .init(browser: browser, second: 60), model: [Self.space])
            #expect(did.done == ["key space", "video-play"] && !did.plays && did.errors.isEmpty, "\(text) \(did)")
            // Where the key does it, nothing else is pressed: it would play again.
            let enough = await VideoSession.say(text, .init(browser: browser, second: 60, spacePauses: true), model: [Self.space])
            #expect(enough.done == ["key space"] && !enough.plays && enough.errors.isEmpty, "\(text) \(enough)")
        }
        for text in ["dá play no vídeo", "play the video"] {
            let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: false), model: [Self.space])
            #expect(did.done == ["key space", "video-play"] && did.plays && did.errors.isEmpty, "\(text) \(did)")
        }
    }

    @Test("what the player does not do is told, and not called done", arguments: VideoBrowser.all)
    func aPlayerThatDoesNotObey(browser: VideoBrowser) async {
        for (text, key) in [("pausa o vídeo", Self.space), ("pause the video", Self.space), ("avança 10 segundos no vídeo", Self.right)] {
            let page = VideoStand.Page(browser: browser, second: 60, arrow: 0, obeys: false)
            let did = await VideoSession.say(text, page, model: [key])
            #expect(did.plays && did.done.count == 2 && did.errors.count == 1, "\(text) \(did)")
        }
    }

    /// The app's own press is looked at too.
    @Test("its own button that does nothing is not called done", arguments: VideoBrowser.all)
    func itsOwnButton(browser: VideoBrowser) async {
        let did = await VideoSession.say("pausa o vídeo", .init(browser: browser, second: 60, obeys: false, keyReachesIt: false))
        #expect(did.plays && did.errors.count == 1, "\(did)")
        let fine = await VideoSession.say("dá play no vídeo", .init(browser: browser, second: 60, plays: false))
        #expect(fine.plays && fine.done == ["video-play"] && fine.asked == 0 && fine.errors.isEmpty, "\(fine)")
    }

    /// Some players call their button the same whether they play or not. The sound, the time, or the button being down tells then.
    @Test("a button with one name for good is not taken for a failure", arguments: VideoBrowser.all)
    func oneNameForGood(browser: VideoBrowser) async {
        for (text, plays, key) in [("dá play no vídeo", true, Self.space), ("play the video", true, Self.space), ("pausa o vídeo", false, Self.space), ("pause the video", false, Self.space)] {
            for (tellsTime, saysItIsDown, elsewhere) in [(true, false, false), (true, false, true), (false, true, true), (false, false, false), (false, false, true)] {
                // Browsers keep their sound open for some seconds.
                let page = VideoStand.Page(browser: browser, second: 60, plays: !plays, spacePauses: true, alwaysSaysPlay: plays, saysItIsDown: saysItIsDown,
                                           tellsTime: tellsTime, soundStays: .seconds(5))
                let did = await VideoSession.say(text, page, soundElsewhere: elsewhere)
                #expect(did.done == ["video-play"] && did.plays == plays && did.asked == 0 && did.errors.isEmpty, "\(text) \(tellsTime) \(saysItIsDown) \(elsewhere) \(did)")
                // Pressed once more after the model's key, it would undo it. With no time, no sign and another sound, nothing tells.
                guard tellsTime || saysItIsDown else { continue }
                let model = await VideoSession.say(text, page, model: [key], soundElsewhere: elsewhere)
                #expect(model.done == ["key space"] && model.plays == plays && model.errors.isEmpty, "\(text) \(tellsTime) \(saysItIsDown) \(elsewhere) \(model)")
            }
        }
    }

    /// With another sound on, the time that stands still, or goes on, is what tells.
    @Test("a button with one name for good that does nothing is told", arguments: VideoBrowser.all)
    func oneNameForGoodThatDoesNothing(browser: VideoBrowser) async {
        for (text, plays) in [("dá play no vídeo", true), ("pause the video", false)] {
            for elsewhere in [false, true] {
                let page = VideoStand.Page(browser: browser, second: 60, plays: !plays, obeys: false, alwaysSaysPlay: plays)
                let did = await VideoSession.say(text, page, soundElsewhere: elsewhere)
                #expect(did.done == ["video-play"] && did.plays == !plays && did.errors.count == 1, "\(text) \(elsewhere) \(did)")
            }
        }
    }

    /// What is added to a play or a pause that went right: one reading after the press, and no wait.
    @Test("one that did as asked is read once", arguments: VideoBrowser.all)
    func isReadOnce(browser: VideoBrowser) async {
        for (text, plays) in [("dá play no vídeo", true), ("pausa o vídeo", false)] {
            let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: !plays))
            #expect(did.done == ["video-play"] && did.plays == plays && did.readings == 1 && did.after == .zero, "\(text) \(did)")
        }
    }

    /// Said while the player is still being read: it is done at once, and the first one says nothing more.
    @Test("the next request does not wait for the reading", arguments: VideoBrowser.all)
    func theNextRequest(browser: VideoBrowser) async {
        let did = await VideoSession.say("pausa o vídeo", .init(browser: browser, second: 60), then: "avança 10 segundos no vídeo")
        #expect(did.done == ["video-play", "bar"] && !did.plays && abs(did.second - 70) <= 2 && did.errors.isEmpty, "\(did)")
    }

    /// The music is what is heard, and the video of the page stands stopped: nothing on the page is touched, nor asked about.
    @Test("pausing the music leaves the video alone", arguments: VideoBrowser.all)
    func theMusic(browser: VideoBrowser) async {
        for text in ["pausa a música", "pause the music"] {
            let did = await VideoSession.say(text, .init(browser: browser, second: 60, plays: false, keyReachesIt: false), soundElsewhere: true)
            #expect(did.done == ["media key"] && !did.plays && did.asked == 0 && did.errors.isEmpty, "\(text) \(did)")
        }
        // Nor when the model pressed the key.
        let did = await VideoSession.say("pausa a música", .init(browser: browser, second: 60, plays: true, keyReachesIt: false), model: [ScreenIntentResolver.mediaKey],
                                         soundElsewhere: true)
        #expect(did.done == ["media key"] && did.plays && did.errors.isEmpty, "\(did)")
    }

    /// Of two, the one that plays.
    @Test("of two videos, the one that plays is paused", arguments: VideoBrowser.all)
    func theOneThatPlays(browser: VideoBrowser) async {
        for text in ["pausa o vídeo", "pause the video"] {
            let small = await VideoSession.say(text, .init(browser: browser, second: 60, plays: false, another: true, keyReachesIt: false))
            #expect(!small.plays && !small.anotherPlays && small.done.last == "another-play" && small.errors.isEmpty, "\(text) \(small)")
            let large = await VideoSession.say(text, .init(browser: browser, second: 60, plays: true, another: false))
            #expect(!large.plays && !large.anotherPlays && large.errors.isEmpty, "\(text) \(large)")
        }
    }

    private static let space = action("press space"), right = action("press right")
    private static func action(_ line: String) -> Action { Action(line: line) ?? .wait(milliseconds: 0) }
}

/// The times a player writes, as each browser writes them.
@Suite("The time of a player")
struct PlayerTimeTests {
    @Test(arguments: [
        ("0:10", 10, true), ("-9:20", -560, true), ("Elapsed: 10 seconds", 10, true), ("Restante: 10 minutos e 27 segundos", 627, true),
        ("Remaining: 9 minutes, 5 seconds", 545, true), ("1 hour, 2 minutes", 3_720, false), ("Decorrido: 1 hora e 3 segundos", 3_603, true), ("Duration: 10:32", 632, true)
    ])
    func alone(text: String, seconds: Int, isToTheSecond: Bool) {
        let time = ScreenIntentResolver.timeAlone(text)
        #expect(time?.seconds == seconds && time?.isToTheSecond == isToTheSecond, "\(text) \(String(describing: time))")
    }

    @Test(arguments: ["0.016", "Velocidade: 2", "Elapsed", "10 vídeos", "há 3 dias", ""])
    func isNone(text: String) { #expect(ScreenIntentResolver.timeAlone(text) == nil, "\(text)") }

    @Test(arguments: VideoBrowser.all)
    func ofThePlayer(browser: VideoBrowser) {
        for (second, total) in [(0, 632), (5, 632), (60, 632), (400, 632), (630, 632), (4_000, 7_800)] {
            let elements = browser.player("video", VideoStand.frame, second: second, of: total, playing: true, shows: true, fullScreen: false)
            let time = ScreenIntentResolver.mediaTime(in: browser.page("Vídeo", elements))
            // Past an hour the words of one of them leave out up to a minute of the whole.
            #expect(time.map { abs($0.current - second) <= (total > 3_600 ? 60 : 0) && abs($0.total - total) <= (total > 3_600 ? 120 : 0) } == true,
                    "\(second) \(total) \(String(describing: time))")
        }
    }
}
