import EventKit
import EventKitMCPCore
@testable import EventKitMCPStore
import Foundation
import Testing

// A location alarm to EventKit and back. Only alarms on their own: no EventKitStore and no
// reminder is created here, so nothing of this Mac's Reminders is touched.

@Suite struct LocationAlarmTests {
    @Test func aLocationAlarmGoesToEventKitAndBack() {
        let alarm = LocationAlarm(place: Place(name: "Albert Heijn"), latitude: 52.5555, longitude: 5.9111, proximity: .leave, radius: 250)
        let ek = EventKitStore.ekAlarm(alarm)
        #expect(ek.proximity == .leave)
        #expect(ek.structuredLocation?.title == "Albert Heijn")
        #expect(ek.structuredLocation?.radius == 250)
        #expect(ek.absoluteDate == nil)
        let back = EventKitStore.locationAlarm(ek)
        #expect(back?.proximity == .leave)
        #expect(back?.radius == 250)
        #expect(back?.place.name == "Albert Heijn")
        #expect(abs((back?.latitude ?? 0) - 52.5555) < 1e-9)
        #expect(EventKitStore.locationAlarm(EventKitStore.ekAlarm(LocationAlarm(place: Place(name: "x"), latitude: 1, longitude: 2, proximity: .arrive)))?.proximity == .arrive)
    }

    @Test func theTitleCarriesTheAddressReminderShows() {
        let withAddress = LocationAlarm(
            place: Place(name: "Albert Heijn", address: "Oudestraat 1, Kampen"), latitude: 52.5, longitude: 5.9, proximity: .arrive)
        #expect(EventKitStore.ekAlarm(withAddress).structuredLocation?.title == "Albert Heijn, Oudestraat 1, Kampen")
        let same = LocationAlarm(place: Place(name: "Kampen", address: "Kampen"), latitude: 52.5, longitude: 5.9, proximity: .arrive)
        #expect(EventKitStore.ekAlarm(same).structuredLocation?.title == "Kampen")
    }

    @Test func anAlarmAtATimeIsNoLocationAlarm() {
        #expect(EventKitStore.locationAlarm(EKAlarm(absoluteDate: Date())) == nil)
        // A place without a proximity (as on an event) does not set anything off.
        let placeOnly = EKAlarm()
        placeOnly.structuredLocation = EKStructuredLocation(title: "x")
        #expect(EventKitStore.locationAlarm(placeOnly) == nil)
    }

    @Test func aRadiusOfZeroIsTheDefault() {
        let ek = EventKitStore.ekAlarm(LocationAlarm(place: Place(name: "x"), latitude: 1, longitude: 2, proximity: .arrive))
        ek.structuredLocation?.radius = 0
        #expect(EventKitStore.locationAlarm(ek)?.radius == LocationAlarm.defaultRadius)
    }
}
