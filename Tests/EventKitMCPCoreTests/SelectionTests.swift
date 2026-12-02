import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

func info(_ id: String, _ title: String, _ account: String = "iCloud", writable: Bool = true) -> CalendarInfo {
    CalendarInfo(id: id, title: title, account: account, writable: writable)
}

@Suite struct SelectionTests {
    let catalog = Catalog(
        calendars: [
            info("C-FAM", "Family"), info("C-PER", "Personal"), info("C-SAM", "Sam"),
            info("C-HOL", "Public holidays", writable: false),
        ],
        lists: [info("L-GRO", "Groceries"), info("L-HOU", "Household"), info("L-FAM", "Family")])

    @Test func readsEntriesByIdentifierAndByName() {
        let scope = UserScope(
            name: "Alex", reminderLists: [CalendarRef(id: "L-HOU", name: "Household"), "Groceries"],
            calendars: ["Personal", CalendarRef(id: "C-FAM", name: "Old title")],
            readOnlyCalendars: ["Public holidays"])
        let selection = Selection(scope, catalog: catalog)
        #expect(selection.access("C-FAM") == .write)
        #expect(selection.access("C-PER") == .write)
        #expect(selection.access("C-HOL") == .read)
        #expect(selection.access("C-SAM") == .none)
        #expect(selection.defaultCalendar == "C-PER")
        #expect(selection.writableCalendars == ["C-PER", "C-FAM"])
        #expect(selection.defaultList == "L-HOU")
        #expect(selection.chosenLists == ["L-HOU", "L-GRO"])
        #expect(selection.contains(list: "L-GRO"))
        // The calendar "Family" and the list "Family" are different things.
        #expect(!selection.contains(list: "L-FAM"))
        #expect(selection.unresolved.isEmpty)
    }

    @Test func savingRefreshesNamesAndKeepsNamesAlone() {
        let scope = UserScope(
            name: "Alex", reminderLists: ["Groceries"], calendars: [CalendarRef(id: "C-FAM", name: "Old title"), "Personal"],
            readOnlyCalendars: ["Public holidays", CalendarRef(id: "C-FAM", name: "Family")])
        let saved = Selection(scope, catalog: catalog).saved
        #expect(saved.calendars == [CalendarRef(id: "C-FAM", name: "Family"), "Personal"])
        // Writable wins: a calendar is not also in readOnlyCalendars by its identifier.
        #expect(saved.readOnlyCalendars == ["Public holidays"])
        #expect(saved.reminderLists == ["Groceries"])
        #expect(saved.name == "Alex")
    }

    /// An account that has not loaded yet: "Family" matches only the one calendar this Mac has
    /// now, but means another. A change to something else must not pin it.
    @Test func aChangeElsewhereLeavesNamesAlone() {
        let scope = UserScope(
            name: "Alex", reminderLists: ["Household", "Groceries"], calendars: ["Family", "Personal"],
            readOnlyCalendars: ["Public holidays"])
        var selection = Selection(scope, catalog: catalog)
        selection.setAccess(.write, calendar: "C-SAM")
        selection.set(list: "L-FAM", on: true)
        let saved = selection.saved
        #expect(saved.calendars == ["Family", "Personal", CalendarRef(id: "C-SAM", name: "Sam")])
        #expect(saved.readOnlyCalendars == ["Public holidays"])
        #expect(saved.reminderLists == ["Household", "Groceries", CalendarRef(id: "L-FAM", name: "Family")])
    }

