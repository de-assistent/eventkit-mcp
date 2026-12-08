import Foundation
import MCP

/// The MCP tools: definitions, argument checks, access per person, and the JSON the model
/// gets back. The store does the actual work.
public struct Tools: Sendable {
    public let store: any AgendaStore
    public let dates: Dates
    public let now: @Sendable () -> Date
    /// True once the caller has given up on this call (it timed out or its connection closed):
    /// a change that has not been saved yet is then not made, so a retry cannot make it twice.
    public let cancelled: @Sendable () -> Bool

    /// Longest range `calendar_events` returns, in days.
    public static let maxRangeDays = 92
    /// Most reminders `reminders_list` returns.
    public static let maxReminders = 200
    /// Longest JSON text `calendar_events` and `reminders_list` return, in characters, so a
    /// client that cuts long tool results does not get broken JSON.
    public static let maxResultLength = 30_000
    /// Notes longer than this are shortened in a result that would otherwise be too long.
    public static let shortNotesLength = 300

    public init(
        store: any AgendaStore, dates: Dates, now: @escaping @Sendable () -> Date = { Date() },
        cancelled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.store = store
        self.dates = dates
        self.now = now
        self.cancelled = cancelled
    }

    // MARK: - Definitions

    public static let definitions: [Tool] = [
        tool(
            "reminders_lists",
            "List the Apple Reminders lists this person may use, with their account. `default` is where new reminders go. An entry with exists=false is not on this Mac; one with ambiguous=true is a name more than one list on this Mac has, and cannot be used until it is chosen again in the settings window.",
            [:], required: [], kind: .read),
        tool(
            "reminders_list",
            "List open reminders from Apple Reminders, with their id, list and due date. Without `list`, all of this person's lists; `missing` names configured lists this Mac does not have, `ambiguous` configured names more than one list has (both are left out). `notes_shortened` means long notes were cut to their start; `truncated` means not all reminders fit and `count` is the total.",
            [
                "list": prop("string", "Name of one reminder list."),
                "include_completed": prop("boolean", "Also return completed reminders. Default false."),
            ], required: [], kind: .read),
        tool(
            "reminders_add",
            "Add a reminder to Apple Reminders. It syncs to this person's other devices through iCloud. \(repeatHelp) \(locationHelp)",
            [
                "title": prop("string", "What to be reminded of."),
                "list": prop("string", "Reminder list. Default: this person's first list."),
                "due": prop("string", "Due date: 2026-12-05 for a day, 2026-12-05T09:00 for a day and time (local time). A time also sets an alert."),
                "notes": prop("string", "Extra notes."),
                "priority": enumProp(Priority.allCases.map(\.rawValue), "Priority. Default none."),
            ].merging(repeatProps(update: false)) { a, _ in a }.merging(locationProps(update: false)) { a, _ in a },
            required: ["title"], kind: .write),
        tool(
            "reminders_update",
            "Change a reminder, or mark it done with completed=true. Only the given fields change. A repeating reminder (recurring=true) is one item: a new due date moves the whole series. \(repeatHelp) A new `repeat` replaces the old rule; `interval` and `repeat_until` only go with `repeat`. \(locationHelp) A new `location` replaces the old one; `location_trigger` or `location_radius` alone change the one it has.",
            [
                "id": prop("string", "The reminder id from reminders_list."),
                "title": prop("string", "New title."),
                "list": prop("string", "Move to this list."),
                "due": prop("string", "New due date (2026-12-05 or 2026-12-05T09:00). An empty string removes the due date."),
                "notes": prop("string", "New notes (replaces the old ones)."),
                "priority": enumProp(Priority.allCases.map(\.rawValue), "New priority."),
                "completed": prop("boolean", "true marks it done, false opens it again."),
            ].merging(repeatProps(update: true)) { a, _ in a }.merging(locationProps(update: true)) { a, _ in a },
            required: ["id"], kind: .update),
        tool(
            "reminders_delete",
            "Delete a reminder for good. To finish one, use reminders_update with completed=true instead. Deleting a repeating reminder (recurring=true) removes the whole series.",
            ["id": prop("string", "The reminder id from reminders_list.")], required: ["id"], kind: .delete),
        tool(
            "calendar_list",
            "List the calendars this person may see, with their account, and which of them they may change. `default` is where new events go. An entry with exists=false is not on this Mac; one with ambiguous=true is a name more than one calendar on this Mac has, and cannot be used until it is chosen again in the settings window.",
            [:], required: [], kind: .read),
        tool(
            "calendar_events",
            "List events in Apple Calendar between two dates, each with id, start, end and weekday. Default: today and the next 7 days. At most \(maxRangeDays) days at once. An event with cancelled=true is not taking place; one with declined=true is an invitation this person said no to. `count` is the number of events in the range; `missing` names configured calendars this Mac does not have, `ambiguous` configured names more than one calendar has (both are left out). `notes_shortened` means long notes were cut to their start. `truncated` means not all events fit: ask again with `from` set to `next_from` and the same `to` for the rest. An event with travel time has `travel_minutes` (blocked before its start), and `travel_from` and `travel_mode` when Apple Calendar has them.",
            [
                "from": prop("string", "Start: 2026-12-05 (from the start of that day) or 2026-12-05T12:00."),
                "to": prop("string", "End: 2026-12-12 (up to and including that day) or 2026-12-12T18:00."),
                "calendar": prop("string", "Only this calendar."),
            ], required: [], kind: .read),
        tool(
            "calendar_add_event",
            "Add an event to Apple Calendar. A start without a time (2026-12-05) makes an all-day event. \(eventRepeatHelp) \(travelHelp)",
            [
                "title": prop("string", "Title."),
                "start": prop("string", "Start: 2026-12-05T10:00 (local time) or 2026-12-05 for all day."),
                "end": prop("string", "End. Default: one hour after the start, or the same day for all day. For all day, the last day (inclusive)."),
                "calendar": prop("string", "Calendar. Default: this person's first calendar."),
                "location": prop("string", "Location or address."),
                "notes": prop("string", "Notes."),
            ].merging(travelProps) { a, _ in a }.merging(repeatProps(update: false, event: true)) { a, _ in a },
            required: ["title", "start"], kind: .write),
        tool(
            "calendar_update_event",
            "Change one event (for a repeating event: only this occurrence). Only the given fields change; moving the start keeps the duration unless `end` is given. The travel time stays as it is unless `travel` is given (new minutes without `travel_from` keep its start place), or the event becomes all-day. With `repeat`, the whole call applies to this occurrence and the ones after it (\"this and future events\"); earlier ones keep what they had. An empty `repeat` makes this occurrence the last. \(eventRepeatHelp) \(travelHelp)",
            [
                "id": prop("string", "The event id from calendar_events."),
                "title": prop("string", "New title."),
                "start": prop("string", "New start."),
                "end": prop("string", "New end."),
                "calendar": prop("string", "Move to this calendar."),
                "location": prop("string", "New location."),
                "notes": prop("string", "New notes (replaces the old ones)."),
            ].merging(travelProps) { a, _ in a }.merging(repeatProps(update: true, event: true)) { a, _ in a },
            required: ["id"], kind: .update),
        tool(
            "calendar_delete_event",
            "Delete one event (for a repeating event: only this occurrence).",
            ["id": prop("string", "The event id from calendar_events.")], required: ["id"], kind: .delete),
    ]

