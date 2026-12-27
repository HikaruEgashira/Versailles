import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the pages shared with Windows and the Mac say, and how it is said here.
let wordsOfLinux: [(theirs: String, here: String)] = [
    ("Fica guardada no Gerenciador de Credenciais do Windows. Deixe em branco", "A chave fica no chaveiro do sistema. Deixe em branco"),
    ("Kept in the Windows Credential Manager. Leave blank", "The key is kept in the system keyring. Leave this blank"),
    ("no Gerenciador de Credenciais do Windows", "no chaveiro do sistema"), ("in the Windows Credential Manager", "in the system keyring"),
    ("O Windows não confirmou a chave no Gerenciador de Credenciais.", "O chaveiro do sistema não confirmou a chave."),
    ("Windows could not confirm the key in Credential Manager.", "The system keyring could not confirm the key."),
    ("Cofre de chaves do Windows", "Chaveiro do sistema"), ("Windows Credential Manager", "System keyring"),
    ("O Windows não guardou a chave, e nada foi alterado.", "O chaveiro do sistema não guardou a chave, e nada foi alterado. Salve de novo e, se ele pedir uma senha, digite-a."),
    ("Windows did not store the key, and nothing was changed.", "The system keyring did not store the key, and nothing was changed. Save again and, if it asks for a password, type it."),
    ("é do Windows ou dos programas", "é do sistema ou dos programas"), ("belongs to Windows or to", "belongs to the system or to"),
    ("troca o idioma do teclado no Windows", "troca o idioma do teclado"), ("changes the keyboard language in Windows", "changes the keyboard language"),
    ("Pede ao Windows", "Pede ao sistema"), ("Asks Windows", "Asks the system"),
    ("Abrir Som no Windows", "Abrir Som nas Configurações"), ("Open Sound in Windows", "Open Sound in Settings"),
    ("Como o Windows", "Como o sistema"), ("Same as Windows", "Same as the system"),
    ("Vidro claro ou escuro, conforme o tema do Windows (", "Clara ou escura, conforme o estilo do sistema ("),
    ("Light or dark glass, following the Windows theme (", "Light or dark, following the style of the system ("),
    ("Vidro escuro, sempre.", "Azul-escuro clássico."), ("Always dark glass.", "Classic dark blue."),
    ("Vidro claro, sempre.", "Claro suave, com transparência discreta."), ("Always light glass.", "Soft and light, with subtle transparency."),
    ("Com os efeitos de transparência desligados no Windows, a barra usa fundo sólido.", "O estilo do sistema fica em Configurações › Aparência."),
    ("With transparency effects off in Windows, the bar has a solid background.", "The style of the system is in Settings › Appearance."),
    ("fica perto do relógio, atrás da setinha\u{00A0}^; você pode arrastá-lo para fora para deixá-lo à vista.", "fica no alto da tela, à direita."),
    ("sits near the clock behind the ^\u{00A0}arrow; you can drag it out to keep it visible.", "is at the top of the screen, on the right."),
    // Local mode keeps the voice on this computer too, and only the voice over the internet is told the words of the person.
    ("A transcrição e a voz são escolhidas à parte.", "A voz pela internet também fica desligada."),
    ("Transcription and voice are chosen separately.", "Voice over the internet is off too."),
    ("Valem na voz deste computador e na pela internet.", "Só valem na voz pela internet."),
    ("Used by voice on this computer and over the internet.", "Only the voice over the internet uses them."),
    ("volta após 60 segundos sem uso", "volta após 5 minutos sem uso"), ("freed after 60 seconds idle", "freed after 5 minutes idle"),
    // No program outside a sandbox is asked for the microphone: without it there is none.
    ("Libere o microfone nas permissões para testar.", "Ligue um microfone para testar."),
    ("Allow the microphone in permissions to test.", "Connect a microphone to test."),
    ("Microfone sem permissão", "Nenhum microfone encontrado"), ("Microphone not allowed", "No microphone found"),
    // The words of the Mac, where the pages of Windows have others.
    ("Voltar à lista", "Lista"), ("Back to list", "List"),
    ("Chave salva. Deixe em branco para manter.", "Nova chave de API"), ("Key saved. Leave blank to keep it.", "New API key"),
    ("e programas que bloqueiam", "e apps que bloqueiam"), ("and programs that block", "and apps that block"),
    ("de uma vez, sem digitar", "de uma vez sem digitar"),
    ("Traz o programa para a frente", "Traz o app para a frente"), ("Brings the program to the front", "Brings the app to the front"),
    ("o programa vem para a frente", "o app vem para a frente"), ("the program comes to the front", "the app comes to the front"),
    ("A barra que aparece quando o Versailles está ativo.", "Escolha a aparência da pílula Dobra enquanto o Versailles está ativo."),
    ("The bar that appears while Versailles is active.", "Choose how the Dobra pill looks while Versailles is active."),
    ("Mexer no mouse ou teclado pausa o Versailles.", "Clicar ou digitar pausa o Versailles."),
    ("Using the mouse or keyboard pauses Versailles.", "Clicking or typing pauses Versailles."),
]

