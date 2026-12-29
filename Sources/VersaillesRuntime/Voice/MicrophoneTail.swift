import Foundation
import VersaillesCore
import VersaillesPlatform

/// The last seconds heard by whichever of our microphones is open, so that the next one starts where that one was.
///
/// Opening a microphone takes a moment, and people do not wait for it. When one of ours is already open, it goes on until
/// the next gives its first sound, and whoever listens to the next one gets first what was heard before it, once.
///
/// - **Only in memory**, at most ``seconds`` (twice that while a call waits for who writes its request, or its beginning runs), and
///   forgotten when the last microphone closes with no other on the way.
/// - **Nothing opens here.** It keeps what an open microphone brings; it never asks for one.
/// - **One line of time.** The seam is found by the moment of the audio (`AudioChunk.hostTimeNanos`): what both
///   microphones heard goes on once, and the moments of the words stay right. With a hole in between there is no seam:
///   half a word is worse than none.
/// - **Nothing comes back.** Audio that somebody already read as a request (``begin(at:)``), and what was heard while the
///   assistant spoke or right after it (``assistantSpeaks(_:)``), is never handed on.
///
/// Any thread, the audio one included.
public final class MicrophoneTail: @unchecked Sendable {
    public enum Microphone: Hashable, Sendable {
        /// The one that waits for the name, and for the next request in the open window.
        case wake
        /// The one of a request, of an answer and of "pare".
        case request
    }

    /// One piece of audio, and whose it was.
    public struct Heard: Hashable, Sendable {
        public var chunk: AudioChunk
        public var level: Float
        public var microphone: Microphone

        /// The moment of its first sample; `AudioChunk.hostTimeNanos` is the one of its end.
        var start: UInt64 { chunk.hostTimeNanos - min(chunk.hostTimeNanos, UInt64(duration * 1e9)) }
        var end: UInt64 { chunk.hostTimeNanos }
        var duration: Double { WakePreRollBuffer.seconds(of: chunk) }

        /// Without what came before `moment`; nil when nothing is left.
        func since(_ moment: UInt64) -> Heard? {
            guard start < moment else { return self }
            guard end > moment else { return nil }
            let frameBytes = (chunk.format.encoding == .pcmInt16 ? 2 : 4) * max(1, chunk.format.channelCount)
            let frames = min(chunk.data.count / frameBytes, Int((Double(end - moment) / 1e9 * chunk.format.sampleRate).rounded()))
            guard frames > 0 else { return nil }
            var rest = self
            rest.chunk.data = Data(chunk.data.suffix(frames * frameBytes))
            return rest
        }

        /// Without what came after `moment`; nil when nothing is left.
        func until(_ moment: UInt64) -> Heard? {
            guard end > moment else { return self }
            guard start < moment else { return nil }
            var rest = self
            let after = since(moment)?.chunk.data.count ?? 0
            rest.chunk.data = Data(chunk.data.dropLast(after))
            rest.chunk.hostTimeNanos = moment
            return rest.chunk.data.isEmpty ? nil : rest
        }
    }

    /// How much is kept.
    public static let seconds = 4.0
    /// The same while a call, or a press (``isAwaited``), waits for who writes its request.
    static let secondsOfACall = 8.0
    /// Pieces that whoever listens may have waiting: all that is kept comes in one go, 10 ms each from some microphones.
    public static let piecesWaiting = 1024
    /// Who lets go of the shortcut with the last syllable still says it: in a real recording it faded within this.
    public static let afterTheRelease: Duration = .milliseconds(250)
    /// After the last word of the assistant the loudspeaker (or a Bluetooth headset) still plays for a moment.
    public static let afterSpeech: Duration = .milliseconds(400)
    /// The microphone before brings nothing more once the one that opens heard this much of its own audio with no news of it, and
    /// this much beyond how late that one comes. On a busy computer it may be seconds behind, and still have the first words.
    private static let patience = 0.3
    /// The same for "pare", which nothing holds back for long.
    private static let patienceToStop = 0.1
    /// The stamps shake with the load: up to this much between two microphones is no hole.
    private static let seam: UInt64 = 40_000_000
    /// Between two buffers of the same microphone, this much missing is audio that was lost.
    private static let lost: UInt64 = 250_000_000
    /// Between two readings of the sound of this Mac: in a quiet room, and with something heard, maybe a short video.
    private static let betweenReadings: (quiet: UInt64, heard: UInt64) = (1_000_000_000, 200_000_000)
    private static let heardLevel: Float = 0.012

