import AppKit
import ApplicationServices
import os
import VersaillesCore
import VersaillesRuntime

/// Puts a window in its place by itself. It comes before the item of the Window menu, which takes over half a second to slide the window there, and
/// stands in for it where there is none: macOS 14, an application with no Window menu, an item that is greyed.
///
/// The size goes before the place and again after it: a window near the edge of the screen does not grow past it until it is moved. A browser or an
/// Electron application whose tree is on (`AXEnhancedUserInterface`) slides there instead of jumping, and may stop halfway; turning that off would
/// take its page away from the reader (`WebEngineAccessibility`). So the window itself is read until it rests, and told again where it went wrong.
enum AXWindowMover {
    /// Nothing waits for the deadline once the window is there. One that does not get there is put back as it was, and not left with the size of a place
    /// it is not in. Nil when `isTaken`: the person has it, or said to stop, and nothing more is told to it.
    static func move<Window: MovableWindow>(
        _ window: Window, to place: WindowPlace, in area: Rect, isTaken: () -> Bool = { false }, isPastDeadline: () -> Bool, pause: () -> Void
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
                guard corrections < 3 else { return putBack() }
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
    static func rests<Window: MovableWindow>(
        _ window: Window, at place: WindowPlace, in area: Rect, isOver: () -> Bool, pause: () -> Void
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
                    return isThere ? true : hasMoved || !window.isShown ? nil : false
                }
            }
            last = now
            pause()
        }
        return nil
    }

    /// How a window of an application that has just opened is kept in `place`: it may show late, take the place of a splash screen, or go back by itself to
    /// where it was the last time. `window`: the ordinary one in front, nil for none. `put`: places it, and says whether it got there; at most once when
    /// it `isThere` already. False when it is not there in the end.
    /// One that the person has touched is theirs from then on (`isTouched`, asked since the window `appeared`), and nothing is done once `limit` has passed.
    static func keep(isThere: Bool, at place: WindowPlace, window: () -> (frame: Rect, area: Rect)?, appeared: () -> Void, isTouched: () -> Bool,
                     isCancelled: () -> Bool, passed: () -> Double, put: () -> Bool, pause: () -> Void) -> Bool {
        let limit = Self.limit(isThere: isThere)
        var isThere = isThere, hasAppeared = isThere, left = isThere ? 1 : 2, last: Rect?, still = 0, size: Size?
        while !isCancelled(), passed() < limit {
            let seen = window(), now = seen?.frame
            if now != nil, !hasAppeared {
                hasAppeared = true
                appeared()
            }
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
        leavesMargins(written("EnableTiledWindowMargins"), version: version) || written("GloballyEnabled") as? Bool == true
    }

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

/// What moving a window needs of it.
protocol MovableWindow {
    /// From the top left of the main screen; nil when it no longer answers.
    var frame: Rect? { get }
    /// Not hidden, in the Dock or in a screen of its own.
    var isShown: Bool { get }
    func move(to origin: Point)
    func resize(to size: Size)
}

struct AXMovableWindow: MovableWindow {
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

/// The keys and the buttons of the mouse, by hand, from when it is made on. The keys held to talk repeat by themselves, so the ones that are down
/// by then count only once they are let go.
private struct Hands {
    private let since = ContinuousClock.now
    private var keysSince = ContinuousClock.now
    private var held = (0..<128).map(CGKeyCode.init).filter { CGEventSource.keyState(.hidSystemState, key: $0) }

    mutating func haveTouched() -> Bool {
        if !held.isEmpty {
            held = held.filter { CGEventSource.keyState(.hidSystemState, key: $0) }
            keysSince = ContinuousClock.now
        }
        return CGEventSource.buttonState(.hidSystemState, button: .left)
            || [CGEventType.leftMouseDown, .leftMouseDragged, .rightMouseDown].contains { Self.came($0, after: since) } || Self.came(.keyDown, after: keysSince)
    }

    private static func came(_ event: CGEventType, after moment: ContinuousClock.Instant) -> Bool {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: event) < moment.duration(to: ContinuousClock.now) / .seconds(1)
    }
}

extension AXMenuCommand {
    @MainActor private static func screens() -> [(frame: CGRect, visible: CGRect)] { NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) } }

    public func mayPlaceWindow(of app: AppRef) async -> Bool {
        WindowsOnTheirWay.shared.forget(app.pid)
        return !SystemQuestion.isInFront(of: app.pid)
    }

    public func forgetWindows() async { WindowsOnTheirWay.shared.forgetAll() }

    public func watchWindow(of app: AppRef, goingTo place: WindowPlace) async {
        let hasJustOpened = Self.hasJustOpened(app)
        WindowsOnTheirWay.shared.watch(app, goingTo: place, by: self) { hasJustOpened ? await keep(app, at: place, isThere: true) : true }
    }

    public func keepWindow(of app: AppRef, at place: WindowPlace, isThere: Bool) async -> Bool {
        guard Self.hasJustOpened(app), AXIsProcessTrusted(), !SystemQuestion.forbidsMoving(app) else { return false }
        WindowsOnTheirWay.shared.look(at: app.pid, place) { await keep(app, at: place, isThere: isThere) }
        return true
    }

    private static func hasJustOpened(_ app: AppRef) -> Bool {
        guard app.pid > 0, let opened = NSRunningApplication(processIdentifier: app.pid)?.launchDate else { return false }
        return Date().timeIntervalSince(opened) < 15
    }

    private func keep(_ app: AppRef, at place: WindowPlace, isThere: Bool) async -> Bool {
        let screens = await Self.screens(), pid = app.pid, isCancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let since = ContinuousClock.now
                    var hands = Hands()
                    func passed() -> Double { since.duration(to: ContinuousClock.now) / .seconds(1) }
                    func inFront() -> (window: AXMovableWindow, frame: Rect, area: Rect)? {
                        guard let window = AXMovableWindow(inFrontOf: pid), window.isOrdinary, let frame = window.frame,
                              let area = AXWindowMover.area(for: frame, screens: screens) else { return nil }
                        return (window, frame, area)
                    }
                    continuation.resume(returning: AXWindowMover.keep(
                        isThere: isThere, at: place, window: { inFront().map { ($0.frame, $0.area) } }, appeared: { hands = Hands() },
                        isTouched: { hands.haveTouched() }, isCancelled: { isCancelled.withLock { $0 } }, passed: passed,
                        put: {
                            guard !SystemQuestion.forbidsMoving(app), let (window, _, area) = inFront() else { return false }
                            let deadline = min(ContinuousClock.now.advanced(by: .seconds(1)), since.advanced(by: .seconds(AXWindowMover.limit(isThere: isThere))))
                            let isThere = AXWindowMover.move(
                                window, to: place, in: area,
                                isTaken: { isCancelled.withLock { $0 } || hands.haveTouched() },
                                isPastDeadline: { ContinuousClock.now >= deadline }, pause: { usleep(10_000) })
                            ShortcutTrace.log("window put again place=\(place.rawValue) there=\(isThere.map { "\($0)" } ?? "taken") after=\(Int(passed() * 1000))ms")
                            // One the person took is theirs, and `isTouched` says so from now on.
                            return isThere ?? true
                        },
                        pause: { usleep(100_000) }))
                }
            }
        } onCancel: { isCancelled.withLock { $0 = true } }
    }

    /// Beside the queue of the menus: the next request presses its item meanwhile.
    public func windowRests(at place: WindowPlace, of app: AppRef) async -> Bool? {
        guard app.pid > 0, AXIsProcessTrusted() else { return nil }
        let screens = await Self.screens(), pid = app.pid, isCancelled = OSAllocatedUnfairLock(initialState: false)
        let isThere: Bool? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    guard let window = AXMovableWindow(inFrontOf: pid), let area = window.frame.flatMap({ AXWindowMover.area(for: $0, screens: screens) }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
                    // With the button of the mouse down, the person may have the window in hand.
                    continuation.resume(returning: AXWindowMover.rests(
                        window, at: place, in: area,
                        isOver: { isCancelled.withLock { $0 } || ContinuousClock.now >= deadline || CGEventSource.buttonState(.combinedSessionState, button: .left) },
                        pause: { usleep(10_000) }))
                }
            }
        } onCancel: { isCancelled.withLock { $0 = true } }
        ShortcutTrace.log("window rests place=\(place.rawValue) there=\(isThere.map { "\($0)" } ?? "unknown")")
        return isThere
    }

    /// Not where only the system knows how the windows go (`systemKnowsBetter`), nor in a browser or an application made with one (Chromium, Electron): there a window may slide and stop
    /// halfway.
    public func movesWindowsFirst(of app: AppRef) async -> Bool {
        guard app.pid > 0, let bundle = NSRunningApplication(processIdentifier: app.pid)?.bundleURL,
              WebEngineAccessibility.engine(ofBundleAt: bundle) == .other else { return false }
        let windows = "com.apple.WindowManager" as CFString
        CFPreferencesAppSynchronize(windows)
        return !AXWindowMover.systemKnowsBetter(version: ProcessInfo.processInfo.operatingSystemVersion.majorVersion) {
            CFPreferencesCopyAppValue($0 as CFString, windows)
        }
    }

    /// A second at most, and as soon as the window is there.
    public func moveWindow(of app: AppRef, to place: WindowPlace) async -> Bool? {
        guard app.pid > 0, AXIsProcessTrusted(), !SystemQuestion.forbidsMoving(app) else { return false }
        let screens = await Self.screens()
        let pid = app.pid, started = ContinuousClock.now, isCancelled = OSAllocatedUnfairLock(initialState: false)
        let isThere: Bool? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Self.queue.async {
                    guard let window = AXMovableWindow(inFrontOf: pid), let area = window.frame.flatMap({ AXWindowMover.area(for: $0, screens: screens) }) else {
                        continuation.resume(returning: false)
                        return
                    }
                    let deadline = ContinuousClock.now.advanced(by: .seconds(1))
                    var hands = Hands()
                    continuation.resume(returning: AXWindowMover.move(
                        window, to: place, in: area, isTaken: { isCancelled.withLock { $0 } || hands.haveTouched() },
                        isPastDeadline: { ContinuousClock.now >= deadline }, pause: { usleep(10_000) }))
                }
            }
        } onCancel: { isCancelled.withLock { $0 = true } }
        let took = started.duration(to: ContinuousClock.now).components
        ShortcutTrace.log("window moved place=\(place.rawValue) there=\(isThere.map { "\($0)" } ?? "taken") took=\(took.seconds * 1000 + took.attoseconds / 1_000_000_000_000_000)ms")
        return isThere
    }
}
