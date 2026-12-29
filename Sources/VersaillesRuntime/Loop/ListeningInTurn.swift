/// What came of asking to listen.
public enum ListeningStart: Sendable {
    case listens
    /// It could not, and the person was told why.
    case failed
    /// A request goes on, or did a moment ago (``SessionCoordinator/beginListening(locale:cutsARequest:)``).
    case inTheWay

    /// Listens as soon as no request is in the way. `open` tries it. `inTurn` is asked for when one is: it waits for its end, or tells
    /// the person, and is false when nobody waits. False: nothing is listening, and the person was told why, by `missed` if by nobody
    /// else.
    public static func inTurn(of session: () -> SessionCoordinator?, open: () async -> ListeningStart,
                              inTurn: (@escaping @Sendable () async -> Void) async -> Bool, missed: () -> Void) async -> Bool {
        var foundItOver = false
        while true {
            switch await open() {
            case .listens: return true
            case .failed: return false
            case .inTheWay: break
            }
            guard let session = session() else { return false }
            if await session.hasRequest {
                guard await inTurn({ await session.whenTheRequestEnds() }) else { return false }
            } else if foundItOver {
                missed()
                return false
            } else {
                // It ended between the two questions: once more is enough.
                foundItOver = true
            }
        }
    }
}
