import AppKit
import SwiftUI
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// Renders the new page through the same `ImageRenderer` path the other settings snapshots use.
@MainActor
struct ConfirmationSettingsViewSnapshotTests {
    @Test func rendersFourLinesInLightAndDark() throws {
        let folder = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"]
        for scheme in [ColorScheme.light, .dark] {
            let view = ConfirmationSettingsView(locale: .ptBR, store: InMemoryConfirmationPreferencesStore())
                .buttonStyle(SetupButtonStyle())
                .toggleStyle(SetupSwitch())
                .tint(Color.setupAccent)
                .frame(width: 548)
                .padding(24)
                .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            #expect(bitmap.pixelsWide == 2 * (548 + 48))
            if let folder {
                let url = URL(fileURLWithPath: folder).appendingPathComponent("confirmations-\(scheme).png")
                try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
            }
        }
    }
}