func onLinux(_ text: String) -> String { wordsOfLinux.reduce(text) { $0.replacingOccurrences(of: $1.theirs, with: $1.here) } }

/// What the Permissions page knows of the desktop, as last looked at.
struct PermissionsPageState {
    var microphone = PermissionStatus.unknown
    var readsTheScreen = false
}

/// Permissions. Nothing here is allowed one by one: the extension of GNOME is on or it is not.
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

    func lookAtPermissions() async {
        permissions.microphone = await outside.microphone()
        permissions.readsTheScreen = await GnomeShell().answers()
    }

    var microphoneButton: SettingsLine { .button("permission.microphone", text("Abrir no sistema", "Open in the system")) }

    private var checkButton: SettingsLine { .button("permission.check", text("Verificar novamente", "Check Again")) }

    var permissionsPage: [SettingsLine] {
        // Right after a row the button would be of that row. It is of them all.
        [.page(.permissions, title: text("Permissões", "Permissions"))] + permissionRows
            + (permissions.readsTheScreen ? [.group("")] : [extensionNote]) + [checkButton]
    }

    /// The second step of the guide, with how many are allowed under its story.
    var permissionsContentLines: [SettingsLine] {
        let all = [permissions.microphone == .granted, permissions.readsTheScreen], done = all.count { $0 }
        return [
            .column(.left),
            .ring(done, of: all.count, label: text("\(done) de \(all.count) permissões concedidas", "\(done) of \(all.count) permissions granted")),
            checkButton,
            .column(.right),
        ] + permissionRows + (permissions.readsTheScreen ? [] : [extensionNote])
    }

    private var permissionRows: [SettingsLine] {
        let allowed = SettingsLine.status(.ok, text("Concedida", "Granted")), hears = permissions.microphone == .granted, reads = permissions.readsTheScreen
        return [
            .row(text("Ler a tela, clicar e digitar", "Read the screen, click and type"),
                 text("Pela extensão do GNOME que vem com o Versailles.", "Through the GNOME extension that comes with Versailles."),
                 mark: reads ? .check : .none, on: .line),
            reads ? allowed : .status(.bad, text("Desligada", "Off")),
            // Whoever types needs no microphone.
            .row(text("Microfone", "Microphone"), text("Opcional · Para ouvir seus pedidos.", "Optional · To hear your requests."),
                 mark: hears ? .check : .none, on: .line),
        ] + (hears ? [allowed] : [.status(.plain, text("Sem microfone", "No microphone")), microphoneButton])
    }

    private var extensionNote: SettingsLine {
        .note(text("Saia da sua conta e entre de novo para o GNOME ligar a extensão. Se continuar desligada, ligue-a no app Extensões.",
                   "Log out and in again for GNOME to turn the extension on. If it stays off, turn it on in the Extensions app."))
    }
}
