import Foundation
import Synchronization
import Glibc
import VersaillesCore
import VersaillesPlatform

/// Reads and presses what the programs show, over their accessibility bus, with the places of the windows told by the shell:
/// on Wayland a program knows where things are in its window, but not where the window is.
///
/// The id of an element stands for its program on the bus and its path, the same for as long as it lives. Roles have the names of
/// macOS, as on Windows: the shared code tells pages, tabs, dialogs and secret fields by them.
public final class LinuxAccessibilityReader: AccessibilityReader, @unchecked Sendable {
    let shell: GnomeShell
    let bus = AccessibilityBus.shared
    private let includeConsoleHostsAsOwn: Bool
    private let lock = NSLock()
    /// The last windows read: the object of each and its number in the shell.
    private var homes: [Accessible: UInt64] = [:]
    /// The programs whose changes are being told, and how many listen to each.
    private var listenedTo: [Int32: Int] = [:]
    /// Where the keyboard was in the last reading. Asked first, and searched for only when it is not there any more.
    private var lastFocus: Accessible?
    private let pages = PageIdentities()

    /// Every process whose windows count as our own: this one and, for a command typed in a terminal, that terminal.
    public let ownProcessIDs: Set<Int32>

    public init(includeConsoleHostsAsOwn: Bool = true) {
        self.shell = GnomeShell()
        // Without a terminal behind it, there is none to protect.
        self.includeConsoleHostsAsOwn = includeConsoleHostsAsOwn && isatty(STDIN_FILENO) != 0
        ownProcessIDs = self.includeConsoleHostsAsOwn ? Self.ancestors(of: getpid()) : [getpid()]
    }

    private static func ancestors(of process: Int32) -> Set<Int32> {
        var found: Set<Int32> = [process], current = process
        while let parent = parentProcess(of: current), parent > 1, !found.contains(parent),
              !["systemd", "gnome-shell", "gnome-session-b", "sshd", "login"].contains(processName(parent) ?? "") {
            found.insert(parent)
            current = parent
        }
        return found
    }

    func isOwn(_ window: ShellWindow) -> Bool {
        ownProcessIDs.contains(window.pid) || (includeConsoleHostsAsOwn && KnownApplications.isTerminal(window.appRef.bundleID))
    }

    // MARK: Who is in front

    public func frontmostApplication() async throws -> AppRef? {
        guard let window = try await shell.state().front, !isOwn(window) else { return nil }
        return window.appRef
    }

    public func frontmostResolution() async throws -> FrontmostResolution {
        guard let window = try await shell.state().front else { return .unknown }
        return isOwn(window) ? .ownProcess(window.appRef) : .external(window.appRef)
    }

    public func isOwnForegroundWindow() async -> Bool { (try? await shell.state().front).flatMap { $0 }.map(isOwn) ?? false }

    public func windowInFront(of app: AppRef, at point: Point?) async -> Rect? {
        guard let state = try? await shell.state(), let window = state.front, window.pid == app.pid else { return nil }
        if let point, state.window(at: point)?.id != window.id { return nil }
        return window.frame
    }

    public func windowReached(at point: Point) async -> WindowReached? {
        (try? await shell.state())?.reached(at: point)
    }

    public func windowCover(over element: ScreenElement) async -> WindowCover? {
        guard let object = Accessible(element.id), let state = try? await shell.state(),
              let home = await window(of: object, in: state)?.window else { return nil }
        return cover(over: home, in: state)
    }

    public func windowCover(overFrontWindowOf app: AppRef) async -> WindowCover? {
        guard let state = try? await shell.state(), let home = state.window(of: app.pid) else { return nil }
        return cover(over: home, in: state)
    }

    private func cover(over home: ShellWindow, in state: ShellState) -> WindowCover {
        WindowCover(home: home.frame, windows: state.windows.prefix { $0.id != home.id }.filter(\.shown).map {
            WindowCover.Window(frame: $0.frame, app: $0.appRef, asksForAnAnswer: [3, 4].contains($0.kind))
        })
    }

    // MARK: Reading

