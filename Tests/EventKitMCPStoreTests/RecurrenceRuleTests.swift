import EventKit
import EventKitMCPCore
@testable import EventKitMCPStore
import Foundation
import Testing

@Suite struct RecurrenceRuleTests {
    @Test func makesAnEventKitRuleAndReadsItBack() {
        let until = Date(timeIntervalSince1970: 1_802_473_199)
        for frequency in Frequency.allCases {
            let rule = Recurrence(frequency: frequency, interval: 2, until: until)
            let ek = EventKitStore.ekRule(rule)
            #expect(ek.interval == 2)
            #expect(ek.recurrenceEnd?.endDate == until)
            #expect(EventKitStore.recurrence(ek) == rule)
        }
    }

    @Test func noEndAndACount() {
        let open = EventKitStore.ekRule(Recurrence(frequency: .daily))
        #expect(open.frequency == .daily)
        #expect(open.recurrenceEnd == nil)
        #expect(EventKitStore.recurrence(open) == Recurrence(frequency: .daily))

        let counted = EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: EKRecurrenceEnd(occurrenceCount: 10))
        #expect(EventKitStore.recurrence(counted) == Recurrence(frequency: .weekly, count: 10))
    }
}

@Suite struct EventRecurrenceTests {
    @Test func aRepeatChangeSavesThisAndFutureEvents() {
        var change = EventChange()
        change.title = "x"
        #expect(EventKitStore.span(change) == .thisEvent)
        change.recurrence = Recurrence(frequency: .daily)
        #expect(EventKitStore.span(change) == .futureEvents)
        var stop = EventChange()
        stop.clearRecurrence = true
        #expect(EventKitStore.span(stop) == .futureEvents)
    }

    @Test func theEndOfAnAllDayRuleMovesToTheMacsClock() {
        let amsterdam = TimeZone(identifier: "Europe/Amsterdam")!
        let london = TimeZone(identifier: "Europe/London")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = amsterdam
        let until = calendar.date(from: DateComponents(year: 2027, month: 3, day: 27, hour: 23, minute: 59, second: 59))!
        let rule = Recurrence(frequency: .weekly, until: until)

        let allDay = EventKitStore.eventRule(rule, allDay: true, in: amsterdam, mac: london)
        calendar.timeZone = london
        #expect(calendar.dateComponents([.day, .hour, .minute], from: allDay.until!) == DateComponents(day: 27, hour: 23, minute: 59))
        // A timed event's end is a moment: it stays.
        #expect(EventKitStore.eventRule(rule, allDay: false, in: amsterdam, mac: london) == rule)
    }
}
