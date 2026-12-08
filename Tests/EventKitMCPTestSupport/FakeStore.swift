import EventKitMCPCore
import Foundation

/// In-memory stand-in for EventKit. Like the real store, it checks `StoreCall` right before it
/// changes anything.
public actor FakeStore: AgendaStore {
    public var lists: [CalendarInfo]
    public var calendarInfos: [CalendarInfo]
    public var reminderItems: [Reminder] = []
    public var eventItems: [Event] = []
    /// Lists and calendars that go away between the tool's lookup and the save, by identifier.
    public var gone: Set<String> = []
    /// The time zone each call that reads or writes dates was given, in order.
    public var zones: [String] = []
    /// How long `reminderLists()` takes, to keep a request busy.
    public private(set) var delay = Duration.zero
    /// Calendars that do not keep travel time, as birthdays and subscriptions in Apple Calendar.
    public var noTravel: Set<String> = []
    /// Routes Apple Maps knows, by "from|to|mode"; any other route throws.
    public var routes: [String: Route] = [:]
    /// The routes asked for, as "from|to|mode|arrival (Unix seconds)".
    public var routeCalls: [String] = []
    /// Places Apple Maps knows, by the query; any other query throws.
    public var places: [String: Place] = [:]
    /// The places asked for, in order.
    public var placeCalls: [String] = []
    /// Ids of events changed with "this and future events", as the real store saves a repeat change.
    public var futureChanges: [String] = []
    private var next = 1

    /// Lists and calendars in iCloud whose identifier is their title. `readOnly` are calendars
    /// Apple Calendar does not let us change (subscriptions, birthdays).
    public init(lists: [String], calendars: [String], readOnly: Set<String> = []) {
        self.lists = lists.map { CalendarInfo(id: $0, title: $0, account: "iCloud") }
        self.calendarInfos = calendars.map {
            CalendarInfo(id: $0, title: $0, account: "iCloud", writable: !readOnly.contains($0))
        }
    }

    public init(lists: [CalendarInfo], calendars: [CalendarInfo]) {
        self.lists = lists
        self.calendarInfos = calendars
    }

    private func newID(_ prefix: String) -> String {
        defer { next += 1 }
        return "\(prefix)\(next)"
    }

    public func seed(_ reminder: Reminder) { reminderItems.append(reminder) }
    public func seed(_ event: Event) { eventItems.append(event) }
    public func remove(_ id: String) { gone.insert(id) }
    public func hold(for delay: Duration) { self.delay = delay }
    public func withoutTravel(_ calendar: String) { noTravel.insert(calendar) }

    /// A route of `minutes` and `meters`; the places are named as asked.
    public func knowRoute(_ from: String, _ to: String, _ mode: TravelMode = .car, minutes: Double, meters: Double = 10_000) {
        routes["\(from)|\(to)|\(mode.rawValue)"] = Route(
            from: Place(name: from, address: "\(from) (address)", latitude: 52, longitude: 5),
            to: Place(name: to), seconds: minutes * 60, meters: meters)
    }

    public func route(from: String, to: String, mode: TravelMode, arrival: Date) async throws -> Route {
        routeCalls.append("\(from)|\(to)|\(mode.rawValue)|\(Int(arrival.timeIntervalSince1970))")
        guard let route = routes["\(from)|\(to)|\(mode.rawValue)"] else {
            throw StoreError.failed("Apple Maps does not know \"\(from)\"")
        }
        return route
    }

    /// A place Apple Maps finds for `query`.
    public func knowPlace(_ query: String, name: String, address: String? = nil, latitude: Double, longitude: Double) {
        places[query] = Place(name: name, address: address, latitude: latitude, longitude: longitude)
    }

    public func findPlace(_ query: String) async throws -> Place {
        placeCalls.append(query)
        guard let place = places[query] else { throw StoreError.failed("Apple Maps does not know \"\(query)\"") }
        return place
    }

    public func reminderLists() async throws -> [CalendarInfo] {
        if delay > .zero { try await Task.sleep(for: delay) }
        return lists
    }

    public func reminders(lists: [String], includeCompleted: Bool, timeZone: TimeZone) async throws -> [Reminder] {
        zones.append(timeZone.identifier)
        return reminderItems.filter { lists.contains($0.listID) && (includeCompleted || !$0.completed) }
    }

    public func reminder(id: String, timeZone: TimeZone) async throws -> Reminder? {
        zones.append(timeZone.identifier)
        return reminderItems.first { $0.id == id }
    }

    public func addReminder(_ new: NewReminder, timeZone: TimeZone) async throws -> Reminder {
        zones.append(timeZone.identifier)
        guard !gone.contains(new.listID) else { throw StoreError.listGone(new.listID) }
        guard lists.contains(where: { $0.id == new.listID }) else { throw StoreError.noSuchList(new.listID) }
        if new.recurrence != nil && new.due == nil { throw StoreError.failed("A repeating reminder needs a due date") }
        try StoreCall.checkNotCancelled()
        let r = Reminder(
            id: newID("r"), title: new.title, listID: new.listID, due: new.due, notes: new.notes, priority: new.priority,
            recurrence: new.recurrence, location: new.location)
        reminderItems.append(r)
        return r
    }

    public func updateReminder(id: String, _ change: ReminderChange, timeZone: TimeZone) async throws -> Reminder {
        zones.append(timeZone.identifier)
        guard let i = reminderItems.firstIndex(where: { $0.id == id }) else { throw StoreError.notFound(id) }
        var r = reminderItems[i]
        if let v = change.title { r.title = v }
        if let v = change.listID { r.listID = v }
        if change.clearDue { r.due = nil } else if let v = change.due { r.due = v }
        if let v = change.notes { r.notes = v }
        if let v = change.priority { r.priority = v }
        if let v = change.completed { r.completed = v }
        if change.clearRecurrence {
            r.recurrence = nil
            r.recurring = false
        } else if let v = change.recurrence {
            r.recurrence = v
            r.recurring = true
        }
        if change.clearLocation { r.location = nil } else if let v = change.location { r.location = v }
        // EventKit refuses to save a repeating reminder without a due date.
        if r.recurring && r.due == nil { throw StoreError.failed("A repeating reminder needs a due date") }
        try StoreCall.checkNotCancelled()
        reminderItems[i] = r
        return r
    }

    public func deleteReminder(id: String) async throws {
        try StoreCall.checkNotCancelled()
        reminderItems.removeAll { $0.id == id }
    }

    public func calendars() async throws -> [CalendarInfo] { calendarInfos }

    public func events(calendars: [String], from: Date, to: Date, timeZone: TimeZone) async throws -> [Event] {
        zones.append(timeZone.identifier)
        return eventItems.filter { calendars.contains($0.calendarID) && $0.start < to && $0.end > from }
    }

    public func event(id: String, timeZone: TimeZone) async throws -> Event? {
        zones.append(timeZone.identifier)
        return eventItems.first { $0.id == id }
    }

    public func addEvent(_ new: NewEvent, timeZone: TimeZone) async throws -> Event {
        zones.append(timeZone.identifier)
        guard !gone.contains(new.calendarID) else { throw StoreError.calendarGone(new.calendarID) }
        try StoreCall.checkNotCancelled()
        let e = Event(
            id: newID("e"), title: new.title, calendarID: new.calendarID, start: new.start, end: new.end,
            allDay: new.allDay, location: new.location, notes: new.notes,
            travel: noTravel.contains(new.calendarID) ? nil : new.travel, recurrence: new.recurrence)
        eventItems.append(e)
        return e
    }

    public func updateEvent(id: String, _ change: EventChange, timeZone: TimeZone) async throws -> Event {
        zones.append(timeZone.identifier)
        guard let i = eventItems.firstIndex(where: { $0.id == id }) else { throw StoreError.notFound(id) }
        var e = eventItems[i]
        if let v = change.title { e.title = v }
        if let v = change.calendarID { e.calendarID = v }
        if let v = change.start { e.start = v }
        if let v = change.end { e.end = v }
        if let v = change.allDay { e.allDay = v }
        if let v = change.location { e.location = v }
        if let v = change.notes { e.notes = v }
        if !noTravel.contains(e.calendarID) {
            if change.clearTravel { e.travel = nil } else if let v = change.travel { e.travel = v }
        }
        if change.clearRecurrence {
            e.recurrence = nil
            e.recurring = false
        } else if let v = change.recurrence {
            e.recurrence = v
            e.recurring = true
        }
        if change.appliesToFuture { futureChanges.append(id) }
        try StoreCall.checkNotCancelled()
        eventItems[i] = e
        return e
    }

    public func deleteEvent(id: String) async throws {
        try StoreCall.checkNotCancelled()
        eventItems.removeAll { $0.id == id }
    }
}
