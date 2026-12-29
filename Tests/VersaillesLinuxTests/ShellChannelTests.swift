import CLinux
import Foundation
import Glibc
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("What the extension tells the app")
struct ShellMessageTests {
    /// Of one thousandth of a second after the clock began, and good for one more.
    private func message(_ kind: String, _ details: String = "{}", id: Int = 1, until: Int? = 2000, about: Int? = nil, version: Int = 1) -> Data {
        let until = until.map { #","until":\#($0)"# } ?? "", about = about.map { #","about":\#($0)"# } ?? ""
        return Data(#"{"version":\#(version),"id":\#(id),"at":1000\#(until)\#(about),"kind":"\#(kind)","details":\#(details)}"#.utf8)
    }

    private let then: UInt64 = 1_000_000

    private func event(_ kind: String, _ details: String = "{}", until: Int? = 2000, now: UInt64? = nil) -> ShellMessage.Event? {
        var inbox = ShellInbox()
        return inbox.take(message(kind, details, until: until), now: now ?? then)?.event
    }

    @Test("Each kind says what it is")
    func kinds() {
        #expect(event("gesture", #"{"phase":"pressed"}"#) == .gesture(.pressed))
        #expect(event("presence", #"{"here":true}"#) == .presence(nil))
        #expect(event("presence", #"{"here":false,"why":"locked"}"#) == .presence(.locked))
        #expect(event("window", #"{"change":"closed","id":7}"#) == .window(.closed, id: 7, window: nil))
        #expect(event("focus", #"{"id":7,"takesText":true}"#) == .focus(window: 7, takesText: true))
        #expect(event("focus", #"{"id":null,"takesText":false}"#) == .focus(window: nil, takesText: false))
        #expect(event("click", #"{"x":10,"y":20.5}"#) == .input(.click, at: Point(x: 10, y: 20.5)))
        #expect(event("move", #"{"x":10,"y":20.5}"#) == .input(.move, at: Point(x: 10, y: 20.5)))
        #expect(event("takenBack") == .takenBack)
        #expect(event("field", #"{"state":"blank"}"#) == .field(.blank))
        #expect(event("field", #"{"state":"abre"}"#) == nil, "never what is written")
        #expect(event("denied", #"{"id":"a"}"#) == .action(.confirmationResolved(requestID: "a", approved: false)))
        #expect(event("text", #"{"text":"abra a Calculadora"}"#) == .action(.invocationTextSubmitted("abra a Calculadora")))
    }

    @Test("What was typed comes with the question that was on the screen, and for how long")
    func typedToTheQuestion() {
        let question = UUID()
        #expect(event("text", #"{"text":"sim","question":"\#(question.uuidString)","drawnFor":1200}"#)
            == .action(.invocationTextSubmitted("sim", answering: .init(id: question, drawnFor: 1200))))
    }

    @Test("The programs tagged in what was typed come with it, and it reads as a person says it")
    func tagged() {
        let notes = MentionedApplication(bundleID: "org.example.Notas", displayName: "Notas")
        #expect(event("text", #"{"text":"abre \ufffc agora","apps":[{"id":"org.example.Notas","name":"Notas"}]}"#)
            == .action(.invocationTextSubmitted("abre @Notas agora", mentioning: [notes])))
        #expect(event("mention", #"{"turn":3,"text":"abre @no","caret":8}"#) == .mention(turn: 3, text: "abre @no", caret: 8))
        #expect(event("mention", #"{"turn":3,"text":"abre @no"}"#) == nil)
    }

    @Test("A window that opened comes with all the shell knows of it")
    func window() throws {
        let opened = event("window", """
            {"change":"opened","id":7,"window":{"id":7,"pid":42,"title":"Notas","kind":0,"app":null,"wmClass":null,"frame":[0,0,300,200],
            "surface":[0,0,300,200],"focused":true,"x11":false,"shown":true}}
            """.replacingOccurrences(of: "\n", with: ""))
        guard case let .window(.opened, 7, window?) = opened else { Issue.record("Not a window that opened"); return }
        #expect(window.pid == 42 && window.title == "Notas" && window.focused)
    }

    @Test("What is of another version, or cannot be read, does nothing")
    func unreadable() {
        var inbox = ShellInbox()
        #expect(inbox.take(message("stop", version: 2), now: then) == nil)
        #expect(inbox.take(message("somethingNew"), now: then) == nil)
        #expect(inbox.take(message("text"), now: then) == nil)
        #expect(inbox.take(Data("no".utf8), now: then) == nil)
        #expect(inbox.take(message("stop"), now: then)?.event == .action(.stopRequested))
    }

