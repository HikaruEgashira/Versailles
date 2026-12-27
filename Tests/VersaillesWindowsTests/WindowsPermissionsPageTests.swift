import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import WinSDK
@testable import VersaillesWindows

@Suite struct WindowsPermissionsPageTests {
    /// With what each button of the page opened.
    private static func bench(_ microphone: PermissionStatus, _ language: String = "pt-BR") throws -> (Bench, Asked) {
        let opened = Asked()
        return (try Bench(languages: [language]) {
            $0.microphone = { microphone }
            $0.openMicrophoneSettings = { opened.note("microphone") }
            $0.openSoundSettings = { opened.note("sound") }
        }, opened)
    }

    private static let microphones: [(PermissionStatus, SettingsLine, String)] = [
        (.granted, .status(.plain, "Concedida"), "microphone"),
        (.denied, .status(.plain, "Bloqueado"), "microphone"),
        (.restricted, .status(.plain, "Bloqueado"), "microphone"),
        (.unknown, .status(.plain, "Sem microfone"), "sound"),
        (.notDetermined, .status(.plain, "Sem microfone"), "sound"),
    ]

    @Test(arguments: microphones) func theMicrophoneSaysHowItIsAndTheButtonGoesWhereItChanges(_ status: PermissionStatus, _ says: SettingsLine, _ goes: String) async throws {
        let (bench, opened) = try Self.bench(status)
        defer { bench.end() }
        await bench.settings.show()
        let page = await bench.settings.permissionsPage, first = try #require(page.firstIndex { if case .row("Microfone", _, _, _) = $0 { true } else { false } })
        #expect(page[first + 1] == says)
        let button = try #require(page[first + 2].id)
        await bench.take(button)
        #expect(opened.take() == [goes])
    }

    /// What it cannot do without comes first, and what is left to the person after, with the words of the Mac.
    @Test(arguments: [("pt-BR", ["Ler a tela, clicar e digitar", "Microfone"], "Opcional · ", "Concedida"),
                      ("en-US", ["Read the screen, click and type", "Microphone"], "Optional · ", "Granted")])
    func theOptionalOneComesLast(_ language: String, _ titles: [String], _ optional: String, _ granted: String) async throws {
        let (bench, _) = try Self.bench(.granted, language)
        defer { bench.end() }
        await bench.settings.show()
        let page = await bench.settings.permissionsPage
        let rows = page.compactMap { if case let .row(title, detail, _, .line) = $0 { (title, detail) } else { nil } }
        #expect(rows.map(\.0) == titles && rows.map { $0.1.hasPrefix(optional) } == [false, true])
        #expect(page.filter { $0 == .status(.plain, granted) }.count == 2)
    }

    /// Some leave the window on one side and change it in Windows on the other: the window does not come back to the front by itself.
    @Test func checkingAgainReadsItWithoutLeavingTheWindow() async throws {
        let blocked = Asked(), bench = try Bench { $0.microphone = { blocked.take().isEmpty ? .granted : .denied } }
        defer { bench.end() }
        blocked.note("in Windows")
        await bench.settings.show()
        #expect(await bench.settings.permissionsPage.contains(.status(.plain, "Bloqueado")))
        await bench.take("permission.check")
        #expect(await !bench.settings.permissionsPage.contains(.status(.plain, "Bloqueado")))
    }

    @Test(arguments: ["pt-BR", "en-US"]) func whatWindowsNeverLetsItDoIsSaid(_ language: String) async throws {
        let (bench, _) = try Self.bench(.denied, language)
        defer { bench.end() }
        let notes = await bench.settings.permissionsPage.compactMap { if case let .note(text) = $0 { text } else { nil } }
        #expect(notes.count == 1 && notes[0].contains(language == "pt-BR" ? "administrador" : "administrator"))
    }

    /// The switch of every program and, below it, the one for the programs of the desktop, as this one. For the person, and for everybody
    /// who uses the computer.
    @Test(arguments: [0, 1], ["microphone", "microphone\\NonPackaged"]) func anyOfTheSwitchesBlocksTheMicrophone(_ whose: Int, _ name: String) {
        let root = [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE][whose]
        #expect(WindowsPermissionsProvider.isDenied { $0 == root && $1 == name ? "deny" : "Allow" })
        #expect(!WindowsPermissionsProvider.isDenied { $0 == root && $1 == name ? "Allow" : nil })
    }
}
