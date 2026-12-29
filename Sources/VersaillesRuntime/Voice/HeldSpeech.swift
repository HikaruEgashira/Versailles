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
        /// Up to where retained speech was heard (never past `ends` while released).
        var until: UInt64 = 0
        /// Up to where the microphone was heard, even after release, so it can close once `ends` has passed.
        var heardUntil: UInt64 = 0
        /// Nothing heard after this was said with the shortcut held.
        var ends: UInt64?
        /// The next who listens to the requests does it for this.
        var isNext = false
        /// Between two presses the shortcut was up: the sound of the first may still arrive after the second began. All of them,
        /// for three quick presses in a row.
        var gaps: [Range<UInt64>] = []
        /// How long it was up between all of them.
        var up: UInt64 = 0

        mutating func hear(_ heard: [MicrophoneTail.Heard]) {
            for piece in heard.compactMap({ $0.since(from) }) {
                if piece.end > heardUntil { heardUntil = piece.end }
                // What is kept already is not kept twice: a piece that reaches back over it gives only its part after `until`.
                guard let fresh = piece.since(until) else { continue }
                let kept = ends.map(fresh.until) ?? fresh
                guard let kept, kept.end > until else { continue }
                until = kept.end
                if let last = pieces.last, last.chunk.format != kept.chunk.format { pieces.removeAll { $0.chunk.format != kept.chunk.format } }
                pieces += held(kept)
            }
        }
        /// `piece` without the time the shortcut was up in between: that sound is nobody's.
        func held(_ piece: MicrophoneTail.Heard) -> [MicrophoneTail.Heard] {
            var parts = [piece]
            for gap in gaps {
                parts = parts.flatMap { part -> [MicrophoneTail.Heard] in
                    guard part.end > gap.lowerBound, part.start < gap.upperBound else { return [part] }
                    return [part.until(gap.lowerBound), part.since(gap.upperBound)].compactMap(\.self)
                }
            }
            return parts
        }
    }

    private let lock = NSLock()
    /// Nil: nobody holds the shortcut, or somebody listens already.
    private var state: State?
    private var isLost = false
    /// How many times the hold was dropped, so a wait that outlived the drop knows it is over.
    private var drops: UInt64 = 0

    /// `before`: what was heard since the press, or just before it. Read with nothing else being heard.
    /// `follows`: what the press before left waiting stays, and this goes after it.
    func begin(follows: Bool = false, _ before: () -> (from: UInt64, heard: [MicrophoneTail.Heard])) {
        lock.withLock {
            // Its beginning is gone or dropped: the rest alone would be another request.
            if follows, isLost || state == nil { return }
            let (from, pieces) = before()
            var now = State(from: from)
            if follows, let first = state, let ends = first.ends {
                now = first
                // A quick second press reaches back over the end of the first.
                let gap = ends..<max(from, ends)
                (now.ends, now.gaps, now.up) = (nil, first.gaps + [gap], first.up + UInt64(gap.count))
                now.pieces = first.pieces.flatMap(now.held)
            }
            now.hear(pieces)
            (state, isLost) = (now, false)
        }
    }

    /// The press that went on with it was for something else: only what was said before waits.
    func goBack() {
        lock.withLock {
            guard var now = state, let gap = now.gaps.last else { return }
            (now.ends, now.gaps, now.up) = (gap.lowerBound, now.gaps.dropLast(), now.up - UInt64(gap.count))
            state = now
        }
    }

    /// It waited too long for its turn to be done without asking.
    func isLate(at moment: UInt64) -> Bool {
        lock.withLock { state?.ends.map { moment > $0 + UInt64(Self.secondsInLine) * 1_000_000_000 } ?? false }
    }

    func end(at moment: UInt64) { lock.withLock { state?.ends = moment } }
    func drop() { lock.withLock { (state, isLost) = (nil, false); drops &+= 1 } }
    func isNext(_ isNext: Bool) { lock.withLock { state?.isNext = isNext } }

    /// How many times the hold was dropped.
    var dropCount: UInt64 { lock.withLock { drops } }

    /// The next who listens to the requests hears only what was said before.
    var isOver: Bool { lock.withLock { state.map { $0.isNext && $0.ends != nil } ?? false } }
    /// It was too long to keep.
    var wasLost: Bool { lock.withLock { isLost } }
    var until: UInt64? { lock.withLock { state?.until } }
    /// The same, for somebody else who listens to the requests first: up to here it is not for them.
    var isKeptUntil: UInt64? { lock.withLock { state.flatMap { $0.isNext ? nil : $0.until } } }
    var wasLetGo: Bool { lock.withLock { state?.ends != nil } }
    /// The person is still talking, and nobody listens yet.
    var needsTheMicrophone: Bool { lock.withLock { state.map { state in state.ends.map { state.heardUntil < $0 } ?? true } ?? false } }

    func hear(_ heard: [MicrophoneTail.Heard]) {
        lock.withLock {
            // In its place: a copy of all that was said, at each piece, is work for nothing.
            state?.hear(heard)
            // Counted to what was heard: the sound of the release's last syllable is not kept, and it is not a second more.
            guard let now = state, let first = now.pieces.first, let last = now.pieces.last else { return }
            let end = now.ends.map { min(last.end, $0) } ?? last.end
            guard end > first.start + now.up + UInt64(Self.seconds) * 1_000_000_000 else { return }
            (state, isLost) = (nil, true)
        }
    }

    /// For who listens now, if it is their turn. `isWhole`: the shortcut is up, and nothing more is to be heard: no microphone is
    /// opened for it, even when nobody said anything.
    func take() -> (chunks: [AudioChunk], until: UInt64, isWhole: Bool)? {
        lock.withLock {
            guard let taken = state, taken.isNext else { return nil }
            state = nil
            let pieces = taken.ends.map { ends in taken.pieces.compactMap { $0.until(ends) } } ?? taken.pieces
            return (pieces.map(\.chunk), taken.until, taken.ends != nil)
        }
    }
}
