import Testing
@testable import VersaillesLinux

@Suite("What a program of GTK 4 lists of itself")
struct AccessibleListingTests {
    private static let program = ":1.9"
    private static func object(_ name: String) -> Accessible { Accessible(program: program, path: "/a11y/\(name)") }
    private static func reference(_ name: String) -> BusValue { .list([.text(program), .text(name.isEmpty ? Accessible.nowhere : "/a11y/\(name)")]) }

    /// One line of `Cache.GetItems`. GTK says of all of them, hidden or not, that they show.
    private static func line(_ name: String, in parent: String, role: Int = 39, children: Int = 0, states: Int = 1 << 25 | 1 << 30) -> BusValue {
        .list([reference(name), reference("root"), reference(parent), .number(0), .number(Double(children)), .list([.text("org.a11y.atspi.Component")]),
               .text("Name of \(name)"), .number(Double(role)), .text(""), .list([.number(Double(states)), .number(0)])])
    }

    private static let window = line("window", in: "root", role: AccessibleKind.frame, children: 1)

    /// - Parameter later: what the lists after the first say, when it is not the same.
    /// - Parameter told: what each says is in it. Whoever is not here does not answer.
    private static func verdict(_ lines: [BusValue], later: [BusValue]? = nil, told: [String: [String]]) async -> AccessibleListing.Verdict {
        var lists = [lines, later ?? lines]
        return await AccessibleListing.verdict(on: object("window"), list: { .list([.list(lists.count > 1 ? lists.removeFirst() : lists[0])]) },
                                               children: { $0.map { holder in (holder, told.first { object($0.key) == holder }?.value.map(object)) } })
    }

    private static let unsure = AccessibleListing.Verdict.unsure(passwords: [], unread: [])
    private static func saw(_ password: String) -> AccessibleListing.Verdict { .unsure(passwords: [object(password)], unread: []) }

