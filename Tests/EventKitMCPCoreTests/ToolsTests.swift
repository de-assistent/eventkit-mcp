import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

let amsterdam = TimeZone(identifier: "Europe/Amsterdam")!
let dates = Dates(timeZone: amsterdam)

/// Wednesday 2 December 2026, 09:30 in Amsterdam.
let fixedNow = dates.parse("2026-12-02T09:30")!.date

let alex = UserScope(
    name: "Alex", reminderLists: ["Reminders", "Family"], calendars: ["Family", "Alex"],
    readOnlyCalendars: ["Work"])
/// Configured with a subscribed calendar first, by mistake.
let feestdagenFirst = UserScope(
    name: "Alex", reminderLists: ["Family"], calendars: ["Holidays", "Family"])
let sam = UserScope(name: "Sam", reminderLists: ["Sam", "Family"], calendars: ["Family"])

func makeTools() -> (Tools, FakeStore) {
    let store = FakeStore(
        lists: ["Reminders", "Family", "Sam", "Private"], calendars: ["Family", "Alex", "Work", "Other", "Holidays"],
        readOnly: ["Holidays"])
    return (Tools(store: store, dates: dates, now: { fixedNow }), store)
}

/// Calls a tool and returns the parsed JSON, or the error text.
func call(_ tools: Tools, _ name: String, _ args: [String: Value] = [:], as user: UserScope = alex) async
    -> (json: [String: Any], error: String?)
{
    let result = await tools.call(name: name, arguments: args, user: user)
    guard case .text(let text, _, _)? = result.content.first else { return ([:], "no text") }
    if result.isError == true { return ([:], text) }
    let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    return (json, nil)
}

@Suite struct DatesTests {
    @Test func parsesDaysAndTimes() {
        #expect(dates.parse("2026-12-05")?.isDay == true)
        #expect(dates.parse("2026-12-05T10:00")?.isDay == false)
        #expect(dates.formatTime(dates.parse("2026-12-05T10:00")!.date) == "2026-12-05T10:00:00+01:00")
        #expect(dates.formatTime(dates.parse("2026-07-05 10:00")!.date) == "2026-07-05T10:00:00+02:00")
        #expect(dates.formatTime(dates.parse("2026-12-05T09:00:00Z")!.date) == "2026-12-05T10:00:00+01:00")
        #expect(dates.parse("2026-02-30") == nil)
        #expect(dates.parse("morgen") == nil)
    }

    @Test func dutchWeekday() {
        #expect(dates.weekday(fixedNow) == "woensdag")
    }
}

@Suite struct ReminderToolTests {
    @Test func addsToTheDefaultList() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "reminders_add", ["title": "Vuilnisbak", "due": "2026-12-04"])
        #expect(r.error == nil)
        let added = r.json["added"] as? [String: Any]
        #expect(added?["list"] as? String == "Reminders")
        #expect(added?["due"] as? String == "2026-12-04")
        #expect(added?["due_weekday"] as? String == "vrijdag")
        #expect(await store.reminderItems.first?.due?.hasTime == false)
    }

    @Test func dueTimeKeepsTheTime() async {
        let (tools, store) = makeTools()
        _ = await call(tools, "reminders_add", ["title": "Bellen", "due": "2026-12-04T14:00", "priority": "high"])
        let r = await store.reminderItems.first
        #expect(r?.due?.hasTime == true)
        #expect(r?.priority == .high)
    }

    @Test func refusesAnotherPersonsList() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "reminders_add", ["title": "x", "list": "Sam"], as: alex)
        #expect(r.error?.contains("not one of this person's reminder lists") == true)
        #expect(await store.reminderItems.isEmpty)
    }

    @Test func listsOnlyOwnListsSortedByDue() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "Later", listID: "Family", due: DueDate(date: dates.parse("2026-12-10")!.date, hasTime: false)))
        await store.seed(Reminder(id: "b", title: "First", listID: "Reminders", due: DueDate(date: dates.parse("2026-12-03")!.date, hasTime: false)))
        await store.seed(Reminder(id: "c", title: "Geheim", listID: "Private"))
        await store.seed(Reminder(id: "d", title: "Done", listID: "Family", completed: true))
        let r = await call(tools, "reminders_list")
        let titles = (r.json["reminders"] as? [[String: Any]])?.compactMap { $0["title"] as? String }
        #expect(titles == ["First", "Later"])
    }

    @Test func cannotChangeOrSeeSomeoneElsesReminder() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "w1", title: "From Sam", listID: "Sam"))
        let r = await call(tools, "reminders_update", ["id": "w1", "completed": true], as: alex)
        #expect(r.error?.contains("No reminder with id w1") == true)
        let ok = await call(tools, "reminders_update", ["id": "w1", "completed": true], as: sam)
        #expect(ok.error == nil)
        #expect(await store.reminderItems.first?.completed == true)
    }

    @Test func emptyDueClearsIt() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "x", listID: "Family", due: DueDate(date: fixedNow, hasTime: true)))
        _ = await call(tools, "reminders_update", ["id": "a", "due": ""])
        #expect(await store.reminderItems.first?.due == nil)
    }

    @Test func updateNeedsAField() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "x", listID: "Family"))
        let r = await call(tools, "reminders_update", ["id": "a"])
        #expect(r.error?.contains("Nothing to change") == true)
    }

    @Test func deleteReturnsWhatWasDeleted() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "Gone", listID: "Family"))
        let r = await call(tools, "reminders_delete", ["id": "a"])
        #expect((r.json["deleted"] as? [String: Any])?["title"] as? String == "Gone")
        #expect(await store.reminderItems.isEmpty)
    }
}

