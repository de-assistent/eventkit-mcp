import Foundation

/// What an entry in config.json points at on this Mac right now.
public enum Match: Equatable, Sendable {
    case found(CalendarInfo)
    /// Nothing on this Mac: removed, renamed (for a name alone), an account that has not loaded
    /// yet, or a calendar that came back with a new identifier.
    case missing
    /// A name alone that more than one calendar or list has. It gives access to none of them.
    case ambiguous([CalendarInfo])
}

extension CalendarRef {
    /// The calendar or list this entry is, among `items` (one type: calendars or lists). An
    /// identifier matches only that calendar; its name is not looked at, so a grant never moves
    /// to another calendar that has the name. A name alone matches the title, or "title (account)"
    /// for a title that more than one account has, and only when exactly one has it.
    public func match(in items: [CalendarInfo]) -> Match {
        if let id {
            return items.first { $0.id == id }.map(Match.found) ?? .missing
        }
        let candidates = items.filter { $0.title == name || "\($0.title) (\($0.account))" == name }
        switch candidates.count {
        case 0: return .missing
        case 1: return .found(candidates[0])
        default: return .ambiguous(candidates)
        }
    }
}

/// The calendars and reminder lists on this Mac.
public struct Catalog: Codable, Sendable, Equatable {
    public var calendars: [CalendarInfo]
    public var lists: [CalendarInfo]

    public init(calendars: [CalendarInfo], lists: [CalendarInfo]) {
        self.calendars = calendars
        self.lists = lists
    }

