/// A place on the screen for a window: a half or a quarter of it. One name for each, the same on every system.
public enum WindowPlace: String, CaseIterable, Hashable, Sendable {
    case left, right, top, bottom, topLeft, topRight, bottomLeft, bottomRight

    private enum Side { case near, far }

    /// Left or right, and top or bottom; nil where the window takes the whole of it.
    private var sides: (across: Side?, down: Side?) {
        switch self {
        case .left: (.near, nil)
        case .right: (.far, nil)
        case .top: (nil, .near)
        case .bottom: (nil, .far)
        case .topLeft: (.near, .near)
        case .topRight: (.far, .near)
        case .bottomLeft: (.near, .far)
        case .bottomRight: (.far, .far)
        }
    }

    init(isLeft: Bool, isTop: Bool) { self = isTop ? (isLeft ? .topLeft : .topRight) : (isLeft ? .bottomLeft : .bottomRight) }

    // MARK: - Where it is

    /// Where the window goes. `area`: the screen without what the system keeps for itself (menu bar, Dock, taskbar), its origin at the top left.
    public func frame(in area: Rect) -> Rect {
        let sides = sides
        let across = Self.part(sides.across, of: area.minX, area.size.width), down = Self.part(sides.down, of: area.minY, area.size.height)
        return Rect(x: across.start, y: down.start, width: across.length, height: down.length)
    }

    /// The same for a window that ends with a size of its own, `size`: one that cannot be stretched, or gets no narrower than that. It leans on the
    /// edges it was asked for and stands in the middle of the others, as macOS leaves it, and its title bar never leaves `area`.
    public func frame(in area: Rect, keeping size: Size) -> Rect {
        let sides = sides
        func start(_ side: Side?, _ from: Double, _ length: Double, _ own: Double) -> Double {
            switch side {
            case .near: from
            case .far: max(from, from + length - own)
            case nil: max(from, from + ((length - own) / 2).rounded(.down))
            }
        }
        return Rect(x: start(sides.across, area.minX, area.size.width, size.width), y: start(sides.down, area.minY, area.size.height, size.height),
                    width: size.width, height: size.height)
    }

    /// Whether a window of this size can be in this place at all: one as large as `area` is on every edge of it, and in none of the places.
    public func isPossible(for size: Size, in area: Rect) -> Bool {
        let sides = sides
        return (sides.across == nil || size.width < area.size.width - 2) && (sides.down == nil || size.height < area.size.height - 2)
    }

    /// Whole points, and the two halves meet with nothing left between them.
    private static func part(_ side: Side?, of start: Double, _ length: Double) -> (start: Double, length: Double) {
        let half = (length / 2).rounded(.down)
        return switch side {
        case .near: (start, half)
        case .far: (start + half, length - half)
        case nil: (start, length)
        }
    }

    // MARK: - The step that puts a window there

    package var command: CommonCommand {
        switch self {
        case .left: .windowLeft
        case .right: .windowRight
        case .top: .windowTop
        case .bottom: .windowBottom
        case .topLeft: .windowTopLeft
        case .topRight: .windowTopRight
        case .bottomLeft: .windowBottomLeft
        case .bottomRight: .windowBottomRight
        }
    }

    package func keys(on system: HostSystem = .current) -> KeyCombo? { command.keys(on: system).first }

    package init?(_ keys: KeyCombo) {
        guard let place = Self.allCases.first(where: { place in HostSystem.allCases.contains { place.keys(on: $0) == keys } }) else { return nil }
        self = place
    }

    public init?(_ command: WindowsCommand) { self.init(KeyCombo(command)) }
}