    private struct State {
        var isKept = false
        /// Whose audio the line goes on with.
        var owner: Microphone?
        /// The microphone that opens, until its audio follows the line.
        var joining: Microphone?
        /// What it already heard.
        var aside: [Heard] = []
        var line: [Heard] = []
        /// Up to where the owner was heard, kept in the line or not.
        var heardUntil: UInt64 = 0
        /// How long after it was heard the owner's last sound came, in seconds.
        var late = 0.0
        /// How much of its own the microphone that joins had heard by then.
        var asideAtTheLast = 0.0
        /// Nothing from before this is handed on.
        var begins: UInt64 = 0
        /// What came after this waits longer.
        var held: UInt64?
        /// The same, until the listening for the name opens again.
        var rest: UInt64?
        /// The start of a call of which only the name was written, for whoever opens for it to hear again.
        var offered: UInt64?
        /// Where the call to be heard again ends, until the request's microphone gives its first sound; and whether that sound
        /// had the call.
        var callEnd: UInt64?
        var gaveTheCall = false
        /// The shortcut is down, or was, and nobody listened yet; and when it came up.
        var isPressed = false
        var ends: UInt64?
        var releasedAt: UInt64?
        /// When the last press reached the app, on ``now``. Its own stamp may be older: the keys may be told late.
        var toldAt: UInt64 = 0
        /// The same moment, for the request that is listened to now.
        var limit: UInt64?
        /// Where the last microphone that joined took over: what it heard before that was given already.
        var seam: UInt64 = 0
        /// Who listens next only looks for "pare".
        var isToStop = false
        /// The microphone that joins was open already, and somebody else listened to it.
        var changesHands = false
        /// Nor is it for what is said with the shortcut, which still waits for its turn.
        var leavesThePress = false
        var repliesPlaying = 0
        var quietAt: UInt64 = 0
        var waiting: [AsyncStream<Void>.Continuation] = []
        /// Whether this Mac played sound, with the moment each reading was asked for. Nil: it could not tell.
        var sounds: [(at: UInt64, playing: Bool?)] = []
        var lastReading: UInt64?
    }

    private let lock = NSLock()
    private var state = State()
    private let now: @Sendable () -> UInt64
    private let latency: @Sendable () -> Duration
    private let soundPlaying: (@Sendable () async -> Bool?)?

    /// `now`: on the clock of `AudioChunk.hostTimeNanos`. `soundPlaying`: read about once a second while a microphone hears
    /// what only this line keeps, for whoever reads the words later. `latency`: ``AudioInput/latency`` of the shortcut's.
    public init(now: @escaping @Sendable () -> UInt64, latency: @escaping @Sendable () -> Duration = { .zero },
                soundPlaying: (@Sendable () async -> Bool?)? = nil) {
        self.now = now
        self.latency = latency
        self.soundPlaying = soundPlaying
    }

