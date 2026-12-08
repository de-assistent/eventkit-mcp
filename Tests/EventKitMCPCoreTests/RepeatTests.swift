import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

@Suite struct RepeatTests {
    @Test func addsADailyReminderUntilAnInclusiveDay() async {
        let (tools, store) = makeTools()
        let r = await call(
            tools, "reminders_add",
            ["title": "Medicijn", "due": "2026-12-09T07:30", "repeat": "daily", "repeat_until": "2027-02-12"])
        #expect(r.error == nil)
        let added = r.json["added"] as? [String: Any]
        #expect(added?["recurring"] as? Bool == true)
        #expect(added?["repeat"] as? String == "daily")
        #expect(added?["interval"] as? Int == 1)
        #expect(added?["repeat_until"] as? String == "2027-02-12")
        let rule = await store.reminderItems.first?.recurrence
        #expect(rule?.frequency == .daily)
        // Up to the last second of 12 February in the tools' zone, so 07:30 that day still counts.
        #expect(rule?.until.map(dates.formatTime) == "2027-02-12T23:59:59+01:00")
    }

    @Test func intervalAndFrequencyCaseAreRead() async {
        let (tools, store) = makeTools()
        let r = await call(
            tools, "reminders_add", ["title": "Kliko", "due": "2026-12-04", "repeat": "Weekly", "interval": 2])
        #expect(r.error == nil)
        #expect(await store.reminderItems.first?.recurrence == Recurrence(frequency: .weekly, interval: 2))
        #expect((r.json["added"] as? [String: Any])?["repeat_until"] == nil)
        let asText = await call(
            tools, "reminders_add", ["title": "x", "due": "2026-12-04", "repeat": "monthly", "interval": "3"])
        #expect(asText.error == nil)
        #expect(await store.reminderItems.last?.recurrence?.interval == 3)
    }

    @Test func refusesARepeatWithoutADueDate() async {
        let (tools, store) = makeTools()
        let r = await call(tools, "reminders_add", ["title": "x", "repeat": "daily"])
        #expect(r.error?.contains("needs a due date") == true)
        #expect(await store.reminderItems.isEmpty)
    }

    @Test func refusesBadRepeatArguments() async {
        let (tools, store) = makeTools()
        let cases: [([String: Value], String)] = [
            (["repeat": "hourly"], "`repeat` must be one of"),
            (["repeat": "daily", "interval": 0], "from 1 to 999"),
            (["repeat": "daily", "interval": 1.5], "whole number"),
            (["interval": 2], "need `repeat`"),
            (["repeat_until": "2027-01-01"], "need `repeat`"),
            (["repeat": "daily", "repeat_until": "2026-12-01"], "before the due date"),
            (["repeat": "daily", "repeat_until": "morgen"], "morgen"),
        ]
        for (extra, message) in cases {
            var args: [String: Value] = ["title": "x", "due": "2026-12-04T08:00"]
            args.merge(extra) { _, b in b }
            let r = await call(tools, "reminders_add", args)
            #expect(r.error?.contains(message) == true, "\(extra): \(r.error ?? "no error")")
        }
        #expect(await store.reminderItems.isEmpty)
    }

    @Test func repeatUntilOnTheDueDayIsAllowed() async {
        let (tools, _) = makeTools()
        let r = await call(
            tools, "reminders_add", ["title": "x", "due": "2026-12-04T08:00", "repeat": "daily", "repeat_until": "2026-12-04"])
        #expect(r.error == nil)
    }