    private static let repeatHelp =
        "To make it repeat, give `repeat` (daily, weekly, monthly or yearly), with `interval` for every so many (2 with weekly is every other week) and `repeat_until` for the last day; it needs a due date, the first time. The result shows `repeat`, `interval` and `repeat_until`."

    private static let eventRepeatHelp =
        "To make it repeat, give `repeat` (daily, weekly, monthly or yearly) from its start, with `interval` for every so many and `repeat_until` for the last day. The result shows `repeat`, `interval` and `repeat_until`."

    private static func repeatProps(update: Bool, event: Bool = false) -> [String: Value] {
        let from = event ? "its start" : "the due date"
        return [
            "repeat": update
                ? prop("string", "Repeat: daily, weekly, monthly or yearly, counted from \(from). An empty string stops it repeating.")
                : enumProp(Frequency.allCases.map(\.rawValue), event ? "Repeat, counted from the start." : "Repeat, counted from the due date. Needs `due`."),
            "interval": prop("integer", "With `repeat`: every this many days, weeks, months or years. Default 1."),
            "repeat_until": prop("string", "With `repeat`: the last day it may come back (2027-02-12, inclusive). Default: no end."),
        ]
    }

    private static let locationHelp =
        "To remind on arriving at or leaving a place (as \"When I Arrive\" in the Reminders app), give `location`: an address or place name, which Apple Maps looks up, or with `location_latitude` and `location_longitude` only the name it shows. `location_trigger` is arrive (default) or leave, `location_radius` the distance in meters (default \(Int(LocationAlarm.defaultRadius))). It goes off on the person's iPhone, which needs location access for Reminders. The result shows `location` with the place, its coordinates, trigger and radius; after a lookup `location_found` says which place Apple Maps chose (its first match): tell the person, and give the street and town when it may be another branch."

    private static func locationProps(update: Bool) -> [String: Value] {
        [
            "location": prop(
                "string",
                "Place to remind at: an address or place name (\"Albert Heijn Kampen\"), or only the name with coordinates." + (update ? " An empty string removes the location reminder." : "")),
            "location_latitude": prop("number", "Latitude of the place (with `location_longitude`); then Apple Maps is not asked."),
            "location_longitude": prop("number", "Longitude of the place (with `location_latitude`)."),
            "location_trigger": enumProp(Proximity.allCases.map(\.rawValue), "Remind on arriving (arrive, default) or on leaving (leave)."),
            "location_radius": prop(
                "integer",
                "How close counts as there, in meters, \(Int(LocationAlarm.radiusRange.lowerBound)) to \(Int(LocationAlarm.radiusRange.upperBound)). Default \(Int(LocationAlarm.defaultRadius))."),
        ]
    }

    private static let travelHelp =
        "Travel time (`travel`) blocks time before the event in Apple Calendar, from a start location. `auto` works it out with Apple Maps, arriving at the start: from `travel_from` when given, else from the location of the latest earlier appointment that day that ended at most \(Int(TravelRules.window / 3600)) hours before, else from `travel_home`. The result's `travel` says what was set, or why not; the event is saved either way."

    private static let travelProps: [String: Value] = [
        "travel": prop("string", "Travel time before the event: \"auto\", a number of minutes (\"25\"), or \"none\" to remove it."),
        "travel_from": prop("string", "Where the travel starts (address or place). With minutes, only the name Apple Calendar shows."),
        "travel_home": prop("string", "With \"auto\": where to start when there is no earlier appointment close enough (an address)."),
        "travel_mode": enumProp(TravelMode.allCases.map(\.rawValue), "How the person travels. Default car."),
    ]

    /// `update` replaces what was there (notes, a due date, the time), so it counts as
    /// destructive, as `delete` does; only adding leaves everything that was there.
    private enum Kind { case read, write, update, delete }

