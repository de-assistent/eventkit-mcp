import EventKitMCPCore
@testable import EventKitMCPStore
import Foundation
import Testing

// How all-day events move between the time zone of the tools and the Mac's own. Only static
// functions on plain values: no EventKitStore is created here.

private let utc = TimeZone(identifier: "UTC")!
private let amsterdam = TimeZone(identifier: "Europe/Amsterdam")!
private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
/// Daylight saving starts and ends at midnight here: 2026-03-08 begins at 01:00, and
/// 2026-11-01 has the hour from 00:00 twice.
private let havana = TimeZone(identifier: "America/Havana")!

/// A date and time on the clock of `zone`, written as 2026-12-05T10:00:00.
private func at(_ text: String, _ zone: TimeZone) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return f.date(from: text)!
}

/// What `addEvent` and `updateEvent` hand to EventKit for an all-day event of the tools.
private func forMac(_ start: Date, _ end: Date, in zone: TimeZone, mac: TimeZone) -> [Date] {
    [EventKitStore.sameDay(start, in: zone, as: mac), EventKitStore.allDayLastSecond(end: end, in: zone, mac: mac)]
}

/// What `convert` gives the tools for an all-day event from EventKit.
private func forTools(_ start: Date, _ lastSecond: Date, in zone: TimeZone, mac: TimeZone) -> [Date] {
    [
        EventKitStore.sameDay(start, in: mac, as: zone),
        EventKitStore.allDayEnd(lastSecond: lastSecond, in: zone, mac: mac),
    ]
}

@Suite struct AllDayTests {
    @Test func aDayOfTheToolsIsThatDayOnTheMac() {
        // The tools in Amsterdam, the Mac on UTC: 5 December stays 5 December, and does not
        // start at 23:00 on the 4th.
        let start = at("2026-12-05T00:00:00", amsterdam)
        let end = at("2026-12-06T00:00:00", amsterdam)
        #expect(
            forMac(start, end, in: amsterdam, mac: utc)
                == [at("2026-12-05T00:00:00", utc), at("2026-12-05T23:59:59", utc)])
        #expect(
            forMac(start, end, in: amsterdam, mac: tokyo)
                == [at("2026-12-05T00:00:00", tokyo), at("2026-12-05T23:59:59", tokyo)])
    }

    @Test func aDayOnTheMacIsThatDayForTheTools() {
        let read = forTools(
            at("2026-12-05T00:00:00", utc), at("2026-12-05T23:59:59", utc), in: amsterdam, mac: utc)
        #expect(read == [at("2026-12-05T00:00:00", amsterdam), at("2026-12-06T00:00:00", amsterdam)])
    }

    @Test func severalDaysAcrossADaylightSavingChange() {
        // 28 and 29 March on a Mac in Amsterdam; the 29th is 23 hours long there.
        let start = at("2026-03-28T00:00:00", utc)
        let end = at("2026-03-30T00:00:00", utc)
        let stored = forMac(start, end, in: utc, mac: amsterdam)
        #expect(stored == [at("2026-03-28T00:00:00", amsterdam), at("2026-03-29T23:59:59", amsterdam)])
        #expect(forTools(stored[0], stored[1], in: utc, mac: amsterdam) == [start, end])
    }

    @Test func theLastDayOfAMonthAndOfAYear() {
        let stored = forMac(
            at("2026-12-31T00:00:00", amsterdam), at("2027-01-01T00:00:00", amsterdam), in: amsterdam, mac: tokyo)
        #expect(stored == [at("2026-12-31T00:00:00", tokyo), at("2026-12-31T23:59:59", tokyo)])
        #expect(
            forTools(stored[0], stored[1], in: amsterdam, mac: tokyo)
                == [at("2026-12-31T00:00:00", amsterdam), at("2027-01-01T00:00:00", amsterdam)])
    }

    @Test func aDayThatStartsAtOneOnTheMac() {
        // In Havana 7 March ends at 23:59:59 and 8 March starts at 01:00.
        let seventh = forMac(at("2026-03-07T00:00:00", utc), at("2026-03-08T00:00:00", utc), in: utc, mac: havana)
        #expect(seventh == [at("2026-03-07T00:00:00", havana), at("2026-03-07T23:59:59", havana)])
        let start = at("2026-03-08T00:00:00", utc)
        let end = at("2026-03-09T00:00:00", utc)
        let eighth = forMac(start, end, in: utc, mac: havana)
        #expect(eighth == [at("2026-03-08T01:00:00", havana), at("2026-03-08T23:59:59", havana)])
        #expect(forTools(eighth[0], eighth[1], in: utc, mac: havana) == [start, end])
    }

    @Test func aDayThatStartsAtOneForTheTools() {
        // The other way round: EventKit still gets a whole day that starts at the Mac's midnight.
        let start = at("2026-03-08T01:00:00", havana)
        let end = at("2026-03-09T00:00:00", havana)
        let stored = forMac(start, end, in: havana, mac: utc)
        #expect(stored == [at("2026-03-08T00:00:00", utc), at("2026-03-08T23:59:59", utc)])
        #expect(forTools(stored[0], stored[1], in: havana, mac: utc) == [start, end])
    }

    @Test func aDayWhoseFirstHourComesTwice() {
        let stored = forMac(at("2026-11-01T00:00:00", utc), at("2026-11-02T00:00:00", utc), in: utc, mac: havana)
        // The first 00:00 of the two is at 04:00 UTC.
        #expect(stored == [at("2026-11-01T04:00:00", utc), at("2026-11-01T23:59:59", havana)])
    }

    @Test func withTheMacsOwnZoneTheDatesAreAsEventKitHasThem() {
        let start = at("2026-12-05T00:00:00", amsterdam)
        let end = at("2026-12-07T00:00:00", amsterdam)
        #expect(forMac(start, end, in: amsterdam, mac: amsterdam) == [start, end.addingTimeInterval(-1)])
        #expect(forTools(start, end.addingTimeInterval(-1), in: amsterdam, mac: amsterdam) == [start, end])
    }
}

