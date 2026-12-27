import Foundation
import Testing
import VersaillesCore

/// A page with things in it and none that shows was not read yet; one that is blank, or shows one thing, was.
@Suite struct PageUnreadTests {
    private static let page = Rect(x: 0, y: 100, width: 1_000, height: 700)
    private static let shown = Rect(x: 40, y: 140, width: 600, height: 340)

    private static func screen(_ items: [Rect?], page: Rect? = page, _ change: (inout AccessibilitySnapshot) -> Void = { _ in }) -> AccessibilitySnapshot {
        func element(_ id: String, _ raw: String, _ frame: Rect?, depth: Int) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: .other, rawRole: raw, frame: frame, depth: depth)
        }
        var screen = AccessibilitySnapshot(
            app: AppRef(bundleID: "com.example.browser", name: "Browser", pid: 5),
            elements: [element("window", "AXWindow", Rect(x: 0, y: 0, width: 1_000, height: 800), depth: 0),
                       element("back", "AXButton", Rect(x: 10, y: 10, width: 30, height: 30), depth: 1),
                       element("page", "AXWebArea", page, depth: 1)]
                + items.enumerated().map { element("item\($0)", "AXButton", $1, depth: 2) }
                + [element("bar", "AXToolbar", Rect(x: 0, y: 0, width: 1_000, height: 80), depth: 1)],
            capturedAt: Date(timeIntervalSince1970: 0))
        change(&screen)
        return screen
    }

    @Test func thingsWithNoPlaceWereNotRead() {
        let empty = Rect(x: 0, y: 0, width: 0, height: 0), farBelow = Rect(x: 40, y: 2_000, width: 600, height: 340)
        #expect(Self.screen([nil, nil]).isPageUnread)
        #expect(Self.screen([empty, nil]).isPageUnread)
        #expect(Self.screen([farBelow]).isPageUnread)
        #expect(Self.screen([farBelow], page: nil).isPageUnread, "held against the window")
    }

    @Test func oneThingThatShowsIsEnough() {
        #expect(!Self.screen([nil, Self.shown]).isPageUnread)
        #expect(!Self.screen([nil, Self.shown], page: nil).isPageUnread)
    }

    /// Windows leaves out what is out of sight, and says what of it was of the page. What shows counts more.
    @Test func aPageWithEverythingLeftOutWasNotRead() {
        #expect(Self.screen([]) { $0.pageLeftOut = true }.isPageUnread)
        #expect(!Self.screen([Self.shown]) { $0.pageLeftOut = true }.isPageUnread)
    }

    /// On Windows a menu of the browser itself is nearly always out of sight. That says nothing of a blank page.
    @Test(arguments: ["C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe", "com.example.browser"])
    func aBlankPageIsReadWhateverIsLeftOutOfTheWindow(app: String) {
        #expect(!Self.screen([]) {
            ($0.app.bundleID, $0.offscreenLeftOut, $0.pageLeftOut) = (app, true, false)
        }.isPageUnread)
    }

    /// A drawing and a document are one thing with a place and nothing in it.
    @Test func aPageThatIsOneDrawingIsRead() {
        #expect(!Self.screen([Self.page]) { ($0.offscreenLeftOut, $0.pageLeftOut) = (true, true) }.isPageUnread)
    }

    /// Mail and chat applications draw with pages too, and nobody waits for theirs.
    @Test func onlyABrowserIsAskedAbout() {
        #expect(!Self.screen([nil]) { $0.app.bundleID = "com.apple.mail" }.isPageUnread)
        #expect(!Self.screen([]) { ($0.app.bundleID, $0.pageLeftOut) = ("com.example.chat", true) }.isPageUnread)
    }

    @Test func aReadingThatStoppedBeforeTheFirstThingWasNotRead() {
        #expect(Self.screen([]) { $0.truncated = true }.isPageUnread)
        #expect(!Self.screen([Self.shown]) { $0.truncated = true }.isPageUnread)
    }

    /// A panel nobody sees, before the page that shows: the inspector, a side bar drawn as a page.
    @Test func ofSeveralPagesOneThatShowsIsEnough() {
        let hidden = Self.screen([nil]), other = Self.screen([Self.shown]).elements.dropFirst(2)
        var both = hidden
        both.elements.append(contentsOf: other)
        #expect(!both.isPageUnread)
        both.elements = hidden.elements + Self.screen([nil]).elements.dropFirst(2)
        #expect(both.isPageUnread)
    }

    // MARK: - No page at all

    private static func element(
        _ id: String, _ role: ElementRole, _ raw: String, _ frame: Rect?, depth: Int, value: String? = nil, subrole: String? = nil, isFocused: Bool = false
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, subrole: subrole, value: value, frame: frame, isFocused: isFocused, depth: depth)
    }

    /// The first reading of Safari just opened: the window, the empty boxes where the page will be, and the bars.
    private static func onlyBars(_ address: String?, isFocused: Bool = false, app: String = "com.apple.Safari", and more: [ScreenElement] = []) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: AppRef(bundleID: app, name: "App", pid: 5), elements: [
            element("window", .window, "AXWindow", Rect(x: 0, y: 0, width: 1_000, height: 800), depth: 0),
            element("split", .group, "AXSplitGroup", page, depth: 1), element("tabs", .group, "AXTabGroup", page, depth: 2),
            element("box", .scrollArea, "AXScrollArea", page, depth: 3),
        ] + more + [
            element("tools", .toolbar, "AXToolbar", Rect(x: 0, y: 0, width: 1_000, height: 52), depth: 1),
            element("back", .button, "AXButton", Rect(x: 90, y: 10, width: 30, height: 30), depth: 2),
            element("address", .textField, "AXTextField", Rect(x: 200, y: 10, width: 500, height: 30), depth: 3, value: address, isFocused: isFocused),
            element("title", .staticText, "AXStaticText", Rect(x: 400, y: 2, width: 200, height: 16), depth: 1, value: "Gatos"),
            element("close", .button, "AXButton", Rect(x: 10, y: 10, width: 14, height: 14), depth: 1, subrole: "AXCloseButton"),
        ], capturedAt: Date(timeIntervalSince1970: 0))
    }

    @Test func aBrowserWithAnAddressAndNoPageWasNotRead() {
        #expect(Self.onlyBars("site.example").isPageUnread && Self.onlyBars("localhost").isPageUnread)
        #expect(!Self.onlyBars("").isPageUnread && !Self.onlyBars(nil).isPageUnread, "the start page")
        #expect(!Self.onlyBars("site.exa", isFocused: true).isPageUnread, "an address being typed")
        #expect(!Self.onlyBars("site.example", app: "com.apple.Notes").isPageUnread)
    }

    /// The favorites and the tabs are bars too, with what each of them holds.
    @Test func theBarsAreNotWhatTheWindowShows() {
        let bars = [
            Self.element("favorite", .button, "AXButton", Rect(x: 40, y: 56, width: 90, height: 22), depth: 2),
            Self.element("tab", .tab, "AXRadioButton", Rect(x: 0, y: 300, width: 220, height: 28), depth: 3, subrole: "AXTabButton"),
            Self.element("name", .staticText, "AXStaticText", Rect(x: 20, y: 304, width: 90, height: 16), depth: 4, value: "Gatos"),
        ]
        #expect(Self.onlyBars("site.example", and: bars).isPageUnread)
    }

    /// The history, a document of the browser's own: there is an address, and there is something to see.
    @Test(arguments: [ElementRole.button, .link, .staticText, .checkbox, .row, .image])
    func oneThingOutsideTheBarsIsWhatTheWindowShows(role: ElementRole) {
        for frame in [Self.shown, nil] {
            #expect(!Self.onlyBars("site.example", and: [Self.element("thing", role, "AXThing", frame, depth: 4)]).isPageUnread)
        }
    }

    /// The settings of Safari: buttons in the bar, and a field with words that is no address.
    @Test func theSettingsOfABrowserAreRead() {
        func settings(_ things: [ScreenElement]) -> AccessibilitySnapshot {
            AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 5), elements: [
                Self.element("window", .window, "AXWindow", Rect(x: 0, y: 0, width: 700, height: 500), depth: 0)] + things, capturedAt: Date(timeIntervalSince1970: 0))
        }
        let privacy = Self.element("privacy", .button, "AXButton", Rect(x: 200, y: 30, width: 70, height: 50), depth: 1)
        let field = Self.element("home", .textField, "AXTextField", Rect(x: 200, y: 200, width: 300, height: 24), depth: 1, value: "https://site.example")
        #expect(!settings([privacy, field]).isPageUnread)
        #expect(!settings([Self.element("tools", .toolbar, "AXToolbar", Rect(x: 0, y: 20, width: 700, height: 70), depth: 1), field]).isPageUnread)
    }

    @Test func aBlankPageAndAWindowWithNoneAreRead() {
        #expect(!Self.screen([]).isPageUnread)
        #expect(!Self.screen([nil]) { $0.elements.removeAll { $0.rawRole == "AXWebArea" } }.isPageUnread)
    }
}
