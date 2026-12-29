import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

@Suite("Closing a window and quitting a program on Windows")
struct WindowsCloseAndQuitTests {
    @Test("closeAllWindows asks every window even if one fails")
    func asksEveryWindow() {
        var asked: [Int] = []
        let ok = WindowsApplicationController.closeAllWindows([1, 2, 3]) { id in
            asked.append(id)
            return id != 2
        }
        #expect(asked == [1, 2, 3])
        #expect(!ok)
        #expect(!WindowsApplicationController.closeAllWindows([Int]()) { _ in true })
        var all: [Int] = []
        #expect(WindowsApplicationController.closeAllWindows([10, 20]) { all.append($0); return true })
        #expect(all == [10, 20])
    }

    @Test("Desktop and taskbar classes are never closed")
    func shellClassesProtected() {
        for name in ["Progman", "WorkerW", "Shell_TrayWnd", "Shell_SecondaryTrayWnd"] {
            #expect(WindowsApplicationController.shellWindowClasses.contains(name))
        }
    }

    @Test("Two main windows both receive SC_CLOSE, and a window that asks to save stays open",
          .enabled(if: TouchedWindow.hasScreen, "No interactive desktop on this machine"))
    func twoRealWindowsAndSavePrompt() async throws {
        final class CloseBox: @unchecked Sendable {
            private static let table = NSLock()
            nonisolated(unsafe) private static var byHandle: [Int: CloseBox] = [:]
            private let lock = NSLock()
            private let keepOpen: Bool
            private var scCloseCount = 0
            private(set) var window: HWND!
            private let className = "VersaillesCloseTest-\(UUID().uuidString)"

            init(keepOpen: Bool) {
                self.keepOpen = keepOpen
                let ready = DispatchSemaphore(value: 0)
                Thread.detachNewThread { [self] in
                    wideString(className).withUnsafeBufferPointer { name in
                        var kind = WNDCLASSW()
                        kind.lpszClassName = name.baseAddress
                        kind.hInstance = GetModuleHandleW(nil)
                        kind.lpfnWndProc = { window, message, wide, long in
                            if let window, let box = CloseBox.table.withLock({ CloseBox.byHandle[handleValue(window)] }) {
                                if message == UINT(WM_SYSCOMMAND), (wide & 0xFFF0) == WPARAM(SC_CLOSE) {
                                    box.lock.withLock { box.scCloseCount += 1 }
                                    if box.keepOpen { return 0 }
                                }
                            }
                            if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
                            return DefWindowProcW(window, message, wide, long)
                        }
                        RegisterClassW(&kind)
                        window = CreateWindowExW(0, name.baseAddress, wideString("Versailles close test"),
                                                 DWORD(WS_OVERLAPPEDWINDOW) | DWORD(WS_VISIBLE), 120, 120, 320, 240,
                                                 nil, nil, GetModuleHandleW(nil), nil)
                        if let window { CloseBox.table.withLock { CloseBox.byHandle[handleValue(window)] = self } }
                    }
                    ready.signal()
                    var message = MSG()
                    while GetMessageW(&message, nil, 0, 0) {
                        TranslateMessage(&message)
                        DispatchMessageW(&message)
                    }
                }
                ready.wait()
            }

            var receivedClose: Int { lock.withLock { scCloseCount } }

            func destroy() {
                if let window {
                    CloseBox.table.withLock { CloseBox.byHandle[handleValue(window)] = nil }
                    PostMessageW(window, UINT(WM_CLOSE), 0, 0)
                }
                _ = wideString(className).withUnsafeBufferPointer { UnregisterClassW($0.baseAddress, GetModuleHandleW(nil)) }
            }
        }

        let first = CloseBox(keepOpen: false)
        let unsaved = CloseBox(keepOpen: true)
        defer { unsaved.destroy() }
        let app = processAppRef(pid: Int32(bitPattern: GetCurrentProcessId()))
        let own = WindowsApplicationController.allWindows(of: app).filter {
            handleValue($0.handle) == handleValue(first.window) || handleValue($0.handle) == handleValue(unsaved.window)
        }
        #expect(own.count == 2)
        #expect(WindowsApplicationController.closeAllWindows(own, close: { WindowsApplicationController.closeWindow($0.handle) }))

        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline, (first.receivedClose == 0 || unsaved.receivedClose == 0 || IsWindow(first.window)) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(first.receivedClose == 1)
        #expect(unsaved.receivedClose == 1)
        #expect(!IsWindow(first.window), "normal window must close")
        #expect(IsWindow(unsaved.window), "window that keeps itself open for a save prompt must not be killed")
    }
}
