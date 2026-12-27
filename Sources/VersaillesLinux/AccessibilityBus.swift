import Foundation
import VersaillesCore
import VersaillesPlatform

/// Talks to the programs through their accessibility bus (AT-SPI), as a screen reader does. Asks for many objects at once:
/// one by one, a web page would take seconds.
final class AccessibilityBus: Sendable {
    enum Interface {
        static let accessible = "org.a11y.atspi.Accessible", component = "org.a11y.atspi.Component", text = "org.a11y.atspi.Text"
        static let editable = "org.a11y.atspi.EditableText", action = "org.a11y.atspi.Action", value = "org.a11y.atspi.Value"
        static let selection = "org.a11y.atspi.Selection", collection = "org.a11y.atspi.Collection"
        static let table = "org.a11y.atspi.Table", registry = "org.a11y.atspi.Registry"
        static let document = "org.a11y.atspi.Document", link = "org.a11y.atspi.Hyperlink"
    }

    /// The coordinates of the object's own window: on Wayland no program knows where its window is on the screen.
    private static let ofWindow = BusArgument.unsigned(1)
    /// So that a long page does not fill the queue of the bus.
    private static let atOnce = 300

    private actor Connection {
        private var opening: Task<SessionBus, Error>?
        /// Windows that had nothing inside even after they were asked for it.
        var empty: Set<Accessible> = []
        func leave(_ window: Accessible) { empty.insert(window) }
        /// The names on the bus whose process is known.
        var processes: [String: Int32] = [:]
        /// What the programs are made with, by their name on the bus, which no other gets after them.
        var toolkits: [String: String] = [:]
        func learn(_ toolkit: String, of name: String) { toolkits[name] = toolkit }
        /// The windows of GTK 4 that had a password at some time, or something of another program.
        var secretive: Set<Accessible> = []
        func keep(_ window: Accessible) { secretive.insert(window) }

        func bus() async throws -> SessionBus {
            if let opening { return try await opening.value }
            let task = Task {
                // Programs only fill their trees once somebody says that they are read.
                _ = try? await SessionBus.session.call("org.a11y.Bus", "/org/a11y/bus", "org.freedesktop.DBus.Properties", "Set",
                    [.text("org.a11y.Status"), .text("IsEnabled"), .boxed(.flag(true))])
                let answer = try await SessionBus.session.call("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress", timeout: .seconds(5))
                let bus = SessionBus(address: answer[0]?.text ?? "")
                guard bus.isOpen else { throw VersaillesError.system(operation: "accessibility.bus", code: 0) }
                return bus
            }
            opening = task
            do { return try await task.value } catch { opening = nil; throw error }
        }

        private var listeners = 0, isListening = false
        private var last: Task<Void, Never>?

        /// Tells the programs that somebody listens, with the first who does, and that nobody does after the last: the
        /// registry forgets a whole program at once, not one of its listeners.
        func listen(_ change: Int, _ tell: @escaping @Sendable (_ isListening: Bool) async -> Void) async {
            listeners += change
            let before = last
            let turn = Task {
                await before?.value
                let wanted = listeners > 0
                guard wanted != isListening else { return }
                isListening = wanted
                await tell(wanted)
            }
            last = turn
            await turn.value
        }

        func process(of name: String, on bus: SessionBus) async -> Int32? {
            if let known = processes[name] { return known }
            guard let pid = try? await bus.process(of: name) else { return nil }
            processes[name] = pid
            return pid
        }
    }

    /// One for the whole program: each has a connection of its own to the bus, and knows which windows are awake.
    static let shared = AccessibilityBus()
    private init() {}

    private let connection = Connection()

    // MARK: One question

    func ask(_ object: Accessible, _ interface: String, _ method: String, _ arguments: [BusArgument] = [],
                     timeout: Duration = .seconds(1)) async throws -> BusValue {
        try await connection.bus().call(object.program, object.path, interface, method, arguments, timeout: timeout)
    }

    func property(_ object: Accessible, _ interface: String, _ name: String) async -> BusValue? {
        try? await ask(object, "org.freedesktop.DBus.Properties", "Get", [.text(interface), .text(name)])[0]
    }

    func role(of object: Accessible) async -> Int? {
        try? await ask(object, Interface.accessible, "GetRole")[0]?.whole
    }

    /// Nil when the object is not there any more.
    func states(of object: Accessible) async -> AccessibleStates? {
        guard let answer = try? await ask(object, Interface.accessible, "GetState")[0] else { return nil }
        var states = AccessibleStates(answer)
        // For the person a document of Writer is one field, but there each paragraph has the keyboard by itself.
        if states.contains(.managesDescendants), states.contains(.editable), await role(of: object) == AccessibleKind.document {
            states.set(.focused, await paragraph(of: object) { await self.states(of: $0)?.contains(.focused) == true } != nil)
        }
        return states.contains(.defunct) ? nil : states
    }

    private func paragraph(of document: Accessible, where isIt: @escaping @Sendable (Accessible) async -> Bool) async -> Accessible? {
        await together(await children(of: document)) { ($0, await isIt($0)) }.first(where: \.1)?.0
    }

    func parent(of object: Accessible) async -> Accessible? { Accessible(await property(object, Interface.accessible, "Parent")) }

    func children(of object: Accessible) async -> [Accessible] { await childrenTold(by: object) ?? [] }

    /// Nil when it does not answer, which is not the same as having none.
    private func childrenTold(by object: Accessible) async -> [Accessible]? {
        (try? await ask(object, Interface.accessible, "GetChildren", timeout: .seconds(2)))?[0]?.list.compactMap(Accessible.init)
    }

    func name(of object: Accessible) async -> String { await property(object, Interface.accessible, "Name")?.text ?? "" }

    func extents(of object: Accessible) async -> Rect? {
        guard let answer = try? await ask(object, Interface.component, "GetExtents", [Self.ofWindow])[0] else { return nil }
        return Self.place(answer)
    }

    static func place(_ told: BusValue) -> Rect? { try? Rect(numbers: told.list.compactMap(\.whole).map(Double.init)) }

