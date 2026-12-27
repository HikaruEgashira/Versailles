/// The result after reading the system back, including controls a device lacks.
public enum SettingResult: Sendable, Equatable {
    case changed, already, unavailable, failed
}

public struct SystemControls: Sendable {
    public var setVolume: @Sendable (Int) async -> SettingResult

    public init(setVolume: @escaping @Sendable (Int) async -> SettingResult = { _ in .unavailable }) {
        self.setVolume = setVolume
    }
}
