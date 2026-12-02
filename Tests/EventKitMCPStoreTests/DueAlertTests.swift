import EventKitMCPCore
@testable import EventKitMCPStore
import Foundation
import Testing

// Only the static functions of the store that work on plain values. Never create an
// EventKitStore in a test: that opens the calendars and reminders of the Mac the tests run on.

private let amsterdam = TimeZone(identifier: "Europe/Amsterdam")!

/// A local time in Amsterdam, written as 2026-12-04T10:00:00.
private func at(_ text: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = amsterdam
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return f.date(from: text)!
}

@Suite struct DueAlertTests {
    let thursdayEvening = at("2026-12-03T18:00:00")
    let friday = at("2026-12-04T10:00:00")
    let saturday = at("2026-12-05T10:00:00")

    @Test func movingTheDueTimeReplacesOnlyItsOwnAlert() {
        let change = EventKitStore.alertChange([thursdayEvening, friday], oldDue: friday, newDue: saturday)
        #expect(change.remove == [friday])
        #expect(change.add)
    }

    @Test func clearingTheDueTimeKeepsAlertsAtOtherTimes() {
        // Also what a new due date without a time does: it has no alert of its own.
        let change = EventKitStore.alertChange([thursdayEvening, friday], oldDue: friday, newDue: nil)
        #expect(change.remove == [friday])
        #expect(!change.add)
    }

    @Test func withoutAnOldDueTimeNothingIsRemoved() {
        let change = EventKitStore.alertChange([thursdayEvening, friday], oldDue: nil, newDue: saturday)
        #expect(change.remove.isEmpty)
        #expect(change.add)
        let none = EventKitStore.alertChange([thursdayEvening], oldDue: nil, newDue: nil)
        #expect(none.remove.isEmpty)
        #expect(!none.add)
    }

    @Test func anAlertAlreadyAtTheNewDueTimeIsNotDoubled() {
        let change = EventKitStore.alertChange([friday, saturday], oldDue: friday, newDue: saturday)
        #expect(change.remove == [friday])
        #expect(!change.add)
    }

    @Test func theSameDueTimeAgainChangesNothing() {
        let change = EventKitStore.alertChange([thursdayEvening, friday], oldDue: friday, newDue: friday)
        #expect(change.remove.isEmpty)
        #expect(!change.add)
    }

    @Test func aFirstDueTimeGetsAnAlert() {
        let change = EventKitStore.alertChange([], oldDue: nil, newDue: friday)
        #expect(change.remove.isEmpty)
        #expect(change.add)
    }

    @Test func comparesToTheMinute() {
        // The alert kept the seconds the due time was given with; the due date did not.
        let withSeconds = at("2026-12-04T10:00:30")
        let minuteBefore = at("2026-12-04T09:59:59")
        let minuteAfter = at("2026-12-04T10:01:00")
        let change = EventKitStore.alertChange(
            [minuteBefore, withSeconds, minuteAfter], oldDue: friday, newDue: saturday)
        #expect(change.remove == [withSeconds])
        #expect(change.add)
        // And the other way round: a new due time with seconds finds the alert in its minute.
        let again = EventKitStore.alertChange([friday], oldDue: nil, newDue: withSeconds)
        #expect(again.remove.isEmpty)
        #expect(!again.add)
    }

    @Test func everyAlertAtTheOldDueTimeGoes() {
        let change = EventKitStore.alertChange([friday, friday, thursdayEvening], oldDue: friday, newDue: nil)
        #expect(change.remove == [friday, friday])
    }
}

@Suite struct DueTimeTests {
    let friday = at("2026-12-04T10:00:00")

    @Test func readsADueTimeInItsOwnTimeZone() {
        let due = DateComponents(timeZone: amsterdam, year: 2026, month: 12, day: 4, hour: 10, minute: 0)
        #expect(EventKitStore.dueTime(due, in: amsterdam) == friday)
        // The time zone in the due date wins over the store's.
        let utc = DateComponents(
            timeZone: TimeZone(identifier: "UTC")!, year: 2026, month: 12, day: 4, hour: 9, minute: 0, second: 0)
        #expect(EventKitStore.dueTime(utc, in: amsterdam) == friday)
    }

    @Test func readsAFloatingDueTimeInTheStoreTimeZone() {
        let due = DateComponents(year: 2026, month: 12, day: 4, hour: 10, minute: 0)
        #expect(EventKitStore.dueTime(due, in: amsterdam) == friday)
    }

    @Test func aDayWithoutATimeIsNoDueTime() {
        #expect(EventKitStore.dueTime(DateComponents(year: 2026, month: 12, day: 4), in: amsterdam) == nil)
        #expect(EventKitStore.dueTime(nil, in: amsterdam) == nil)
    }
}

@Suite struct PriorityMappingTests {
    @Test func readsEventKitPriorityRanges() {
        #expect(EventKitStore.priority(0) == .none)
        #expect(EventKitStore.priority(1) == .high)
        #expect(EventKitStore.priority(4) == .high)
        #expect(EventKitStore.priority(5) == .medium)
        #expect(EventKitStore.priority(6) == .low)
        #expect(EventKitStore.priority(9) == .low)
        #expect(EventKitStore.priority(10) == .none)
        #expect(EventKitStore.priority(-1) == .none)
    }

    @Test func writesAndReadsBackTheSame() {
        for priority in Priority.allCases {
            #expect(EventKitStore.priority(EventKitStore.ekPriority(priority)) == priority)
        }
    }
}
