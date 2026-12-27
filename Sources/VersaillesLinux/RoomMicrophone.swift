import CWinNative
import Foundation

/// The microphone, open once for all who listen: the name, a request, "pare". What the computer plays is taken out of it by what
/// was learned of the room, and that is lost when it opens again: a film would be heard for a second after each name.
///
/// When the person chooses another microphone, or unplugs this one, it goes on with the other and nobody has to open it again.
final class RoomMicrophone: @unchecked Sendable {
    static let shared = RoomMicrophone()

    typealias Handle = NativeMicrophone.Handle

    /// The calls that open the real one. A test puts its own in their place.
    struct Device: Sendable {
        var start: @Sendable (versailles_linux_audio_calls, UnsafeMutableRawPointer) -> Handle? = { calls, context in
            withUnsafePointer(to: calls) { versailles_linux_audio_input_start($0, context) }
        }
        var latency: @Sendable (Handle) -> Int64 = { versailles_win_audio_input_latency($0) }
        var isMuted: @Sendable (Handle) -> Bool = { versailles_linux_audio_input_is_muted($0) != 0 }
        var stop: @Sendable (Handle) -> Void = { versailles_win_audio_input_stop($0) }
    }

    private struct Listener {
        let onChunk: versailles_win_audio_chunk_callback, onError: versailles_win_audio_error_callback, context: UnsafeMutableRawPointer
    }

    /// From when the real one opens to when it closes. What it tells comes from its thread.
    private final class Opening: @unchecked Sendable {
        let played = PlayedSound()
        /// Guarded by the lock of the room, as who holds it to the end.
        var handle: Handle?
        /// Held while they are told: who stopped is never told again.
        private let state = NSCondition()
        private var listeners: [Handle: Listener] = [:]
        private var result: NativeMicrophone.OpenResult?
        private var isOver = false, holdsSound = false, told: UInt64 = 0

        /// False: it ended, and hears nobody any more.
        func join(_ listener: Listener, as id: Handle) -> Bool {
            state.withLock {
                if !isOver { listeners[id] = listener }
                return !isOver
            }
        }

        func leave(_ id: Handle) { state.withLock { _ = listeners.removeValue(forKey: id) } }

        func opened() {
            state.withLock {
                result = result ?? .opened
                state.broadcast()
            }
        }

        func waitOpen(until limit: Date) -> NativeMicrophone.OpenResult {
            state.withLock {
                while result == nil, state.wait(until: limit) {}
                return result ?? .timedOut
            }
        }

        func hear(_ heard: UnsafePointer<Int16>, _ reference: (left: [Float], right: [Float])?, volume: Float, loudspeaker: Int, comesOut: Bool,
                  elsewhere: Bool, endedAt: UInt64) {
            let out = played.take(UnsafeBufferPointer(start: heard, count: PlayedSound.block), reference: reference, volume: volume,
                                  loudspeaker: loudspeaker, comesOut: comesOut, elsewhere: elsewhere, endedAt: endedAt)
            tell(out, holdsSound: loudspeaker != 0)
        }

        private func tell(_ sound: (samples: [Float], endedAt: UInt64), holdsSound: Bool) {
            let words = sound.samples.map { Int16(max(-32_768, min(32_767, $0 * 32_768))) }, level = CleanSpeech.rms(sound.samples)
            state.withLock {
                self.holdsSound = holdsSound
                guard !words.isEmpty else { return }
                told = sound.endedAt
                for listener in listeners.values { listener.onChunk(words, words.count, level, 16_000, 1, sound.endedAt, listener.context) }
                state.broadcast()
            }
        }

        /// While something plays, what was heard waits for it here. Who goes away first gets what was heard until `moment`.
        func waitForWhatWasHeard(until moment: UInt64, limit: Date) {
            state.withLock { while holdsSound, !isOver, told < moment, state.wait(until: limit) {} }
        }

        func end(_ code: Int32) {
            tell(played.finish(), holdsSound: false)
            state.withLock {
                isOver = true
                result = result ?? .failed(code: code, hresult: 0)
                if code != Int32(VERSAILLES_WIN_AUDIO_ERR_NONE) { for listener in listeners.values { listener.onError(code, nil, listener.context) } }
                state.broadcast()
            }
        }
    }

