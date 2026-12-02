import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

@Suite struct DefaultCalendarTests {
    let store = FakeStore(
        lists: [info("L-1", "Family")],
        calendars: [info("C-A", "Family"), info("C-B", "Family", "Work"), info("C-P", "Personal")])

    @Test func aMissingFirstCalendarIsAnErrorThatNamesIt() async {
        let tools = Tools(store: store, dates: dates, now: { fixedNow })
        let user = UserScope(
            name: "Alex", reminderLists: [], calendars: [CalendarRef(id: "C-GONE", name: "Trips"), "Personal"])
        let r = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00"], as: user)
        #expect(r.error?.contains("No calendar named \"Trips\"") == true)
        #expect(await store.eventItems.isEmpty)
        let list = await call(tools, "calendar_list", as: user)
        #expect(list.error == nil)
        #expect(list.json["default"] is NSNull)
    }

    @Test func anAmbiguousFirstCalendarIsAnErrorThatNamesIt() async {
        let tools = Tools(store: store, dates: dates, now: { fixedNow })
        let user = UserScope(name: "Alex", reminderLists: [], calendars: ["Family", "Personal"])
        let r = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00"], as: user)
        #expect(r.error?.contains("More than one calendar on this Mac is named \"Family\"") == true)
        #expect(await store.eventItems.isEmpty)
        // Naming a calendar still works.
        let named = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00", "calendar": "Personal"], as: user)
        #expect(named.error == nil)
    }
}

@Suite struct EntryNameTests {
    @Test func descriptionIsTheNameWhenThereIsOne() {
        #expect(CalendarRef(id: "C-1", name: "Family").description == "Family")
        #expect(CalendarRef(id: "C-1", name: "").description == "C-1")
        #expect(CalendarRef(name: "Family").description == "Family")
    }

    @Test func aCalendarThatGoesAwayIsNamedNotIdentified() async {
        let store = FakeStore(lists: [info("L-1", "Groceries")], calendars: [info("C-1", "Family")])
        await store.remove("C-1")
        await store.remove("L-1")
        let tools = Tools(store: store, dates: dates, now: { fixedNow })
        let user = UserScope(
            name: "Alex", reminderLists: [CalendarRef(id: "L-1", name: "Groceries")],
            calendars: [CalendarRef(id: "C-1", name: "Family")])
        let event = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00"], as: user)
        #expect(event.error == "The calendar \"Family\" is no longer on this Mac")
        let reminder = await call(tools, "reminders_add", ["title": "x"], as: user)
        #expect(reminder.error == "The reminder list \"Groceries\" is no longer on this Mac")
    }
}

@Suite struct EntryKeysTests {
    @Test func unknownKeysInsideAnEntryStay() throws {
        let text = """
            {"users": {"alex": {"name": "Alex",
              "calendars": [{"id": "C-1", "name": "Old", "color": "red"}, {"name": "Personal", "note": "by hand"}],
              "reminderLists": [{"id": "L-1", "name": "Groceries", "shared": true}]}}}
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(text.utf8).write(to: url)
        let catalog = Catalog(
            calendars: [info("C-1", "Family"), info("C-P", "Personal"), info("C-S", "Sam")], lists: [info("L-1", "Groceries")])
        _ = try Config.update(user: "alex", at: url) { old in
            var selection = Selection(old, catalog: catalog)
            selection.setAccess(.write, calendar: "C-S")
            selection.makeDefault(calendar: "C-P")
            return selection.saved
        }
        let alex = (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            .flatMap { $0["users"] as? [String: Any] }?["alex"] as? [String: Any]
        let calendars = alex?["calendars"] as? [[String: Any]] ?? []
        #expect(calendars.count == 3)
        // Made the default here, so pinned, with the note it had.
        #expect(calendars[0] as? [String: String] == ["id": "C-P", "name": "Personal", "note": "by hand"])
        #expect(calendars[1] as? [String: String] == ["id": "C-1", "name": "Family", "color": "red"])
        #expect(calendars[2] as? [String: String] == ["id": "C-S", "name": "Sam"])
        let lists = alex?["reminderLists"] as? [[String: Any]] ?? []
        #expect(lists.first?["shared"] as? Bool == true)
        #expect(lists.first?["id"] as? String == "L-1")
    }
}

@Suite struct NothingUsableTests {
    @Test func aPersonWithNothingUsableGetsOneLine() {
        let config = Config(users: [
            "alex": UserScope(name: "Alex", reminderLists: ["Gone"], calendars: ["Family"]),
            "sam": UserScope(name: "Sam", reminderLists: ["Groceries"], calendars: []),
        ])
        let catalog = Catalog(
            calendars: [info("C-A", "Family"), info("C-B", "Family", "Work")], lists: [info("L-1", "Groceries")])
        let report = checkReport(config, catalog)
        #expect(!report.ok)
        let lines = report.text.split(separator: "\n").filter { $0.hasPrefix("NOTHING USABLE") }
        #expect(lines.count == 1)
        #expect(lines.first?.contains("alex (Alex)") == true)
    }

    @Test func noSuchLineWhenEveryoneHasSomething() {
        let config = Config(users: ["sam": UserScope(name: "Sam", reminderLists: ["Groceries", "Gone"], calendars: [])])
        let report = checkReport(config, Catalog(calendars: [], lists: [info("L-1", "Groceries")]))
        #expect(!report.text.contains("NOTHING USABLE"))
    }
}
