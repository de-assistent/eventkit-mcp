import EventKitMCPCore
import CoreLocation
@preconcurrency import EventKit
import Foundation

/// Apple Calendar and Reminders through EventKit: whatever the Mac's own Calendar and
/// Reminders apps show, including iCloud and lists or calendars shared with this Apple ID.
/// Changes sync to other devices through iCloud.
///
/// Lists and calendars are given by their `calendarIdentifier`; names are for `Tools`. Every save
/// and remove first checks `StoreCall.checkNotCancelled()`: a change may have waited for its turn
/// on this actor after its caller gave up.
public actor EventKitStore: AgendaStore {
    private let store = EKEventStore()
    private var lastRefresh = Date.distantPast
    /// Reminder fetches that have not handed their result back yet; see `fresh()`.
    private var fetching = 0
    /// When the first of them started. EventKit does not promise that a fetch ever answers, and one
    /// that is lost must not hold resets off for good: after this long it no longer counts.
    private var fetchingSince = Date.distantPast
    private static let lostFetchAfter: TimeInterval = 30

    /// The time zone the tools read and write dates in comes with each call (`AgendaStore`):
    /// the store does not read the config.
    public init() {}

    /// The Mac's own time zone. EventKit keeps an all-day event without a time zone and reads
    /// and writes its dates in this one, whatever zone the tools use.
    private static var macTimeZone: TimeZone { NSTimeZone.default }

    /// The store keeps the calendars, lists and items it has read in memory. The server runs
    /// for days and does not reliably hear that something changed elsewhere (on an iPhone, in
    /// the Reminders app), so without this it keeps showing deleted lists and old items.
    /// Every request therefore starts from a clean store, and asks the accounts to sync
    /// (at most once a minute; the sync itself runs in the background).
    ///
    /// Not while a reminder fetch is running, though. That request waits outside the actor, so
    /// another one can get here before it is done, and a reset makes everything the store has
    /// handed out invalid: also the reminders that fetch is about to deliver. A request that
    /// skips the reset works with what the store has read since the last one, moments ago. The
    /// next request that finds no fetch running resets again.
    private func fresh() {
        let now = Date()
        if now.timeIntervalSince(lastRefresh) >= 60 {
            store.refreshSourcesIfNecessary()
            lastRefresh = now
        }
        if fetching == 0 || now.timeIntervalSince(fetchingSince) > Self.lostFetchAfter { store.reset() }
    }

    /// Asks the accounts to sync every few minutes, so the first request after a quiet
    /// period does not see what the Mac knew hours ago. Runs until the task is cancelled.
    public func keepSyncing(every interval: Duration = .seconds(300)) async {
        while !Task.isCancelled {
            store.refreshSourcesIfNecessary()
            lastRefresh = Date()
            try? await Task.sleep(for: interval)
        }
    }

    /// Asks for full access to Calendar and Reminders. The first time, macOS shows a dialog on
    /// the Mac; after that the answer is in System Settings > Privacy & Security.
    public func requestAccess() async throws -> (reminders: Bool, calendar: Bool) {
        let reminders = try await store.requestFullAccessToReminders()
        let calendar = try await store.requestFullAccessToEvents()
        return (reminders, calendar)
    }

    /// Checks access and starts the request from fresh data; every public call begins here.
    private func requireAccess(_ type: EKEntityType) throws {
        guard EKEventStore.authorizationStatus(for: type) == .fullAccess else {
            throw StoreError.accessDenied(type == .reminder ? "Reminders" : "Calendar")
        }
        fresh()
    }

    // MARK: Identifiers

    /// The calendar or list of this type with this identifier. Only among the calendars of the
    /// type: `calendar(withIdentifier:)` would also return a list for a calendar's identifier.
    private func find(_ id: String, _ type: EKEntityType) -> EKCalendar? {
        store.calendars(for: type).first { $0.calendarIdentifier == id }
    }

    private func infos(_ type: EKEntityType) -> [CalendarInfo] {
        store.calendars(for: type).map {
            CalendarInfo(
                id: $0.calendarIdentifier, title: $0.title, account: $0.source.title,
                writable: $0.allowsContentModifications)
        }
    }

    // MARK: Reminders

    public func reminderLists() async throws -> [CalendarInfo] {
        try requireAccess(.reminder)
        return infos(.reminder)
    }

    public func reminders(lists: [String], includeCompleted: Bool, timeZone tz: TimeZone) async throws -> [Reminder] {
        try requireAccess(.reminder)
        let calendars = store.calendars(for: .reminder).filter { lists.contains($0.calendarIdentifier) }
        if calendars.isEmpty { return [] }
        let predicate =
            includeCompleted
            ? store.predicateForReminders(in: calendars)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: calendars)
        // Counted until the result is back in the actor: EventKit calls the completion handler
        // outside the actor, and the reminders are still being read there. The `defer`
        // also runs when the fetch fails.
        if fetching == 0 { fetchingSince = Date() }
        fetching += 1
        defer { fetching -= 1 }
        return try await withCheckedThrowingContinuation { continuation in
            store.fetchReminders(matching: predicate) { found in
                guard let found else {
                    continuation.resume(throwing: StoreError.failed("Could not read reminders"))
                    return
                }
                continuation.resume(returning: found.map { Self.convert($0, timeZone: tz) })
            }
        }
    }

    public func reminder(id: String, timeZone zone: TimeZone) async throws -> Reminder? {
        try requireAccess(.reminder)
        return (store.calendarItem(withIdentifier: id) as? EKReminder).map { Self.convert($0, timeZone: zone) }
    }

    public func addReminder(_ new: NewReminder, timeZone zone: TimeZone) async throws -> Reminder {
        try requireAccess(.reminder)
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = try reminderList(new.listID)
        reminder.title = new.title
        reminder.notes = new.notes
        reminder.priority = Self.ekPriority(new.priority)
        setDue(reminder, new.due, in: zone)
        if let rule = new.recurrence { reminder.recurrenceRules = [Self.ekRule(rule)] }
        if let location = new.location { Self.setLocation(reminder, location) }
        try StoreCall.checkNotCancelled()
        try store.save(reminder, commit: true)
        return Self.convert(reminder, timeZone: zone)
    }

    public func updateReminder(id: String, _ change: ReminderChange, timeZone zone: TimeZone) async throws -> Reminder {
        try requireAccess(.reminder)
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw StoreError.notFound(id)
        }
        if let title = change.title { reminder.title = title }
        if let list = change.listID { reminder.calendar = try reminderList(list) }
        if change.clearDue {
            setDue(reminder, nil, in: zone)
        } else if let due = change.due {
            setDue(reminder, due, in: zone)
        }
        if let notes = change.notes { reminder.notes = notes }
        if let priority = change.priority { reminder.priority = Self.ekPriority(priority) }
        if let completed = change.completed { reminder.isCompleted = completed }
        if change.clearRecurrence {
            reminder.recurrenceRules = nil
        } else if let rule = change.recurrence {
            reminder.recurrenceRules = [Self.ekRule(rule)]
        }
        if change.clearLocation {
            Self.setLocation(reminder, nil)
        } else if let location = change.location {
            Self.setLocation(reminder, location)
        }
        try StoreCall.checkNotCancelled()
        try store.save(reminder, commit: true)
        return Self.convert(reminder, timeZone: zone)
    }

    public func deleteReminder(id: String) async throws {
        try requireAccess(.reminder)
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else {
            throw StoreError.notFound(id)
        }
        try StoreCall.checkNotCancelled()
        try store.remove(reminder, commit: true)
    }

    private func reminderList(_ id: String) throws -> EKCalendar {
        guard let list = find(id, .reminder) else { throw StoreError.listGone(id) }
        return list
    }

    /// Sets the due date. A due time also gets an alert at that time, as the Reminders app
    /// does. When the due time changes or goes, the alert at the old one goes with it; alerts
    /// the person set at other times stay.
    private func setDue(_ reminder: EKReminder, _ due: DueDate?, in timeZone: TimeZone) {
        let alarms = reminder.alarms ?? []
        let change = Self.alertChange(
            alarms.compactMap(\.absoluteDate),
            oldDue: Self.dueTime(reminder.dueDateComponents, in: timeZone),
            newDue: due.flatMap { $0.hasTime ? $0.date : nil })
        for alarm in alarms {
            if let date = alarm.absoluteDate, change.remove.contains(date) { reminder.removeAlarm(alarm) }
        }
        guard let due else {
            reminder.dueDateComponents = nil
            return
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if due.hasTime {
            var comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: due.date)
            comps.timeZone = timeZone
            reminder.dueDateComponents = comps
            if change.add { reminder.addAlarm(EKAlarm(absoluteDate: due.date)) }
        } else {
            reminder.dueDateComponents = calendar.dateComponents([.year, .month, .day], from: due.date)
        }
    }

    /// The due time in a reminder's due date, read as `convert` reads it: `nil` when there is
    /// no due date, or a day without a time.
    static func dueTime(_ due: DateComponents?, in timeZone: TimeZone) -> Date? {
        guard let due, due.hour != nil else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = due.timeZone ?? timeZone
        return calendar.date(from: due)
    }

    /// What a change of due time does to the alerts a reminder has at a fixed time: the ones
    /// at the old due time go, and the new due time gets one unless it has one already. `nil`
    /// is no due time, which has no alert of its own. Times are compared to the minute: a due
    /// time is saved without seconds, the alert that goes with it is not.
    static func alertChange(_ alerts: [Date], oldDue: Date?, newDue: Date?) -> (remove: [Date], add: Bool) {
        func sameMinute(_ alert: Date, _ due: Date?) -> Bool {
            guard let due else { return false }
            return (alert.timeIntervalSinceReferenceDate / 60).rounded(.down)
                == (due.timeIntervalSinceReferenceDate / 60).rounded(.down)
        }
        return (
            alerts.filter { sameMinute($0, oldDue) && !sameMinute($0, newDue) },
            newDue != nil && !alerts.contains { sameMinute($0, newDue) }
        )
    }

    static func convert(_ r: EKReminder, timeZone: TimeZone) -> Reminder {
        var due: DueDate?
        if let comps = r.dueDateComponents {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = comps.timeZone ?? timeZone
            var dayOnly = comps
            if comps.hour == nil { dayOnly.timeZone = calendar.timeZone }
            if let date = calendar.date(from: dayOnly) {
                due = DueDate(date: date, hasTime: comps.hour != nil)
            }
        }
        return Reminder(
            id: r.calendarItemIdentifier,
            title: r.title ?? "",
            listID: r.calendar?.calendarIdentifier ?? "",
            due: due,
            notes: r.notes,
            priority: priority(r.priority),
            completed: r.isCompleted,
            recurring: r.hasRecurrenceRules,
            recurrence: r.hasRecurrenceRules ? r.recurrenceRules?.first.flatMap(recurrence) : nil,
            location: (r.alarms ?? []).lazy.compactMap(locationAlarm).first
        )
    }

    // MARK: Location alarms

    /// Replaces a reminder's location alarms with `location` (or none). Alerts at a time stay.
    static func setLocation(_ reminder: EKReminder, _ location: LocationAlarm?) {
        for alarm in reminder.alarms ?? [] where alarm.structuredLocation != nil || alarm.proximity != .none {
            reminder.removeAlarm(alarm)
        }
        if let location { reminder.addAlarm(ekAlarm(location)) }
    }

    /// The EventKit alarm for a location alarm: a structured location with coordinates and a
    /// radius, and the proximity that sets it off.
    static func ekAlarm(_ location: LocationAlarm) -> EKAlarm {
        // The address in the title too: Reminders shows only the title, and EventKit keeps no address.
        let address = location.place.address.flatMap { $0.isEmpty || $0 == location.place.name || location.place.name.contains($0) ? nil : $0 }
        let place = EKStructuredLocation(title: address.map { "\(location.place.name), \($0)" } ?? location.place.name)
        place.geoLocation = CLLocation(latitude: location.latitude, longitude: location.longitude)
        place.radius = location.radius
        let alarm = EKAlarm()
        alarm.structuredLocation = place
        alarm.proximity = location.proximity == .arrive ? .enter : .leave
        return alarm
    }

    /// The location alarm an EventKit alarm is, or `nil` for one at a time (or without a place).
    static func locationAlarm(_ alarm: EKAlarm) -> LocationAlarm? {
        guard alarm.proximity != .none, let place = alarm.structuredLocation, let geo = place.geoLocation else { return nil }
        return LocationAlarm(
            place: Place(name: place.title ?? ""), latitude: geo.coordinate.latitude, longitude: geo.coordinate.longitude,
            proximity: alarm.proximity == .enter ? .arrive : .leave,
            // EventKit's 0 means "the default radius".
            radius: place.radius > 0 ? place.radius : LocationAlarm.defaultRadius)
    }

    // MARK: Repeat rules

    /// The EventKit rule for a repeat: every `interval` days, weeks, months or years from the
    /// due date, ending with the last moment `until` when there is one.
    static func ekRule(_ rule: Recurrence) -> EKRecurrenceRule {
        let frequency: EKRecurrenceFrequency =
            switch rule.frequency {
            case .daily: .daily
            case .weekly: .weekly
            case .monthly: .monthly
            case .yearly: .yearly
            }
        return EKRecurrenceRule(
            recurrenceWith: frequency, interval: max(1, rule.interval),
            end: rule.until.map { EKRecurrenceEnd(end: $0) })
    }

    /// The other way, for what the tools show. A rule with more in it (days of the week, a set
    /// position) shows as its frequency and interval only.
    static func recurrence(_ rule: EKRecurrenceRule) -> Recurrence? {
        let frequency: Frequency
        switch rule.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        @unknown default: return nil
        }
        let end = rule.recurrenceEnd
        let count = end.flatMap { $0.occurrenceCount > 0 ? $0.occurrenceCount : nil }
        return Recurrence(frequency: frequency, interval: rule.interval, until: end?.endDate, count: count)
    }

    /// EventKit: 0 none, 1-4 high, 5 medium, 6-9 low.
    static func priority(_ value: Int) -> Priority {
        switch value {
        case 1...4: .high
        case 5: .medium
        case 6...9: .low
        default: .none
        }
    }

    static func ekPriority(_ priority: Priority) -> Int {
        switch priority {
        case .none: 0
        case .high: 1
        case .medium: 5
        case .low: 9
        }
    }

    // MARK: Calendar

    public func calendars() async throws -> [CalendarInfo] {
        try requireAccess(.event)
        return infos(.event)
    }

    public func events(calendars: [String], from: Date, to: Date, timeZone zone: TimeZone) async throws -> [Event] {
        try requireAccess(.event)
        let selected = store.calendars(for: .event).filter { calendars.contains($0.calendarIdentifier) }
        if selected.isEmpty { return [] }
        let mac = Self.macTimeZone
        var found = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: selected))
        // All-day events are on the Mac's clock: they are looked for at the same clock times there.
        if let range = Self.allDayRange(from: from, to: to, in: zone, mac: mac) {
            let predicate = store.predicateForEvents(withStart: range.from, end: range.to, calendars: selected)
            found = found.filter { !$0.isAllDay } + store.events(matching: predicate).filter(\.isAllDay)
        }
        return found.map { Self.convert($0, in: zone, mac: mac) }
    }

    public func event(id: String, timeZone zone: TimeZone) async throws -> Event? {
        try requireAccess(.event)
        return try findEvent(id).map { Self.convert($0, in: zone, mac: Self.macTimeZone) }
    }

    public func addEvent(_ new: NewEvent, timeZone zone: TimeZone) async throws -> Event {
        try requireAccess(.event)
        let mac = Self.macTimeZone
        let event = EKEvent(eventStore: store)
        event.calendar = try eventCalendar(new.calendarID)
        event.title = new.title
        event.isAllDay = new.allDay
        event.startDate = new.allDay ? Self.sameDay(new.start, in: zone, as: mac) : new.start
        event.endDate = new.allDay ? Self.allDayLastSecond(end: new.end, in: zone, mac: mac) : new.end
        event.timeZone = new.allDay ? nil : zone
        event.location = new.location
        event.notes = new.notes
        if let travel = new.travel { TravelTime.set(travel, on: event) }
        if let rule = new.recurrence {
            event.recurrenceRules = [Self.ekRule(Self.eventRule(rule, allDay: new.allDay, in: zone, mac: mac))]
        }
        try StoreCall.checkNotCancelled()
        try store.save(event, span: .thisEvent, commit: true)
        return Self.convert(event, in: zone, mac: mac)
    }

    public func updateEvent(id: String, _ change: EventChange, timeZone zone: TimeZone) async throws -> Event {
        try requireAccess(.event)
        let mac = Self.macTimeZone
        guard let event = try findEvent(id) else { throw StoreError.notFound(id) }
        if let title = change.title { event.title = title }
        if let calendar = change.calendarID { event.calendar = try eventCalendar(calendar) }
        let wasAllDay = event.isAllDay
        if let allDay = change.allDay { event.isAllDay = allDay }
        if let start = change.start {
            event.startDate = event.isAllDay ? Self.sameDay(start, in: zone, as: mac) : start
        }
        if let end = change.end {
            event.endDate = event.isAllDay ? Self.allDayLastSecond(end: end, in: zone, mac: mac) : end
        }
        // As in addEvent, and in the same order: a timed event is in the time zone of the tools,
        // an all-day one in none. An event that stays timed keeps the time zone it has.
        if event.isAllDay != wasAllDay { event.timeZone = event.isAllDay ? nil : zone }
        if let location = change.location { event.location = location }
        if let notes = change.notes { event.notes = notes }
        if change.clearTravel {
            TravelTime.set(nil, on: event)
        } else if let travel = change.travel {
            TravelTime.set(travel, on: event)
        }
        if change.clearRecurrence {
            event.recurrenceRules = nil
        } else if let rule = change.recurrence {
            event.recurrenceRules = [Self.ekRule(Self.eventRule(rule, allDay: event.isAllDay, in: zone, mac: mac))]
        }
        try StoreCall.checkNotCancelled()
        try store.save(event, span: Self.span(change), commit: true)
        return Self.convert(event, in: zone, mac: mac)
    }

    /// A change to the repeat applies to this occurrence and the ones after it, as "this and
    /// future events" in Apple Calendar: EventKit then ends the series before this one and starts
    /// a new one here (or changes the whole series when this is its first). Anything else changes
    /// this occurrence only.
    static func span(_ change: EventChange) -> EKSpan {
        change.appliesToFuture ? .futureEvents : .thisEvent
    }

    /// The end of a rule for an event on EventKit's clock. An all-day event is on the Mac's
    /// clock, so its last day is moved there as its dates are; a timed one is a moment.
    static func eventRule(_ rule: Recurrence, allDay: Bool, in zone: TimeZone, mac: TimeZone) -> Recurrence {
        guard allDay, let until = rule.until else { return rule }
        var moved = rule
        moved.until = sameClock(until, in: zone, as: mac)
        return moved
    }

    public func deleteEvent(id: String) async throws {
        try requireAccess(.event)
        guard let event = try findEvent(id) else { throw StoreError.notFound(id) }
        try StoreCall.checkNotCancelled()
        try store.remove(event, span: .thisEvent, commit: true)
    }

    /// Apple Maps needs nothing of the event store, so this does not wait for its turn on it.
    public nonisolated func route(from: String, to: String, mode: TravelMode, arrival: Date) async throws -> Route {
        try await Routes.route(from: from, to: to, mode: mode, arrival: arrival)
    }

    /// Apple Maps, as for a route: no turn on the event store needed.
    public nonisolated func findPlace(_ query: String) async throws -> Place {
        try await Routes.findPlace(query)
    }

    private func eventCalendar(_ id: String) throws -> EKCalendar {
        guard let calendar = find(id, .event) else { throw StoreError.calendarGone(id) }
        guard calendar.allowsContentModifications else { throw StoreError.readOnly(calendar.title) }
        return calendar
    }

    /// Event ids are "<eventIdentifier>|<occurrence date>|<start date>", the dates in Unix
    /// seconds. All occurrences of a repeating event share the identifier, and each has its own
    /// occurrence date: when the series has it, also after that occurrence was moved. The two
    /// together say which event it is; the start date, when it really takes place, only says
    /// where to look for it.
    static func eventID(identifier: String, occurrence: Date, start: Date) -> String {
        "\(identifier)|\(Int(occurrence.timeIntervalSince1970))|\(Int(start.timeIntervalSince1970))"
    }

    static func eventID(_ e: EKEvent) -> String {
        let start = e.startDate ?? Date(timeIntervalSince1970: 0)
        return eventID(identifier: e.eventIdentifier ?? "", occurrence: e.occurrenceDate ?? start, start: start)
    }

    /// What an event id says: which occurrence of which event (`identifier` and `occurrence`),
    /// and where it took place when the id was handed out (`start`).
    struct EventIDParts: Equatable {
        var identifier: String
        var occurrence: Int
        var start: Int
    }

    /// The parts of an event id, or `nil` for a text that is not one. An
    /// identifier may itself contain a bar: the two dates are the last two parts.
    static func parseEventID(_ id: String) -> EventIDParts? {
        let parts = id.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count >= 3, let occurrence = Int(parts[parts.count - 2]), let start = Int(parts[parts.count - 1])
        else { return nil }
        return EventIDParts(identifier: parts.dropLast(2).joined(separator: "|"), occurrence: occurrence, start: start)
    }

    /// Whether the event with id `listed` (as `eventID` makes them) is the occurrence `wanted`
    /// names, wherever each says it takes place.
    static func sameOccurrence(_ listed: String, _ wanted: EventIDParts) -> Bool {
        guard let listed = parseEventID(listed) else { return false }
        return listed.identifier == wanted.identifier && listed.occurrence == wanted.occurrence
    }

    /// The date ranges in which to look for an occurrence, in this order. First around its
    /// start, which finds it however far it was moved from its place in the series. Then around
    /// its occurrence date, for one that went back there after the id was handed out. A month
    /// either way also finds one that was moved a little since.
    static func occurrenceSearches(occurrence: Int, start: Int) -> [(from: Date, to: Date)] {
        (start == occurrence ? [start] : [start, occurrence]).map {
            let date = Date(timeIntervalSince1970: TimeInterval($0))
            return (date.addingTimeInterval(-31 * 86_400), date.addingTimeInterval(32 * 86_400))
        }
    }

    private func findEvent(_ id: String) throws -> EKEvent? {
        guard let wanted = Self.parseEventID(id), let first = store.event(withIdentifier: wanted.identifier)
        else { return nil }
        // Not part of a repeating event: the identifier alone is the event.
        if !first.hasRecurrenceRules && !first.isDetached { return first }
        for range in Self.occurrenceSearches(occurrence: wanted.occurrence, start: wanted.start) {
            let predicate = store.predicateForEvents(
                withStart: range.from, end: range.to, calendars: first.calendar.map { [$0] })
            let found = store.events(matching: predicate).first { Self.sameOccurrence(Self.eventID($0), wanted) }
            if let found { return found }
        }
        return nil
    }

    /// `zone` is the time zone of the tools, `mac` the Mac's own. A timed event is a moment and
    /// needs neither. An all-day event comes from EventKit on the Mac's clock, from the start of
    /// its first day to 23:59:59 on its last; the tools get the same days in their zone, from the
    /// start of the first to the start of the day after the last.
    static func convert(_ e: EKEvent, in zone: TimeZone, mac: TimeZone) -> Event {
        var start = e.startDate ?? Date(timeIntervalSince1970: 0)
        var end = e.endDate ?? start
        if e.isAllDay {
            end = allDayEnd(lastSecond: end, in: zone, mac: mac)
            start = sameDay(start, in: mac, as: zone)
        }
        // Declined is the account owner's own answer to an invitation. `hasAttendees` comes
        // first, as EventKit advises for a check like this, so the attendees are only read when
        // there are any.
        let declined =
            e.hasAttendees && e.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined
        return Event(
            id: eventID(e),
            title: e.title ?? "",
            calendarID: e.calendar?.calendarIdentifier ?? "",
            start: start,
            end: end,
            allDay: e.isAllDay,
            location: e.location,
            notes: e.notes,
            recurring: e.hasRecurrenceRules,
            cancelled: e.status == .canceled,
            declined: declined,
            travel: TravelTime.read(e),
            recurrence: recurrence(of: e, in: zone, mac: mac)
        )
    }

    /// The rule of an event's series, with the end of an all-day one moved back from the Mac's
    /// clock. The rules are only read when there are any.
    static func recurrence(of e: EKEvent, in zone: TimeZone, mac: TimeZone) -> Recurrence? {
        guard e.hasRecurrenceRules, var rule = e.recurrenceRules?.first.flatMap(recurrence) else { return nil }
        if e.isAllDay, let until = rule.until { rule.until = sameClock(until, in: mac, as: zone) }
        return rule
    }

    // MARK: All-day events

    /// The first moment of a day on the clock of `to`: the day `date` falls on in `from`, or the
    /// one `days` days after it. An all-day event is a run of days, and this takes a day from
    /// one time zone to the other whatever the two clocks do at midnight.
    static func sameDay(_ date: Date, in from: TimeZone, as to: TimeZone, plus days: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = from
        var day = calendar.dateComponents([.year, .month, .day], from: date)
        day.day = (day.day ?? 1) + days
        calendar.timeZone = to
        return calendar.date(from: day) ?? date
    }

    /// The end EventKit gets for an all-day event: the last second of its last day, on the
    /// Mac's clock. `end` is the end the tools use: the start of the day after, in their zone.
    static func allDayLastSecond(end: Date, in zone: TimeZone, mac: TimeZone) -> Date {
        sameDay(end.addingTimeInterval(-1), in: zone, as: mac, plus: 1).addingTimeInterval(-1)
    }

    /// The other way: the end the tools use for an all-day event EventKit ends at `lastSecond`.
    static func allDayEnd(lastSecond: Date, in zone: TimeZone, mac: TimeZone) -> Date {
        sameDay(lastSecond, in: mac, as: zone, plus: 1)
    }

    /// The moment a clock in `to` shows the date and time that a clock in `from` shows at
    /// `date`. A time the clock in `to` skips (the hour lost to daylight saving) becomes the
    /// first moment after it; one it shows twice, the first of the two.
    static func sameClock(_ date: Date, in from: TimeZone, as to: TimeZone) -> Date {
        if from.identifier == to.identifier { return date }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = from
        let clock = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        calendar.timeZone = to
        return calendar.date(from: clock) ?? date
    }

    /// Where to look for the all-day events of the range `from` to `to`: at the same clock times
    /// on the Mac. `nil` when that is the same range, as it is when the tools use the Mac's zone.
    static func allDayRange(from: Date, to: Date, in zone: TimeZone, mac: TimeZone) -> (from: Date, to: Date)? {
        let range = (from: sameClock(from, in: zone, as: mac), to: sameClock(to, in: zone, as: mac))
        return range == (from, to) ? nil : range
    }
}
