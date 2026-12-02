import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

@Suite struct ConfigReadingTests {
    let mixed = """
        {
          "users": {
            "alex": {
              "name": "Alex",
              "reminderLists": ["Groceries", { "id": "L-1", "name": "Household" }],
              "calendars": [{ "id": "C-1", "name": "Family" }, { "id": "C-2" }],
              "readOnlyCalendars": ["Work (Exchange)"]
            }
          }
        }
        """

    @Test func readsNamesAndIdentifiers() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data(mixed.utf8))
        let alex = try #require(config.users["alex"])
        #expect(alex.reminderLists == ["Groceries", CalendarRef(id: "L-1", name: "Household")])
        #expect(alex.calendars == [CalendarRef(id: "C-1", name: "Family"), CalendarRef(id: "C-2", name: "")])
        #expect(alex.calendars[1].description == "C-2")
        #expect(alex.readOnlyCalendars == ["Work (Exchange)"])
    }

    @Test func refusesAnEntryWithoutIdOrName() {
        let text = #"{"users": {"alex": {"name": "Alex", "calendars": [{"note": "x"}]}}}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Config.self, from: Data(text.utf8)) }
    }

    @Test func writesNamesAsStringsAndIdentifiersAsObjects() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data(mixed.utf8))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try config.save(to: url)
        let user = (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            .flatMap { $0["users"] as? [String: Any] }?["alex"] as? [String: Any]
        let lists = user?["reminderLists"] as? [Any]
        #expect(lists?.first as? String == "Groceries")
        #expect(lists?.last as? [String: String] == ["id": "L-1", "name": "Household"])
        #expect((user?["calendars"] as? [Any])?.last as? [String: String] == ["id": "C-2"])
        #expect(try Config.load(from: url) == config)
    }

    @Test func updateWritesIdentifiersAndKeepsTheRest() throws {
        let text = """
            {"comment": "mine", "users": {"alex": {"name": "Alex", "calendars": ["Family"], "note": "keep"}}}
            """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(text.utf8).write(to: url)
        _ = try Config.update(user: "alex", at: url) { old in
            var scope = old
            scope.calendars = [CalendarRef(id: "C-1", name: "Family"), "Not yet resolved"]
            return scope
        }
        let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let alex = (root?["users"] as? [String: Any])?["alex"] as? [String: Any]
        #expect(root?["comment"] as? String == "mine")
        #expect(alex?["note"] as? String == "keep")
        let calendars = alex?["calendars"] as? [Any]
        #expect(calendars?.first as? [String: String] == ["id": "C-1", "name": "Family"])
        #expect(calendars?.last as? String == "Not yet resolved")
        // Hand-editable: one entry per line, keys in a fixed order.
        let written = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(written.contains("\"id\" : \"C-1\""))
    }
}

@Suite struct MatchTests {
    let calendars = [
        info("A", "Family"), info("B", "Family", "Work"), info("C", "Tasks"), info("D", "Tasks"),
        info("E", "Personal"),
    ]

    @Test func aNameOnlyOneHasResolves() {
        #expect(CalendarRef(name: "Personal").match(in: calendars) == .found(calendars[4]))
        // A title that more than one account has, as "title (account)".
        #expect(CalendarRef(name: "Family (Work)").match(in: calendars) == .found(calendars[1]))
    }

    @Test func aNameMoreThanOneHasIsAmbiguous() {
        #expect(CalendarRef(name: "Family").match(in: calendars) == .ambiguous([calendars[0], calendars[1]]))
        // Two in one account: also the "title (account)" form is not enough.
        #expect(CalendarRef(name: "Tasks (iCloud)").match(in: calendars) == .ambiguous([calendars[2], calendars[3]]))
    }

    @Test func aNameNobodyHasIsMissing() {
        #expect(CalendarRef(name: "Holidays").match(in: calendars) == .missing)
        #expect(CalendarRef(name: "Personal").match(in: []) == .missing)
    }

    @Test func anIdentifierMatchesOnlyThatCalendar() {
        // Renamed since: still the same one.
        #expect(CalendarRef(id: "C", name: "Old name").match(in: calendars) == .found(calendars[2]))
        // Gone, and another calendar has its name now: not that one.
        #expect(CalendarRef(id: "Z", name: "Personal").match(in: calendars) == .missing)
    }

