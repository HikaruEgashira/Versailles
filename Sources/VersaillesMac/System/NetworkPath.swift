import Network

enum NetworkPath {
    /// One look, when asked: nothing watches the network while the app waits.
    static func isUp() async -> Bool {
        for await path in NWPathMonitor() { return path.status == .satisfied }
        return true
    }
}
