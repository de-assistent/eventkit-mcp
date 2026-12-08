@testable import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

private func event(
    _ id: String, _ title: String, _ start: String, _ end: String, calendar: String = "Family",
    location: String? = "Sportlaan 1, Kampen", allDay: Bool = false, cancelled: Bool = false, declined: Bool = false
) -> Event {
    Event(
        id: id, title: title, calendarID: calendar, start: at(start), end: at(end), allDay: allDay,
        location: location, cancelled: cancelled, declined: declined)
}

private func addArgs(_ extra: [String: Value]) -> [String: Value] {
    ["title": "Squash", "start": "2026-12-05T19:00", "location": "KJLTC, Kampen"].merging(extra) { _, b in b }
}

@Suite struct TravelToolTests {
    @Test func minutesAreSetAndReadBack() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "25", "travel_from": "Thuis", "travel_mode": "bicycle"]))
        #expect(r.error == nil)
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["set"] as? Bool == true)
        #expect(travel?["minutes"] as? Int == 25)
        #expect(travel?["from"] as? String == "Thuis")
        #expect(travel?["mode"] as? String == "bicycle")
        #expect(travel?["origin"] as? String == "given")
        let added = r.json["added"] as? [String: Any]
        #expect(added?["travel_minutes"] as? Int == 25)
        #expect(added?["travel_from"] as? String == "Thuis")
        #expect(await store.routeCalls.isEmpty)

        let listed = await call(tools, "calendar_events", ["from": "2026-12-05", "to": "2026-12-05"])
        let first = (listed.json["events"] as? [[String: Any]])?.first
        #expect(first?["travel_minutes"] as? Int == 25)
        #expect(first?["travel_mode"] as? String == "bicycle")
    }

    @Test func minutesAsANumberAndWithoutAPlaceHaveNoMode() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", addArgs(["travel": 15, "travel_mode": "walking"]))
        #expect(r.error == nil)
        #expect(await store.eventItems.first?.travel == Travel(minutes: 15))
        #expect((r.json["travel"] as? [String: Any])?["mode"] == nil)
    }

    @Test func autoStartsAtThePreviousAppointment() async {
        let (tools, store) = makeTools()
        await store.seed(event("e-prev", "Werk", "2026-12-05T15:00", "2026-12-05T17:30", calendar: "Work", location: "Stationsplein 1, Zwolle"))
        await store.knowRoute("Stationsplein 1, Zwolle", "KJLTC, Kampen", minutes: 22.2)
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto", "travel_home": "Noordweg 111, Kampen"]))
        #expect(r.error == nil)
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["minutes"] as? Int == 25)
        #expect(travel?["origin"] as? String == "previous_event")
        #expect(travel?["previous_event"] as? String == "Werk")
        #expect(travel?["mode"] as? String == "car")
        #expect(travel?["from_address"] as? String == "Stationsplein 1, Zwolle (address)")
        // Arriving at the start of the event.
        #expect(await store.routeCalls == ["Stationsplein 1, Zwolle|KJLTC, Kampen|car|\(Int(at("2026-12-05T19:00").timeIntervalSince1970))"])
        let saved = await store.eventItems.last?.travel
        #expect(saved?.from?.latitude == 52)
        #expect(saved?.mode == .car)
    }

    @Test func autoTakesTheLatestEarlierAppointmentThatQualifies() async {
        let (tools, store) = makeTools()
        await store.seed(event("a", "Lunch", "2026-12-05T16:00", "2026-12-05T17:00", location: "Oudestraat 1, Kampen"))
        await store.seed(event("b", "Geen plek", "2026-12-05T17:00", "2026-12-05T18:30", location: nil))
        await store.seed(event("c", "Afgezegd", "2026-12-05T17:30", "2026-12-05T18:00", cancelled: true))
        await store.seed(event("d", "Nee gezegd", "2026-12-05T17:30", "2026-12-05T18:15", declined: true))
        await store.seed(event("e", "Hele dag", "2026-12-05", "2026-12-06", allDay: true))
        await store.seed(event("f", "Loopt door", "2026-12-05T18:00", "2026-12-05T19:30", location: "Ergens anders"))
        await store.seed(event("g", "Niet van Alex", "2026-12-05T17:45", "2026-12-05T18:20", calendar: "Other"))
        await store.knowRoute("Oudestraat 1, Kampen", "KJLTC, Kampen", minutes: 7)
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto"]))
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["previous_event"] as? String == "Lunch")
        #expect(travel?["minutes"] as? Int == 10)
    }

    @Test func autoFallsBackToHomeAfterTheWindow() async {
        let (tools, store) = makeTools()
        // Ended 3 hours and a minute before.
        await store.seed(event("a", "Ochtend", "2026-12-05T14:00", "2026-12-05T15:59"))
        await store.knowRoute("Noordweg 111, Kampen", "KJLTC, Kampen", .bicycle, minutes: 9)
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto", "travel_home": "Noordweg 111, Kampen", "travel_mode": "bicycle"]))
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["origin"] as? String == "home")
        #expect(travel?["minutes"] as? Int == 10)
        #expect(travel?["mode"] as? String == "bicycle")
    }

    @Test func autoIgnoresTheDayBefore() async {
        let (tools, store) = makeTools()
        await store.seed(event("a", "Feest", "2026-12-04T22:00", "2026-12-05T00:00"))
        await store.knowRoute("Noordweg 111, Kampen", "Kantoor", minutes: 20)
        let r = await call(
            tools, "calendar_add_event",
            ["title": "Vroeg", "start": "2026-12-05T01:00", "location": "Kantoor", "travel": "auto", "travel_home": "Noordweg 111, Kampen"])
        #expect((r.json["travel"] as? [String: Any])?["origin"] as? String == "home")
    }

    @Test func travelFromWinsOverThePreviousAppointment() async {
        let (tools, store) = makeTools()
        await store.seed(event("a", "Lunch", "2026-12-05T16:00", "2026-12-05T17:00", location: "Oudestraat 1, Kampen"))
        await store.knowRoute("Station Zwolle", "KJLTC, Kampen", .transit, minutes: 40)
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto", "travel_from": "Station Zwolle", "travel_mode": "transit"]))
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["origin"] as? String == "given")
        #expect(travel?["minutes"] as? Int == 40)
    }

    @Test func autoWithoutAPlaceToStartFromStillAddsTheEvent() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto"]))
        #expect(r.error == nil)
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["set"] as? Bool == false)
        #expect((travel?["reason"] as? String)?.contains("travel_home") == true)
        #expect(await store.eventItems.count == 1)
        #expect(await store.eventItems.first?.travel == nil)
    }

    @Test func noRouteStillAddsTheEvent() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto", "travel_home": "Nergens"]))
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["set"] as? Bool == false)
        #expect((travel?["reason"] as? String)?.hasPrefix("No route") == true)
        #expect(await store.eventItems.count == 1)
    }

    @Test func samePlaceHasNoTravelTime() async {
        let (tools, store) = makeTools()
        await store.seed(event("a", "Training", "2026-12-05T17:00", "2026-12-05T18:30", location: "KJLTC"))
        await store.knowRoute("KJLTC", "KJLTC, Kampen", minutes: 1, meters: 40)
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto"]))
        #expect((r.json["travel"] as? [String: Any])?["set"] as? Bool == false)
        #expect(await store.eventItems.last?.travel == nil)
    }

    @Test func autoNeedsALocationAndATime() async {
        let (tools, store) = makeTools()
        let noLocation = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05T10:00", "travel": "auto", "travel_home": "Thuis"])
        #expect(((noLocation.json["travel"] as? [String: Any])?["reason"] as? String)?.contains("no location") == true)
        let allDay = await call(tools, "calendar_add_event", ["title": "x", "start": "2026-12-05", "location": "Ergens", "travel": "30"])
        #expect(((allDay.json["travel"] as? [String: Any])?["reason"] as? String)?.contains("all-day") == true)
        #expect(await store.routeCalls.isEmpty)
        #expect(await store.eventItems.allSatisfy { $0.travel == nil })
    }

    @Test func aCalendarWithoutTravelTimeSaysSo() async {
        let (tools, store) = makeTools()
        await store.withoutTravel("Family")
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "20"]))
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["set"] as? Bool == false)
        #expect((travel?["reason"] as? String)?.contains("does not allow") == true)
        #expect(await store.eventItems.count == 1)
    }

    @Test func badArgumentsAreRefused() async {
        let (tools, store) = makeTools()
        for (args, message) in [
            (["travel_from": "Thuis"], "need `travel`"),
            (["travel": "soon"], "`travel` must be"),
            (["travel": "2000"], "`travel` must be"),
            (["travel": -5], "`travel` must be"),
            (["travel": "auto", "travel_mode": "plane"], "`travel_mode` must be"),
            (["travel": 1e20], "`travel` must be"),
            (["travel": 1e300], "`travel` must be"),
            (["travel": 12.5], "`travel` must be"),
            (["travel": "12.5"], "`travel` must be"),
        ] as [([String: Value], String)] {
            let r = await call(tools, "calendar_add_event", addArgs(args))
            #expect(r.error?.contains(message) == true, "\(args)")
        }
        #expect(await store.eventItems.isEmpty)
    }

    @Test func noTravelArgumentsMeansNoTravelTime() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", addArgs([:]))
        #expect(r.json["travel"] == nil)
        #expect(await store.eventItems.first?.travel == nil)
        #expect(await store.routeCalls.isEmpty)
    }
}