    @Test func namesAreUnique() {
        let names = CalendarInfo.names(calendars + [info("F", "Family (Work)")])
        #expect(names["E"] == "Personal")
        #expect(names["A"] == "Family (iCloud)")
        #expect(names["C"] == "Tasks (iCloud, C)")
        #expect(names["D"] == "Tasks (iCloud, D)")
        #expect(Set(names.values).count == 6)
        // A title that looks like a name made for another gets the identifier.
        #expect(names["B"] != names["F"])

        let long = CalendarInfo.names([info("1234-AAAA", "Tasks"), info("1234-BBBB", "Tasks")])
        #expect(long["1234-AAAA"] == "Tasks (iCloud, 1234-A)")
    }
}

@Suite struct CheckReportTests {
    @Test func reportsEachEntry() {
        let catalog = Catalog(
            calendars: [info("A", "Family"), info("B", "Family"), info("H", "Holidays", writable: false)],
            lists: [info("L", "Groceries")])
        let config = Config(users: [
            "alex": UserScope(
                name: "Alex", reminderLists: ["Groceries", CalendarRef(id: "GONE", name: "Old")],
                calendars: [CalendarRef(id: "A", name: "Family"), "Family", "Holidays"], readOnlyCalendars: ["Holidays"])
        ])
        let report = checkReport(config, catalog)
        #expect(!report.ok)
        #expect(report.text.contains("reminder list Groceries: ok, iCloud"))
        #expect(report.text.contains("reminder list Old [GONE]: MISSING"))
        #expect(report.text.contains("calendar (read/write) Family [A]: ok, Family (iCloud, A), iCloud"))
        #expect(report.text.contains("calendar (read/write) Family: AMBIGUOUS, 2 have this name"))
        #expect(report.text.contains("calendar (read/write) Holidays: READ ONLY in Apple Calendar"))
        #expect(report.text.contains("calendar (read only) Holidays: ok, iCloud"))
        #expect(report.text.contains("Family (iCloud, B)  [iCloud]  id B"))

        let fine = Config(users: ["alex": UserScope(name: "Alex", reminderLists: ["Groceries"], calendars: [])])
        #expect(checkReport(fine, catalog).ok)
    }
}

@Suite struct SymbolicLinkTests {
    @Test func aLinkedConfigIsReloadedAndStaysALink() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("real.json")
        let link = dir.appendingPathComponent("config.json")
        try Config(users: ["alex": alex]).save(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let file = try ConfigFile(url: link)
        #expect(try file.current().users["alex"]?.reminderLists == alex.reminderLists)

        _ = try Config.update(user: "alex", at: link) { old in
            var scope = old
            scope.reminderLists = ["Family"]
            return scope
        }
        let type = try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
        #expect(try Config.load(from: target).users["alex"]?.reminderLists == ["Family"])

        // An edit of the file the link points to is seen.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: target.path)
        #expect(try file.current().users["alex"]?.reminderLists == ["Family"])
    }
}

@Suite struct SameNameToolTests {
    /// Two iCloud calendars and two lists titled "Family", told apart by identifier.
    func makeStore() -> FakeStore {
        FakeStore(
            lists: [info("L-MINE", "Family"), info("L-SHARED", "Family"), info("L-OTHER", "Groceries")],
            calendars: [info("C-MINE", "Family"), info("C-SHARED", "Family"), info("C-WORK", "Work")])
    }

    let byID = UserScope(
        name: "Alex", reminderLists: [CalendarRef(id: "L-MINE", name: "Family")],
        calendars: [CalendarRef(id: "C-MINE", name: "Family")], readOnlyCalendars: ["Work"])
    let byName = UserScope(name: "Alex", reminderLists: ["Family", "Groceries"], calendars: ["Family"])

    func seeded() async -> (Tools, FakeStore) {
        let store = makeStore()
        let start = at("2026-12-03T18:00")
        await store.seed(Event(id: "mine", title: "Dinner", calendarID: "C-MINE", start: start, end: start.addingTimeInterval(3600)))
        await store.seed(Event(id: "shared", title: "Secret", calendarID: "C-SHARED", start: start, end: start.addingTimeInterval(3600)))
        await store.seed(Reminder(id: "r-mine", title: "Milk", listID: "L-MINE"))
        await store.seed(Reminder(id: "r-shared", title: "Secret", listID: "L-SHARED"))
        return (Tools(store: store, dates: dates, now: { fixedNow }), store)
    }