@Suite struct AllDaySearchTests {
    @Test func keepsTheDateAndTimeOnTheClock() {
        let noon = at("2026-12-05T12:00:00", amsterdam)
        #expect(EventKitStore.sameClock(noon, in: amsterdam, as: utc) == at("2026-12-05T12:00:00", utc))
        #expect(EventKitStore.sameClock(noon, in: amsterdam, as: tokyo) == at("2026-12-05T12:00:00", tokyo))
    }

    @Test func isTheSameMomentInOneTimeZone() {
        // 02:30 for the second time on the night daylight saving ends: a clock cannot tell it
        // from the first, so only leaving the moment alone keeps it.
        let second = at("2026-10-25T01:30:00", utc)
        #expect(EventKitStore.sameClock(second, in: amsterdam, as: TimeZone(identifier: "Europe/Amsterdam")!) == second)
    }

    @Test func aTimeTheClockSkipsIsTheFirstMomentAfterIt() {
        #expect(
            EventKitStore.sameClock(at("2026-03-08T00:00:00", utc), in: utc, as: havana)
                == at("2026-03-08T01:00:00", havana))
    }

    @Test func allDayEventsAreLookedForAtTheSameClockTimes() throws {
        let range = try #require(
            EventKitStore.allDayRange(
                from: at("2026-12-05T00:00:00", amsterdam), to: at("2026-12-06T00:00:00", amsterdam), in: amsterdam,
                mac: utc))
        #expect(range.from == at("2026-12-05T00:00:00", utc))
        #expect(range.to == at("2026-12-06T00:00:00", utc))
    }

    @Test func oneSearchIsEnoughInTheMacsOwnZone() {
        let from = at("2026-12-05T00:00:00", amsterdam)
        let to = at("2026-12-13T00:00:00", amsterdam)
        #expect(EventKitStore.allDayRange(from: from, to: to, in: amsterdam, mac: amsterdam) == nil)
    }
}

/// With the tools in the Mac's own zone, EventKit gets and gives the same dates as it would
/// without any conversion of all-day events: the start as the tools have it and one second before the end,
/// and back the start as EventKit has it and one second after its last second. Every day of a
/// year, so the days daylight saving starts and ends are among them, for events that end at
/// midnight after one day and after three. The days come from `Dates` as `calendar_add_event`
/// makes them, also in a zone where a day can start at 01:00 (Havana).
@Suite struct AllDaySameZoneTests {
    @Test(arguments: [
        "Europe/Amsterdam", "UTC", "Europe/London", "America/New_York", "Australia/Lord_Howe", "Asia/Tokyo",
        "America/Havana",
    ])
    func everyDayIsAsBefore(_ identifier: String) throws {
        let zone = try #require(TimeZone(identifier: identifier))
        let dates = Dates(timeZone: zone)
        var day = try #require(dates.parse("2026-01-01")).date
        let last = try #require(dates.parse("2027-01-01")).date
        while day < last {
            for days in [1, 3] {
                let end = dates.startOfDay(days, after: day)
                let before = [day, end.addingTimeInterval(-1)]
                let stored = [
                    EventKitStore.sameDay(day, in: zone, as: zone),
                    EventKitStore.allDayLastSecond(end: end, in: zone, mac: zone),
                ]
                #expect(stored == before, "\(identifier) \(dates.formatDay(day)) \(days)")
                let read = [
                    EventKitStore.sameDay(before[0], in: zone, as: zone),
                    EventKitStore.allDayEnd(lastSecond: before[1], in: zone, mac: zone),
                ]
                #expect(read == [day, end], "\(identifier) \(dates.formatDay(day)) \(days)")
            }
            day = dates.startOfDay(1, after: day)
        }
    }
}
