import Foundation

/// What the settings window edits for one person: per calendar how far the assistant may go,
/// which reminder lists it may use, and the defaults. It changes the person's entries in place,
/// in the order of config.json, so an entry this Mac does not have right now (an account that is
/// still loading) keeps its place, also when it is the default. Such entries are only dropped
/// with `remove(_:)`.
public struct Selection: Equatable, Sendable {
    public enum Access: String, CaseIterable, Sendable {
        case none, read, write
    }

    public enum Kind: Sendable {
        case calendar, readOnlyCalendar, reminderList
    }

    /// An entry of config.json that is not exactly one calendar or list on this Mac.
    public struct Unresolved: Equatable, Hashable, Sendable {
        public let kind: Kind
        public let ref: CalendarRef
        /// More than one calendar or list has this name (rather than none).
        public let ambiguous: Bool

        public init(kind: Kind, ref: CalendarRef, ambiguous: Bool) {
            self.kind = kind
            self.ref = ref
            self.ambiguous = ambiguous
        }
    }

    public private(set) var scope: UserScope
    public let catalog: Catalog

    public init(_ scope: UserScope, catalog: Catalog) {
        self.scope = scope
        self.catalog = catalog
    }

    private func found(_ ref: CalendarRef, in items: [CalendarInfo]) -> CalendarInfo? {
        if case .found(let info) = ref.match(in: items) { return info }
        return nil
    }

    private func isCalendar(_ id: String) -> (CalendarRef) -> Bool {
        { found($0, in: catalog.calendars)?.id == id }
    }

    private func isList(_ id: String) -> (CalendarRef) -> Bool {
        { found($0, in: catalog.lists)?.id == id }
    }

    // MARK: Calendars

    public func access(_ calendar: String) -> Access {
        if scope.calendars.contains(where: isCalendar(calendar)) { return .write }
        if scope.readOnlyCalendars.contains(where: isCalendar(calendar)) { return .read }
        return .none
    }

    /// A calendar that gets access is added at the end; one that already had it keeps its place.
    public mutating func setAccess(_ access: Access, calendar id: String) {
        guard access != self.access(id) else { return }
        scope.calendars.removeAll(where: isCalendar(id))
        scope.readOnlyCalendars.removeAll(where: isCalendar(id))
        let ref = CalendarRef(id: id, name: CalendarInfo.names(catalog.calendars)[id] ?? "")
        switch access {
        case .write: scope.calendars.append(ref)
        case .read: scope.readOnlyCalendars.append(ref)
        case .none: break
        }
    }

    /// The identifiers of the calendars this person may change, in the order of config.json.
    public var writableCalendars: [String] { ids(scope.calendars, in: catalog.calendars) }

    /// The default for new events: the first calendar this person may change. `nil` when that
    /// entry is not exactly one calendar on this Mac right now (see `missingDefaultCalendar`).
    public var defaultCalendar: String? { scope.calendars.first.flatMap { found($0, in: catalog.calendars)?.id } }

    /// The first entry of `calendars` when it is not exactly one calendar on this Mac right now
    /// (none has it, or a name that more than one has): it stays the default until another is
    /// chosen or it is removed.
    public var missingDefaultCalendar: CalendarRef? {
        scope.calendars.first.flatMap { found($0, in: catalog.calendars) == nil ? $0 : nil }
    }

    /// The chosen calendar goes to the front, by its identifier.
    public mutating func makeDefault(calendar id: String) {
        guard scope.calendars.contains(where: isCalendar(id)) else { return }
        scope.calendars.removeAll(where: isCalendar(id))
        scope.calendars.insert(CalendarRef(id: id, name: CalendarInfo.names(catalog.calendars)[id] ?? ""), at: 0)
    }

    // MARK: Reminder lists

    public func contains(list id: String) -> Bool { scope.reminderLists.contains(where: isList(id)) }

    public mutating func set(list id: String, on: Bool) {
        guard on != contains(list: id) else { return }
        if on {
            scope.reminderLists.append(CalendarRef(id: id, name: CalendarInfo.names(catalog.lists)[id] ?? ""))
        } else {
            scope.reminderLists.removeAll(where: isList(id))
        }
    }

    /// The identifiers of this person's lists, in the order of config.json.
    public var chosenLists: [String] { ids(scope.reminderLists, in: catalog.lists) }

    public var defaultList: String? { scope.reminderLists.first.flatMap { found($0, in: catalog.lists)?.id } }

    public var missingDefaultList: CalendarRef? {
        scope.reminderLists.first.flatMap { found($0, in: catalog.lists) == nil ? $0 : nil }
    }

    /// The chosen list goes to the front, by its identifier.
    public mutating func makeDefault(list id: String) {
        guard scope.reminderLists.contains(where: isList(id)) else { return }
        scope.reminderLists.removeAll(where: isList(id))
        scope.reminderLists.insert(CalendarRef(id: id, name: CalendarInfo.names(catalog.lists)[id] ?? ""), at: 0)
    }

    // MARK: Entries this Mac does not have