    public func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        let state = try await shell.state()
        let window: ShellWindow
        if let app = query.app {
            guard let found = state.window(of: app.pid) else { throw VersaillesError.invalidInput("no visible window for pid \(app.pid)") }
            window = found
        } else {
            guard let front = state.front else {
                return AccessibilitySnapshot(app: AppRef(bundleID: nil, name: "GNOME", pid: 0), windowTitle: nil, elements: [], capturedAt: Date())
            }
            window = front
        }
        // Never the tree of what is our own: the gate treats it as a surface that is not to be touched.
        guard !isOwn(window) else {
            return AccessibilitySnapshot(app: AppRef(bundleID: nil, name: "versailles-linux", pid: getpid()), windowTitle: window.title,
                                         elements: [], capturedAt: Date())
        }
        let app = query.app ?? window.appRef
        guard let root = await bus.window(for: window) else {
            // A game or a program that shows nothing to assistive technologies: the window is known, and the picture tells the rest.
            var alone = ScreenElement(id: ElementID(rawValue: "window-\(window.id)"), role: .window, rawRole: "AXWindow", frame: window.frame, depth: 0, app: app)
            alone.title = window.title
            return AccessibilitySnapshot(app: app, windowTitle: window.title, elements: [alone], capturedAt: Date())
        }
        lock.withLock { homes[root.object] = window.id }
        let tree = await AccessibilityBus.$sweeping.withValue(query.sweep != nil) {
            // A sweep goes as deep as the window goes, a part at a time, each from where the one before stopped.
            await bus.tree(from: root.object, maxElements: max(1, query.maxElements), maxInPage: query.maxShownInPage,
                           maxDepth: query.sweep == nil ? query.maxDepth : .max, includeOffscreen: query.includeOffscreen,
                           isEnlarged: state.isEnlarged, listing: await bus.listing(of: root.object), sweep: query.sweep)
        }
        // An answer to say so, not an empty screen, which would look like one to the gate.
        guard !tree.nodes.isEmpty else { throw VersaillesError.system(operation: "accessibility.snapshot", code: 0) }
        let layout = window.layout(root: tree.nodes[0].extents)
        var elements = tree.nodes.map { node in
            node.element(kind: .of(role: node.role, states: node.states, isRoot: node.parent == nil, parentRole: node.parent.map { tree.nodes[$0].role }),
                         frame: node.extents.map(layout.onScreen), parent: node.parent.map { tree.nodes[$0].object.id }, app: app)
        }
        let focus = tree.nodes.last { $0.states.contains(.focused) }?.object
        lock.withLock { lastFocus = focus ?? lastFocus }
        if query.interactiveOnly {
            elements = elements.filter { $0.depth == 0 || $0.role.isControl || !$0.actions.isEmpty || $0.rawRole == "AXWebArea" }
        }
        if let roles = query.roles { elements = elements.filter { roles.contains($0.role) } }
        var snapshot = AccessibilitySnapshot(app: app, windowTitle: window.title, elements: elements, capturedAt: Date(),
                                             truncated: tree.truncated, focusedElement: focus?.id)
        snapshot.offscreenLeftOut = tree.leftOutOffscreen
        snapshot.documentWindow = window.id
        let page = await pages.page(in: tree, title: window.title, on: bus)
        snapshot.documentPage = page?.document
        snapshot.pageFingerprint = page?.address
        return snapshot
    }

    // MARK: One element

    struct Home { var object: Accessible, window: ShellWindow, layout: WindowLayout }

    func window(of object: Accessible, in state: ShellState) async -> Home? {
        guard let root = await bus.root(of: object) else { return nil }
        let extents = await bus.extents(of: root)
        func home(_ window: ShellWindow) -> Home { Home(object: root, window: window, layout: window.layout(root: extents)) }
        if let known = lock.withLock({ homes[root] }), let window = state.windows.first(where: { $0.id == known }) { return home(window) }
        for window in state.windows where window.shown && window.isMain {
            if await bus.window(for: window)?.object == root {
                lock.withLock { homes[root] = window.id }
                return home(window)
            }
        }
        return nil
    }

    func element(_ object: Accessible, id: ElementID? = nil, parent: ElementID? = nil, wholeText: Bool = false,
                         in state: ShellState) async -> ScreenElement? {
        async let node = bus.node(object, wholeText: wholeText)
        async let home = window(of: object, in: state)
        guard let node = await node, let home = await home else { return nil }
        let page = state.isEnlarged ? await bus.page(around: object)?.scale ?? 1 : 1
        let above = await bus.parent(of: object)
        let parentRole = [33, 73, 81, 83].contains(node.role) ? await above.asyncFlatMap { await self.bus.role(of: $0) } : nil
        var element = node.element(
            kind: .of(role: node.role, states: node.states, isRoot: object == home.object, parentRole: parentRole),
            frame: node.extents.map { home.layout.onScreen($0.divided(by: page)) }, parent: parent ?? above?.id, app: home.window.appRef)
        if let id { element.id = id }
        return element
    }

    public func element(at point: Point) async throws -> ScreenElement? {
        let state = try await shell.state()
        guard let window = state.window(at: point), !isOwn(window), let root = await bus.window(for: window) else { return nil }
        let place = window.layout(root: root.extents).inWindow(point), scale = state.scale(of: window)
        if await bus.toolkit(of: root.object) == "Chromium" {
            // Chrome answers with what was there before the page last moved, and only then looks. Asked again, it knows.
            _ = await bus.object(at: place, in: root.object, scale: scale)
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let object = await bus.object(at: place, in: root.object, scale: scale) else { return nil }
        lock.withLock { homes[root.object] = window.id }
        return await element(object, in: state)
    }

    public func element(at point: Point, in app: AppRef) async throws -> ScreenElement? {
        guard let hit = try await element(at: point), hit.app?.pid == app.pid else { return nil }
        return hit
    }

    public func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        guard let object = Accessible(approved.id), let live = await element(object, id: approved.id, parent: approved.parent, in: try await shell.state()) else {
            throw ApprovedElementError.vanished(approved.id)
        }
        let placed = await reachable(live, object)
        // The place may be the one told by the program or the one put right by an earlier check.
        guard let attribute = ElementIdentity.mismatch(approved: approved, live: live),
              ElementIdentity.mismatch(approved: approved, live: placed) != nil else { return placed }
        throw ApprovedElementError.changed(approved.id, attribute: attribute)
    }

    /// GTK tells the place of what it draws up to a dozen points beside where it is, but it does know what is at a point.
    /// When the middle of the element is not its own, the middle moves to the nearest place that is.
    private func reachable(_ live: ScreenElement, _ object: Accessible) async -> ScreenElement {
        guard live.role.isControl || live.role == .row, let frame = live.frame, frame.size.width > 0, frame.size.height > 0,
              // Chrome tells it right, and names a video for all the controls drawn in it.
              await bus.toolkit(of: object) != "Chromium",
              let state = try? await shell.state(), let home = await window(of: object, in: state) else { return live }
        func isOwn(_ dx: Double, _ dy: Double) async -> Bool {
            let point = home.layout.inWindow(Point(x: frame.center.x + dx, y: frame.center.y + dy))
            guard let hit = await bus.object(at: point, in: home.object, scale: state.scale(of: home.window)) else { return false }
            return await bus.isInside(hit, of: object)
        }
        if await isOwn(0, 0) { return live }
        for step in [6.0, 12, 18] {
            for (x, y) in [(1.0, 1.0), (-1, -1), (1, 0), (-1, 0), (0, 1), (0, -1), (1, -1), (-1, 1)] where await isOwn(x * step, y * step) {
                var moved = live
                moved.frame = Rect(x: frame.minX + x * step, y: frame.minY + y * step, width: frame.size.width, height: frame.size.height)
                return moved
            }
        }
        return live
    }

    public func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        let live = try await pin(approved)
        guard let hit = try await element(at: point), let inner = Accessible(hit.id), let outer = Accessible(live.id) else {
            throw ApprovedElementError.covered(approved.id)
        }
        if await bus.isInside(inner, of: outer) { return live }
        guard try await isPlayersOwn(live, answering: hit, at: point) else { throw ApprovedElementError.covered(approved.id) }
        return live
    }

    /// As on the Mac: whether `bar` is of a player that answers for all that is drawn in it, such as the one Chrome gives a page
    /// (`SettledHitTest.isBlind`). Nothing says then that the bar is covered, and what a click there does is read back from it.
    private func isPlayersOwn(_ bar: ScreenElement, answering hit: ScreenElement, at point: Point) async throws -> Bool {
        guard bar.role == .slider, SettledHitTest.isAPlayer(role: hit.rawRole, frame: hit.frame, of: bar.frame),
              let own = Accessible(bar.id), let player = Accessible(hit.id), await bus.isInside(own, of: player) else { return false }
        let state = try await shell.state()
        guard let home = await window(of: own, in: state) else { return false }
        let scale = state.scale(of: home.window), page = state.isEnlarged ? await bus.page(around: player)?.scale ?? 1 : 1
        // A player has some twenty elements in it.
        let tree = await bus.tree(from: player, maxElements: 60, maxDepth: 12, includeOffscreen: true, isEnlarged: state.isEnlarged, onlyPlaces: true)
        func away(_ place: Point) -> Double { hypot(place.x - point.x, place.y - point.y) }
        let buttons = tree.nodes.compactMap { node -> Point? in
            guard AccessibleKind.of(role: node.role, states: node.states).role == .button, let place = node.extents,
                  place.size.width >= 4, place.size.height >= 4 else { return nil }
            return home.layout.onScreen(place.divided(by: page)).center
        }.filter { bar.frame?.contains($0) != true }.sorted { away($0) < away($1) }
        func holder(at place: Point) async -> Accessible? { await bus.object(at: home.layout.inWindow(place), in: home.object, scale: scale) }
        return try await SettledHitTest.isBlind(
            inside: buttons, ask: { _ = await holder(at: $0) }, answersTheHolder: { await holder(at: $0) == player },
            sleep: { try await Task.sleep(for: $0) })
    }

    // MARK: Acting

    private static func check(_ outcome: AccessibilityBus.Outcome?, _ element: ElementID, _ action: String) throws {
        switch outcome {
        case .done: return
        // It may have happened: repeating it another way could do it twice.
        case .unconfirmed: throw AccessibilityActionError.unconfirmed(element, action: action)
        case .notSent, nil: throw AccessibilityActionError.notSent(element, action: action)
        }
    }

    /// The buttons of a program answer whatever is on the screen: with the screen locked, or under a question of the system,
    /// nothing is pressed or written behind it.
    private func isReachable() async throws { _ = try await shell.state() }

    public func perform(_ actionName: String, on element: ElementID) async throws {
        try await isReachable()
        guard let object = Accessible(element) else { throw AccessibilityActionError.notSent(element, action: actionName) }
        switch actionName {
        case "AXFocus": return try await focus(element)
        case "AXSelect": return try await select(element)
        case "AXIncrement", "AXDecrement":
            // The program's own step starts from where the bar is: the value Chrome tells of a video that plays is an old one.
            if let index = AccessibleAction.index(of: actionName, among: await bus.actions(of: object)) {
                return try Self.check(await bus.perform(index, on: object), element, actionName)
            }
            guard let range = await bus.range(of: object), range[2] > range[1] else { throw AccessibilityActionError.notSent(element, action: actionName) }
            let step = (range[2] - range[1]) / 10 * (actionName == "AXIncrement" ? 1 : -1)
            try Self.check(await bus.set(min(max(range[0] + step, range[1]), range[2]), on: object), element, actionName)
        default:
            guard let index = AccessibleAction.index(of: actionName, among: await bus.actions(of: object)) else {
                throw AccessibilityActionError.notSent(element, action: actionName)
            }
            try Self.check(await bus.perform(index, on: object), element, actionName)
        }
    }

    public func setValue(_ value: String, on element: ElementID) async throws {
        try await isReachable()
        guard let object = Accessible(element), let node = await bus.node(object), !node.isSecret else {
            throw AccessibilityActionError.notSent(element, action: "set-value")
        }
        if node.range != nil, let number = Double(value) {
            return try Self.check(await bus.set(number, on: object), element, "set-value")
        }
        guard node.offers("org.a11y.atspi.EditableText"), node.states.contains(.editable) else {
            throw AccessibilityActionError.notSent(element, action: "set-value")
        }
        try Self.check(await bus.write(value, into: object), element, "set-value")
    }

    public func select(_ element: ElementID) async throws {
        try await isReachable()
        guard let object = Accessible(element), let outcome = await bus.select(object) else {
            throw VersaillesError.unsupported("This element cannot be selected")
        }
        try Self.check(outcome, element, "AXSelect")
    }

    public func focus(_ element: ElementID) async throws {
        try await isReachable()
        guard let object = Accessible(element), await bus.states(of: object) != nil else { throw VersaillesError.elementNotFound(element) }
        try Self.check(await bus.takeKeyboard(object), element, "focus")
    }

    // MARK: Where the keyboard is

    private func focusedObject() async -> (Accessible, ShellState)? {
        guard let state = try? await shell.state(), let front = state.front, !isOwn(front) else { return nil }
        if let last = lock.withLock({ lastFocus }), await bus.states(of: last)?.contains(.focused) == true,
           await window(of: last, in: state)?.window.id == front.id { return (last, state) }
        guard let window = await bus.window(for: front), let found = await bus.focused(in: window.object) else { return nil }
        lock.withLock { (lastFocus, homes[window.object]) = (found, front.id) }
        return (found, state)
    }

    public func focusedElement() async -> ScreenElement? {
        guard let (object, state) = await focusedObject() else { return nil }
        return await element(object, in: state)
    }

    public func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        guard let focused = await focusedElement(), focused.app?.pid == app.pid else { return nil }
        return focused
    }

    public func focusedElementBeside(_ approved: ScreenElement) async throws -> ScreenElement? {
        guard let (object, state) = await focusedObject(), let beside = Accessible(approved.id),
              let home = await bus.root(of: object), await bus.root(of: beside) == home else { return nil }
        return await element(object, in: state)
    }

    /// `approved` may be gone, and then nothing tells which window it was in: only the same element or one beside it counts.
    public func pinFocused(inWindowOf approved: ScreenElement) async throws -> ScreenElement? {
        guard let focused = try await focusedElementBeside(approved),
              !WrittenFieldReading.isSecure(rawRole: focused.rawRole, subrole: focused.subrole),
              !WrittenFieldReading.isMasked(focused.value) else { return nil }
        return focused
    }

    public var readsWrittenFields: Bool { true }

    public func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        guard let object = Accessible(element.id), let node = await bus.node(object, wholeText: true) else {
            throw ApprovedElementError.vanished(element.id)
        }
        let kind = AccessibleKind.of(role: node.role, states: node.states)
        return .reading(rawRole: kind.rawRole, subrole: kind.subrole, value: node.text, isFocused: node.states.contains(.focused))
    }

    // MARK: Pages and secrets

    /// The address and the title of the page a browser shows, for the safety gate. Never part of a snapshot.
    func page(of app: AppRef) async -> (url: URL, title: String)? {
        guard let state = try? await shell.state(), let window = state.window(of: app.pid), let root = await bus.window(for: window) else { return nil }
        let tree = await bus.tree(from: root.object, maxElements: 600, maxInPage: 1, maxDepth: 40, includeOffscreen: false,
                                  isEnlarged: state.isEnlarged)
        guard let page = tree.nodes.first(where: { $0.role == AccessibleKind.webDocument }),
              let url = await bus.address(of: page.object).flatMap(URL.init(string:)), url.scheme != nil else { return nil }
        return (url, page.name)
    }

    /// Looks into every window once, which is what makes a browser build its tree.
    func wakePages() async throws { _ = await hidden(in: try await shell.state()) }

    /// What of one window must not be in a picture.
    struct Secrets: Equatable, Sendable {
        /// The parts of the window that no other covers.
        var shown: [Rect]
        /// The password fields in it. Nil when nobody could tell.
        var fields: [Rect]?
        /// Where something may be drawn that its program does not tell of.
        var untold: [Rect] = []

        /// What to paint for it in a picture taken between two readings: the fields alone when both name the same places. Otherwise the window
        /// whole: it could not be checked, or a field may have been anywhere between the two.
        static func paint(_ was: Secrets?, _ now: Secrets?) -> [Rect] {
            func places(_ secrets: Secrets?) -> Set<Rect>? { secrets.map { $0.fields.map(Set.init) } ?? [] }
            if let before = places(was), before == places(now) { return now?.fields ?? [] }
            let parts = (was?.shown ?? []) + (now?.shown ?? []), fields = (was?.fields ?? []) + (now?.fields ?? [])
            guard let was, let now, was.shown != now.shown else { return parts + fields }
            let left = parts.map(\.minX).min() ?? 0, top = parts.map(\.minY).min() ?? 0
            return parts + fields + [Rect(x: left, y: top, width: (parts.map(\.maxX).max() ?? 0) - left, height: (parts.map(\.maxY).max() ?? 0) - top)]
        }
    }

    /// What is painted over in every picture: the windows of password managers, the password fields that show, and whole the windows that could
    /// not be checked for them.
    struct Hidden: Sendable {
        var rects: [Rect] = []
        var windows: [UInt64: Secrets] = [:]
        /// The windows that tell what is in them some time after it is drawn.
        var late: [Late] = []

        /// - Parameter answers: what is private of each part of `look`, in the same order.
        init(_ look: Look, answers: [AccessibilityBus.Private?]) {
            rects = look.rects
            for (part, found) in zip(look.parts, answers) {
                windows[part.window.id] = Secrets(shown: part.shown, fields: found?.fields, untold: found?.untold ?? [])
            }
        }

        /// Where what is drawn, if anything, is covered.
        static func untold(before: Hidden, after: Hidden) -> [Rect] { (Array(before.windows.values) + Array(after.windows.values)).flatMap(\.untold) }

        static func paint(before: Hidden, after: Hidden) -> [Rect] {
            before.rects + after.rects + Set(before.windows.keys).union(after.windows.keys).flatMap { Secrets.paint(before.windows[$0], after.windows[$0]) }
        }
    }

    /// A window that tells what is in it up to `latest` after it is drawn, or later when more was running than there were processors for.
    struct Late: Sendable { var window: ShellWindow, shown: [Rect], latest: AccessibilityBus.Lateness, wasBusy: Bool }

    /// With other programs in the way there is no saying how late a window tells. What was drawn for this long before a picture is asked about.
    private static let busyFor = Duration.milliseconds(2400)

    /// Waits until the windows have told of all that was drawn in them before the last picture.
    /// - Parameter drawn: nil when the extension does not say what was.
    /// - Returns: what may have been in the picture and not be told of yet, when there is no knowing.
    func settle(_ late: [Late], drawn: ShellDrawn?, isEnlarged: Bool) async -> [Rect] {
        let began = ContinuousClock.now
        return await bus.together(late) { [self] late -> [Rect] in
            func end(_ latest: Duration) -> ContinuousClock.Instant { began + (drawn?.wait(for: late.shown, latest: latest) ?? latest) }
            func ask(_ latest: Duration, until limit: ContinuousClock.Instant) async -> AccessibilityBus.Untold {
                await bus.hurry(late.window, until: limit) { drawn?.hasChanged(in: $0, latest: latest) ?? true }
            }
            var isBusy = late.wasBusy || Self.isBusy
            if !isBusy {
                let last = end(late.latest.usual)
                guard last > .now else { return [] }
                var left = await ask(late.latest.usual, until: last)
                isBusy = Self.isBusy
                if left == .places, !isBusy {
                    try? await Task.sleep(until: min(last, end(AccessibilityBus.placesLate)))
                    left = await ask(late.latest.usual, until: last)
                    isBusy = Self.isBusy
                }
                if left != .unknown, !isBusy { return [] }
                if !isBusy {
                    try? await Task.sleep(until: last)
                    isBusy = Self.isBusy
                }
                if !isBusy { return [] }
            }
            try? await Task.sleep(until: end(late.latest.busy))
            guard late.latest.isAsked, late.shown.contains(where: { drawn?.hasChanged(in: $0, latest: Self.busyFor) ?? true }),
                  await ask(Self.busyFor, until: .now + .seconds(1)) == .unknown else { return [] }
            return await outsideFilms(drawn?.changed(in: late.shown, latest: Self.busyFor) ?? late.shown, of: late.window, isEnlarged: isEnlarged)
        }.flatMap { $0 }
    }

    /// What of the last picture nobody told of: it was drawn too short a time before it to be in the first reading, and went before the second.
    func untold(_ drawn: ShellDrawn, in late: [Late], read: Double, isEnlarged: Bool) async -> [Rect] {
        await bus.together(late) { [self] late -> [Rect] in
            let places = drawn.untold(in: late.shown, latest: !late.wasBusy && !Self.isBusy ? late.latest.usual : late.latest.isAsked ? Self.busyFor : late.latest.busy, read: read)
            return await outsideFilms(places, of: late.window, isEnlarged: isEnlarged)
        }.flatMap { $0 }
    }

    private func outsideFilms(_ places: [Rect], of window: ShellWindow, isEnlarged: Bool) async -> [Rect] {
        guard !places.isEmpty else { return [] }
        return await bus.films(in: window, isEnlarged: isEnlarged).reduce(places) { left, film in left.flatMap { uncovered($0, by: film) } }
    }

    /// What is hidden because of whose window it is, and the windows whose password fields are still to be asked for, each with what of it shows.
    struct Look: Sendable {
        struct Part: Sendable { var window: ShellWindow, shown: [Rect] }
        var rects: [Rect] = [], parts: [Part] = []
    }

    /// What another window covers is left alone, unless that one may be see-through.
    static func look(at windows: [ShellWindow], own: Set<Int32>, app: (ShellWindow) -> AppRef = \.appRef) -> Look {
        var look = Look(), covers: [Rect] = []
        // The desktop has nothing to type in.
        for window in windows where window.shown && window.kind != 1 && window.frame.size.width > 0 && window.frame.size.height > 0 {
            let shown = covers.reduce([window.frame]) { left, cover in left.flatMap { uncovered($0, by: cover) } }, app = app(window)
            if KnownApplications.isPasswordManager(app.bundleID, name: app.name) { look.rects += shown; continue }
            if !shown.isEmpty, !own.contains(window.pid), !window.isBeingDragged { look.parts.append(.init(window: window, shown: shown)) }
            // The shell does not say which let what is behind them be seen; terminals are the programs with a setting for it.
            if window.isMain || window.isMenu || window.kind == 7, !KnownApplications.isTerminal(app: app) { covers.append(window.frame) }
        }
        return look
    }

    func watch() async -> AccessibilityBus.Watch? { await bus.watch() }
    func processesWithPasswords(in watch: AccessibilityBus.Watch) async -> Set<Int32> { await bus.processesWithPasswords(in: watch) }

    /// More is running than there are processors for: everything takes longer.
    static var isBusy: Bool {
        let told = (try? String(contentsOfFile: "/proc/stat", encoding: .utf8))?.split(separator: "\n").first { $0.hasPrefix("procs_running ") }
        return told.flatMap { Int($0.split(separator: " ")[1]) }.map { $0 > ProcessInfo.processInfo.activeProcessorCount } ?? true
    }

    func hidden(in state: ShellState) async -> Hidden {
        let look = Self.look(at: state.windows, own: ownProcessIDs)
        let windows = look.parts.map(\.window)
        let isBusy = Self.isBusy
        async let late = bus.together(look.parts) { [bus] part in
            await bus.lateness(of: part.window).map { Late(window: part.window, shown: part.shown, latest: $0, wasBusy: isBusy) }
        }
        let answers = await bus.together(look.parts) { [bus] part -> AccessibilityBus.Private? in
            let window = part.window
            if window.isMenu, let holder = await bus.holder(of: window, among: windows, isEnlarged: state.isEnlarged) {
                return await bus.secrets(of: holder, isEnlarged: state.isEnlarged).map { .init(fields: $0.fields.filter { $0.intersection(window.frame) != nil }) }
            }
            let fields = await bus.secrets(of: window, isEnlarged: state.isEnlarged)
            guard fields == nil, window.isMenu else { return fields }
            return await bus.isClearWithItsWindows(window, isEnlarged: state.isEnlarged) ? .init() : nil
        }
        var hidden = Hidden(look, answers: answers)
        hidden.late = await late.compactMap { $0 }
        return hidden
    }

    // MARK: Changes

    public func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        if let app, ownProcessIDs.contains(app.pid) { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            let listening = Task { [bus] in
                let listening = await bus.changes(of: app?.pid) { kind, _ in
                    continuation.yield(AccessibilityChange(kind: kind, app: app, at: Date()))
                }
                let known = listening.isKnown ? app?.pid : nil
                if let known { lock.withLock { listenedTo[known, default: 0] += 1 } }
                // Held until the stream is let go of.
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600 * 24)) }
                if let known { lock.withLock { listenedTo[known, default: 1] -= 1 } }
                withExtendedLifetime(listening.held) {}
            }
            continuation.onTermination = { _ in listening.cancel() }
        }
    }

    public func observesChanges(of app: AppRef) -> Bool? { lock.withLock { listenedTo[app.pid, default: 0] > 0 } }
}