    @Test func aGrantByIdentifierCoversOnlyThatCalendar() async {
        let (tools, store) = await seeded()
        let events = await call(tools, "calendar_events", ["from": "2026-12-03", "to": "2026-12-03"], as: byID)
        #expect((events.json["events"] as? [[String: Any]])?.map { $0["title"] as? String } == ["Dinner"])
        #expect((events.json["events"] as? [[String: Any]])?.first?["calendar"] as? String == "Family")
        #expect(await call(tools, "calendar_delete_event", ["id": "shared"], as: byID).error?.contains("No event") == true)
        #expect(await call(tools, "calendar_update_event", ["id": "shared", "title": "x"], as: byID).error != nil)

        let added = await call(tools, "calendar_add_event", ["title": "New", "start": "2026-12-04T10:00"], as: byID)
        #expect(added.error == nil)
        #expect(await store.eventItems.last?.calendarID == "C-MINE")

        let reminders = await call(tools, "reminders_list", as: byID)
        #expect((reminders.json["reminders"] as? [[String: Any]])?.map { $0["title"] as? String } == ["Milk"])
        #expect(await call(tools, "reminders_delete", ["id": "r-shared"], as: byID).error?.contains("No reminder") == true)
        _ = await call(tools, "reminders_add", ["title": "Bread"], as: byID)
        #expect(await store.reminderItems.last?.listID == "L-MINE")
    }

    @Test func aNameTwoCalendarsHaveGivesNeither() async {
        let (tools, store) = await seeded()
        let events = await call(tools, "calendar_events", ["from": "2026-12-03", "to": "2026-12-03"], as: byName)
        #expect(events.error == nil)
        #expect((events.json["events"] as? [[String: Any]])?.isEmpty == true)
        #expect(events.json["ambiguous"] as? [String] == ["Family"])

        let used = await call(tools, "calendar_events", ["calendar": "Family"], as: byName)
        #expect(used.error?.contains("More than one calendar") == true)
        let added = await call(tools, "calendar_add_event", ["title": "New", "start": "2026-12-04T10:00"], as: byName)
        #expect(added.error?.contains("More than one calendar on this Mac is named \"Family\"") == true)
        #expect(await store.eventItems.count == 2)

        let reminders = await call(tools, "reminders_list", as: byName)
        #expect((reminders.json["reminders"] as? [[String: Any]])?.isEmpty == true)
        #expect(reminders.json["ambiguous"] as? [String] == ["Family"])
        // The default list is the ambiguous one: no silent fall-back to the next list.
        let add = await call(tools, "reminders_add", ["title": "Bread"], as: byName)
        #expect(add.error?.contains("More than one reminder list") == true)

        let lists = await call(tools, "reminders_lists", as: byName)
        let entries = lists.json["lists"] as? [[String: Any]]
        #expect(entries?.first?["ambiguous"] as? Bool == true)
        #expect(entries?.last?["name"] as? String == "Groceries")
        #expect(lists.json["default"] is NSNull)
    }

    @Test func twoGrantedCalendarsWithOneTitleGetDistinctNames() async {
        let (tools, _) = await seeded()
        let both = UserScope(
            name: "Alex", reminderLists: [],
            calendars: [CalendarRef(id: "C-MINE", name: "Family"), CalendarRef(id: "C-SHARED", name: "Family")])
        let list = await call(tools, "calendar_list", as: both)
        let names = (list.json["calendars"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
        #expect(names == ["Family (iCloud, C-MI)", "Family (iCloud, C-SH)"])
        let events = await call(tools, "calendar_events", ["calendar": "Family (iCloud, C-SH)", "from": "2026-12-03", "to": "2026-12-03"], as: both)
        #expect((events.json["events"] as? [[String: Any]])?.map { $0["title"] as? String } == ["Secret"])
    }
}

@Suite struct GrantBoundaryTests {
    /// Two iCloud calendars and lists titled "Family" (one granted, one not), a read-only grant,
    /// and a list whose identifier is put among the calendars by mistake.
    func seeded() async -> (Tools, FakeStore) {
        let store = FakeStore(
            lists: [info("L-MINE", "Family"), info("L-SHARED", "Family")],
            calendars: [info("C-MINE", "Family"), info("C-SHARED", "Family"), info("C-WORK", "Work")])
        let start = at("2026-12-03T18:00")
        await store.seed(Event(id: "mine", title: "Dinner", calendarID: "C-MINE", start: start, end: start.addingTimeInterval(3600)))
        await store.seed(Event(id: "work", title: "Meeting", calendarID: "C-WORK", start: start, end: start.addingTimeInterval(3600)))
        await store.seed(Reminder(id: "r-mine", title: "Milk", listID: "L-MINE"))
        return (Tools(store: store, dates: dates, now: { fixedNow }), store)
    }

    let person = UserScope(
        name: "Alex", reminderLists: [CalendarRef(id: "L-MINE", name: "Family")],
        calendars: [CalendarRef(id: "C-MINE", name: "Family")], readOnlyCalendars: [CalendarRef(id: "C-WORK", name: "Work")])

    @Test func anEventCannotBeMovedOutOfTheGrant() async {
        let (tools, store) = await seeded()
        // The names the settings window and check show for the calendar that is not granted.
        for name in ["Family (iCloud, C-SH)", "Family (iCloud)", "C-SHARED", "Work"] {
            let r = await call(tools, "calendar_update_event", ["id": "mine", "calendar": .string(name)], as: person)
            #expect(r.error != nil, "moved to \(name)")
        }
        #expect(await store.eventItems.first { $0.id == "mine" }?.calendarID == "C-MINE")
        let add = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-04T10:00", "calendar": "Work"], as: person)
        #expect(add.error?.contains("read-only") == true)
    }

    @Test func anEventInAReadOnlyGrantCannotBeChanged() async {
        let (tools, store) = await seeded()
        let update = await call(tools, "calendar_update_event", ["id": "work", "title": "x"], as: person)
        #expect(update.error?.contains("read-only") == true)
        let move = await call(tools, "calendar_update_event", ["id": "work", "calendar": "Family"], as: person)
        #expect(move.error?.contains("read-only") == true)
        #expect(await store.eventItems.first { $0.id == "work" } == Event(
            id: "work", title: "Meeting", calendarID: "C-WORK", start: at("2026-12-03T18:00"), end: at("2026-12-03T19:00")))
    }