@Suite struct CalendarToolTests {
    @Test func defaultRangeIsTodayAndAWeek() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Today", calendarID: "Family", start: dates.parse("2026-12-02T18:00")!.date, end: dates.parse("2026-12-02T19:00")!.date))
        await store.seed(Event(id: "2", title: "In a week", calendarID: "Family", start: dates.parse("2026-12-09T10:00")!.date, end: dates.parse("2026-12-09T11:00")!.date))
        await store.seed(Event(id: "3", title: "Too late", calendarID: "Family", start: dates.parse("2026-12-10T10:00")!.date, end: dates.parse("2026-12-10T11:00")!.date))
        await store.seed(Event(id: "4", title: "Work", calendarID: "Work", start: dates.parse("2026-12-03T09:00")!.date, end: dates.parse("2026-12-03T17:00")!.date))
        await store.seed(Event(id: "5", title: "Niet van mij", calendarID: "Other", start: dates.parse("2026-12-03T09:00")!.date, end: dates.parse("2026-12-03T10:00")!.date))
        let r = await call(tools, "calendar_events")
        let events = r.json["events"] as? [[String: Any]] ?? []
        #expect(events.compactMap { $0["title"] as? String } == ["Today", "Work", "In a week"])
        #expect(events[1]["read_only"] as? Bool == true)
        #expect(events[0]["weekday"] as? String == "woensdag")
    }

    @Test func dayAsEndIncludesThatDay() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Evening", calendarID: "Family", start: dates.parse("2026-12-05T20:00")!.date, end: dates.parse("2026-12-05T22:00")!.date))
        let r = await call(tools, "calendar_events", ["from": "2026-12-05", "to": "2026-12-05"])
        #expect((r.json["events"] as? [[String: Any]])?.count == 1)
    }

    @Test func refusesTooLongARange() async {
        let (tools, _) = makeTools()
        let r = await call(tools, "calendar_events", ["from": "2026-01-01", "to": "2026-12-31"])
        #expect(r.error?.contains("At most") == true)
    }

    @Test func addsATimedEventWithDefaultHour() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", ["title": "Kapper", "start": "2026-12-05T10:00"])
        #expect(r.error == nil)
        let e = await store.eventItems.first
        #expect(e?.calendarID == "Family")
        #expect(e?.end.timeIntervalSince(e!.start) == 3600)
        #expect((r.json["added"] as? [String: Any])?["weekday"] as? String == "zaterdag")
    }

    @Test func addsAnAllDayEventThroughTheLastDay() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", ["title": "Weekend weg", "start": "2026-12-05", "end": "2026-12-06"])
        let added = r.json["added"] as? [String: Any]
        #expect(added?["all_day"] as? Bool == true)
        #expect(added?["start"] as? String == "2026-12-05")
        #expect(added?["end"] as? String == "2026-12-06")
        let e = await store.eventItems.first
        #expect(e.map { dates.formatDay($0.end) } == "2026-12-07")
    }

    @Test func readOnlyCalendarCannotBeChanged() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00", "calendar": "Work"])
        #expect(r.error?.contains("read-only") == true)
        await store.seed(Event(id: "w", title: "Overleg", calendarID: "Work", start: fixedNow, end: fixedNow.addingTimeInterval(3600)))
        let del = await call(tools, "calendar_delete_event", ["id": "w"])
        #expect(del.error?.contains("read-only") == true)
        #expect(await store.eventItems.count == 1)
    }

    @Test func movingTheStartKeepsTheDuration() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: dates.parse("2026-12-05T18:00")!.date, end: dates.parse("2026-12-05T20:30")!.date))
        let r = await call(tools, "calendar_update_event", ["id": "1", "start": "2026-12-06T19:00"])
        #expect(r.error == nil)
        let e = await store.eventItems.first
        #expect(e.map { dates.formatTime($0.end) } == "2026-12-06T21:30:00+01:00")
    }

    @Test func listShowsAccountAndRealWriteAccess() async {
        let (tools, _) = makeTools()
        let r = await call(tools, "calendar_list", as: feestdagenFirst)
        let calendars = r.json["calendars"] as? [[String: Any]] ?? []
        #expect(calendars.first?["name"] as? String == "Holidays")
        #expect(calendars.first?["writable"] as? Bool == false)
        #expect(calendars.first?["account"] as? String == "iCloud")
        #expect(r.json["default"] as? String == "Family")
    }

    @Test func newEventsSkipACalendarThatCannotBeChanged() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00"], as: feestdagenFirst)
        #expect(r.error == nil)
        #expect(await store.eventItems.first?.calendarID == "Family")
        let explicit = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00", "calendar": "Holidays"], as: feestdagenFirst)
        #expect(explicit.error?.contains("cannot be changed in Apple Calendar") == true)
    }

    @Test func otherPeoplesCalendarsAreInvisible() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "n", title: "Alex", calendarID: "Alex", start: fixedNow, end: fixedNow.addingTimeInterval(3600)))
        let r = await call(tools, "calendar_update_event", ["id": "n", "title": "x"], as: sam)
        #expect(r.error?.contains("No event with id n") == true)
    }
}

