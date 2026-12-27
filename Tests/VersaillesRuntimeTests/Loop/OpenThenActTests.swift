import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A video of the list is opened and then stopped, enlarged or moved, on the player of its page and with no model.
@Suite("Opening a video and acting on it", .timeLimit(.minutes(5)))
struct OpenThenActTests {
    private static let pausing = [
        "abre o vídeo do gato astronauta e pausa o vídeo", "abre o vídeo do gato astronauta e pausa", "abre o vídeo do gato astronauta e depois pausa ele",
        "open the gato astronauta video and pause it", "open the gato astronauta video and then pause the video"
    ]

    @Test("is paused once it plays, however late its player comes", arguments: VideoBrowser.all)
    func pauses(browser: VideoBrowser) async {
        for text in Self.pausing {
            for takes in [Duration.zero, .seconds(2), .seconds(4)] {
                let did = await VideoSession.say(text, .init(browser: browser, isList: true, takes: takes))
                #expect(did.asked == 0 && !did.isList && !did.plays && did.done == ["title0", "video-play"] && did.errors.isEmpty, "\(text) \(takes) \(did)")
                #expect(did.took <= takes + .seconds(1), "\(text) \(takes) \(did.took)")
            }
        }
    }

    /// Nothing is pressed, which would start it, and the person is told.
    @Test("one that does not start by itself is left stopped", arguments: VideoBrowser.all)
    func neverStarts(browser: VideoBrowser) async {
        for text in Self.pausing {
            let did = await VideoSession.say(text, .init(browser: browser, isList: true, takes: .seconds(1), startsByItself: false))
            #expect(did.asked == 0 && !did.isList && !did.plays && did.done == ["title0"] && did.errors.isEmpty, "\(text) \(did)")
            #expect(did.shown.contains(OpenThenAct.alreadyStoppedMessage()), "\(text) \(did)")
            #expect(did.took >= .seconds(3) && did.took <= .seconds(5), "\(text) \(did.took)")
        }
    }

    /// The buttons are only there under the pointer, and nothing else tells that it plays.
    @Test("one that plays in silence with its buttons away is paused", arguments: VideoBrowser.all)
    func hidden(browser: VideoBrowser) async {
        for soundIsKnown in [true, false] {
            let did = await VideoSession.say(Self.pausing[0], .init(browser: browser, isList: true, hidesControls: true), soundIsKnown: soundIsKnown)
            #expect(did.asked == 0 && !did.plays && did.done == ["title0", "video-play"] && did.errors.isEmpty, "\(did)")
        }
    }

    @Test("music that was on goes on", arguments: VideoBrowser.all)
    func overMusic(browser: VideoBrowser) async {
        let did = await VideoSession.say(Self.pausing[0], .init(browser: browser, isList: true, takes: .seconds(1), keyReachesIt: false), soundElsewhere: true)
        #expect(did.asked == 0 && !did.plays && did.done == ["title0", "video-play"] && did.errors.isEmpty, "\(did)")
    }

    @Test("goes to full screen by the video's own button", arguments: VideoBrowser.all)
    func fullScreen(browser: VideoBrowser) async {
        for text in ["abre o vídeo do gato astronauta e coloca em tela cheia", "open the gato astronauta video and put it in full screen"] {
            for hides in [false, true] {
                let did = await VideoSession.say(text, .init(browser: browser, isList: true, takes: .seconds(2), hidesControls: hides))
                #expect(did.asked == 0 && did.isFullScreen && did.plays && did.done == ["title0", "video-full"] && did.errors.isEmpty, "\(text) \(hides) \(did)")
            }
        }
    }

    @Test("locking the screen after opening the video stops the request before full screen", arguments: VideoBrowser.all)
    func lockedAfterOpening(browser: VideoBrowser) async {
        let did = await VideoSession.say("abre o vídeo do gato astronauta e coloca em tela cheia", .init(browser: browser, isList: true), locksAfterOpening: true)
        #expect(!did.isList && did.done == ["title0"] && did.asked == 0)
        #expect(did.shown.last == ScreenOutOfReach.locked.message())
    }

