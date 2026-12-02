import EventKitMCPCore
import Foundation
import MCP
@preconcurrency import NIOCore
@preconcurrency import NIOHTTP1
@preconcurrency import NIOPosix
import os

/// A small HTTP/1.1 server on SwiftNIO that hands each request to `App`. Responses are plain
/// JSON (the stateless transport never streams), so there is no SSE handling here.
public struct HTTPServer: Sendable {
    let host: String
    let port: Int
    let app: App
    let limits: Limits
    let log: @Sendable (String) -> Void

    /// `port` 0 listens on a free port; `start()` says which.
    public init(
        host: String, port: Int, app: App, limits: Limits = Limits(), log: @escaping @Sendable (String) -> Void
    ) {
        self.host = host
        self.port = port
        self.app = app
        self.limits = limits
        self.log = log
    }

    /// Requests larger than this are refused; MCP tool calls are a few KB.
    public static let maxBody = 1 << 20

    /// A connection on which nothing is read or written for this long is closed, so idle sockets
    /// do not pile up. HTTP clients commonly drop a pooled connection after 60 idle seconds (.NET's
    /// default handler does); twice that keeps the server from closing a connection the client is
    /// about to reuse.
    static let idleTimeout = TimeAmount.seconds(120)

    /// A new connection that sends no request within this time is closed. Clients send theirs
    /// right after connecting, so only a connection that is up to nothing waits this long.
    static let firstRequestTimeout = TimeAmount.seconds(10)

    /// At most this many connections are open, so the file descriptors never run out: launchd gives
    /// the service a soft limit of 256 open files, and the other half stays free for EventKit, the
    /// log and the config file. A client needs a few. At the limit the connection idle longest is
    /// closed to make room; only when all of them are busy is the new one refused.
    static let maxConnections = 128

    /// Connections refused or closed to make room are logged once this long after the first one,
    /// with how many there were, so a flood gives one line a minute and not one per connection.
    static let logInterval = TimeAmount.minutes(1)

    /// The timeouts and the connection limit, by default the ones above. The tests make them short.
    public struct Limits: Sendable {
        public var idleTimeout = HTTPServer.idleTimeout
        public var firstRequestTimeout = HTTPServer.firstRequestTimeout
        public var maxConnections = HTTPServer.maxConnections
        public var logInterval = HTTPServer.logInterval

        public init() {}
    }

    /// A server that is listening.
    public struct Listening: Sendable {
        /// The port it listens on: the one asked for, or the free one it got for port 0.
        public let port: Int
        let channel: Channel
        let group: MultiThreadedEventLoopGroup

        public func stop() async throws {
            try? await channel.close()
            try await group.shutdownGracefully()
        }
    }

    /// Listens until the process ends.
    public func run() async throws {
        let listening = try await start()
        try await listening.channel.closeFuture.get()
    }

    public func start() async throws -> Listening {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
        let app = self.app
        let limits = self.limits
        let connections = Connections(limits: limits, log: log)
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 64)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                // A failed initializer makes NIO close the accepted socket.
                guard connections.admit(channel) else { return channel.eventLoop.makeFailedFuture(TooManyConnections()) }
                channel.closeFuture.whenComplete { _ in connections.remove(channel) }
                // The initializer runs on the channel's own event loop, so the handlers are added
                // there directly. That way none of them is handed from one thread to another,
                // which NIO's handlers are not made for.
                return channel.eventLoop.makeCompletedFuture {
                    let pipeline = channel.pipeline.syncOperations
                    try pipeline.addHandler(IdleStateHandler(allTimeout: limits.idleTimeout))
                    try pipeline.configureHTTPServerPipeline()
                    try pipeline.addHandler(
                        Handler(app: app, connections: connections, firstRequestTimeout: limits.firstRequestTimeout))
                }
            }
        let channel: Channel
        do {
            channel = try await bootstrap.bind(host: host, port: port).get()
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
        return Listening(port: channel.localAddress?.port ?? port, channel: channel, group: group)
    }
}

private struct TooManyConnections: Error {}

/// The open connections, shared by the event loop threads behind one lock. A connection is busy
/// from the end of a request until its answer is written; the others are idle. Busy starts at the
/// end and not at the head, because a client that sends only heads (no token is needed for that)
/// could otherwise hold every slot as busy and lock everyone else out.
private final class Connections: Sendable {
    private struct Entry {
        let channel: Channel
        var busy = false
        var idleSince: NIODeadline
    }

    private struct State {
        var open: [ObjectIdentifier: Entry] = [:]
        var refused = 0
        var evicted = 0
        var reportDue = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let limits: HTTPServer.Limits
    private let log: @Sendable (String) -> Void

    init(limits: HTTPServer.Limits, log: @escaping @Sendable (String) -> Void) {
        self.limits = limits
        self.log = log
    }

    /// Counts a new connection in, closing the one idle longest when the limit is reached. False
    /// when every connection is busy; the new one must then be closed.
    func admit(_ channel: Channel) -> Bool {
        let now = NIODeadline.now()
        let (admitted, victim, schedule) = state.withLock { s -> (Bool, Channel?, Bool) in
            var victim: Channel?
            var schedule = false
            if s.open.count >= self.limits.maxConnections {
                schedule = !s.reportDue
                s.reportDue = true
                guard let oldest = s.open.filter({ !$0.value.busy }).min(by: { $0.value.idleSince < $1.value.idleSince }) else {
                    s.refused += 1
                    return (false, nil, schedule)
                }
                // Out of the count at once, so the slot is free even before the close has run. A
                // request that arrives in that instant is lost, as on any kept-alive connection
                // that a server closes.
                s.open[oldest.key] = nil
                s.evicted += 1
                victim = oldest.value.channel
            }
            s.open[ObjectIdentifier(channel)] = Entry(channel: channel, idleSince: now)
            return (true, victim, schedule)
        }
        victim?.close(promise: nil)
        if schedule { channel.eventLoop.scheduleTask(in: limits.logInterval) { self.report() } }
        return admitted
    }

