@testable import EventKitMCPStore
import Foundation
import Testing

// Event ids and where an occurrence of a repeating event is looked for. Only static functions
// on plain values: no EventKitStore is created here.

private let amsterdam = TimeZone(identifier: "Europe/Amsterdam")!

/// A local time in Amsterdam, written as 2026-12-07T10:00:00.
private func at(_ text: String) -> Date {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = amsterdam
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return f.date(from: text)!
}

private func seconds(_ date: Date) -> Int { Int(date.timeIntervalSince1970) }

@Suite struct EventIDTests {
    /// The occurrence of 7 December of a weekly series, and the same one moved to 1 February.
    let inSeries = at("2026-12-07T10:00:00")
    let moved = at("2027-02-01T14:00:00")

    @Test func anIdCarriesTheIdentifierTheOccurrenceAndTheStart() throws {
        let id = EventKitStore.eventID(identifier: "CAL:EVENT", occurrence: inSeries, start: moved)
        #expect(id == "CAL:EVENT|\(seconds(inSeries))|\(seconds(moved))")
        let parts = try #require(EventKitStore.parseEventID(id))
        #expect(parts.identifier == "CAL:EVENT")
        #expect(parts.occurrence == seconds(inSeries))
        #expect(parts.start == seconds(moved))
    }

    @Test func anIdentifierMayContainABar() throws {
        let id = EventKitStore.eventID(identifier: "CAL:a|b|7", occurrence: inSeries, start: inSeries)
        #expect(try #require(EventKitStore.parseEventID(id)).identifier == "CAL:a|b|7")
    }

    @Test func otherTextIsNotAnId() {
        for text in ["", "CAL:EVENT", "CAL:EVENT|1796634000", "CAL:EVENT|soon|1796634000", "CAL:EVENT|1796634000|"] {
            #expect(EventKitStore.parseEventID(text) == nil, "\(text)")
        }
    }

    @Test func theSameOccurrenceWhereverItTakesPlace() throws {
        let listed = EventKitStore.eventID(identifier: "CAL:EVENT", occurrence: inSeries, start: inSeries)
        let afterTheMove = EventKitStore.eventID(identifier: "CAL:EVENT", occurrence: inSeries, start: moved)
        #expect(EventKitStore.sameOccurrence(afterTheMove, try #require(EventKitStore.parseEventID(listed))))
    }

    @Test func anotherOccurrenceOrAnotherEventIsNotTheSame() throws {
        let wanted = try #require(
            EventKitStore.parseEventID(EventKitStore.eventID(identifier: "CAL:EVENT", occurrence: inSeries, start: moved)))
        // The next one in the series, moved to the same afternoon.
        let next = EventKitStore.eventID(
            identifier: "CAL:EVENT", occurrence: inSeries.addingTimeInterval(7 * 86_400), start: moved)
        let other = EventKitStore.eventID(identifier: "CAL:OTHER", occurrence: inSeries, start: moved)
        #expect(!EventKitStore.sameOccurrence(next, wanted))
        #expect(!EventKitStore.sameOccurrence(other, wanted))
        #expect(!EventKitStore.sameOccurrence("CAL:EVENT", wanted))
    }
}

@Suite struct OccurrenceSearchTests {
    let inSeries = at("2026-12-07T10:00:00")
    let moved = at("2027-02-01T14:00:00")

    @Test func anOccurrenceInItsPlaceIsLookedForOnce() {
        let searches = EventKitStore.occurrenceSearches(occurrence: seconds(inSeries), start: seconds(inSeries))
        #expect(searches.count == 1)
        #expect(searches[0].from == inSeries.addingTimeInterval(-31 * 86_400))
        #expect(searches[0].to == inSeries.addingTimeInterval(32 * 86_400))
    }

    @Test func aMovedOccurrenceIsLookedForWhereItTakesPlaceFirst() {
        let searches = EventKitStore.occurrenceSearches(occurrence: seconds(inSeries), start: seconds(moved))
        #expect(searches.count == 2)
        // Eight weeks from its place in the series: only the first range has it.
        #expect(searches[0].from < moved && moved < searches[0].to)
        #expect(!(searches[1].from < moved && moved < searches[1].to))
        // The second is around its place in the series.
        #expect(searches[1].from == inSeries.addingTimeInterval(-31 * 86_400))
        #expect(searches[1].to == inSeries.addingTimeInterval(32 * 86_400))
    }
}
