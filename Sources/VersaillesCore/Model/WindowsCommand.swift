/// What Windows does by itself, named by what it does: a step says it as it says a key (`press all-windows`), and on a Mac it is no key at all,
/// except the places of a window that no key of a Mac has either (`isOnAMac`).
///
/// Most go with the Windows key, which cannot be written: Win+R runs a command, and what a letter does with it changes from one Windows to the
/// next. The others have no key that every program obeys (Ctrl+H is the history of a browser, Ctrl+M another thing in each one), so nothing is
/// pressed: `ApplicationController.perform` does it to the window itself.
public enum WindowsCommand: String, CaseIterable, Hashable, Sendable {
    /// The whole screen saved to a file, the desktop, the Start menu.
    case printScreen = "print-screen"
    case showDesktop = "show-desktop"
    case startMenu = "start-menu"
    /// All the windows at once, and the desktops beside this one.
    case allWindows = "all-windows"
    case desktopLeft = "desktop-left"
    case desktopRight = "desktop-right"
    /// The search of Windows, the picture of a part of the screen, the panel of emoji.
    case searchWindows = "search-windows"
    case captureArea = "capture-area"
    case emojiPanel = "emoji-panel"

    /// Every window of the application in front out of the way, only the one in front, and closing it or all windows to quit.
    case hideApp = "hide-app"
    case minimizeWindow = "minimize-window"
    case maximizeWindow = "maximize-window"
    case closeWindow = "close-window"
    case quitApp = "quit-app"
    /// The window in front on one half of its screen.
    case windowLeft = "window-left"
    case windowRight = "window-right"
    case windowTop = "window-top"
    case windowBottom = "window-bottom"
    /// And on one quarter of it.
    case windowTopLeft = "window-top-left"
    case windowTopRight = "window-top-right"
    case windowBottomLeft = "window-bottom-left"
    case windowBottomRight = "window-bottom-right"
    /// Nobody uses the computer until the person signs in again.
    case lockScreen = "lock-screen"

    /// What goes down with the Windows key, or that key alone; nil for what no key does.
    package var pressedWithTheWindowsKey: (key: String, modifiers: Set<Modifier>)? {
        switch self {
        case .printScreen: ("print-screen", [])
        case .showDesktop: ("d", [])
        case .startMenu: ("start-menu", [])
        case .allWindows: ("tab", [])
        case .desktopLeft: ("left", [.control])
        case .desktopRight: ("right", [.control])
        case .searchWindows: ("s", [])
        case .captureArea: ("s", [.shift])
        case .emojiPanel: ("period", [])
        case .hideApp, .minimizeWindow, .maximizeWindow, .closeWindow, .quitApp, .windowLeft, .windowRight, .windowTop, .windowBottom, .windowTopLeft,
             .windowTopRight, .windowBottomLeft, .windowBottomRight, .lockScreen: nil
        }
    }

    /// A step says it by this name on a Mac too.
    package var isOnAMac: Bool {
        [.windowTop, .windowBottom, .windowTopLeft, .windowTopRight, .windowBottomLeft, .windowBottomRight].contains(self)
    }

    /// Whether a step may name it there. The shell of Linux has the first three, where the Start menu is the overview, and the places a Mac
    /// names too.
    package func isKnown(on system: HostSystem) -> Bool {
        system == .windows || isOnAMac
            || system == .linux && [.printScreen, .showDesktop, .startMenu, .closeWindow, .quitApp].contains(self)
    }

    /// It is done to a window or to the session, and no key goes out.
    public var isDoneWithoutKeys: Bool { pressedWithTheWindowsKey == nil }

    /// What has no key is told by what it does: "minimizar a janela".
    package func told(english: Bool) -> String {
        switch self {
        case .hideApp: english ? "hide the app" : "esconder o app"
        case .minimizeWindow: english ? "minimize the window" : "minimizar a janela"
        case .maximizeWindow: english ? "maximize the window" : "maximizar a janela"
        case .closeWindow: english ? "close the window" : "fechar a janela"
        case .quitApp: english ? "quit the app" : "encerrar o app"
        case .windowLeft: english ? "put the window on the left half of the screen" : "pôr a janela na metade esquerda da tela"
        case .windowRight: english ? "put the window on the right half of the screen" : "pôr a janela na metade direita da tela"
        case .windowTop: english ? "put the window on the top half of the screen" : "pôr a janela na metade de cima da tela"
        case .windowBottom: english ? "put the window on the bottom half of the screen" : "pôr a janela na metade de baixo da tela"
        case .windowTopLeft: english ? "put the window in the top left corner of the screen" : "pôr a janela no canto superior esquerdo da tela"
        case .windowTopRight: english ? "put the window in the top right corner of the screen" : "pôr a janela no canto superior direito da tela"
        case .windowBottomLeft: english ? "put the window in the bottom left corner of the screen" : "pôr a janela no canto inferior esquerdo da tela"
        case .windowBottomRight: english ? "put the window in the bottom right corner of the screen" : "pôr a janela no canto inferior direito da tela"
        case .lockScreen: english ? "lock the computer" : "bloquear o computador"
        case .printScreen, .showDesktop, .startMenu, .allWindows, .desktopLeft, .desktopRight, .searchWindows, .captureArea, .emojiPanel:
            KeyCombo(self).written(on: .windows, english: english)
        }
    }
}