    /// Entries that are not on this Mac or that more than one calendar or list has the name of,
    /// in the order of config.json, each once.
    public var unresolved: [Unresolved] {
        var out: [Unresolved] = []
        func add(_ refs: [CalendarRef], _ kind: Kind, _ items: [CalendarInfo]) {
            for ref in refs {
                let entry: Unresolved
                switch ref.match(in: items) {
                case .found: continue
                case .missing: entry = Unresolved(kind: kind, ref: ref, ambiguous: false)
                case .ambiguous: entry = Unresolved(kind: kind, ref: ref, ambiguous: true)
                }
                if !out.contains(entry) { out.append(entry) }
            }
        }
        add(scope.calendars, .calendar, catalog.calendars)
        add(scope.readOnlyCalendars, .readOnlyCalendar, catalog.calendars)
        add(scope.reminderLists, .reminderList, catalog.lists)
        return out
    }

    public mutating func remove(_ entry: Unresolved) {
        switch entry.kind {
        case .calendar: scope.calendars.removeAll { $0 == entry.ref }
        case .readOnlyCalendar: scope.readOnlyCalendars.removeAll { $0 == entry.ref }
        case .reminderList: scope.reminderLists.removeAll { $0 == entry.ref }
        }
    }

    // MARK: Saving

    /// The person's entries as the window saves them. An entry by identifier that this Mac has
    /// gets the calendar's current name and is kept once. A name alone stays a name: only a
    /// change made here (giving access, choosing a default) writes the identifier of the one
    /// calendar or list it is about, so the window never pins a name to whatever has it now,
    /// which could be the wrong one while an account is still loading. Entries this Mac does not
    /// have stay as they are, in their place. A calendar that is in both `calendars` and
    /// `readOnlyCalendars` by its identifier stays in `calendars` only.
    public var saved: UserScope {
        let calendars = canonical(scope.calendars, CalendarInfo.names(catalog.calendars))
        return UserScope(
            name: scope.name,
            reminderLists: canonical(scope.reminderLists, CalendarInfo.names(catalog.lists)),
            calendars: calendars,
            readOnlyCalendars: canonical(scope.readOnlyCalendars, CalendarInfo.names(catalog.calendars)).filter { ref in
                ref.id == nil || !calendars.contains { $0.id == ref.id }
            })
    }

    private func canonical(_ refs: [CalendarRef], _ names: [String: String]) -> [CalendarRef] {
        var out: [CalendarRef] = []
        for ref in refs {
            var ref = ref
            if let id = ref.id, let name = names[id] { ref.name = name }
            if !out.contains(where: { $0.id != nil ? $0.id == ref.id : $0 == ref }) { out.append(ref) }
        }
        return out
    }

    private func ids(_ refs: [CalendarRef], in items: [CalendarInfo]) -> [String] {
        var out: [String] = []
        for ref in refs {
            if let id = found(ref, in: items)?.id, !out.contains(id) { out.append(id) }
        }
        return out
    }
}

extension Selection {
    /// A change that would leave the person no calendar or list at all.
    public struct NothingChosen: Error, Equatable {
        public let name: String

        public init(name: String) { self.name = name }
    }

    /// Changes this person's selection in config.json as it is on disk now, not in a copy read
    /// earlier, so hand edits made in the meantime stay (see `Config.update`), and saves it.
    /// Returns the config as written. A change that leaves the person nothing throws
    /// `NothingChosen`; the file then stays as it was.
    public static func update(
        user: String, at url: URL, catalog: Catalog, _ change: (inout Selection) -> Void
    ) throws -> Config {
        try Config.update(user: user, at: url) { old in
            var selection = Selection(old, catalog: catalog)
            change(&selection)
            let scope = selection.saved
            if scope.reminderLists.isEmpty && scope.calendars.isEmpty && scope.readOnlyCalendars.isEmpty {
                throw NothingChosen(name: scope.name)
            }
            return scope
        }
    }
}

extension Catalog {
    /// Whether the settings window always shows this account: iCloud, and any account in which
    /// one of these people may use a calendar or list.
    public func inUse(_ account: String, by people: [Selection]) -> Bool {
        if account == "iCloud" { return true }
        let calendars = Catalog.items(self.calendars, in: account).map(\.id)
        let lists = Catalog.items(self.lists, in: account).map(\.id)
        return people.contains { s in
            calendars.contains { s.access($0) != .none } || lists.contains { s.contains(list: $0) }
        }
    }

    /// The accounts of `items` the window shows: the ones in use, or with `all` every one, those in
    /// use first. Otherwise in the order of `accounts(_:)`.
    public func shownAccounts(_ items: [CalendarInfo], all: Bool, people: [Selection]) -> [String] {
        let accounts = Catalog.accounts(items)
        return all
            ? accounts.sorted { inUse($0, by: people) && !inUse($1, by: people) }
            : accounts.filter { inUse($0, by: people) }
    }

    /// The accounts nobody uses, by name.
    public func unusedAccounts(by people: [Selection]) -> [String] {
        Array(Set(Catalog.accounts(calendars) + Catalog.accounts(lists)))
            .filter { !inUse($0, by: people) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

extension Config {
    /// Writes the config as readable JSON, all at once, so the service never reads half a file.
    /// A symbolic link stays a link: the file it points to is written.
    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url.resolvingSymlinksInPath(), options: .atomic)
    }
}
