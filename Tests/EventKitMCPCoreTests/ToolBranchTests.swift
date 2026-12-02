import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

@Suite struct EventEndTests {
    @Test func newEndForAnAllDayEventIsThroughThatDay() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Trip", calendarID: "Family", start: at("2026-12-05"), end: at("2026-12-06"), allDay: true))
        let r = await call(tools, "calendar_update_event", ["id": "1", "end": "2026-12-07"])
        #expect(r.error == nil)
        #expect((r.json["updated"] as? [String: Any])?["end"] as? String == "2026-12-07")
        let e = await store.eventItems.first
        #expect(e?.allDay == true)
        #expect(e?.start == at("2026-12-05"))
        #expect(e?.end == at("2026-12-08"))
    }

    @Test func newEndForATimedEventIsTheTimeGiven() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: at("2026-12-05T18:00"), end: at("2026-12-05T19:00")))
        _ = await call(tools, "calendar_update_event", ["id": "1", "end": "2026-12-05T21:00"])
        #expect(await store.eventItems.first?.end == at("2026-12-05T21:00"))
    }

    @Test func timedToAllDayWithAnEndUsesTheNewEnd() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: at("2026-12-05T18:00"), end: at("2026-12-05T19:00")))
        let r = await call(tools, "calendar_update_event", ["id": "1", "start": "2026-12-06", "end": "2026-12-08"])
        #expect(r.error == nil)
        let e = await store.eventItems.first
        #expect(e?.allDay == true)
        #expect(e?.end == at("2026-12-09"))
    }

    @Test func anEndBeforeTheStartIsRefused() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: at("2026-12-05T18:00"), end: at("2026-12-05T19:00")))
        let r = await call(tools, "calendar_update_event", ["id": "1", "end": "2026-12-05T17:00"])
        #expect(r.error?.contains("end must be after the start") == true)
        #expect(await store.eventItems.first?.end == at("2026-12-05T19:00"))
    }
}

@Suite struct EventRangeTests {
    @Test func theLimitIsInclusiveOfTheLastDay() async {
        let (tools, _) = makeTools()
        // 92 days from 2 December 2026 is 4 March 2027; a day as `to` includes that day.
        let ok = await call(tools, "calendar_events", ["from": "2026-12-02", "to": "2027-03-04"])
        #expect(ok.error == nil)
        let tooLong = await call(tools, "calendar_events", ["from": "2026-12-02", "to": "2027-03-05"])
        #expect(tooLong.error?.contains("At most") == true)
    }

    @Test func aCalendarThatIsNotReadableIsRefused() async {
        let (tools, _) = makeTools()
        let r = await call(tools, "calendar_events", ["calendar": "Other"])
        #expect(r.error?.contains("not one of this person's calendars") == true)
        let readOnly = await call(tools, "calendar_events", ["calendar": "Work"])
        #expect(readOnly.error == nil)
    }
}

@Suite struct ReminderBranchTests {
    @Test func moreThanTheMaximumAreCutAtTwoHundred() async {
        let (tools, store) = makeTools()
        for i in 0..<250 {
            await store.seed(Reminder(id: "r\(i)", title: "Task \(i)", listID: "Family", due: DueDate(date: dates.addDays(i, to: at("2026-12-03")), hasTime: false)))
        }
        let r = await call(tools, "reminders_list")
        #expect(r.json["count"] as? Int == 250)
        #expect(r.json["truncated"] as? Bool == true)
        #expect((r.json["reminders"] as? [[String: Any]])?.count == Tools.maxReminders)
    }

