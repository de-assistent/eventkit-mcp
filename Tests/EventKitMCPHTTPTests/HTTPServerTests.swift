import EventKitMCPHTTP
import EventKitMCPTestSupport
import Foundation
import NIOCore
import Testing

/// The listener over a real socket on 127.0.0.1, with the fake store. One at a time: the timing
/// tests wait for timeouts of a few hundred milliseconds.
@Suite(.serialized) struct HTTPServerTests {
    @Test func aBodyOfOneMebibyteIsReadAndOneByteMoreGets413() async throws {
        try await withServer { port in
            let client = try await Client.connect(port)
            let limit = HTTPServer.maxBody
            #expect(limit == 1 << 20)
            // Exactly at the limit the request reaches the app, which wants a token.
            let atLimit = try await client.post(String(repeating: " ", count: limit), auth: nil)
            #expect(atLimit.status == 401)
            let over = try await client.post(String(repeating: " ", count: limit + 1))
            #expect(over.status == 413)
            #expect(over.text.contains("Request too large"))
            // The connection stays usable after a 413.
            #expect(try await client.get("/health").status == 200)
        }
    }

    @Test func keepsTheConnectionOpenAcrossRequests() async throws {
        try await withServer { port in
            let client = try await Client.connect(port)
            let first = try await client.get("/health")
            #expect(first.status == 200)
            #expect(first.headers["connection"] == nil)
            let second = try await client.post(initialize)
            #expect(second.status == 200)
            #expect(second.text.contains("serverInfo"))
            #expect(try await client.get("/health").status == 200)
        }
    }

    @Test func closesAfterARequestThatAsksForIt() async throws {
        try await withServer { port in
            let client = try await Client.connect(port)
            let response = try await client.get("/health", extra: "Connection: close\r\n")
            #expect(response.status == 200)
            #expect(response.headers["connection"] == "close")
            #expect(try await client.closed(within: 2))
            // HTTP/1.0 without keep-alive is closed too.
            let old = try await Client.connect(port)
            #expect(try await old.get("/health", version: "HTTP/1.0").status == 200)
            #expect(try await old.closed(within: 2))
        }
    }

    @Test func theQueryIsNotPartOfThePath() async throws {
        try await withServer { port in
            let client = try await Client.connect(port)
            let health = try await client.get("/health?probe=1&x=%3F")
            #expect(health.status == 200)
            #expect(health.text.hasPrefix("ok\n"))
            #expect(try await client.post(initialize, path: "/mcp?session=1").status == 200)
            #expect(try await client.get("/healthz").status == 404)
            #expect(try await client.get("/health/extra?probe").status == 404)
            #expect(try await client.post(initialize, path: "/mcp/x?y").status == 404)
        }
    }

    @Test func aRepeatedTokenOrPersonGets400AndOtherRepeatsAreJoined() async throws {
        try await withServer { port in
            let client = try await Client.connect(port)
            let twoTokens = try await client.post(initialize, extra: "Authorization: Bearer \(token)\r\n")
            #expect(twoTokens.status == 400)
            #expect(twoTokens.text.contains("authorization sent more than once"))
            let twoPeople = try await client.post(initialize, extra: "x-assistent-user: sam\r\n")
            #expect(twoPeople.status == 400)
            // Any other header may repeat; the connection is still fine after a 400.
            let twoAccepts = try await client.post(initialize, extra: "Accept: application/json\r\n")
            #expect(twoAccepts.status == 200)
        }
    }

    @Test func aConnectionThatSendsNothingIsClosed() async throws {
        var limits = HTTPServer.Limits()
        limits.firstRequestTimeout = .milliseconds(200)
        try await withServer(limits) { port in
            let silent = try await Client.connect(port)
            let started = Date()
            #expect(try await silent.closed(within: 3))
            #expect(Date().timeIntervalSince(started) > 0.1)
            // A request in time cancels it: after the timeout the connection still answers.
            let busy = try await Client.connect(port)
            #expect(try await busy.get("/health").status == 200)
            #expect(try await !busy.closed(within: 0.5))
            #expect(try await busy.get("/health").status == 200)
        }
    }

    @Test func anIdleConnectionIsClosedButNotOneWaitingForItsAnswer() async throws {
        var limits = HTTPServer.Limits()
        limits.idleTimeout = .milliseconds(300)
        let store = FakeStore(lists: ["Reminders"], calendars: ["Family"])
        await store.hold(for: .milliseconds(900))
        try await withServer(limits, store: store) { port in
            let client = try await Client.connect(port)
            // The answer takes three idle timeouts; the connection stays open for it.
            let slow = try await client.post(listsCall)
            #expect(slow.status == 200)
            #expect(slow.text.contains("Reminders"))
            #expect(try await client.closed(within: 3))
        }
    }

