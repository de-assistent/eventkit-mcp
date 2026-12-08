import Foundation

/// A due date on a reminder: a day, or a day with a time.
public struct DueDate: Sendable, Equatable {
    public var date: Date
    public var hasTime: Bool

    public init(date: Date, hasTime: Bool) {
        self.date = date
        self.hasTime = hasTime
    }
}

public enum Priority: String, Sendable, CaseIterable {
    case none, low, medium, high
}

/// How often a repeating reminder comes back.
public enum Frequency: String, Sendable, CaseIterable {
    case daily, weekly, monthly, yearly
}

/// A simple repeat rule: every `interval` days, weeks, months or years, until `until` if given.
public struct Recurrence: Sendable, Equatable {
    public var frequency: Frequency
    public var interval: Int
    /// The last moment an occurrence may fall on (the end of the last day), or `nil` for no end.
    public var until: Date?
    /// The rule ends after this many occurrences. Only read: the tools end a rule by date.
    public var count: Int?

    public init(frequency: Frequency, interval: Int = 1, until: Date? = nil, count: Int? = nil) {
        self.frequency = frequency
        self.interval = interval
        self.until = until
        self.count = count
    }
}

/// When a location reminder goes off: on arriving at the place, or on leaving it.
public enum Proximity: String, Sendable, CaseIterable {
    case arrive, leave
}

/// A location alarm on a reminder, as "When I Arrive" / "When I Leave" in the Reminders app: a
/// place with coordinates and a radius around it in meters.
public struct LocationAlarm: Sendable, Equatable {
    public var place: Place
    public var latitude: Double
    public var longitude: Double
    public var proximity: Proximity
    public var radius: Double

    /// Radius when none is given, in meters (about what the Reminders app uses).
    public static let defaultRadius: Double = 100
    /// Smallest and largest radius the tools accept, in meters.
    public static let radiusRange: ClosedRange<Double> = 50...10_000

    public init(place: Place, latitude: Double, longitude: Double, proximity: Proximity, radius: Double = LocationAlarm.defaultRadius) {
        self.place = place
        self.latitude = latitude
        self.longitude = longitude
        self.proximity = proximity
        self.radius = radius
    }
}

public struct Reminder: Sendable, Equatable {
    public var id: String
    public var title: String
    /// The identifier of its list (`CalendarInfo.id`).
    public var listID: String
    public var due: DueDate?
    public var notes: String?
    public var priority: Priority
    public var completed: Bool
    /// A repeating reminder is one item in EventKit: its due date and its deletion apply to the
    /// whole series.
    public var recurring: Bool
    /// The repeat rule, when EventKit has one this can describe (`recurring` is true then).
    public var recurrence: Recurrence?
    /// Its location alarm, when it has one.
    public var location: LocationAlarm?

    public init(
        id: String, title: String, listID: String, due: DueDate? = nil, notes: String? = nil,
        priority: Priority = .none, completed: Bool = false, recurring: Bool = false,
        recurrence: Recurrence? = nil, location: LocationAlarm? = nil
    ) {
        self.id = id
        self.title = title
        self.listID = listID
        self.due = due
        self.notes = notes
        self.priority = priority
        self.completed = completed
        self.recurring = recurring || recurrence != nil
        self.recurrence = recurrence
        self.location = location
    }
}

public struct NewReminder: Sendable, Equatable {
    public var title: String
    /// The identifier of the list.
    public var listID: String
    public var due: DueDate?
    public var notes: String?
    public var priority: Priority
    /// Makes it repeat. EventKit needs a due date for that.
    public var recurrence: Recurrence?
    /// Reminds on arriving at or leaving a place.
    public var location: LocationAlarm?

    public init(
        title: String, listID: String, due: DueDate?, notes: String?, priority: Priority,
        recurrence: Recurrence? = nil, location: LocationAlarm? = nil
    ) {
        self.title = title
        self.listID = listID
        self.due = due
        self.notes = notes
        self.priority = priority
        self.recurrence = recurrence
        self.location = location
    }
}

/// Fields to change on a reminder. `nil` leaves a field as it is.
public struct ReminderChange: Sendable, Equatable {
    public var title: String?
    /// Move it to the list with this identifier.
    public var listID: String?
    public var due: DueDate?
    public var clearDue = false
    public var notes: String?
    public var priority: Priority?
    public var completed: Bool?
    /// Replace the repeat rule with this one.
    public var recurrence: Recurrence?
    /// Stop it repeating.
    public var clearRecurrence = false
    /// Replace its location alarm with this one.
    public var location: LocationAlarm?
    /// Remove its location alarm.
    public var clearLocation = false

    public init() {}
}

