import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

@Suite struct DateParserTests {
    @Test func anOffsetOrZWithoutSeconds() {
        #expect(dates.formatTime(dates.parse("2026-12-05T10:00+01:00")!.date) == "2026-12-05T10:00:00+01:00")
        #expect(dates.formatTime(dates.parse("2026-12-05T09:00Z")!.date) == "2026-12-05T10:00:00+01:00")
        #expect(dates.formatTime(dates.parse("2026-12-05T10:00-05:00")!.date) == "2026-12-05T16:00:00+01:00")
        #expect(dates.formatTime(dates.parse("2026-12-05T10:00:30")!.date) == "2026-12-05T10:00:30+01:00")
    }

    @Test func theYearHasFourDigits() {
        #expect(dates.parse("26-12-05T10:00") == nil)
        #expect(dates.parse("026-12-05T10:00") == nil)
        #expect(dates.parse("26-12-05") == nil)
        #expect(dates.parse("2026-12-5") == nil)
        #expect(dates.parse("2026-12-05T25:00") == nil)
        #expect(dates.parse("2026-12-05T10:60") == nil)
        #expect(dates.parse("2026-12-05T10") == nil)
        #expect(dates.parse("2026-12-05T+9:00") == nil)
        #expect(dates.parse("2026-12-05T-1:00") == nil)
    }

    @Test func aMissingLeadingZeroStillReadsAsBefore() {
        #expect(dates.formatTime(dates.parse("2026-12-05T9:00")!.date) == "2026-12-05T09:00:00+01:00")
        #expect(dates.formatTime(dates.parse("2026-1-5 9:05")!.date) == "2026-01-05T09:05:00+01:00")
        #expect(dates.formatTime(dates.parse("2026-12-05T10:0:5")!.date) == "2026-12-05T10:00:05+01:00")
        #expect(dates.problem("2027-03-28T2:30").contains("does not exist"))
        // A day alone keeps its two-digit month and day.
        #expect(dates.parse("2026-12-5") == nil)
    }

    @Test func aTimeTheClocksSkipSaysSo() async {
        #expect(dates.parse("2027-03-28T02:30") == nil)
        #expect(dates.problem("2027-03-28T02:30").contains("does not exist in Europe/Amsterdam"))
        #expect(dates.problem("morgen") == "Cannot read the date \"morgen\"")
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", ["title": "x", "start": "2027-03-28T02:30"])
        #expect(r.error?.contains("the clocks move forward") == true)
        #expect(await store.eventItems.isEmpty)
        // The hour after the gap and the hour that repeats in October still work.
        #expect(dates.formatTime(dates.parse("2027-03-28T03:30")!.date) == "2027-03-28T03:30:00+02:00")
        #expect(dates.parse("2027-10-31T02:30") != nil)
    }
}

@Suite struct ToolHintTests {
    @Test func updatesAreDestructiveAddsAreNot() {
        let hints = Dictionary(uniqueKeysWithValues: Tools.definitions.map { ($0.name, $0.annotations) })
        for name in ["reminders_update", "calendar_update_event", "reminders_delete", "calendar_delete_event"] {
            #expect(hints[name]?.destructiveHint == true, "\(name)")
            #expect(hints[name]?.readOnlyHint == false, "\(name)")
        }
        for name in ["reminders_add", "calendar_add_event"] {
            #expect(hints[name]?.destructiveHint == false, "\(name)")
        }
        #expect(hints["calendar_events"]?.readOnlyHint == true)
    }
}

@Suite struct CancelledCallTests {
    @Test func nothingIsSavedOnceTheCallerHasGivenUp() async {
        let store = FakeStore(lists: ["Reminders", "Family"], calendars: ["Family", "Alex"])
        await store.seed(Reminder(id: "r", title: "Milk", listID: "Reminders"))
        let tools = Tools(store: store, dates: dates, now: { fixedNow }, cancelled: { true })
        for (name, args) in [
            ("reminders_add", ["title": "Bread"]), ("calendar_add_event", ["title": "x", "start": "2026-12-05T10:00"]),
            ("reminders_update", ["id": "r", "title": "Oat milk"]), ("reminders_delete", ["id": "r"]),
        ] as [(String, [String: Value])] {
            let r = await call(tools, name, args)
            #expect(r.error?.contains("cancelled") == true, "\(name)")
        }
        #expect(await store.reminderItems.map(\.title) == ["Milk"])
        #expect(await store.eventItems.isEmpty)
        // Reading still works.
        #expect(await call(tools, "reminders_list").error == nil)
    }
}