    private func withState<T>(_ body: (inout State) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&state)
    }

    // MARK: - What may be handed on

    /// Whether a microphone may open right after another: with "Acionar pela voz" on. Off, nothing is kept for it.
    public var isKept: Bool { withState { $0.isKept } }

    public func keep(_ keeps: Bool) {
        withState { state in
            state.isKept = keeps
            if !keeps, state.joining == nil { Self.forget(&state) }
        }
    }

    /// What was heard before `moment` (nil: now) is somebody's already.
    public func begin(at moment: UInt64? = nil) {
        let moment = moment ?? now()
        withState {
            $0.begins = max($0.begins, moment)
            ($0.held, $0.offered) = (nil, nil)
            // A call that ended is given away again once its request is done: what follows it is still to be heard.
            if let rest = $0.rest, moment > rest { $0.rest = nil }
        }
    }

    /// Somebody is about to say what was heard since `moment`: all of it is kept until then.
    func hold(since moment: UInt64) { withState { $0.held = moment } }
    func letGo() { withState { ($0.held, $0.offered) = (nil, nil) } }

    /// What was heard until `moment` runs already, and the person may go on: the rest is kept as long for the window that opens next,
    /// also while "pare" is listened for. An app that was closed takes a while to open.
    func keepTheRest(since moment: UInt64) { withState { $0.rest = moment } }

    /// ``begin(at:)`` for a call. `call`: its start, when nobody wrote all of it; true when it is all here still. Only who
    /// opens for this call hears it again (``hearTheCallAgain()``), and not a shortcut pressed meanwhile.
    func begin(at moment: UInt64, offering call: UInt64?) -> Bool {
        withState { state in
            state.begins = max(state.begins, moment)
            (state.held, state.offered, state.rest) = (nil, nil, nil)
            guard let call, state.isKept, call >= state.quietAt, let first = state.line.first,
                  first.start <= call + Self.seam else { return false }
            (state.held, state.offered) = (call, call)
            return true
        }
    }

    /// Whether there is one to hear again.
    public var offersACall: Bool { withState { $0.offered != nil } }

    /// The app opened for the call: its request's microphone starts just before the name.
    public func hearTheCallAgain() {
        withState { state in
            guard let start = state.offered else { return }
            (state.callEnd, state.gaveTheCall) = (state.begins, false)
            state.begins = start
            state.offered = nil
        }
    }

    /// Whether the request's microphone started inside the call of ``hearTheCallAgain()``. Its sound may be gone: a hole between
    /// the microphones, the one of the name closed before, a reply played meanwhile.
    public var gaveTheCall: Bool { withState { $0.gaveTheCall } }

    /// The shortcut went down: people start to speak with the key, and some a moment before.
    public func beginAtThePress(at stamp: UInt64? = nil) {
        let moment = stamp ?? now()
        begin(at: moment - min(moment, 150_000_000))
        let toldAt = now()
        withState { ($0.isPressed, $0.ends, $0.releasedAt, $0.toldAt) = (true, nil, nil, toldAt) }
    }

    /// The shortcut came up. Who listens for what was said with it, if not ready yet, gets nothing said after it.
    public func endAtTheRelease(at stamp: UInt64? = nil) {
        let released = stamp ?? now(), ends = end(ofAReleaseAt: released)
        withState {
            $0.releasedAt = released
            if $0.isPressed { $0.ends = ends }
        }
    }

    /// What was heard since the press, or just before it, by the microphone that is open.
    func sinceThePress() -> (from: UInt64, heard: [Heard]) {
        withState { state in (state.begins, state.line.compactMap { $0.since(state.begins) }) }
    }
    /// Nothing heard after this was said with the shortcut held; nil while it is down.
    var endOfThePress: UInt64? { releasedAt.map(end(ofAReleaseAt:)) }
    private func end(ofAReleaseAt moment: UInt64) -> UInt64 { moment + UInt64((Self.afterTheRelease + latency()) / .nanoseconds(1)) }

    /// When the shortcut came up; nil while it is down.
    public var releasedAt: UInt64? { withState { $0.releasedAt } }

    /// A reply starts to play, or ended. What is heard meanwhile is the reply.
    public func assistantSpeaks(_ speaks: Bool) {
        let moment = now()
        withState { state in
            state.repliesPlaying = max(0, state.repliesPlaying + (speaks ? 1 : -1))
            state.quietAt = moment + UInt64(Self.afterSpeech / .nanoseconds(1))
            state.line = []
        }
    }

    /// Whether the assistant speaks, or did a moment ago.
    public var isHearingTheAssistant: Bool {
        let moment = now()
        return withState { $0.repliesPlaying > 0 || moment < $0.quietAt }
    }

    /// The shortcut or the button was pressed and nobody listened yet, for ``secondsOfACall`` at most: a slow computer, or a keyring
    /// that takes its time. What was said with it is only here, and the microphone that heard it stays open.
    var isAwaited: Bool {
        let moment = now()
        return withState { $0.isPressed && moment < $0.toldAt + UInt64(Self.secondsOfACall * 1e9) }
    }

    // MARK: - The microphones

    /// `microphone` is about to open, or somebody else starts to listen to it (`changesHands`). `toStop`: only for "pare", which is
    /// worth hearing even with a hole after it.
    public func opening(_ microphone: Microphone, toStop: Bool = false, changesHands: Bool = false, leavesThePress: Bool = false) {
        withState { state in
            state.joining = microphone
            state.isToStop = toStop
            state.changesHands = changesHands
            state.leavesThePress = leavesThePress
            if microphone == .request { state.limit = nil }
            state.aside = []
            state.asideAtTheLast = 0
        }
    }

    /// `microphone` closed. Returns what it heard and still waited for the one before it.
    @discardableResult
    public func closed(_ microphone: Microphone) -> [Heard] {
        let (left, waiting) = withState { state -> ([Heard], [AsyncStream<Void>.Continuation]) in
            var left: [Heard] = [], waiting: [AsyncStream<Void>.Continuation] = []
            if state.joining == microphone, state.aside.isEmpty, state.owner != microphone {
                // It never opened: the one before goes on.
                state.joining = nil
                waiting = Self.joined(&state)
            } else if state.joining == microphone {
                left = join(microphone, keeps: false, isRead: true, in: &state)
                waiting = Self.joined(&state)
            }
            if state.owner == microphone {
                state.owner = nil
            }
            if state.owner == nil, state.joining == nil { Self.forget(&state) }
            return (left, waiting)
        }
        waiting.forEach { $0.finish() }
        return left
    }

    /// Takes what an open microphone heard and returns what whoever listens to it gets now: the same, or, when it just
    /// opened, first what came before it. `keeps`: the line goes on with it. `isRead`: somebody reads it now.
    public func take(_ chunk: AudioChunk, level: Float, from microphone: Microphone, keeps: Bool, isRead: Bool = true) -> [Heard] {
        let heard = Heard(chunk: chunk, level: level, microphone: microphone), moment = now()
        let late = moment > heard.end ? Double(moment - heard.end) / 1e9 : 0
        let (given, waiting, reads) = withState { state -> ([Heard], [AsyncStream<Void>.Continuation], Bool) in
            if state.joining == microphone {
                state.aside.append(heard)
                guard mayJoin(microphone, state) else { return ([], [], false) }
                let given = join(microphone, keeps: keeps, isRead: isRead, in: &state)
                state.late = late
                return (given, Self.joined(&state), false)
            }
            if state.owner == nil { state.owner = microphone }
            // The one before, after the next took its place.
            guard state.owner == microphone else { return (isRead ? [heard] : [], [], false) }
            guard let heard = heard.since(state.seam) else { return ([], [], false) }
            state.heardUntil = heard.end
            state.late = late
            state.asideAtTheLast = Self.seconds(of: state.aside)
            if keeps { Self.append(heard, to: &state) }
            // The listening for the name reads the sound itself.
            let reads = keeps && !(isRead && microphone == .wake) && Self.isTimeToRead(heard, &state)
            // The end of a reply is never the start of what the open window hears.
            let given = microphone == .wake ? heard.since(state.quietAt) : state.limit.map(heard.until) ?? heard
            return (given.map { [$0] } ?? [], [], reads)
        }
        waiting.forEach { $0.finish() }
        if reads { readSound(at: heard.end) }
        return given
    }

    /// Whether the line goes on with `microphone`.
    public func goesOn(with microphone: Microphone) -> Bool {
        withState { $0.owner == microphone && $0.joining == nil }
    }

    /// The next one is open and hears already, and still waits for what `microphone` brings.
    func waits(for microphone: Microphone) -> Bool {
        withState { state in
            guard let joining = state.joining, state.owner == microphone else { return false }
            return !mayJoin(joining, state)
        }
    }

    /// Returns once the audio of the microphone that opens follows the line: the one before it may close.
    public func joined() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let waits = withState { state -> Bool in
            guard state.joining != nil else { return false }
            state.waiting.append(continuation)
            return true
        }
        guard waits else { return }
        for await _ in stream {}
    }

    // MARK: - Sound of this Mac

    /// Whether this Mac may have played sound since `moment`, as far as was read while only this line listened.
    public func mayHaveSounded(since moment: UInt64) -> Bool {
        withState { state in
            let since = state.sounds.filter { $0.at >= moment }
            return since.isEmpty || since.contains { $0.playing != false }
        }
    }

    private static func isTimeToRead(_ heard: Heard, _ state: inout State) -> Bool {
        let moment = heard.end, interval = heard.level < heardLevel ? betweenReadings.quiet : betweenReadings.heard
        if let last = state.lastReading, moment < last + interval, moment >= last { return false }
        state.lastReading = moment
        return true
    }

    private func readSound(at moment: UInt64) {
        guard let soundPlaying else { return }
        Task { [weak self] in
            let playing = await soundPlaying()
            self?.withState { state in
                state.sounds.append((moment, playing))
                if state.sounds.count > 32 { state.sounds.removeFirst() }
            }
        }
    }

    // MARK: - The line, with the lock held

    private static func forget(_ state: inout State) {
        state.line = []
        state.aside = []
        (state.held, state.offered, state.rest) = (nil, nil, nil)
    }

    private static func joined(_ state: inout State) -> [AsyncStream<Void>.Continuation] {
        defer { state.waiting = [] }
        return state.waiting
    }

    /// The microphone before has to reach the first sound of this one, unless it closed or gives nothing more.
    private func mayJoin(_ microphone: Microphone, _ state: State) -> Bool {
        guard let first = state.aside.first, let owner = state.owner, owner != microphone,
              let reached = Self.reached(state), reached < first.start else { return true }
        let own = Self.seconds(of: state.aside)
        if state.isToStop { return own >= Self.patienceToStop }
        return own >= Self.patience + max(state.late, state.asideAtTheLast)
    }

    private static func seconds(of heard: [Heard]) -> Double { heard.reduce(0) { $0 + $1.duration } }

    /// Up to where the microphone before has nothing more to give; nil when all it brings is for nobody. The line is empty right
    /// after a request, whose words are not kept, and what is said next may still be on its way.
    private static func reached(_ state: State) -> UInt64? {
        if let last = state.line.last { return last.end }
        guard state.isKept, state.repliesPlaying == 0 else { return nil }
        return max(state.heardUntil, state.begins, state.quietAt)
    }

    private func join(_ microphone: Microphone, keeps: Bool, isRead: Bool, in state: inout State) -> [Heard] {
        let begins = max(state.begins, state.quietAt)
        var before: [Heard] = [], own = state.aside
        state.seam = 0
        if state.owner == microphone {
            before = state.line.compactMap { $0.since(begins) }
        } else if let last = state.line.last, let first = own.first, last.chunk.format == first.chunk.format,
                  state.isToStop || first.start <= last.end + Self.seam {
            before = state.line.compactMap { $0.since(begins) }
            own = own.compactMap { $0.since(last.end) }
            state.seam = last.end
        }
        // What somebody read already may still be on its way, on a busy computer: it is nobody's, as what is in the line.
        if state.changesHands {
            own = own.compactMap { $0.since(state.begins) }
            state.seam = max(state.seam, state.begins)
        }
        // The shortcut's own microphone gives all it hears, as always; the one of the window never the end of a reply.
        if microphone == .wake { own = own.compactMap { $0.since(begins) } }
        state.joining = nil
        state.aside = []
        state.owner = microphone
        state.heardUntil = own.last?.end ?? state.heardUntil
        state.line = []
        if keeps { (before + own).forEach { Self.append($0, to: &state) } }
        if microphone == .wake { state.rest = nil }
        // Opened ahead, with nobody listening yet, the release is still to come.
        guard isRead else { return before + own }
        (state.held, state.offered) = (nil, nil)
        if microphone == .request, let callEnd = state.callEnd {
            state.gaveTheCall = (before + own).first.map { $0.start < callEnd } ?? false
            state.callEnd = nil
        }
        guard !state.leavesThePress else { return before + own }
        let ends = state.ends
        (state.isPressed, state.ends) = (false, nil)
        // A release from before the call that opened this one is not its own.
        guard microphone == .request, let ends, ends > state.begins else { return before + own }
        state.limit = ends
        return (before + own).compactMap { $0.until(ends) }
    }

    private static func append(_ heard: Heard, to state: inout State) {
        guard state.repliesPlaying == 0, let heard = heard.since(state.quietAt) else { return }
        // A press that waits for who listens: all that was said with it is kept, and what came after the release, which nobody gets,
        // pushes none of it out.
        let pressed = state.isPressed && heard.microphone == .request
        if pressed, let ends = state.ends, heard.start >= ends { return }
        // A hole: what came before it can no longer be followed.
        if let last = state.line.last, heard.start > last.end + lost || heard.chunk.format != last.chunk.format { state.line = [] }
        state.line.append(heard)
        while let first = state.line.first, heard.end > first.end + UInt64(seconds * 1e9) {
            if let held = state.held ?? state.rest ?? (pressed ? state.begins : nil), first.end > held, heard.end <= first.end + UInt64(secondsOfACall * 1e9) { break }
            state.line.removeFirst()
        }
    }
}

/// The loudspeakers, telling the ``MicrophoneTail`` when the assistant speaks: its own voice is never a request.
public struct AssistantSpeakers: AudioOutput {
    private let base: any AudioOutput
    private let tail: MicrophoneTail

    public init(_ base: any AudioOutput, tail: MicrophoneTail) {
        self.base = base
        self.tail = tail
    }

    public func play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws {
        tail.assistantSpeaks(true)
        defer { tail.assistantSpeaks(false) }
        try await base.play(chunks)
    }

    public func stop() async { await base.stop() }
    public var isPlaying: Bool { get async { await base.isPlaying } }
}