    @Test("What starts or approves something says until when, and is worth nothing before nor after", arguments: [
        ("approved", #"{"id":"a"}"#), ("shortcut", "{}"), ("voice", "{}"), ("text", #"{"text":"sim"}"#), ("gesture", #"{"phase":"pressed"}"#),
        ("focus", #"{"id":7,"takesText":true}"#), ("window", #"{"change":"closed","id":7}"#),
    ])
    func growsOld(kind: String, details: String) {
        #expect(event(kind, details) != nil)
        #expect(event(kind, details, now: 1_999_999) != nil)
        #expect(event(kind, details, now: 2_000_000) == nil)
        #expect(event(kind, details, now: then - 1) == nil)
        #expect(event(kind, details, until: nil) == nil)
        #expect(event(kind, details, until: 1000) == nil)
    }

    @Test("What stops or refuses something always counts, whatever it says", arguments: [
        ("denied", #"{"id":"a"}"#), ("stop", "{}"), ("quiet", "{}"), ("cancelled", "{}"), ("quit", "{}"), ("takenBack", "{}"), ("escape", "{}"),
        ("presence", #"{"here":false,"why":"locked"}"#),
    ])
    func neverOld(kind: String, details: String) {
        #expect(event(kind, details, now: .max) != nil)
        #expect(event(kind, details, until: nil, now: .max) != nil)
    }

    @Test("Nothing is heard twice")
    func once() {
        var inbox = ShellInbox()
        #expect(inbox.take(message("shortcut", id: 5), now: then) != nil)
        #expect(inbox.take(message("shortcut", id: 5), now: then) == nil)
        #expect(inbox.take(message("shortcut", id: 4), now: then) == nil)
        #expect(inbox.take(message("shortcut", id: 6), now: then) != nil)
    }

    @Test("The keys come up only for the press that was heard")
    func gesture() {
        var inbox = ShellInbox()
        func phase(_ phase: String, id: Int, about: Int? = nil, now: UInt64? = nil) -> ShellMessage.Event? {
            inbox.take(message("gesture", #"{"phase":"\#(phase)"}"#, id: id, about: about), now: now ?? then)?.event
        }
        // Too late to open the microphone: its release is no tap either.
        #expect(phase("pressed", id: 1, now: 3_000_000) == nil)
        #expect(phase("released", id: 2, about: 1) == nil)
        #expect(phase("pressed", id: 3) == .gesture(.pressed))
        #expect(phase("repeated", id: 4, about: 3) == .gesture(.repeated))
        #expect(phase("released", id: 5, about: 1) == nil)
        #expect(phase("cancelled", id: 6, about: 3) == .gesture(.cancelled))
        #expect(phase("released", id: 7, about: 3) == nil)
    }
}

@Suite("The private way to the extension", .timeLimit(.minutes(1)))
struct ShellChannelTests {
    @Test("What is asked and what is answered pass by it")
    func calls() async throws {
        let extensionOfGnome = FakeShell { $0 == "Copies" ? "3" : $0 == "Copied" ? nil : "null" }
        let shell = GnomeShell(bus: extensionOfGnome.way)
        #expect(shell.copies() == 3)
        #expect(shell.copiedText() == nil)
        try await shell.call("Move", ["x": 1])
        #expect(extensionOfGnome.everythingAsked.map(\.method) == ["Copies", "Copied", "Move"])
        #expect(extensionOfGnome.everythingAsked.last?.arguments == #"{"x":1}"#)
    }

    @Test("The picture comes whole, and a refusal does not leave the app waiting")
    func picture() async throws {
        let drawn = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        #expect(try await GnomeShell(bus: FakeShell(picture: drawn).way).picture(cursor: false) == drawn)
        await #expect(throws: VersaillesError.self) { try await GnomeShell(bus: FakeShell().way).picture(cursor: false) }
        // Part of it, and then a failure.
        let broken = FakeShell(picture: drawn.prefix(1000)) { $0 == "Picture" ? nil : "null" }
        await #expect(throws: VersaillesError.self) { try await GnomeShell(bus: broken.way).picture(cursor: false) }
    }

    @Test("Only one screen is asked for, already small; an older extension does not know how, and one that refuses is not an older one")
    func pictureOfAScreen() async throws {
        let area = Rect(x: 1600, y: 0, width: 1920, height: 1080), drawn = Data([1, 2, 3])
        let extensionOfGnome = FakeShell(picture: drawn)
        #expect(try await GnomeShell(bus: extensionOfGnome.way).picture(of: area, scale: 0.5, cursor: false)?.value == drawn)
        #expect(extensionOfGnome.everythingAsked == [.init(method: "PictureOf", arguments: "1600 0 1920 1080 0.5")])
        #expect(try await GnomeShell(bus: FakeShell(picture: drawn, isOld: true).way).picture(of: area, scale: 0.5, cursor: false) == nil)
        await #expect(throws: VersaillesError.self) { try await GnomeShell(bus: FakeShell().way).picture(of: area, scale: 0.5, cursor: false) }
    }

    @Test("The picture of a screen is there to check against before it is written down")
    func paintedBeforeWritten() async throws {
        let drawn = Data([1, 2, 3]), whenToWrite = DispatchSemaphore(value: 0)
        let extensionOfGnome = FakeShell(picture: drawn, whenToWrite: whenToWrite)
        let picture = try #require(try await GnomeShell(bus: extensionOfGnome.way).picture(of: Rect(x: 0, y: 0, width: 800, height: 600), scale: 0.5, cursor: false))
        whenToWrite.signal()
        #expect(await picture.value == drawn)
    }

    @Test("A socket of another program is not taken for the extension")
    func impostor() {
        var ends: [Int32] = [-1, -1]
        socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &ends)
        defer { close(ends[0]) }
        #expect(ShellChannel.connect(ends[1], to: getppid()) == nil)
    }

    @Test("An extension that came in another package waits for the next login", arguments: [
        ("0.3.0", "0.3.1", true), ("0.3.1", "0.3.0", true), (nil, "0.3.0", true),
        // The same package, a copy no package brought, and a program that is not installed.
        ("0.3.0", "0.3.0", false), ("", "0.3.0", false), ("0.3.0", nil, false), (nil, nil, false),
    ] as [(String?, String?, Bool)])
    func login(loaded: String?, installed: String?, waits: Bool) {
        #expect(ShellChannel.isOfAnotherPackage(loaded, installed: installed) == waits)
    }

    @Test("When the extension goes away the app hears it")
    func closed() async {
        let extensionOfGnome = FakeShell()
        await withCheckedContinuation { gone in
            // Once, or this would end the test.
            extensionOfGnome.way.onClose { gone.resume() }
            extensionOfGnome.close()
        }
        // Too late to be told of it.
        await withCheckedContinuation { gone in extensionOfGnome.way.onClose { gone.resume() } }
    }

    @Test("What the extension tells while the app starts is not lost, and of the lock only how it is now counts")
    func early() async throws {
        let extensionOfGnome = FakeShell(answer: Self.withWindows), host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: extensionOfGnome.way))
        extensionOfGnome.tell("shortcut", lasts: .milliseconds(1))
        extensionOfGnome.tell("settings")
        extensionOfGnome.tell("presence", #"{"here":true}"#)
        extensionOfGnome.tell("presence", #"{"here":false,"why":"locked"}"#)
        // Its answer comes after what was told before it. The shortcut grows old meanwhile.
        try await GnomeShell(bus: extensionOfGnome.way).call("Theme")
        try await Task.sleep(for: .milliseconds(5))
        let (actions, heard) = AsyncStream<WindowsUIAction>.makeStream()
        host.onAction = { heard.yield($0) }
        host.tellPresence()
        heard.finish()
        #expect(await actions.reduce(into: []) { $0.append($1) } == [.openSettings, .personLeft, .personLeft, .personLeft])
        host.stop()
    }

    @Test("Before the extension says anything, the app asks it whether the person is there")
    func asks() async {
        for (isThere, action) in [(true, WindowsUIAction.personReturned), (false, .personLeft)] {
            let extensionOfGnome = FakeShell { isThere ? Self.withWindows($0) : nil }
            let host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: extensionOfGnome.way))
            let (actions, heard) = AsyncStream<WindowsUIAction>.makeStream()
            host.onAction = { heard.yield($0) }
            host.tellPresence()
            heard.finish()
            #expect(await actions.reduce(into: []) { $0.append($1) } == [action])
            host.stop()
        }
    }

    @Sendable private static func withWindows(_ method: String) -> String? {
        method == "Windows" ? #"{"windows":[],"screens":[],"pointer":[0,0],"overview":false,"asking":false}"# : "null"
    }

    @Test("Settings closed with a line of ours unread is only the end of what it says")
    func closedUnread() {
        var ends: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &ends) == 0)
        defer { Glibc.close(ends[0]) }
        #expect(Glibc.write(ends[0], "a", 1) == 1 && Glibc.write(ends[1], "b", 1) == 1)
        Glibc.close(ends[1])
        _ = LinuxSettingsWindow.data(from: ends[0])
        #expect(LinuxSettingsWindow.data(from: ends[0]).isEmpty)
    }

    @Test("What was written before a question reaches the app as words of no question")
    func textBeforeTheQuestion() async {
        let extensionOfGnome = FakeShell(), host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: extensionOfGnome.way))
        let (actions, heard) = AsyncStream<WindowsUIAction>.makeStream()
        host.onAction = { heard.yield($0) }
        var next = actions.makeAsyncIterator()
        let before = DispatchTime.now().uptimeNanoseconds / 1000
        host.overlayConfirm(requestID: "a", summary: "Enviar?", risk: "high", timeoutSeconds: 20)
        await extensionOfGnome.wasAsked("Ask")
        extensionOfGnome.send(#"{"version":1,"id":1,"at":\#(before),"until":\#(before + 60_000_000),"kind":"text","details":{"text":"sim"}}"#)
        // Whatever its time says: the session takes no yes from words that name no question.
        #expect(await next.next() == .invocationTextSubmitted("sim"))
        host.stop()
    }