/// A store whose calls to the calendars take a while, as a hanging EventKit would. With
/// `writeDelay`, adding an event waits that long first, as a change that waits for its turn
/// behind a slow call does.
actor SlowStore: AgendaStore {
    let inner: FakeStore
    let delay: Duration
    let writeDelay: Duration
    init(_ inner: FakeStore, delay: Duration, writeDelay: Duration = .zero) {
        self.inner = inner
        self.delay = delay
        self.writeDelay = writeDelay
    }
    func reminderLists() async throws -> [CalendarInfo] { try await inner.reminderLists() }
    func reminders(lists: [String], includeCompleted: Bool, timeZone: TimeZone) async throws -> [Reminder] {
        try await inner.reminders(lists: lists, includeCompleted: includeCompleted, timeZone: timeZone)
    }
    func reminder(id: String, timeZone: TimeZone) async throws -> Reminder? { try await inner.reminder(id: id, timeZone: timeZone) }
    func addReminder(_ r: NewReminder, timeZone: TimeZone) async throws -> Reminder {
        try await inner.addReminder(r, timeZone: timeZone)
    }
    func updateReminder(id: String, _ c: ReminderChange, timeZone: TimeZone) async throws -> Reminder {
        try await inner.updateReminder(id: id, c, timeZone: timeZone)
    }
    func deleteReminder(id: String) async throws { try await inner.deleteReminder(id: id) }
    func calendars() async throws -> [CalendarInfo] {
        try? await Task.sleep(for: delay)
        return try await inner.calendars()
    }
    func events(calendars: [String], from: Date, to: Date, timeZone: TimeZone) async throws -> [Event] {
        try await inner.events(calendars: calendars, from: from, to: to, timeZone: timeZone)
    }
    func event(id: String, timeZone: TimeZone) async throws -> Event? { try await inner.event(id: id, timeZone: timeZone) }
    func addEvent(_ e: NewEvent, timeZone: TimeZone) async throws -> Event {
        if writeDelay > .zero { try? await Task.sleep(for: writeDelay) }
        return try await inner.addEvent(e, timeZone: timeZone)
    }
    func updateEvent(id: String, _ c: EventChange, timeZone: TimeZone) async throws -> Event {
        try await inner.updateEvent(id: id, c, timeZone: timeZone)
    }
    func deleteEvent(id: String) async throws { try await inner.deleteEvent(id: id) }
    func route(from: String, to: String, mode: TravelMode, arrival: Date) async throws -> Route {
        try await inner.route(from: from, to: to, mode: mode, arrival: arrival)
    }

    func findPlace(_ query: String) async throws -> Place { try await inner.findPlace(query) }
}

