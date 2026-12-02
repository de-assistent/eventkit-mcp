import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import Testing

/// Hands out a config with the first time zone on the first read and the second on every read
/// after it, as config.json does when `timeZone` is changed while a request runs.
private final class ChangingZone: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    let zones: (String, String)

    init(_ first: String, then second: String) { zones = (first, second) }

    func config() -> Config {
        let zone = lock.withLock {
            defer { reads += 1 }
            return reads == 0 ? zones.0 : zones.1
        }
        return Config(timeZone: zone, users: ["alex": alex])
    }
}

@Suite struct RequestTimeZoneTests {
    @Test func everyStoreCallOfARequestGetsTheZoneThatRequestRead() async {
        let store = FakeStore(lists: ["Reminders"], calendars: ["Family", "Alex"])
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: fixedNow, end: fixedNow.addingTimeInterval(3600)))
        let source = ChangingZone("Asia/Tokyo", then: "Europe/Amsterdam")
        let app = App(config: { source.config() }, store: store, token: token, now: { fixedNow })
        // Looks the event up, then saves it: two calls to the store in one request.
        let body = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"calendar_update_event","arguments":{"id":"1","title":"Late dinner"}}}"#

        #expect(await app.handle(post(body)).statusCode == 200)
        let first = await store.zones
        #expect(first.count == 2)
        #expect(first.allSatisfy { $0 == "Asia/Tokyo" })

        #expect(await app.handle(post(body)).statusCode == 200)
        let second = await store.zones.dropFirst(first.count)
        #expect(second.count == 2)
        #expect(second.allSatisfy { $0 == "Europe/Amsterdam" })
    }

    @Test func toolsPassTheirOwnZone() async {
        let store = FakeStore(lists: ["Reminders", "Family"], calendars: ["Family", "Alex"])
        let tokyo = Dates(timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        let tools = Tools(store: store, dates: tokyo, now: { fixedNow })
        _ = await call(tools, "reminders_add", ["title": "Milk", "due": "2026-12-05"])
        _ = await call(tools, "reminders_list")
        _ = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00"])
        _ = await call(tools, "calendar_events")
        let zones = await store.zones
        #expect(zones.count == 4)
        #expect(Set(zones) == ["Asia/Tokyo"])
    }
}
