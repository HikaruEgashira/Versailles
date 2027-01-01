import Darwin
import Foundation
import Testing
@testable import VersaillesMac

@Suite("Index 01 local socket", .timeLimit(.minutes(1))) @MainActor
struct IndexDraftSocketTests {
    @Test func sameUserStreamHasOneBoundedRequestAndOneAcknowledgement() async throws {
        let inbox = IndexDraftInbox()
        let connections = IndexDraftConnections(inbox: inbox, timeLimit: UnexercisedClocks.idleTimeout)
        defer { connections.closeAll() }
        let id = String(repeating: "ab", count: 32)
        let text = String(repeating: "試", count: 5000)
        let frame = Data("{\"id\":\"\(id)\",\"text\":\"\(text)\"}\n".utf8)
        #expect(try await exchange(frame, fd: client(of: connections)) == "ok\n")
        #expect(inbox.count == 1)
        #expect(try await exchange(frame, fd: client(of: connections)) == "duplicate\n")
        #expect(try await exchange(frame.dropLast(), fd: client(of: connections), endWriting: true) == "invalid\n")
        let short = Data("{\"id\":\"\(id)\",\"text\":\"X\"}\n".utf8)
        #expect(try await exchange(short + short, fd: client(of: connections)) == "invalid\n")
        let tooLarge = Data(repeating: 32, count: IndexDraftInbox.frameLimit + 1)
        #expect(try await exchange(tooLarge, fd: client(of: connections)) == "invalid\n")
        #expect(inbox.count == 1)
    }

    @Test func idleClientsAreBoundedAndAnExpiredConnectionCannotQueueAnything() async throws {
        let inbox = IndexDraftInbox()
        let connections = IndexDraftConnections(inbox: inbox, timeLimit: UnexercisedClocks.idleTimeout)
        var clients: [Int32] = []
        defer {
            for fd in clients { close(fd) }
            connections.closeAll()
        }
        for _ in 0..<IndexDraftConnections.clientLimit { clients.append(try client(of: connections)) }
        #expect(try await exchange(Data(), fd: client(of: connections)) == "busy\n")
        let expired = IndexDraftConnections(inbox: inbox, timeLimit: .zero)
        defer { expired.closeAll() }
        #expect(try await exchange(Data(), fd: client(of: expired)) == "busy\n")
        #expect(inbox.count == 0)
    }

