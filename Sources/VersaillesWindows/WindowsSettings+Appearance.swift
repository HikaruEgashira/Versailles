import Foundation
import VersaillesCore
import VersaillesRuntime

/// Appearance: the theme of the bar.
extension WindowsSettings {
    func takeAppearance(_ id: String, _ value: String) -> Taken {
        guard id == "theme" else { return .elsewhere }
        guard let theme = PillTheme(rawValue: value) else { return .quiet }
        PillThemeSettings(theme: theme).save(to: defaults)
        outside.setTheme(theme)
        return .shown
    }

    var appearancePage: [SettingsLine] {
        let theme = PillThemeSettings.load(from: defaults).theme
        return [
            .page(.appearance, title: text("Aparência", "Appearance")),
            .group(text("Tema da barra", "Bar theme"),
                   detail: text("A barra que aparece quando o Versailles está ativo. A mudança é imediata.",
                                "The bar that appears while Versailles is active. The change takes effect right away.")),
            option("theme", PillTheme.liquidGlass, now: theme, text("Como o Windows", "Same as Windows"),
                   text("Vidro claro ou escuro, conforme o tema do Windows (padrão).", "Light or dark glass, following the Windows theme (default)."), sample: .both),
            option("theme", PillTheme.dark, now: theme, text("Escuro", "Dark"),
                   text("Vidro escuro, sempre.", "Always dark glass."), sample: .dark),
            option("theme", PillTheme.light, now: theme, text("Claro", "Light"),
                   text("Vidro claro, sempre.", "Always light glass."), sample: .light),
            .note(text("Com os efeitos de transparência desligados no Windows, a barra usa fundo sólido.",
                       "With transparency effects off in Windows, the bar has a solid background.")),
        ]
    }
}
