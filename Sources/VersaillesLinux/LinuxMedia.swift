import CWinNative
import Foundation
import VersaillesPlatform

/// What is playing on this computer.
struct LinuxMedia: MediaPlaybackProbing {
    func isAudioPlaying() async -> Bool? { await Self.aside { CoreAudioPlaybackProbe.isMediaPlaying(SoundProgram.all()) } }
    func isAnySoundPlaying() async -> Bool? { await Self.aside { CoreAudioPlaybackProbe.anotherProcessIsAudible() } }
    func isInACall() async -> Bool? { await Self.aside { CoreAudioPlaybackProbe.isInACall() } }

    /// A sound server that stopped is waited for: that holds up nobody else.
    private static func aside(_ ask: @escaping @Sendable () -> Bool?) async -> Bool? {
        await withCheckedContinuation { answer in DispatchQueue.global(qos: .userInitiated).async { answer.resume(returning: ask()) } }
    }
}

/// A stream that another program has open, as the sound server tells it.
struct SoundProgram: Sendable {
    var isCapturing = false
    /// Not paused.
    var isRunning = true
    /// More than silence, or nobody knows yet.
    var isSound = true
    /// Which of the two is known, by listening to it.
    var isMeasured = false
    /// Neither muted, nor at zero, nor in headphones.
    var isInTheRoom = true
    /// The sound of a click or of a notice, by its own word.
    var isWarning = false
    /// Nil for a program in a box, which knows only the number it has there.
    var pid: Int32?
    /// The Flatpak it runs in.
    var box: String?
    /// The name of its executable, and its own, as it says them.
    var binary: String?, name: String?
    /// What the system says of `pid`: its executable, and the application it was opened as.
    var path: String?, application: String?

    /// Every one but this app's, or nil when the sound server does not say.
    static func all() -> [SoundProgram]? {
        var found: [SoundProgram] = []
        let count = withUnsafeMutablePointer(to: &found) { list in
            versailles_linux_programs({ program, list in
                guard let program = program?.pointee, let list else { return }
                list.assumingMemoryBound(to: [SoundProgram].self).pointee.append(SoundProgram(program))
            }, list)
        }
        return count >= 0 ? found : nil
    }

    /// Whether the two may be of the same program: a browser may play in one process and hear in another. In doubt they are.
    func isSameProgram(as other: SoundProgram) -> Bool {
        if box != nil || other.box != nil { return box == other.box }
        func isShared<Value: Equatable>(_ one: Value?, _ another: Value?) -> Bool { one != nil && one == another }
        return isShared(pid, other.pid) || isShared(path, other.path) || isShared(application, other.application)
            || isShared(binary, other.binary) || isShared(name, other.name)
    }

    var isKnown: Bool { pid != nil || box != nil || binary != nil || name != nil }

    /// Whether people talk to each other in it.
    var isForCalls: Bool {
        [box, binary, name, path.map(executableStem(ofPath:))].contains {
            $0?.lowercased().split { !$0.isLetter && !$0.isNumber }.contains { Self.callWords.contains(String($0)) } == true
        }
    }

    private static let callWords: Set<String> = [
        "zoom", "zoomwebviewhost", "teams", "discord", "discordapp", "discordptb", "discordcanary", "vesktop", "webcord", "slack", "whatsapp",
        "whatsie", "zapzap", "skype", "skypeforlinux", "ciscocollabhost", "webex", "signal", "telegram", "element", "jitsi", "linphone", "mumble",
        "teamspeak", "teamspeak3", "ts3client",
    ]
}

extension SoundProgram {
    fileprivate init(_ program: versailles_linux_program) {
        func text(_ said: UnsafePointer<CChar>?) -> String? { said.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 } }
        self.init(isCapturing: program.is_capturing != 0, isRunning: program.is_running != 0, isSound: program.is_sound != 0,
                  isMeasured: program.is_measured != 0, isInTheRoom: program.is_in_the_room != 0, isWarning: program.is_warning != 0,
                  pid: program.pid == 0 ? nil : Int32(bitPattern: program.pid),
                  box: text(program.box), binary: text(program.binary), name: text(program.name))
        path = pid.flatMap(processExecutablePath(pid:))
        application = pid.flatMap(applicationScope(of:))
    }
}

/// Under the name the files of the Mac have for it. No capture but of how loud a program is, and no sound.
public struct CoreAudioPlaybackProbe: MediaPlaybackProbing {
    public init() {}

    public func isAudioPlaying() async -> Bool? { await LinuxMedia().isAudioPlaying() }
    public func isAnySoundPlaying() async -> Bool? { await LinuxMedia().isAnySoundPlaying() }
    public func isInACall() async -> Bool? { await LinuxMedia().isInACall() }

    /// Whether another program sends out something that the microphone hears.
    public static func anotherProcessIsAudible() -> Bool? { isAudible(SoundProgram.all()) }

    /// Whether another program sends sound out, wherever it comes out.
    public static func anotherProcessIsPlaying() -> Bool? { SoundProgram.all().map { $0.contains(where: isPlaying) } }

    /// Whether what plays is somebody on a call. Nil when the system cannot say. A program for calls that is open and quiet is no call,
    /// and what it sends takes about a second to be known.
    public static func isInACall() -> Bool? {
        for _ in 0..<15 {
            let programs = SoundProgram.all()
            guard waitsToBeMeasured(programs) else { return isInACall(programs) }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return isInACall(SoundProgram.all())
    }

    // MARK: The rules

    private static func isPlaying(_ program: SoundProgram) -> Bool { !program.isCapturing && program.isRunning && program.isSound }

    static func isAudible(_ programs: [SoundProgram]?) -> Bool? { programs.map { $0.contains { isPlaying($0) && $0.isInTheRoom } } }

    static func isInACall(_ programs: [SoundProgram]?) -> Bool? {
        guard let programs else { return nil }
        // Who hears the microphone and has an output open is on a call, also while the other side says nothing.
        if hasBothOpen(programs) || programs.contains(where: { isPlaying($0) && $0.isForCalls }) { return true }
        let isHeard = programs.contains(where: \.isCapturing), isOut = programs.contains { !$0.isCapturing }
        return isHeard && isOut && programs.contains { !$0.isKnown } ? nil : false
    }

    static func waitsToBeMeasured(_ programs: [SoundProgram]?) -> Bool {
        guard let programs, !hasBothOpen(programs) else { return false }
        let calls = programs.filter { isPlaying($0) && $0.isForCalls }
        return !calls.isEmpty && calls.allSatisfy { !$0.isMeasured }
    }

    private static func hasBothOpen(_ programs: [SoundProgram]) -> Bool {
        programs.contains { one in one.isCapturing && programs.contains { !$0.isCapturing && $0.isSameProgram(as: one) } }
    }

    /// Whether there is something to pause: not a call, a game or a notice.
    static func isMediaPlaying(_ programs: [SoundProgram]?) -> Bool? {
        guard let programs else { return nil }
        let capturing = programs.filter { $0.isCapturing && $0.isRunning }
        return programs.contains { program in
            !program.isCapturing && program.isRunning && !program.isWarning && !program.isForCalls && program.path?.lowercased().contains("/steamapps/") != true
                && !capturing.contains { program.isSameProgram(as: $0) }
        }
    }
}
