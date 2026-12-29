import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesLinux

@Suite("Closing a window and quitting a program on Linux")
struct LinuxCloseAndQuitTests {
    private func windowJSON(_ id: Int, pid: Int32, kind: Int = 0, app: String? = "org.example.Editor.desktop", focused: Bool = false) -> String {
        let appField = app.map { "\"\($0)\"" } ?? "null"
        return #"{"id":\#(id),"pid":\#(pid),"title":"doc","kind":\#(kind),"app":\#(appField),"wmClass":null,"frame":[0,0,800,600],"focused":\#(focused),"x11":false,"shown":true}"#
    }

    private func shell(windows: [String], asking: Bool = false, closes: Bool = true) -> FakeShell {
        let list = windows.joined(separator: ",")
        return FakeShell { method in
            switch method {
            case "Windows": #"{"windows":[\#(list)],"screens":[],"pointer":[0,0],"overview":false,"asking":\#(asking)}"#
            case "Close": closes ? "null" : nil
            default: "null"
            }
        }
    }

    private func closed(_ gnome: FakeShell) -> [String] {
        gnome.everythingAsked.filter { $0.method == "Close" }.map(\.arguments)
    }

    @Test("Quitting asks every normal window of the program to close, across sibling processes, leaving dialogs and menus untouched")
    func quitClosesAllMainWindows() async throws {
        let editor = AppRef(bundleID: "org.example.Editor", name: "Editor", pid: 100)
        let gnome = shell(windows: [
            windowJSON(1, pid: 100, kind: 0, focused: true),
            windowJSON(2, pid: 100, kind: 0),
            windowJSON(3, pid: 101, kind: 0), // same desktop file, sibling process
            windowJSON(4, pid: 100, kind: 4), // modal dialog (e.g. Save? question)
            windowJSON(5, pid: 100, kind: 6), // menu
            windowJSON(6, pid: 200, kind: 0, app: "org.example.Other.desktop"),
        ])
        let controller = LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way))
        try await controller.perform(.quitApp, in: editor)
        #expect(closed(gnome) == [#"{"id":1}"#, #"{"id":2}"#, #"{"id":3}"#])
    }

    @Test("Sibling matching ignores the .desktop suffix on both sides")
    func quitMatchesWithDesktopSuffix() async throws {
        let editor = AppRef(bundleID: "org.example.Editor.desktop", name: "Editor", pid: 100)
        let gnome = shell(windows: [
            windowJSON(1, pid: 100, kind: 0, app: "org.example.Editor.desktop", focused: true),
            windowJSON(2, pid: 101, kind: 0, app: "org.example.Editor"),
            windowJSON(3, pid: 200, kind: 0, app: "org.example.Other.desktop"),
        ])
        let controller = LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way))
        try await controller.perform(.quitApp, in: editor)
        #expect(closed(gnome) == [#"{"id":1}"#, #"{"id":2}"#])
    }

    @Test("Closing the window closes only the window in use and leaves the second window open")
    func closeWindowClosesOnlyOne() async throws {
        let editor = AppRef(bundleID: "org.example.Editor", name: "Editor", pid: 100)
        let gnome = shell(windows: [
            windowJSON(10, pid: 100, kind: 0, focused: false),
            windowJSON(11, pid: 100, kind: 0, focused: true),
        ])
        let controller = LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way))
        try await controller.perform(.closeWindow, in: editor)
        #expect(closed(gnome) == [#"{"id":11}"#])
    }

    @Test("Files never quits: quit-app closes only its window in use")
    func filesOnlyClosesOneWindow() async throws {
        let files = AppRef(bundleID: "org.gnome.Nautilus", name: "Files", pid: 300)
        let gnome = shell(windows: [
            windowJSON(20, pid: 300, kind: 0, app: "org.gnome.Nautilus.desktop", focused: false),
            windowJSON(21, pid: 300, kind: 0, app: "org.gnome.Nautilus.desktop", focused: true),
        ])
        let controller = LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way))
        try await controller.perform(.quitApp, in: files)
        #expect(closed(gnome) == [#"{"id":21}"#])
    }

    @Test("Command-Q from the model asks every main window of the front program to close instead of pressing Alt+F4")
    func driverInterceptsCommandQ() async throws {
        let gnome = shell(windows: [
            windowJSON(30, pid: 400, kind: 0, focused: true),
            windowJSON(31, pid: 400, kind: 0, focused: false),
            windowJSON(32, pid: 500, kind: 0, app: "org.example.Other.desktop"),
        ])
        let driver = LinuxInputDriver(shell: GnomeShell(bus: gnome.way))
        try await driver.execute(.press(try KeyCombo(key: "q", modifiers: [.command])))
        #expect(closed(gnome) == [#"{"id":30}"#, #"{"id":31}"#])
        #expect(gnome.everythingAsked.filter { $0.method == "Keys" }.isEmpty)
    }

    @Test("A system question blocks closing and quitting")
    func blockedDuringSystemQuestion() async {
        let editor = AppRef(bundleID: "org.example.Editor", name: "Editor", pid: 100)
        let gnome = shell(windows: [windowJSON(1, pid: 100, kind: 0, focused: true)], asking: true)
        let controller = LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way))
        await #expect(throws: ScreenOutOfReach.self) {
            try await controller.perform(.quitApp, in: editor)
        }
        await #expect(throws: ScreenOutOfReach.self) {
            try await controller.perform(.closeWindow, in: editor)
        }
        #expect(closed(gnome).isEmpty)
    }

    @Test("A program with no windows throws an error instead of touching another app")
    func noWindow() async {
        let editor = AppRef(bundleID: "org.example.Editor", name: "Editor", pid: 100)
        let gnome = shell(windows: [windowJSON(6, pid: 200, kind: 0, app: "org.example.Other.desktop")])
        let controller = LinuxApplicationController(entries: .shared, shell: GnomeShell(bus: gnome.way))
        await #expect(throws: VersaillesError.self) {
            try await controller.perform(.quitApp, in: editor)
        }
        #expect(closed(gnome).isEmpty)
    }
}
