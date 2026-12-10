import Darwin
import Foundation
import Synchronization

/// The app's end of the socket that `starslash` reaches it on from the app's own terminals:
/// agents' states (`starslash agent-event`) and commands (`starslash open`, `reveal`, `preview`,
/// `diff`, `export --app`, `status`). A Unix stream socket, owner-only, one JSON line in and one
/// out per connection. Requests are untrusted input: a caller must be the same user (checked with
/// `getpeereid`) and hold a terminal's token; the line is size-limited and read with a timeout;
/// nothing in it is executed. The handler decides what a command may do, for that terminal only.
public final class AppSocketServer: Sendable {
    /// Called off the main actor; `reply` must be called exactly once (from any thread).
    public typealias Handler = @Sendable (_ terminal: UUID, _ request: AppRequest, _ reply: @escaping @Sendable (AppReply) -> Void) -> Void

    public let path: String
    private let handler: Handler
    private let tokens = Mutex<[String: UUID]>([:])
    private let state = Mutex<(fd: Int32, source: DispatchSourceRead?)>((-1, nil))
    private let inFlight = Mutex(0)
    private let queue = DispatchQueue(label: "\(Branding.cliName).app-socket")
    /// A request line, at most (a list of paths fits; document text never travels this way).
    /// A request may carry an edit's text (`edit`), so it may be up to a megabyte.
    static let maxLine = 1 << 20
    /// Connections served at once; more are told the app is busy.
    static let maxConcurrent = 8

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    deinit { stop() }

    public func register(token: String, for terminal: UUID) { tokens.withLock { $0[token] = terminal } }
    public func unregister(token: String) { tokens.withLock { $0[token] = nil } }

    /// Binds and listens. Replaces a socket file left at `path` (the path names this process).
    public func start() throws {
        guard state.withLock({ $0.fd }) < 0 else { return }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError.current }
        var address = try UnixSocket.address(path)
        unlink(path)
        // Created owner-only from the start, not chmod-ed afterwards.
        let oldMask = umask(0o077)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(oldMask)
        guard bound == 0, listen(fd, 16) == 0 else {
            let error = POSIXError.current
            close(fd)
            throw error
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPending(on: fd) }
        source.setCancelHandler { close(fd) }
        state.withLock { $0 = (fd, source) }
        source.resume()
    }

    public func stop() {
        let source = state.withLock { current -> DispatchSourceRead? in
            defer { current = (-1, nil) }
            return current.source
        }
        guard let source else { return }
        source.cancel()
        unlink(path)
    }

    /// Removes sockets of earlier runs whose process is gone (after a crash).
    public static func removeStale(in directory: String = NSTemporaryDirectory()) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        for name in names {
            guard let pid = AgentBridge.pid(ofSocketNamed: name), pid != getpid(),
                  kill(pid, 0) != 0, errno == ESRCH else { continue }
            unlink((directory as NSString).appendingPathComponent(name))
        }
    }

    private func acceptPending(on listener: Int32) {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else { close(client); continue }
            _ = fcntl(client, F_SETFL, fcntl(client, F_GETFL) & ~O_NONBLOCK)
            UnixSocket.setTimeout(client, seconds: 1)
            let admitted = inFlight.withLock { count -> Bool in
                guard count < Self.maxConcurrent else { return false }
                count += 1
                return true
            }
            guard admitted else {
                Self.send(AppReply(failure: .busy, "\(Branding.productName) is busy; try again"), to: client)
                close(client)
                continue
            }
            // A command can take long (an export); it must not hold up other terminals' events.
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                serve(client)
                close(client)
                inFlight.withLock { $0 -= 1 }
            }
        }
    }

    private func serve(_ client: Int32) {
        guard let line = UnixSocket.readLine(client, limit: Self.maxLine),
              let request = try? JSONDecoder().decode(AppRequest.self, from: line),
              request.state != nil || request.command != nil else {
            return Self.send(AppReply(failure: .malformed, "malformed request"), to: client)
        }
        guard request.version <= AppRequest.currentVersion else {
            return Self.send(AppReply(failure: .malformed, "request version \(request.version) is newer than this app understands; update \(Branding.productName)"), to: client)
        }
        guard let terminal = tokens.withLock({ $0[request.token] }) else {
            return Self.send(AppReply(failure: .unknownTerminal, "unknown terminal (it was closed, or the app restarted)"), to: client)
        }
        let answer = Mutex<AppReply?>(nil)
        let done = DispatchSemaphore(value: 0)
        handler(terminal, request) { reply in
            let first = answer.withLock { current -> Bool in
                guard current == nil else { return false }
                current = reply
                return true
            }
            if first { done.signal() }
        }
        let limit = request.command?.replyTimeout ?? .seconds(10)
        let seconds = Double(limit.components.seconds) + Double(limit.components.attoseconds) / 1e18
        let reply = done.wait(timeout: .now() + seconds) == .success
            ? answer.withLock { $0 } ?? AppReply(failure: .failed, "no answer")
            : AppReply(failure: .failed, "\(Branding.productName) did not answer in time")
        Self.send(reply, to: client)
    }

    private static func send(_ reply: AppReply, to client: Int32) {
        if let data = try? JSONEncoder().encode(reply) { UnixSocket.write(client, data + Data("\n".utf8)) }
    }
}

/// The CLI's end.
public enum AppSocketClient {
    /// Sends one request and waits for the answer: `timeout` covers connecting and sending,
    /// waiting for the answer may take as long as the command needs (`AppCommand.replyTimeout`).
    public static func send(_ request: AppRequest, to path: String, timeout: Int = 2) throws -> AppReply {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError.current }
        defer { close(fd) }
        var address = try UnixSocket.address(path)
        UnixSocket.setTimeout(fd, seconds: timeout)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw POSIXError.current }
        UnixSocket.write(fd, try JSONEncoder().encode(request) + Data("\n".utf8))
        if let wait = request.command?.replyTimeout {
            UnixSocket.setReceiveTimeout(fd, seconds: Int(wait.components.seconds) + timeout)
        }
        guard let line = UnixSocket.readLine(fd, limit: maxReply) else { throw POSIXError(.ETIMEDOUT) }
        return try JSONDecoder().decode(AppReply.self, from: line)
    }

    /// An answer may carry a document's text (`read`), so it may be longer than a request.
    static let maxReply = 64 << 20

    /// The socket and this terminal's token, when running in a terminal the app started.
    public static func environment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> (socket: String, token: String)? {
        guard let socket = environment[AgentBridge.socketVariable], !socket.isEmpty,
              let token = environment[AgentBridge.tokenVariable], !token.isEmpty else { return nil }
        return (socket, token)
    }
}

enum UnixSocket {
    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return address
    }

    static func setTimeout(_ fd: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, size)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    static func setReceiveTimeout(_ fd: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Bytes up to the first newline; nil on timeout, end of stream or a line over `limit`.
    static func readLine(_ fd: Int32, limit: Int) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while data.count <= limit {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { return nil }
            // Only the new bytes can hold the newline (a long answer arrives in many reads).
            if let newline = buffer[..<count].firstIndex(of: UInt8(ascii: "\n")) {
                data.append(buffer, count: newline)
                return data.count <= limit ? data : nil
            }
            data.append(buffer, count: count)
        }
        return nil
    }

    static func write(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, raw.count - offset)
                guard written > 0 else { return }
                offset += written
            }
        }
    }
}

extension POSIXError {
    static var current: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
