import AppKit
import ApplicationServices
import os
import VersaillesCore
import VersaillesRuntime

/// Puts a window in its place by itself. It comes before the item of the Window menu, which takes over half a second to slide the window there, and
/// stands in for it where there is none: macOS 14, an application with no Window menu, an item that is greyed.
///
/// The size goes before the place and again after it: a window near the edge of the screen does not grow past it until it is moved. A browser whose
/// tree is on (`AXEnhancedUserInterface`) may slide there instead of jumping, and stop halfway; turning that off would take its page away from the
/// reader (`WebEngineAccessibility`). So the window itself is read until it rests, and told again where it went wrong.
enum AXWindowMover {
    /// Nothing waits for the deadline once the window is there. One that does not get there is put back as it was, and not left with the size of a place
    /// it is not in. Nil when `isTaken`: the person has it, or said to stop, and nothing more is told to it.
    /// `isLate`: from then on only one still on its way is waited for. One that stopped somewhere else is for the menu.
    static func move<Window: MovableWindow>(
        _ window: Window, to place: WindowPlace, in area: Rect, isTaken: () -> Bool = { false }, isLate: () -> Bool = { false }, isPastDeadline: () -> Bool,
        pause: () -> Void
    ) -> Bool? {
        guard !isTaken() else { return nil }
        let wanted = place.frame(in: area), before = window.frame
        func putBack() -> Bool {
            if let before, let now = window.frame, now != before { tell(window, before) }
            return false
        }
        tell(window, wanted)
        var last: Rect?, rested = 0, corrections = 0
        while let now = window.frame {
            // One of a fixed size leans on the same edges as it is.
            let home = place.frame(in: area, keeping: now.size)
            let isHome = leans(now, on: place, in: area), hasTheSize = hasTheSize(now, of: wanted)
            if isHome, hasTheSize { return true }
            guard !isTaken() else { return nil }
            rested = now == last ? rested + 1 : 0
            if rested >= 2 {
                if isHome { return true }
                guard corrections < 3, !isLate() else { return putBack() }
                (corrections, rested) = (corrections + 1, 0)
                window.move(to: home.origin)
            }
            guard !isPastDeadline() else { return isHome || putBack() }
            last = now
            pause()
        }
        return false
    }

    private static func tell<Window: MovableWindow>(_ window: Window, _ frame: Rect) {
        window.resize(to: frame.size)
        window.move(to: frame.origin)
        window.resize(to: frame.size)
    }

    /// Whether `window` stopped at `place`, moved by somebody else: nothing is told to it. The menu slides it there, so it is read until it rests; one that
    /// never moved gets longer, since it may not have begun, and only that one is false. Nil for one that stopped somewhere else, where the person may
    /// have put it with a key meanwhile, for one that is no longer shown, and when it does not answer or `isOver` comes first.
    /// `hasStageManager`: nil too for one that never moved. Beside its strip it may be in its place already. The margins are known (`widestMargin`).
    static func rests<Window: MovableWindow>(
        _ window: Window, at place: WindowPlace, in area: Rect, hasStageManager: Bool = false, isOver: () -> Bool, pause: () -> Void
    ) -> Bool? {
        let wanted = place.frame(in: area)
        var last: Rect?, still = 0, hasMoved = false
        while !isOver(), let now = window.frame {
            if let last { (still, hasMoved) = now == last ? (still + 1, hasMoved) : (0, true) }
            if still >= 3 {
                if leans(now, on: place, in: area), hasTheSize(now, of: wanted) { return true }
                if still >= (hasMoved ? 10 : 25) {
                    // One that was there already, with the margins of the system around it, has nowhere to go.
                    let isThere = leans(now, on: place, in: area, within: hasMoved || hasTheSize(now, of: wanted, within: 2 * widestMargin) ? widestMargin : tolerance)
                    return isThere ? true : hasMoved || hasStageManager || !window.isShown ? nil : false
                }
            }
            last = now
            pause()
        }
        return nil
    }

