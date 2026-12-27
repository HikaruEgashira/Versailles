// PORT: an older form of `VersaillesWindows/WindowsSharedSupport.swift`, until Linux has what that one asks of the system.
import Foundation
import CWinNative
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

// What the files shared with the Mac layer (see `Package.swift`) ask of the system, under the names they use.

enum ShortcutTrace {
    static func log(_ message: String, level: LogLevel = .info, category: String = "") { WindowsTrace.log(message) }

    /// Off unless `Versailles.debug.logTranscripts` is set on this computer.
    static let transcripts = TranscriptDebugLog(
        isEnabled: { UserDefaults.standard.bool(forKey: TranscriptDebugLog.defaultsKey) },
        write: { WindowsTrace.log($0) }
    )

    static func describe(_ error: any Error) -> String {
        if let error = error as? VersaillesError {
            let mirror = Mirror(reflecting: error)
            return "VersaillesError.\(mirror.children.first?.label ?? String(describing: error))"
        }
        return String(describing: type(of: error))
    }
}

/// The part of Apple's lock that the shared files use.
final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State

    init(initialState: State) { state = initialState }

    func withLock<Result>(_ body: (inout State) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
}

/// Apple's serial queue that is also the executor of an actor, over a plain one.
final class DispatchSerialQueue: SerialExecutor {
    private let queue: DispatchQueue

    init(label: String, qos: DispatchQoS) { queue = DispatchQueue(label: label, qos: qos) }

    func async(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }
    func sync(_ work: () -> Void) { queue.sync(execute: work) }
    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }
    /// What `assumeIsolated` asks when the work was put on the queue directly and not by the actor.
    func checkIsolated() { dispatchPrecondition(condition: .onQueue(queue)) }
}

// MARK: - Safety gate


// MARK: - Sound

/// The volume of the outputs of this computer, by the name of each and of its port.
public struct SystemSoundOutput: SoundOutput {
    public init() {}

    public func outputToLower() -> String? { nativeString(versailles_win_default_output(1)) }
    public func currentOutput() -> String? { nativeString(versailles_win_default_output(0)) }

    public func volume(of output: String) -> Float? {
        let level = versailles_win_output_volume(output)
        return level >= 0 ? level : nil
    }

    public func setVolume(_ volume: Float, of output: String) -> Bool {
        versailles_win_set_output_volume(output, volume) != 0
    }

    public func isMuted(_ output: String) -> Bool { versailles_win_output_muted(output) != 0 }
    public func unmute(_ output: String) -> Bool { versailles_win_unmute_output(output) != 0 }
}

// MARK: - Browser history

