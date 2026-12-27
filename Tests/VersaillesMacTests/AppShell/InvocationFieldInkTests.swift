import AppKit
import Testing
import VersaillesRuntime
@testable import VersaillesMac

/// Ink-level proof from the REAL WINDOW, in the SAME window: the panel is
/// opened on screen, a window-server picture is taken empty and with text,
/// and the first letter's ink is measured in both pictures.
/// (1) Cut: the first glyph ("D") must sit at least 1 pt inside the field's
///     visible left edge — ink must not touch the first visible column.
/// (2) Baseline: the placeholder's "D" and typed "D" must occupy the same
///     rows (top and bottom within half a point), so the line does not jump
///     when typing starts.
/// Measurement is background-relative (deviation from the field's own
/// background) so it works in light and dark, and restricted to the first
/// glyph's column band so borders, carets and descenders cannot skew it.
/// Rendering the document off-screen missed the baseline defect: only the
/// window-server picture shows what the person sees.
@Suite(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly), .serialized) @MainActor
struct InvocationFieldInkTests {
    private func textView(in view: NSView?) -> NSTextView? {
        guard let view else { return nil }
        if let text = view as? NSTextView, text.isEditable { return text }
        for sub in view.subviews { if let f = textView(in: sub) { return f } }
        return nil
    }