    @Test func atTheLimitTheConnectionIdleLongestMakesRoom() async throws {
        var limits = HTTPServer.Limits()
        limits.maxConnections = 2
        limits.logInterval = .milliseconds(100)
        let log = LogLines()
        try await withServer(limits, log: log.add) { port in
            let first = try await Client.connect(port)
            #expect(try await first.get("/health").status == 200)
            let second = try await Client.connect(port)
            #expect(try await second.get("/health").status == 200)
            // Used again, so now the first is the one idle longest.
            #expect(try await first.get("/health").status == 200)
            let third = try await Client.connect(port)
            #expect(try await third.get("/health").status == 200)
            #expect(try await second.closed(within: 2))
            #expect(try await first.get("/health").status == 200)
            #expect(try await third.get("/health").status == 200)
            try await Task.sleep(for: .milliseconds(500))
            #expect(log.all == ["connections: at the limit of 2 in the last minute; closed 1 idle and refused 0 new"])
        }
    }

    @Test func whenEveryConnectionIsBusyANewOneIsRefused() async throws {
        var limits = HTTPServer.Limits()
        limits.maxConnections = 1
        limits.logInterval = .milliseconds(100)
        let log = LogLines()
        let store = FakeStore(lists: ["Reminders"], calendars: ["Family"])
        await store.hold(for: .milliseconds(1500))
        try await withServer(limits, store: store, log: log.add) { port in
            let busy = try await Client.connect(port)
            async let answer = busy.post(listsCall)
            try await Task.sleep(for: .milliseconds(300))
            let refused = try await Client.connect(port)
            #expect(try await refused.closed(within: 1))
            // The busy one was not closed to make room.
            #expect(try await answer.status == 200)
            try await Task.sleep(for: .milliseconds(300))
            #expect(log.all == ["connections: at the limit of 1 in the last minute; closed 0 idle and refused 1 new"])
            // Once it is idle again, it makes room for the next one.
            let next = try await Client.connect(port)
            #expect(try await next.get("/health").status == 200)
            #expect(try await busy.closed(within: 2))
        }
    }

    /// The request of the curl example in the README, and the answers it names for a missing or
    /// wrong header.
    @Test func theReadmeExampleListsTheToolsAndItsHeadersAreNeeded() async throws {
        try await withServer { port in
            let body = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
            let all = [
                "Authorization": "Bearer \(token)", "X-Assistent-User": "alex", "Accept": "application/json",
                "Content-Type": "application/json",
            ]
            func send(_ headers: [String: String]) async throws -> Response {
                let client = try await Client.connect(port)
                var head = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nUser-Agent: curl/8.7.1\r\n"
                for (name, value) in headers { head += "\(name): \(value)\r\n" }
                try await client.send(head + "Content-Length: \(body.utf8.count)\r\n\r\n" + body)
                return try await client.response()
            }
            let ok = try await send(all)
            #expect(ok.status == 200)
            let result = (try? JSONSerialization.jsonObject(with: ok.body)) as? [String: Any]
            #expect(((result?["result"] as? [String: Any])?["tools"] as? [Any])?.count == 10)

            #expect(try await send(all.filter { $0.key != "Authorization" }).status == 401)
            #expect(try await send(all.merging(["Authorization": "Bearer wrong"]) { $1 }).status == 401)
            #expect(try await send(all.filter { $0.key != "X-Assistent-User" }).status == 403)
            #expect(try await send(all.merging(["X-Assistent-User": "mallory"]) { $1 }).status == 403)
            #expect(try await send(all.filter { $0.key != "Accept" }).status == 406)
            #expect(try await send(all.merging(["Accept": "*/*"]) { $1 }).status == 406)
            #expect(try await send(all.filter { $0.key != "Content-Type" }).status == 415)
            #expect(try await send(all.merging(["Origin": "https://example.com"]) { $1 }).status == 403)
        }
    }

    @Test func theDefaultsStayAsTheyAre() {
        let limits = HTTPServer.Limits()
        #expect(limits.idleTimeout == .seconds(120))
        #expect(limits.firstRequestTimeout == .seconds(10))
        #expect(limits.maxConnections == 128)
        #expect(limits.logInterval == .minutes(1))
    }
}
