import Foundation

/// config.json as the running service sees it: read again when the file changes (the selector
/// window saves it), so a new selection applies without a restart. The file controls access, so
/// one that is missing or does not load is not replaced by the last good one: `current()` throws
/// until a valid file is back, and is tried again on every call until then. When config.json is a
/// symbolic link, a change to the file it points to counts.
public final class ConfigFile: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var config: Config
    private var modified: Date?
    private var failed = false

    public init(url: URL) throws {
        self.url = url
        // The date first: a file replaced between the two is then read again on the next call,
        // instead of its new content never being loaded.
        self.modified = Self.modificationDate(url)
        self.config = try Config.load(from: url)
    }

    public func current() throws -> Config {
        lock.lock()
        defer { lock.unlock() }
        let now = Self.modificationDate(url)
        let changed = now != modified
        guard changed || failed else { return config }
        modified = now
        do {
            let next = try Config.load(from: url)
            let changes = next.changes(from: config)
            config = next
            failed = false
            let summary = changes.isEmpty ? "no change in scope" : changes.joined(separator: "; ")
            FileHandle.standardError.write(Data("config.json reloaded: \(summary)\n".utf8))
            return config
        } catch {
            // Once per change of the file, not on every request while it stays broken.
            if changed || !failed {
                FileHandle.standardError.write(Data("config.json not loaded, refusing requests until it is valid: \(error)\n".utf8))
            }
            failed = true
            throw ConfigError("config.json not loaded")
        }
    }

    private static func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.modificationDate] as? Date
    }
}

extension Config {
    /// Changes one person's lists and calendars in config.json as the file is on disk right now,
    /// and leaves everything else as it is there: the other people, host, port, timeZone and keys
    /// this version does not know. The selector window saves with this, so a hand edit to any of
    /// those, made while it is open, is not undone. A file that cannot be read or does not parse is
    /// not overwritten, and a person who is no longer in the file is not added back. A symbolic
    /// link stays a link: the file it points to is written. Returns the config as written.
    public static func update(
        user id: String, at link: URL, _ change: (UserScope) throws -> UserScope
    ) throws -> Config {
        try edit(user: id, at: link) { current, user in
            let scope = try change(current.users[id.lowercased()]!)
            // Only these three keys change; the person's name and any other key stay as they are,
            // also the keys inside an entry.
            let oldLists = user["reminderLists"] as? [Any] ?? []
            let oldCalendars = (user["calendars"] as? [Any] ?? []) + (user["readOnlyCalendars"] as? [Any] ?? [])
            user["reminderLists"] = scope.reminderLists.map { $0.jsonObject(keeping: $0.entry(in: oldLists)) }
            user["calendars"] = scope.calendars.map { $0.jsonObject(keeping: $0.entry(in: oldCalendars)) }
            user["readOnlyCalendars"] = scope.readOnlyCalendars.map { $0.jsonObject(keeping: $0.entry(in: oldCalendars)) }
            return scope
        }
    }

    /// Gives a person another name (what the window shows; the id stays), with the same
    /// guarantees as `update(user:at:_:)`. Returns the config as written.
    public static func rename(user id: String, to name: String, at link: URL) throws -> Config {
        try People.check(name: name)
        let name = People.cleanName(name)
        return try edit(user: id, at: link) { current, user in
            user["name"] = name
            var scope = current.users[id.lowercased()]!
            scope.name = name
            return scope
        }
    }

    /// Adds a person to config.json as it is on disk now, with the same guarantees as
    /// `update(user:at:_:)`; an id someone has in the file by then (in any case) is refused.
    /// Without a config.json it makes one, mode 600 in a folder of mode 700 (made when missing),
    /// with only `users`: host, port and timeZone have defaults, and the Mac's time zone is
    /// better left to follow the Mac than written down. Returns the config as written.
    public static func add(user id: String, _ scope: UserScope, at link: URL) throws -> Config {
        try People.check(name: scope.name)
        try People.check(id: id, taken: [String]())
        let id = People.cleanID(id)
        var scope = scope
        scope.name = People.cleanName(scope.name)
        let user: [String: Any] = [
            "name": scope.name,
            "reminderLists": scope.reminderLists.map { $0.jsonObject() },
            "calendars": scope.calendars.map { $0.jsonObject() },
            "readOnlyCalendars": scope.readOnlyCalendars.map { $0.jsonObject() },
        ]
        let url = link.resolvingSymlinksInPath()
        if !exists(link) {
            let next = Config(users: [id: scope])
            try next.validate()
            if try create(url, with: json(["users": [id: user]])) { return next }
            // Someone made the file in the meantime: add to that one instead.
        }
        return try edit(link) { current, root in
            if current.users[id] != nil { throw People.Problem.takenID(id) }
            guard var users = root["users"] as? [String: Any] else {
                throw ConfigError("cannot read the users in \(url.lastPathComponent)")
            }
            users[id] = user
            root["users"] = users
            var next = current
            next.users[id] = scope
            return next
        }
    }