    @Test func aReminderCannotBeMovedOutOfTheGrant() async {
        let (tools, store) = await seeded()
        for name in ["Family (iCloud, L-SH)", "Family (iCloud)", "L-SHARED"] {
            let r = await call(tools, "reminders_update", ["id": "r-mine", "list": .string(name)], as: person)
            #expect(r.error != nil, "moved to \(name)")
            let add = await call(tools, "reminders_add", ["title": "x", "list": .string(name)], as: person)
            #expect(add.error != nil, "added to \(name)")
        }
        #expect(await store.reminderItems.map(\.listID) == ["L-MINE"])
    }

    @Test func anIdentifierOfTheOtherTypeGrantsNothing() async {
        let (tools, store) = await seeded()
        // A list's identifier among the calendars, and a calendar's among the lists.
        let mixed = UserScope(
            name: "Alex", reminderLists: [CalendarRef(id: "C-MINE", name: "Family")],
            calendars: [CalendarRef(id: "L-MINE", name: "Family")])
        let events = await call(tools, "calendar_events", ["from": "2026-12-03", "to": "2026-12-03"], as: mixed)
        #expect((events.json["events"] as? [[String: Any]])?.isEmpty == true)
        #expect(events.json["missing"] as? [String] == ["Family"])
        #expect(await call(tools, "calendar_delete_event", ["id": "mine"], as: mixed).error != nil)
        #expect(await call(tools, "reminders_delete", ["id": "r-mine"], as: mixed).error != nil)
        #expect(await call(tools, "reminders_add", ["title": "x"], as: mixed).error != nil)
        #expect(await store.eventItems.count == 2)
        #expect(await store.reminderItems.count == 1)
    }

    @Test func aConfigWithNamesOnlyWorks() async {
        // A title that two accounts have, named as "title (account)".
        let store = FakeStore(
            lists: [info("L-1", "Tasks"), info("L-2", "Tasks", "Work")],
            calendars: [info("C-1", "Family"), info("C-2", "Family", "Work"), info("C-3", "Holidays", writable: false)])
        let tools = Tools(store: store, dates: dates, now: { fixedNow })
        let byName = UserScope(
            name: "Alex", reminderLists: ["Tasks (Work)"], calendars: ["Family (iCloud)"], readOnlyCalendars: ["Holidays"])
        let list = await call(tools, "calendar_list", as: byName)
        #expect((list.json["calendars"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["Family", "Holidays"])
        #expect(await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-04T10:00"], as: byName).error == nil)
        #expect(await call(tools, "reminders_add", ["title": "x"], as: byName).error == nil)
        #expect(await store.eventItems.map(\.calendarID) == ["C-1"])
        #expect(await store.reminderItems.map(\.listID) == ["L-2"])
    }
}

@Suite struct DanglingLinkTests {
    @Test func aDanglingLinkIsNotReplaced() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let link = dir.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: dir.appendingPathComponent("gone.json"))
        #expect(throws: (any Error).self) {
            _ = try Config.update(user: "alex", at: link) { $0 }
        }
        let type = try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
        #expect(throws: (any Error).self) { _ = try ConfigFile(url: link) }
    }
}
