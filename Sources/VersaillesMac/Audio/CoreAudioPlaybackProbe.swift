import AppKit
import CoreAudio
import Foundation
import IOKit.pwr_mgt
import VersaillesCore
import VersaillesPlatform

/// Asks Core Audio which processes are running output, the assistant's own left out. Property reads only: no tap, no
/// permission prompt and no sound.
///
/// Two questions, with two answers. `isAudioPlaying`: is there something to pause? Calls and games are left out.
/// `isAnySoundPlaying`: could a voice in the microphone have come out of this Mac? Any process counts: whoever is
/// on the other side of a call is not the person either.
///
/// A call is a known call app, or any process that also has the microphone open (a meeting in a browser). A game
/// is what says so in its category, or runs from Steam's folder.
///
/// An output that runs is not a sound: an app keeps it running for a while after it pauses, and a page may open it to play
/// nothing. For the second question, that is told apart where it can be: ``anotherProcessIsAudible()``.
public struct CoreAudioPlaybackProbe: MediaPlaybackProbing {
    public init() {}

    public func isAudioPlaying() async -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        return Self.processObjects()?.contains { Self.counts(Self.output(of: $0), as: .media) { Self.isMedia($0) } }
    }

    public func isAnySoundPlaying() async -> Bool? { Self.anotherProcessIsAudible() }

    public func isInACall() async -> Bool? { Self.isInACall() }

    /// Whether the microphone may hear another process of this Mac, calls and games included: one is sending sound out,
    /// and not only to headphones, to outputs with no volume, or only silence. Every output counts, and not the usual one alone: a
    /// call may go on in another. Nil when the system cannot say.
    /// Synchronous: about a millisecond, once the first reading of the process connected to the audio server.
    public static func anotherProcessIsAudible() -> Bool? {
        let playing = anotherProcessIsPlaying(), outputs = playing == false ? [] : outputsInUse()
        return isAudible(playing, inTheEars: { isUnheard(outputs, by: SystemOutput.isInTheEars) },
                         silence: {
                             isUnheard(outputs) { SystemOutput.isSilent($0) || SystemOutput.isInTheEars($0) } ? "muted"
                                 : MusicFilter.shared.hearsNothing.map { "quiet \($0)" }
                         },
                         told: toldOfSilence, log: { ShortcutTrace.log($0, category: "music") })
    }

    private static let toldOfSilence = MacLockedState(false)

    /// `silence`: why nobody can hear what plays, only asked when something plays. `told`: the log has it already, one line for
    /// each time that it begins.
    static func isAudible(_ playing: Bool?, inTheEars: () -> Bool, silence: () -> String?, told: MacLockedState<Bool>,
                          log: (String) -> Void) -> Bool? {
        let isHeard = isHeardInTheRoom(playing, inTheEars: inTheEars), reason = isHeard == false ? nil : silence()
        let wasTold = told.withValue { told in
            defer { told = reason != nil }
            return told
        }
        guard let reason else { return isHeard }
        if !wasTold { log("sound taken for silence reason=\(reason)") }
        return false
    }

    /// `inTheEars` is only asked when something plays.
    static func isHeardInTheRoom(_ playing: Bool?, inTheEars: () -> Bool) -> Bool? {
        playing != false && inTheEars() ? false : playing
    }

    /// The outputs of each process that plays. One that does not say where may be on any that runs, and before macOS 14.2 none says.
    private static func outputsInUse() -> [[AudioObjectID]?]? {
        guard #available(macOS 14.2, *) else { return [runningOutputs()] }
        return playingProcesses()?.map { process in
            let own = objects(of: process, address(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput))
            return own?.isEmpty == false ? own : runningOutputs()
        }
    }

    /// The usual output, and every other that somebody sends sound to; nil when the system does not say.
    private static func runningOutputs() -> [AudioObjectID]? {
        guard let usual = SystemOutput.usual(),
              let devices = objects(of: AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDevices)) else { return nil }
        return [usual] + devices.filter {
            $0 != usual && objects(of: $0, address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput))?.isEmpty == false
                && value(of: $0, kAudioDevicePropertyDeviceIsRunningSomewhere) != 0
        }
    }

    /// Whether the microphone hears none of the outputs something plays on: each is muted, or in the person's ears.
    /// `devices`: those of each process that plays. Not known, or none of them: it may be playing anywhere.
    static func isUnheard(_ devices: [[AudioObjectID]?]?, by isUnheard: (AudioObjectID) -> Bool) -> Bool {
        devices?.allSatisfy { $0.map { !$0.isEmpty && $0.allSatisfy(isUnheard) } == true } == true
    }

    /// Whether something plays on another output than the usual one, and the microphone may hear it: it may come out later than what the
    /// canceller learned.
    static func playsElsewhere() -> Bool {
        guard #available(macOS 14.2, *), let usual = SystemOutput.usual() else { return false }
        return playingProcesses()?.contains { process in
            objects(of: process, address(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput))?.contains {
                $0 != usual && !SystemOutput.isSilent($0) && !SystemOutput.isInTheEars($0)
            } == true
        } == true
    }

    // MARK: What a capture may not hear

    /// What plays now and a capture of the Mac's sound may give as silence, for the log; nil when there is no sign of any.
    ///
    /// ScreenCaptureKit hears applications. The other side of a call may not be in what it gives, nor what a service of the
    /// system plays, as the sound of a phone sent to this Mac. By some reports a film or a song with copy protection is not
    /// either, and in some versions of macOS a capture may hear nothing at all.
    static func mayBeUnheard(_ reading: PlayedSilence.Reading) -> String? {
        guard #available(macOS 14.2, *), let playing = playingProcesses() else { return "unknown" }
        return mayBeUnheard(playing.map { (isOnACall($0) == true, path(of: $0)) }, reading, displayStaysOn: displayStaysOn)
    }

    /// Browsers keep an output open for 5 s after the last sound, and alerts are short: more than this is somebody listening.
    static let longestAlert = 10.0

    static func mayBeUnheard(_ playing: [(isACall: Bool, path: String?)], _ reading: PlayedSilence.Reading,
                             displayStaysOn: () -> Bool) -> String? {
        if playing.contains(where: \.isACall) { return "call" }
        if !reading.heardLately, playing.contains(where: { !isApplication($0.path) }) { return "service" }
        // Whoever plays a film keeps the screen from going to sleep, until it is paused. With nothing heard of it, that alone tells
        // it from an alert, and what is said as it begins is said over it too.
        if !reading.heardSince, displayStaysOn() { return "film" }
        guard reading.openFor >= longestAlert else { return nil }
        // An app that was paused was heard before it.
        if !reading.heardSince { return "unheard" }
        return displayStaysOn() ? "film" : nil
    }

    /// An app, or a part of one: a browser plays from a helper of its own.
    private static func isApplication(_ path: String?) -> Bool {
        [".app/", ".xpc/", ".appex/"].contains { path?.contains($0) == true }
    }

    @available(macOS 14.2, *)
    private static func path(of process: AudioObjectID) -> String? {
        value(of: process, kAudioProcessPropertyPID).flatMap { path(of: pid_t(bitPattern: $0)) }
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    private static func displayStaysOn() -> Bool {
        var levels: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&levels) == kIOReturnSuccess,
              let levels = levels?.takeRetainedValue() as? [String: Int] else { return true }
        return levels[kIOPMAssertPreventUserIdleDisplaySleep as String, default: 0] > 0
    }

    // MARK: Processes

    /// The same wherever the sound comes out.
    public static func anotherProcessIsPlaying() -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        return processObjects()?.contains { counts(output(of: $0), as: .anySound) { isMedia($0) } }
    }

    /// Whether what plays is somebody on a call. Nil when the system cannot say, as of a browser that may be in one.
    public static func isInACall() -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        return isInACall(playingProcesses()?.map(isOnACall), isAudible: { anotherProcessIsAudible() })
    }

    /// `playing`: whether each process that plays is on a call. Of one that may be, only what the microphone hears could answer here.
    static func isInACall(_ playing: [Bool?]?, isAudible: () -> Bool?) -> Bool? {
        guard let playing else { return nil }
        if playing.contains(true) { return true }
        return playing.contains(nil) && isAudible() != false ? nil : false
    }

    @available(macOS 14.2, *)
    private static func isOnACall(_ process: AudioObjectID) -> Bool? {
        isOnACall(bundleID: bundleID(of: process), capturing: isCapturing(process),
                  // Not known who captures: it may be this one.
                  isHeardByItsApp: { app in processObjects()?.contains { bundleID(of: $0)?.hasPrefix(app) == true && isCapturing($0) } ?? true },
                  keepsTheMacAwake: { keepsTheMacAwake(path(of: process)) }, isConnected: { isConnected(path(of: process)) })
    }

    @available(macOS 14.2, *)
    private static func isCapturing(_ process: AudioObjectID) -> Bool { value(of: process, kAudioProcessPropertyIsRunningInput) == UInt32(1) }

    /// Whether a process that plays is on a call. An app for calls may keep its output open the whole day: it is on one while any part of
    /// it hears the microphone, or while it keeps the Mac awake, as when the person only listens. `isHeardByItsApp`: given the beginning
    /// of the identifiers of the app. `isConnected`: to somebody else, whoever has the microphone; nil when the system does not say.
    /// Nil for a browser when nobody knows what its page is: a call with the microphone closed, or a film.
    static func isOnACall(bundleID: String?, capturing: Bool, isHeardByItsApp: (String) -> Bool, keepsTheMacAwake: () -> Bool,
                          isConnected: () -> Bool? = { false }) -> Bool? {
        if capturing { return true }
        let isConnected = isConnected()
        if isConnected == true { return true }
        guard let bundleID else { return false }
        if let app = callApps.first(where: { bundleID.hasPrefix($0) }) {
            // Those of the system only play in a call, and the microphone may be another service's.
            return app.hasPrefix("com.apple.") || isHeardByItsApp(app) || keepsTheMacAwake()
        }
        let id = bundleID.lowercased()
        if browsersThatDoNotSay.contains(where: id.hasPrefix) { return nil }
        return KnownApplications.browserBundlePrefixes.contains(where: id.hasPrefix) ? isConnected : false
    }

    /// Those not made with Chromium, and the part of the system that plays what Safari and others show.
    private static let browsersThatDoNotSay = [
        "com.apple.safari", "com.apple.webkit.", "org.mozilla.", "app.zen-browser.", "com.kagi.kagimacos", "com.duckduckgo.macos.browser",
    ]
    /// What Chromium, and every app made with it, tells the system while one of its pages is connected to somebody (WebRTC).
    static let connection = "WebRTC has active PeerConnections"

    /// Whether the app that `path` is a part of asked the Mac, or its screen, not to go to sleep. Not known: it may have.
    private static func keepsTheMacAwake(_ path: String?) -> Bool { whyItKeepsTheMacAwake(path).map { !$0.isEmpty } ?? true }

    /// Whether the app that `path` is a part of has a page connected to somebody. Nil when the system does not say. What is in no app
    /// has no page.
    private static func isConnected(_ path: String?) -> Bool? {
        guard let path else { return nil }
        guard app(of: path) != nil else { return false }
        return whyItKeepsTheMacAwake(path)?.contains(connection)
    }

    /// The reasons that the app that `path` is a part of gave for the Mac, or its screen, not to go to sleep.
    private static func whyItKeepsTheMacAwake(_ path: String?) -> [String]? {
        var held: Unmanaged<CFDictionary>?
        guard let app = app(of: path), IOPMCopyAssertionsByProcess(&held) == kIOReturnSuccess,
              let held = held?.takeRetainedValue() as? [NSNumber: Any] else { return nil }
        return held.filter { self.app(of: self.path(of: $0.key.int32Value)) == app }.flatMap { _, assertions in
            (assertions as? [[String: Any]])?.map { $0[kIOPMAssertionNameKey] as? String ?? "" } ?? [""]
        }
    }

    /// "/Applications/App.app/Contents/Frameworks/Ajudante.app/…" is a part of "/Applications/App.app/".
    static func app(of path: String?) -> String? {
        path.flatMap { path in path.range(of: ".app/").map { String(path[..<$0.upperBound]) } }
    }

    static func isACall(bundleID: String?, capturing: Bool) -> Bool {
        capturing || bundleID.map { bundle in callApps.contains { bundle.hasPrefix($0) } } == true
    }

    @available(macOS 14.2, *)
    private static func playingProcesses() -> [AudioObjectID]? {
        processObjects()?.filter { counts(output(of: $0), as: .anySound) { isMedia($0) } }
    }

    enum Question { case media, anySound }

    struct ProcessOutput {
        var process: AudioObjectID = 0
        /// Only for one that plays: every answer is a trip to the audio server, and almost every open app is in the list.
        var pid: () -> pid_t?
        var isRunning: Bool
    }

    /// Whether the output of one process answers yes. `isMedia` is only asked for `.media`: it looks the app up.
    static func counts(
        _ output: ProcessOutput, as question: Question,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier, isMedia: (AudioObjectID) -> Bool
    ) -> Bool {
        guard output.isRunning, output.pid() != ownPID else { return false }
        return switch question {
        case .anySound: true
        case .media: isMedia(output.process)
        }
    }

    @available(macOS 14.2, *)
    private static func output(of process: AudioObjectID) -> ProcessOutput {
        ProcessOutput(process: process,
                      pid: { value(of: process, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) } },
                      isRunning: value(of: process, kAudioProcessPropertyIsRunningOutput) == UInt32(1))
    }

    @available(macOS 14.2, *)
    private static func isMedia(_ process: AudioObjectID) -> Bool {
        let pid = value(of: process, kAudioProcessPropertyPID).map { pid_t(bitPattern: $0) }
        let bundle = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleURL }
        let category = bundle.flatMap { Bundle(url: $0)?.infoDictionary?["LSApplicationCategoryType"] as? String }
        return countsAsMedia(bundleID: bundleID(of: process), category: category, path: bundle?.path,
                             capturing: value(of: process, kAudioProcessPropertyIsRunningInput) == UInt32(1))
    }

    private static let callApps = [
        "us.zoom.", "com.microsoft.teams", "com.apple.FaceTime", "com.apple.avconferenced", "com.hnc.Discord",
        "com.tinyspeck.slackmacgap", "net.whatsapp.WhatsApp", "com.skype.", "Cisco-Systems.Spark",
        "com.cisco.webex", "com.webex.", "org.whispersystems.signal-desktop",
    ]

    /// Whether the sound of a process is something to play or pause.
    static func countsAsMedia(bundleID: String?, category: String?, path: String?, capturing: Bool) -> Bool {
        if isACall(bundleID: bundleID, capturing: capturing) { return false }
        if category?.hasSuffix("games") == true { return false }
        return path?.contains("/steamapps/") != true
    }

    @available(macOS 14.2, *)
    private static func bundleID(of process: AudioObjectID) -> String? {
        var property = address(kAudioProcessPropertyBundleID)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    @available(macOS 14.2, *)
    private static func processObjects() -> [AudioObjectID]? {
        objects(of: AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyProcessObjectList))
    }

    /// A property that is a list of objects.
    private static func objects(of object: AudioObjectID, _ property: AudioObjectPropertyAddress) -> [AudioObjectID]? {
        var property = property
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &property, 0, nil, &size) == noErr else { return nil }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard !objects.isEmpty else { return [] }
        let status = objects.withUnsafeMutableBytes { bytes in
            AudioObjectGetPropertyData(object, &property, 0, nil, &size, bytes.baseAddress!)
        }
        guard status == noErr else { return nil }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    /// A 32-bit property of a process object (a flag, or its process id).
    private static func value(of object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var property = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
}
