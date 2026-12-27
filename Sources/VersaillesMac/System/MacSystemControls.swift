import AppKit
import CoreGraphics
import CoreWLAN
import Foundation
import VersaillesCore
import VersaillesPlatform

extension SystemSettingKind {
    /// What this macOS still has the calls for. A request for the rest goes to the model, as before.
    public static var onThisMac: Set<SystemSettingKind> {
        var kinds: Set<SystemSettingKind> = [.volume, .wifi]
        if MacScreen.canChange != nil, MacScreen.getBrightness != nil, MacScreen.setBrightness != nil { kinds.insert(.brightness) }
        if MacAppearance.isDark != nil, MacAppearance.setDark != nil { kinds.insert(.darkMode) }
        return kinds
    }
}

extension SystemControls {
    /// The settings of this Mac. None of them asks a permission.
    ///
    /// Brightness and appearance have no public API: the calls are Apple's private ones, looked up by name, so a macOS
    /// without them says the control is not there.
    public static func mac(volume: ListeningVolume) -> SystemControls {
        var controls = volume.controls
        controls.setBrightness = { change in
            guard let screen = MacScreen.withBrightness(), let get = MacScreen.getBrightness,
                  let set = MacScreen.setBrightness else { return .unavailable }
            return await SystemControls.brightness(change, read: {
                var level: Float = 0
                return get(screen, &level) == 0 ? level : nil
            }, write: { set(screen, $0) == 0 })
        }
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
        controls.isWiFiOn = { CWWiFiClient.shared().interface()?.powerOn() }
        controls.setWiFi = { on in
            let wifi = CWWiFiClient.shared().interface()
            return await SystemControls.settle({ $0 == on }, read: { wifi?.powerOn() }, write: { (try? wifi?.setPower(on)) != nil })
        }
        controls.showWiFiSettings = {
            guard let page = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") else { return false }
            return await MainActor.run { NSWorkspace.shared.open(page) }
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

private enum MacScreen {
    typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool
    typealias GetLevel = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetLevel = @convention(c) (CGDirectDisplayID, Float) -> Int32

    static let canChange = symbol("DisplayServicesCanChangeBrightness", as: CanChange.self)
    static let getBrightness = symbol("DisplayServicesGetBrightness", as: GetLevel.self)
    static let setBrightness = symbol("DisplayServicesSetBrightness", as: SetLevel.self)

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let library = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW),
              let found = dlsym(library, name) else { return nil }
        return unsafeBitCast(found, to: type)
    }

    /// The main screen when its brightness can be changed, else another that can: most external ones cannot.
    static func withBrightness() -> CGDirectDisplayID? {
        var screens = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard let canChange, CGGetOnlineDisplayList(16, &screens, &count) == .success else { return nil }
        let online = screens.prefix(Int(count))
        return (online.filter { CGDisplayIsMain($0) != 0 } + online).first(where: canChange)
    }
}
