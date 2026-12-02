import Foundation

/// One calendar or reminder list in config.json. The settings window writes it as
/// `{"id": "<EventKit calendarIdentifier>", "name": "Family"}`: the identifier says which one, the
/// name is only there for people reading the file. A plain string, `"Family"`, is a name alone,
/// handy for writing a config by hand. A name counts only while exactly one calendar or list on
/// the Mac has it (see `match(in:)`).
public struct CalendarRef: Hashable, Sendable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public var id: String?
    public var name: String

    public init(id: String? = nil, name: String) {
        self.id = id
        self.name = name
    }

    public init(stringLiteral value: String) {
        self.init(name: value)
    }

    /// The name, or the identifier when the entry has no name.
    public var description: String { name.isEmpty ? (id ?? "") : name }

    private enum CodingKeys: String, CodingKey {
        case id, name
    }

    public init(from decoder: Decoder) throws {
        if let name = try? decoder.singleValueContainer().decode(String.self) {
            self.init(name: name)
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(String.self, forKey: .id).flatMap { $0.isEmpty ? nil : $0 }
        let name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        if id == nil && name.isEmpty {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "a calendar or list needs an id or a name"))
        }
        self.init(id: id, name: name)
    }

    public func encode(to encoder: Encoder) throws {
        guard let id else {
            var c = encoder.singleValueContainer()
            try c.encode(name)
            return
        }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        if !name.isEmpty { try c.encode(name, forKey: .name) }
    }

    /// As `JSONSerialization` writes it, in the same form as `encode(to:)`. `old` is this entry
    /// as config.json has it, when it is an object: the keys this version does not know stay.
    func jsonObject(keeping old: [String: Any]? = nil) -> Any {
        guard id != nil || old != nil else { return name }
        var object = old ?? [:]
        object["id"] = id
        object["name"] = name.isEmpty ? nil : name
        return object
    }

    /// The object among `old` (entries of config.json as `JSONSerialization` read them) that is
    /// this entry: the one with its identifier, or else one without an identifier with its name.
    func entry(in old: [Any]) -> [String: Any]? {
        let objects = old.compactMap { $0 as? [String: Any] }
        if let id, let same = objects.first(where: { $0["id"] as? String == id }) { return same }
        return objects.first { ($0["id"] as? String ?? "").isEmpty && $0["name"] as? String == name }
    }
}

/// What one person may see and change. The Mac is signed in to one Apple ID; the others
/// share their lists and calendars with it. So "acting as Sam" means: only their
/// lists and calendars, with their defaults.
public struct UserScope: Codable, Sendable, Equatable {
    public var name: String
    /// Reminder lists this person may read and change. The first is the default.
    public var reminderLists: [CalendarRef]
    /// Calendars this person may read and change. The first is the default for new events.
    public var calendars: [CalendarRef]
    /// Calendars this person may only read (for example a work calendar).
    public var readOnlyCalendars: [CalendarRef]

    public init(
        name: String, reminderLists: [CalendarRef], calendars: [CalendarRef], readOnlyCalendars: [CalendarRef] = []
    ) {
        self.name = name
        self.reminderLists = reminderLists
        self.calendars = calendars
        self.readOnlyCalendars = readOnlyCalendars
    }


    private enum CodingKeys: String, CodingKey {
        case name, reminderLists, calendars, readOnlyCalendars
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        reminderLists = try c.decodeIfPresent([CalendarRef].self, forKey: .reminderLists) ?? []
        calendars = try c.decodeIfPresent([CalendarRef].self, forKey: .calendars) ?? []
        readOnlyCalendars = try c.decodeIfPresent([CalendarRef].self, forKey: .readOnlyCalendars) ?? []
    }
}

public struct Config: Codable, Sendable, Equatable {
    /// Address to listen on. Keep it 127.0.0.1: clients on the same Mac connect to it, and
    /// nothing else should.
    public var host: String
    public var port: Int
    /// Time zone for dates without an offset. Defaults to the Mac's.
    public var timeZone: String?
    /// Keyed by the user id the client sends in `X-Assistent-User` (e.g. "alex"), in lowercase
    /// as it is looked up. A config read from JSON has its keys lowercased (see `init(from:)`).
    public var users: [String: UserScope]

    public init(host: String = "127.0.0.1", port: Int = 8790, timeZone: String? = nil, users: [String: UserScope]) {
        self.host = host
        self.port = port
        self.timeZone = timeZone
        self.users = users
    }

    private enum CodingKeys: String, CodingKey {
        case host, port, timeZone, users
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1"
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 8790
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
        users = try Self.lowercased(try c.decode([String: UserScope].self, forKey: .users))
    }

    /// The people by their id in lowercase, as the service looks it up,
    /// so a key written "Alex" in config.json still serves that person. Two keys that are one id
    /// in lowercase ("Alex" and "alex") would make it unclear whose scope applies: refused.
    static func lowercased(_ users: [String: UserScope]) throws -> [String: UserScope] {
        var result: [String: UserScope] = [:]
        for (id, groups) in Dictionary(grouping: users.keys, by: { $0.lowercased() }) {
            if groups.count > 1 {
                throw ConfigError("user ids \(groups.sorted().joined(separator: " and ")) are the same id in lowercase, \(id); keep one")
            }
            result[id] = users[groups[0]]
        }
        return result
    }

    public static func load(from url: URL) throws -> Config {
        let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: url))
        try config.validate()
        return config
    }

    public func validate() throws {
        if users.isEmpty { throw ConfigError("config has no users") }
        if let tz = timeZone, TimeZone(identifier: tz) == nil { throw ConfigError("unknown timeZone \(tz)") }
        _ = try Self.lowercased(users)
        // Read-only calendars alone are enough: the person can then look, but not add or change.
        for (id, user) in users
        where user.reminderLists.isEmpty && user.calendars.isEmpty && user.readOnlyCalendars.isEmpty {
            throw ConfigError("user \(id) has no reminderLists, calendars or readOnlyCalendars")
        }
    }

    public var resolvedTimeZone: TimeZone {
        timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
    }
}

public struct ConfigError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}
