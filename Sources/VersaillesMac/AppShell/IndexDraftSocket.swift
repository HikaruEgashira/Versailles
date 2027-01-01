import Darwin
import Foundation

/// One request and one reply per connection. The main queue owns the inbox and all the sources.
/// A readiness event does at most one nonblocking accept or read, and only a connected client gets a deadline.
@MainActor
package final class IndexDraftSocket {
    private let endpoint: IndexDraftEndpoint
    private let listener: DispatchSourceRead
    private let connections: IndexDraftConnections

    package convenience init?(inbox: IndexDraftInbox) {
        self.init(inbox: inbox, directory: NSHomeDirectory() + "/.local/state/versailles-index")
    }

    init?(inbox: IndexDraftInbox, directory: String, timeLimit: Duration = .seconds(3)) {
        guard let endpoint = IndexDraftEndpoint(directory: directory) else { return nil }
        self.endpoint = endpoint
        connections = IndexDraftConnections(inbox: inbox, timeLimit: timeLimit)
        listener = indexDraftReader(endpoint.descriptor)
        listener.setEventHandler { [weak self] in
            guard let self, !listener.isCancelled else { return }
            let fd = accept(endpoint.descriptor, nil, nil)
            if fd >= 0 { connections.acceptClient(fd) }
        }
        listener.activate()
    }

    isolated deinit { stop() }

    package func stop() {
        guard !listener.isCancelled else { return }
        listener.cancel()
        connections.closeAll()
        endpoint.remove()
    }
}

private func indexDraftReader(_ descriptor: Int32) -> DispatchSourceRead {
    let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
    // The descriptor must not be reused while its previous events are still being delivered.
    source.setCancelHandler { close(descriptor) }
    return source
}

@MainActor
final class IndexDraftConnections {
    private struct Client {
        let reader: DispatchSourceRead
        let deadline: ContinuousClock.Instant
        let timeout: Task<Void, Never>
        var frame = Data()
    }

    private let inbox: IndexDraftInbox
    private let timeLimit: Duration
    private var clients: [Int32: Client] = [:]
    static let clientLimit = 8

    init(inbox: IndexDraftInbox, timeLimit: Duration) {
        self.inbox = inbox
        self.timeLimit = timeLimit
    }

    func closeAll() {
        for client in clients.values {
            client.timeout.cancel()
            client.reader.cancel()
        }
        clients.removeAll()
    }

    static func peer(_ fd: Int32, belongsTo user: uid_t) -> Bool {
        var uid = uid_t(), gid = gid_t()
        return getpeereid(fd, &uid, &gid) == 0 && uid == user
    }

    func acceptClient(_ fd: Int32) {
        var on: Int32 = 1
        guard Self.peer(fd, belongsTo: geteuid()), IndexDraftEndpoint.prepare(fd),
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0 else {
            close(fd)
            return
        }
        guard clients.count < Self.clientLimit else {
            reply(.busy, to: fd)
            close(fd)
            return
        }
        let reader = indexDraftReader(fd)
        let deadline = ContinuousClock.now + timeLimit
        let timeout = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.finish(fd, .busy)
        }
        clients[fd] = Client(reader: reader, deadline: deadline, timeout: timeout)
        reader.setEventHandler { [weak self] in self?.readFrame(fd) }
        reader.activate()
    }

    private func readFrame(_ fd: Int32) {
        guard let deadline = clients[fd]?.deadline else { return }
        guard ContinuousClock.now < deadline else { return finish(fd, .busy) }
        var bytes = [UInt8](repeating: 0, count: 8192)
        let count = recv(fd, &bytes, bytes.count, 0)
        if count < 0, errno == EAGAIN || errno == EINTR { return }
        guard count > 0, let size = clients[fd]?.frame.count, size + count <= IndexDraftInbox.frameLimit
        else { return finish(fd, .invalid) }
        let chunk = bytes.prefix(count)
        clients[fd]?.frame.append(contentsOf: chunk)
        if chunk.contains(10), let frame = clients[fd]?.frame {
            finish(fd, inbox.receive(frame))
        }
    }

    private func finish(_ fd: Int32, _ result: IndexDraftInbox.Reply) {
        guard let client = clients.removeValue(forKey: fd) else { return }
        client.timeout.cancel()
        reply(result, to: fd)
        client.reader.cancel()
    }

    private func reply(_ result: IndexDraftInbox.Reply, to fd: Int32) {
        // A disconnected bridge can retry the same ID. Never wait for it to read the acknowledgement.
        _ = result.rawValue.withCString { send(fd, $0, result.rawValue.utf8.count, 0) }
    }
}

/// Hold a lock on the existing private directory so two launches cannot both clean up a stale socket.
private struct IndexDraftEndpoint {
    private static let name = "inbox.sock"
    let descriptor: Int32
    private let directoryFD: Int32
    private let file: stat

    init?(directory: String) {
        let path = directory + "/" + Self.name
        var address = sockaddr_un()
        guard !path.utf8.contains(0), path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }

        let dir = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { return nil }
        var started = false
        defer { if !started { close(dir) } }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700,
              flock(dir, LOCK_EX | LOCK_NB) == 0 else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { if !started { close(fd) } }
        guard Self.prepare(fd) else { return nil }
        let length = socklen_t(address.sun_len)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                if bind(fd, pointer, length) == 0 { return true }
                // Only a refused connection proves the old listener is gone. Leave live sockets and other files alone.
                guard errno == EADDRINUSE, let old = Self.socketFile(in: dir),
                      Self.isStale(pointer, length), Self.unlink(old, in: dir) else { return false }
                return bind(fd, pointer, length) == 0
            }
        }
        guard bound, let file = Self.socketFile(in: dir) else { return nil }
        guard fchmodat(dir, Self.name, 0o600, AT_SYMLINK_NOFOLLOW) == 0, listen(fd, 8) == 0 else {
            _ = Self.unlink(file, in: dir)
            return nil
        }
        descriptor = fd
        directoryFD = dir
        self.file = file
        started = true
    }

    static func prepare(_ fd: Int32) -> Bool {
        fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0
    }

    private static func isStale(_ pointer: UnsafePointer<sockaddr>, _ length: socklen_t) -> Bool {
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { return false }
        defer { close(probe) }
        return prepare(probe) && connect(probe, pointer, length) == -1 && errno == ECONNREFUSED
    }

    private static func socketFile(in directory: Int32) -> stat? {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_uid == geteuid(),
              info.st_mode & S_IFMT == S_IFSOCK, info.st_nlink == 1 else { return nil }
        return info
    }

    private static func unlink(_ file: stat, in directory: Int32) -> Bool {
        guard let current = socketFile(in: directory), current.st_dev == file.st_dev,
              current.st_ino == file.st_ino else { return false }
        return unlinkat(directory, name, 0) == 0
    }

    func remove() {
        _ = Self.unlink(file, in: directoryFD)
        close(directoryFD)
    }
}
