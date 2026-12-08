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
