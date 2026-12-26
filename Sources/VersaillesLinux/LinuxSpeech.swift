import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What runs the voices, downloaded with them. Nil: the file is not the one this app knows, and nothing of it ran.
enum VoiceEngine {
    static func onnxruntime(in folder: URL) -> UnsafeMutableRawPointer? { library("libonnxruntime.so", in: folder) }

    /// It is made over the other one, and finds it already loaded.
    static func sherpa(in folder: URL) -> UnsafeMutableRawPointer? {
        onnxruntime(in: folder) == nil ? nil : library("libsherpa-onnx-c-api.so", in: folder)
    }

    private static func library(_ name: String, in folder: URL) -> UnsafeMutableRawPointer? {
        let library = WindowsVoiceModel.engineParts[name].flatMap { versailles_linux_library(nativePath(folder), name, $0) }
        if library == nil { WindowsTrace.log("voice engine: \(name) is not the one this app knows") }
        return library
    }
}

/// The recognizers and the voices of this computer.
enum LinuxSpeech {
    /// Why nothing was heard or said, and what to do, in the language of the person. Nil: the session says it in its own words.
    static func whyItFailed(_ error: any Error, preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        switch error {
        case let microphone as WindowsMicrophoneError:
            guard case let .unavailable(circumstances) = microphone else { return microphone.userMessage(preferredLanguages: preferredLanguages) }
            if circumstances == .unread, !hasSoundServer {
                return appText("O som do computador não respondeu. Tente de novo ou toque no atalho para digitar.",
                               "This computer's sound didn't respond. Try again or tap the shortcut to type.", preferredLanguages: preferredLanguages)
            }
            return circumstances.message(preferredLanguages: preferredLanguages, on: .linux)
        case let problem as VoiceProblem: return problem.message(preferredLanguages: preferredLanguages, on: .linux)
        case VersaillesError.permissionDenied(.microphone):
            return VoiceProblem.permissionMissing(.microphone).message(preferredLanguages: preferredLanguages, on: .linux)
        // It opened, and went away.
        case let VersaillesError.system("audio.input", code):
            if code == WindowsAudioInput.noSoundErrorCode { return WindowsMicrophoneError.noSound.userMessage(preferredLanguages: preferredLanguages) }
            return whyItFailed(WindowsMicrophoneError.unavailable(.current(errorCode: code, permissionsDenied: false)), preferredLanguages: preferredLanguages)
        default: return nil
        }
    }

    static var hasSoundServer: Bool { versailles_linux_has_sound_server() != 0 }
}

/// eSpeak NG under the name of Windows, for whoever has no other voice. Synthesized on a background queue into ~100 ms PCM16
/// mono chunks.
public final class WindowsSapiTextToSpeechProvider: TextToSpeechProvider, @unchecked Sendable {
    public let id = ProviderID(rawValue: "windows-sapi-tts")
    public let kind: ProviderKind = .textToSpeech
    public let displayName = "eSpeak NG"
    /// `.audioOutput` is not a Capability case; textToSpeech is the
    /// capability this provider satisfies.
    public let capabilities: Set<Capability> = [.textToSpeech]

    public init() {}

    public func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        _ = voice // SAPI voice selection by name is not exposed by the C ABI.
        return AsyncThrowingStream { continuation in
            DispatchQueue.global().async {
                var samples: UnsafeMutablePointer<Int16>?
                var sampleCount = 0
                var sampleRate: Int32 = 0
                let status = text.withCString { textPointer in
                    locale.withCString { localePointer in
                        versailles_win_sapi_synthesize(
                            textPointer,
                            locale.isEmpty ? nil : localePointer,
                            &samples,
                            &sampleCount,
                            &sampleRate
                        )
                    }
                }
                guard status == 0, let samples, sampleCount > 0, sampleRate > 0 else {
                    continuation.finish(throwing: VersaillesError.system(operation: "sapi.synthesize", code: Int32(status)))
                    return
                }
                defer { versailles_win_free(samples) }
                let format = AudioFormat(sampleRate: Double(sampleRate), channelCount: 1, encoding: .pcmInt16)
                let chunkSamples = max(1, Int(sampleRate) / 10) // ~100 ms per chunk
                var offset = 0
                while offset < sampleCount {
                    let count = min(chunkSamples, sampleCount - offset)
                    let data = Data(bytes: UnsafeRawPointer(samples.advanced(by: offset)), count: count * MemoryLayout<Int16>.size)
                    continuation.yield(AudioChunk(
                        format: format,
                        data: data,
                        hostTimeNanos: WindowsAudioInput.hostTimeNanos()
                    ))
                    offset += count
                }
                continuation.finish()
            }
        }
    }
}
