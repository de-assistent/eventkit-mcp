import Foundation
import MCP

/// Handles one HTTP request: health check, the bearer token, which person is asking, and then
/// MCP. Framework-free, so the tests call it directly; `eventkit-mcp` puts a small SwiftNIO
/// server in front, on the `host` of config.json (127.0.0.1 by default).
///
/// Every request gets a fresh MCP server and stateless transport. A client may connect anew for
/// each conversation turn and send `initialize` each time, which one long-lived server would refuse.
public struct App: Sendable {
    public static let endpoint = "/mcp"
    public static let userHeader = "X-Assistent-User"
    /// The version of the app bundle this runs from (from VERSION when the app is assembled),
    /// as `serverInfo` and the `Server` header of `/health` give it. A build that is not in an
    /// app bundle (`swift build`, the tests) has no version of its own.
    public static let version = version(of: .main)

    static func version(of bundle: Bundle) -> String {
        guard bundle.bundleIdentifier == "nl.de-assistent.eventkit-mcp",
            let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return "0.0.0-dev" }
        return version
    }

    /// How long one request may take. Clients set their timeout above this, so a change that is
    /// late is not made after the caller has given up on it.
    public static let deadline = Duration.seconds(18)

    private let config: @Sendable () throws -> Config
    private let store: WatchedStore
    private let now: @Sendable () -> Date
    private let token: String
    private let deadline: Duration

    /// `config` is asked on every request, so changes to config.json apply at once (see
    /// `ConfigFile`). While it throws, MCP requests are refused with 503.
    public init(
        config: @escaping @Sendable () throws -> Config, store: any AgendaStore, token: String,
        now: @escaping @Sendable () -> Date = { Date() }, deadline: Duration = App.deadline
    ) {
        precondition(token.utf8.count >= 32, "token must be at least 32 characters")
        self.config = config
        self.store = WatchedStore(store)
        self.token = token
        self.now = now
        self.deadline = deadline
    }

    public init(
        config: Config, store: any AgendaStore, token: String, now: @escaping @Sendable () -> Date = { Date() },
        deadline: Duration = App.deadline
    ) {
        self.init(config: { config }, store: store, token: token, now: now, deadline: deadline)
    }

    public func handle(_ request: HTTPRequest) async -> HTTPResponse {
        let path = request.path ?? Self.endpoint
        if path == "/health" && request.method.uppercased() == "GET" {
            let server = ["Server": "eventkit-mcp/\(Self.version)"]
            // Calls to Calendar and Reminders take turns; one that hangs blocks every later one.
            // One older than a minute no longer counts (see `WatchedStore.forgetAfter`).
            if let running = store.longestRunning, running > deadline {
                return .error(
                    statusCode: 503, .internalError("A call to Calendar or Reminders has been running for \(running)"),
                    extraHeaders: server)
            }
            // Still 200 when config.json does not load: the process is up. The second line says
            // whether it can answer; the reason is in the log, not here (no token is needed).
            let state = (try? self.config()) == nil ? "config: not loaded" : "config: ok"
            return .data(
                Data("ok\n\(state)\n".utf8),
                headers: server.merging([HTTPHeaderName.contentType: "text/plain"]) { a, _ in a })
        }
        guard path == Self.endpoint else {
            return .error(statusCode: 404, .invalidRequest("Not Found"))
        }
        guard authorized(request) else {
            return .error(
                statusCode: 401, .invalidRequest("Unauthorized"),
                extraHeaders: [HTTPHeaderName.wwwAuthenticate: "Bearer"])
        }
        let config: Config
        do {
            config = try self.config()
        } catch {
            return .error(statusCode: 503, .internalError("config.json does not load; see the log"))
        }
        guard let userID = request.header(Self.userHeader)?.trimmingCharacters(in: .whitespaces),
            let user = config.users[userID.lowercased()]
        else {
            return .error(statusCode: 403, .invalidRequest("Unknown or missing \(Self.userHeader)"))
        }
        return await mcp(request, user: user, config: config)
    }

    /// The headers of a request by lowercased name, with repeats joined by ", " as HTTP allows,
    /// so two spellings of one name cannot be read as either. Throws when the token, the person or
    /// the host is sent more than once: those must be unambiguous.
    public static func headers(_ fields: some Sequence<(String, String)>) throws -> [String: String] {
        let single: Set<String> = [HTTPHeaderName.authorization.lowercased(), userHeader.lowercased(), HTTPHeaderName.host.lowercased()]
        var headers: [String: String] = [:]
        for (name, value) in fields {
            let name = name.lowercased()
            if let old = headers[name] {
                if single.contains(name) { throw RepeatedHeader(name: name) }
                headers[name] = "\(old), \(value)"
            } else {
                headers[name] = value
            }
        }
        return headers
    }

    public struct RepeatedHeader: Error, CustomStringConvertible {
        public let name: String
        public var description: String { "\(name) sent more than once" }
    }

    private func authorized(_ request: HTTPRequest) -> Bool {
        guard let header = request.header(HTTPHeaderName.authorization) else { return false }
        let prefix = "Bearer "
        guard header.hasPrefix(prefix) else { return false }
        return constantTimeEquals(String(header.dropFirst(prefix.count)), token)
    }

    private func mcp(_ request: HTTPRequest, user: UserScope, config: Config) async -> HTTPResponse {
        // A batch (JSON-RPC 2.0, which protocol version 2025-03-26 allows) is answered one message
        // at a time: the transport takes single messages only.
        let parsed = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
        let batch = parsed as? [Any]
        if let batch, batch.isEmpty {
            return .error(statusCode: 400, .invalidRequest("An empty batch"))
        }
        let messages =
            batch?.map { element in
                HTTPRequest(
                    method: request.method, headers: request.headers,
                    body: try? JSONSerialization.data(withJSONObject: element, options: .fragmentsAllowed),
                    path: request.path)
            } ?? [request]

        let cancelled = Flag()
        // Set by whichever comes first: the answer, or the deadline.
        let settled = Flag()
        let tools = Tools(
            store: store, dates: Dates(timeZone: config.resolvedTimeZone), now: now, cancelled: { cancelled.isSet })
        let server = Server(
            name: "eventkit-mcp",
            version: Self.version,
            title: "Calendar and Reminders",
            instructions: """
                Apple Calendar and Apple Reminders of \(user.name), on a Mac. \
                Dates are local time (\(config.resolvedTimeZone.identifier)). Use the ids from the \
                list tools to change or delete items. To finish a reminder, set completed=true \
                rather than deleting it.
                """,
            capabilities: .init(tools: .init(listChanged: false))
        )
        await server.withMethodHandler(ListTools.self) { _ in
            .init(tools: Tools.definitions)
        }
        await server.withMethodHandler(CallTool.self) { params in
            // An unknown tool is a protocol error (invalid params), not a failed tool call.
            guard Tools.definitions.contains(where: { $0.name == params.name }) else {
                throw MCPError.invalidParams("Unknown tool: \(params.name)")
            }
            return await tools.call(name: params.name, arguments: params.arguments, user: user)
        }

        // Only clients on this Mac talk to this server: a Host header, when there is one, must be
        // local, so a web page cannot reach it through DNS rebinding.
        let localHosts = ["127.0.0.1:*", "localhost:*", "[::1]:*", "127.0.0.1", "localhost", "[::1]"]
        let transport = StatelessHTTPServerTransport(
            validationPipeline: StandardValidationPipeline(validators: [
                OriginValidator(allowedHosts: localHosts, allowedOrigins: []),
                AcceptHeaderValidator(mode: .jsonOnly),
                ContentTypeValidator(),
                ProtocolVersionValidator(),
            ]))
        do {
            try await server.start(transport: transport)
        } catch {
            return .error(statusCode: 500, .internalError("Could not start MCP server: \(error)"))
        }
        // A request that takes too long (a call to Calendar that never returns, a message the
        // server never answers) is ended here; a change that has not been saved by then is not made.
        let deadline = self.deadline
        let timer = Task {
            try? await Task.sleep(for: deadline)
            guard !Task.isCancelled, settled.setFirst() else { return }
            cancelled.set()
            await server.stop()
        }
        // The HTTP server cancels this task when the connection closes before the answer.
        let responses = await withTaskCancellationHandler {
            var responses: [HTTPResponse] = []
            for message in messages {
                if let refusal = Self.refusal(message) {
                    responses.append(refusal)
                } else {
                    responses.append(await transport.handleRequest(message))
                }
            }
            return responses
        } onCancel: {
            cancelled.set()
        }
        let inTime = settled.setFirst()
        timer.cancel()
        await server.stop()
        if !inTime {
            return .error(
                statusCode: 504,
                .internalError(
                    "No answer from Calendar or Reminders within \(deadline). The outcome is unknown: a change "
                        + "that was already being saved may still have been made. Look it up with the list "
                        + "tools before trying again, so it is not made twice."))
        }
        guard batch != nil else { return responses[0] }
        let answers = responses.compactMap { $0.bodyData.flatMap { try? JSONSerialization.jsonObject(with: $0) } }
        if answers.isEmpty { return .accepted() }
        guard let data = try? JSONSerialization.data(withJSONObject: answers) else {
            return .error(statusCode: 500, .internalError("Could not write the answer to a batch"))
        }
        return .data(data, headers: [HTTPHeaderName.contentType: "application/json"])
    }

    /// The answer to a message that the MCP library would answer wrongly, or `nil` to pass it on:
    /// an id that is neither a string nor an integer (the library takes it for a notification and
    /// does not answer), and `tools/call` without a tool name or with arguments that are not an
    /// object (the library calls that an internal error rather than invalid params).
    static func refusal(_ request: HTTPRequest) -> HTTPResponse? {
        guard let body = request.body,
            let message = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
            message["method"] is String
        else { return nil }
        if let id = message["id"], !(id is String), !Self.isInteger(id) {
            return rpcError(id: NSNull(), .invalidRequest("The id must be a string or an integer"))
        }
        guard let id = message["id"], message["method"] as? String == "tools/call" else { return nil }
        guard let params = message["params"] as? [String: Any], params["name"] is String else {
            return rpcError(id: id, .invalidParams("tools/call needs params with the name of a tool"))
        }
        if let arguments = params["arguments"], !(arguments is NSNull), !(arguments is [String: Any]) {
            return rpcError(id: id, .invalidParams("The arguments of tools/call must be an object"))
        }
        return nil
    }

    private static func isInteger(_ value: Any) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return Int(exactly: number.doubleValue) != nil
    }

    private static func rpcError(id: Any, _ error: MCPError) -> HTTPResponse {
        let body: [String: Any] = [
            "jsonrpc": "2.0", "id": id,
            "error": ["code": error.code, "message": error.errorDescription ?? "Error"],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return .data(data, headers: [HTTPHeaderName.contentType: "application/json"])
    }
}

/// A flag that is set once, from any task.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }

    /// Sets the flag; true when this call did, false when it was set already.
    func setFirst() -> Bool {
        lock.withLock {
            defer { value = true }
            return !value
        }
    }
}

/// Compares without stopping at the first difference, so timing does not reveal the token.
func constantTimeEquals(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8)
    let y = Array(b.utf8)
    var diff = UInt8(x.count == y.count ? 0 : 1)
    for i in 0..<max(x.count, y.count) {
        diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0)
    }
    return diff == 0
}