@Suite struct DeadlineTests {
    @Test func aSlowCallIsAnsweredAtTheDeadlineAndNotSavedLater() async throws {
        let inner = FakeStore(lists: ["Reminders"], calendars: ["Family", "Alex"])
        let app = App(
            config: Config(timeZone: "Europe/Amsterdam", users: ["alex": alex]),
            store: SlowStore(inner, delay: .seconds(3)), token: token, now: { fixedNow },
            deadline: .milliseconds(300))
        let body = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"calendar_add_event","arguments":{"title":"x","start":"2026-12-05T10:00"}}}"#
        let started = ContinuousClock.now
        let r = await app.handle(post(body))
        #expect(r.statusCode == 504)
        // The caller must not read a 504 as "nothing happened" and retry blindly.
        let message = (json(r)["error"] as? [String: Any])?["message"] as? String
        #expect(message?.contains("may still have been made") == true)
        // Answered at the deadline, long before the slow call ends (wide margins for a busy runner).
        #expect(ContinuousClock.now - started < .seconds(2))
        // The call to the calendars is still running, longer than the deadline.
        try await Task.sleep(for: .milliseconds(100))
        let health = await app.handle(HTTPRequest(method: "GET", path: "/health"))
        #expect(health.statusCode == 503)
        // Wait for the slow call to end instead of sleeping a fixed time.
        var healthy = false
        for _ in 0..<200 where !healthy {
            try await Task.sleep(for: .milliseconds(50))
            healthy = await app.handle(HTTPRequest(method: "GET", path: "/health")).statusCode == 200
        }
        #expect(healthy)
        #expect(await inner.eventItems.isEmpty)
        // Reading still works afterwards.
        let reminders = #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"reminders_lists","arguments":{}}}"#
        #expect(await app.handle(post(reminders)).statusCode == 200)
    }

    /// The change passed the check in `Tools` and then waited in the store past the deadline:
    /// the store must not save it after the caller got its 504.
    @Test func aChangeThatWaitedInTheStoreIsNotSavedLater() async throws {
        let inner = FakeStore(lists: ["Reminders"], calendars: ["Family", "Alex"])
        let app = App(
            config: Config(timeZone: "Europe/Amsterdam", users: ["alex": alex]),
            store: SlowStore(inner, delay: .zero, writeDelay: .milliseconds(500)), token: token, now: { fixedNow },
            deadline: .milliseconds(150))
        let body = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"calendar_add_event","arguments":{"title":"x","start":"2026-12-05T10:00"}}}"#
        #expect(await app.handle(post(body)).statusCode == 504)
        try await Task.sleep(for: .milliseconds(700))
        #expect(await inner.eventItems.isEmpty)
    }

    @Test func theStoreSeesWhetherItsCallerGaveUp() async throws {
        let store = FakeStore(lists: ["Reminders"], calendars: ["Family"])
        await #expect(throws: StoreError.cancelled) {
            try await StoreCall.$cancelled.withValue({ true }) {
                try await store.addReminder(
                    NewReminder(title: "Milk", listID: "Reminders", due: nil, notes: nil, priority: .none),
                    timeZone: amsterdam)
            }
        }
        _ = try await store.addReminder(
            NewReminder(title: "Milk", listID: "Reminders", due: nil, notes: nil, priority: .none), timeZone: amsterdam)
        #expect(await store.reminderItems.count == 1)
    }

    /// What the HTTP server does when the connection closes: it cancels the task that runs
    /// `App.handle`. The change must then not be made, also well before the deadline.
    @Test func aCancelledRequestIsNotSaved() async throws {
        let inner = FakeStore(lists: ["Reminders"], calendars: ["Family", "Alex"])
        let app = App(
            config: Config(timeZone: "Europe/Amsterdam", users: ["alex": alex]),
            store: SlowStore(inner, delay: .milliseconds(300)), token: token, now: { fixedNow },
            deadline: .seconds(10))
        let body = #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"calendar_add_event","arguments":{"title":"x","start":"2026-12-05T10:00"}}}"#
        let request = Task { await app.handle(post(body)) }
        try await Task.sleep(for: .milliseconds(50))
        request.cancel()
        let r = await request.value
        #expect(json(r)["result"].flatMap { $0 as? [String: Any] }?["isError"] as? Bool == true)
        #expect(await inner.eventItems.isEmpty)
    }
}