    @Test("goes to the time that was said", arguments: VideoBrowser.all)
    func moves(browser: VideoBrowser) async {
        for (text, goal) in [("abre o vídeo do gato astronauta e avança 1 minuto", 60), ("abre o vídeo do gato astronauta e vai pro minuto 5", 300),
                             ("open the gato astronauta video and skip 1 minute", 60)] {
            let did = await VideoSession.say(text, .init(browser: browser, isList: true, takes: .seconds(2)))
            #expect(did.asked == 0 && abs(did.second - goal) <= 3 && did.done == ["title0", "bar"] && did.errors.isEmpty, "\(text) \(did)")
        }
    }

    @Test("a pause that its button does not make is told", arguments: VideoBrowser.all)
    func doesNotObey(browser: VideoBrowser) async {
        let did = await VideoSession.say(Self.pausing[0], .init(browser: browser, isList: true, obeys: false))
        #expect(did.asked == 0 && did.plays && did.errors.count == 1, "\(did)")
    }

    /// Its button says "Play" for good: that is no proof that it is stopped, and one press would be a guess.
    @Test("one that plays under a button that never changes is not called stopped", arguments: VideoBrowser.all)
    func oneNameForGood(browser: VideoBrowser) async {
        let did = await VideoSession.say(Self.pausing[0], .init(browser: browser, isList: true, alwaysSaysPlay: true))
        #expect(did.asked == 1 && did.done == ["title0"] && !did.shown.contains(OpenThenAct.alreadyStoppedMessage()), "\(did)")
    }

    @Test("reads two parts, a video and what is done to its player", arguments: [
        ("abre o vídeo do gato astronauta e pausa", ScreenIntent.media(.pause)), ("abre o vídeo do gato, depois pausa", .media(.pause)),
        ("abre o vídeo do gato astronauta e coloca em tela cheia", .fullScreen(enter: true)), ("abre o vídeo do gato astronauta e avança 1 minuto", .skip(seconds: 60)),
        ("open the gato astronauta video and pause it", .media(.pause)), ("open the astronaut cat video and go to minute 2", .seekTo(seconds: 120))
    ])
    func reads(text: String, intent: ScreenIntent) {
        #expect(OpenThenAct(LoopTestFixtures.asked(text), front: nil)?.intent == intent, "\(text)")
    }

    /// Other things opened, other orders after, or one order only.
    @Test("leaves everything else as it was", arguments: [
        "abre o vídeo do gato astronauta", "pausa o vídeo", "abre o Notas e pausa a música", "abre o vídeo do gato astronauta e pausa a música",
        "abre o vídeo do gato astronauta e curte", "abre o vídeo do gato astronauta e manda pra Ana", "toca o vídeo do gato astronauta e pausa",
        "abre o vídeo do gato astronauta e volta 10 segundos", "abre a pasta de vídeos e coloca em tela cheia", "abre o vídeo do tom e jerry",
        "open the astronaut cat video", "open Notes and pause the music", "open the astronaut cat video and like it", "open the astronaut cat video and pause the music"
    ])
    func nearMisses(text: String) {
        #expect(OpenThenAct(LoopTestFixtures.asked(text), front: nil) == nil, "\(text)")
    }

    /// The page lists no such video: the request goes as it always did.
    @Test("a video that is not in sight is not guessed", arguments: VideoBrowser.all)
    func notInSight(browser: VideoBrowser) async {
        for text in ["abre o vídeo do cachorro surfista e pausa", "open the surfing dog video and pause it"] {
            let did = await VideoSession.say(text, .init(browser: browser, isList: true))
            #expect(did.isList && did.done.isEmpty, "\(text) \(did)")
        }
    }
}