    @Test("A window with everything known and no password is clear")
    func clear() async {
        #expect(await Self.verdict([Self.window, Self.line("box", in: "window", children: 1), Self.line("label", in: "box", role: 29)],
                                   told: ["window": ["box"], "box": ["label"]]) == .clear)
    }

    @Test("A password, a page and what another program draws are not clear, even hidden or in another window",
          arguments: [AccessibleKind.passwordText, AccessibleKind.webDocument, AccessibleKind.webFrame], ["window", "other window"])
    func notClear(role: Int, parent: String) async {
        #expect(await Self.verdict([Self.window, Self.line("label", in: "window"), Self.line("field", in: parent, role: role)], told: ["window": ["label"]]) == Self.unsure)
    }

    @Test("A password that the window has is remembered")
    func password() async {
        #expect(await Self.verdict([Self.window, Self.line("field", in: "window", role: AccessibleKind.passwordText)], told: ["window": ["field"]]) == Self.saw("field"))
    }

    /// The person goes from the page of the name to the one of the password: the first is still listed, as if it showed and in the
    /// same place, and the second is not there until somebody asks about it.
    @Test("The page of a password that just took the place of another is seen in the second list")
    func turnedPage() async {
        let name = Self.line("name", in: "window", role: 79)
        #expect(await Self.verdict([Self.window, name], later: [Self.window, name, Self.line("password", in: "window", role: AccessibleKind.passwordText)],
                                   told: ["window": ["password"], "password": []]) == Self.saw("password"))
    }

    /// A password that leaves one box may be out of sight for a moment: that window is covered.
    @Test("A box that had nothing when the others were asked is asked too once something moved to it",
          arguments: [(79, AccessibleListing.Verdict.clear), (AccessibleKind.passwordText, .lost)])
    func moved(role: Int, verdict: AccessibleListing.Verdict) async {
        let window = Self.line("window", in: "root", role: AccessibleKind.frame, children: 3), label = Self.line("label", in: "window")
        let before = [window, label, Self.line("from", in: "window", children: 1), Self.line("to", in: "window"), Self.line("field", in: "from", role: role)]
        let after = [window, label, Self.line("from", in: "window"), Self.line("to", in: "window", children: 1), Self.line("field", in: "to", role: role)]
        #expect(await Self.verdict(before, later: after, told: ["window": ["label", "from", "to"], "from": [], "to": ["field"]]) == verdict)
        #expect(await Self.verdict(before, later: after, told: ["window": ["label", "from", "to"], "from": []]) == .lost, "it did not answer")
    }

    @Test("A field that was one of a password in either list is remembered", arguments: [true, false])
    func changedRole(isSecretFirst: Bool) async {
        let plain = [Self.window, Self.line("field", in: "window", role: 79)], secret = [Self.window, Self.line("field", in: "window", role: AccessibleKind.passwordText)]
        #expect(await Self.verdict(isSecretFirst ? secret : plain, later: isSecretFirst ? plain : secret, told: ["window": ["field"]]) == Self.saw("field"))
    }

    @Test("What went away or did not answer while the window was read leaves it unknown, even when the rest adds up")
    func lost() async {
        let window = Self.line("window", in: "root", role: AccessibleKind.frame, children: 2), label = Self.line("label", in: "window")
        let field = Self.line("field", in: "window", role: AccessibleKind.passwordText)
        #expect(await Self.verdict([window, label, field], later: [Self.window, label], told: ["window": ["label", "field"]]) == .lost)
        #expect(await Self.verdict([window, label, Self.line("box", in: "window", children: 1)], later: [window, label, Self.line("box", in: "window")],
                                   told: ["window": ["label", "box"]]) == .lost)
        #expect(await Self.verdict([Self.window, label], told: [:]) == .lost)
        #expect(await Self.verdict([Self.window, Self.line("label", in: "window", states: 1 << 6 | 1 << 25)], told: ["window": ["label"]]) == .lost)
        // The box went with its password before the window answered, and nothing else tells of them.
        let box = Self.line("box", in: "window", children: 1), inBox = Self.line("field", in: "box", role: AccessibleKind.passwordText)
        #expect(await Self.verdict([window, label, box, inBox], later: [Self.window, label], told: ["window": ["label"], "box": ["field"]]) == .lost)
        #expect(await Self.verdict([window, label, field], later: [Self.window, label], told: ["window": ["label"]]) == .lost, "nobody named the password")
        var lists = [BusValue.list([.list([Self.window, label])])]
        #expect(await AccessibleListing.verdict(on: Self.object("window"), list: { lists.popLast() }, children: { $0.map { ($0, [Self.object("label")]) } }) == .lost)
    }

    @Test("A window with nothing inside, with nothing that shows, that is not listed or that another program draws in is not clear")
    func unknown() async {
        #expect(await Self.verdict([Self.line("window", in: "root")], told: [:]) == Self.unsure)
        #expect(await Self.verdict([Self.window, Self.line("box", in: "window", states: 0)], told: ["window": ["box"]]) == Self.unsure)
        #expect(await Self.verdict([], told: [:]) == .lost)
        #expect(await AccessibleListing.verdict(on: Self.object("window"), list: { nil }, children: { _ in [] }) == Self.unsure)
        let elsewhere = Accessible(program: ":1.10", path: "/a11y/page"), list = BusValue.list([.list([Self.window])])
        #expect(await AccessibleListing.verdict(on: Self.object("window"), list: { list }, children: { $0.map { ($0, [elsewhere]) } })
            == .unsure(passwords: [], unread: [elsewhere]))
    }

    @Test("What is not in the first list is asked at once, however deep",
          arguments: [(79, AccessibleListing.Verdict.clear), (AccessibleKind.passwordText, AccessibleListingTests.saw("field"))])
    func newBox(role: Int, verdict: AccessibleListing.Verdict) async {
        let label = Self.line("label", in: "window"), window = Self.line("window", in: "root", role: AccessibleKind.frame, children: 2)
        let after = [window, label, Self.line("box", in: "window", children: 1), Self.line("inner", in: "box", children: 1), Self.line("field", in: "inner", role: role)]
        let told = ["window": ["label", "box"], "box": ["inner"], "inner": ["field"], "field": []]
        #expect(await Self.verdict([window, label], later: after, told: told) == verdict)
        #expect(await Self.verdict([window, label], later: Array(after.dropLast()), told: told) == .lost, "it went before the second list")
    }

    @Test("What never stops naming others is not asked forever")
    func endless() async {
        var asked = 0
        let list = BusValue.list([.list([Self.window])])
        let verdict = await AccessibleListing.verdict(on: Self.object("window"), list: { list }, children: { $0.map { asked += 1; return ($0, [Self.object("\(asked)")]) } })
        #expect(verdict == .lost && asked == 60)
        // Each time the list is asked for, the last box has just got another inside.
        var boxes = 0
        let growing = await AccessibleListing.verdict(on: Self.object("window"), list: {
            boxes += 1
            return .list([.list([Self.window] + (1...boxes).map { Self.line("\($0)", in: $0 == 1 ? "window" : "\($0 - 1)", children: $0 < boxes ? 1 : 0) })])
        }, children: { $0.map { box in (box, [Self.object("\((Int(box.path.dropFirst("/a11y/".count)) ?? 0) + 1)")]) } })
        #expect(growing == .unsure(passwords: [], unread: [Self.object("8")]) && boxes == 9)
    }

    @Test("A box that has less than when it was listed may have hidden a password that the list still has")
    func shrank() async {
        let window = Self.line("window", in: "root", role: AccessibleKind.frame, children: 2), label = Self.line("label", in: "window")
        let field = Self.line("field", in: "window", role: AccessibleKind.passwordText)
        #expect(await Self.verdict([window, label, field], later: [Self.window, label, field], told: ["window": ["label"]]) == .lost)
        #expect(await Self.verdict([window, label, Self.line("field", in: "window")], later: [Self.window, label, Self.line("field", in: "window")],
                                   told: ["window": ["label"]]) == .clear, "nothing there is a password")
        #expect(await Self.verdict([Self.window, label, field], told: ["window": ["label"]]) == Self.unsure, "it was hidden all along")
    }

    @Test("What was there a moment ago is missing when the window is read without it, or when a password is no longer one")
    func missing() {
        let field = Self.object("field"), box = Self.object("box")
        var tree = AccessibilityBus.Tree()
        tree.nodes = [AccessibleNode(object: field, role: 79, states: AccessibleStates()), AccessibleNode(object: box, role: 39, states: AccessibleStates())]
        #expect(AccessibilityBus.missing(from: tree, passwords: [field], unread: [box]) == [field])
        #expect(AccessibilityBus.missing(from: tree, passwords: [], unread: [box, Self.object("other")]) == [Self.object("other")])
        tree.nodes[0].role = AccessibleKind.passwordText
        #expect(AccessibilityBus.missing(from: tree, passwords: [field], unread: []) == [])
    }

    @Test("Only what holds something in the window is asked, and one that holds itself neither goes on forever nor is clear")
    func holders() async {
        let lines = [Self.window, Self.line("box", in: "window", children: 1), Self.line("label", in: "box"),
                     Self.line("other window", in: "root", children: 1), Self.line("other label", in: "other window")]
        #expect(Set(AccessibleListing(.list([.list(lines)]))?.holders(under: Self.object("window")) ?? []) == [Self.object("window"), Self.object("box")])
        #expect(await Self.verdict(lines, told: ["window": ["box"], "box": ["window"]]) == Self.unsure)
    }

    @Test("Lines that make no sense are left out")
    func nonsense() {
        let lines: [BusValue] = [.text("no"), .list([.number(1)]), .list([Self.reference(""), Self.reference("root"), Self.reference("window"), .number(0), .number(0),
                                                                        .list([]), .text(""), .number(29), .text(""), .list([])])]
        #expect(AccessibleListing(.list([.list(lines)]))?.items.isEmpty == true)
        #expect(AccessibleListing(.text("")) == nil && AccessibleListing(.list([.text("no")])) == nil && AccessibleListing(nil) == nil)
        #expect(AccessibleListing(.list([.list([Self.window, Self.window])])) == nil, "which of the two is true, nobody knows")
    }
}