/// Calls a tool and returns the raw text of the result, as a client receives it.
func callText(_ tools: Tools, _ name: String, _ args: [String: Value] = [:], as user: UserScope = alex) async -> String {
    let result = await tools.call(name: name, arguments: args, user: user)
    guard case .text(let text, _, _)? = result.content.first else { return "" }
    return text
}

func at(_ text: String) -> Date { dates.parse(text)!.date }

@Suite struct MissingNameTests {
    /// The Mac has lost the list "Family" and the calendar "Alex" that the configuration names.
    func makeToolsWithoutSome() -> (Tools, FakeStore) {
        let store = FakeStore(lists: ["Reminders", "Private"], calendars: ["Family", "Work"])
        return (Tools(store: store, dates: dates, now: { fixedNow }), store)
    }

    @Test func namedListMissingOnTheMacIsAnError() async {
        let (tools, _) = makeToolsWithoutSome()
        let r = await call(tools, "reminders_list", ["list": "Family"])
        #expect(r.error?.contains("No reminder list named \"Family\"") == true)
        #expect(r.error?.contains("renamed or removed") == true)
    }

    @Test func allListsReportsTheMissingOnes() async {
        let (tools, store) = makeToolsWithoutSome()
        await store.seed(Reminder(id: "a", title: "Milk", listID: "Reminders"))
        let r = await call(tools, "reminders_list")
        #expect(r.error == nil)
        #expect((r.json["reminders"] as? [[String: Any]])?.count == 1)
        #expect(r.json["missing"] as? [String] == ["Family"])
    }

    @Test func noMissingKeyWhenAllListsExist() async {
        let (tools, _) = makeTools()
        let r = await call(tools, "reminders_list")
        #expect(r.error == nil)
        #expect(r.json["missing"] == nil)
        let events = await call(tools, "calendar_events")
        #expect(events.json["missing"] == nil)
    }

    @Test func namedCalendarMissingOnTheMacIsAnError() async {
        let (tools, _) = makeToolsWithoutSome()
        let r = await call(tools, "calendar_events", ["calendar": "Alex"])
        #expect(r.error?.contains("No calendar named \"Alex\"") == true)
        #expect(r.error?.contains("account has not loaded yet") == true)
    }

    @Test func allCalendarsReportsTheMissingOnes() async {
        let (tools, store) = makeToolsWithoutSome()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: at("2026-12-03T18:00"), end: at("2026-12-03T19:00")))
        let r = await call(tools, "calendar_events")
        #expect(r.error == nil)
        #expect((r.json["events"] as? [[String: Any]])?.count == 1)
        #expect(r.json["missing"] as? [String] == ["Alex"])
    }
}

@Suite struct ResultSizeTests {
    let longNotes = String(repeating: "Join the meeting from your computer or phone. ", count: 22)  // 1,012 characters