    /// Whether a window that got to `place` leaves it by itself right after, and rests somewhere else. Looked at for `holdTime`, and longer only while it is
    /// on its way. One that the person has touched (`isTaken`), or that is no longer shown, did not. Nor did one never seen there: it may be another window
    /// of the application, that came to the front meanwhile.
    static func leaves<Window: MovableWindow>(
        _ window: Window, _ place: WindowPlace, in area: Rect, isTaken: () -> Bool, passed: () -> Double, pause: () -> Void
    ) -> Bool {
        var last: Rect?, still = 0, size: Size?
        while passed() < 1, !isTaken(), let now = window.frame {
            still = now == last ? still + 1 : 0
            last = now
            if leans(now, on: place, in: area), size.map({ hasTheSize(now, of: Rect(x: 0, y: 0, width: $0.width, height: $0.height)) }) ?? true {
                size = size ?? now.size
                if passed() >= holdTime { return false }
            } else if still >= 3 {
                return size != nil && window.isShown
            }
            pause()
        }
        return false
    }

    /// Sees to `moved`, the window that was put in a place: the one that left it goes there by the item of the menu, once. The menu is of whatever is in
    /// front, which may be a dialog that came meanwhile: then nothing is pressed, and nothing else is moved instead. `settle`: whether it got there.
    static func hold<Window: MovableWindow>(
        _ moved: Window?, front: () -> Window?, leaves: (Window) async -> Bool, mayPress: () -> Bool, press: () async -> Bool, settle: (Window) async -> Bool
    ) async -> Bool {
        guard let moved, await leaves(moved), mayPress() else { return true }
        guard let front = front(), front.isSame(as: moved), await press() else { return false }
        return await settle(moved)
    }

    /// In seconds: how long a window has to get to its place by itself before the menu is asked, and how long it is looked at once there.
    static let holdTime = 0.3

    /// How a window of an application that has just opened is kept in `place`: it may show late, take the place of a splash screen, or go back by itself to
    /// where it was the last time. `window`: the ordinary one in front, nil for none. `put`: places it, and says whether it got there; at most once when
    /// it `isThere` already, or is placed by the menu (`isByMenu`), which leaves it where only the system can tell. False when it is not there in the end.
    /// One that the person has touched is theirs from then on (`isTouched`, asked since the window `appeared`), and nothing is done once `limit` has passed.
    static func keep(isThere: Bool, isByMenu: Bool = false, at place: WindowPlace, window: () -> (frame: Rect, area: Rect)?, appeared: () -> Void, isTouched: () -> Bool,
                     isCancelled: () -> Bool, passed: () -> Double, put: () -> Bool, pause: () -> Void) -> Bool {
        let limit = Self.limit(isThere: isThere)
        var isThere = isThere, hasAppeared = isThere, left = isThere || isByMenu ? 1 : 2, last: Rect?, still = 0, size: Size?, isFirstLook = true
        while !isCancelled(), passed() < limit {
            let seen = window(), now = seen?.frame
            if now != nil, !hasAppeared {
                hasAppeared = true
                if !isFirstLook { appeared() }
            }
            isFirstLook = false
            if hasAppeared, isTouched() { return true }
            still = now == last ? still + 1 : 0
            last = now
            if let seen {
                if leans(seen.frame, on: place, in: seen.area, within: widestMargin), size.map({ hasTheSize(seen.frame, of: Rect(x: 0, y: 0, width: $0.width, height: $0.height), within: widestMargin) }) ?? isThere {
                    (isThere, size) = (true, size ?? seen.frame.size)
                } else if still >= 2 {
                    guard left > 0 else { return true }
                    left -= 1
                    isThere = put()
                    size = nil
                    if left == 0 { return isThere }
                }
            }
            pause()
        }
        return isThere
    }

    enum Keeping { case no, moved, byMenu }
    /// How the window of an application that has just opened is seen to after it was placed, or while it does not show (`isThere`). Where the system knows
    /// better, one that its menu placed is not told from one that left, and only the menu places one that shows late.
    static func keeping(isThere: Bool, systemKnowsBetter: Bool) -> Keeping { !systemKnowsBetter ? .moved : isThere ? .no : .byMenu }

    /// In seconds from the request: how long the window is looked at, and how long one that did not show yet is waited for.
    static func limit(isThere: Bool) -> Double { isThere ? 6 : 12 }

    /// On the edges of `place`, whatever its size. One as large as the whole area is on all of them, and in no place.
    private static func leans(_ window: Rect, on place: WindowPlace, in area: Rect, within tolerance: Double = tolerance) -> Bool {
        let home = place.frame(in: area, keeping: window.size)
        return place.isPossible(for: window.size, in: area) && abs(window.minX - home.minX) <= tolerance && abs(window.minY - home.minY) <= tolerance
    }