    @Test func completedRemindersComeLast() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "done", title: "Done", listID: "Family", due: DueDate(date: at("2026-12-01"), hasTime: false), completed: true))
        await store.seed(Reminder(id: "late", title: "Late", listID: "Family", due: DueDate(date: at("2026-12-09"), hasTime: false)))
        await store.seed(Reminder(id: "none", title: "No date", listID: "Family"))
        let r = await call(tools, "reminders_list", ["include_completed": true])
        let ids = (r.json["reminders"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        #expect(ids == ["late", "none", "done"])
    }

    @Test func movesToAnotherOwnListOnly() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "Milk", listID: "Family"))
        let refused = await call(tools, "reminders_update", ["id": "a", "list": "Sam"])
        #expect(refused.error?.contains("not one of this person's reminder lists") == true)
        #expect(await store.reminderItems.first?.listID == "Family")
        let moved = await call(tools, "reminders_update", ["id": "a", "list": "Reminders"])
        #expect(moved.error == nil)
        #expect(await store.reminderItems.first?.listID == "Reminders")
    }

    @Test func someoneElseCannotMoveItIntoTheirOwnList() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "Milk", listID: "Reminders"))
        let r = await call(tools, "reminders_update", ["id": "a", "list": "Sam"], as: sam)
        #expect(r.error?.contains("No reminder with id a") == true)
        #expect(await store.reminderItems.first?.listID == "Reminders")
    }

    @Test func booleansMayBeGivenAsText() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "Milk", listID: "Family"))
        _ = await call(tools, "reminders_update", ["id": "a", "completed": "TRUE"])
        #expect(await store.reminderItems.first?.completed == true)
        _ = await call(tools, "reminders_update", ["id": "a", "completed": "false"])
        #expect(await store.reminderItems.first?.completed == false)
        let bad = await call(tools, "reminders_update", ["id": "a", "completed": "maybe"])
        #expect(bad.error?.contains("`completed` must be true or false") == true)
        let number = await call(tools, "reminders_update", ["id": "a", "completed": 1])
        #expect(number.error?.contains("`completed` must be true or false") == true)
    }
}

@Suite struct EventMoveTests {
    func seeded() async -> (Tools, FakeStore) {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Dinner", calendarID: "Family", start: at("2026-12-05T18:00"), end: at("2026-12-05T19:00")))
        return (tools, store)
    }

    @Test func movesToAnotherWritableCalendar() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "1", "calendar": "Alex"])
        #expect(r.error == nil)
        #expect(await store.eventItems.first?.calendarID == "Alex")
    }

    @Test func refusesAReadOnlyCalendarForThePerson() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "1", "calendar": "Work"])
        #expect(r.error?.contains("read-only for this person") == true)
        #expect(await store.eventItems.first?.calendarID == "Family")
    }

    @Test func refusesACalendarThatIsNotTheirs() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "1", "calendar": "Other"])
        #expect(r.error?.contains("not one of this person's calendars") == true)
        #expect(await store.eventItems.first?.calendarID == "Family")
    }

    @Test func refusesACalendarAppleCalendarDoesNotLetAnyoneChange() async {
        let (tools, store) = await seeded()
        let person = UserScope(name: "Alex", reminderLists: ["Family"], calendars: ["Family", "Holidays"])
        let r = await call(tools, "calendar_update_event", ["id": "1", "calendar": "Holidays"], as: person)
        #expect(r.error?.contains("cannot be changed in Apple Calendar") == true)
        #expect(await store.eventItems.first?.calendarID == "Family")
    }

    @Test func someoneElseCannotMoveItIntoACalendarTheyDoNotHave() async {
        let (tools, store) = await seeded()
        let stolen = await call(tools, "calendar_update_event", ["id": "1", "calendar": "Alex"], as: sam)
        #expect(stolen.error?.contains("not one of this person's calendars") == true)
        #expect(await store.eventItems.first?.calendarID == "Family")
    }
}

@Suite struct DaylightSavingParseTests {
    @Test func localTimesAcrossTheSpringChangeKeepTheirOffset() {
        // Clocks go from 02:00 to 03:00 on Sunday 28 March 2027.
        let before = dates.parse("2027-03-28T01:30")!.date
        let after = dates.parse("2027-03-28T03:30")!.date
        #expect(dates.formatTime(before) == "2027-03-28T01:30:00+01:00")
        #expect(dates.formatTime(after) == "2027-03-28T03:30:00+02:00")
        #expect(after.timeIntervalSince(before) == 3600)
    }