    private func client(of connections: IndexDraftConnections) throws -> Int32 {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw POSIXError(.EIO) }
        #expect(IndexDraftConnections.peer(pair[0], belongsTo: geteuid()))
        #expect(!IndexDraftConnections.peer(pair[0], belongsTo: geteuid() &+ 1))
        connections.acceptClient(pair[0])
        return pair[1]
    }

    @Test func privateListenerReadsAcrossChunksAndRepliesAfterAcceptance() async throws {
        let folder = try Folder()
        let inbox = IndexDraftInbox()
        let server = try #require(IndexDraftSocket(inbox: inbox, directory: folder.path))
        defer { server.stop() }
        var info = stat()
        #expect(lstat(folder.socket, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFSOCK && info.st_mode & 0o7777 == 0o600 && info.st_uid == geteuid())
        #expect(IndexDraftSocket(inbox: inbox, directory: folder.path) == nil)
        let id = String(repeating: "02", count: 32)
        let text = String(repeating: "空", count: 5000)
        let frame = Data("{\"id\":\"\(id)\",\"text\":\"\(text)\"}\n".utf8)
        #expect(try await exchange(frame, with: folder.socket) == "ok\n")
        #expect(inbox.count == 1)
        #expect(try await exchange(frame, with: folder.socket) == "duplicate\n")
        #expect(try await exchange(Data("bad\n".utf8), with: folder.socket) == "invalid\n")
        #expect(try await exchange(frame.dropLast(), with: folder.socket, endWriting: true) == "invalid\n")
        #expect(try await exchange(Data(repeating: 32, count: IndexDraftInbox.frameLimit + 1), with: folder.socket) == "invalid\n")
        #expect(inbox.count == 1)
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: folder.socket))
    }

    @Test func aSilentClientGetsADeadlineWithoutWaitingOnTheClock() async throws {
        let folder = try Folder()
        let inbox = IndexDraftInbox()
        let server = try #require(IndexDraftSocket(inbox: inbox, directory: folder.path, timeLimit: .zero))
        defer { server.stop() }
        #expect(try await exchange(Data(), with: folder.socket) == "busy\n")
        #expect(inbox.count == 0)
    }

    @Test func noImplicitOptInAndNoFollowingLinksOrReplacingFiles() throws {
        let folder = try Folder()
        let inbox = IndexDraftInbox()
        let absent = folder.path + "/absent"
        #expect(IndexDraftSocket(inbox: inbox, directory: absent) == nil)
        #expect(!FileManager.default.fileExists(atPath: absent))
        #expect(chmod(folder.path, 0o750) == 0)
        #expect(IndexDraftSocket(inbox: inbox, directory: folder.path) == nil)
        #expect(chmod(folder.path, 0o700) == 0)
        let link = folder.path + "/link"
        #expect(symlink(".", link) == 0)
        #expect(IndexDraftSocket(inbox: inbox, directory: link) == nil)
        #expect(symlink("absent", folder.socket) == 0)
        #expect(IndexDraftSocket(inbox: inbox, directory: folder.path) == nil)
        #expect(unlink(folder.socket) == 0)
        #expect(FileManager.default.createFile(atPath: folder.socket, contents: Data()))
        #expect(IndexDraftSocket(inbox: inbox, directory: folder.path) == nil)
        #expect(FileManager.default.fileExists(atPath: folder.socket))
    }

    @Test func replacesOnlyAStaleSocketAndPreservesAReplacementAtShutdown() throws {
        let folder = try Folder()
        let inbox = IndexDraftInbox()
        let live = try fileDescriptor(at: folder.socket, bindOnly: true)
        #expect(listen(live, 2) == 0)
        #expect(IndexDraftSocket(inbox: inbox, directory: folder.path) == nil)
        close(live)
        let server = try #require(IndexDraftSocket(inbox: inbox, directory: folder.path))
        defer { server.stop() }
        #expect(unlink(folder.socket) == 0)
        let replacement = try fileDescriptor(at: folder.socket, bindOnly: true)
        defer { close(replacement) }
        server.stop()
        #expect(FileManager.default.fileExists(atPath: folder.socket))
    }
}

private final class Folder {
    let path: String
    var socket: String { path + "/inbox.sock" }

    init() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("ix-" + UUID().uuidString.prefix(12))
        // A build-local temporary directory may already fill the whole address of a Unix socket.
        let prefix = files.currentDirectoryPath + "/"
        path = folder.path.hasPrefix(prefix) ? String(folder.path.dropFirst(prefix.count)) : folder.path
        try files.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }
}

private func fileDescriptor(at path: String, bindOnly: Bool = false) throws -> Int32 {
    var address = sockaddr_un()
    guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    let length = socklen_t(address.sun_len)
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bindOnly ? bind(fd, $0, length) : connect(fd, $0, length)
        }
    }
    guard result == 0 else {
        let code = POSIXErrorCode(rawValue: errno)
        close(fd)
        throw POSIXError(code ?? .EIO)
    }
    return fd
}

/// The listener uses the main queue. Do the client's blocking I/O on a separate worker.
private func exchange(_ frame: Data, with path: String, endWriting: Bool = false) async throws -> String {
    try await exchange(frame, fd: fileDescriptor(at: path), endWriting: endWriting)
}

private func exchange(_ frame: Data, fd: Int32, endWriting: Bool = false) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Result {
                defer { close(fd) }
                var on: Int32 = 1
                guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0
                else { throw POSIXError(.EIO) }
                try frame.withUnsafeBytes { bytes in
                    var sent = 0
                    while sent < bytes.count {
                        let n = send(fd, bytes.baseAddress?.advanced(by: sent), bytes.count - sent, 0)
                        guard n > 0 else { throw POSIXError(.EIO) }
                        sent += n
                    }
                }
                if endWriting { shutdown(fd, SHUT_WR) }
                var bytes = [UInt8](repeating: 0, count: 16)
                let n = recv(fd, &bytes, bytes.count, MSG_WAITALL)
                guard n > 0 else { throw POSIXError(.EIO) }
                return String(decoding: bytes.prefix(n), as: UTF8.self)
            })
        }
    }
}
