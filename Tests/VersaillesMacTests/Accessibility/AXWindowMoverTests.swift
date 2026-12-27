import CoreGraphics
import os
import Testing
import VersaillesPlatform
@testable import VersaillesMac
import VersaillesCore
import VersaillesRuntime

// Where a window that has just opened may be.
private let placed = WindowPlace.left.frame(in: Rect(x: 0, y: 25, width: 1920, height: 1055)), saved = Rect(x: 300, y: 200, width: 900, height: 600)
private let larger = Rect(x: 0, y: 25, width: 1500, height: 1055)

/// A window moved by itself, where no menu does it. No window of this Mac is touched.
@Suite("A window put in its place")
struct AXWindowMoverTests {
    private static let area = Rect(x: 0, y: 25, width: 1920, height: 1055)

    private final class Window: MovableWindow {
        var now: Rect
        /// What it does of what it is told.
        var isFixed = false, minimum = 0.0, isDeaf = false, isStuck = false, isShown = true
        /// How many readings a move takes, and how many moves stop halfway.
        var slides = 0, stopsHalfway = 0
        private(set) var moves = 0
        private var path: [Point] = []

        init(_ frame: Rect) { now = frame }

        var frame: Rect? {
            if !path.isEmpty { now.origin = path.removeFirst() }
            return now
        }

        func move(to origin: Point) {
            guard !isDeaf, !isStuck else { return }
            moves += 1
            let from = now.origin, end = stopsHalfway > 0 ? Point(x: (from.x + origin.x) / 2, y: (from.y + origin.y) / 2) : origin
            stopsHalfway -= 1
            path = (1...(slides + 1)).map { step in
                let part = Double(step) / Double(slides + 1)
                return Point(x: from.x + (end.x - from.x) * part, y: from.y + (end.y - from.y) * part)
            }
        }

        func resize(to size: Size) {
            guard !isFixed, !isDeaf else { return }
            now.size = Size(width: max(minimum, size.width), height: size.height)
        }
    }

    private func move(_ window: Window, to place: WindowPlace, readings: Int = 100) -> Bool {
        var left = readings
        return AXWindowMover.move(window, to: place, in: Self.area, isPastDeadline: { left <= 0 }, pause: { left -= 1 }) == true
    }

    @Test("One that takes the size and not the place is put back as it was") func half() {
        let was = Rect(x: 300, y: 200, width: 700, height: 450), window = Window(was)
        window.isStuck = true
        #expect(!move(window, to: .left) && window.now == was)
        // On its way when the time is over.
        (window.isStuck, window.slides) = (false, 1000)
        _ = move(window, to: .left, readings: 5)
        #expect(window.now.size == was.size)
    }

