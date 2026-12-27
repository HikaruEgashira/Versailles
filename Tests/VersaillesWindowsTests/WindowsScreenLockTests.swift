import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

@MainActor private final class Answers {
    var now: (Int32, Int32) = (0, 0)
}

@Suite("What the two Windows sources say about the lock", .timeLimit(.minutes(2)))
struct WindowsScreenLockTests {
    @Test(arguments: [
        (-1, -1, .unknown), (-1, 0, .unlocked), (-1, 1, .locked),
        (0, -1, .unlocked), (0, 0, .unlocked), (0, 1, .locked),
        (1, -1, .locked), (1, 0, .locked), (1, 1, .locked),
    ] as [(Int32, Int32, ScreenLockAnswer)])
    func nineCombinations(session: Int32, desktop: Int32, expected: ScreenLockAnswer) {
        #expect(WindowsScreenLock.decide(session: { session }, desktop: { desktop }).decision == expected)
    }

    /// The element does not exist: what answers is the screen, asked before anything is tried on it.
    @Test func nothingIsChangedByAccessibilityOnACoveredScreen() async {
        let reader = WindowsAccessibilityReader(checkReach: { throw ScreenOutOfReach.locked })
        let field = ElementID(rawValue: "1.2.3")
        await #expect(throws: ScreenOutOfReach.locked) { try await reader.perform("AXPress", on: field) }
        await #expect(throws: ScreenOutOfReach.locked) { try await reader.setValue("azul", on: field) }
        await #expect(throws: ScreenOutOfReach.locked) { try await reader.select(field) }
        await #expect(throws: ScreenOutOfReach.locked) { try await reader.focus(field) }
    }

    /// Report the cost on the Windows runner without making machine speed a pass condition.
    @Test func costOfCheckingBeforeInput() {
        let samples = 100
        let elapsed = ContinuousClock().measure {
            for _ in 0..<samples { try? WindowsInputDriver.refuseIfOutOfReach() }
        }
        print("Windows input check (ms, mean of \(samples)): \(elapsed / .milliseconds(1) / Double(samples))")
        let screen = ContinuousClock().measure {
            for _ in 0..<samples { _ = ScreenOutOfReach.now() }
        }
        print("Windows screen check before a model request (ms, mean of \(samples)): \(screen / .milliseconds(1) / Double(samples))")
    }

    /// Other tests count in the same process, so only the growth is asked about.
    @Test func eachSourceThatCannotAnswerIsCounted() {
        let before = WindowsScreenLock.decide(session: { 0 }, desktop: { 0 })
        let after = WindowsScreenLock.decide(session: { -1 }, desktop: { -1 })
        #expect(after.sessionFailures > before.sessionFailures && after.desktopFailures > before.desktopFailures)
    }

    @Test func bothSourcesRefusingStopsAndSaysWhy() {
        let lock = WindowsScreenLock.decide(session: { -1 }, desktop: { -1 })
        #expect(ScreenOutOfReach.now(lock: lock, frontProgram: nil, frontClass: nil, desktop: "") == .unknownScreen)
    }

    /// The permission window has a desktop of its own, which this process may not open.
    @Test func thePermissionWindowIsAskingForPermissionNotALockedScreen() {
        let lock = WindowsScreenLock.decide(session: { 0 }, desktop: { -1 })
        let reason = ScreenOutOfReach.now(lock: lock, frontProgram: nil, frontClass: nil, desktop: nil)
        #expect(reason == .systemWindow)
        #expect(reason?.message(preferredLanguages: ["pt-BR"]).contains("pedindo a sua permissão") == true)
    }

    /// An absence goes only with the unlock, which never comes for a permission window, a desktop of its own that can be
    /// read (a screen saver, a program that asks for a password apart) or a source that failed once.
    @Test(arguments: [(0, -1), (-1, -1), (0, 1), (-1, 1)] as [(Int32, Int32)])
    @MainActor func aQuestionOfWindowsLeavesThePersonPresent(session: Int32, desktop: Int32) {
        let windows = Answers()
        let presence = SessionPresence(observe: { _ in {} }, read: {
            .windows(session: windows.now.0, desktop: windows.now.1, onScreen: true)
        })
        presence.start { _ in }
        windows.now = (session, desktop)
        #expect(presence.confirmPresent())
        windows.now = (0, 0)
        #expect(presence.confirmPresent(), "the next request works")
        windows.now = (1, -1)
        #expect(!presence.confirmPresent())
        presence.stop()
    }

    @Test(arguments: ["consent", "CredentialUIBroker", "LogonUI", "LockApp"])
    func eachPasswordOrConsentProgramKeepsTheScreenOutOfReach(program: String) {
        let lock = WindowsScreenLock.decide(session: { 0 }, desktop: { 0 })
        #expect(ScreenOutOfReach.now(lock: lock, frontProgram: program, frontClass: nil, desktop: "Default") == .systemWindow)
    }

    /// Asked with the window of a test, the answer is this program: Windows gives a thread and a process for a window.
    @Test func theProgramOfAWindowIsItsProcess() throws {
        let window = try #require(wideString("STATIC").withUnsafeBufferPointer { name in
            CreateWindowExW(0, name.baseAddress, nil, DWORD(WS_POPUP), 0, 0, 1, 1, nil, nil, GetModuleHandleW(nil), nil)
        })
        defer { _ = DestroyWindow(window) }
        let mine = try #require(processExecutableName(pid: Int32(bitPattern: GetCurrentProcessId())))
        #expect(ScreenOutOfReach.program(of: window) == mine)
    }
}
