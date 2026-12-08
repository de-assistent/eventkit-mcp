import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

// Location reminders: `location…` on reminders_add and reminders_update, with a place looked up
// through the store (Apple Maps on the real one) or given as coordinates.

@Suite struct LocationTests {
    private func withPlaces() async -> (Tools, FakeStore) {
        let (tools, store) = makeTools()
        await store.knowPlace("Albert Heijn Kampen", name: "Albert Heijn", address: "Oudestraat 1, Kampen", latitude: 52.5555, longitude: 5.9111)
        return (tools, store)
    }

    @Test func addsAReminderOnArrivingAtAPlaceItLooksUp() async {
        let (tools, store) = await withPlaces()
        let r = await call(tools, "reminders_add", ["title": "Luiers", "location": "Albert Heijn Kampen"])
        #expect(r.error == nil)
        #expect(await store.placeCalls == ["Albert Heijn Kampen"])
        let location = (r.json["added"] as? [String: Any])?["location"] as? [String: Any]
        #expect(location?["name"] as? String == "Albert Heijn")
        #expect(location?["address"] as? String == "Oudestraat 1, Kampen")
        #expect(location?["trigger"] as? String == "arrive")
        #expect(location?["radius"] as? Int == 100)
        #expect(location?["latitude"] as? Double == 52.5555)
        // Which place Maps chose, said plainly.
        let found = r.json["location_found"] as? String
        #expect(found?.hasPrefix("Albert Heijn, Oudestraat 1, Kampen (Apple Maps' first match for \"Albert Heijn Kampen\"") == true)
        let saved = await store.reminderItems.first?.location
        #expect(saved?.proximity == .arrive)
        #expect(saved?.longitude == 5.9111)
    }

    @Test func coordinatesNeedNoLookup() async {
        let (tools, store) = makeTools()
        let r = await call(
            tools, "reminders_add",
            ["title": "Vuilnis buiten", "location": "Thuis", "location_latitude": 52.55, "location_longitude": "5.92",
             "location_trigger": "Leave", "location_radius": 200])
        #expect(r.error == nil)
        #expect(await store.placeCalls.isEmpty)
        #expect(r.json["location_found"] == nil)
        let saved = await store.reminderItems.first?.location
        #expect(saved == LocationAlarm(place: Place(name: "Thuis", latitude: 52.55, longitude: 5.92), latitude: 52.55, longitude: 5.92, proximity: .leave, radius: 200))
        // Without a name, the coordinates are the name.
        let bare = await call(tools, "reminders_add", ["title": "x", "location_latitude": 52.5, "location_longitude": 5.9])
        #expect(((bare.json["added"] as? [String: Any])?["location"] as? [String: Any])?["name"] as? String == "52.50000, 5.90000")
    }

    @Test func refusesBadLocationArguments() async {
        let (tools, store) = await withPlaces()
        let cases: [([String: Value], String)] = [
            (["location": "Nergenshuizen"], "Apple Maps does not know \"Nergenshuizen\""),
            (["location": "Albert Heijn Kampen", "location_trigger": "near"], "`location_trigger` must be one of: arrive, leave"),
            (["location": "Albert Heijn Kampen", "location_radius": 10], "from 50 to 10000 meters"),
            (["location": "Albert Heijn Kampen", "location_radius": 20_000], "from 50 to 10000 meters"),
            (["location_latitude": 52.5], "go together"),
            (["location_latitude": 95, "location_longitude": 5], "from -90 to 90"),
            (["location_latitude": "noord", "location_longitude": 5], "must be a number"),
            (["location_trigger": "leave"], "need `location`"),
            (["location_radius": 100], "need `location`"),
            (["location": .string(String(repeating: "a", count: 201))], "too long"),
            (["location": "   "], "`location` is empty"),
            (["location": ""], "`location` is empty"),
        ]
        for (extra, message) in cases {
            var args: [String: Value] = ["title": "x"]
            args.merge(extra) { _, b in b }
            let r = await call(tools, "reminders_add", args)
            #expect(r.error?.contains(message) == true, "\(extra): \(r.error ?? "no error")")
        }
        #expect(await store.reminderItems.isEmpty)
    }

    @Test func updateSetsChangesAndRemovesTheLocation() async {
        let (tools, store) = await withPlaces()
        await store.seed(Reminder(id: "a", title: "Luiers", listID: "Family"))

        var r = await call(tools, "reminders_update", ["id": "a", "location": "Albert Heijn Kampen"])
        #expect(r.error == nil)
        #expect(await store.reminderItems.first?.location?.place.name == "Albert Heijn")

        // Only the trigger or the radius: the place stays, no new lookup.
        r = await call(tools, "reminders_update", ["id": "a", "location_trigger": "leave", "location_radius": 300])
        #expect(r.error == nil)
        let changed = await store.reminderItems.first?.location
        #expect(changed?.proximity == .leave)
        #expect(changed?.radius == 300)
        #expect(changed?.place.name == "Albert Heijn")
        #expect(await store.placeCalls.count == 1)

        // A new place keeps the trigger and radius it had.
        r = await call(tools, "reminders_update", ["id": "a", "location": "Werk", "location_latitude": 52.1, "location_longitude": 5.1])
        #expect(await store.reminderItems.first?.location?.proximity == .leave)
        #expect(await store.reminderItems.first?.location?.radius == 300)

        // Only coordinates: the place keeps its name.
        r = await call(tools, "reminders_update", ["id": "a", "location_latitude": 52.2, "location_longitude": 5.2])
        #expect(r.error == nil)
        #expect(await store.reminderItems.first?.location?.place.name == "Werk")
        #expect(await store.reminderItems.first?.location?.latitude == 52.2)

        r = await call(tools, "reminders_update", ["id": "a", "location": "", "location_radius": 100])
        #expect(r.error?.contains("leave out the other") == true)
        r = await call(tools, "reminders_update", ["id": "a", "location": ""])
        #expect(r.error == nil)
        #expect(await store.reminderItems.first?.location == nil)
        #expect((r.json["updated"] as? [String: Any])?["location"] == nil)
    }

    @Test func aChangeOfTriggerNeedsALocation() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "x", listID: "Family"))
        let r = await call(tools, "reminders_update", ["id": "a", "location_trigger": "leave"])
        #expect(r.error?.contains("need `location`") == true)
    }

    @Test func theToolsOfferTheInputs() {
        for name in ["reminders_add", "reminders_update"] {
            let tool = Tools.definitions.first { $0.name == name }
            guard case .object(let schema)? = tool?.inputSchema, case .object(let props)? = schema["properties"] else {
                Issue.record("no schema for \(name)")
                continue
            }
            for key in ["location", "location_latitude", "location_longitude", "location_trigger", "location_radius"] {
                #expect(props[key] != nil, "\(name) lacks \(key)")
            }
        }
    }
}
