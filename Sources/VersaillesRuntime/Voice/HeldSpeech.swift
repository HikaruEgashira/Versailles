import Foundation
import VersaillesCore
import VersaillesPlatform

/// What is said with the shortcut held, from the press until somebody listens to it. Nearly always that is a moment later. While the
/// request before still ends it may be much later, and meanwhile the line of the ``MicrophoneTail`` is cut by whoever else listens.
///
/// Only in memory, at most ``seconds`` of it, and only for the request of that press: a question asked meanwhile is not answered by
/// what was said before it.
final class HeldSpeech: @unchecked Sendable {
    /// Longer than this it is given up, all of it: with its beginning cut off it would be another request.
    static let seconds = 120
    /// Let go longer ago than this, the person may not want it any more: it is asked about before it is done (``LateRequest``).
    static let secondsInLine = 30

    private struct State {
        var pieces: [MicrophoneTail.Heard] = []
        /// Just before the press. What still arrives from before that was said to somebody else.
        var from: UInt64 = 0
        /// Up to where it was heard.
        var until: UInt64 = 0
        /// Nothing heard after this was said with the shortcut held.
        var ends: UInt64?
        /// The next who listens to the requests does it for this.
        var isNext = false
        /// Of a press after one that said nothing.
        var isAgain = false
        /// Between the last two presses the shortcut was up. The sound of the first may still arrive after the second began.
        var gap: Range<UInt64>?
        /// How long it was up between all of them.
        var up: UInt64 = 0

        mutating func hear(_ heard: [MicrophoneTail.Heard]) {
            for piece in heard.compactMap({ $0.since(from) }) where piece.end > until {
                until = piece.end
                if let last = pieces.last, last.chunk.format != piece.chunk.format { pieces.removeAll { $0.chunk.format != piece.chunk.format } }
                pieces += held(piece)
            }
        }
        func held(_ piece: MicrophoneTail.Heard) -> [MicrophoneTail.Heard] {
            guard let gap, piece.end > gap.lowerBound, piece.start < gap.upperBound else { return [piece] }
            return [piece.until(gap.lowerBound), piece.since(gap.upperBound)].compactMap(\.self)
        }
    }

    private let lock = NSLock()
    /// Nil: nobody holds the shortcut, or somebody listens already.
    private var state: State?
    private var isLost = false

    /// `before`: what was heard since the press, or just before it. Read with nothing else being heard.
    /// `follows`: what the press before left waiting stays, and this goes after it. `again`: nothing of it stays, but whoever was already
    /// told to listen to it comes for this one.
    func begin(follows: Bool = false, again: Bool = false, _ before: () -> (from: UInt64, heard: [MicrophoneTail.Heard])) {
        lock.withLock {
            // Its beginning is gone: the rest alone would be another request.
            if follows, isLost { return }
            let (from, pieces) = before()
            var now = State(from: from)
            (now.isNext, now.isAgain) = (again && state?.isNext == true, again)
            if follows, let first = state, let ends = first.ends {
                now = first
                // A quick second press reaches back over the end of the first.
                let gap = ends..<max(from, ends)
                (now.ends, now.gap, now.up) = (nil, gap, first.up + UInt64(gap.count))
                now.pieces = first.pieces.flatMap(now.held)
            }
            now.hear(pieces)
            (state, isLost) = (now, false)
        }
    }

    /// The press that went on with it was for something else: only what was said before waits.
    func goBack() {
        lock.withLock {
            guard var now = state, let gap = now.gap else { return }
            (now.ends, now.gap, now.up) = (gap.lowerBound, nil, now.up - UInt64(gap.count))
            state = now
        }
    }

    /// It waited too long for its turn to be done without asking.
    func isLate(at moment: UInt64) -> Bool {
        lock.withLock { state?.ends.map { moment > $0 + UInt64(Self.secondsInLine) * 1_000_000_000 } ?? false }
    }

    func end(at moment: UInt64) { lock.withLock { state?.ends = moment } }
    func drop() { lock.withLock { (state, isLost) = (nil, false) } }
    func isNext(_ isNext: Bool) { lock.withLock { state?.isNext = isNext } }

    /// The next who listens to the requests hears only what was said before.
    var isOver: Bool { lock.withLock { state.map { $0.isNext && $0.ends != nil } ?? false } }
    /// It was too long to keep.
    var wasLost: Bool { lock.withLock { isLost } }
    var until: UInt64? { lock.withLock { state?.until } }
    /// The same, for somebody else who listens to the requests first: up to here it is not for them.
    var isKeptUntil: UInt64? { lock.withLock { state.flatMap { $0.isNext ? nil : $0.until } } }
    /// Whoever was told to listen came for the press before, and nobody was told of this one.
    var isMissed: Bool { lock.withLock { state.map { $0.isAgain && !$0.isNext } ?? false } }
    var wasLetGo: Bool { lock.withLock { state?.ends != nil } }
    /// The person is still talking, and nobody listens yet.
    var needsTheMicrophone: Bool { lock.withLock { state.map { state in state.ends.map { state.until < $0 } ?? true } ?? false } }

    func hear(_ heard: [MicrophoneTail.Heard]) {
        lock.withLock {
            // In its place: a copy of all that was said, at each piece, is work for nothing.
            state?.hear(heard)
            guard let now = state, let first = now.pieces.first, now.until > first.start + now.up + UInt64(Self.seconds) * 1_000_000_000 else { return }
            (state, isLost) = (nil, true)
        }
    }

    /// For who listens now, if it is their turn. `isWhole`: the shortcut is up, and nothing more is to be heard.
    func take() -> (chunks: [AudioChunk], until: UInt64, isWhole: Bool)? {
        lock.withLock {
            guard let taken = state, taken.isNext else { return nil }
            state = nil
            let pieces = taken.ends.map { ends in taken.pieces.compactMap { $0.until(ends) } } ?? taken.pieces
            return (pieces.map(\.chunk), taken.until, taken.ends != nil && !pieces.isEmpty)
        }
    }
}