public struct Event: Sendable, Equatable {
    /// Identifies one occurrence: a repeating event has a different id per occurrence.
    public var id: String
    public var title: String
    /// The identifier of its calendar (`CalendarInfo.id`).
    public var calendarID: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var location: String?
    public var notes: String?
    public var recurring: Bool
    /// The organizer cancelled it: it is not taking place.
    public var cancelled: Bool
    /// An invitation this person declined.
    public var declined: Bool
    /// The travel time Apple Calendar blocks before it, if any.
    public var travel: Travel?
    /// The repeat rule of its series, when EventKit has one this can describe.
    public var recurrence: Recurrence?

    public init(
        id: String, title: String, calendarID: String, start: Date, end: Date, allDay: Bool = false,
        location: String? = nil, notes: String? = nil, recurring: Bool = false, cancelled: Bool = false,
        declined: Bool = false, travel: Travel? = nil, recurrence: Recurrence? = nil
    ) {
        self.id = id
        self.title = title
        self.calendarID = calendarID
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
        self.notes = notes
        self.recurring = recurring || recurrence != nil
        self.recurrence = recurrence
        self.cancelled = cancelled
        self.declined = declined
        self.travel = travel
    }
}

public struct NewEvent: Sendable, Equatable {
    public var title: String
    /// The identifier of the calendar.
    public var calendarID: String
    public var start: Date
    public var end: Date
    public var allDay: Bool
    public var location: String?
    public var notes: String?
    /// Travel time to set. The store leaves it out where Apple Calendar does not allow it.
    public var travel: Travel?
    /// Makes it repeat from its start.
    public var recurrence: Recurrence?

    public init(
        title: String, calendarID: String, start: Date, end: Date, allDay: Bool, location: String?,
        notes: String?, travel: Travel? = nil, recurrence: Recurrence? = nil
    ) {
        self.title = title
        self.calendarID = calendarID
        self.start = start
        self.end = end
        self.allDay = allDay
        self.location = location
        self.notes = notes
        self.travel = travel
        self.recurrence = recurrence
    }
}

/// Fields to change on one occurrence of an event (with a repeat change: on it and the ones after
/// it, see `appliesToFuture`). `nil` leaves a field as it is.
public struct EventChange: Sendable, Equatable {
    public var title: String?
    /// Move it to the calendar with this identifier.
    public var calendarID: String?
    public var start: Date?
    public var end: Date?
    public var allDay: Bool?
    public var location: String?
    public var notes: String?
    /// New travel time. The store leaves it out where Apple Calendar does not allow it.
    public var travel: Travel?
    /// Remove the travel time and its start location.
    public var clearTravel = false
    /// Give the series this repeat rule from this occurrence on. With it (or `clearRecurrence`)
    /// every change in this one applies to this occurrence and the ones after it, as "this and
    /// future events" in Apple Calendar; earlier ones keep what they had.
    public var recurrence: Recurrence?
    /// Stop repeating after this occurrence: it becomes the last, and stands on its own when it
    /// was the first.
    public var clearRecurrence = false

    /// Whether the change applies to this occurrence and the ones after it.
    public var appliesToFuture: Bool { recurrence != nil || clearRecurrence }

    public init() {}
}

/// How someone gets to an event, as Apple Calendar names it on the travel start location.
public enum TravelMode: String, Sendable, CaseIterable {
    case car, transit, walking, bicycle
}

/// A place a route was looked up for, or only a name for the start of the travel time.
public struct Place: Sendable, Equatable {
    public var name: String
    public var address: String?
    public var latitude: Double?
    public var longitude: Double?

