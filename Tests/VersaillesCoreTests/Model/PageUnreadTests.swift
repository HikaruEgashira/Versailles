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

    /// The reader asked the browser, whatever places it gave.
    @Test func theBrowserSaysThatNothingShows() {
        #expect(Self.screen([Self.shown]) { $0.pageShowsNothing = true }.isPageUnread)
    }

    /// Windows and Linux leave out what is out of sight, and say that they did.
    @Test func aPageWithEverythingLeftOutWasNotRead() {
        #expect(Self.screen([]) { $0.offscreenLeftOut = true }.isPageUnread)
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

    /// The first reading of Safari just opened: the window and its bars, and no page.
    @Test func aBrowserWithAnAddressAndNoPageWasNotRead() {
        func window(_ address: String?, isFocused: Bool = false, app: String = "com.apple.Safari") -> AccessibilitySnapshot {
            var screen = Self.screen([])
            screen.elements.removeAll { $0.rawRole == "AXWebArea" }
            screen.elements.append(ScreenElement(id: ElementID(rawValue: "address"), role: .textField, rawRole: "AXTextField", value: address,
                                                 frame: Rect(x: 200, y: 10, width: 500, height: 30), isFocused: isFocused, depth: 2))
            screen.app = AppRef(bundleID: app, name: "App", pid: 5)
            return screen
        }
        #expect(window("site.example").isPageUnread && window("localhost").isPageUnread)
        #expect(!window("").isPageUnread && !window(nil).isPageUnread, "the start page")
        #expect(!window("site.exa", isFocused: true).isPageUnread, "an address being typed")
        #expect(!window("site.example", app: "com.apple.Notes").isPageUnread)
    }

    @Test func aBlankPageAndAWindowWithNoneAreRead() {
        #expect(!Self.screen([]).isPageUnread)
        #expect(!Self.screen([nil]) { $0.elements.removeAll { $0.rawRole == "AXWebArea" } }.isPageUnread)
    }
}
