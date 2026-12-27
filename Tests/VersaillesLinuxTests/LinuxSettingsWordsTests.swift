import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
@testable import VersaillesLinux

/// The pages are written for Windows. Here nothing may send the person to a place that is not there.
@Suite struct LinuxSettingsWordsTests {
    private static let elsewhere = ["Windows", "macOS", "Apple", "Neural Engine", "Credential Manager", "Gerenciador de Credenciais", "taskbar", "barra de tarefas", "setinha", "arrow;"]

    @Test func whatThisComputerSaysIsReadWhenTheWindowComesBack() async throws {
        let microphone = Asked()
        let bench = try Bench {
            $0.microphone = { microphone.take().isEmpty ? .granted : .denied }
            $0.computer = { HardwareInfo(chip: "Chip de exemplo", architecture: "x86_64", physicalMemoryBytes: 34_250_000_000, hasNeuralEngine: false,
                                         osName: "Ubuntu", osVersion: OSVersion(major: 26, minor: 4, patch: 0)) }
            $0.version = "9.8.7"
        }
        defer { bench.end() }
        #expect(await bench.settings.lines.contains(.status(.plain, "Nenhum microfone encontrado")))
        await bench.settings.show(welcome: false)
        let lines = await bench.settings.lines
        #expect(lines.contains(.status(.ok, "Concedida")))
        #expect(!lines.contains(.status(.plain, "Nenhum microfone encontrado")))
        #expect(lines.contains(.row("", "Chip de exemplo · x86_64 · 32 GB · Ubuntu 26.04", on: .bare)))
        #expect(lines.contains(.row("Versailles 9.8.7")))
        microphone.note("the person took it away")
        await bench.settings.take("window.activated\t")
        #expect(await bench.settings.lines.contains(.status(.plain, "Nenhum microfone encontrado")))
    }

    private func check(_ bench: Bench, _ place: String, _ location: SourceLocation = #_sourceLocation) async {
        let said = await SettingsLine.encode(bench.settings.lines).split(separator: "\n")
        let wrong = said.filter { line in Self.elsewhere.contains { line.contains($0) } }
        #expect(wrong.isEmpty, "\(place)", sourceLocation: location)
    }

    @Test(arguments: ["pt-BR", "en-US"]) func noPageNamesWhatOnlyWindowsHas(_ language: String) async throws {
        let bench = try Bench(languages: [language], saved: [.jev(), .anthropic()])
        defer { bench.end() }
        await bench.settings.start()
        await bench.settings.show(welcome: false)
        for section in SettingsSection.allCases {
            #expect(await bench.settings.lines.contains { if case .page(section, _, _) = $0 { true } else { false } }, "\(section)")
        }
        await check(bench, "as they open")
        for id in ["jev", "anthropic"] {
            await bench.take("provider.edit:\(id)\t")
            await check(bench, "the editor of \(id)")
            await bench.take("provider.edit.key\tchave-inventada-1234", "provider.edit.save\t")
            await check(bench, "\(id) once saved")
        }
        await bench.take("provider.add\t")
        await check(bench, "a new provider")
        for keys in ["2,75", "8,75", "3,75", "1,32", "15,68"] {
            await bench.take("shortcut.record\t\(keys)")
            await check(bench, "the shortcut \(keys)")
        }
    }

    @Test(arguments: ["pt-BR", "en-US"]) func noStepOfTheWelcomeNamesIt(_ language: String) async throws {
        let bench = try Bench(languages: [language]) {
            $0.computer = { HardwareInfo(chip: "Chip de exemplo", architecture: "x86_64", physicalMemoryBytes: 34_250_000_000, hasNeuralEngine: false,
                                         osName: "Ubuntu", osVersion: OSVersion(major: 26, minor: 4, patch: 0)) }
        }
        defer { bench.end() }
        await bench.settings.start()
        await bench.settings.show(welcome: true)
        for step in 1...7 {
            let lines = await bench.settings.lines
            #expect(lines.contains { if case .setup(step, _, _, _, _, _, _) = $0 { true } else { false } })
            await check(bench, "step \(step)")
            let mayBeSkipped = lines.contains { if case .footerButton("welcome.skip", _, _, _, _) = $0 { true } else { false } }
            await bench.take(mayBeSkipped ? "welcome.skip\t" : "welcome.next\t")
        }
    }

