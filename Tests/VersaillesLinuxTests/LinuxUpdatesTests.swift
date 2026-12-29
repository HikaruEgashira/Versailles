import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// A new version is told of, once, and its page opens. Nothing is brought nor put in.
@MainActor @Suite struct LinuxUpdatesTests {
    /// GitHub, the person and the clock, all pretend.
    private final class Computer: @unchecked Sendable {
        let lock = NSLock()
        private var _offer: UpdateOffer?, _looks = 0, _notices: [String] = [], _fails = false
        private var _sinceInput: Double? = 60, _now = Date(timeIntervalSince1970: 1_800_000_000)
        var offer: UpdateOffer? { get { lock.withLock { _offer } } set { lock.withLock { _offer = newValue } } }
        var fails: Bool { get { lock.withLock { _fails } } set { lock.withLock { _fails = newValue } } }
        var sinceInput: Double? { get { lock.withLock { _sinceInput } } set { lock.withLock { _sinceInput = newValue } } }
        var now: Date { get { lock.withLock { _now } } set { lock.withLock { _now = newValue } } }
        var looks: Int { lock.withLock { _looks } }
        var notices: [String] { lock.withLock { _notices } }
        func look() throws -> UpdateOffer? {
            try lock.withLock {
                _looks += 1
                if _fails { throw URLError(.notConnectedToInternet) }
                return _offer
            }
        }
        /// What the person does during each wait. Without any left, the wait never ends.
        var during: [Double] { get { lock.withLock { _during } } set { lock.withLock { _during = newValue } } }
        private var _during: [Double] = []
        private let never = AsyncStream<Void>.makeStream()
        func pause() async {
            let next = lock.withLock { _during.isEmpty ? nil : _during.removeFirst() }
            if let next { sinceInput = next } else { for await _ in never.stream {} }
        }
        func note(_ text: String) { lock.withLock { _notices.append(text) } }
    }

    private let computer = Computer(), center = NotificationCenter()

    private func opened(_ bench: Bench, offering version: String?) throws -> (LinuxUpdates, UpdateModel, UpdateSettings) {
        computer.offer = try version.map { UpdateOffer(version: try #require(AppVersionNumber($0)), image: nil) }
        var work = UpdateModel.Work.unavailable
        work.offer = { [computer] in try computer.look() }
        work = UpdateModel.remembering(work, in: bench.defaults)
        let kept = UpdateSettings(defaults: bench.defaults)
        let model = UpdateModel(current: AppVersionNumber("0.3.0"), canReplace: false, settings: kept, work: work, now: { [computer] in computer.now })
        let updates = LinuxUpdates(model, settings: bench.settings, notice: { [computer] in computer.note($1); return true },
                                   sinceInput: { [computer] in computer.sinceInput }, center: center, pause: { [computer] in await computer.pause() })
        return (updates, model, kept)
    }

    /// The page, once it was told of the updates: what they tell it waits for its turn there, and so does this.
    private func page(of settings: WindowsSettings) async -> [SettingsLine] {
        let turns = await settings.turns
        await withCheckedContinuation { done in _ = turns.yield { _ in done.resume() } }
        await settings.show(welcome: false)
        return await settings.lines
    }

    @Test func aNewVersionIsToldOnceAndSettingsOpenItsPage() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let (updates, model, _) = try opened(bench, offering: "0.3.1")
        var pages: [URL] = []
        model.openPage = { pages.append($0) }
        updates.start()
        await updates.change(to: .idle)
        #expect(computer.notices.count == 1 && computer.notices.first?.contains("0.3.1") == true)
        await updates.change(to: .listening)
        await updates.change(to: .idle)
        await updates.personReturned()
        #expect(computer.notices.count == 1 && computer.looks == 1)
        let lines = await page(of: bench.settings)
        #expect(lines.contains(.button("general.updates.page", UpdateText(preferredLanguages: ["pt-BR"]).openPage, .main)))
        center.post(name: .versaillesUpdatePage, object: nil)
        try await eventually("the update page opens") { !pages.isEmpty }
        #expect(pages == [UpdateSource.page(of: try #require(AppVersionNumber("0.3.1")))])
    }

    @Test(arguments: ["0.3.0", "0.2.9", nil]) func nothingNewIsNoNotice(_ version: String?) async throws {
        let bench = try Bench()
        defer { bench.end() }
        let (updates, model, _) = try opened(bench, offering: version)
        updates.start()
        await updates.change(to: .idle)
        #expect(computer.looks == 1 && computer.notices.isEmpty && model.phase == .upToDate)
        computer.now += 60 * 60
        await updates.personReturned()
        #expect(computer.looks == 1, "once a day")
        computer.now += 24 * 60 * 60
        await updates.personReturned()
        #expect(computer.looks == 2)
    }

    @Test func withoutInternetNothingIsSaid() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let (updates, model, _) = try opened(bench, offering: "0.3.1")
        computer.fails = true
        updates.start()
        await updates.personReturned()
        #expect(computer.looks == 1 && computer.notices.isEmpty && model.phase == .idle)
    }

