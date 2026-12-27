import Foundation
import VersaillesCore
import VersaillesPlatform

extension ScreenOutOfReach {
    /// What the person is told in the place of what was asked. Kept short: the Windows pill writes it in one line.
    public func message(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch self {
        case .locked:
            appText("A tela está bloqueada. Desbloqueie e peça de novo.",
                    "The screen is locked. Unlock it and ask again.", preferredLanguages: preferredLanguages)
        case .systemWindow:
            appText("O \(SystemNames.system) está pedindo a sua permissão. Responda e peça de novo.",
                    "\(SystemNames.system) is asking for your permission. Answer it and ask again.",
                    preferredLanguages: preferredLanguages)
        case .unknownScreen:
            appText("Não consegui confirmar se a tela está livre. Tente de novo.",
                    "I could not confirm that the screen is available. Try again.",
                    preferredLanguages: preferredLanguages)
        }
    }
}
