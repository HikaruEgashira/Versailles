import Foundation
import Testing
import VersaillesRuntime
@testable import VersaillesLinux

/// The programs an `@` in the bar may be are the ones the Mac would offer.
@Suite("The list that opens with @", .timeLimit(.minutes(1)))
struct LinuxMentionTests {
    private struct Offer: Decodable, Equatable {
        struct Program: Decodable, Equatable { var id: String, name: String }
        var turn: Int, at: Int?, size: Int?, apps: [Program]
    }

    private let notes = Offer.Program(id: "org.example.Notas", name: "Notas")
    private let catalog = InstalledAppsCatalog(initialApps: [("org.example.Notas", "Notas"), ("org.example.Mapas", "Mapas")].map {
        InstalledApp(displayName: $0.1, bundleID: $0.0, path: "/usr/share/applications/\($0.0).desktop")
    })

    private func offered(_ text: String, caret: Int? = nil, from catalog: InstalledAppsCatalog?) async throws -> Offer {
        let gnome = FakeShell(), host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: gnome.way))
        defer { host.stop() }
        if let catalog { host.tag(from: catalog) }
        host.onAction = { _ in }
        let details = try JSONSerialization.data(withJSONObject: ["turn": 4, "text": text, "caret": caret ?? text.utf16.count])
        gnome.tell("mention", String(decoding: details, as: UTF8.self))
        await gnome.wasAsked("Mentions")
        let sent = try #require(gnome.everythingAsked.last { $0.method == "Mentions" }?.arguments)
        return try JSONDecoder().decode(Offer.self, from: Data(sent.utf8))
    }

    @Test func whatFollowsTheAtChoosesThem() async throws {
        #expect(try await offered("abre @not", from: catalog) == Offer(turn: 4, at: 5, size: 4, apps: [notes]))
    }

    @Test func aloneItOffersWhatThereIs() async throws {
        #expect(Set(try await offered("@", from: catalog).apps.map(\.name)) == ["Notas", "Mapas"])
    }

    /// Each program already tagged is one mark, and what is after the caret does not count.
    @Test func itStandsAfterAnother() async throws {
        #expect(try await offered("\u{FFFC} e @no depois", caret: 7, from: catalog) == Offer(turn: 4, at: 4, size: 3, apps: [notes]))
    }

    @Test(arguments: ["ana@notas", "abre @ notas", "abre"]) func thisIsNoTag(_ text: String) async throws {
        #expect(try await offered(text, from: catalog).at == nil)
    }

    @Test func oneThatIsNotThereLeavesTheListEmptyAndIsLookedForAgain() async throws {
        let (missed, tell) = AsyncStream.makeStream(of: Void.self)
        catalog.setMissHandler { tell.yield() }
        #expect(try await offered("@zzz", from: catalog) == Offer(turn: 4, at: 0, size: 4, apps: []))
        for await _ in missed { break }
    }

    @Test func withNoProgramsThereIsNoList() async throws {
        #expect(try await offered("@", from: nil) == Offer(turn: 4, at: nil, size: nil, apps: []))
    }
}