/// The parts of `rect` outside `cover`.
func uncovered(_ rect: Rect, by cover: Rect) -> [Rect] {
    guard let common = rect.intersection(cover), common.size.width > 0, common.size.height > 0 else { return [rect] }
    return [
        Rect(x: rect.minX, y: rect.minY, width: rect.size.width, height: common.minY - rect.minY),
        Rect(x: rect.minX, y: common.maxY, width: rect.size.width, height: rect.maxY - common.maxY),
        Rect(x: rect.minX, y: common.minY, width: common.minX - rect.minX, height: common.size.height),
        Rect(x: common.maxX, y: common.minY, width: rect.maxX - common.maxX, height: common.size.height),
    ].filter { $0.size.width > 0 && $0.size.height > 0 }
}

extension Optional where Wrapped: Sendable {
    func asyncFlatMap<Result>(_ body: (Wrapped) async -> Result?) async -> Result? {
        if let value = self { await body(value) } else { nil }
    }
}

/// Which web page a window shows, for the reading of long pages (`ScreenDocument`): its element and address.
/// `identity` keeps the title cache so long-page sweeps avoid extra bus calls while the title stays unchanged;
/// `page` always reads the live address so `snapshot.pageFingerprint` never goes stale under the same title.
final class PageIdentities: Sendable {
    private let known = Mutex<[Accessible: (title: String, document: UInt64, address: UInt64)]>([:])

