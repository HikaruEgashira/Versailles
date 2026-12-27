import VersaillesPlatform

/// What is playing on this computer, for "pausa" and "continua".
struct LinuxMedia: MediaPlaybackProbing {
    private let sound = CoreAudioPlaybackProbe()
    /// The one the microphone goes by, so that a question and its answer agree on whether the room was quiet.
    let soundPlaying: @Sendable () -> Bool?
    let inACall: @Sendable () -> Bool?

    func isAudioPlaying() async -> Bool? { await sound.isAudioPlaying() }
    func isAnySoundPlaying() async -> Bool? { soundPlaying() }
    func isInACall() async -> Bool? { inACall() }
}