@Suite struct TravelUpdateTests {
    func seeded() async -> (Tools, FakeStore) {
        let (tools, store) = makeTools()
        var e = event("e-sq", "Squash", "2026-12-05T19:00", "2026-12-05T20:00", location: "KJLTC, Kampen")
        e.travel = Travel(minutes: 15, from: Place(name: "Thuis"), mode: .car)
        await store.seed(e)
        return (tools, store)
    }

    @Test func movingKeepsTheTravelTime() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "e-sq", "start": "2026-12-05T20:00"])
        #expect(r.error == nil)
        #expect(r.json["travel"] == nil)
        #expect(await store.eventItems.first?.travel?.minutes == 15)
        #expect((r.json["updated"] as? [String: Any])?["travel_minutes"] as? Int == 15)
    }

    @Test func noneRemovesIt() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "e-sq", "travel": "none"])
        #expect(r.error == nil)
        #expect((r.json["travel"] as? [String: Any])?["removed"] as? Bool == true)
        #expect(await store.eventItems.first?.travel == nil)
    }

    @Test func zeroMinutesRemovesIt() async {
        let (tools, store) = await seeded()
        _ = await call(tools, "calendar_update_event", ["id": "e-sq", "travel": 0])
        #expect(await store.eventItems.first?.travel == nil)
    }

    @Test func autoUsesTheNewStartAndLocationAndSkipsTheEventItself() async {
        let (tools, store) = await seeded()
        await store.seed(event("e-diner", "Eten", "2026-12-05T18:00", "2026-12-05T20:30", location: "Oudestraat 1, Kampen"))
        await store.knowRoute("Oudestraat 1, Kampen", "Sporthal Zuid", minutes: 12)
        // Moved to 21:00: the squash at its old place (ending 20:00) must not be the start.
        let r = await call(
            tools, "calendar_update_event",
            ["id": "e-sq", "start": "2026-12-05T21:00", "location": "Sporthal Zuid", "travel": "auto"])
        #expect(r.error == nil)
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["previous_event"] as? String == "Eten")
        #expect(travel?["minutes"] as? Int == 15)
        #expect(await store.routeCalls == ["Oudestraat 1, Kampen|Sporthal Zuid|car|\(Int(at("2026-12-05T21:00").timeIntervalSince1970))"])
    }

    @Test func autoThatCannotBeWorkedOutChangesNothing() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "e-sq", "travel": "auto"])
        #expect(r.error == nil)
        #expect((r.json["travel"] as? [String: Any])?["set"] as? Bool == false)
        #expect(await store.eventItems.first?.travel?.minutes == 15)
    }

    @Test func minutesOnUpdate() async {
        let (tools, store) = await seeded()
        _ = await call(tools, "calendar_update_event", ["id": "e-sq", "travel": "30", "travel_from": "Kantoor"])
        #expect(await store.eventItems.first?.travel == Travel(minutes: 30, from: Place(name: "Kantoor"), mode: .car))
    }
}