    @Test("After the lock the app shows itself again, and a hold of the keys arrives with its time")
    func host() async throws {
        let extensionOfGnome = FakeShell(), host = LinuxUIHost(languages: ["pt-BR"], shell: GnomeShell(bus: extensionOfGnome.way))
        let (actions, heard) = AsyncStream<WindowsUIAction>.makeStream()
        host.onAction = { heard.yield($0) }
        var next = actions.makeAsyncIterator()
        await extensionOfGnome.wasAsked("Attach")
        extensionOfGnome.tell("presence", #"{"here":false,"why":"locked"}"#)
        #expect(await next.next() == .personLeft)
        extensionOfGnome.tell("presence", #"{"here":true}"#)
        #expect(await next.next() == .personReturned)
        await extensionOfGnome.wasAsked("Attach")
        let press = extensionOfGnome.tell("gesture", #"{"phase":"pressed"}"#, lasts: .seconds(60))
        guard case let .shortcut(.pressed, at) = await next.next() else { Issue.record("The press did not arrive"); return }
        #expect(at <= DispatchTime.now().uptimeNanoseconds)
        extensionOfGnome.tell("gesture", #"{"phase":"repeated"}"#, about: press)
        extensionOfGnome.tell("gesture", #"{"phase":"released"}"#, about: press)
        guard case .shortcut(.released, _) = await next.next() else { Issue.record("The release did not arrive"); return }
        host.stop()
    }

    /// The other end, with the `channel.js` of the extension itself: `scripts/tests/linux-channel.js`.
    @Test("Every program the extension starts is answered",
          .enabled(if: ["/usr/bin/gjs", "/usr/lib/x86_64-linux-gnu/girepository-1.0/GnomeDesktop-4.0.typelib"].allSatisfy(FileManager.default.fileExists)))
    func everyProgramIsAnswered() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let program = Process(), output = Pipe()
        // With a limit, for every program it starts too: one that dies half way would hold the output, and the suite, open.
        program.executableURL = URL(fileURLWithPath: "/usr/bin/timeout")
        program.arguments = ["-k", "5", "60", "/usr/bin/gjs", "-m", root.appendingPathComponent("scripts/tests/linux-channel.js").path]
        (program.standardOutput, program.standardError) = (output, output)
        try program.run()
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        program.waitUntilExit()
        #expect(program.terminationStatus == 0, "\(said.suffix(600))")
    }

    @Test("The time of a question counts from when it is asked, also when the loop of the bus never got to it")
    func timeWithNoLoop() async {
        let waiting = SessionBus.Waiting("Call", timeout: .milliseconds(50))
        await #expect(throws: VersaillesError.system(operation: "Call", code: 24)) { try await withCheckedThrowingContinuation { _ = waiting.begin($0) } }
        #expect(waiting.isOver)
        await #expect(throws: CancellationError.self, "asked after it was over") { try await withCheckedThrowingContinuation { _ = waiting.begin($0) } }
    }

    @Test("Who gives up on a question does not wait for its answer")
    func cancelled() async throws {
        // A picture is written down away from the loop, which the other tests need.
        let never = DispatchSemaphore(value: 0), shell = FakeShell(picture: Data(), whenToWrite: never), file = Pipe()
        let asking = Task {
            try await shell.way.call(GnomeShell.name, GnomeShell.path, GnomeShell.name, "Picture", [.handle(0), .flag(false)],
                                     files: [file.fileHandleForWriting.fileDescriptor], timeout: .seconds(20))
        }
        await shell.wasAsked("Picture")
        let began = ContinuousClock.now
        asking.cancel()
        await #expect(throws: CancellationError.self) { try await asking.value }
        // Waiting for the answer, it would end only with the time of the call, 20 s. A busy computer took 2.4 s to give up.
        #expect(began.duration(to: .now) < .seconds(15))
        never.signal()
        shell.close()
    }

    @Test("Of the questions that come together only the first wakes the loop")
    func gathered() {
        var gathered = SessionBus.Gathered<Int>()
        #expect([1, 2, 3].map { gathered.add($0) } == [true, false, false])
        #expect(gathered.take() == [1, 2, 3])
        #expect(gathered.add(4) && gathered.take() == [4] && gathered.take().isEmpty)
    }
}
