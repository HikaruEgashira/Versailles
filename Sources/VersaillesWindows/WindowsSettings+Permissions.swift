import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the Permissions page knows of Windows, as last looked at.
struct PermissionsPageState {
    var microphone = PermissionStatus.unknown
}

/// Permissions: what Windows lets it do, and the page of Windows where that changes.
extension WindowsSettings {
    func takePermissions(_ id: String, _ value: String) async -> Taken {
        switch id {
        case "permission.microphone": await outside.openMicrophoneSettings()
        case "permission.sound": await outside.openSoundSettings()
        case "permission.check":
            await lookAtPermissions()
            if welcome { await refreshWelcomeState() }
            return .shown
        default: return .elsewhere
        }
        return .quiet
    }

    func lookAtPermissions() async { permissions.microphone = await outside.microphone() }

    private var hasNoMicrophone: Bool { [.unknown, .notDetermined].contains(permissions.microphone) }

    /// To the switches that block it, or to the ones there are to choose from: with none there, no switch brings one.
    var microphoneButton: SettingsLine {
        hasNoMicrophone ? .button("permission.sound", text("Abrir Som no Windows", "Open Sound in Windows"))
            : .button("permission.microphone", text("Abrir no Windows", "Open in Windows"))
    }

    var permissionsPage: [SettingsLine] {
        [.page(.permissions, title: text("Permissões", "Permissions"))] + permissionsContentLines + permissionsCheckLines
    }

    /// Shared between the Permissions tab and step 2 of the welcome guide.
    var permissionsContentLines: [SettingsLine] {
        let title = text("Microfone", "Microphone"), granted = SettingsLine.status(.plain, text("Concedida", "Granted"))
        // Without it the person still types.
        func microphone(_ why: String, mark: SettingsLine.Mark) -> SettingsLine { .row(title, text("Opcional · ", "Optional · ") + why, mark: mark, on: .line) }
        let asked: [SettingsLine] = switch permissions.microphone {
        case .granted: [microphone(text("Para ouvir seus pedidos.", "To hear your requests."), mark: .check), granted]
        case .denied, .restricted:
            [microphone(text("Sem ele, só dá para digitar. Na página que abre, ligue as chaves do microfone, até a dos aplicativos da área de trabalho.",
                             "Without it, you can only type. On the page that opens, turn on the microphone switches, down to the one for desktop apps."),
                        mark: .attention),
             .status(.plain, text("Bloqueado", "Blocked"))]
        case .notDetermined, .unknown:
            [microphone(text("Conecte um, ou escolha outro na página que abre.", "Connect one, or choose another on the page that opens."), mark: .attention),
             .status(.plain, text("Sem microfone", "No microphone"))]
        }
        return [
            .row(text("Ler a tela, clicar e digitar", "Read the screen, click and type"),
                 text("O Windows não pede permissão para isto.", "Windows asks for no permission for this."),
                 mark: .check, on: .line),
            granted,
        ] + asked + [
            microphoneButton,
            .note(text("O Windows não deixa o Versailles mexer em programas abertos como administrador.",
                       "Windows does not let Versailles act on programs opened as administrator.")),
        ]
    }

    /// Its own line: the guide has it under the words at the left.
    var permissionsCheckLines: [SettingsLine] {
        [.row("", on: .bare), .button("permission.check", text("Verificar novamente", "Check Again"))]
    }

    /// The permissions Windows gives, of the two there are: the microphone, and the one it never asks for.
    var permissionsRing: SettingsLine {
        let count = permissions.microphone == .granted ? 2 : 1
        return .ring(count, of: 2, label: text("\(count) de 2 permissões concedidas", "\(count) of 2 permissions granted"))
    }
}