@Suite struct PersonLookupTests {
    /// config.json with a user key written with capitals.
    let text = #"""
        {"timeZone": "Europe/Amsterdam", "users": {
          "Alex": {"name": "Alex", "reminderLists": ["Reminders"], "calendars": ["Family"]},
          "sam": {"name": "Sam", "reminderLists": ["Sam"], "calendars": ["Family"]}}}
        """#

    func tempFile(_ text: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("people-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("config.json")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aUserIdWithCapitalsServesThatPersonAndTheOthers() async throws {
        let url = try tempFile(text)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let config = try Config.load(from: url)
        #expect(config.users.keys.sorted() == ["alex", "sam"])
        let store = FakeStore(lists: ["Reminders", "Sam"], calendars: ["Family"])
        let app = App(config: config, store: store, token: token, now: { fixedNow })
        let body = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"reminders_add","arguments":{"title":"Milk"}}}"#
        #expect(await app.handle(post(body, user: "alex")).statusCode == 200)
        #expect(await app.handle(post(body, user: "Alex")).statusCode == 200)
        #expect(await app.handle(post(body, user: "sam")).statusCode == 200)
        #expect(await store.reminderItems.map(\.listID) == ["Reminders", "Reminders", "Sam"])
        #expect(await app.handle(post(body, user: "kim")).statusCode == 403)
    }

    @Test func twoKeysThatAreOneIdInLowercaseAreRefused() throws {
        let both = #"{"users": {"Alex": {"name": "A", "calendars": ["Family"]}, "alex": {"name": "B", "calendars": ["Work"]}}}"#
        let url = try tempFile(both)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(throws: ConfigError.self) { try Config.load(from: url) }
        #expect(throws: ConfigError.self) { try Config(users: ["Alex": alex, "alex": sam]).validate() }
        #expect((try? Config(users: ["alex": alex, "sam": sam]).validate()) != nil)
    }

    @Test func theWindowChangesThePersonUnderTheKeyAsWritten() throws {
        let url = try tempFile(text)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let saved = try Config.update(user: "alex", at: url) { old in
            var scope = old
            scope.reminderLists = ["Family"]
            return scope
        }
        #expect(saved.users["alex"]?.reminderLists == ["Family"])
        let users = (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])?["users"] as? [String: Any]
        #expect(users?.keys.sorted() == ["Alex", "sam"])
        #expect(try Config.load(from: url).users["alex"]?.reminderLists == ["Family"])
    }
}

@Suite struct VersionTests {
    @Test func theServerReportsTheAppVersion() async {
        let (app, _) = makeApp()
        let health = await app.handle(HTTPRequest(method: "GET", path: "/health"))
        #expect(health.headers["Server"] == "eventkit-mcp/\(App.version)")
        let r = await app.handle(post(initialize))
        let info = (json(r)["result"] as? [String: Any])?["serverInfo"] as? [String: Any]
        #expect(info?["version"] as? String == App.version)
        // Outside the app bundle (here: the test runner) there is no version of its own.
        #expect(App.version == "0.0.0-dev")
    }
}

@Suite struct JSONRPCTests {
    func array(_ response: HTTPResponse) -> [[String: Any]] {
        guard let data = response.bodyData else { return [] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
    }

    @Test func aBatchGetsOneAnswerPerRequest() async {
        let (app, _) = makeApp()
        let body = """
            [{"jsonrpc":"2.0","id":1,"method":"tools/list"},
             {"jsonrpc":"2.0","method":"notifications/initialized"},
             {"jsonrpc":"2.0","id":"b","method":"tools/call","params":{"name":"reminders_lists","arguments":{}}}]
            """
        let r = await app.handle(post(body))
        #expect(r.statusCode == 200)
        let answers = array(r)
        #expect(answers.count == 2)
        #expect(answers.first?["id"] as? Int == 1)
        #expect(answers.last?["id"] as? String == "b")
        #expect(answers.allSatisfy { $0["result"] != nil })

        #expect(await app.handle(post("[]")).statusCode == 400)
        #expect(await app.handle(post(#"[{"jsonrpc":"2.0","method":"notifications/initialized"}]"#)).statusCode == 202)
    }

    func error(_ response: HTTPResponse) -> (code: Int?, id: Any?) {
        let e = json(response)["error"] as? [String: Any]
        return (e?["code"] as? Int, json(response)["id"])
    }

    @Test func badToolCallParamsAreInvalidParams() async {
        let (app, _) = makeApp()
        for params in ["", #","params":{}"#, #","params":{"name":3}"#, #","params":{"name":"reminders_lists","arguments":[1]}"#] {
            let r = await app.handle(post(#"{"jsonrpc":"2.0","id":4,"method":"tools/call"\#(params)}"#))
            #expect(error(r).code == -32602, "\(params)")
            #expect(error(r).id as? Int == 4)
        }
    }

    @Test func anUnknownToolIsAProtocolError() async {
        let (app, _) = makeApp()
        let r = await app.handle(post(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"nope","arguments":{}}}"#))
        #expect(error(r).code == -32602)
        #expect(json(r)["result"] == nil)
    }

    @Test func anIdThatIsNullOrAFractionIsAnInvalidRequest() async {
        let (app, _) = makeApp()
        for id in ["null", "1.5", "true"] {
            let r = await app.handle(post(#"{"jsonrpc":"2.0","id":\#(id),"method":"tools/list"}"#))
            #expect(r.statusCode == 200, "\(id)")
            #expect(error(r).code == -32600, "\(id)")
        }
        // A whole number written with a fraction is still that number.
        let r = await app.handle(post(#"{"jsonrpc":"2.0","id":2.0,"method":"tools/list"}"#))
        #expect(json(r)["result"] != nil)
    }
}