    public init(name: String, address: String? = nil, latitude: Double? = nil, longitude: Double? = nil) {
        self.name = name
        self.address = address
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// The travel time Apple Calendar shows before an event: a block of `minutes`, from `from`, by
/// `mode`. Apple Calendar keeps the mode on the start location, so a mode without one is lost.
public struct Travel: Sendable, Equatable {
    public var minutes: Int
    public var from: Place?
    public var mode: TravelMode?

    public init(minutes: Int, from: Place? = nil, mode: TravelMode? = nil) {
        self.minutes = minutes
        self.from = from
        self.mode = mode
    }
}

/// What Apple Maps says about getting from one place to another, arriving at a given time.
public struct Route: Sendable, Equatable {
    public var from: Place
    public var to: Place
    public var seconds: TimeInterval
    public var meters: Double

    public init(from: Place, to: Place, seconds: TimeInterval, meters: Double) {
        self.from = from
        self.to = to
        self.seconds = seconds
        self.meters = meters
    }
}

/// A calendar or reminder list as the Mac has it.
public struct CalendarInfo: Codable, Sendable, Hashable {
    /// EventKit's `calendarIdentifier`: what config.json stores. It stays when the calendar is
    /// renamed, and two calendars never share it.
    public var id: String
    /// The title in the Calendar or Reminders app. Not unique: see `names(_:)`.
    public var title: String
    /// The account it belongs to, e.g. "iCloud".
    public var account: String
    /// False for calendars that cannot be changed (subscriptions, birthdays, holidays).
    public var writable: Bool

    public init(id: String, title: String, account: String, writable: Bool = true) {
        self.id = id
        self.title = title
        self.account = account
        self.writable = writable
    }

    /// A name for each of `items` that none of the others has, by identifier: the title; "title
    /// (account)" when more than one has that title; and with the start of the identifier added
    /// when that is still not enough (two calendars with one title in one account).
    public static func names(_ items: [CalendarInfo]) -> [String: String] {
        var names: [String: String] = [:]
        for (title, sameTitle) in Dictionary(grouping: items, by: \.title) {
            if sameTitle.count == 1 {
                names[sameTitle[0].id] = title
                continue
            }
            for (account, same) in Dictionary(grouping: sameTitle, by: \.account) {
                if same.count == 1 {
                    names[same[0].id] = "\(title) (\(account))"
                    continue
                }
                let longest = same.map(\.id.count).max() ?? 0
                var length = min(4, longest)
                while length < longest && Set(same.map { $0.id.prefix(length) }).count < same.count { length += 1 }
                for item in same { names[item.id] = "\(title) (\(account), \(item.id.prefix(length)))" }
            }
        }
        // A title that itself looks like "title (account)" can still meet one made above.
        for (_, same) in Dictionary(grouping: items, by: { names[$0.id] ?? "" }) where same.count > 1 {
            for item in same { names[item.id] = "\(names[item.id] ?? item.title) [\(item.id)]" }
        }
        return names
    }
}

public enum StoreError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case noSuchList(String)
    case noSuchCalendar(String)
    case readOnly(String)
    /// The list or calendar with this identifier went away after the tool looked it up.
    case listGone(String)
    case calendarGone(String)
    case accessDenied(String)
    /// The caller gave up (it timed out or its connection closed) before the change was saved.
    case cancelled
    case failed(String)

    public var description: String {
        switch self {
        case .notFound(let id): "Not found: \(id)"
        case .noSuchList(let name): "No reminder list named \"\(name)\""
        case .noSuchCalendar(let name): "No calendar named \"\(name)\""
        case .readOnly(let name): "\"\(name)\" cannot be changed in Apple Calendar (a subscription, birthdays or holidays)"
        case .listGone(let id): "The reminder list \(id) is no longer on this Mac"
        case .calendarGone(let id): "The calendar \(id) is no longer on this Mac"
        case .accessDenied(let what): "No access to \(what) on this Mac (System Settings > Privacy & Security)"
        case .cancelled: "The request was cancelled before anything was changed"
        case .failed(let message): message
        }
    }
}

/// Whether the caller of the store calls running in this task has given up: its request timed
/// out or its connection closed. `Tools` sets it around each tool call. A store checks it on its
/// own executor, right before it saves or removes anything: a change can wait there behind a slow
/// call for longer than the caller waits for its answer, and must not be made after that. The MCP
/// library runs a request's handler in a task of its own, which the deadline does not cancel, so
/// `Task.isCancelled` does not tell.
public enum StoreCall {
    @TaskLocal public static var cancelled: @Sendable () -> Bool = { false }

    /// Throws `StoreError.cancelled` when the caller has given up.
    public static func checkNotCancelled() throws {
        if cancelled() { throw StoreError.cancelled }
    }
}

/// Calendar and Reminders, as the tools need them. The real one is EventKit; the tests use a
/// fake. Lists and calendars are given by their identifier (`CalendarInfo.id`), and reminders
/// and events carry the identifier of theirs. Access per person is checked in `Tools`, not here.
///
/// `timeZone` is the time zone of the request: the one the tools read and write dates in. Each
/// request reads config.json once, and every call it makes passes that zone, so a change to
/// `timeZone` in the file never splits one request over two zones.
public protocol AgendaStore: Sendable {
    func reminderLists() async throws -> [CalendarInfo]
    /// The reminders in the lists with these identifiers.
    func reminders(lists: [String], includeCompleted: Bool, timeZone: TimeZone) async throws -> [Reminder]
    func reminder(id: String, timeZone: TimeZone) async throws -> Reminder?
    func addReminder(_ reminder: NewReminder, timeZone: TimeZone) async throws -> Reminder
    func updateReminder(id: String, _ change: ReminderChange, timeZone: TimeZone) async throws -> Reminder
    func deleteReminder(id: String) async throws

