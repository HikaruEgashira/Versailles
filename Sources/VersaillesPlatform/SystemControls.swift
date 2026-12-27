import VersaillesCore

/// The result after reading the system back, including controls a device lacks.
public enum SettingResult: Sendable, Equatable {
    case changed, already, unavailable, failed
}

/// The settings of this computer a request can change. One with no adapter is `unavailable`.
public struct SystemControls: Sendable {
    public var setVolume: @Sendable (Int) async -> SettingResult
    public var setBrightness: @Sendable (BrightnessChange) async -> SettingResult
    public var setDarkMode: @Sendable (Bool) async -> SettingResult
    /// Nil on a computer with no Wi-Fi.
    public var isWiFiOn: @Sendable () async -> Bool?
    public var setWiFi: @Sendable (Bool) async -> SettingResult
    /// The system's own page, for what it does not let an app change. False when it could not be opened.
    public var showWiFiSettings: @Sendable () async -> Bool
    /// Whether what is said is still heard with no network: a voice in the cloud alone does not.
    public var hearsWithoutNetwork: @Sendable () async -> Bool

    public init(setVolume: @escaping @Sendable (Int) async -> SettingResult = { _ in .unavailable },
                setBrightness: @escaping @Sendable (BrightnessChange) async -> SettingResult = { _ in .unavailable },
                setDarkMode: @escaping @Sendable (Bool) async -> SettingResult = { _ in .unavailable },
                isWiFiOn: @escaping @Sendable () async -> Bool? = { nil },
                setWiFi: @escaping @Sendable (Bool) async -> SettingResult = { _ in .unavailable },
                showWiFiSettings: @escaping @Sendable () async -> Bool = { false },
                hearsWithoutNetwork: @escaping @Sendable () async -> Bool = { true }) {
        (self.setVolume, self.setBrightness, self.setDarkMode) = (setVolume, setBrightness, setDarkMode)
        (self.isWiFiOn, self.setWiFi, self.showWiFiSettings) = (isWiFiOn, setWiFi, showWiFiSettings)
        self.hearsWithoutNetwork = hearsWithoutNetwork
    }

    /// Writes only what differs, and counts as done only what is read back. A system may take a while to show a change.
    public static func settle<Value>(_ isWanted: (Value) -> Bool, read: () -> Value?, write: () -> Bool,
                                     pause: () async -> Void = { try? await Task.sleep(for: .milliseconds(100)) }) async -> SettingResult {
        guard let before = read() else { return .unavailable }
        if isWanted(before) { return .already }
        guard !Task.isCancelled, write() else { return .failed }
        for attempt in 0..<30 {
            if attempt > 0 { await pause() }
            guard !Task.isCancelled else { break }
            if let now = read(), isWanted(now) { return .changed }
        }
        return .failed
    }

    /// Light or dark. One that changes by itself is not yet the one asked for, even when it looks like it.
    /// A write that fails may have ended "Automatic" on the way: `undo` puts back what was there.
    public static func appearance(_ dark: Bool, read: () -> (isDark: Bool, isAutomatic: Bool)?, write: (Bool) -> Void,
                                  undo: ((isDark: Bool, isAutomatic: Bool)) -> Void = { _ in },
                                  pause: () async -> Void = { try? await Task.sleep(for: .milliseconds(100)) }) async -> SettingResult {
        var before: (isDark: Bool, isAutomatic: Bool)?
        let result = await settle({ $0 == (dark, false) }, read: read, write: {
            before = read()
            write(dark)
            return true
        }, pause: pause)
        if result == .failed, let before { undo(before) }
        return result
    }

    /// Brightness from 0 to 1. One step is one press of the key of a Mac, a sixteenth. `levels` are the ones the
    /// screen says it has, in order; some have only ten, so what was asked for may not be one of them.
    public static func brightness(_ change: BrightnessChange, levels: [Float] = [], read: () -> Float?, write: (Float) -> Bool,
                                  pause: () async -> Void = { try? await Task.sleep(for: .milliseconds(100)) }) async -> SettingResult {
        guard let before = read() else { return .unavailable }
        func nearest(_ value: Float) -> Float { levels.min { abs($0 - value) < abs($1 - value) } ?? value }

        if case let .percent(value) = change {
            let wanted = Float(value) / 100, target = nearest(wanted)
            var wrote = false
            let result = await settle({ abs($0 - target) <= (levels.isEmpty ? 0.01 : 0.005) }, read: read, write: {
                wrote = write(target)
                return wrote
            }, pause: pause)
            // A screen may keep fewer levels than it says, or say none: it is then up to half of a tenth away. One that
            // says its levels and did not move at all did not do it.
            guard result == .failed, wrote, let now = read(), abs(now - wanted) <= 0.05,
                  levels.isEmpty || now != before else { return result }
            return now == before ? .already : .changed
        }

        let up = change == .up
        if up ? before >= (levels.last ?? 1) - 0.005 : before <= (levels.first ?? 0) + 0.005 { return .already }
        var result = SettingResult.failed
        // More or less is done when the screen moved that way. One that stayed put has wider steps: try once more.
        for step: Float in [1 / 16, 1 / 8] where result == .failed {
            var target = nearest(max(0, min(1, up ? before + step : before - step)))
            if up ? target <= before : target >= before {
                target = (up ? levels.first { $0 > before + 0.005 } : levels.last { $0 < before - 0.005 }) ?? target
            }
            result = await settle({ up ? $0 > before + 0.001 : $0 < before - 0.001 }, read: read,
                                  write: { write(target) }, pause: pause)
        }
        return result
    }
}