    @Test("One that the person takes on its way is told nothing more", arguments: [0, 3]) func taken(after readings: Int) {
        let was = Rect(x: 300, y: 200, width: 700, height: 450), window = Window(was), byHand = Rect(x: 800, y: 500, width: 700, height: 450)
        window.slides = 12
        var read = 0
        let isThere = AXWindowMover.move(window, to: .left, in: Self.area, isTaken: { read >= readings }, isPastDeadline: { false }, pause: {
            read += 1
            if read == readings { (window.now, window.slides) = (byHand, 0) }
        })
        #expect(isThere == nil && window.moves == (readings == 0 ? 0 : 1))
        if readings == 0 { #expect(window.now == was) }
    }

    @Test("Every place, once", arguments: WindowPlace.allCases) func places(_ place: WindowPlace) {
        let window = Window(Rect(x: 300, y: 200, width: 700, height: 450))
        #expect(move(window, to: place) && window.now == place.frame(in: Self.area) && window.moves == 1)
    }

    @Test("One of a fixed size goes to the same edges, as it is", arguments: WindowPlace.allCases) func fixed(_ place: WindowPlace) {
        let window = Window(Rect(x: 300, y: 200, width: 230, height: 408))
        window.isFixed = true
        #expect(move(window, to: place) && window.now == place.frame(in: Self.area, keeping: Size(width: 230, height: 408)))
    }

    @Test("One that gets no narrower does not leave the screen") func wide() {
        let window = Window(Rect(x: 0, y: 25, width: 1400, height: 900))
        window.minimum = 1200
        #expect(move(window, to: .bottomRight) && window.now.maxX == Self.area.maxX && window.now.maxY == Self.area.maxY)
    }

    @Test("It is waited for while it slides, and told again when it stops halfway") func slides() {
        let window = Window(Rect(x: 300, y: 200, width: 700, height: 450))
        (window.slides, window.stopsHalfway) = (12, 1)
        #expect(move(window, to: .topRight) && window.now == WindowPlace.topRight.frame(in: Self.area) && window.moves == 2)
    }

    @Test("One that does not move is said so, and not waited for forever") func deaf() {
        let window = Window(Rect(x: 300, y: 200, width: 700, height: 450))
        window.isDeaf = true
        #expect(!move(window, to: .left))
        window.isDeaf = false
        window.slides = 1000
        #expect(!move(window, to: .left, readings: 5))
    }

    /// It is on the edges of all eight, and was never moved.
    @Test("One as large as the screen that does nothing it is told is in no place", arguments: WindowPlace.allCases) func large(_ place: WindowPlace) {
        let window = Window(Self.area)
        window.isFixed = true
        #expect(!move(window, to: place))
        #expect(rests(window, at: place) == false)
    }

    private func rests(_ window: Window, at place: WindowPlace, readings: Int = 200) -> Bool? {
        var left = readings
        return AXWindowMover.rests(window, at: place, in: Self.area, isOver: { left <= 0 }, pause: { left -= 1 })
    }

    @Test("Where a window stopped after an item was pressed, with nothing told to it") func stops() {
        let window = Window(Rect(x: 300, y: 200, width: 700, height: 450)), there = WindowPlace.left.frame(in: Self.area)
        #expect(rests(window, at: .left) == false, "the item did nothing")
        #expect(rests(window, at: .left, readings: 15) == nil, "it may not have begun")
        window.now = there
        #expect(rests(window, at: .left) == true && rests(window, at: .right) == false && window.moves == 0)
        window.isShown = false
        #expect(rests(window, at: .right) == nil, "hidden or in the Dock since: it is left there")
        window.isShown = true
        // On its way.
        (window.now, window.slides) = (Rect(x: 900, y: 200, width: there.size.width, height: there.size.height), 40)
        window.move(to: there.origin)
        #expect(rests(window, at: .left) == true && window.moves == 1)
        (window.now, window.slides, window.stopsHalfway) = (Rect(x: 900, y: 200, width: there.size.width, height: there.size.height), 40, 1)
        window.move(to: there.origin)
        #expect(rests(window, at: .left) == nil && window.moves == 2, "it did move: a key of the person may have put it there")
        // One of a fixed size.
        window.now = WindowPlace.bottomRight.frame(in: Self.area, keeping: Size(width: 230, height: 408))
        #expect(rests(window, at: .bottomRight) == true && rests(window, at: .top) == false)
    }

    @Test("With the margins of the system around it, the window is in its place: as it got there, and asked for again", arguments: WindowPlace.allCases, [8.0, 16])
    func withMargins(_ place: WindowPlace, margin: Double) {
        let whole = place.frame(in: Self.area), size = Size(width: whole.size.width - 2 * margin, height: whole.size.height - 2 * margin)
        let window = Window(Rect(x: 300, y: 200, width: size.width, height: size.height))
        window.slides = 12
        window.move(to: Point(x: whole.minX + margin, y: whole.minY + margin))
        #expect(rests(window, at: place) == true)
        #expect(rests(window, at: place) == true && window.moves == 1)
        // Near the edges, and no larger than it was: the item did nothing.
        let small = Window(Rect(x: whole.minX + margin, y: whole.minY + margin, width: 300, height: 200))
        #expect(rests(small, at: place) == false)
    }

    @Test("A question of the system in front of the window, and what is no question") func questions() {
        func window(_ id: String?, _ name: String, _ pid: pid_t, _ width: Double = 440, _ height: Double = 340) -> SystemQuestion.Window {
            SystemQuestion.Window(pid: pid, owner: AppRef(bundleID: id, name: name, pid: pid), size: CGSize(width: width, height: height))
        }
        let own = window("com.example.lumora", "Lumora", 7), other = window("com.example.blue", "Bloco Azul", 8)
        for asks in [("com.apple.SecurityAgent", "SecurityAgent"), ("com.apple.UserNotificationCenter", "UserNotificationCenter"), ("com.apple.LocalAuthentication.UIAgent", "coreautha"),
                     ("com.apple.accessibility.universalAccessAuthWarn", "universalAccessAuthWarn")] {
            let question = window(asks.0, asks.1, 9)
            #expect(SystemQuestion.isInFront(of: 7, windows: [other, question, own]), "\(asks.0)")
            #expect(!SystemQuestion.isInFront(of: 7, windows: [own, question]), "behind it: \(asks.0)")
            #expect(SystemQuestion.isInFront(of: 7, windows: [question]), "its own window is not on the screen: \(asks.0)")
        }
        #expect(!SystemQuestion.isInFront(of: 7, windows: [window("com.apple.notificationcenterui", "Central de Notificações", 9), window("com.apple.dock", "Dock", 10), own]))
        #expect(!SystemQuestion.isInFront(of: 7, windows: [window("com.apple.Passwords", "Senhas", 9), own]), "an application, and no question")
        #expect(!SystemQuestion.isInFront(of: 7, windows: [window("com.apple.loginwindow", "loginwindow", 9, 1, 1), own]))
    }

    @Test("What the system asks in front of a window keeps it from being moved only with a password in it, or with the keyboard") func movesBehindAQuestion() {
        func app(_ id: String, _ pid: pid_t) -> AppRef { AppRef(bundleID: id, name: "", pid: pid) }
        func window(_ owner: AppRef) -> SystemQuestion.Window { SystemQuestion.Window(pid: owner.pid, owner: owner, size: CGSize(width: 440, height: 340)) }
        let own = app("com.example.lumora", 7), other = app("com.example.blue", 8)
        // The list has no places: over the window or beside it, one in front is in front.
        for id in ["com.apple.UserNotificationCenter", "com.apple.accessibility.universalAccessAuthWarn", "com.apple.coreservices.uiagent"] {
            let question = app(id, 9), windows = [question, question, other, own].map(window)
            #expect(SystemQuestion.isInFront(of: 7, windows: windows), "no menu: \(id)")
            #expect(!SystemQuestion.forbidsMoving(own, windows: windows, keyboard: 7), "\(id)")
            #expect(!SystemQuestion.forbidsMoving(own, windows: windows, keyboard: nil), "\(id)")
            #expect(SystemQuestion.forbidsMoving(own, windows: windows, keyboard: 9), "it has the keyboard: \(id)")
            #expect(SystemQuestion.forbidsMoving(question, windows: [window(question)], keyboard: 7), "its own window: \(id)")
        }
        for id in ["com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent"] {
            let question = app(id, 9)
            #expect(SystemQuestion.forbidsMoving(own, windows: [question, own].map(window), keyboard: 7), "\(id)")
            #expect(!SystemQuestion.forbidsMoving(own, windows: [own, question].map(window), keyboard: 7), "behind it: \(id)")
            #expect(SystemQuestion.forbidsMoving(question, windows: [own, question].map(window), keyboard: 7), "its own window: \(id)")
        }
    }

    private actor Menu: MenuCommandPressing {
        private(set) var moved: [WindowPlace] = []
        func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome { .pressed }
        func windowRests(at place: WindowPlace, of app: AppRef) async -> Bool? { false }
        func moveWindow(of app: AppRef, to place: WindowPlace) async -> Bool? {
            moved.append(place)
            return place == .left
        }
    }

    @Test("A window that did not get there is moved behind the request, and only one that still did not is told") func watched() async {
        let watch = WindowsOnTheirWay(), menu = Menu(), told = OSAllocatedUnfairLock(initialState: [WindowPlace]())
        watch.whenNotPlaced { place, _ in told.withLock { $0.append(place) } }
        for (pid, place) in [(pid_t(7), WindowPlace.left), (8, .right)] {
            watch.watch(AppRef(name: "Lumora", pid: pid), goingTo: place, by: menu)
            await watch.settled(pid)
        }
        #expect(await menu.moved == [.left, .right])
        #expect(told.withLock { $0 } == [.right])
    }

    @Test("Once the person says to stop, no window on its way is moved") func forgotten() async {
        /// It is on its way until nobody looks any more.
        struct Sliding: MenuCommandPressing {
            let moved = OSAllocatedUnfairLock(initialState: 0)
            func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome { .pressed }
            func windowRests(at place: WindowPlace, of app: AppRef) async -> Bool? {
                while !Task.isCancelled { await Task.yield() }
                return false
            }
            func moveWindow(of app: AppRef, to place: WindowPlace) async -> Bool? {
                moved.withLock { $0 += 1 }
                return false
            }
        }
        let watch = WindowsOnTheirWay(), menu = Sliding(), told = OSAllocatedUnfairLock(initialState: 0)
        watch.whenNotPlaced { _, _ in told.withLock { $0 += 1 } }
        for pid in [pid_t(7), 8] { watch.watch(AppRef(name: "Lumora", pid: pid), goingTo: .left, by: menu) }
        let looks = watch.looks
        watch.forgetAll()
        for look in looks { await look.value }
        #expect(looks.count == 2 && watch.looks.isEmpty && menu.moved.withLock { $0 } == 0 && told.withLock { $0 } == 0)
    }

    /// What an application that has just opened does by itself, a reading at a time: nil while it has no ordinary window. `ends`: how many times it is placed.
    @Test("A window that goes back by itself is placed again once, and one that the person touched is theirs", arguments: [
        ("stays", true, [placed, placed, placed, placed], nil, 0, true),
        ("goes back to where it was", true, [placed, placed, saved, saved, saved, saved], nil, 1, true),
        ("goes back twice", true, [placed, saved, saved, saved, saved, saved, saved, saved], nil, 1, true),
        ("takes the place of a splash screen", true, [nil, nil, saved, saved, saved, saved], nil, 1, true),
        ("back to a larger one on the same edges", true, [placed, placed, larger, larger, larger, larger], nil, 1, true),
        ("moved by hand", true, [placed, placed, saved, saved, saved, saved], 1, 0, true),
        ("shows late", false, [nil, nil, nil, saved, saved, saved, saved], nil, 1, true),
        ("shows late, with a key typed meanwhile", false, [nil, nil, nil, saved, saved, saved, saved], 1, 1, true),
        ("shows late, and is taken at once", false, [nil, nil, nil, saved, saved, saved, saved], 4, 0, true),
        ("never shows", false, [nil, nil, nil], nil, 0, false),
    ] as [(String, Bool, [Rect?], Int?, Int, Bool)])
    func kept(_ how: String, isThere: Bool, readings: [Rect?], touchedAt: Int?, puts: Int, ends: Bool) {
        var index = 0, put = 0, from = 0
        // Placed, it stays there for a while, but the one that goes back twice.
        var window: Rect? { put > 0 && (how != "goes back twice" || index == from) ? placed : index < readings.count ? readings[index] : readings.last ?? nil }
        var since = 0
        let isKept = AXWindowMover.keep(
            isThere: isThere, at: .left, window: { window.map { ($0, Self.area) } }, appeared: { since = index },
            isTouched: { touchedAt.map { $0 >= since && index >= $0 } ?? false }, isCancelled: { false }, passed: { Double(index) / 10 },
            put: {
                (put, from) = (put + 1, index)
                return true
            }, pause: { index += 1 })
        #expect(put == puts && isKept == ends, "\(how)")
    }
    @Test("One that would not go there at first is not tried again once the person took it", arguments: [(true, 1), (false, 2)])
    func keptByHand(isTaken: Bool, puts: Int) {
        var index = 0, put = 0
        let isKept = AXWindowMover.keep(
            isThere: false, at: .left, window: { (saved, Self.area) }, appeared: {}, isTouched: { isTaken && put > 0 }, isCancelled: { false },
            passed: { Double(index) / 10 },
            put: {
                put += 1
                return false
            }, pause: { index += 1 })
        #expect(put == puts && isKept == isTaken)
    }

    /// (whether it was placed, when it goes to its saved place, whether that is still seen to): ten readings a second, and the limit is counted from the request.
    @Test("Nothing is done to it once its time is over, nor when it is told to stop", arguments: [(true, 5.5, true), (true, 5.9, false), (true, 7, false), (false, 11.5, true), (false, 11.9, false), (false, 13, false)])
    func keptInTime(isThere: Bool, goes: Double, isPut: Bool) {
        for isCancelled in [false, true] {
            var index = 0, puts: [Double] = []
            func passed() -> Double { Double(index) / 10 }
            _ = AXWindowMover.keep(
                isThere: isThere, at: .left, window: { !puts.isEmpty || isThere && passed() < goes ? (placed, Self.area) : passed() >= goes ? (saved, Self.area) : nil }, appeared: {}, isTouched: { false },
                isCancelled: { isCancelled && passed() >= goes }, passed: passed,
                put: {
                    puts.append(passed())
                    return true
                }, pause: { index += 1 })
            #expect(puts.count == (isPut && !isCancelled ? 1 : 0) && puts.allSatisfy { $0 < AXWindowMover.limit(isThere: isThere) })
            #expect(passed() <= AXWindowMover.limit(isThere: isThere))
        }
    }

    /// (what the system keeps written about its margins, the version of macOS) and whether windows get one from the menu.
    @Test("Where the system leaves a margin around windows, its menu is what knows how wide", arguments: [
        (true, 27, true), (true, 15, true), (false, 27, false), (false, 15, false), (nil, 27, false), (nil, 26, true), (nil, 15, true),
    ] as [(Bool?, Int, Bool)])
    func margins(_ written: Bool?, version: Int, leavesThem: Bool) {
        #expect(AXWindowMover.leavesMargins(written.map { $0 as CFPropertyList }, version: version) == leavesThem)
    }

    @Test("With Stage Manager on, or the margins, the system's menu goes first", arguments: [
        ([:], false), (["GloballyEnabled": false], false), (["GloballyEnabled": true], true), (["EnableTiledWindowMargins": true], true),
        (["GloballyEnabled": true, "EnableTiledWindowMargins": false], true), (["GloballyEnabled": false, "EnableTiledWindowMargins": false], false),
    ] as [([String: Bool], Bool)])
    func whoKnowsBetter(_ written: [String: Bool], isTheSystem: Bool) {
        #expect(AXWindowMover.systemKnowsBetter(version: 27) { written[$0].map { $0 as CFPropertyList } } == isTheSystem)
    }

    @Test("Two windows side by side, or one above the other, meet with nothing between them and nothing shared", arguments: [
        Rect(x: 0, y: 31, width: 2240, height: 1139), Rect(x: 0, y: 25, width: 1511, height: 877), Rect(x: 72, y: 38, width: 1367, height: 903),
    ])
    func neighbours(_ area: Rect) {
        func after(_ place: WindowPlace) -> Rect {
            let window = Window(Rect(x: 300, y: 200, width: 700, height: 450))
            var left = 100
            #expect(AXWindowMover.move(window, to: place, in: area, isPastDeadline: { left <= 0 }, pause: { left -= 1 }) == true)
            return window.now
        }
        #expect(after(.left).maxX == after(.right).minX && after(.topLeft).maxX == after(.topRight).minX)
        #expect(after(.top).maxY == after(.bottom).minY && after(.topRight).maxY == after(.bottomRight).minY)
        #expect(after(.right).maxX == area.maxX && after(.bottom).maxY == area.maxY)
    }

    @Test("The screen the window is on, without the menu bar and the Dock") func screens() {
        let main = (frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visible: CGRect(x: 0, y: 70, width: 1920, height: 985))
        let above = (frame: CGRect(x: 200, y: 1080, width: 1440, height: 900), visible: CGRect(x: 200, y: 1080, width: 1440, height: 875))
        func area(_ x: Double, _ y: Double) -> Rect? { AXWindowMover.area(for: Rect(x: x, y: y, width: 700, height: 450), screens: [main, above]) }
        #expect(area(300, 200) == Rect(x: 0, y: 25, width: 1920, height: 985))
        #expect(area(300, -600) == Rect(x: 200, y: -875, width: 1440, height: 875))
        #expect(area(300, -100) == Rect(x: 0, y: 25, width: 1920, height: 985), "most of it is on the main one")
        #expect(area(9000, 9000) == Rect(x: 0, y: 25, width: 1920, height: 985), "on none")
        #expect(AXWindowMover.area(for: Self.area, screens: []) == nil)
    }
}