    func identity(in tree: AccessibilityBus.Tree, title: String, on bus: AccessibilityBus) async -> UInt64? {
        guard let page = tree.nodes.first(where: { $0.role == AccessibleKind.webDocument && $0.states.contains(.showing) })?.object
        else { return nil }
        if let before = known.withLock({ $0[page] }), before.title == title { return before.document }
        return await fetch(page, title: title, on: bus)?.document
    }

    func page(in tree: AccessibilityBus.Tree, title: String, on bus: AccessibilityBus) async -> (document: UInt64, address: UInt64)? {
        guard let page = tree.nodes.first(where: { $0.role == AccessibleKind.webDocument && $0.states.contains(.showing) })?.object
        else { return nil }
        return await fetch(page, title: title, on: bus)
    }

    private func fetch(_ page: Accessible, title: String, on bus: AccessibilityBus) async -> (document: UInt64, address: UInt64)? {
        // A sweep that goes on holds the states of when it began: the person may have gone to another tab since.
        guard await bus.states(of: page)?.contains(.showing) == true, let address = await bus.address(of: page),
              let url = URL(string: address) else { return nil }
        let addressFingerprint = PageAddress.fingerprint(of: url)
        var hasher = Hasher()
        hasher.combine(page)
        hasher.combine(addressFingerprint)
        let document = UInt64(bitPattern: Int64(hasher.finalize()))
        known.withLock {
            if $0.count >= 32 { $0 = [:] }
            $0[page] = (title, document, addressFingerprint)
        }
        return (document, addressFingerprint)
    }
}
