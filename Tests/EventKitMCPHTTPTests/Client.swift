import EventKitMCPCore
import EventKitMCPHTTP
import EventKitMCPTestSupport
import Darwin
import Foundation

let token = String(repeating: "t", count: 40)

/// Starts the server on 127.0.0.1 on a free port with the fake store, runs `body` with the port and
/// stops the server again.
func withServer(
    _ limits: HTTPServer.Limits = HTTPServer.Limits(),
    store: FakeStore = FakeStore(lists: ["Reminders"], calendars: ["Family"]),
    log: @escaping @Sendable (String) -> Void = { _ in },
    _ body: (Int) async throws -> Void
) async throws {
    let config = Config(users: ["alex": UserScope(name: "Alex", reminderLists: ["Reminders"], calendars: ["Family"])])
    let app = App(config: config, store: store, token: token)
    let listening = try await HTTPServer(host: "127.0.0.1", port: 0, app: app, limits: limits, log: log).start()
    do {
        try await body(listening.port)
    } catch {
        try await listening.stop()
        throw error
    }
    try await listening.stop()
}

/// Lines the server logged, collected from its event loop threads.
final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

struct Response {
    let status: Int
    /// By lowercased name.
    let headers: [String: String]
    let body: Data

    var text: String { String(decoding: body, as: UTF8.self) }
}

struct ClientError: Error, CustomStringConvertible {
    let description: String
}

/// Runs blocking socket calls on a thread of their own, so they never hold up the threads Swift's
/// tasks (and so the server's answers) run on.
func blocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        Thread { continuation.resume(with: Result { try work() }) }.start()
    }
}

/// A plain TCP connection to the server, so the tests see exactly what goes over the wire.
final class Client: @unchecked Sendable {
    private let fd: Int32
    private var buffer: [UInt8] = []
    private var eof = false

    init(port: Int) throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ClientError(description: "socket: \(errno)") }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            let error = errno
            close(fd)
            throw ClientError(description: "connect: \(error)")
        }
    }

    static func connect(_ port: Int) async throws -> Client {
        try await blocking { try Client(port: port) }
    }

    deinit { close(fd) }

    func send(_ text: String) async throws { try await send(Array(text.utf8)) }

    func send(_ bytes: [UInt8]) async throws {
        try await blocking { [self] in
            var sent = 0
            while sent < bytes.count {
                let n = bytes[sent...].withUnsafeBytes { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
                guard n > 0 else { throw ClientError(description: "send: \(errno)") }
                sent += n
            }
        }
    }

    /// Reads more bytes, waiting at most `seconds`. False when nothing came: the connection was
    /// closed (then `eof` is set) or the time ran out.
    private func fill(_ seconds: Double) -> Bool {
        var timeout = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - Double(Int(seconds))) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = chunk.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
        if n > 0 {
            buffer += chunk[0..<n]
            return true
        }
        if n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK) { eof = true }
        return false
    }

    /// The next response; fails when the server closes the connection or takes over 5 seconds.
    func response() async throws -> Response {
        try await blocking { [self] in
            let separator: [UInt8] = Array("\r\n\r\n".utf8)
            var end: Int?
            while true {
                if buffer.count >= 4 {
                    end = (0...(buffer.count - 4)).first { Array(buffer[$0..<($0 + 4)]) == separator }
                }
                if end != nil { break }
                guard fill(5) else { throw ClientError(description: eof ? "closed by the server" : "no response") }
            }
            let head = String(decoding: buffer[0..<end!], as: UTF8.self).components(separatedBy: "\r\n")
            let status = Int(head[0].split(separator: " ")[1]) ?? 0
            var headers: [String: String] = [:]
            for line in head.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            let start = end! + 4
            while buffer.count < start + length {
                guard fill(5) else { throw ClientError(description: "body cut off") }
            }
            let body = Data(buffer[start..<(start + length)])
            buffer.removeFirst(start + length)
            return Response(status: status, headers: headers, body: body)
        }
    }

    /// Whether the server closes the connection within `seconds` (without sending anything).
    func closed(within seconds: Double) async throws -> Bool {
        try await blocking { [self] in
            let deadline = Date().addingTimeInterval(seconds)
            while !eof {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 { return false }
                _ = fill(min(left, 0.2))
            }
            return true
        }
    }

    func get(_ path: String, version: String = "HTTP/1.1", extra: String = "") async throws -> Response {
        try await send("GET \(path) \(version)\r\nHost: 127.0.0.1\r\n\(extra)\r\n")
        return try await response()
    }

    func post(_ body: String, path: String = "/mcp", auth: String? = "Bearer \(token)", extra: String = "")
        async throws -> Response
    {
        var head = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\n"
        head += "Accept: application/json, text/event-stream\r\nMCP-Protocol-Version: 2025-06-18\r\n"
        head += "X-Assistent-User: alex\r\n"
        if let auth { head += "Authorization: \(auth)\r\n" }
        head += extra
        head += "Content-Length: \(body.utf8.count)\r\n\r\n"
        try await send(head + body)
        return try await response()
    }
}

let initialize = """
    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
    """

let listsCall = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reminders_lists","arguments":{}}}"#