    private static func hasTheSize(_ window: Rect, of wanted: Rect, within tolerance: Double = tolerance) -> Bool {
        abs(window.size.width - wanted.size.width) <= tolerance && abs(window.size.height - wanted.size.height) <= tolerance
    }

    private static let tolerance = 2.0
    /// What the system may leave around a window it places. How much is not written anywhere, so this only tells it from a window that is elsewhere.
    private static let widestMargin = 20.0

    /// Whether the menu leaves a margin around the windows it places. Only the system knows how wide, so its menu goes first then.
    /// `written`: `EnableTiledWindowMargins`, nil while nobody has touched it. macOS 27 leaves none then; the ones before are taken to leave it.
    static func leavesMargins(_ written: CFPropertyList?, version: Int) -> Bool { written as? Bool ?? (version < 27) }

    /// Whether the system places windows in less than `area`, or with something between them, as only it can tell: with its margins on, and with Stage
    /// Manager, which keeps a strip of the screen for the other windows. `written`: what `com.apple.WindowManager` has under a name.
    static func systemKnowsBetter(version: Int, written: (String) -> CFPropertyList?) -> Bool {
        leavesMargins(written("EnableTiledWindowMargins"), version: version) || hasStageManager(written: written)
    }

    static func hasStageManager(written: (String) -> CFPropertyList?) -> Bool { written("GloballyEnabled") as? Bool == true }

    /// The part of the screen `window` is on that the menu bar and the Dock leave free, from the top left of the main screen, as Accessibility counts.
    /// `screens`: as AppKit gives them, from the bottom left, the main one first.
    static func area(for window: Rect, screens: [(frame: CGRect, visible: CGRect)]) -> Rect? {
        guard let top = screens.first?.frame.maxY else { return nil }
        func flipped(_ rect: CGRect) -> Rect { Rect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height) }
        func shared(_ frame: CGRect) -> Double { flipped(frame).intersection(window).map { $0.size.width * $0.size.height } ?? 0 }
        let most = screens.max { shared($0.frame) < shared($1.frame) }
        return most.flatMap { shared($0.frame) > 0 ? $0 : screens.first }.map { flipped($0.visible) }
    }
}

/// What ends the moving of a window and the looking at it: the person's hands, a request that was called off, and the seconds since this was made.
struct WindowWatch {
    let hands: Hands, isCancelled: () -> Bool, passed: () -> Double

    init(hands: Hands, isCancelled: @escaping () -> Bool, passed: (() -> Double)? = nil) {
        let since = ContinuousClock.now
        (self.hands, self.isCancelled) = (hands, isCancelled)
        self.passed = passed ?? { since.duration(to: ContinuousClock.now) / .seconds(1) }
    }

    func isTaken<Window: MovableWindow>(_ window: Window) -> Bool { isCancelled() || hands.haveTouched(window.frame) }
}

/// The same with a `WindowWatch`, in one place for everything that moves a window or looks at one.
extension AXWindowMover {
    /// `late`: when one that stopped somewhere else is left to the menu. `limit`: when one still on its way is given up.
    static func move<Window: MovableWindow>(
        _ window: Window, to place: WindowPlace, in area: Rect, watch: WindowWatch, late: Double = holdTime, limit: Double = 1, pause: () -> Void
    ) -> Bool? {
        move(window, to: place, in: area, isTaken: { watch.isTaken(window) }, isLate: { watch.passed() >= late }, isPastDeadline: { watch.passed() >= limit }, pause: pause)
    }

    static func rests<Window: MovableWindow>(
        _ window: Window, at place: WindowPlace, in area: Rect, hasStageManager: Bool, watch: WindowWatch, pause: () -> Void
    ) -> Bool? {
        rests(window, at: place, in: area, hasStageManager: hasStageManager, isOver: { watch.passed() >= 2 || watch.isTaken(window) }, pause: pause)
    }

    static func leaves<Window: MovableWindow>(_ window: Window, _ place: WindowPlace, in area: Rect, watch: WindowWatch, pause: () -> Void) -> Bool {
        leaves(window, place, in: area, isTaken: { watch.isTaken(window) }, passed: watch.passed, pause: pause)
    }

