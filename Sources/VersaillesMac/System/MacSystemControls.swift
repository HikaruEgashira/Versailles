import Foundation
import VersaillesCore
import VersaillesPlatform

extension SystemSettingKind {
    /// What this macOS still has the calls for. A request for the rest goes to the model, as before.
    public static var onThisMac: Set<SystemSettingKind> {
        MacAppearance.isDark != nil && MacAppearance.setDark != nil ? [.volume, .darkMode] : [.volume]
    }
}

extension SystemControls {
    /// The settings of this Mac. None of them asks a permission.
    ///
    /// The appearance has no public API: the calls are Apple's private ones, looked up by name, so a macOS without
    /// them says the control is not there.
    public static func mac(volume: ListeningVolume) -> SystemControls {
        var controls = volume.controls
        controls.setDarkMode = { on in
            guard let isDark = MacAppearance.isDark, let setDark = MacAppearance.setDark else { return .unavailable }
            // Choosing one ends "Automatic", as in System Settings.
            return await SystemControls.appearance(on, read: { (isDark(), MacAppearance.isAutomatic?() ?? false) }, write: {
                MacAppearance.setAutomatic?(false)
                setDark($0)
            }, undo: {
                setDark($0.isDark)
                MacAppearance.setAutomatic?($0.isAutomatic)
            })
        }
        return controls
    }
}

private enum MacAppearance {
    static let isDark = symbol("SLSGetAppearanceThemeLegacy", as: (@convention(c) () -> Bool).self)
    static let setDark = symbol("SLSSetAppearanceThemeLegacy", as: (@convention(c) (Bool) -> Void).self)
    static let isAutomatic = symbol("SLSGetAppearanceThemeSwitchesAutomatically", as: (@convention(c) () -> Bool).self)
    static let setAutomatic = symbol("SLSSetAppearanceThemeSwitchesAutomatically", as: (@convention(c) (Bool) -> Void).self)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
              let found = dlsym(library, name) else { return nil }
        return unsafeBitCast(found, to: type)
    }
}
