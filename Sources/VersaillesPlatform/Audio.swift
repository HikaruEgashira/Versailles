import Foundation
import VersaillesCore

/// Configuration for microphone input.
public struct AudioInputConfiguration: Hashable, Codable, Sendable {
    public var format: AudioFormat?
    public var voiceProcessing: Bool

    public init(format: AudioFormat? = nil, voiceProcessing: Bool) {
        self.format = format
        self.voiceProcessing = voiceProcessing
    }
}

/// Captured microphone input and its live level meter.
public protocol AudioInput: Sendable {
    /// Starts capture and returns audio chunks.
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error>
    /// Stops capture.
    func stop() async
    /// RMS input level in the range 0...1 for the listening animation.
    ///
    /// Every access returns a new independent broadcast stream. Implementations must not treat
    /// this property as a single-shot stream consumed by the first observer.
    var level: AsyncStream<Float> { get }
    /// How long after it was said a sound comes out of the open microphone, as the device tells it: a Bluetooth headset
    /// takes much longer than the microphone of the Mac. `AudioChunk.hostTimeNanos` is when it came out.
    var latency: Duration { get }
}

public extension AudioInput {
    var latency: Duration { .zero }
}

/// Plays streamed assistant audio.
public protocol AudioOutput: Sendable {
    /// Plays a stream of audio chunks until it finishes or is stopped.
    func play(_ chunks: AsyncThrowingStream<AudioChunk, Error>) async throws
    /// Stops playback immediately.
    func stop() async
    /// Whether audio is currently playing.
    var isPlaying: Bool { get async }
}

/// Takes the sound of the computer away while a question waits: what the microphone hears then was said in the room.
public enum SoundSilence: Hashable, Sendable {
    case silent
    /// Left alone: somebody is on a call.
    case inACall
    /// The output has no volume to lower, or the system does not say what plays.
    case impossible
}

public protocol SoundSilencing: Sendable {
    /// Returns once nothing comes out of it, or with the sound as it was. Asked again for the same `question`, it is for an output
    /// that came into use since: one raised again meanwhile is as the person wants it.
    func silence(for question: UUID) async -> SoundSilence
    /// The sound back as it was; nothing when it was not taken for `question`.
    func giveBack(after question: UUID) async
}

/// How loud one output of the machine is.
public struct SoundLevel: Hashable, Sendable {
    public var output: String
    /// From 0 to 1.
    public var volume: Float
    public var isMuted: Bool

    public init(output: String, volume: Float, isMuted: Bool) {
        self.output = output
        self.volume = volume
        self.isMuted = isMuted
    }
}

/// Tells how loud the output in use is, and puts it back there: the keys that change it stop at the ends, so as many presses the other way
/// may not.
public protocol SoundLevelKeeping: Sendable {
    /// Nil when there is no output, or it has no volume of its own.
    func level() async -> SoundLevel?
    /// Only while the output is still as `left`: a volume or a mute changed since is the person's choice, and stays. False then.
    func restore(_ level: SoundLevel, from left: SoundLevel) async -> Bool
}

/// Whether the machine is playing sound that is not the assistant's.
public protocol MediaPlaybackProbing: Sendable {
    /// Whether there is something to pause, the sign asked for before the system's play/pause key, which toggles: calls
    /// and games do not count. Nil when the system cannot say.
    func isAudioPlaying() async -> Bool?
    /// Whether any other process is sending audio out, calls and games included: then a voice in the microphone may
    /// have come out of this machine. Not what is known to be silent: a muted output, or an open one measured to play
    /// nothing. Nil when the system cannot say.
    func isAnySoundPlaying() async -> Bool?
    /// Whether what plays is somebody on a call, who hears what is asked here and may answer it. Nil when the system
    /// cannot say.
    func isInACall() async -> Bool?
}

public extension MediaPlaybackProbing {
    func isInACall() async -> Bool? { nil }
}