    @Test func smallResultStaysAsItWasPlusCount() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: at("2026-12-03T18:00"), end: at("2026-12-03T19:00"), notes: "Bring wine"))
        let text = await callText(tools, "calendar_events")
        #expect(text == #"{"count":1,"events":[{"all_day":false,"calendar":"Family","end":"2026-12-03T19:00:00+01:00","id":"1","notes":"Bring wine","start":"2026-12-03T18:00:00+01:00","title":"Dinner","weekday":"donderdag"}],"from":"2026-12-02T00:00:00+01:00","to":"2026-12-10T00:00:00+01:00"}"#)
    }

    /// A busy work week with long invitation texts, and a family event on Saturday.
    @Test func longNotesAreShortenedSoTheWeekFits() async {
        let (tools, store) = makeTools()
        for day in 0..<5 {
            for slot in 0..<7 {
                let start = dates.addDays(day, to: at("2026-12-07T09:00")).addingTimeInterval(Double(slot) * 3600)
                await store.seed(Event(id: "w\(day)-\(slot)", title: "Meeting \(slot)", calendarID: "Work", start: start, end: start.addingTimeInterval(3600), notes: longNotes))
            }
        }
        await store.seed(Event(id: "sat", title: "Birthday party", calendarID: "Family", start: at("2026-12-12T15:00"), end: at("2026-12-12T18:00")))
        let args: [String: Value] = ["from": "2026-12-07", "to": "2026-12-13"]
        let text = await callText(tools, "calendar_events", args)
        #expect(text.utf16.count < Tools.maxResultLength)
        let r = await call(tools, "calendar_events", args)
        let events = r.json["events"] as? [[String: Any]] ?? []
        #expect(r.json["count"] as? Int == 36)
        #expect(events.count == 36)
        #expect(events.last?["title"] as? String == "Birthday party")
        #expect(r.json["notes_shortened"] as? Bool == true)
        #expect(r.json["truncated"] == nil)
        let notes = events.first?["notes"] as? String ?? ""
        #expect(notes.count == Tools.shortNotesLength + 1 && notes.hasSuffix("…"))
    }

    @Test func tooManyEventsAreCutWithAPlaceToContinue() async {
        let (tools, store) = makeTools()
        for i in 0..<120 {
            let start = dates.addDays(i / 4, to: at("2026-12-07T09:00")).addingTimeInterval(Double(i % 4) * 7200)
            await store.seed(Event(id: "e\(i)", title: "Meeting \(i)", calendarID: "Work", start: start, end: start.addingTimeInterval(3600), notes: longNotes))
        }
        let args: [String: Value] = ["from": "2026-12-07", "to": "2027-01-31"]
        let text = await callText(tools, "calendar_events", args)
        #expect(text.utf16.count < Tools.maxResultLength)
        let r = await call(tools, "calendar_events", args)
        let events = r.json["events"] as? [[String: Any]] ?? []
        #expect(r.json["count"] as? Int == 120)
        #expect(r.json["truncated"] as? Bool == true)
        #expect(r.json["notes_shortened"] as? Bool == true)
        #expect(events.count > 0 && events.count < 120)
        let firstLeftOut = (await store.eventItems)[events.count]
        #expect(r.json["next_from"] as? String == dates.formatTime(firstLeftOut.start))

        // Asking again from there gives the event that was left out first.
        let next = await call(tools, "calendar_events", ["from": .string(r.json["next_from"] as! String), "to": "2027-01-31"])
        #expect((next.json["events"] as? [[String: Any]])?.first?["id"] as? String == firstLeftOut.id)
    }

    @Test func longReminderListIsCut() async {
        let (tools, store) = makeTools()
        for i in 0..<250 {
            await store.seed(Reminder(id: "r\(i)", title: "Task \(i)", listID: "Family", due: DueDate(date: dates.addDays(i, to: at("2026-12-03")), hasTime: false), notes: String(repeating: "x", count: 400)))
        }
        let text = await callText(tools, "reminders_list")
        #expect(text.utf16.count < Tools.maxResultLength)
        let r = await call(tools, "reminders_list")
        let reminders = r.json["reminders"] as? [[String: Any]] ?? []
        #expect(r.json["count"] as? Int == 250)
        #expect(r.json["truncated"] as? Bool == true)
        #expect(r.json["notes_shortened"] as? Bool == true)
        #expect(reminders.count > 0 && reminders.count < Tools.maxReminders)
        #expect(reminders.first?["title"] as? String == "Task 0")
        #expect(r.json["next_from"] == nil)
    }
}