    private func catalog() -> InstalledAppsCatalog {
        InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculator.app"),
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
        ])
    }

    private typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?

    /// A window-server picture of the panel alone, as the person sees it.
    private func capturePanel(_ panel: NSWindow, backdrop: NSWindow?) throws -> NSBitmapImageRep {
        CATransaction.flush()
        let symbol = try #require(dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImageFromArray"))
        let create = unsafeBitCast(symbol, to: Capture.self)
        var windows = [panel]
        if let backdrop { windows.append(backdrop) }
        var numbers: [UnsafeRawPointer?] = windows.map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
        let list = try #require(CFArrayCreate(nil, &numbers, numbers.count, nil))
        let top = NSScreen.screens[0].frame.maxY
        let rect = panel.frame
        let quartz = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height).integral
        let image = try #require(create(quartz, list, 1 | 8)?.takeRetainedValue())
        return NSBitmapImageRep(cgImage: image)
    }

    /// Uniform backdrop behind the panel (same trick as the photo harness),
    /// so the picture's background is the field's own, never the desktop.
    private func backdrop(_ appearance: NSAppearance?) -> NSPanel {
        let screen = NSScreen.screens[0].frame
        let panel = NSPanel(contentRect: screen, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.appearance = appearance
        panel.backgroundColor = .windowBackgroundColor
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        panel.orderFrontRegardless()
        return panel
    }

    private struct Ink {
        var firstColPt: CGFloat = -1 // from the field's visible left edge
        var topPt: CGFloat = -1      // from the field's visible top edge
        var bottomPt: CGFloat = -1
    }

    /// Measures the first glyph "D" of the line in a window picture.
    /// `field` is the scroll view's rect in WINDOW coordinates (bottom-left
    /// origin); the picture's rows run top-first. Ink = deviation from the
    /// field background sampled inside the field, in either theme.
    private func measure(_ rep: NSBitmapImageRep, panel: NSWindow, field: CGRect) -> Ink {
        let scaleX = CGFloat(rep.pixelsWide) / panel.frame.width
        let scaleY = CGFloat(rep.pixelsHigh) / panel.frame.height
        func lum(_ col: Int, _ row: Int) -> Double {
            Double(rep.colorAt(x: col, y: row)?.usingColorSpace(.deviceGray)?.whiteComponent ?? 1)
        }
        // Field top in picture rows, measured from the top of the picture.
        let fieldTopPt = panel.frame.height - field.maxY
        // Background: median luminance well inside the field, past any text.
        var samples: [Double] = []
        for dy in stride(from: 6.0, through: 20.0, by: 2.0) {
            for dx in stride(from: 300.0, through: 350.0, by: 5.0) {
                samples.append(lum(Int((field.minX + dx) * scaleX), Int((fieldTopPt + dy) * scaleY)))
            }
        }
        samples.sort()
        let bg = samples[samples.count / 2]
        // First glyph band: x from the visible edge to +16 pt, full field
        // interior rows (border excluded by 2 pt top/bottom). A row only
        // counts as ink once it has a few deviating pixels across the band,
        // so a stray hairline (caret remnant, border anti-alias) cannot
        // extend the band.
        var topRow = Int.max, bottomRow = Int.min, firstCol = Int.max
        let rowLo = Int((fieldTopPt + 2) * scaleY)
        let rowHi = Int((min(fieldTopPt + 24, fieldTopPt + field.height - 2)) * scaleY)
        let colLo = Int((field.minX + 2) * scaleX)
        let colHi = Int((field.minX + 18) * scaleX)
        for row in max(0, rowLo)..<min(rep.pixelsHigh, rowHi) {
            var rowCols: [Int] = []
            for col in max(0, colLo)..<min(rep.pixelsWide, colHi) {
                if abs(lum(col, row) - bg) > 0.18 { rowCols.append(col) }
            }
            guard rowCols.count >= 3, let lo = rowCols.min(), let hi = rowCols.max(), hi - lo >= 2 else { continue }
            if lo < firstCol { firstCol = lo }
            if row < topRow { topRow = row }
            if row > bottomRow { bottomRow = row }
        }
        var ink = Ink()
        guard firstCol != Int.max else { return ink }
        ink.firstColPt = (CGFloat(firstCol) / scaleX) - field.minX
        ink.topPt = (CGFloat(topRow) / scaleY) - fieldTopPt
        ink.bottomPt = (CGFloat(bottomRow) / scaleY) - fieldTopPt
        return ink
    }

    @Test(arguments: ["aqua", "darkAqua"])
    func firstLetterClearOfTheCutAndOnTheSameLine(look: String) async throws {
        _ = NSApplication.shared
        let appearance = NSAppearance(named: look == "darkAqua" ? NSAppearance.Name.darkAqua : NSAppearance.Name.aqua)
        let model = InvocationPanelModel(installedApplications: catalog())
        let window = InvocationPanelWindow(model: model)
        window.panelForTesting.appearance = appearance
        let back = backdrop(appearance)
        defer { back.orderOut(nil) }
        model.update(phase: .typing, mode: .unified, announcement: nil, audioLevel: 0)
        model.offerTalk(hint: TalkHint.line(shortcut: ShortcutRules.written("Option+Space")), talk: {})
        window.show(focus: true, onKey: {}, onCancel: {})
        try? await Task.sleep(for: .milliseconds(2000))
        let text = try #require(textView(in: window.panelForTesting.contentView))
        let scroll = try #require(text.enclosingScrollView)
        let field = scroll.convert(scroll.bounds, to: nil)
        let panel = window.panelForTesting
        print("INKWIN [\(look)] field=\(field) panel=\(panel.frame) docX=\(text.frame.origin.x) docW=\(text.frame.width)")

        func inkState(_ label: String) async throws -> (ink: Ink, capture: NSBitmapImageRep) {
            try? await Task.sleep(for: .milliseconds(350))
            // The blinking caret sits in the first column when the field is
            // empty: hide it so only glyph ink is measured.
            text.updateInsertionPointStateAndRestartTimer(false)
            text.drawInsertionPoint(in:NSRect(x: text.textContainerOrigin.x, y: text.textContainerOrigin.y, width: 1, height: 18), color: .clear, turnedOn: false)
            CATransaction.flush()
            // First capture warms the window server (a mid-animation frame can
            // still be composited under load); measure the second one.
            _ = try capturePanel(panel, backdrop: back)
            try? await Task.sleep(for: .milliseconds(120))
            CATransaction.flush()
            let rep = try capturePanel(panel, backdrop: back)
            let ink = measure(rep, panel: panel, field: field)
            print("INKWIN [\(look)] \(label) firstColPt=\(ink.firstColPt) top=\(ink.topPt) bottom=\(ink.bottomPt)")
            return (ink, rep)
        }

        // Geometry preconditions for the cut proof (same window, real panel).
        #expect(text.frame.origin.x == 0, "[\(look)] document must start at the cut, x=\(text.frame.origin.x)")
        #expect(text.frame.width <= field.width + 0.5, "[\(look)] document \(text.frame.width)pt wider than visible \(field.width)pt")

        // Empty: placeholder ink must not touch the first visible column.
        let empty = try await inkState("empty")
        #expect(empty.ink.firstColPt >= 1.0, "[\(look)] empty: ink starts \(empty.ink.firstColPt)pt from the visible left edge — touches the cut")

        // Typed with the SAME first letter as the placeholder ("Digite…"):
        // the "D" must stay clear of the cut and on the same rows.
        text.insertText("Digite aqui o que você quer", replacementRange: text.selectedRange())
        try? await Task.sleep(for: .milliseconds(600))
        let typed = try await inkState("typed")
        #expect(typed.ink.firstColPt >= 1.0, "[\(look)] typed: ink starts \(typed.ink.firstColPt)pt from the visible left edge — touches the cut")
        // One picture pixel at 1x, half a point at 2x: raster variation is
        // allowed, but a whole-point baseline jump is not hidden by the tolerance.
        let capturedScale = CGFloat(empty.capture.pixelsHigh) / panel.frame.height
        let baselineTolerance: CGFloat = capturedScale >= 2 ? 0.5 : 1.0
        #expect(abs(typed.ink.topPt - empty.ink.topPt) <= baselineTolerance,
                "[\(look)] baseline: typed top \(typed.ink.topPt)pt vs placeholder \(empty.ink.topPt)pt — line jumps when typing starts")
        #expect(abs(typed.ink.bottomPt - empty.ink.bottomPt) <= baselineTolerance,
                "[\(look)] baseline: typed bottom \(typed.ink.bottomPt)pt vs placeholder \(empty.ink.bottomPt)pt — line jumps when typing starts")

        // Other leading letters must also stay clear of the cut.
        for word in ["Abre", "Vem", "Joga", "Toca", "Wisc"] {
            text.setSelectedRange(NSRange(location: 0, length: text.string.count))
            text.insertText("", replacementRange: text.selectedRange())
            text.insertText(word, replacementRange: text.selectedRange())
            try? await Task.sleep(for: .milliseconds(450))
            let ink = try await inkState(word)
            #expect(ink.ink.firstColPt >= 1.0, "[\(look)] '\(word)…': ink starts \(ink.ink.firstColPt)pt from the visible left edge — touches the cut")
        }
        window.hide()
    }
}