    @Test func updateSetsReplacesAndStopsTheRepeat() async {
        let (tools, store) = makeTools()
        let due = DueDate(date: dates.parse("2026-12-04T08:00")!.date, hasTime: true)
        await store.seed(Reminder(id: "a", title: "Pil", listID: "Family", due: due))

        var r = await call(tools, "reminders_update", ["id": "a", "repeat": "daily", "repeat_until": "2027-02-12"])
        #expect(r.error == nil)
        #expect((r.json["updated"] as? [String: Any])?["repeat"] as? String == "daily")

        r = await call(tools, "reminders_update", ["id": "a", "repeat": "weekly"])
        #expect(r.error == nil)
        // A new rule replaces the old one whole: its end goes too.
        #expect(await store.reminderItems.first?.recurrence == Recurrence(frequency: .weekly))

        r = await call(tools, "reminders_update", ["id": "a", "repeat": ""])
        #expect(r.error == nil)
        let updated = r.json["updated"] as? [String: Any]
        #expect(updated?["recurring"] == nil)
        #expect(updated?["repeat"] == nil)
        #expect(await store.reminderItems.first?.recurrence == nil)
    }

    @Test func updateLeavesTheRepeatAloneWithoutRepeat() async {
        let (tools, store) = makeTools()
        let due = DueDate(date: dates.parse("2026-12-04T08:00")!.date, hasTime: true)
        let rule = Recurrence(frequency: .daily, until: dates.parse("2027-02-12T23:59:59")!.date)
        await store.seed(Reminder(id: "a", title: "Pil", listID: "Family", due: due, recurrence: rule))
        let r = await call(tools, "reminders_update", ["id": "a", "title": "Pillen", "due": "2026-12-05T07:30"])
        #expect(r.error == nil)
        #expect(await store.reminderItems.first?.recurrence == rule)
    }

    @Test func updateNeedsADueDateForARepeat() async {
        let (tools, store) = makeTools()
        await store.seed(Reminder(id: "a", title: "Pil", listID: "Family"))
        var r = await call(tools, "reminders_update", ["id": "a", "repeat": "daily"])
        #expect(r.error?.contains("needs a due date") == true)
        // A due date in the same call is enough.
        r = await call(tools, "reminders_update", ["id": "a", "repeat": "daily", "due": "2026-12-04T08:00"])
        #expect(r.error == nil)
        // Removing the due date of a repeating reminder needs the repeat to stop too.
        r = await call(tools, "reminders_update", ["id": "a", "due": ""])
        #expect(r.error?.contains("stop the repeat") == true)
        r = await call(tools, "reminders_update", ["id": "a", "due": "", "repeat": ""])
        #expect(r.error == nil)
        #expect(await store.reminderItems.first?.due == nil)
        #expect(await store.reminderItems.first?.recurring == false)
    }

    @Test func updateChecksTheEndAgainstTheDueDateItWillHave() async {
        let (t, store) = makeTools()
        let due = DueDate(date: dates.parse("2026-12-04T08:00")!.date, hasTime: true)
        await store.seed(Reminder(id: "a", title: "Pil", listID: "Family", due: due))
        let r = await call(
            t, "reminders_update", ["id": "a", "due": "2027-03-01T08:00", "repeat": "daily", "repeat_until": "2027-02-12"])
        #expect(r.error?.contains("before the due date") == true)
    }

    @Test func listShowsTheRuleAndItsCount() async {
        let (tools, store) = makeTools()
        let due = DueDate(date: dates.parse("2026-12-04")!.date, hasTime: false)
        await store.seed(
            Reminder(id: "a", title: "x", listID: "Family", due: due, recurrence: Recurrence(frequency: .yearly, count: 5)))
        let r = await call(tools, "reminders_list")
        let item = (r.json["reminders"] as? [[String: Any]])?.first
        #expect(item?["repeat"] as? String == "yearly")
        #expect(item?["repeat_count"] as? Int == 5)
    }

    @Test func definitionsOfferTheRepeatFields() throws {
        for name in ["reminders_add", "reminders_update"] {
            let tool = try #require(Tools.definitions.first { $0.name == name })
            let properties = tool.inputSchema.objectValue?["properties"]?.objectValue
            for key in ["repeat", "interval", "repeat_until"] { #expect(properties?[key] != nil, "\(name).\(key)") }
        }
    }
}