    func calendars() async throws -> [CalendarInfo]
    /// The events in the calendars with these identifiers.
    func events(calendars: [String], from: Date, to: Date, timeZone: TimeZone) async throws -> [Event]
    func event(id: String, timeZone: TimeZone) async throws -> Event?
    func addEvent(_ event: NewEvent, timeZone: TimeZone) async throws -> Event
    func updateEvent(id: String, _ change: EventChange, timeZone: TimeZone) async throws -> Event
    func deleteEvent(id: String) async throws

    /// How long it takes to get from `from` to `to` (addresses or place names) by `mode`,
    /// arriving at `arrival`. Throws `StoreError.failed` with a message for the person when a
    /// place is not found or there is no route.
    func route(from: String, to: String, mode: TravelMode, arrival: Date) async throws -> Route

    /// The place an address or place name stands for, with its coordinates (Apple Maps). Throws
    /// `StoreError.failed` with a message for the person when it is not found.
    func findPlace(_ query: String) async throws -> Place
}

/// A store that keeps track of the calls running on it, so `/health` can tell when one hangs:
/// the calls to EventKit take turns, so one that never returns blocks every later one.
final class WatchedStore: AgendaStore, @unchecked Sendable {
    /// A call that has run this long is no longer counted. EventKit does not promise that a
    /// reminder fetch ever answers, and such a fetch holds nothing up: the store goes on without
    /// it. Counted for good, it would keep `/health` at 503 until a restart.
    static let forgetAfter = Duration.seconds(60)

    private let inner: any AgendaStore
    private let forgetAfter: Duration
    private let lock = NSLock()
    private var running: [UUID: ContinuousClock.Instant] = [:]

    init(_ inner: any AgendaStore, forgetAfter: Duration = WatchedStore.forgetAfter) {
        self.inner = inner
        self.forgetAfter = forgetAfter
    }

    /// How long the oldest call still running has been running, among those younger than
    /// `forgetAfter`, or `nil` when there is none.
    var longestRunning: Duration? {
        let now = ContinuousClock.now
        let oldest = lock.withLock { running.values.filter { now - $0 < forgetAfter }.min() }
        return oldest.map { now - $0 }
    }

    private func watch<T>(_ work: () async throws -> T) async throws -> T {
        let id = UUID()
        lock.withLock { running[id] = .now }
        defer { lock.withLock { running[id] = nil } }
        return try await work()
    }

    func reminderLists() async throws -> [CalendarInfo] { try await watch { try await inner.reminderLists() } }

    func reminders(lists: [String], includeCompleted: Bool, timeZone: TimeZone) async throws -> [Reminder] {
        try await watch { try await inner.reminders(lists: lists, includeCompleted: includeCompleted, timeZone: timeZone) }
    }

    func reminder(id: String, timeZone: TimeZone) async throws -> Reminder? {
        try await watch { try await inner.reminder(id: id, timeZone: timeZone) }
    }

    func addReminder(_ reminder: NewReminder, timeZone: TimeZone) async throws -> Reminder {
        try await watch { try await inner.addReminder(reminder, timeZone: timeZone) }
    }

    func updateReminder(id: String, _ change: ReminderChange, timeZone: TimeZone) async throws -> Reminder {
        try await watch { try await inner.updateReminder(id: id, change, timeZone: timeZone) }
    }

    func deleteReminder(id: String) async throws { try await watch { try await inner.deleteReminder(id: id) } }

    func calendars() async throws -> [CalendarInfo] { try await watch { try await inner.calendars() } }

    func events(calendars: [String], from: Date, to: Date, timeZone: TimeZone) async throws -> [Event] {
        try await watch { try await inner.events(calendars: calendars, from: from, to: to, timeZone: timeZone) }
    }

    func event(id: String, timeZone: TimeZone) async throws -> Event? {
        try await watch { try await inner.event(id: id, timeZone: timeZone) }
    }

    func addEvent(_ event: NewEvent, timeZone: TimeZone) async throws -> Event {
        try await watch { try await inner.addEvent(event, timeZone: timeZone) }
    }

    func updateEvent(id: String, _ change: EventChange, timeZone: TimeZone) async throws -> Event {
        try await watch { try await inner.updateEvent(id: id, change, timeZone: timeZone) }
    }

    func deleteEvent(id: String) async throws { try await watch { try await inner.deleteEvent(id: id) } }

    func route(from: String, to: String, mode: TravelMode, arrival: Date) async throws -> Route {
        try await watch { try await inner.route(from: from, to: to, mode: mode, arrival: arrival) }
    }

    func findPlace(_ query: String) async throws -> Place { try await watch { try await inner.findPlace(query) } }
}