    /// Removes a person from config.json as it is on disk now, with the same guarantees as
    /// `update(user:at:_:)`. The last person is not removed: the service refuses every request on
    /// a config without people. A person who is no longer in the file is already gone; the file
    /// then stays as it is. Returns the config as it is in the file afterwards.
    public static func remove(user id: String, at link: URL) throws -> Config {
        let id = id.lowercased()
        return try edit(link) { current, root in
            guard current.users[id] != nil else { return nil }
            if current.users.count == 1 { throw People.Problem.lastPerson(id) }
            guard var users = root["users"] as? [String: Any],
                let key = users.keys.first(where: { $0.lowercased() == id })
            else {
                throw ConfigError("cannot read user \(id) in config.json")
            }
            users[key] = nil
            root["users"] = users
            var next = current
            next.users[id] = nil
            return next
        }
    }

    /// Changes one person in the file: `change` gets the config and the person's object as
    /// config.json has it, changes the object and returns their new scope.
    private static func edit(
        user id: String, at link: URL, _ change: (Config, inout [String: Any]) throws -> UserScope
    ) throws -> Config {
        let id = id.lowercased()
        return try edit(link) { current, root in
            guard current.users[id] != nil else {
                throw ConfigError("user \(id) is no longer in \(link.resolvingSymlinksInPath().lastPathComponent)")
            }
            // The key as it is written in the file: a person's id is looked up in lowercase, and
            // the file may have it with capitals.
            guard var users = root["users"] as? [String: Any],
                let key = users.keys.first(where: { $0.lowercased() == id }),
                var user = users[key] as? [String: Any]
            else {
                throw ConfigError("cannot read user \(id) in \(link.resolvingSymlinksInPath().lastPathComponent)")
            }
            var next = current
            next.users[id] = try change(current, &user)
            users[key] = user
            root["users"] = users
            return next
        }
    }

    /// Reads config.json as it is on disk now, lets `change` change both the config and the JSON
    /// as the file has it (so keys this version does not know stay), checks the result and writes
    /// it. A file that cannot be read or does not parse is not overwritten. When `change` returns
    /// nil there is nothing to change, and nothing is written.
    private static func edit(_ link: URL, _ change: (Config, inout [String: Any]) throws -> Config?) throws -> Config {
        let url = link.resolvingSymlinksInPath()
        let data = try Data(contentsOf: url)
        let current = try JSONDecoder().decode(Config.self, from: data)
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ConfigError("cannot read \(url.lastPathComponent)")
        }
        guard let next = try change(current, &root) else { return current }
        try next.validate()
        try replace(url, with: try json(root))
        return next
    }

    /// The same layout as `save(to:)` writes.
    private static func json(_ root: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Whether there is anything at this path, also a symbolic link to nothing: that is not made
    /// into a file of its own (`edit` then fails to read it, and says so).
    private static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Makes a new file with mode 600, its folder with mode 700 when it is missing. Written next
    /// to it first and then linked in place, so the service never reads half a file and a file
    /// someone made in the meantime is never overwritten: then it returns false.
    private static func create(_ url: URL, with data: Data) throws -> Bool {
        let folder = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let temp = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600])
        else {
            throw ConfigError("cannot write \(temp.path)")
        }
        if link(temp.path, url.path) == 0 { return true }
        if errno == EEXIST { return false }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// Writes a new file next to the old one and renames it over the old one, so the service
    /// never reads half a file, with the permissions the old file had.
    private static func replace(_ url: URL, with data: Data) throws {
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        do {
            try data.write(to: temp, options: .withoutOverwriting)
            if let permissions {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: temp.path)
            }
            guard Darwin.rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }
}