@Suite struct TravelReviewTests {
    func seeded(calendar: String = "Family") async -> (Tools, FakeStore) {
        let (tools, store) = makeTools()
        var e = event("e-sq", "Squash", "2026-12-05T19:00", "2026-12-05T20:00", calendar: calendar, location: "KJLTC, Kampen")
        e.travel = Travel(minutes: 20, from: Place(name: "Kantoor"), mode: .bicycle)
        await store.seed(e)
        return (tools, store)
    }

    @Test func wholeNumbersAsDoublesAreMinutes() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "calendar_add_event", addArgs(["travel": 25.0]))
        #expect(r.error == nil)
        #expect(await store.eventItems.first?.travel?.minutes == 25)
    }

    @Test func aCalendarThatKeepsTheOldTravelTimeIsNotReportedAsSet() async {
        let (tools, store) = await seeded()
        await store.withoutTravel("Family")
        let r = await call(tools, "calendar_update_event", ["id": "e-sq", "travel": "30"])
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["set"] as? Bool == false)
        #expect(await store.eventItems.first?.travel?.minutes == 20)
    }

    @Test func newMinutesKeepTheStartPlaceAndMode() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "e-sq", "travel": "25"])
        #expect((r.json["travel"] as? [String: Any])?["from"] as? String == "Kantoor")
        #expect(await store.eventItems.first?.travel == Travel(minutes: 25, from: Place(name: "Kantoor"), mode: .bicycle))
    }

    @Test func becomingAllDayDropsTheTravelTime() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "e-sq", "start": "2026-12-05"])
        #expect(r.error == nil)
        #expect(await store.eventItems.first?.travel == nil)
    }

    @Test func aSkippedAutoWithOtherChangesSaysWhatIsKept() async {
        let (tools, store) = await seeded()
        let r = await call(tools, "calendar_update_event", ["id": "e-sq", "title": "Squash!", "travel": "auto"])
        let travel = r.json["travel"] as? [String: Any]
        #expect(travel?["set"] as? Bool == false)
        #expect(travel?["kept_minutes"] as? Int == 20)
        #expect(await store.eventItems.first?.title == "Squash!")
    }

    @Test func anAppointmentThatOverlapsTheStartIsNotTheStart() async {
        let (tools, store) = makeTools()
        await store.seed(event("a", "Loopt door", "2026-12-05T18:00", "2026-12-05T19:15", location: "Ergens"))
        await store.knowRoute("Thuis", "KJLTC, Kampen", minutes: 10)
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto", "travel_home": "Thuis"]))
        #expect((r.json["travel"] as? [String: Any])?["origin"] as? String == "home")
    }

    @Test func endingExactlyThreeHoursBeforeStillCounts() async {
        let (tools, store) = makeTools()
        await store.seed(event("a", "Middag", "2026-12-05T15:00", "2026-12-05T16:00", location: "Oudestraat 1, Kampen"))
        await store.knowRoute("Oudestraat 1, Kampen", "KJLTC, Kampen", minutes: 6)
        let r = await call(tools, "calendar_add_event", addArgs(["travel": "auto"]))
        #expect((r.json["travel"] as? [String: Any])?["previous_event"] as? String == "Middag")
    }
}

@Suite struct TravelRuleTests {
    @Test func roundsUpToFiveMinutes() {
        #expect(TravelRules.minutes(0) == 5)
        #expect(TravelRules.minutes(300) == 5)
        #expect(TravelRules.minutes(301) == 10)
        #expect(TravelRules.minutes(82 * 60) == 85)
    }

    @Test func toolsOfferTheTravelInputs() {
        for name in ["calendar_add_event", "calendar_update_event"] {
            let tool = Tools.definitions.first { $0.name == name }
            let properties = tool?.inputSchema.objectValue?["properties"]?.objectValue
            for key in ["travel", "travel_from", "travel_home", "travel_mode"] {
                #expect(properties?[key] != nil, "\(name) \(key)")
            }
        }
    }
}