    func remove(_ channel: Channel) {
        state.withLock { s in
            if s.open[ObjectIdentifier(channel)]?.channel === channel { s.open[ObjectIdentifier(channel)] = nil }
        }
    }

    /// A whole request has arrived; the connection may not be closed to make room until it is
    /// answered. One still arriving can be closed, which only matters at the limit: MCP
    /// requests are a few KB and arrive at once. False when the connection was just chosen to make
    /// room; the request must then not be run, since its answer could not be sent.
    func begin(_ channel: Channel) -> Bool {
        state.withLock { s in
            guard s.open[ObjectIdentifier(channel)] != nil else { return false }
            s.open[ObjectIdentifier(channel)]?.busy = true
            return true
        }
    }

    func end(_ channel: Channel) {
        let now = NIODeadline.now()
        state.withLock { s in
            s.open[ObjectIdentifier(channel)]?.busy = false
            s.open[ObjectIdentifier(channel)]?.idleSince = now
        }
    }

    private func report() {
        let (evicted, refused) = state.withLock { s in
            defer { (s.evicted, s.refused, s.reportDue) = (0, 0, false) }
            return (s.evicted, s.refused)
        }
        log("connections: at the limit of \(limits.maxConnections) in the last minute; closed \(evicted) idle and refused \(refused) new")
    }
}

private final class Handler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let app: App
    private let connections: Connections
    private var head: HTTPRequestHead?
    private var body = ByteBuffer()
    private var tooLarge = false
    /// True while a request is being answered, so the idle timer does not cut off a slow answer.
    /// A request whose body stops arriving is not busy here and is still closed after a while.
    private var busy = false
    private var firstRequest: Scheduled<Void>?
    private let firstRequestTimeout: TimeAmount
    /// The request being answered. Cancelled when the connection closes first: the caller has
    /// given up, so a change that has not been saved yet is not made (see `Tools.cancelled`).
    private var running: Task<Void, Never>?

    init(app: App, connections: Connections, firstRequestTimeout: TimeAmount) {
        self.app = app
        self.connections = connections
        self.firstRequestTimeout = firstRequestTimeout
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        firstRequest = context.eventLoop.scheduleTask(in: firstRequestTimeout) { channel.close(promise: nil) }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            firstRequest?.cancel()
            firstRequest = nil
            head = h
            body.clear()
            tooLarge = false
        case .body(var chunk):
            if body.readableBytes + chunk.readableBytes > HTTPServer.maxBody {
                tooLarge = true
            } else {
                body.writeBuffer(&chunk)
            }
        case .end:
            guard let head else { return }
            self.head = nil
            guard connections.begin(context.channel) else {
                context.close(promise: nil)
                return
            }
            let version = head.version
            let keepAlive = head.isKeepAlive
            if tooLarge {
                write(.error(statusCode: 413, .invalidRequest("Request too large")), version, keepAlive, context)
                return
            }
            let request: HTTPRequest
            do {
                request = try Self.request(head, body)
            } catch {
                write(.error(statusCode: 400, .invalidRequest("\(error)")), version, keepAlive, context)
                return
            }
            busy = true
            let app = self.app
            let loop = context.eventLoop
            nonisolated(unsafe) let ctx = context
            running = Task {
                let response = await app.handle(request)
                loop.execute { self.write(response, version, keepAlive, ctx) }
            }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        running?.cancel()
        running = nil
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is IdleStateHandler.IdleStateEvent {
            if !busy { context.close(promise: nil) }
            return
        }
        context.fireUserInboundEventTriggered(event)
    }

    private static func request(_ head: HTTPRequestHead, _ body: ByteBuffer) throws -> HTTPRequest {
        let headers = try App.headers(head.headers.map { ($0.name, $0.value) })
        let data = body.readableBytes > 0 ? Data(body.readableBytesView) : nil
        let path = String(head.uri.split(separator: "?", maxSplits: 1).first ?? Substring(head.uri))
        return HTTPRequest(method: head.method.rawValue, headers: headers, body: data, path: path)
    }

    private func write(_ response: HTTPResponse, _ version: HTTPVersion, _ keepAlive: Bool, _ context: ChannelHandlerContext) {
        busy = false
        running = nil
        var head = HTTPResponseHead(version: version, status: HTTPResponseStatus(statusCode: response.statusCode))
        for (name, value) in response.headers { head.headers.add(name: name, value: value) }
        let bytes = response.bodyData ?? Data()
        head.headers.replaceOrAdd(name: "Content-Length", value: String(bytes.count))
        if !keepAlive { head.headers.replaceOrAdd(name: "Connection", value: "close") }
        context.write(wrapOutboundOut(.head(head)), promise: nil)
        if !bytes.isEmpty {
            var buffer = context.channel.allocator.buffer(capacity: bytes.count)
            buffer.writeBytes(bytes)
            context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
        }
        let done = context.writeAndFlush(wrapOutboundOut(.end(nil)))
        let connections = self.connections
        let channel = context.channel
        done.whenComplete { _ in connections.end(channel) }
        if !keepAlive {
            done.whenComplete { _ in channel.close(promise: nil) }
        }
    }
}