    @Test func theNoticeWaitsForThePersonToStopTypingAndForTheRequestToEnd() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let (updates, _, _) = try opened(bench, offering: "0.3.1")
        updates.start()
        computer.sinceInput = 1
        await updates.change(to: .idle)
        #expect(computer.looks == 1 && computer.notices.isEmpty)
        computer.sinceInput = nil
        await updates.change(to: .acting)
        await updates.personReturned()
        #expect(computer.notices.isEmpty, "a request is under way")
        await updates.change(to: .idle)
        #expect(computer.notices.count == 1)
    }

    @Test func whoJustTypedThePasswordIsToldALittleLater() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let (updates, _, _) = try opened(bench, offering: "0.3.1")
        updates.start()
        (computer.sinceInput, computer.during) = (1, [2, 3, 12])
        await updates.personReturned()
        #expect(computer.notices.isEmpty)
        try await eventually("the notice is shown") { !computer.notices.isEmpty }
        #expect(computer.notices.count == 1 && computer.during.isEmpty && computer.looks == 1)
    }

    @Test func nobodyThereIsNotToldAndHearsItOnComingBack() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let (updates, _, kept) = try opened(bench, offering: "0.3.1")
        updates.start()
        (computer.sinceInput, computer.during) = (900, Array(repeating: 900, count: 12))
        await updates.change(to: .idle)
        try await eventually("every wait runs") { computer.during.isEmpty }
        for _ in 0..<100 { await Task.yield() }
        #expect(computer.notices.isEmpty && kept.announced == nil)
        computer.sinceInput = 30
        await updates.personReturned()
        #expect(computer.notices.count == 1)
    }

    @Test func theVersionIsStillThereWhenTheAppOpensAgain() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let (first, _, _) = try opened(bench, offering: "0.3.1")
        first.start()
        await first.change(to: .idle)
        let (second, model, _) = try opened(bench, offering: "0.3.1")
        second.start()
        #expect(model.phase == .available(try #require(AppVersionNumber("0.3.1"))))
        await second.personReturned()
        #expect(computer.looks == 1 && computer.notices.count == 1, "neither asked nor told again")
        // Taken back by whoever published it.
        computer.offer = nil
        computer.now += 24 * 60 * 60
        await second.personReturned()
        let (third, last, _) = try opened(bench, offering: nil)
        third.start()
        #expect(last.phase == .idle)
    }

    @Test func offOrStillOpeningAsksNobody() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let (updates, model, kept) = try opened(bench, offering: "0.3.1")
        await updates.personReturned()
        #expect(computer.looks == 0, "the app is still opening")
        updates.start()
        center.post(name: .versaillesUpdateAutomatic, object: false)
        try await eventually("automatic updates turn off") { !model.automatic }
        await updates.change(to: .idle)
        #expect(computer.looks == 0 && !kept.automatic)
        // The button looks all the same.
        await model.look(asked: true)
        #expect(computer.looks == 1 && computer.notices.isEmpty)
    }

    @Test(arguments: ["pt-BR", "en-US"]) func theRowsAreTheOnesOfTheOtherSystems(_ language: String) async throws {
        let bench = try Bench(languages: [language]) { $0.version = "0.3.0" }
        defer { bench.end() }
        _ = try opened(bench, offering: nil)
        let lines = await page(of: bench.settings), words = UpdateText(preferredLanguages: [language])
        #expect(lines.contains(.button("general.updates.look", words.lookNow, .plain)))
        #expect(lines.contains(.toggle("general.updates.automatic", true, side: .left)))
        #expect(!SettingsLine.encode(lines).contains(words.automaticDetail), "nothing goes in by itself here")
    }
}
