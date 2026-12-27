import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

@Suite("WindowsInputDriver.virtualKey")
struct WindowsVirtualKeyTests {
    @Test("letters map to VK_A...VK_Z")
    func letters() throws {
        #expect(try WindowsInputDriver.virtualKey(for: "a").0 == 0x41)
        #expect(try WindowsInputDriver.virtualKey(for: "z").0 == 0x5A)
        #expect(try WindowsInputDriver.virtualKey(for: "Z").0 == 0x5A)
    }

    @Test("digits map to VK_0...VK_9")
    func digits() throws {
        #expect(try WindowsInputDriver.virtualKey(for: "0").0 == 0x30)
        #expect(try WindowsInputDriver.virtualKey(for: "9").0 == 0x39)
    }

    @Test("function keys map to VK_F1...VK_F24")
    func functionKeys() throws {
        #expect(try WindowsInputDriver.virtualKey(for: "f1").0 == 0x70)
        #expect(try WindowsInputDriver.virtualKey(for: "f12").0 == 0x7B)
        #expect(try WindowsInputDriver.virtualKey(for: "f24").0 == 0x87)
    }

    @Test("named and navigation keys resolve with correct extended flags")
    func namedKeys() throws {
        #expect(try WindowsInputDriver.virtualKey(for: "return") == (0x0D, false))
        #expect(try WindowsInputDriver.virtualKey(for: "escape") == (0x1B, false))
        #expect(try WindowsInputDriver.virtualKey(for: "up") == (0x26, true))
        #expect(try WindowsInputDriver.virtualKey(for: "forward-delete") == (0x2E, true))
    }

    @Test("unknown keys throw invalidInput")
    func unknownKeys() {
        for key in ["f25", "unknown-key", "f0", ""] {
            do {
                _ = try WindowsInputDriver.virtualKey(for: key)
                Issue.record("expected invalidInput for '\(key)'")
            } catch let error as VersaillesError {
                guard case .invalidInput = error else {
                    Issue.record("expected invalidInput, got \(error)")
                    continue
                }
            } catch {
                Issue.record("expected VersaillesError, got \(error)")
            }
        }
    }

    @Test("punctuation is the key of this keyboard, with the shift it needs")
    func punctuationOfThisKeyboard() {
        let plain = WindowsInputDriver.decodePunctuation(0xBF, fallback: 0xBA)
        #expect(plain.key == 0xBF && !plain.shift)
        let shifted = WindowsInputDriver.decodePunctuation(0x100 | 0xBF, fallback: 0xBA)
        #expect(shifted.key == 0xBF && shifted.shift, "a sign that sits shifted on its key must be pressed with Shift")
        let unknown = WindowsInputDriver.decodePunctuation(-1, fallback: 0xBA)
        #expect(unknown.key == 0xBA && !unknown.shift)
        let stroke = try? WindowsInputDriver.keyStroke(for: "slash")
        #expect(stroke != nil)
        if let stroke { #expect(stroke.key == WindowsInputDriver.punctuation("/", fallback: 0xBF).0) }
    }

    /// A program of the system may come to the front between the screen's reading and this one.
    @Test(arguments: ["consent", "CredentialUIBroker", "LogonUI", "LockApp"])
    func aSystemProgramThatCameToTheFrontIsTheScreenRefusal(program: String) {
        #expect(throws: ScreenOutOfReach.systemWindow) {
            try WindowsInputDriver.refuseFront(program: program, frontElevated: false, selfElevated: false)
        }
    }

    @Test func anAdministratorWindowKeepsItsOwnWords() {
        #expect(throws: VersaillesError.invalidInput(InputFailureText.administratorWindow())) {
            try WindowsInputDriver.refuseFront(program: "taskmgr", frontElevated: true, selfElevated: false)
        }
    }

    @Test("an administrator window is refused, one our own height is not")
    func reach() {
        #expect(WindowsInputDriver.reachRefusal(frontElevated: true, selfElevated: false) != nil)
        #expect(WindowsInputDriver.reachRefusal(frontElevated: true, selfElevated: true) == nil)
        #expect(WindowsInputDriver.reachRefusal(frontElevated: false, selfElevated: false) == nil)
        #expect(WindowsInputDriver.reachRefusal(frontElevated: true, selfElevated: false,
                                                preferredLanguages: ["en-US"]) == InputFailureText.administratorWindow(preferredLanguages: ["en-US"]))
    }

    /// The process of Windows itself: it says that it is above, or to an ordinary account it says nothing.
    @Test("a program that does not answer counts as one of an administrator")
    func reachOfWhatDoesNotAnswer() {
        #expect(WindowsInputDriver.isElevated(4))
        #expect(!WindowsInputDriver.isElevated(0) && !WindowsInputDriver.isElevated(Int32.max - 3))
    }

    @Test("agentTag is non-zero so injected input is identifiable")
    func agentTag() {
        #expect(WindowsInputDriver().agentTag != 0)
    }
}

/// Windows answers yes to a text that the field then drops, whole or in part.
@Suite("An editor that keeps none or part of a text")
@MainActor struct WindowsEditorKeepsTests {
    private static let long = String(repeating: "a", count: 2_700)