@Suite struct UpdateEventTests {
    @Test func timedToAllDayIsOneDay() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: at("2026-12-05T18:00"), end: at("2026-12-05T20:30")))
        let r = await call(tools, "calendar_update_event", ["id": "1", "start": "2026-12-06"])
        #expect((r.json["updated"] as? [String: Any])?["end"] as? String == "2026-12-06")
        #expect(await store.eventItems.first?.end == at("2026-12-07"))
    }

    @Test func allDayToTimedIsOneHour() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Market", calendarID: "Family", start: at("2026-12-05"), end: at("2026-12-06"), allDay: true))
        let r = await call(tools, "calendar_update_event", ["id": "1", "start": "2026-12-05T10:00"])
        #expect(r.error == nil)
        let e = await store.eventItems.first
        #expect(e?.allDay == false)
        #expect(e.map { dates.formatTime($0.end) } == "2026-12-05T11:00:00+01:00")
    }

    @Test func allDayMovedOntoTheShortDayStaysOneDay() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Fair", calendarID: "Family", start: at("2027-03-27"), end: at("2027-03-28"), allDay: true))
        let r = await call(tools, "calendar_update_event", ["id": "1", "start": "2027-03-28"])
        let updated = r.json["updated"] as? [String: Any]
        #expect(updated?["start"] as? String == "2027-03-28")
        #expect(updated?["end"] as? String == "2027-03-28")
        #expect(await store.eventItems.first?.end == at("2027-03-29"))
    }

    @Test func allDayMovedOffTheLongDayKeepsItsDays() async {
        let (tools, store) = makeTools()
        // 25 and 26 October 2026: two days, the first of them 25 hours long.
        await store.seed(Event(id: "1", title: "Trip", calendarID: "Family", start: at("2026-10-25"), end: at("2026-10-27"), allDay: true))
        let r = await call(tools, "calendar_update_event", ["id": "1", "start": "2026-10-27"])
        let updated = r.json["updated"] as? [String: Any]
        #expect(updated?["start"] as? String == "2026-10-27")
        #expect(updated?["end"] as? String == "2026-10-28")
        #expect(await store.eventItems.first?.end == at("2026-10-29"))
    }

    @Test func emptyTitleIsRefused() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: at("2026-12-05T18:00"), end: at("2026-12-05T19:00")))
        await store.seed(Reminder(id: "a", title: "Milk", listID: "Family"))
        let event = await call(tools, "calendar_update_event", ["id": "1", "title": ""])
        #expect(event.error?.contains("`title` cannot be empty") == true)
        let reminder = await call(tools, "reminders_update", ["id": "a", "title": "  ", "completed": true])
        #expect(reminder.error?.contains("`title` cannot be empty") == true)
        #expect(await store.eventItems.first?.title == "Dinner")
        #expect(await store.reminderItems.first?.title == "Milk")
        #expect(await store.reminderItems.first?.completed == false)
    }
}

@Suite struct StatusFlagTests {
    func description(_ name: String) -> String {
        Tools.definitions.first { $0.name == name }?.description ?? ""
    }

    @Test func repeatingReminderIsMarked() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "Bin out", listID: "Family", recurring: true))
        await store.seed(Reminder(id: "b", title: "Once", listID: "Family"))
        let r = await call(tools, "reminders_list")
        let reminders = r.json["reminders"] as? [[String: Any]] ?? []
        #expect(reminders.first { $0["id"] as? String == "a" }?["recurring"] as? Bool == true)
        #expect(reminders.first { $0["id"] as? String == "b" }?["recurring"] == nil)
        #expect(description("reminders_update").contains("moves the whole series"))
        #expect(description("reminders_delete").contains("removes the whole series"))
    }

    @Test func cancelledAndDeclinedEventsAreMarked() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Cancelled", calendarID: "Work", start: at("2026-12-03T09:00"), end: at("2026-12-03T10:00"), cancelled: true))
        await store.seed(Event(id: "2", title: "Declined", calendarID: "Work", start: at("2026-12-03T11:00"), end: at("2026-12-03T12:00"), declined: true))
        await store.seed(Event(id: "3", title: "Normal", calendarID: "Work", start: at("2026-12-03T13:00"), end: at("2026-12-03T14:00")))
        let r = await call(tools, "calendar_events")
        let events = r.json["events"] as? [[String: Any]] ?? []
        #expect(events.count == 3)
        #expect(events[0]["cancelled"] as? Bool == true && events[0]["declined"] == nil)
        #expect(events[1]["declined"] as? Bool == true && events[1]["cancelled"] == nil)
        #expect(events[2]["cancelled"] == nil && events[2]["declined"] == nil)
        #expect(description("calendar_events").contains("not taking place"))
        #expect(description("calendar_events").contains("said no to"))
    }
}