    /// `watch`: since the request. `put` gets the hands that count by then: others from when the window appeared (`newHands`).
    static func keep(
        isThere: Bool, isByMenu: Bool, at place: WindowPlace, window: () -> (frame: Rect, area: Rect)?, watch: WindowWatch, newHands: () -> Hands = { Hands() },
        put: (Hands) -> Bool, pause: () -> Void
    ) -> Bool {
        var hands = watch.hands, frame: Rect?
        return keep(
            isThere: isThere, isByMenu: isByMenu, at: place,
            window: {
                let seen = window()
                frame = seen?.frame ?? frame
                return seen
            },
            appeared: { hands = newHands() }, isTouched: { hands.haveTouched(frame) }, isCancelled: watch.isCancelled, passed: watch.passed, put: { put(hands) },
            // A shortcut is short: the keys are asked for more often than the window.
            pause: { for _ in 0..<5 { pause(); _ = hands.haveTouched(frame) } })
    }
}

/// What moving a window needs of it.
protocol MovableWindow {
    /// From the top left of the main screen; nil when it no longer answers.
    var frame: Rect? { get }
    /// Not hidden, in the Dock or in a screen of its own.
    var isShown: Bool { get }
    func isSame(as other: Self) -> Bool
    func move(to origin: Point)
    func resize(to size: Size)
}

/// Only the name of a window, which any thread may ask about: nothing in it changes.
struct AXMovableWindow: MovableWindow, @unchecked Sendable {
    let element: AXUIElement
    /// No splash screen, sheet or panel.
    let isOrdinary: Bool
    private let application: AXUIElement

    /// The window `pid` has in front, and not a sheet or a panel over it. Nil for none, and for one that fills a screen of its own or is in the Dock.
    init?(inFrontOf pid: pid_t) {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.answerLimit)
        let windows = [kAXFocusedWindowAttribute, kAXMainWindowAttribute].lazy.compactMap { name -> AXUIElement? in
            guard let value = Self.value(name as String, of: application), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(value, to: AXUIElement.self)
        }
        let isOrdinary = { (window: AXUIElement) in Self.value(kAXSubroleAttribute as String, of: window) as? String == kAXStandardWindowSubrole as String }
        guard let found = windows.first(where: isOrdinary) ?? windows.first else { return nil }
        AXUIElementSetMessagingTimeout(found, Self.answerLimit)
        (element, self.application, self.isOrdinary) = (found, application, isOrdinary(found))
        guard !isElsewhere else { return nil }
    }

    /// In the Dock, or in a screen of its own.
    private var isElsewhere: Bool { ["AXFullScreen", kAXMinimizedAttribute as String].contains { Self.value($0, of: element) as? Bool == true } }
    var isShown: Bool { !isElsewhere && Self.value(kAXHiddenAttribute as String, of: application) as? Bool != true }

    func isSame(as other: Self) -> Bool { CFEqual(element, other.element) }

    private static let answerLimit: Float = 0.25

    var frame: Rect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let place = Self.value(kAXPositionAttribute as String, of: element), CFGetTypeID(place) == AXValueGetTypeID(),
              let extent = Self.value(kAXSizeAttribute as String, of: element), CFGetTypeID(extent) == AXValueGetTypeID(),
              AXValueGetValue(unsafeDowncast(place, to: AXValue.self), .cgPoint, &origin),
              AXValueGetValue(unsafeDowncast(extent, to: AXValue.self), .cgSize, &size) else { return nil }
        return Rect(x: origin.x, y: origin.y, width: size.width, height: size.height)
    }

    func move(to origin: Point) {
        var point = CGPoint(x: origin.x, y: origin.y)
        if let value = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) }
    }

    func resize(to size: Size) {
        var extent = CGSize(width: size.width, height: size.height)
        if let value = AXValueCreate(.cgSize, &extent) { AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) }
    }

    private static func value(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}