    /// Accounts in a stable order: iCloud first (usually the one that matters),
    /// then the rest by name.
    public static func accounts(_ items: [CalendarInfo]) -> [String] {
        Array(Set(items.map(\.account))).sorted { a, b in
            if (a == "iCloud") != (b == "iCloud") { return a == "iCloud" }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    /// The items of one account by name, with a fixed order for equal names.
    public static func items(_ items: [CalendarInfo], in account: String) -> [CalendarInfo] {
        let names = CalendarInfo.names(items)
        return items.filter { $0.account == account }.sorted {
            let order = (names[$0.id] ?? $0.title).localizedStandardCompare(names[$1.id] ?? $1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

/// One person's calendars or reminder lists as this Mac has them right now, in the order of
/// config.json, each once. The tools work with this: the model sees the names here, which are
/// unique among this person's calendars (or lists), and they map back to identifiers.
struct Granted {
    struct Item {
        let info: CalendarInfo
        /// The name the tools show and accept.
        let name: String
        /// In `calendars` rather than only in `readOnlyCalendars`.
        let writable: Bool
    }

    enum Entry {
        case item(Item)
        case missing(String)
        case ambiguous(String)
    }

    let entries: [Entry]
    let available: [CalendarInfo]

    private enum Pending {
        case found(CalendarInfo, writable: Bool)
        case missing(String)
        case ambiguous(String)
    }

    /// `write` are the entries the person may change, `read` those they may only read; an entry
    /// in both counts as `write`.
    init(write: [CalendarRef], read: [CalendarRef] = [], on available: [CalendarInfo]) {
        self.available = available
        var pending: [Pending] = []
        var seen = Set<String>()
        var missing = Set<String>()
        var ambiguous = Set<String>()
        for (ref, writable) in write.map({ ($0, true) }) + read.map({ ($0, false) }) {
            switch ref.match(in: available) {
            case .found(let info):
                if seen.insert(info.id).inserted { pending.append(.found(info, writable: writable)) }
            case .missing:
                if missing.insert(ref.description).inserted { pending.append(.missing(ref.description)) }
            case .ambiguous:
                if ambiguous.insert(ref.description).inserted { pending.append(.ambiguous(ref.description)) }
            }
        }
        let names = CalendarInfo.names(pending.compactMap { if case .found(let info, _) = $0 { info } else { nil } })
        entries = pending.map {
            switch $0 {
            case .found(let info, let writable):
                .item(Item(info: info, name: names[info.id] ?? info.title, writable: writable))
            case .missing(let label): .missing(label)
            case .ambiguous(let label): .ambiguous(label)
            }
        }
    }

    var items: [Item] {
        entries.compactMap { if case .item(let item) = $0 { item } else { nil } }
    }

    var missing: [String] {
        entries.compactMap { if case .missing(let label) = $0 { label } else { nil } }
    }

    var ambiguous: [String] {
        entries.compactMap { if case .ambiguous(let label) = $0 { label } else { nil } }
    }

    func named(_ name: String) -> Item? { items.first { $0.name == name } }

    func item(id: String) -> Item? { items.first { $0.info.id == id } }

    /// The item an entry of config.json is, when it is one of this person's.
    func item(_ ref: CalendarRef) -> Item? {
        guard case .found(let info) = ref.match(in: available) else { return nil }
        return item(id: info.id)
    }
}

/// What `eventkit-mcp check` prints: per person whether each entry is on this Mac, then
/// everything the Mac has with its identifier. `ok` is false when an entry is missing, more than
/// one calendar or list has its name, or a writable calendar cannot be changed in Apple Calendar.
/// A person none of whose entries is usable gets one line of its own that starts with
/// "NOTHING USABLE", which `eventkit-mcp install` repeats.
public func checkReport(_ config: Config, _ catalog: Catalog) -> (text: String, ok: Bool) {
    var lines: [String] = []
    var ok = true
    func status(_ ref: CalendarRef, in items: [CalendarInfo], names: [String: String], writable: Bool) -> String {
        let label = ref.id.map { ref.name.isEmpty ? $0 : "\(ref.name) [\($0)]" } ?? ref.name
        switch ref.match(in: items) {
        case .found(let info):
            if writable && !info.writable {
                ok = false
                return "\(label): READ ONLY in Apple Calendar, move it to readOnlyCalendars"
            }
            let shown = names[info.id] ?? info.title
            return "\(label): ok, \(shown == label ? "" : "\(shown), ")\(info.account)"
        case .missing:
            ok = false
            return "\(label): MISSING"
        case .ambiguous(let all):
            ok = false
            let which = all.map { names[$0.id] ?? $0.title }.joined(separator: ", ")
            return "\(label): AMBIGUOUS, \(all.count) have this name (\(which)); choose one in eventkit-mcp settings"
        }
    }
    let listNames = CalendarInfo.names(catalog.lists)
    let calendarNames = CalendarInfo.names(catalog.calendars)
    var unusable: [String] = []
    for (id, user) in config.users.sorted(by: { $0.key < $1.key }) {
        let usable =
            user.reminderLists.contains { if case .found = $0.match(in: catalog.lists) { true } else { false } }
            || (user.calendars + user.readOnlyCalendars).contains {
                if case .found = $0.match(in: catalog.calendars) { true } else { false }
            }
        if !usable {
            ok = false
            unusable.append(
                "NOTHING USABLE for \(id) (\(user.name)): none of their calendars and reminder lists is on this Mac as configured")
        }
        lines.append("\(id) (\(user.name))")
        for ref in user.reminderLists {
            lines.append("  reminder list \(status(ref, in: catalog.lists, names: listNames, writable: false))")
        }
        for ref in user.calendars {
            lines.append("  calendar (read/write) \(status(ref, in: catalog.calendars, names: calendarNames, writable: true))")
        }
        for ref in user.readOnlyCalendars {
            lines.append("  calendar (read only) \(status(ref, in: catalog.calendars, names: calendarNames, writable: false))")
        }
    }
    func describe(_ items: [CalendarInfo], _ names: [String: String]) -> String {
        items.sorted { ($0.account, names[$0.id] ?? "") < ($1.account, names[$1.id] ?? "") }
            .map { "    \(names[$0.id] ?? $0.title)  [\($0.account)\($0.writable ? "" : ", read only")]  id \($0.id)" }
            .joined(separator: "\n")
    }
    if !unusable.isEmpty { lines.append("\n" + unusable.joined(separator: "\n")) }
    lines.append("\nAll reminder lists on this Mac:\n\(describe(catalog.lists, listNames))")
    lines.append("\nAll calendars on this Mac:\n\(describe(catalog.calendars, calendarNames))")
    lines.append(
        "\nconfig.json names each one by its id, as {\"id\": \"...\", \"name\": \"...\"}; the name is only for people. "
            + "A plain name instead works only while exactly one calendar or list has it.")
    return (lines.joined(separator: "\n"), ok)
}
