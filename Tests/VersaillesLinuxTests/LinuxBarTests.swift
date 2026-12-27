import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesLinux

/// The bar says how to talk with the keys, and offers the microphone, only to who can use them.
@Suite("The bar to type in", .timeLimit(.minutes(1)))
struct LinuxBarTests {
    private struct Bar: Decodable, Equatable { var voice: Bool, talk: Bool, hint: String? }

    private func opened(_ language: String, canTalk: Bool, hasKeys: Bool = true, learned: Bool = false) async throws -> Bar {
        let gnome = FakeShell(), host = LinuxUIHost(languages: [language], shell: GnomeShell(bus: gnome.way))
        defer { host.stop() }
        let name = "LinuxBarTests.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        if learned { TalkHint.learned(defaults: defaults) }
        if hasKeys { #expect(host.setShortcut(try #require(LinuxShortcut("3,65478")), name: "Ctrl+Alt+F9")) }
        host.offerTalk { canTalk }
        host.showInvocation(focusVoice: false, defaults: defaults)
        await gnome.wasAsked("Bar")
        let sent = try #require(gnome.everythingAsked.last { $0.method == "Bar" }?.arguments)
        return try JSONDecoder().decode(Bar.self, from: Data(sent.utf8))
    }

    @Test(arguments: [("pt-BR", "Segure Ctrl+Alt+F9 para falar"), ("en-US", "Hold Ctrl+Alt+F9 to talk")])
    func teachesTheKeys(_ language: String, _ line: String) async throws {
        #expect(try await opened(language, canTalk: true) == Bar(voice: false, talk: true, hint: line))
    }

    @Test func aPersonWhoTalkedWithThemIsNotTaughtAgain() async throws {
        #expect(try await opened("pt-BR", canTalk: true, learned: true) == Bar(voice: false, talk: true, hint: nil))
    }

    @Test func withNoVoiceNeitherIsOffered() async throws {
        #expect(try await opened("pt-BR", canTalk: false) == Bar(voice: false, talk: false, hint: nil))
    }

    @Test func withNoKeysThereIsNothingToTeach() async throws {
        #expect(try await opened("pt-BR", canTalk: true, hasKeys: false) == Bar(voice: false, talk: true, hint: nil))
    }
}
