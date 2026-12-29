import Darwin
import Foundation
import Testing

/// A bundle just big enough to be signed on this Mac, with no certificate.
struct TinyApp {
    struct CommandFailure: Error, CustomStringConvertible {
        let description: String
        let timedOut: Bool
    }

    private final class StderrBox: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        func set(_ value: String) { lock.withLock { text = value } }
        func get() -> String { lock.withLock { text } }
    }

    static let identifier = "dev.versailles.tests.tiny"

    @discardableResult
    static func make(_ version: String, at app: URL, identifier: String = identifier, minimum: String = "14.0",
                     script: String? = nil, signed: Bool = true) throws -> URL {
        let files = FileManager.default, contents = app.appending(path: "Contents")
        try files.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try files.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Versailles",
                                    "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version,
                                    "LSMinimumSystemVersion": minimum]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        try Data(version.utf8).write(to: contents.appending(path: "Resources/what.txt"))
        let program = contents.appending(path: "MacOS/Versailles")
        if let script {
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: program)
        } else {
            try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: program)
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        if signed { try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) }
        return app
    }

    /// Runs a test helper command with a time limit and captured stderr. Retries once only on timeout.
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 60) throws {
        try runWithRetry(tool, arguments, timeout: timeout, retryOnExitError: false, beforeAttempt: {})
    }

    /// Builds a test disk image, deleting any partial output before each try and retrying once on timeout or exit error.
    static func createImage(
        from sourceFolder: URL,
        at image: URL,
        filesystem: String = "HFS+",
        volumeName: String = "Tiny",
        timeout: TimeInterval = 60,
        tool: String = "/usr/bin/hdiutil"
    ) throws {
        let arguments = [
            "create", "-srcfolder", sourceFolder.path, "-fs", filesystem, "-format", "UDZO",
            "-volname", volumeName, "-ov", image.path,
        ]
        try runWithRetry(tool, arguments, timeout: timeout, retryOnExitError: true) {
            try? FileManager.default.removeItem(at: image)
        }
    }

    static func runWithRetry(
        _ tool: String,
        _ arguments: [String],
        timeout: TimeInterval,
        retryOnExitError: Bool,
        beforeAttempt: () -> Void
    ) throws {
        for attempt in 1...2 {
            beforeAttempt()
            do {
                try runOnce(tool, arguments, timeout: timeout)
                return
            } catch let error as CommandFailure {
                let shouldRetry = attempt == 1 && (error.timedOut || retryOnExitError)
                if !shouldRetry {
                    let suffix = attempt == 2 ? " (after 2 attempts)" : ""
                    throw CommandFailure(description: "\(error.description)\(suffix)", timedOut: error.timedOut)
                }
            }
        }
    }

    private static func runOnce(_ tool: String, _ arguments: [String], timeout: TimeInterval) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe
        let stderrBox = StderrBox()
        let readDone = DispatchSemaphore(value: 0)
        Thread {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            stderrBox.set(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
            readDone.signal()
        }.start()
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            process.terminationHandler = nil
            try? errorPipe.fileHandleForWriting.close()
            _ = readDone.wait(timeout: .now() + .seconds(1))
            throw error
        }
        try? errorPipe.fileHandleForWriting.close()
        defer { process.terminationHandler = nil }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if done.wait(timeout: .now() + .seconds(2)) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + .seconds(2))
            }
            _ = readDone.wait(timeout: .now() + .seconds(1))
            let detail = stderrBox.get()
            let message = detail.isEmpty
                ? "\(tool) \(arguments.joined(separator: " ")) timed out after \(timeout)s"
                : "\(tool) \(arguments.joined(separator: " ")) timed out after \(timeout)s: \(detail)"
            throw CommandFailure(description: message, timedOut: true)
        }
        process.waitUntilExit()
        _ = readDone.wait(timeout: .now() + .seconds(1))
        if process.terminationStatus != 0 {
            let detail = stderrBox.get()
            let message = detail.isEmpty
                ? "\(tool) exited with status \(process.terminationStatus)"
                : "\(tool) exited with status \(process.terminationStatus): \(detail)"
            throw CommandFailure(description: message, timedOut: false)
        }
    }

    /// Runs a real signature check on a thread of its own. Security hands the work to other threads and blocks
    /// until they are done: with every thread of the Swift pool blocked like that, none is given to the work.
    static func offThePool(_ check: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            Thread { done.resume(with: Result { try check() }) }.start()
        }
    }

    static func temporary() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "updates-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