    private static func tool(
        _ name: String, _ description: String, _ properties: [String: Value], required: [String], kind: Kind
    ) -> Tool {
        Tool(
            name: name,
            description: description,
            inputSchema: .object([
                "type": "object",
                "properties": .object(properties),
                "required": .array(required.map { .string($0) }),
                "additionalProperties": false,
            ]),
            annotations: .init(
                readOnlyHint: kind == .read,
                destructiveHint: kind == .update || kind == .delete,
                idempotentHint: kind == .read || kind == .delete,
                openWorldHint: false
            )
        )
    }

    private static func prop(_ type: String, _ description: String) -> Value {
        .object(["type": .string(type), "description": .string(description)])
    }

    private static func enumProp(_ values: [String], _ description: String) -> Value {
        .object([
            "type": "string", "enum": .array(values.map { .string($0) }), "description": .string(description),
        ])
    }

    // MARK: - Calls

    public func call(name: String, arguments: [String: Value]?, user: UserScope) async -> CallTool.Result {
        let args = Args(arguments ?? [:])
        do {
            // The store checks this again right before it saves (see `StoreCall`).
            let value: Value = try await StoreCall.$cancelled.withValue(cancelled) {
                switch name {
                case "reminders_lists": try await remindersLists(user)
                case "reminders_list": try await remindersList(args, user)
                case "reminders_add": try await remindersAdd(args, user)
                case "reminders_update": try await remindersUpdate(args, user)
                case "reminders_delete": try await remindersDelete(args, user)
                case "calendar_list": try await calendarList(user)
                case "calendar_events": try await calendarEvents(args, user)
                case "calendar_add_event": try await calendarAdd(args, user)
                case "calendar_update_event": try await calendarUpdate(args, user)
                case "calendar_delete_event": try await calendarDelete(args, user)
                default: throw ToolError("Unknown tool \(name)")
                }
            }
            return .init(content: [.text(text: Self.json(value), annotations: nil, _meta: nil)], isError: false)
        } catch {
            return .init(content: [.text(text: "\(error)", annotations: nil, _meta: nil)], isError: true)
        }
    }

    static func json(_ value: Value) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Reminders

    /// This person's reminder lists as the Mac has them now.
    private func lists(_ user: UserScope) async throws -> Granted {
        Granted(write: user.reminderLists, on: try await store.reminderLists())
    }

    /// This person's calendars as the Mac has them now.
    private func calendars(_ user: UserScope) async throws -> Granted {
        Granted(write: user.calendars, read: user.readOnlyCalendars, on: try await store.calendars())
    }

    /// The entries of `calendar_list` and `reminders_lists`, in the order of config.json.
    private func entries(_ granted: Granted, _ value: (Granted.Item) -> [String: Value]) -> [Value] {
        granted.entries.map {
            switch $0 {
            case .item(let item):
                var o = value(item)
                o["name"] = .string(item.name)
                o["account"] = .string(item.info.account)
                o["exists"] = .bool(true)
                return .object(o)
            case .missing(let label): return .object(["name": .string(label), "exists": .bool(false)])
            case .ambiguous(let label):
                return .object(["name": .string(label), "exists": .bool(true), "ambiguous": .bool(true)])
            }
        }
    }

    private func remindersLists(_ user: UserScope) async throws -> Value {
        let granted = try await lists(user)
        return .object([
            "lists": .array(entries(granted) { _ in [:] }),
            "default": user.reminderLists.first.flatMap(granted.item).map { .string($0.name) } ?? .null,
        ])
    }