    /// A page that changes its text would go back to the words of Windows here, with nobody to notice.
    @Test func everySentenceThatChangesIsStillInThePages() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let written = try ["VersaillesWindows", "VersaillesMac", "VersaillesRuntime", "VersaillesCore"].flatMap { folder in
            try FileManager.default.subpathsOfDirectory(atPath: sources.appendingPathComponent(folder).path).filter { $0.hasSuffix(".swift") }
                .map { try String(contentsOf: sources.appendingPathComponent(folder).appendingPathComponent($0), encoding: .utf8) }
        }.joined(separator: "\n").replacingOccurrences(of: #"\u{00A0}"#, with: "\u{00A0}")
        for words in wordsOfLinux { #expect(written.contains(words.theirs), "\(words.theirs)") }
    }

    /// The tests above see the states they open. A sentence that is only there when something fails is seen here: any line of code of a page
    /// this window shares, once it goes through the words of Linux, says nothing of Windows.
    @Test func noSentenceOfASharedPageKeepsTheNameOfWindows() throws {
        let shared = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/VersaillesLinux/Shared")
        let pages = try FileManager.default.contentsOfDirectory(atPath: shared.path).filter { $0.hasPrefix("WindowsSettings") }
        #expect(pages.count >= 11, "the pages are somewhere else now")
        for page in pages {
            for line in try String(contentsOf: shared.appendingPathComponent(page), encoding: .utf8).split(separator: "\n") {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//"), code.contains("\"") else { continue }
                #expect(onLinux(code).firstRange(of: /\bWindows\b/) == nil, "\(page): \(code)")
            }
        }
    }

    /// As on the Mac: what the choices are for, and what no choice changes, with no card.
    @Test(arguments: ["pt-BR", "en-US"]) func whatIsAlwaysBlockedIsWrittenOnThePage(_ language: String) async throws {
        let bench = try Bench(languages: [language])
        defer { bench.end() }
        typealias Shared = ConfirmationPreferencesStrings
        let locale = OnboardingLocale.system(preferredLanguages: [language])
        #expect(await bench.settings.confirmationsPage.suffix(4) == [
            .note(Shared.sectionFooter(locale: locale)), .group(Shared.blockedTitle(locale: locale), mark: .lock),
            .row("", Shared.blockedDetails(locale: locale), on: .bare), .note(Shared.blockedFooter(locale: locale)),
        ])
    }

    @Test(arguments: ["pt-BR", "en-US"], [
        ("O Windows não confirmou a chave no Gerenciador de Credenciais. Nada foi alterado; tente salvar de novo.",
         "Windows could not confirm the key in Credential Manager. Nothing was changed; try saving again."),
        ("Cofre de chaves do Windows", "Windows Credential Manager"),
        ("Ctrl+Shift também troca o idioma do teclado no Windows. Para não abrir o app sem querer, escolha outra combinação.",
         "Ctrl+Shift also changes the keyboard language in Windows. So it does not open the app by accident, choose another combination."),
        ("Abrir Som no Windows", "Open Sound in Windows"),
    ])
    func whatIsSaidOnlyWhenSomethingGoesWrongIsOfThisSystemToo(_ language: String, _ said: (String, String)) {
        let here = onLinux(language == "pt-BR" ? said.0 : said.1)
        #expect(!Self.elsewhere.contains { here.contains($0) })
        #expect(!here.contains("  ") && here.first?.isUppercase == true)
    }
}