    func text(of object: Accessible, limit: Int32 = -1) async -> String? {
        let text = try? await ask(object, Interface.text, "GetText", [.int(0), .int(limit)])[0]?.text
        // Firefox says nothing of a text that ends before the limit.
        guard limit > 0, text?.isEmpty == true else { return text }
        return try? await ask(object, Interface.text, "GetText", [.int(0), .int(-1)])[0]?.text
    }

    func actions(of object: Accessible) async -> [String] {
        guard let count = await property(object, Interface.action, "NActions")?.whole, count > 0 else { return [] }
        return await withTaskGroup(of: (Int, String).self) { group in
            for index in 0..<min(count, 24) {
                group.addTask { (index, (try? await self.ask(object, Interface.action, "GetName", [.int(Int32(index))]))?[0]?.text ?? "") }
            }
            return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    func range(of object: Accessible) async -> [Double]? {
        async let value = property(object, Interface.value, "CurrentValue")?.number
        async let least = property(object, Interface.value, "MinimumValue")?.number
        async let most = property(object, Interface.value, "MaximumValue")?.number
        guard let value = await value, let least = await least, let most = await most else { return nil }
        return Self.range([value, least, most])
    }

    /// Nil when one of them is no number or is out of any scale, a time in microseconds included: who counts with them turns them into an `Int`.
    static func range(_ told: [Double]) -> [Double]? { told.allSatisfy { abs($0) < 1e15 } ? told : nil }

    private func placeholder(of object: Accessible) async -> String? {
        guard let answer = try? await ask(object, Interface.accessible, "GetAttributes") else { return nil }
        return answer[0]?["placeholder-text"]?.text ?? answer[0]?["placeholder"]?.text
    }

    /// The address of a page.
    func address(of page: Accessible) async -> String? {
        let answer = try? await ask(page, Interface.document, "GetAttributeValue", [.text("DocURL")])
        if let text = answer?[0]?.text, !text.isEmpty { return text }
        return (try? await ask(page, Interface.document, "GetAttributeValue", [.text("URI")]))?[0]?.text
    }

    // MARK: One object

    /// The first half says whether the object matters; the second, what it says.
    /// - Parameter hiddenToo: no leaves what does not show at its states, for the menus of a large program have hundreds.
    private func outline(_ object: Accessible, parent: Int?, depth: Int, hiddenToo: Bool = true) async -> AccessibleNode? {
        guard let states = await states(of: object) else { return nil }
        guard hiddenToo || states.contains(.showing) else { return AccessibleNode(object: object, role: 0, states: states, parent: parent, depth: depth) }
        async let extents = states.contains(.showing) ? placed(object) : extents(of: object)
        async let interfaces = try? ask(object, Interface.accessible, "GetInterfaces")[0]
        guard let role = await role(of: object) else { return nil }
        var node = AccessibleNode(object: object, role: role, states: states)
        node.interfaces = Set((await interfaces?.list ?? []).compactMap(\.text))
        node.extents = await extents
        if let size = node.extents?.size, size.width < 0 || size.height < 0 { node.extents = nil }
        (node.parent, node.depth) = (parent, depth)
        return node
    }

    /// The place of something that shows, waiting for the program to work it out.
    private func placed(_ object: Accessible) async -> Rect? {
        var place = await extents(of: object)
        for _ in 0..<10 where Self.isYetToBePlaced(place) {
            try? await Task.sleep(for: .milliseconds(30))
            place = await extents(of: object)
        }
        return place
    }

    /// Firefox only works out where the things of a page are once somebody asks, and until then says a size of -1. Not any
    /// size below zero: GTK 4 says whatever is in memory for a part of a window it never drew, and waiting for that took
    /// more than half a second of each reading.
    static func isYetToBePlaced(_ extents: Rect?) -> Bool { extents?.size.width == -1 }

    /// - Parameter wholeText: of a field just written into; a long document is otherwise read up to a point.
    private func filled(_ outline: AccessibleNode, wholeText: Bool = false) async -> AccessibleNode {
        let object = outline.object
        let isField = Self.fields.contains(outline.role) || outline.states.contains(.editable)
        async let name = name(of: object)
        async let description = property(object, Interface.accessible, "Description")?.text
        async let actions = outline.offers(Interface.action) ? actions(of: object) : []
        async let range = outline.offers(Interface.value) && AccessibleKind.withRange.contains(outline.role) ? range(of: object) : nil
        // What is in a password field is not asked for, not even to be thrown away.
        async let text = outline.isSecret ? nil : words(of: outline, isField: isField, wholeText: wholeText)
        async let placeholder = isField ? placeholder(of: object) : nil
        var node = outline
        node.name = await name
        node.description = await description ?? ""
        node.actions = await actions
        node.range = await range
        node.text = await text
        node.placeholder = await placeholder
        return node
    }

    private static let fields: Set<Int> = [11, 52, 60, 61, 76, 77, 79, 94, 96]

    private func words(of node: AccessibleNode, isField: Bool, wholeText: Bool) async -> String? {
        let isEditable = node.states.contains(.editable)
        guard node.offers(Interface.text), isField || AccessibleKind.wordsInText.contains(node.role) else {
            return node.role == AccessibleKind.document && isEditable ? await fieldText(of: node.object)?.whole ?? "" : nil
        }
        let text = await text(of: node.object, limit: wholeText ? -1 : 20_000)?.replacingOccurrences(of: String(FieldText.filling), with: "")
        // The editors of Gmail and of WhatsApp keep each paragraph in an object of its own.
        guard isEditable, text?.unicodeScalars.contains(TextNode.mark) == true else { return text }
        return await fieldText(of: node.object)?.whole ?? text
    }

    func node(_ object: Accessible, wholeText: Bool = false) async -> AccessibleNode? {
        guard let outline = await outline(object, parent: nil, depth: 0) else { return nil }
        return await filled(outline, wholeText: wholeText)
    }

    // MARK: Many

    struct Tree: Sendable {
        /// In reading order, each after its parent.
        var nodes: [AccessibleNode] = []
        var truncated = false
        /// Something of a page is there but beyond what its window shows.
        var leftOutOffscreen = false
        /// Something that shows was not looked into: there was more than the limits, or a part did not answer.
        var unread = false
    }

    /// Reads a window level by level.
    /// - Parameter maxInPage: how many elements of web pages, apart from the limit of the others.
    /// - Parameter isEnlarged: some screen shows everything larger; see `scale(ofPage:in:)`.
    /// - Parameter onlyPlaces: neither what the elements say nor the cells of the long lists and of the sheets.
    /// - Parameter pastItsEdges: what says that it shows is read wherever it says that it is.
    func tree(from root: Accessible, maxElements: Int, maxInPage: Int? = nil, maxDepth: Int, includeOffscreen: Bool, isEnlarged: Bool,
              onlyPlaces: Bool = false, pastItsEdges: Bool = false) async -> Tree {
        guard let first = await outline(root, parent: nil, depth: 0) else { return Tree() }
        var tree = Tree()
        // The scale of the page each is in, nil outside of pages.
        var nodes = [first], pages: [Double?] = [first.role == AccessibleKind.webDocument ? 1 : nil], level = [0]
        var left = maxElements - 1, leftInPage = maxInPage ?? maxElements
        let area = pastItsEdges ? nil : first.extents
        while !level.isEmpty, nodes[level[0]].depth < maxDepth {
            var next: [Int] = []
            let families = await together(level) { [nodes] in ($0, await self.contents(of: nodes[$0], in: area, withCells: !onlyPlaces)) }
            tree.unread = tree.unread || families.contains { $0.1 == nil }
            let asked = families.flatMap { parent, children in (children ?? []).map { (parent, $0) } }
            let depth = nodes[level[0]].depth + 1
            for start in stride(from: 0, to: asked.count, by: Self.atOnce) {
                guard left > 0 || leftInPage > 0, !Task.isCancelled else { tree.truncated = true; break }
                let part = Array(asked[start..<min(asked.count, start + Self.atOnce)])
                let read = await together(part) { await self.outline($0.1, parent: $0.0, depth: depth, hiddenToo: includeOffscreen) }
                tree.unread = tree.unread || read.contains { $0 == nil }
                for case var node? in read {
                    let scale = pages[node.parent!] ?? (node.role != AccessibleKind.webDocument ? nil
                        : isEnlarged ? Self.scale(ofPage: node.extents, in: nodes[node.parent!].extents) : 1)
                    let page = scale != nil
                    if isEnlarged, node.role == AccessibleKind.webDocument, node.extents == nil || nodes[node.parent!].extents == nil { tree.unread = true }
                    if nodes[node.parent!].role == AccessibleKind.document { node.states.set(.focused, false) }
                    if let scale { node.extents = node.extents?.divided(by: scale) }
                    if !includeOffscreen, isOffscreen(node, in: area) {
                        tree.leftOutOffscreen = tree.leftOutOffscreen || (page && node.states.contains(.visible))
                        continue
                    }
                    guard page ? leftInPage > 0 : left > 0 else { tree.truncated = true; continue }
                    if page { leftInPage -= 1 } else { left -= 1 }
                    next.append(nodes.count)
                    nodes.append(node)
                    pages.append(scale)
                }
            }
            level = next
        }
        // The last level was not asked what it holds.
        tree.unread = tree.unread || tree.truncated || !level.isEmpty
        tree.nodes = Self.inReadingOrder(onlyPlaces ? nodes : await together(nodes) { await self.filled($0) })
        return tree
    }

    /// Nil when it does not answer.
    private func contents(of node: AccessibleNode, in area: Rect?, withCells: Bool) async -> [Accessible]? {
        guard node.states.contains(.managesDescendants), node.role == 55 || node.role == 92 else { return await childrenTold(by: node.object) }
        return withCells ? await cellsShown(in: node, area: area) : []
    }

    /// The cells that show of a list of GTK 3 or of a sheet. It may say it has millions, so they are not gone through: the
    /// table tells what is at a point, and from that corner the rows and the columns that show are asked for by number.
    private func cellsShown(in table: AccessibleNode, area: Rect?) async -> [Accessible] {
        guard table.offers(Interface.table), let all = table.extents, let shown = area.map({ all.intersection($0) }) ?? all else { return [] }
        var corner: (row: Int32, column: Int32)?
        // The names of the columns may be above the first one.
        for step in 0..<8 where corner == nil {
            let point = Point(x: shown.minX + 5, y: shown.minY + 5 + Double(step) * 8)
            if let found = await object(at: point, in: table.object), await role(of: found) == AccessibleKind.cell { corner = await place(of: found, in: table.object) }
        }
        guard let corner else { return [] }
        func showing(_ atOnce: Int32, _ place: @escaping @Sendable (Int32) -> (Int32, Int32)) async -> [Int32] {
            var found: [Int32] = []
            for start in stride(from: Int32(0), to: 200, by: Int(atOnce)) {
                let places = await together(Array(start..<start + atOnce)) { step -> (Int32, Rect)? in
                    guard let cell = await self.cell(place(step), of: table.object), let extents = await self.extents(of: cell) else { return nil }
                    return (step, extents)
                }
                // What was hidden by a filter has no size.
                let inside = places.compactMap { $0 }.filter { $0.1.size.width > 0 && $0.1.size.height > 0 && $0.1.intersection(shown) != nil }
                found += inside.map(\.0)
                if inside.last?.0 != start + atOnce - 1 { break }
            }
            return found
        }
        async let down = showing(40) { (corner.row + $0, corner.column) }
        async let across = showing(20) { (corner.row, corner.column + $0) }
        let (rows, columns) = await (down, across)
        var cells: [(place: (Int32, Int32), cell: Accessible)] = []
        for start in stride(from: 0, to: columns.count, by: 6) {
            let places = columns[start..<min(columns.count, start + 6)].flatMap { column in rows.map { (corner.row + $0, corner.column + column) } }
            // Most of a sheet is empty, and would leave no room for the rest.
            let full = await together(places) { place -> ((Int32, Int32), Accessible)? in
                guard let cell = await self.cell(place, of: table.object), await self.text(of: cell, limit: 1) != "" else { return nil }
                return (place, cell)
            }.compactMap { $0 }
            if full.isEmpty { break }
            cells += full.map { (place: $0.0, cell: $0.1) }
        }
        cells.sort { $0.place < $1.place }
        // The one in use matters even when it is empty: it is where the keyboard writes.
        let used = Accessible(try? await ask(table.object, Interface.selection, "GetSelectedChild", [.int(0)])[0])
        return cells.map(\.cell) + (used.map { used in cells.contains { $0.cell == used } ? [] : [used] } ?? [])
    }

    private func place(of cell: Accessible, in table: Accessible) async -> (row: Int32, column: Int32)? {
        guard let index = try? await ask(cell, Interface.accessible, "GetIndexInParent")[0]?.whole, index >= 0 else { return nil }
        async let row = ask(table, Interface.table, "GetRowAtIndex", [.int(Int32(index))])[0]?.whole
        async let column = ask(table, Interface.table, "GetColumnAtIndex", [.int(Int32(index))])[0]?.whole
        // More than any sheet has, with room for the steps `cellsShown` counts from there.
        let most = 1 << 30
        guard let row = try? await row, let column = try? await column, (0..<most).contains(row), (0..<most).contains(column) else { return nil }
        return (Int32(row), Int32(column))
    }

    private func cell(_ place: (Int32, Int32), of table: Accessible) async -> Accessible? {
        Accessible(try? await ask(table, Interface.table, "GetAccessibleAt", [.int(place.0), .int(place.1)])[0])
    }

    private func isOffscreen(_ node: AccessibleNode, in area: Rect?) -> Bool {
        guard node.states.contains(.showing) else { return true }
        guard let area, let extents = node.extents, extents.size.width > 0, extents.size.height > 0 else { return false }
        return extents.intersection(area) == nil
    }

    private static func inReadingOrder(_ nodes: [AccessibleNode]) -> [AccessibleNode] {
        var children = [[Int]](repeating: [], count: nodes.count)
        for (index, node) in nodes.enumerated() { if let parent = node.parent { children[parent].append(index) } }
        var ordered: [AccessibleNode] = [], pending = nodes.isEmpty ? [] : [(0, Int?.none)]
        while let (index, parent) = pending.popLast() {
            var node = nodes[index]
            node.parent = parent
            pending += children[index].reversed().map { ($0, ordered.count) }
            ordered.append(node)
        }
        return ordered
    }

    /// Asks about all of them at the same time, and gives the answers in the same order.
    func together<Item: Sendable, Answer: Sendable>(_ items: [Item], _ ask: @escaping @Sendable (Item) async -> Answer) async -> [Answer] {
        var answers: [(Int, Answer)] = []
        for start in stride(from: 0, to: items.count, by: Self.atOnce) {
            await withTaskGroup(of: (Int, Answer).self) { group in
                for index in start..<min(items.count, start + Self.atOnce) { group.addTask { (index, await ask(items[index])) } }
                for await answer in group { answers.append(answer) }
            }
        }
        return answers.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: Programs and their windows

    struct Window: Sendable {
        var object: Accessible
        var title: String
        var states: AccessibleStates
        var extents: Rect?
        /// Also when it did not say: only one that says something else is left out.
        var mayShow: Bool { states.contains(.showing) || states == AccessibleStates() }
    }

    func programs() async -> [Accessible] {
        await children(of: Accessible(program: Interface.registry, path: "/org/a11y/atspi/accessible/root"))
    }

    /// What a program is made with.
    func toolkit(of object: Accessible) async -> String {
        if let known = await connection.toolkits[object.program] { return known }
        let program = Accessible(program: object.program, path: "/org/a11y/atspi/accessible/root")
        guard let told = await property(program, "org.a11y.atspi.Application", "ToolkitName")?.text, !told.isEmpty else { return "" }
        await connection.learn(told, of: object.program)
        return told
    }

    /// What a few questions tell of the passwords in a window of GTK 4. Of the other programs, some leave things out of the list.
    private func verdict(on window: Accessible, toolkit: String) async -> AccessibleListing.Verdict {
        guard toolkit == "GTK" else { return .unsure(passwords: [], unread: []) }
        let cache = Accessible(program: window.program, path: "/org/a11y/atspi/cache")
        return await AccessibleListing.verdict(on: window, list: { try? await ask(cache, "org.a11y.atspi.Cache", "GetItems", timeout: .seconds(2)) },
                                               children: { await together($0) { ($0, await self.childrenTold(by: $0)) } })
    }

    func process(of object: Accessible) async -> Int32? {
        guard let bus = try? await connection.bus() else { return nil }
        return await connection.process(of: object.program, on: bus)
    }

    func windows(of program: Accessible) async -> [Window] {
        // A program may name objects of another as its own, and who it is was asked of this one alone.
        await together(await children(of: program).filter { $0.program == program.program }) { object in
            async let title = self.name(of: object)
            async let extents = self.extents(of: object)
            return Window(object: object, title: await title, states: await self.states(of: object) ?? AccessibleStates(), extents: await extents)
        }
    }

    /// The object of a window the shell tells of.
    func window(for window: ShellWindow) async -> Window? {
        guard let found = await match(for: window) else { return nil }
        await wake(found.object)
        return found
    }

    /// Chrome, and what is built with it, shows an empty window until a program asks for what screen readers ask for: the
    /// attributes. Everything that looks into a window comes through here, the search for passwords to paint over included.
    private func wake(_ window: Accessible) async {
        async let attributes = ask(window, Interface.accessible, "GetAttributes")
        let children = await children(of: window)
        _ = try? await attributes
        guard children.isEmpty, await !connection.empty.contains(window) else { return }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(50))
            if await !self.children(of: window).isEmpty { return }
        }
        await connection.leave(window)
    }

    /// The windows of the program that a window of the shell is of, and of no other: any program can call a window as it likes. One in a box
    /// of Flatpak talks through a helper, another process of the same box.
    private func siblings(of window: ShellWindow) async -> [Window] {
        let box = flatpakScope(of: window.pid)
        let own = await together(await programs()) { ($0, await self.process(of: $0)) }.filter { _, process in
            process == window.pid || box != nil && process.flatMap(flatpakScope(of:)) == box
        }
        return await together(own) { await self.windows(of: $0.0) }.flatMap { $0 }
    }

    /// Whether what is in a menu is told with the window it opened from, and no window of its program has a password. The things of the menu are
    /// told at places that are not its own, maybe out of the window: they count wherever they are.
    func isClearWithItsWindows(_ menu: ShellWindow, isEnlarged: Bool) async -> Bool {
        let windows = await siblings(of: menu), shown = windows.filter(\.mayShow)
        guard let one = shown.first, Self.isToldWithItsWindow(menu, among: windows, toolkit: await toolkit(of: one.object)) else { return false }
        return await together(shown) {
            await self.passwords(in: $0.object, toolkit: self.toolkit(of: $0.object), isEnlarged: isEnlarged, pastItsEdges: true) == []
        }.allSatisfy { $0 }
    }

    /// GTK does so. A menu that is there by itself tells its own things, and one that could not be read is not known by its window.
    static func isToldWithItsWindow(_ menu: ShellWindow, among windows: [Window], toolkit: String) -> Bool {
        toolkit.lowercased().hasPrefix("gtk") && !windows.isEmpty && alike(windows, menu).isEmpty
    }

    private func match(for window: ShellWindow) async -> Window? {
        let windows = await siblings(of: window), alike = Self.alike(windows, window)
        // Two windows on the same page differ in which one is used.
        return alike.first { $0.states.contains(.active) == window.focused } ?? alike.first
            ?? windows.first { $0.title == window.title && !window.title.isEmpty }
            ?? windows.first { $0.states.contains(.active) } ?? windows.first { $0.states.contains(.showing) }
    }

    /// The ones that may be `window`: with its size and its title, or the ones that show with its size.
    static func alike(_ windows: [Window], _ window: ShellWindow) -> [Window] {
        let sized = windows.filter { window.place(sized: $0.extents) != nil }
        let titled = sized.filter { $0.title == window.title && !window.title.isEmpty }
        return titled.isEmpty ? sized.filter { $0.states.contains(.showing) } : titled
    }

    /// The window that holds an object, the last before the program itself.
    func root(of object: Accessible) async -> Accessible? {
        var current = object
        for _ in 0..<80 {
            guard let parent = await parent(of: current) else { return nil }
            if await role(of: parent) == AccessibleKind.application { return current }
            current = parent
        }
        return nil
    }

    func isInside(_ object: Accessible, of ancestor: Accessible) async -> Bool {
        var current: Accessible? = object
        for _ in 0..<80 {
            guard let here = current else { return false }
            if here == ancestor { return true }
            if await isSameCell(here, ancestor) { return true }
            current = await parent(of: here)
        }
        return false
    }

    /// LibreOffice makes another object for the same cell every time it is asked about one.
    private func isSameCell(_ one: Accessible, _ other: Accessible) async -> Bool {
        guard one.program == other.program, await role(of: one) == AccessibleKind.cell, await role(of: other) == AccessibleKind.cell,
              let table = await parent(of: one), await parent(of: other) == table,
              let place = await place(of: one, in: table), let otherPlace = await self.place(of: other, in: table) else { return false }
        return place == otherPlace
    }

    /// On a screen that shows everything larger, Chrome counts its page in pixels, and the rest of its window in points, as
    /// the other programs do. The page fills what holds it, so its size beside that one says by how much.
    static func scale(ofPage page: Rect?, in holder: Rect?) -> Double {
        guard let page, let holder, holder.size.width > 0, holder.size.height > 0 else { return 1 }
        let scale = page.size.width / holder.size.width
        // GNOME goes from 100 to 400%.
        return scale > 1.05 && scale < 4.2 && abs(page.size.height / holder.size.height - scale) < 0.05 * scale ? scale : 1
    }

    /// The outermost page an object is in, with its scale. Without a scale nobody knows how it counts.
    func page(around object: Accessible) async -> (object: Accessible, scale: Double?)? { await wayUp(from: object).page }

    /// The outermost page on the way up from an object to its program, and whether the whole way is known: half of it may miss that page.
    private func wayUp(from object: Accessible) async -> (page: (object: Accessible, scale: Double?)?, isWhole: Bool) {
        var page: (Accessible, holder: Accessible)?, current = object, isTold = true, isWhole = false
        for _ in 0..<80 {
            let here = current
            async let told = role(of: here), above = parent(of: here)
            let role = await told
            isTold = isTold && role != nil
            if role == AccessibleKind.application { isWhole = isTold; break }
            guard let parent = await above else { break }
            if role == AccessibleKind.webDocument { page = (here, parent) }
            current = parent
        }
        guard let page else { return (nil, isWhole) }
        async let extents = extents(of: page.0)
        guard let holder = await self.extents(of: page.holder), let place = await extents else { return ((page.0, nil), isWhole) }
        return ((page.0, Self.scale(ofPage: place, in: holder)), isWhole)
    }

    /// `place` in points, as what is in no page is told already. Nil in a page that nobody knows how it counts.
    static func inPoints(_ place: Rect, page: (object: Accessible, scale: Double?)?) -> Rect? {
        guard let page else { return place }
        return page.scale.map(place.divided(by:))
    }

    /// Where to hide a page that was not told yet, by the place of what holds it: until then the page itself may say any place, and even that it
    /// takes no room. A frame with no room shows nothing, but a window always has some for its page.
    static func placeOfUntold(holder: Rect?, isInAPage: Bool) -> Rect? {
        guard let holder, isInAPage || holder.size.width > 0 && holder.size.height > 0 else { return nil }
        return holder
    }

    /// What is at a point of a window, the innermost.
    /// - Parameter scale: of the screen the window is on.
    func object(at point: Point, in window: Accessible, scale: Double) async -> Accessible? {
        // Firefox tells every place in points, but takes the one it is asked about in pixels.
        if scale != 1, await toolkit(of: window) == "Gecko" {
            return await object(at: Point(x: point.x * scale, y: point.y * scale), in: window)
        }
        let found = await object(at: point, in: window)
        guard scale != 1, let found, let page = await page(around: found), let larger = page.scale, larger != 1 else { return found }
        return await object(at: Point(x: point.x * larger, y: point.y * larger), in: page.object) ?? page.object
    }

    private func object(at point: Point, in window: Accessible) async -> Accessible? {
        guard point.x.isFinite, point.y.isFinite, abs(point.x) < 1e6, abs(point.y) < 1e6 else { return nil }
        var found: Accessible?, current = window
        for _ in 0..<80 {
            guard let answer = try? await ask(current, Interface.component, "GetAccessibleAtPoint",
                                              [.int(Int32(point.x)), .int(Int32(point.y)), Self.ofWindow]),
                  let inner = Accessible(answer[0]), inner != current else { break }
            (found, current) = (inner, inner)
        }
        return found
    }

    /// The object with the keyboard in a window: only what shows is looked into.
    func focused(in window: Accessible) async -> Accessible? {
        var level = [window], found: Accessible?
        for _ in 0..<80 where !level.isEmpty {
            let children = await together(level) { await self.children(of: $0) }.flatMap { $0 }
            let states = await together(children) { ($0, await self.states(of: $0)) }
            // The one inside: a list and its row may both say they have it.
            found = states.first { $0.1?.contains(.focused) == true }?.0 ?? found
            level = states.filter { $0.1?.contains(.showing) == true && $0.1?.contains(.managesDescendants) == false }.map(\.0)
            if let found, level.contains(found) { level = [found] }
        }
        return found
    }

    /// Every object with one of `roles` and all of `states`, whatever its attributes and interfaces: both are sets of bits, 32 in each number.
    private static func matches(_ roles: [Int], _ states: [AccessibleState] = [], most: Int = 0) -> [BusArgument] {
        func bits(_ values: [Int], words: Int) -> String {
            var all = [UInt32](repeating: 0, count: words)
            for value in values { all[value / 32] |= 1 << (value % 32) }
            return all.map { "\(Int32(bitPattern: $0))" }.joined(separator: ", ")
        }
        return [
            .written(type: "(aiia{ss}iaiiasib)", "([\(bits(states.map { Int($0.rawValue) }, words: 2))], 1, {}, 1, [\(bits(roles, words: 4))], 2, [], 1, false)"),
            .unsigned(1), .int(Int32(most)), .flag(true),
        ]
    }

    /// The most fields and frames a window is asked about: a page may have as many as it likes, and each takes some questions.
    private static let mostInAWindow = 300
    private static let fieldsAndPages = matches([AccessibleKind.passwordText, AccessibleKind.webDocument, AccessibleKind.webFrame], most: mostInAWindow)
    private static let openThings = matches([AccessibleKind.menu, AccessibleKind.panel, AccessibleKind.comboBox], [.showing], most: 300)

    /// The window that tells what is in a menu, each thing at its own place, as browsers do with the menus, lists and calendars they open.
    func holder(of menu: ShellWindow, among windows: [ShellWindow], isEnlarged: Bool) async -> ShellWindow? {
        for window in windows where window.pid == menu.pid && !window.isMenu {
            for candidate in Self.alike(await siblings(of: window), window) where ["Gecko", "Chromium"].contains(await toolkit(of: candidate.object)) {
                guard let answer = try? await ask(candidate.object, Interface.collection, "GetMatches", Self.openThings, timeout: .seconds(2)) else { continue }
                let layout = window.layout(root: candidate.extents)
                let isTold = await together((answer[0]?.list ?? []).compactMap(Accessible.init)) { object in
                    async let role = self.role(of: object), states = self.states(of: object)
                    guard let place = await self.extents(of: object), let states = await states, states.contains(.showing) else { return false }
                    let isField = await role == AccessibleKind.comboBox
                    guard !isField || states.contains(.expanded) else { return false }
                    let scale = isEnlarged ? await self.page(around: object)?.scale ?? 1 : 1
                    return Self.isDrawn(layout.onScreen(place.divided(by: scale)), isOpenField: isField, in: menu.frame)
                }
                if isTold.contains(true) { return window }
            }
        }
        return nil
    }

    /// Whether what is told at `place` is what a menu shows: the same place or, for an open field, the one its list hangs from.
    static func isDrawn(_ place: Rect, isOpenField: Bool, in menu: Rect) -> Bool {
        // Borders and roundings differ by a point or two.
        func near(_ one: Double, _ other: Double) -> Bool { abs(one - other) <= 4 }
        guard near(place.minX, menu.minX) else { return false }
        if isOpenField { return near(place.maxY, menu.minY) || near(place.minY, menu.maxY) }
        return near(place.minY, menu.minY) && near(place.maxX, menu.maxX) && near(place.maxY, menu.maxY)
    }

    /// The password fields that show in a window, on the screen. Nil when nobody can tell: its program shows nothing to assistive technologies,
    /// did not answer, or has more in the window than is read.
    func secrets(of window: ShellWindow, isEnlarged: Bool) async -> [Rect]? {
        // Of two that may be the one, both.
        var found: [Rect] = [], candidates = Self.alike(await siblings(of: window), window)
        if candidates.isEmpty { return nil }
        candidates = await together(candidates) { await self.wake($0.object); return $0 }
        for (candidate, fields) in await together(candidates, { ($0, await self.secrets(in: $0.object, isNormal: window.kind == 0, isEnlarged: isEnlarged)) }) {
            guard let fields else { return nil }
            found += fields.map(window.layout(root: candidate.extents).onScreen)
        }
        return found
    }

    /// - Parameter isNormal: it is no dialog nor menu.
    private func secrets(in window: Accessible, isNormal: Bool, isEnlarged: Bool) async -> [Rect]? {
        let toolkit = await toolkit(of: window)
        // Firefox and Chrome look for them by themselves, all at once, however long the page. The others are not asked to:
        // LibreOffice goes through every cell of a sheet, millions of them, and answers nobody for as long.
        if ["Gecko", "Chromium"].contains(toolkit), let answer = try? await ask(window, Interface.collection, "GetMatches", Self.fieldsAndPages, timeout: .seconds(2)) {
            guard case let .list(told)? = answer[0], case let objects = told.compactMap(Accessible.init), objects.count == told.count,
                  told.count < Self.mostInAWindow else { return nil }
            let found = Self.passwords(in: await together(objects) { await self.browserPart($0, isEnlarged: isEnlarged) })
            // With no page that shows, a dialog or a menu of the browser, there is no telling whether it looked: read as any other window.
            if found.sawAPage { return found.fields }
        }
        return await passwords(in: window, toolkit: toolkit, isEnlarged: isEnlarged, hasAPage: isNormal && toolkit == "Chromium")
    }

    /// The places of the passwords in a window, read object by object when a few questions do not tell that it has none.
    /// - Parameter hasAPage: a window of Chrome is there for a page: one that names none did not tell it yet.
    private func passwords(in window: Accessible, toolkit: String, isEnlarged: Bool, hasAPage: Bool = false, pastItsEdges: Bool = false) async -> [Rect]? {
        var passwords: [Accessible] = [], unread: [Accessible] = []
        // Where a password is matters as soon as the picture is taken: with one there, no question goes before the ones about its place.
        if await !connection.secretive.contains(window) {
            switch await verdict(on: window, toolkit: toolkit) {
            case .clear: return []
            case .lost: return nil
            case let .unsure(had, untold): (passwords, unread) = (had, untold)
            }
        }
        let tree = await tree(from: window, maxElements: 1500, maxDepth: 60, includeOffscreen: false, isEnlarged: isEnlarged, onlyPlaces: true, pastItsEdges: pastItsEdges)
        if hasAPage, !tree.nodes.contains(where: { $0.role == AccessibleKind.webDocument }) { return nil }
        let fields = Self.passwords(in: tree)
        if toolkit == "GTK", !passwords.isEmpty || !unread.isEmpty || fields?.isEmpty == false { await connection.keep(window) }
        return Self.missing(from: tree, passwords: passwords, unread: unread).isEmpty ? fields : nil
    }

    /// What was in a window a moment ago, and so may be in the picture, and is not in what was read of it: gone, out of sight, or a password no longer one.
    static func missing(from tree: Tree, passwords: [Accessible], unread: [Accessible]) -> [Accessible] {
        let read = Set(tree.nodes.map(\.object)), secret = Set(tree.nodes.filter(\.isSecret).map(\.object))
        return passwords.filter { !secret.contains($0) } + unread.filter { !read.contains($0) }
    }

    /// A password field, a page or a frame of one, as a browser tells it. Without `role`, `isEmpty` or `place` it did not say.
    struct BrowserPart: Sendable { var role: Int?, shows = true, isEmpty: Bool?, place: Rect? }

    private func browserPart(_ object: Accessible, isEnlarged: Bool) async -> BrowserPart {
        async let role = role(of: object), children = childrenTold(by: object)
        let shows = await states(of: object)?.contains(.showing) != false
        var part = BrowserPart(role: await role, shows: shows, isEmpty: await children?.isEmpty)
        let isUntold = part.role == AccessibleKind.webDocument && part.isEmpty != false
        guard shows, let told = isUntold ? await parent(of: object) : object else { return part }
        part.place = await placed(told)
        guard isEnlarged || isUntold, let place = part.place else { return part }
        let up = await wayUp(from: told)
        if isEnlarged { part.place = up.isWhole ? Self.inPoints(place, page: up.page) : nil }
        if isUntold {
            let isInAPage = up.page != nil
            part.place = Self.placeOfUntold(holder: part.place, isInAPage: isInAPage)
            // The page in a frame that is not drawn may still say that it shows. What a window holds its page in is not asked.
            if isInAPage { part.shows = await states(of: told)?.contains(.showing) != false }
        }
        return part
    }

    /// The places to hide of what a browser found. A page that shows with nothing in it is one the browser did not tell yet: it is hidden as a field is.
    static func passwords(in parts: [BrowserPart]) -> (sawAPage: Bool, fields: [Rect]?) {
        let shown = parts.filter(\.shows), pages: Set<Int?> = [AccessibleKind.webDocument, AccessibleKind.webFrame]
        let hidden = shown.filter { !pages.contains($0.role) || $0.isEmpty != false }.map(\.place)
        // -1 is how a program says that it does not know.
        let isTold = hidden.allSatisfy { $0.map { $0.size.width >= 0 && $0.size.height >= 0 } == true }
        return (shown.contains { $0.role == AccessibleKind.webDocument }, isTold ? hidden.compactMap { $0 } : nil)
    }

    /// Nil when some part of the window was not read, when a password is there and nobody says where, and for a window with nothing inside.
    static func passwords(in tree: Tree) -> [Rect]? {
        guard !tree.unread, tree.nodes.count > 1 else { return nil }
        // A page with nothing in it was not told yet, as in `passwords(in parts:)`.
        let full = Set(tree.nodes.compactMap(\.parent))
        let places = tree.nodes.indices.filter { index in
            let node = tree.nodes[index]
            return node.isSecret || !full.contains(index) && [AccessibleKind.webDocument, AccessibleKind.webFrame].contains(node.role)
        }.map { index in
            guard tree.nodes[index].role == AccessibleKind.webDocument, let holder = tree.nodes[index].parent else { return cover(index, in: tree.nodes) }
            let around = sequence(first: holder) { tree.nodes[$0].parent }
            return placeOfUntold(holder: tree.nodes[holder].extents, isInAPage: around.contains { tree.nodes[$0].role == AccessibleKind.webDocument })
        }
        return places.contains { $0.map { $0.size.width < 0 || $0.size.height < 0 } != false } ? nil : places.compactMap { $0 }
    }

    /// GTK 4 leaves the padding of the boxes around an element out of its sums, and tells it above and to the left of where
    /// it is. The padding is what a box has beyond its children, so the cover goes from the place told to the true one.
    // ponytail: taken as even on both sides, for GTK tells nothing better. A box wider than its children for another reason
    // only makes the cover larger, up to a point.
    static func cover(_ index: Int, in nodes: [AccessibleNode]) -> Rect? {
        guard var cover = nodes[index].extents else { return nil }
        var box = nodes[index].parent
        while let parent = box {
            box = nodes[parent].parent
            let inside = nodes.filter { $0.parent == parent }.compactMap(\.extents).filter { $0.size.width > 0 && $0.size.height > 0 }
            guard let outside = nodes[parent].extents, let left = inside.map(\.minX).min(), let right = inside.map(\.maxX).max(),
                  let top = inside.map(\.minY).min(), let bottom = inside.map(\.maxY).max() else { continue }
            cover.size.width += min(max(0, (outside.maxX - right - (left - outside.minX)) / 2), 48)
            cover.size.height += min(max(0, (outside.maxY - bottom - (top - outside.minY)) / 2), 48)
        }
        return cover
    }

    // MARK: Acting

    enum Outcome: Sendable { case done, notSent, unconfirmed }

    func act(_ object: Accessible, _ interface: String, _ method: String, _ arguments: [BusArgument]) async -> Outcome {
        guard let answer = try? await ask(object, interface, method, arguments, timeout: .seconds(3)) else { return .unconfirmed }
        return answer[0]?.flag == false ? .notSent : .done
    }

    func perform(_ index: Int, on object: Accessible) async -> Outcome { await act(object, Interface.action, "DoAction", [.int(Int32(index))]) }
    func takeKeyboard(_ object: Accessible) async -> Outcome {
        guard await role(of: object) == AccessibleKind.document, await states(of: object)?.contains(.editable) == true else {
            return await act(object, Interface.component, "GrabFocus", [])
        }
        // Back to where the person was writing.
        let used = await paragraph(of: object) { await self.property($0, Interface.text, "CaretOffset")?.number ?? -1 >= 0 }
        guard let used = if let used { used } else { await children(of: object).last } else { return .notSent }
        return await states(of: used)?.contains(.focused) == true ? .done : await act(used, Interface.component, "GrabFocus", [])
    }
    func write(_ text: String, into object: Accessible) async -> Outcome { await act(object, Interface.editable, "SetTextContents", [.text(text)]) }

    func set(_ value: Double, on object: Accessible) async -> Outcome {
        do {
            _ = try await ask(object, "org.freedesktop.DBus.Properties", "Set",
                              [.text(Interface.value), .text("CurrentValue"), .boxed(.number(value))], timeout: .seconds(3))
            return .done
        } catch { return .unconfirmed }
    }

    /// Selects a row of a list. Nil when the list lets nobody do it, and for a cell: marked this way it leaves the keyboard in
    /// the cell it was, and what is typed next would be written over that one. The click of the mouse takes it along.
    func select(_ object: Accessible) async -> Outcome? {
        guard await role(of: object) != AccessibleKind.cell, let list = await parent(of: object),
              let place = try? await ask(object, Interface.accessible, "GetIndexInParent")[0]?.whole, place >= 0,
              let offered = try? await ask(list, Interface.accessible, "GetInterfaces")[0],
              offered.list.contains(.text(Interface.selection)) else { return nil }
        func choose() async -> Outcome { await act(list, Interface.selection, "SelectChild", [.int(Int32(place))]) }
        var outcome = await choose()
        // GTK 4 adds it to what was selected, and what comes next would be done to all of them. A list that lets only one be
        // selected is not cleared: its window would show nothing for a moment.
        if case .done = outcome, let count = await property(list, Interface.selection, "NSelectedChildren")?.number, count > 1 {
            _ = await act(list, Interface.selection, "ClearSelection", [])
            outcome = await choose()
        }
        // As with a click: the next arrow, or Del, starts from there.
        if case .done = outcome { _ = await takeKeyboard(object) }
        return outcome
    }

    // MARK: What changes

    private static let events = [
        "object:state-changed:focused", "object:state-changed:showing", "object:state-changed:checked", "object:state-changed:selected",
        "object:children-changed", "object:text-changed", "object:property-change:accessible-name",
        "object:property-change:accessible-value", "window",
    ]

    /// Asks the programs to tell what changes in them, while what it returns is held: they only do it, and only cost, while
    /// somebody asks. `isKnown` is whether the one of `process` was found; without it, every program is heard.
    func changes(
        of process: Int32?, _ heard: @escaping @Sendable (AccessibilityChange.Kind, String) -> Void
    ) async -> (held: [SessionBus.Subscription], isKnown: Bool) {
        guard let bus = try? await connection.bus() else { return ([], false) }
        var program: String?
        if let process {
            program = await together(await programs()) { ($0, await self.process(of: $0)) }.first { $0.1 == process }?.0.program
        }
        let subscriptions = ["Object", "Window"].map { group in
            bus.listen(from: program, interface: "org.a11y.atspi.Event.\(group)") { signal in
                switch (signal.member, signal.values[0]?.text) {
                case ("StateChanged", "focused"): if signal.values[1]?.number == 1 { heard(.focusChanged, signal.sender) }
                case ("StateChanged", "checked"), ("StateChanged", "selected"), ("TextChanged", _), ("PropertyChange", "accessible-value"):
                    heard(.valueChanged, signal.sender)
                case ("Create", _): heard(.windowCreated, signal.sender)
                case ("Destroy", _), ("Close", _): heard(.windowClosed, signal.sender)
                case ("Activate", _): heard(.applicationActivated, signal.sender)
                case ("Deactivate", _): heard(.applicationDeactivated, signal.sender)
                default: heard(.treeChanged, signal.sender)
                }
            }
        }
        let tell: @Sendable (Bool) async -> Void = { [self] isListening in
            for event in Self.events { _ = try? await registry(isListening ? "RegisterEvent" : "DeregisterEvent", event, on: bus) }
        }
        await connection.listen(1, tell)
        return (subscriptions + [SessionBus.Subscription { [connection] in Task { await connection.listen(-1, tell) } }], program != nil)
    }

    private func registry(_ method: String, _ event: String, on bus: SessionBus) async throws {
        try await bus.call(Interface.registry, "/org/a11y/atspi/registry", Interface.registry, method, [.text(event)])
    }
}