    @Test func localTimesAcrossTheAutumnChangeKeepTheirOffset() {
        // Clocks go from 03:00 back to 02:00 on Sunday 25 October 2026.
        let before = dates.parse("2026-10-25T01:30")!.date
        let after = dates.parse("2026-10-25T03:30")!.date
        #expect(dates.formatTime(before) == "2026-10-25T01:30:00+02:00")
        #expect(dates.formatTime(after) == "2026-10-25T03:30:00+01:00")
        #expect(after.timeIntervalSince(before) == 3 * 3600)
    }

    @Test func aDayWithAChangeIsStillOneDay() {
        let day = dates.parse("2027-03-28")!.date
        #expect(dates.days(from: day, to: dates.addDays(1, to: day)) == 1)
        #expect(dates.formatDay(dates.addDays(1, to: day)) == "2027-03-29")
    }
}

/// In Havana the clocks move forward at midnight: 8 March 2026 starts at 01:00, 9 March at 00:00.
@Suite struct DayStartingAtOneTests {
    let havana = Dates(timeZone: TimeZone(identifier: "America/Havana")!)

    func at(_ text: String) -> Date { havana.parse(text)!.date }

    func makeTools() -> (Tools, FakeStore) {
        let store = FakeStore(lists: ["Reminders"], calendars: ["Family", "Alex"])
        return (Tools(store: store, dates: havana, now: { fixedNow }), store)
    }

    @Test func theDayAfterStartsAtItsOwnStart() {
        let eighth = at("2026-03-08")
        #expect(havana.formatTime(eighth) == "2026-03-08T01:00:00-04:00")
        #expect(havana.formatTime(havana.startOfDay(1, after: eighth)) == "2026-03-09T00:00:00-04:00")
        #expect(havana.formatTime(havana.startOfDay(1, after: at("2026-03-07"))) == "2026-03-08T01:00:00-04:00")
        #expect(havana.days(from: eighth, to: at("2026-03-10")) == 2)
        // addDays keeps the time of day, which is not where the 9th starts.
        #expect(havana.formatTime(havana.addDays(1, to: eighth)) == "2026-03-09T01:00:00-04:00")
    }

    @Test func anAllDayEventEndsAtTheStartOfTheNextDay() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", ["title": "Trip", "start": "2026-03-08"])
        #expect(r.error == nil)
        #expect((r.json["added"] as? [String: Any])?["end"] as? String == "2026-03-08")
        #expect(await store.eventItems.first?.end == at("2026-03-09"))
        _ = await call(tools, "calendar_add_event", ["title": "Long", "start": "2026-03-08", "end": "2026-03-09"])
        #expect(await store.eventItems.last?.end == at("2026-03-10"))
    }

    @Test func movingAnAllDayEventOntoThatDayKeepsItsLength() async {
        let (tools, store) = makeTools()
        await store.seed(Event(id: "1", title: "Trip", calendarID: "Family", start: at("2026-03-01"), end: at("2026-03-03"), allDay: true))
        _ = await call(tools, "calendar_update_event", ["id": "1", "start": "2026-03-08"])
        #expect(await store.eventItems.first?.start == at("2026-03-08"))
        #expect(await store.eventItems.first?.end == at("2026-03-10"))
        _ = await call(tools, "calendar_update_event", ["id": "1", "start": "2026-03-07"])
        #expect(await store.eventItems.first?.end == at("2026-03-09"))
    }

    @Test func aDayAsTheEndOfARangeStopsAtTheNextDaysStart() async {
        let (tools, _) = makeTools()
        let r = await call(tools, "calendar_events", ["from": "2026-03-08", "to": "2026-03-08"])
        #expect(r.json["to"] as? String == "2026-03-09T00:00:00-04:00")
    }
}
