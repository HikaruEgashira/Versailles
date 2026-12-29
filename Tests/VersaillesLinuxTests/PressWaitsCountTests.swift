import Testing
import VersaillesRuntime
@testable import VersaillesLinux

/// Who waits for its turn is counted once per press: from the press until its request begins, or until it is over. A press that waits in
/// line again, behind a request, counts again until its turn comes, and a press that is over no longer counts.
@Suite("Presses waiting for their turn are counted once")
struct PressWaitsCountTests {
    @Test func aPressThatWaitsAgainIsCountedAgain() async throws {
        let session = LinuxVoiceSession()
        _ = session.pressBegins(nil)
        #expect(session.pressWaits, "the press is waiting for its turn")
        // Its turn comes, and a request is in the way: it is in line again.
        #expect(await session.opens({ session.pressIsTaken(); return false }, gaveUp: {}) == false)
        #expect(!session.pressWaits, "its turn came")
        session.pressGoesOn()
        #expect(session.pressWaits, "in line again, it waits again")
        // Its turn comes again, and this time its request begins.
        #expect(await session.opens({ session.pressIsTaken(); return true }, gaveUp: {}))
        #expect(!session.pressWaits, "nothing waits any more")
        // The next press is counted from one, not from where the last one left the count.
        _ = session.pressBegins(nil)
        #expect(session.pressWaits, "the next press waits for its turn")
    }

    @Test func aPressLeftInLineStopsCountingWhenItIsOver() async throws {
        let session = LinuxVoiceSession()
        _ = session.pressBegins(nil)
        #expect(await session.opens({ session.pressIsTaken(); return false }, gaveUp: {}) == false)
        session.pressGoesOn()
        #expect(session.pressWaits)
        // The wait for the request ends without it: the press is over.
        session.pressIsOver()
        #expect(!session.pressWaits, "over, it no longer waits")
        #expect(!session.isOpening)
    }
}