    @Test func theEntryAChangeTouchesGetsItsIdentifier() {
        let scope = UserScope(
            name: "Alex", reminderLists: ["Household", "Groceries"], calendars: ["Family", "Personal"],
            readOnlyCalendars: ["Public holidays"])
        var selection = Selection(scope, catalog: catalog)
        selection.makeDefault(calendar: "C-PER")
        selection.makeDefault(list: "L-GRO")
        selection.setAccess(.write, calendar: "C-HOL")
        let saved = selection.saved
        #expect(saved.calendars == [
            CalendarRef(id: "C-PER", name: "Personal"), "Family", CalendarRef(id: "C-HOL", name: "Public holidays"),
        ])
        #expect(saved.readOnlyCalendars == [])
        #expect(saved.reminderLists == [CalendarRef(id: "L-GRO", name: "Groceries"), "Household"])
    }

    @Test func aNameTwoCalendarsHaveIsKeptAsItIsAndGrantsNothing() {
        let catalog = Catalog(
            calendars: [info("A", "Family"), info("B", "Family"), info("C", "Personal")], lists: [])
        let scope = UserScope(name: "Alex", reminderLists: [], calendars: ["Family", "Personal"])
        var selection = Selection(scope, catalog: catalog)
        #expect(selection.access("A") == .none)
        #expect(selection.access("B") == .none)
        #expect(selection.unresolved == [.init(kind: .calendar, ref: "Family", ambiguous: true)])
        // It stays the default, and the window says why it is not used.
        #expect(selection.defaultCalendar == nil)
        #expect(selection.missingDefaultCalendar == "Family")
        #expect(selection.saved.calendars == ["Family", "Personal"])

        // Choosing one of them gives that one; the name stays until it is removed.
        selection.setAccess(.write, calendar: "B")
        #expect(selection.access("B") == .write)
        #expect(selection.access("A") == .none)
        selection.remove(selection.unresolved[0])
        #expect(selection.saved.calendars == ["Personal", CalendarRef(id: "B", name: "Family (iCloud, B)")])
    }

    @Test func aMissingDefaultStaysFirst() {
        let scope = UserScope(
            name: "Alex", reminderLists: [CalendarRef(id: "L-GONE", name: "Holidays"), "Groceries"],
            calendars: [CalendarRef(id: "C-GONE", name: "Trips"), "Family"])
        var selection = Selection(scope, catalog: catalog)
        #expect(selection.defaultCalendar == nil)
        #expect(selection.missingDefaultCalendar == CalendarRef(id: "C-GONE", name: "Trips"))
        #expect(selection.missingDefaultList == CalendarRef(id: "L-GONE", name: "Holidays"))
        #expect(selection.unresolved.map(\.ref.description) == ["Trips", "Holidays"])

        selection.setAccess(.write, calendar: "C-PER")
        selection.set(list: "L-HOU", on: true)
        let saved = selection.saved
        #expect(saved.calendars.first == CalendarRef(id: "C-GONE", name: "Trips"))
        #expect(saved.calendars.map(\.id) == ["C-GONE", nil, "C-PER"])
        #expect(saved.reminderLists.map(\.id) == ["L-GONE", nil, "L-HOU"])

        // Choosing another default moves that one to the front; the missing one stays.
        selection.makeDefault(calendar: "C-PER")
        #expect(selection.defaultCalendar == "C-PER")
        #expect(selection.saved.calendars.map(\.id) == ["C-PER", "C-GONE", nil])
    }

    @Test func removesAStaleEntry() {
        let scope = UserScope(
            name: "Alex", reminderLists: ["Old list", "Groceries"], calendars: ["Family"],
            readOnlyCalendars: [CalendarRef(id: "C-GONE", name: "Work")])
        var selection = Selection(scope, catalog: catalog)
        let stale = selection.unresolved
        #expect(stale == [
            .init(kind: .readOnlyCalendar, ref: CalendarRef(id: "C-GONE", name: "Work"), ambiguous: false),
            .init(kind: .reminderList, ref: "Old list", ambiguous: false),
        ])
        selection.remove(stale[1])
        #expect(selection.unresolved == [stale[0]])
        #expect(selection.saved.reminderLists == ["Groceries"])
        #expect(selection.defaultList == "L-GRO")
        selection.remove(stale[0])
        #expect(selection.saved.readOnlyCalendars == [])
        #expect(selection.saved.calendars == ["Family"])
    }

    @Test func changingAccessKeepsTheOrderOfTheRest() {
        let scope = UserScope(name: "Alex", reminderLists: [], calendars: ["Personal", "Family", "Sam"])
        var selection = Selection(scope, catalog: catalog)
        selection.setAccess(.write, calendar: "C-FAM")
        #expect(selection.writableCalendars == ["C-PER", "C-FAM", "C-SAM"])
        selection.setAccess(.read, calendar: "C-PER")
        #expect(selection.writableCalendars == ["C-FAM", "C-SAM"])
        #expect(selection.defaultCalendar == "C-FAM")
        #expect(selection.access("C-PER") == .read)
        selection.setAccess(.none, calendar: "C-PER")
        #expect(selection.saved.readOnlyCalendars == [])
        selection.set(list: "L-FAM", on: true)
        selection.set(list: "L-FAM", on: true)
        #expect(selection.chosenLists == ["L-FAM"])
        // The list "Family" does not give the calendar "Family" or the other way round.
        selection.setAccess(.none, calendar: "C-FAM")
        #expect(selection.contains(list: "L-FAM"))
    }

    @Test func savingTwiceChangesNothing() {
        let scope = UserScope(
            name: "Alex", reminderLists: ["Gone", "Groceries"], calendars: ["Family", "Family", "Elsewhere"])
        let once = Selection(scope, catalog: catalog).saved
        #expect(once.calendars == ["Family", "Elsewhere"])
        #expect(Selection(once, catalog: catalog).saved == once)
    }

    @Test func savesConfigThatLoadsAgain() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let config = Config(timeZone: "Europe/Amsterdam", users: ["alex": alex])
        try config.save(to: url)
        #expect(try Config.load(from: url) == config)
    }

    @Test func theServiceUsesASavedChangeAtOnce() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Config(timeZone: "Europe/Amsterdam", users: ["alex": alex]).save(to: url)
        let file = try ConfigFile(url: url)
        let store = FakeStore(lists: ["Reminders", "Family"], calendars: ["Family"])
        let app = App(config: { try file.current() }, store: store, token: token, now: { fixedNow })
        let body = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"reminders_lists","arguments":{}}}"#

        func defaultList() async -> String? {
            let r = await app.handle(post(body))
            let result = json(r)["result"] as? [String: Any]
            let text = ((result?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
            return (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["default"] as? String
        }
        #expect(await defaultList() == "Reminders")

        var changed = alex
        changed.reminderLists = ["Family", "Reminders"]
        try Config(timeZone: "Europe/Amsterdam", users: ["alex": changed]).save(to: url)
        // Make sure the modification time differs on file systems with coarse timestamps.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        #expect(await defaultList() == "Family")

        // A broken file is not replaced by the last good one: requests are refused until it loads.
        try Data("{ not json".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: url.path)
        #expect(await app.handle(post(body)).statusCode == 503)
    }
}