    private let device: Device
    private let lock = NSLock()
    /// The last one, and who listens to it or to the ones before it.
    private var opening: Opening?
    private var openings: [Handle: Opening] = [:]
    private var handles = 0

    init(_ device: Device = Device()) { self.device = device }

    /// Of the last one that opened, still there after it closed: words are asked for a moment after they were said.
    var played: PlayedSound? { lock.withLock { opening }?.played }

    func start(rate: Int32, channels: Int32, onChunk: versailles_win_audio_chunk_callback, onError: versailles_win_audio_error_callback,
               context: UnsafeMutableRawPointer) -> Handle? {
        // The only sound the canceller knows, and the only one asked for here.
        guard rate == 16_000, channels == 1 else { return nil }
        let listener = Listener(onChunk: onChunk, onError: onError, context: context)
        return lock.withLock {
            handles += 1
            guard let id = Handle(bitPattern: handles) else { return nil }
            if let opening, opening.handle != nil, opening.join(listener, as: id) {
                openings[id] = opening
                return id
            }
            let opening = Opening()
            _ = opening.join(listener, as: id)
            // Until `on_end`, which is the last it tells.
            let context = Unmanaged.passRetained(opening)
            guard let handle = device.start(Self.calls, context.toOpaque()) else {
                context.release()
                return nil
            }
            opening.handle = handle
            (self.opening, openings[id]) = (opening, opening)
            return id
        }
    }

    func waitOpen(_ handle: Handle, for limit: Duration, mayBeMuted: Bool) -> NativeMicrophone.OpenResult {
        guard let opening = lock.withLock({ openings[handle] }) else { return .timedOut }
        let result = opening.waitOpen(until: Date(timeIntervalSinceNow: limit / .seconds(1)))
        guard result == .opened, !mayBeMuted, lock.withLock({ opening.handle.map(device.isMuted) }) == true else { return result }
        return .failed(code: Int32(VERSAILLES_LINUX_AUDIO_ERR_MUTED), hresult: 0)
    }

    func latency(_ handle: Handle) -> Int64 { lock.withLock { openings[handle]?.handle.map(device.latency) ?? 0 } }

    /// What was heard until now still reaches who listened, and nothing once this returns. The last one to go closes the
    /// microphone, and waits for its thread.
    func stop(_ handle: Handle) {
        let now = WindowsAudioInput.hostTimeNanos()
        let (opening, last) = lock.withLock { () -> (Opening?, Handle?) in
            guard let opening = openings.removeValue(forKey: handle) else { return (nil, nil) }
            guard !openings.values.contains(where: { $0 === opening }) else { return (opening, nil) }
            defer { opening.handle = nil }
            return (opening, opening.handle)
        }
        guard let opening else { return }
        if let last { device.stop(last) } else { opening.waitForWhatWasHeard(until: now, limit: Date(timeIntervalSinceNow: 0.2)) }
        opening.leave(handle)
    }

    private static func opening(_ context: UnsafeMutableRawPointer) -> Opening { Unmanaged<Opening>.fromOpaque(context).takeUnretainedValue() }

    private static let calls = versailles_linux_audio_calls(
        on_open: { opening($0!).opened() },
        on_block: { heard, left, right, volume, loudspeaker, comesOut, elsewhere, endedAt, context in
            func block(_ samples: UnsafePointer<Float>) -> [Float] { Array(UnsafeBufferPointer(start: samples, count: PlayedSound.block)) }
            opening(context!).hear(heard!, left.flatMap { left in right.map { (block(left), block($0)) } }, volume: volume,
                                   loudspeaker: Int(loudspeaker), comesOut: comesOut != 0, elsewhere: elsewhere != 0, endedAt: endedAt)
        },
        on_moved: { lost, _ in WindowsTrace.log("microphone: another one, \(lost / 1_000_000) ms heard by neither") },
        on_end: { code, context in Unmanaged<Opening>.fromOpaque(context!).takeRetainedValue().end(code) })
}
