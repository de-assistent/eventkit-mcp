import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

let token = String(repeating: "t", count: 40)

func makeApp() -> (App, FakeStore) {
    let store = FakeStore(lists: ["Reminders", "Family", "Sam"], calendars: ["Family"])
    let config = Config(
        timeZone: "Europe/Amsterdam",
        users: ["alex": alex, "sam": sam])
    return (App(config: config, store: store, token: token, now: { fixedNow }), store)
}

func post(_ body: String, user: String? = "alex", auth: String? = "Bearer \(token)", host: String? = nil)
    -> HTTPRequest
{
    var headers = [
        "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
        "MCP-Protocol-Version": "2025-06-18",
    ]
    if let host { headers["Host"] = host }
    if let user { headers["X-Assistent-User"] = user }
    if let auth { headers["Authorization"] = auth }
    return HTTPRequest(method: "POST", headers: headers, body: Data(body.utf8), path: "/mcp")
}

func json(_ response: HTTPResponse) -> [String: Any] {
    guard let data = response.bodyData else { return [:] }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

let initialize = """
    {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
    """

@Suite struct AppTests {
    @Test func healthNeedsNoToken() async {
        let (app, _) = makeApp()
        let r = await app.handle(HTTPRequest(method: "GET", path: "/health"))
        #expect(r.statusCode == 200)
    }

    @Test func refusesAWrongOrMissingToken() async {
        let (app, _) = makeApp()
        #expect(await app.handle(post(initialize, auth: nil)).statusCode == 401)
        #expect(await app.handle(post(initialize, auth: "Bearer wrong")).statusCode == 401)
        #expect(await app.handle(post(initialize, auth: "Bearer \(token)x")).statusCode == 401)
    }

    @Test func refusesAnUnknownUser() async {
        let (app, _) = makeApp()
        #expect(await app.handle(post(initialize, user: nil)).statusCode == 403)
        #expect(await app.handle(post(initialize, user: "mallory")).statusCode == 403)
    }

    @Test func refusesAnUnknownHost() async {
        let (app, _) = makeApp()
        // Clients connect from this Mac; any other Host is refused.
        #expect(await app.handle(post(initialize)).statusCode == 200)
        #expect(await app.handle(post(initialize, host: "localhost:8790")).statusCode == 200)
        #expect(await app.handle(post(initialize, host: "evil.example")).statusCode == 421)
    }

    @Test func initializeWorksOnEveryRequest() async {
        let (app, _) = makeApp()
        for _ in 0..<2 {
            let r = await app.handle(post(initialize))
            #expect(r.statusCode == 200)
            let result = json(r)["result"] as? [String: Any]
            #expect((result?["serverInfo"] as? [String: Any])?["name"] as? String == "eventkit-mcp")
            #expect((result?["instructions"] as? String)?.contains("Alex") == true)
        }
    }

    @Test func listsToolsWithHints() async {
        let (app, _) = makeApp()
        let r = await app.handle(post(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#))
        let tools = (json(r)["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        #expect(tools.count == 10)
        let byName = Dictionary(uniqueKeysWithValues: tools.map { ($0["name"] as! String, $0) })
        #expect((byName["reminders_list"]?["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true)
        #expect((byName["reminders_add"]?["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == false)
        #expect((byName["calendar_delete_event"]?["annotations"] as? [String: Any])?["destructiveHint"] as? Bool == true)
    }

    @Test func callsAToolAsThePersonInTheHeader() async {
        let (app, store) = makeApp()
        let body = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"reminders_add","arguments":{"title":"Melk"}}}"#
        let asAlex = await app.handle(post(body, user: "alex"))
        #expect(asAlex.statusCode == 200)
        let asSam = await app.handle(post(body, user: "Sam"))
        #expect(asSam.statusCode == 200)
        // Each person's default list.
        #expect(await store.reminderItems.map(\.listID) == ["Reminders", "Sam"])
    }

    @Test func notificationsAreAccepted() async {
        let (app, _) = makeApp()
        let r = await app.handle(post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        #expect(r.statusCode == 202)
    }
}