    private func field(_ style: Int32 = 0, class name: String = "EDIT") throws -> HWND {
        let made = name.withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, DWORD(bitPattern: style), 0, 0, 120, 40, nil, nil, GetModuleHandleW(nil), nil)
        }
        return try #require(made)
    }

    /// The reason of the refusal, or nil when the text counted as written.
    private func reason(writing text: String, into window: HWND) -> String? {
        do {
            #expect(try WindowsInputDriver.insert(text, into: window))
            return nil
        } catch let VersaillesError.invalidInput(reason) {
            return reason
        } catch {
            Issue.record("unexpected \(error)")
            return nil
        }
    }

    private func length(_ window: HWND) -> Int { Int(SendMessageW(window, UINT(WM_GETTEXTLENGTH), 0, 0)) }

    @Test func aFieldThatDoesNotScrollAndOneThatDoes() throws {
        let full = try field(ES_MULTILINE), line = try field(), rolls = try field(ES_MULTILINE | ES_AUTOVSCROLL),
            slides = try field(ES_AUTOHSCROLL)
        defer { for window in [full, line, rolls, slides] { DestroyWindow(window) } }
        #expect(reason(writing: Self.long, into: full) == InputFailureText.fieldRefusedText())
        #expect(length(full) == 0)
        #expect(reason(writing: Self.long, into: line) == InputFailureText.fieldTookPartOfText())
        #expect(length(line) > 0 && length(line) < 2_700, "what went in stays")
        #expect(reason(writing: Self.long, into: rolls) == nil)
        #expect(reason(writing: Self.long, into: slides) == nil)
    }

    @Test func aFieldWithALimitOfLetters() throws {
        let limited = try field(ES_AUTOHSCROLL), secret = try field(ES_AUTOHSCROLL | ES_PASSWORD)
        defer { DestroyWindow(limited); DestroyWindow(secret) }
        for window in [limited, secret] { SendMessageW(window, UINT(EM_SETLIMITTEXT), 5, 0) }
        #expect(reason(writing: "abcdefgh", into: limited) == InputFailureText.fieldTookPartOfText())
        #expect(length(limited) == 5)
        #expect(reason(writing: "x", into: limited) == InputFailureText.fieldRefusedText())
        // In place of what is selected there is room again.
        SendMessageW(limited, UINT(EM_SETSEL), 0, -1)
        #expect(reason(writing: "vwxyz", into: limited) == nil)
        #expect(reason(writing: "abcdefgh", into: secret) == InputFailureText.fieldTookPartOfText())
    }

    @Test func severalLinesInPlainAndRichEditors() throws {
        #expect("msftedit.dll".withCString(encodedAs: UTF16.self) { LoadLibraryW($0) } != nil)
        let text = "um\r\ndois\r\ntrês 🌊\nquatro"
        for name in ["EDIT", "RICHEDIT50W"] {
            let editor = try field(ES_MULTILINE | ES_AUTOVSCROLL, class: name)
            defer { DestroyWindow(editor) }
            #expect(reason(writing: text, into: editor) == nil, "\(name) empty")
            #expect(reason(writing: text, into: editor) == nil, "\(name) at the end")
            // All of it, line breaks too, gives place to as much, then to a single letter.
            SendMessageW(editor, UINT(EM_SETSEL), 0, -1)
            #expect(reason(writing: text, into: editor) == nil, "\(name) over a selection")
            SendMessageW(editor, UINT(EM_SETSEL), 0, -1)
            #expect(reason(writing: "z", into: editor) == nil, "\(name) shorter than what it replaces")
            #expect(reason(writing: "\r", into: editor) == nil, "\(name) a line break alone")
        }
        // A rich editor takes what a program puts in even past its limit of typing: nothing to accuse.
        let rich = try field(ES_MULTILINE | ES_AUTOVSCROLL, class: "RICHEDIT50W")
        defer { DestroyWindow(rich) }
        SendMessageW(rich, UINT(EM_SETLIMITTEXT), 10, 0)
        #expect(reason(writing: Self.long, into: rich) == nil)
        #expect(length(rich) == 2_700)
    }

    /// The places of the selection no longer fit in 16 bits.
    @Test func aVeryLongField() throws {
        let editor = try field(ES_MULTILINE | ES_AUTOVSCROLL)
        defer { DestroyWindow(editor) }
        SendMessageW(editor, UINT(EM_SETLIMITTEXT), 1_000_000, 0)
        #expect(reason(writing: String(repeating: Self.long + "\r\n", count: 30), into: editor) == nil)
        #expect(reason(writing: "fim", into: editor) == nil)
        #expect(length(editor) > 65_535)
    }
}

@Suite("WindowsTextInsertionPolicy")
struct WindowsTextInsertionPolicyTests {
    @Test("secure fields are always refused")
    func secureField() {
        #expect(WindowsTextInsertionPolicy.refusal(appName: "Notepad", bundleID: nil, subrole: "AXSecureTextField") == .secureField)
    }

    @Test("terminal apps are unsuitable for UIA value writes")
    func terminals() {
        for name in ["powershell", "cmd", "WindowsTerminal", "pwsh"] {
            if case .unsuitable = WindowsTextInsertionPolicy.refusal(appName: name, bundleID: nil, subrole: nil) {
                continue
            }
            Issue.record("expected .unsuitable for '\(name)'")
        }
        if case .unsuitable = WindowsTextInsertionPolicy.refusal(
            appName: nil, bundleID: "C:\\Windows\\System32\\cmd.exe", subrole: nil
        ) {} else {
            Issue.record("expected .unsuitable for cmd.exe bundle id")
        }
    }

    @Test("ordinary apps are not refused")
    func ordinaryApps() {
        #expect(WindowsTextInsertionPolicy.refusal(appName: "notepad", bundleID: nil, subrole: nil) == nil)
        #expect(WindowsTextInsertionPolicy.refusal(appName: "chrome", bundleID: nil, subrole: nil) == nil)
        #expect(WindowsTextInsertionPolicy.refusal(appName: nil, bundleID: nil, subrole: nil) == nil)
    }
}
