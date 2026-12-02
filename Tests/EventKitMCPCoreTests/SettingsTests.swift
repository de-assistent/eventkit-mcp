import EventKitMCPCore
import Foundation
import Testing

/// The decisions of the settings window that are not SwiftUI.
@Suite struct SettingsTests {
    let catalog = Catalog(
        calendars: [
            info("C-FAM", "Family"), info("C-WORK", "Work", "Exchange"), info("C-HOL", "Holidays", "Other", writable: false),
            info("C-SUB", "Football", "Subscribed Calendars", writable: false),
        ],
        lists: [info("L-GRO", "Groceries"), info("L-OFF", "Office", "Exchange"), info("L-OLD", "Old", "Archive")])

    func config(_ url: URL) throws {
        let text = """
            {"timeZone": "Europe/Amsterdam", "note": "by hand",
             "users": {"Alex": {"name": "Alex", "reminderLists": ["Groceries"], "calendars": ["Family"]},
                       "sam": {"name": "Sam", "reminderLists": ["Office"], "calendars": []}}}
            """
        try Data(text.utf8).write(to: url)
    }

    func temporary() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("settings-\(UUID()).json")
    }

    @Test func savesAChangeForOnePerson() throws {
        let url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        try config(url)
        let saved = try Selection.update(user: "alex", at: url, catalog: catalog) { $0.set(list: "L-OFF", on: true) }
        #expect(Selection(saved.users["alex"]!, catalog: catalog).chosenLists == ["L-GRO", "L-OFF"])
        #expect(saved.users["sam"] == (try Config.load(from: url)).users["sam"])
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("by hand"))
    }

    @Test func refusesAChangeThatLeavesNothing() throws {
        let url = temporary()
        defer { try? FileManager.default.removeItem(at: url) }
        try config(url)
        let before = try Data(contentsOf: url)
        #expect(throws: Selection.NothingChosen(name: "Sam")) {
            try Selection.update(user: "sam", at: url, catalog: catalog) { $0.set(list: "L-OFF", on: false) }
        }
        #expect(try Data(contentsOf: url) == before)
        // Read access to one calendar is enough.
        let saved = try Selection.update(user: "sam", at: url, catalog: catalog) {
            $0.setAccess(.read, calendar: "C-HOL")
            $0.set(list: "L-OFF", on: false)
        }
        #expect(saved.users["sam"]?.reminderLists.isEmpty == true)
        #expect(Selection(saved.users["sam"]!, catalog: catalog).access("C-HOL") == .read)
    }

    @Test func showsICloudAndTheAccountsSomeoneUses() {
        let alex = Selection(UserScope(name: "Alex", reminderLists: ["Groceries"], calendars: ["Family"]), catalog: catalog)
        let sam = Selection(
            UserScope(name: "Sam", reminderLists: ["Office"], calendars: [], readOnlyCalendars: ["Holidays"]), catalog: catalog)
        let people = [alex, sam]
        #expect(catalog.inUse("iCloud", by: []))
        #expect(catalog.inUse("Exchange", by: people))
        #expect(!catalog.inUse("Exchange", by: [alex]))
        // Read access counts as use.
        #expect(catalog.inUse("Other", by: people))
        #expect(!catalog.inUse("Subscribed Calendars", by: people))
        #expect(catalog.shownAccounts(catalog.calendars, all: false, people: people) == ["iCloud", "Exchange", "Other"])
        #expect(catalog.shownAccounts(catalog.lists, all: false, people: [alex]) == ["iCloud"])
        #expect(catalog.unusedAccounts(by: people) == ["Archive", "Subscribed Calendars"])
        #expect(catalog.unusedAccounts(by: [alex]).sorted() == ["Archive", "Exchange", "Other", "Subscribed Calendars"])
    }

    @Test func showingAllPutsTheAccountsInUseFirst() {
        let alex = Selection(UserScope(name: "Alex", reminderLists: [], calendars: ["Work"]), catalog: catalog)
        #expect(
            catalog.shownAccounts(catalog.calendars, all: true, people: [alex])
                == ["iCloud", "Exchange", "Other", "Subscribed Calendars"])
        let nobody: [Selection] = []
        #expect(catalog.shownAccounts(catalog.calendars, all: true, people: nobody).first == "iCloud")
        #expect(Set(catalog.shownAccounts(catalog.calendars, all: true, people: nobody)) == Set(Catalog.accounts(catalog.calendars)))
    }
}
