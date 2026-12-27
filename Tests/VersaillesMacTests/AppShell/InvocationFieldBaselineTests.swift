import AppKit
import SwiftUI
import Testing
import VersaillesRuntime
@testable import VersaillesMac

/// Off-screen ink proof for the placeholder baseline. No NSWindow is created:
/// the real editor is hosted, laid out and drawn into an image, so this runs on CI.
@Suite(.serialized) @MainActor
struct InvocationFieldBaselineTests {
    private struct Ink {
        var top = CGFloat.infinity
        var bottom = -CGFloat.infinity
        var count = 0
    }

    private func textView(in view: NSView?) -> MentionNSTextView? {
        guard let view else { return nil }
        if let text = view as? MentionNSTextView, text.isEditable { return text }
        for subview in view.subviews {
            if let found = textView(in: subview) { return found }
        }
        return nil
    }

    private func makeEditor(language: String, dark: Bool) throws -> (NSHostingView<AnyView>, MentionNSTextView) {
        let model = InvocationPanelModel()
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        let panel = InvocationPanel(model: model, initiallySettled: true)
            .environment(\.colorScheme, dark ? .dark : .light)
        let host = NSHostingView(rootView: AnyView(panel))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 510, height: 540)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
        let text = try #require(textView(in: host))
        text.placeholderText = MentionPanelStrings.fieldPlaceholder(preferredLanguages: [language])
        text.placeholderColor = dark ? NSColor.white : NSColor.black
        text.textColor = dark ? NSColor.white : NSColor.black
        text.insertionPointColor = .clear
        text.typingAttributes = [
            .font: text.font ?? NSFont.systemFont(ofSize: 16),
            .foregroundColor: dark ? NSColor.white : NSColor.black,
        ]
        return (host, text)
    }

    private func flush(_ host: NSHostingView<AnyView>) {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
    }

    private func render(_ text: NSTextView, scale: CGFloat, dark: Bool) throws -> Ink {
        let size = text.bounds.size
        let image = NSImage(size: NSSize(width: size.width * scale, height: size.height * scale))
        image.lockFocusFlipped(true)
        let context = try #require(NSGraphicsContext.current)
        context.cgContext.scaleBy(x: scale, y: scale)
        (dark ? NSColor.black : NSColor.white).setFill()
        context.cgContext.fill(CGRect(origin: .zero, size: size))
        text.draw(text.bounds)
        image.unlockFocus()
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        var ink = Ink()
        for row in 0..<rep.pixelsHigh {
            for column in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { continue }
                let rgb = min(color.redComponent, color.greenComponent, color.blueComponent)
                let isInk = dark ? rgb > 0.5 : rgb < 0.5
                guard color.alphaComponent > 0.05, isInk else { continue }
                ink.top = min(ink.top, CGFloat(row) / scale)
                ink.bottom = max(ink.bottom, CGFloat(row) / scale)
                ink.count += 1
            }
        }
        return ink
    }

    @Test("placeholder and typed glyph share the baseline", arguments: [
        ("pt-BR", false, CGFloat(1)), ("pt-BR", false, CGFloat(2)),
        ("pt-BR", true, CGFloat(1)), ("pt-BR", true, CGFloat(2)),
        ("en-US", false, CGFloat(1)), ("en-US", false, CGFloat(2)),
        ("en-US", true, CGFloat(1)), ("en-US", true, CGFloat(2)),
    ])
    func placeholderAndTypedGlyphShareTheBaseline(language: String, dark: Bool, scale: CGFloat) throws {
        _ = NSApplication.shared
        let (host, text) = try makeEditor(language: language, dark: dark)
        let glyph = "D"
        text.placeholderText = glyph
        flush(host)
        let placeholder = try render(text, scale: scale, dark: dark)
        #expect(placeholder.count > 0, "placeholder drew no ink")

        text.insertText(glyph, replacementRange: text.selectedRange())
        flush(host)
        let typed = try render(text, scale: scale, dark: dark)
        #expect(typed.count > 0, "typed glyph drew no ink")
        let tolerance: CGFloat = scale == 2 ? 0.5 : 1.0
        #expect(abs(placeholder.top - typed.top) <= tolerance,
                "\(language) dark=\(dark) \(scale)x: placeholder top \(placeholder.top), typed top \(typed.top)")
        #expect(abs(placeholder.bottom - typed.bottom) <= tolerance,
                "\(language) dark=\(dark) \(scale)x: placeholder bottom \(placeholder.bottom), typed bottom \(typed.bottom)")

        for accented in ["Á", "Ç", "g", "j"] {
            text.setSelectedRange(NSRange(location: 0, length: text.string.utf16.count))
            text.insertText("", replacementRange: text.selectedRange())
            flush(host)
            text.placeholderText = accented
            flush(host)
            let prompt = try render(text, scale: scale, dark: dark)
            text.insertText(accented, replacementRange: text.selectedRange())
            flush(host)
            let real = try render(text, scale: scale, dark: dark)
            #expect(prompt.count > 0 && real.count > 0, "\(accented): missing ink")
            #expect(abs(prompt.top - real.top) <= tolerance,
                    "\(language) dark=\(dark) \(scale)x \(accented): placeholder top \(prompt.top), typed top \(real.top)")
            #expect(abs(prompt.bottom - real.bottom) <= tolerance,
                    "\(language) dark=\(dark) \(scale)x \(accented): placeholder bottom \(prompt.bottom), typed bottom \(real.bottom)")
        }
    }
}
