import AppKit

/// The one place that asks the system for the list of windows.
enum WindowList {
    /// The windows on the screen, from the front to the back; nil when the system does not answer.
    ///
    /// Always asked for on the main thread. Any other thread can ask in the middle of the main thread's update of our own
    /// windows: the system then holds a lock while it waits for the end of that update, and the update needs the same
    /// lock to end. Both stand still, and the whole app with them, until the system gives up, half a second later. It
    /// happened in up to one request in six, as the pill closed.
    ///
    /// So the main thread must never wait for a thread that comes here.
    static func onScreen(_ ask: () -> [[String: Any]]? = asked) -> [[String: Any]]? {
        Thread.isMainThread ? ask() : DispatchQueue.main.sync(execute: ask)
    }

    /// All windows across every Space (including full-screen Spaces), read on the main thread for the same deadlock reason as `onScreen`.
    /// Only owner PID, layer, and bounds are needed by callers: no Screen Recording permission is required.
    static func allSpaces(_ ask: () -> [[String: Any]]? = askedAll) -> [[String: Any]]? {
        Thread.isMainThread ? ask() : DispatchQueue.main.sync(execute: ask)
    }

    private static func asked() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    }

    private static func askedAll() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    }
}