    private func remindersList(_ args: Args, _ user: UserScope) async throws -> Value {
        let granted = try await lists(user)
        let lists: [String]
        var result: [String: Value] = [:]
        if let list = try args.string("list") {
            lists = [try requireList(list, granted).info.id]
        } else {
            // A configured list the Mac does not have would otherwise read as an empty list.
            lists = granted.items.map(\.info.id)
            if !granted.missing.isEmpty { result["missing"] = .array(granted.missing.map(Value.string)) }
            if !granted.ambiguous.isEmpty { result["ambiguous"] = .array(granted.ambiguous.map(Value.string)) }
        }
        let includeCompleted = try args.bool("include_completed") ?? false
        let all = try await store.reminders(lists: lists, includeCompleted: includeCompleted, timeZone: dates.timeZone)
        let sorted = all.sorted { a, b in
            if a.completed != b.completed { return !a.completed }
            switch (a.due?.date, b.due?.date) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.title.localizedCompare(b.title) == .orderedAscending
            }
        }
        result["count"] = .int(sorted.count)
        if sorted.count > Self.maxReminders { result["truncated"] = .bool(true) }
        return .object(Self.fit(Array(sorted.prefix(Self.maxReminders)), as: "reminders", in: result) {
            reminderValue($0, granted, shortNotes: $1)
        })
    }

    /// Puts `items` under `key` in `result` and keeps the JSON text under `maxResultLength`:
    /// first by shortening long notes, then by leaving out items from the end. `leftOut` gets
    /// the first item left out, to say where to continue.
    static func fit<T>(
        _ items: [T], as key: String, in result: [String: Value], _ value: (T, Bool) -> Value,
        leftOut: (T, inout [String: Value]) -> Void = { _, _ in }
    ) -> [String: Value] {
        // Measured in UTF-16 units, as a JavaScript string's length counts it.
        func fits(_ o: [String: Value]) -> Bool { json(.object(o)).utf16.count < maxResultLength }
        var object = result
        let full = items.map { value($0, false) }
        object[key] = .array(full)
        if fits(object) { return object }

        let short = items.map { value($0, true) }
        if short != full { object["notes_shortened"] = .bool(true) }
        object[key] = .array(short)
        if fits(object) { return object }

        guard !items.isEmpty else { return object }
        // The largest number of items that fits, with the keys that say the result is cut.
        object["truncated"] = .bool(true)
        func cut(_ count: Int) -> [String: Value] {
            var o = object
            o[key] = .array(Array(short.prefix(count)))
            leftOut(items[count], &o)
            return o
        }
        var low = 0, high = items.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if fits(cut(mid)) { low = mid } else { high = mid - 1 }
        }
        return cut(low)
    }

    private func remindersAdd(_ args: Args, _ user: UserScope) async throws -> Value {
        let title = try args.requiredString("title")
        let granted = try await lists(user)
        let list: Granted.Item
        if let name = try args.string("list") {
            list = try requireList(name, granted)
        } else {
            guard let first = user.reminderLists.first else { throw ToolError("This person has no reminder lists") }
            guard let item = granted.item(first) else { throw unusable(first.description, granted, list: true) }
            list = item
        }
        let due = try args.string("due").map(parseDue)
        var recurrence: Recurrence?
        if case .set(let rule) = try repeatRequest(args) {
            try checkRepeat(rule, due: due)
            recurrence = rule
        }
        var location: LocationAlarm?
        let (request, found) = try await locationRequest(args, current: nil, adding: true)
        if case .set(let alarm) = request { location = alarm }
        let new = NewReminder(
            title: title, listID: list.info.id, due: due,
            notes: try args.string("notes"), priority: try args.priority("priority") ?? .none, recurrence: recurrence,
            location: location)
        var result: [String: Value] = [
            "added": reminderValue(try await naming(granted, list: true) { try await store.addReminder(new, timeZone: dates.timeZone) }, granted)
        ]
        if let found { result["location_found"] = .string(found) }
        return .object(result)
    }

    private func remindersUpdate(_ args: Args, _ user: UserScope) async throws -> Value {
        let id = try args.requiredString("id")
        let granted = try await lists(user)
        let current = try await ownedReminder(id, granted)
        var change = ReminderChange()
        change.title = try args.title()
        if let name = try args.string("list") {
            let list = try requireList(name, granted)
            if list.info.id != current.listID { change.listID = list.info.id }
        }
        if let due = try args.string("due") {
            if due.trimmingCharacters(in: .whitespaces).isEmpty {
                change.clearDue = true
            } else {
                change.due = try parseDue(due)
            }
        }
        change.notes = try args.string("notes")
        change.priority = try args.priority("priority")
        change.completed = try args.bool("completed")
        let due = change.clearDue ? nil : change.due ?? current.due
        switch try repeatRequest(args) {
        case .set(let rule):
            try checkRepeat(rule, due: due)
            change.recurrence = rule
        case .clear:
            change.clearRecurrence = true
        case nil:
            if current.recurring && change.clearDue {
                throw ToolError(
                    "A repeating reminder needs a due date. To remove the due date, also stop the repeat with `repeat` set to an empty string")
            }
        }
        let (request, found) = try await locationRequest(args, current: current.location, adding: false)
        switch request {
        case .set(let alarm): change.location = alarm
        case .clear: change.clearLocation = true
        case nil: break
        }
        if change == ReminderChange() { throw ToolError("Nothing to change: give at least one field besides id") }
        let updated = try await naming(granted, list: true) { try await store.updateReminder(id: id, change, timeZone: dates.timeZone) }
        var result: [String: Value] = ["updated": reminderValue(updated, granted)]
        if let found { result["location_found"] = .string(found) }
        return .object(result)
    }

    private func remindersDelete(_ args: Args, _ user: UserScope) async throws -> Value {
        let id = try args.requiredString("id")
        let granted = try await lists(user)
        let current = try await ownedReminder(id, granted)
        try beforeSaving()
        try await store.deleteReminder(id: id)
        return .object(["deleted": reminderValue(current, granted)])
    }

    private func ownedReminder(_ id: String, _ granted: Granted) async throws -> Reminder {
        guard let reminder = try await store.reminder(id: id, timeZone: dates.timeZone), granted.item(id: reminder.listID) != nil else {
            // Same answer for "does not exist" and "not yours": no probing other lists.
            throw ToolError("No reminder with id \(id) in this person's lists")
        }
        return reminder
    }

    /// The list a name from the model stands for, when it is one of this person's.
    private func requireList(_ name: String, _ granted: Granted) throws -> Granted.Item {
        guard let item = granted.named(name) else { throw unusable(name, granted, list: true) }
        return item
    }

    /// Why a name is not one of this person's usable lists or calendars.
    private func unusable(_ name: String, _ granted: Granted, list: Bool) -> ToolError {
        if granted.missing.contains(name) {
            return Self.notOnThisMac(list ? StoreError.noSuchList(name) : StoreError.noSuchCalendar(name))
        }
        if granted.ambiguous.contains(name) {
            return ToolError(
                "More than one \(list ? "reminder list" : "calendar") on this Mac is named \"\(name)\", so none of them is used; choose the right one in the settings window on the Mac")
        }
        let names = granted.items.map(\.name).joined(separator: ", ")
        return ToolError(
            list
                ? "\"\(name)\" is not one of this person's reminder lists: \(names)"
                : "\"\(name)\" is not one of this person's calendars: \(names)")
    }

    /// What the `location…` inputs ask for; `nil` when none of them is given.
    enum LocationRequest: Equatable { case set(LocationAlarm), clear }

    /// Reads the `location…` inputs. A place name without coordinates is looked up with Apple Maps;
    /// then `found` says which place Maps chose, so the model can check it is the right one.
    /// `location_trigger` or `location_radius` alone change `current` (on update).
    func locationRequest(_ args: Args, current: LocationAlarm?, adding: Bool) async throws -> (LocationRequest?, found: String?) {
        let name = try args.string("location")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let latitude = try args.double("location_latitude")
        let longitude = try args.double("location_longitude")
        let triggerText = try args.string("location_trigger")?.trimmingCharacters(in: .whitespaces).lowercased()
        let radiusValue = try args.double("location_radius")
        if name == nil && latitude == nil && longitude == nil && triggerText == nil && radiusValue == nil { return (nil, nil) }

        var trigger: Proximity?
        if let triggerText {
            guard let p = Proximity(rawValue: triggerText) else {
                throw ToolError("`location_trigger` must be one of: \(Proximity.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            trigger = p
        }
        if let radiusValue, !LocationAlarm.radiusRange.contains(radiusValue) {
            throw ToolError(
                "`location_radius` must be from \(Int(LocationAlarm.radiusRange.lowerBound)) to \(Int(LocationAlarm.radiusRange.upperBound)) meters")
        }
        if (latitude == nil) != (longitude == nil) {
            throw ToolError("`location_latitude` and `location_longitude` go together")
        }
        if name?.isEmpty == true {
            if adding { throw ToolError("`location` is empty: give an address or place name, or leave it out") }
            guard latitude == nil, trigger == nil, radiusValue == nil else {
                throw ToolError("`location` is empty, which removes the location reminder; leave out the other `location…` inputs")
            }
            return (.clear, nil)
        }
        guard name != nil || latitude != nil else {
            // Only the trigger or the radius: a change of the location the reminder has.
            guard var alarm = current else {
                throw ToolError("`location_trigger` and `location_radius` need `location` (an address or place name)")
            }
            if let trigger { alarm.proximity = trigger }
            if let radiusValue { alarm.radius = radiusValue }
            return (.set(alarm), nil)
        }
        let place: Place
        let lat: Double, lon: Double
        var found: String?
        if let latitude, let longitude {
            guard (-90...90).contains(latitude), (-180...180).contains(longitude), !(latitude == 0 && longitude == 0) else {
                throw ToolError("`location_latitude` must be from -90 to 90 and `location_longitude` from -180 to 180")
            }
            // Without a name the place keeps the name it had (on update), else the coordinates are the name.
            place = Place(
                name: name ?? current?.place.name ?? String(format: "%.5f, %.5f", latitude, longitude), latitude: latitude,
                longitude: longitude)
            (lat, lon) = (latitude, longitude)
        } else {
            let query = name ?? ""
            guard query.count <= 200 else { throw ToolError("`location` is too long (at most 200 characters)") }
            let hit = try await store.findPlace(query)
            guard let hitLat = hit.latitude, let hitLon = hit.longitude else {
                throw ToolError("Apple Maps found \"\(query)\" but without coordinates; give `location_latitude` and `location_longitude`")
            }
            place = Place(name: hit.name, address: hit.address, latitude: hitLat, longitude: hitLon)
            (lat, lon) = (hitLat, hitLon)
            let shown = hit.address.map { $0.isEmpty || $0 == hit.name ? hit.name : "\(hit.name), \($0)" } ?? hit.name
            found = "\(shown) (Apple Maps' first match for \"\(query)\"; if that is not the place meant, try again with the street and town, or with coordinates)"
        }
        return (.set(
            LocationAlarm(
                place: place, latitude: lat, longitude: lon, proximity: trigger ?? current?.proximity ?? .arrive,
                radius: radiusValue ?? current?.radius ?? LocationAlarm.defaultRadius)), found)
    }

    /// What `repeat`, `interval` and `repeat_until` ask for; `nil` when none of them is given.
    private enum RepeatRequest { case set(Recurrence), clear }

    private func repeatRequest(_ args: Args) throws -> RepeatRequest? {
        let interval = try args.int("interval")
        let untilText = try args.string("repeat_until").flatMap {
            $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0
        }
        guard let text = try args.string("repeat")?.trimmingCharacters(in: .whitespaces).lowercased() else {
            if interval != nil || untilText != nil {
                throw ToolError("`interval` and `repeat_until` need `repeat` (daily, weekly, monthly or yearly)")
            }
            return nil
        }
        if text.isEmpty || text == "none" {
            if interval != nil || untilText != nil {
                throw ToolError("`repeat` is empty, so `interval` and `repeat_until` have nothing to apply to")
            }
            return .clear
        }
        guard let frequency = Frequency(rawValue: text) else {
            throw ToolError(
                "`repeat` must be one of: \(Frequency.allCases.map(\.rawValue).joined(separator: ", ")), or an empty string to stop repeating")
        }
        let every = interval ?? 1
        guard (1...999).contains(every) else { throw ToolError("`interval` must be a whole number from 1 to 999") }
        var until: Date?
        if let untilText {
            let parsed = try parseDate(untilText)
            // A day is inclusive: up to its last second.
            until = parsed.isDay ? dates.startOfDay(1, after: parsed.date).addingTimeInterval(-1) : parsed.date
        }
        return .set(Recurrence(frequency: frequency, interval: every, until: until))
    }

    /// A rule needs a due date to count from, and its end must not come before that.
    private func checkRepeat(_ rule: Recurrence, due: DueDate?) throws {
        guard let due else {
            throw ToolError("A repeating reminder needs a due date (`due`): the first time it comes back")
        }
        if let until = rule.until, until < due.date {
            throw ToolError("`repeat_until` is before the due date")
        }
    }

    /// The repeat of an event: its end must not come before the start.
    private func eventRepeat(_ args: Args, start: Date) throws -> RepeatRequest? {
        let request = try repeatRequest(args)
        if case .set(let rule) = request, let until = rule.until, until < start {
            throw ToolError("`repeat_until` is before the start")
        }
        return request
    }

    private func parseDue(_ text: String) throws -> DueDate {
        guard let parsed = dates.parse(text) else { throw ToolError(dates.problem(text)) }
        return DueDate(date: parsed.date, hasTime: !parsed.isDay)
    }

    func reminderValue(_ r: Reminder, _ granted: Granted, shortNotes: Bool = false) -> Value {
        var o: [String: Value] = [
            "id": .string(r.id), "title": .string(r.title), "list": .string(granted.item(id: r.listID)?.name ?? ""),
            "completed": .bool(r.completed),
        ]
        if let due = r.due {
            o["due"] = .string(due.hasTime ? dates.formatTime(due.date) : dates.formatDay(due.date))
            o["due_weekday"] = .string(dates.weekday(due.date))
        }
        if let notes = r.notes, !notes.isEmpty { o["notes"] = .string(Self.notes(notes, short: shortNotes)) }
        if r.priority != .none { o["priority"] = .string(r.priority.rawValue) }
        if r.recurring { o["recurring"] = .bool(true) }
        if let rule = r.recurrence { o.merge(repeatValue(rule)) { _, b in b } }
        if let location = r.location { o["location"] = locationValue(location) }
        return .object(o)
    }

    /// A location alarm as a result shows it.
    func locationValue(_ a: LocationAlarm) -> Value {
        var o: [String: Value] = [
            "name": .string(a.place.name),
            "latitude": .double((a.latitude * 1e6).rounded() / 1e6), "longitude": .double((a.longitude * 1e6).rounded() / 1e6),
            "trigger": .string(a.proximity.rawValue), "radius": .int(Int(a.radius.rounded())),
        ]
        if let address = a.place.address, address != a.place.name { o["address"] = .string(address) }
        return .object(o)
    }

    /// The fields a result shows for a repeat rule.
    func repeatValue(_ rule: Recurrence) -> [String: Value] {
        var o: [String: Value] = ["repeat": .string(rule.frequency.rawValue), "interval": .int(rule.interval)]
        if let until = rule.until { o["repeat_until"] = .string(dates.formatDay(until)) }
        if let count = rule.count { o["repeat_count"] = .int(count) }
        return o
    }

    /// Notes as a result shows them: when `short`, at most `shortNotesLength` characters.
    static func notes(_ notes: String, short: Bool) -> String {
        guard short, notes.count > shortNotesLength else { return notes }
        return String(notes.prefix(shortNotesLength)) + "…"
    }

    // MARK: Calendar

    private func calendarList(_ user: UserScope) async throws -> Value {
        let granted = try await calendars(user)
        // Writable only when this person may change it *and* Apple Calendar allows changes.
        let list = entries(granted) { ["writable": .bool($0.writable && $0.info.writable)] }
        return .object([
            "calendars": .array(list),
            "default": (try? defaultCalendar(user, granted)).map { .string($0.name) } ?? .null,
        ])
    }

    private func calendarEvents(_ args: Args, _ user: UserScope) async throws -> Value {
        let from: Date
        if let text = try args.string("from") {
            from = try parseDate(text).date
        } else {
            from = dates.startOfDay(now())
        }
        let to: Date
        if let text = try args.string("to") {
            let parsed = try parseDate(text)
            // A day means "up to and including that day".
            to = parsed.isDay ? dates.startOfDay(1, after: parsed.date) : parsed.date
        } else {
            to = dates.startOfDay(8, after: from)
        }
        guard to > from else { throw ToolError("`to` must be after `from`") }
        guard to.timeIntervalSince(from) <= Double(Self.maxRangeDays + 1) * 86_400 else {
            throw ToolError("At most \(Self.maxRangeDays) days at once")
        }

        let granted = try await calendars(user)
        let calendars: [String]
        var result: [String: Value] = [:]
        if let name = try args.string("calendar") {
            guard let item = granted.named(name) else { throw unusable(name, granted, list: false) }
            calendars = [item.info.id]
        } else {
            // A configured calendar the Mac does not have would otherwise read as an empty one.
            calendars = granted.items.map(\.info.id)
            if !granted.missing.isEmpty { result["missing"] = .array(granted.missing.map(Value.string)) }
            if !granted.ambiguous.isEmpty { result["ambiguous"] = .array(granted.ambiguous.map(Value.string)) }
        }
        let events = try await store.events(calendars: calendars, from: from, to: to, timeZone: dates.timeZone)
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        result["from"] = .string(dates.formatTime(from))
        result["to"] = .string(dates.formatTime(to))
        result["count"] = .int(events.count)
        return .object(Self.fit(events, as: "events", in: result, { eventValue($0, granted, shortNotes: $1) }) {
            event, o in o["next_from"] = .string(dates.formatTime(event.start))
        })
    }

    private func calendarAdd(_ args: Args, _ user: UserScope) async throws -> Value {
        let title = try args.requiredString("title")
        let granted = try await calendars(user)
        let calendar: Granted.Item
        if let name = try args.string("calendar") {
            calendar = try requireWritable(name, granted)
        } else {
            calendar = try defaultCalendar(user, granted)
        }
        let start = try parseDate(try args.requiredString("start"))
        let allDay = start.isDay
        var end: Date
        if let text = try args.string("end") {
            let parsed = try parseDate(text)
            end = allDay ? dates.startOfDay(1, after: parsed.date) : parsed.date
        } else {
            end = allDay ? dates.startOfDay(1, after: start.date) : start.date.addingTimeInterval(3600)
        }
        guard end > start.date else { throw ToolError("The end must be after the start") }
        let location = try args.string("location")
        var new = NewEvent(
            title: title, calendarID: calendar.info.id, start: start.date, end: end, allDay: allDay,
            location: location, notes: try args.string("notes"))
        var plan: TravelPlan?
        if case .set(let rule) = try eventRepeat(args, start: start.date) { new.recurrence = rule }
        if let request = try TravelRequest(args) {
            plan = try await planTravel(request, start: start.date, allDay: allDay, location: location, excluding: nil, granted)
            new.travel = plan?.travel
        }
        let added = try await naming(granted, list: false) { try await store.addEvent(new, timeZone: dates.timeZone) }
        var result: [String: Value] = ["added": eventValue(added, granted)]
        if let plan { result["travel"] = plan.report(added) }
        return .object(result)
    }

    private func calendarUpdate(_ args: Args, _ user: UserScope) async throws -> Value {
        let id = try args.requiredString("id")
        let granted = try await calendars(user)
        let current = try await ownedEvent(id, granted)
        var change = EventChange()
        change.title = try args.title()
        if let name = try args.string("calendar") {
            let calendar = try requireWritable(name, granted)
            if calendar.info.id != current.calendarID { change.calendarID = calendar.info.id }
        }
        let newStart = try args.string("start").map(parseDate)
        let newEnd = try args.string("end").map(parseDate)
        if let newStart {
            change.start = newStart.date
            change.allDay = newStart.isDay
        }
        if let newEnd {
            let allDay = change.allDay ?? current.allDay
            change.end = allDay ? dates.startOfDay(1, after: newEnd.date) : newEnd.date
        } else if let start = change.start, let allDay = change.allDay {
            switch (current.allDay, allDay) {
            case (true, true):
                // Whole days, counted with the calendar: seconds would make a one-day event two
                // days when it moves onto or off a day with a daylight-saving change.
                change.end = dates.startOfDay(max(1, dates.days(from: current.start, to: current.end)), after: start)
            case (false, true): change.end = dates.startOfDay(1, after: start)
            // As calendar_add_event: one hour, not the 24 hours an all-day event lasts.
            case (true, false): change.end = start.addingTimeInterval(3600)
            case (false, false): change.end = start.addingTimeInterval(current.end.timeIntervalSince(current.start))
            }
        }
        let start = change.start ?? current.start
        let end = change.end ?? current.end
        guard end > start else { throw ToolError("The end must be after the start") }
        change.location = try args.string("location")
        change.notes = try args.string("notes")
        switch try eventRepeat(args, start: start) {
        case .set(let rule): change.recurrence = rule
        case .clear: change.clearRecurrence = true
        case nil: break
        }
        var plan: TravelPlan?
        if let request = try TravelRequest(args) {
            let planned = try await planTravel(
                request, start: start, allDay: change.allDay ?? current.allDay,
                location: change.location ?? current.location, excluding: current.id, current: current.travel, granted)
            change.travel = planned.travel
            change.clearTravel = planned.clear
            plan = planned
        } else if change.allDay == true && !current.allDay && current.travel != nil {
            // An all-day event has no travel time: it goes with the times.
            change.clearTravel = true
        }
        if change == EventChange() && plan == nil {
            throw ToolError("Nothing to change: give at least one field besides id")
        }
        // Travel time that could not be worked out, and nothing else: nothing to save.
        let updated =
            change == EventChange()
            ? current
            : try await naming(granted, list: false) { try await store.updateEvent(id: id, change, timeZone: dates.timeZone) }
        var result: [String: Value] = ["updated": eventValue(updated, granted)]
        if let plan { result["travel"] = plan.report(updated) }
        return .object(result)
    }

    private func calendarDelete(_ args: Args, _ user: UserScope) async throws -> Value {
        let id = try args.requiredString("id")
        let granted = try await calendars(user)
        let current = try await ownedEvent(id, granted)
        try beforeSaving()
        try await store.deleteEvent(id: id)
        return .object(["deleted": eventValue(current, granted)])
    }

    /// An event this person may change: it must be in one of their writable calendars.
    private func ownedEvent(_ id: String, _ granted: Granted) async throws -> Event {
        guard let event = try await store.event(id: id, timeZone: dates.timeZone), let calendar = granted.item(id: event.calendarID) else {
            throw ToolError("No event with id \(id) in this person's calendars")
        }
        try requireWritable(calendar)
        return event
    }

    private func requireWritable(_ name: String, _ granted: Granted) throws -> Granted.Item {
        guard let item = granted.named(name) else { throw unusable(name, granted, list: false) }
        try requireWritable(item)
        return item
    }

    private func requireWritable(_ item: Granted.Item) throws {
        if !item.writable { throw ToolError("\"\(item.name)\" is read-only for this person") }
        if !item.info.writable { throw ToolError("\(StoreError.readOnly(item.name))") }
    }

    /// Where new events go: the first of this person's calendars, as the first reminder list is
    /// for reminders. A calendar that Apple Calendar does not let us change is passed over for the
    /// next; an entry this Mac does not have, or a name more than one calendar has, is an error
    /// that names it, rather than another calendar the person did not choose.
    private func defaultCalendar(_ user: UserScope, _ granted: Granted) throws -> Granted.Item {
        for ref in user.calendars {
            guard let item = granted.item(ref) else { throw unusable(ref.description, granted, list: false) }
            if item.writable && item.info.writable { return item }
        }
        throw ToolError("This person has no calendars they may change")
    }

    /// Stops a change whose caller has given up, before it goes to the store. The store checks
    /// again when it is about to save: the call can wait there for its turn.
    private func beforeSaving() throws {
        if cancelled() { throw StoreError.cancelled }
    }

    /// Saves through the store, unless the caller has given up. When the list or calendar it was
    /// given went away in the meantime, says so with the name the person knows rather than its
    /// identifier.
    private func naming<T>(_ granted: Granted, list: Bool, _ work: () async throws -> T) async throws -> T {
        try beforeSaving()
        do {
            return try await work()
        } catch let error as StoreError {
            switch error {
            case .listGone(let id), .calendarGone(let id):
                let name = granted.item(id: id)?.name ?? id
                throw ToolError("The \(list ? "reminder list" : "calendar") \"\(name)\" is no longer on this Mac")
            default: throw error
            }
        }
    }

    /// A name in the configuration that this Mac does not have (now).
    static func notOnThisMac(_ error: StoreError) -> ToolError {
        ToolError("\(error) on this Mac: it was renamed or removed, or its account has not loaded yet")
    }

    private func parseDate(_ text: String) throws -> Dates.Parsed {
        guard let parsed = dates.parse(text) else { throw ToolError(dates.problem(text)) }
        return parsed
    }

    func eventValue(_ e: Event, _ granted: Granted, shortNotes: Bool = false) -> Value {
        let calendar = granted.item(id: e.calendarID)
        var o: [String: Value] = [
            "id": .string(e.id), "title": .string(e.title), "calendar": .string(calendar?.name ?? ""),
            "all_day": .bool(e.allDay), "weekday": .string(dates.weekday(e.start)),
        ]
        if e.allDay {
            o["start"] = .string(dates.formatDay(e.start))
            // EventKit ends an all-day event at the start of the next day; show the last day.
            o["end"] = .string(dates.formatDay(e.end.addingTimeInterval(-1)))
        } else {
            o["start"] = .string(dates.formatTime(e.start))
            o["end"] = .string(dates.formatTime(e.end))
        }
        if let location = e.location, !location.isEmpty { o["location"] = .string(location) }
        if let notes = e.notes, !notes.isEmpty { o["notes"] = .string(Self.notes(notes, short: shortNotes)) }
        if e.recurring { o["recurring"] = .bool(true) }
        if let rule = e.recurrence { o.merge(repeatValue(rule)) { _, b in b } }
        if e.cancelled { o["cancelled"] = .bool(true) }
        if e.declined { o["declined"] = .bool(true) }
        if let travel = e.travel {
            o["travel_minutes"] = .int(travel.minutes)
            if let from = travel.from { o["travel_from"] = .string(from.name) }
            if let mode = travel.mode { o["travel_mode"] = .string(mode.rawValue) }
        }
        if calendar?.writable != true { o["read_only"] = .bool(true) }
        return .object(o)
    }
}

public struct ToolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Typed access to tool arguments, with errors the model can act on.
struct Args {
    let values: [String: Value]
    init(_ values: [String: Value]) { self.values = values }

    func string(_ key: String) throws -> String? {
        guard let v = values[key], v != .null else { return nil }
        guard let s = v.stringValue else { throw ToolError("`\(key)` must be a string") }
        return s
    }

    func requiredString(_ key: String) throws -> String {
        guard let s = try string(key), !s.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ToolError("`\(key)` is required")
        }
        return s
    }

    /// A new title on update: absent is fine, but an empty one would blank the item.
    func title() throws -> String? {
        guard let s = try string("title") else { return nil }
        guard !s.trimmingCharacters(in: .whitespaces).isEmpty else { throw ToolError("`title` cannot be empty") }
        return s
    }

    func bool(_ key: String) throws -> Bool? {
        guard let v = values[key], v != .null else { return nil }
        if let b = v.boolValue { return b }
        if let s = v.stringValue?.lowercased(), ["true", "false"].contains(s) { return s == "true" }
        throw ToolError("`\(key)` must be true or false")
    }

    /// A whole number, also when the client sends it as `2.0` or `"2"`.
    func int(_ key: String) throws -> Int? {
        guard let v = values[key], v != .null else { return nil }
        if let i = v.intValue { return i }
        if let d = v.doubleValue, d.rounded() == d, abs(d) < 1e9 { return Int(d) }
        if let s = v.stringValue, let i = Int(s.trimmingCharacters(in: .whitespaces)) { return i }
        throw ToolError("`\(key)` must be a whole number")
    }

    /// A number, also when the client sends it as a string.
    func double(_ key: String) throws -> Double? {
        guard let v = values[key], v != .null else { return nil }
        if let d = v.doubleValue, d.isFinite { return d }
        if let i = v.intValue { return Double(i) }
        if let s = v.stringValue, let d = Double(s.trimmingCharacters(in: .whitespaces)), d.isFinite { return d }
        throw ToolError("`\(key)` must be a number")
    }

    func priority(_ key: String) throws -> Priority? {
        guard let s = try string(key) else { return nil }
        guard let p = Priority(rawValue: s.lowercased()) else {
            throw ToolError("`\(key)` must be one of: \(Priority.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return p
    }
}