extension AXMenuCommand {
    @MainActor private static func screens() -> [(frame: CGRect, visible: CGRect)] { NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) } }

    public func mayPlaceWindow(of app: AppRef) async -> Bool {
        WindowsOnTheirWay.shared.begin(app.pid)
        return !SystemQuestion.isInFront(of: app.pid)
    }

    public func forgetWindows() async { WindowsOnTheirWay.shared.forgetAll() }

    public func watchWindow(of app: AppRef, goingTo place: WindowPlace) async {
        let isKept = Self.hasJustOpened(app) && AXWindowMover.keeping(isThere: true, systemKnowsBetter: Self.systemKnowsBetter) != .no
        WindowsOnTheirWay.shared.watch(app, goingTo: place, by: self) { isKept ? await keep(app, at: place, isThere: true) : true }
    }

    public func keepWindow(of app: AppRef, at place: WindowPlace, isThere: Bool) async -> Bool {
        guard AXIsProcessTrusted(), !SystemQuestion.forbidsMoving(app),
              AXWindowMover.keeping(isThere: isThere, systemKnowsBetter: Self.systemKnowsBetter) != .no else { return false }
        guard Self.hasJustOpened(app) else {
            if isThere { WindowsOnTheirWay.shared.look(at: app.pid, place) { await hold(app, at: place) } }
            return false
        }
        WindowsOnTheirWay.shared.look(at: app.pid, place) { await keep(app, at: place, isThere: isThere) }
        return true
    }

    /// One that was open before and does not stay where it was put goes there by the item of the menu, once.
    private func hold(_ app: AppRef, at place: WindowPlace) async -> Bool {
        let screens = await Self.screens(), pid = app.pid, request = WindowsOnTheirWay.shared.request(pid)
        return await AXWindowMover.hold(
            request.moved.withLock { $0 }, front: { AXMovableWindow(inFrontOf: pid) },
            leaves: { window in
                let isCancelled = OSAllocatedUnfairLock(initialState: false)
                return await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            guard let area = window.frame.flatMap({ AXWindowMover.area(for: $0, screens: screens) }) else {
                                continuation.resume(returning: false)
                                return
                            }
                            let watch = WindowWatch(hands: request.hands, isCancelled: { isCancelled.withLock { $0 } })
                            continuation.resume(returning: AXWindowMover.leaves(window, place, in: area, watch: watch, pause: { usleep(20_000) }))
                        }
                    }
                } onCancel: { isCancelled.withLock { $0 = true } }
            },
            mayPress: { !Task.isCancelled && !SystemQuestion.isInFront(of: pid) },
            press: {
                ShortcutTrace.log("window left place=\(place.rawValue): the menu puts it back")
                return (try? await place.press(app, by: self)) == true
            },
            // As `WindowPlace.check`, of this window.
            settle: { window in
                guard !Task.isCancelled, await rests(window, at: place, of: app) == false, !Task.isCancelled else { return true }
                return await move(window, of: app, to: place) ?? true
            })
    }

    private static func hasJustOpened(_ app: AppRef) -> Bool {
        guard app.pid > 0, let opened = NSRunningApplication(processIdentifier: app.pid)?.launchDate else { return false }
        return Date().timeIntervalSince(opened) < 15
    }

    private func keep(_ app: AppRef, at place: WindowPlace, isThere: Bool) async -> Bool {
        let screens = await Self.screens(), pid = app.pid, isCancelled = OSAllocatedUnfairLock(initialState: false)
        let request = WindowsOnTheirWay.shared.request(pid), isByMenu = AXWindowMover.keeping(isThere: isThere, systemKnowsBetter: Self.systemKnowsBetter) == .byMenu
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    func inFront() -> (window: AXMovableWindow, frame: Rect, area: Rect)? {
                        guard let window = AXMovableWindow(inFrontOf: pid), window.isOrdinary, let frame = window.frame,
                              let area = AXWindowMover.area(for: frame, screens: screens) else { return nil }
                        return (window, frame, area)
                    }
                    continuation.resume(returning: AXWindowMover.keep(
                        isThere: isThere, isByMenu: isByMenu, at: place,
                        window: { inFront().map { ($0.frame, $0.area) } },
                        watch: WindowWatch(hands: request.hands, isCancelled: { isCancelled.withLock { $0 } }, passed: { request.passed }),
                        put: { hands in
                            guard !SystemQuestion.forbidsMoving(app), let (window, _, area) = inFront() else { return false }
                            let left = min(1, AXWindowMover.limit(isThere: isThere) - request.passed)
                            if isByMenu {
                                let deadline = ContinuousClock.now.advanced(by: .seconds(left))
                                return !SystemQuestion.isInFront(of: pid) && Self.queue.sync {
                                    Self.press(titles: place.itemTitles, submenus: WindowPlace.menuTitles, in: AXCommandMenuBar(pid: pid, deadline: deadline),
                                               isPastDeadline: { ContinuousClock.now >= deadline }).result != .notPressed
                                }
                            }
                            let isThere = AXWindowMover.move(
                                window, to: place, in: area, watch: WindowWatch(hands: hands, isCancelled: { isCancelled.withLock { $0 } }), late: .infinity, limit: left,
                                pause: { usleep(10_000) })
                            ShortcutTrace.log("window put again place=\(place.rawValue) there=\(isThere.map { "\($0)" } ?? "taken") after=\(Int(request.passed * 1000))ms")
                            // One the person took is theirs, and `isTouched` says so from now on.
                            return isThere ?? true
                        },
                        pause: { usleep(20_000) }))
                }
            }
        } onCancel: { isCancelled.withLock { $0 = true } }
    }

    /// Beside the queue of the menus: the next request presses its item meanwhile.
    public func windowRests(at place: WindowPlace, of app: AppRef) async -> Bool? { await rests(nil, at: place, of: app) }

    /// `window`: nil for the one in front.
    private func rests(_ window: AXMovableWindow?, at place: WindowPlace, of app: AppRef) async -> Bool? {
        guard app.pid > 0, AXIsProcessTrusted() else { return nil }
        let screens = await Self.screens(), pid = app.pid, isCancelled = OSAllocatedUnfairLock(initialState: false)
        let hands = WindowsOnTheirWay.shared.request(pid).hands, hasStageManager = AXWindowMover.hasStageManager(written: Self.windowSettings())
        let isThere: Bool? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let window = window ?? AXMovableWindow(inFrontOf: pid), let area = window.frame.flatMap({ AXWindowMover.area(for: $0, screens: screens) }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let watch = WindowWatch(hands: hands, isCancelled: { isCancelled.withLock { $0 } })
                    continuation.resume(returning: AXWindowMover.rests(window, at: place, in: area, hasStageManager: hasStageManager, watch: watch, pause: { usleep(10_000) }))
                }
            }
        } onCancel: { isCancelled.withLock { $0 = true } }
        ShortcutTrace.log("window rests place=\(place.rawValue) there=\(isThere.map { "\($0)" } ?? "unknown")")
        return isThere
    }

    /// In any application, and not where only the system knows how the windows go (`systemKnowsBetter`).
    public func movesWindowsFirst(of app: AppRef) async -> Bool {
        app.pid > 0 && !Self.systemKnowsBetter
    }

    /// Whether the app has a window in sight: false for one running with none or with all in the Dock, so that a request to place it asks
    /// for its window first instead of pressing a menu item that has nothing to move. Nil without the permission to tell.
    public func hasWindow(of app: AppRef) async -> Bool? { AXAppWindows.hasWindow(app.pid) }

    private static var systemKnowsBetter: Bool {
        AXWindowMover.systemKnowsBetter(version: ProcessInfo.processInfo.operatingSystemVersion.majorVersion, written: windowSettings())
    }

    /// What is written now in the settings of the windows.
    private static func windowSettings() -> (String) -> CFPropertyList? {
        let windows = "com.apple.WindowManager" as CFString
        CFPreferencesAppSynchronize(windows)
        return { CFPreferencesCopyAppValue($0 as CFString, windows) }
    }

    /// As soon as the window is there. One that stopped somewhere else is given up after `holdTime`, and one still on its way after a second.
    public func moveWindow(of app: AppRef, to place: WindowPlace) async -> Bool? { await move(nil, of: app, to: place) }

    /// `window`: nil for the one in front.
    private func move(_ window: AXMovableWindow?, of app: AppRef, to place: WindowPlace) async -> Bool? {
        guard app.pid > 0, AXIsProcessTrusted(), !SystemQuestion.forbidsMoving(app) else { return false }
        let screens = await Self.screens()
        let pid = app.pid, started = ContinuousClock.now, isCancelled = OSAllocatedUnfairLock(initialState: false), request = WindowsOnTheirWay.shared.request(pid)
        let isThere: Bool? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Self.queue.async {
                    guard let window = window ?? AXMovableWindow(inFrontOf: pid), let area = window.frame.flatMap({ AXWindowMover.area(for: $0, screens: screens) }) else {
                        continuation.resume(returning: false)
                        return
                    }
                    let watch = WindowWatch(hands: request.hands, isCancelled: { isCancelled.withLock { $0 } })
                    let isThere = AXWindowMover.move(window, to: place, in: area, watch: watch, pause: { usleep(10_000) })
                    if isThere == true { request.moved.withLock { $0 = window } }
                    continuation.resume(returning: isThere)
                }
            }
        } onCancel: { isCancelled.withLock { $0 = true } }
        let took = started.duration(to: ContinuousClock.now).components
        ShortcutTrace.log("window moved place=\(place.rawValue) there=\(isThere.map { "\($0)" } ?? "taken") took=\(took.seconds * 1000 + took.attoseconds / 1_000_000_000_000_000)ms")
        return isThere
    }
}
