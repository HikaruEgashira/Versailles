import CWinNative
import Foundation
import Testing
import WinSDK
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
@testable import VersaillesWindows

private let place = (ProcessInfo.processInfo.environment["VERSAILLES_PHOTOS"] ?? NSTemporaryDirectory()) + "/"
private func isOn(_ name: String) -> Bool { FileManager.default.fileExists(atPath: place + "fotografar") }
private let pc = HardwareInfo(chip: "Intel Core i5", architecture: "x86_64", physicalMemoryBytes: 16 * 1_073_741_824, hasNeuralEngine: false,
                              osName: "Windows", osVersion: OSVersion(major: 10, minor: 0, patch: 26_100))

/// Page pictures, only when asked for.
extension WindowsPillTests {
    /// Como nas fotos do Mac: tudo permitido, os dois que decidem com chave e o assistente já terminado.
    private func keys(_ desk: Bench) async throws {
        for name in ["jev", "gemini", "anthropic", "openai"] {
            try await desk.secrets.setSecret(Secret("inventada-1234"), for: SecretRef(name: "provider.\(name).apiKey"))
        }
    }

    private func calm(_ clicks: String...) async throws -> [SettingsLine] {
        let desk = try Bench(languages: ["pt-BR"], saved: [.jev(), .geminiDecision(), .openAI(), .anthropic()]) {
            $0.version = "0.3.0"
            $0.microphone = { .granted }
            $0.computer = { pc }
        }
        defer { desk.end() }
        try desk.voice.pretendToHave(WindowsVoiceModel.all[0])
        try await keys(desk)
        try await desk.settings.onboardingStore.save(OnboardingState(
            currentStep: .completed, completedSteps: [.welcome, .permissions, .providers, .shortcutAndDemo, .completed], skippedSteps: [.voice],
            welcomeAcknowledged: true, configuredDecisionKeyPresent: true, demoCompleted: true))
        await desk.settings.start()
        await desk.settings.show(welcome: false)
        let words = UpdateText(preferredLanguages: ["pt-BR"])
        await desk.settings.applyUpdates(status: words.status(.idle, restartsWhenFree: false, lastCheck: nil), action: words.lookNow,
                                         actionId: "general.updates.look", automatic: true, canReplace: true)
        for click in clicks { await desk.take(click) }
        return await desk.settings.lines
    }

    /// A etapa 4 com as chaves salvas e a 6 de quem pulou a voz.
    private func otherSteps() async throws -> [(name: String, lines: [SettingsLine])] {
        let desk = try Bench(languages: ["pt-BR"], saved: [.jev(), .geminiDecision()]) {
            $0.microphone = { .granted }
            $0.computer = { pc }
        }
        defer { desk.end() }
        try await keys(desk)
        await desk.settings.start()
        await desk.settings.show(welcome: true)
        await desk.take("welcome.next\t", "welcome.next\t", "welcome.skip\t")
        let four = await desk.settings.lines
        await desk.take("welcome.next\t", "welcome.next\t")
        return [("4-providers-chaves", four), ("6-demo-semvoz", await desk.settings.lines)]
    }

    private func save(_ settings: HiddenSettings, _ name: String) throws {
        let folder = URL(fileURLWithPath: place + "folhas")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent(name + ".png"))
    }

    @Test(.enabled(if: isOn("fotografar"))) func folhasPaginas() async throws {
        let lines = try await calm(), editor = try await calm("provider.edit:jev\t")
        let editors = [("jev", editor), ("anthropic", try await calm("provider.edit:anthropic\t")),
                       ("novo-openai", try await calm("provider.add\t", "provider.addKind:openAI\t")),
                       ("novo-claude", try await calm("provider.add\t", "provider.addKind:claudeCode\t"))]
        for light in [true, false] {
            let theme = light ? "claro" : "escuro"
            try withWindows(light: light) {
                let settings = HiddenSettings(lines)
                defer { settings.host.stop() }
                settings.size(864, 554, scale: 192)
                for section in SettingsSection.allCases {
                    settings.open(lines, section)
                    try save(settings, "\(theme)-\(section.rawValue)")
                }
                settings.open(editor, .providers)
                try save(settings, "\(theme)-providers-editor")
                settings.size(864, 1500, scale: 192)
                settings.open(lines, .voice)
                try save(settings, "inteira-\(theme)-voice")
                for (name, lines) in editors {
                    settings.open(lines, .providers)
                    try save(settings, "inteira-\(theme)-editor-\(name)")
                }
            }
        }
    }

    @Test(.enabled(if: isOn("fotografar"))) func folhasAssistente() async throws {
        let wanted: Set = ["1-welcome", "2-permissions", "3-voice", "5-shortcut", "6-demo-spoken", "6-demo-listening", "6-demo-nothing", "6-demo-done", "7-completed"]
        let snapshots = try await welcomeSnapshots("pt-BR").filter { wanted.contains($0.name) } + otherSteps()
        #expect(snapshots.count == 11)
        for light in [true, false] {
            try withWindows(light: light) {
                let settings = HiddenSettings(snapshots[0].lines)
                defer { settings.host.stop() }
                settings.size(864, 554, scale: 192)
                for (name, lines) in snapshots {
                    settings.open(lines, nil)
                    try save(settings, "assistente-\(light ? "claro" : "escuro")-\(name)")
                }
            }
        }
    }
}
