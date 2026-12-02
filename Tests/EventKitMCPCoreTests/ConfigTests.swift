import EventKitMCPCore
import Foundation
import Testing

@Suite struct ConfigTests {
    // MARK: validate()

    @Test func refusesNoUsers() {
        #expect(throws: ConfigError.self) { try Config(users: [:]).validate() }
    }

    @Test func refusesAnUnknownTimeZone() {
        #expect(throws: ConfigError.self) { try Config(timeZone: "Nowhere/Nothing", users: ["alex": alex]).validate() }
    }

    @Test func refusesAPersonWithNothing() {
        let empty = UserScope(name: "Sam", reminderLists: [], calendars: [], readOnlyCalendars: [])
        #expect(throws: ConfigError.self) { try Config(users: ["alex": alex, "sam": empty]).validate() }
    }

    @Test func acceptsAPersonWithOnlyReadOnlyCalendars() throws {
        let reader = UserScope(name: "Sam", reminderLists: [], calendars: [], readOnlyCalendars: ["Family"])
        try Config(timeZone: "Europe/Amsterdam", users: ["alex": alex, "sam": reader]).validate()
    }

    // MARK: update(user:at:)

    /// config.json as someone may have written it by hand: an extra person, a key this version
    /// does not know, at the top and inside a person.
    let handWritten = """
        {
          "comment": "edited by hand",
          "host": "127.0.0.1",
          "port": 8791,
          "timeZone": "Europe/Amsterdam",
          "users": {
            "alex": { "name": "Alex", "reminderLists": ["Alex", "Family"], "calendars": ["Family", "Alex"], "note": "keep me" },
            "sam": { "name": "Sam", "reminderLists": ["Sam"], "calendars": ["Family"], "readOnlyCalendars": [], "extra": 1 },
            "kid": { "name": "Kid", "readOnlyCalendars": ["Family"] }
          }
        }
        """

    func file(_ text: String, mode: Int = 0o600) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID()).json")
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        return url
    }

    func object(_ url: URL) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
    }

    func users(_ url: URL) throws -> [String: [String: Any]] {
        try object(url)["users"] as? [String: [String: Any]] ?? [:]
    }

    @Test func changesOnlyThatPerson() throws {
        let url = try file(handWritten)
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try users(url)
        let saved = try Config.update(user: "alex", at: url) { old in
            var scope = old
            scope.reminderLists = ["Family"]
            scope.calendars = ["Alex"]
            scope.readOnlyCalendars = ["Family"]
            return scope
        }
        let after = try users(url)
        #expect(after["alex"]?["reminderLists"] as? [String] == ["Family"])
        #expect(after["alex"]?["calendars"] as? [String] == ["Alex"])
        #expect(after["alex"]?["readOnlyCalendars"] as? [String] == ["Family"])
        #expect(after["alex"]?["name"] as? String == "Alex")
        #expect(after["alex"]?["note"] as? String == "keep me")
        #expect(NSDictionary(dictionary: after["sam"] ?? [:]).isEqual(to: before["sam"] ?? [:]))
        #expect(NSDictionary(dictionary: after["kid"] ?? [:]).isEqual(to: before["kid"] ?? [:]))
        #expect(saved == (try Config.load(from: url)))
        #expect(saved.users.keys.sorted() == ["alex", "kid", "sam"])
    }

    @Test func keepsKeysItDoesNotKnowAndTheRestOfTheFile() throws {
        let url = try file(handWritten)
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try Config.update(user: "sam", at: url) { old in
            var scope = old
            scope.reminderLists = ["Sam", "Groceries"]
            return scope
        }
        let root = try object(url)
        #expect(root["comment"] as? String == "edited by hand")
        #expect(root["host"] as? String == "127.0.0.1")
        #expect(root["port"] as? Int == 8791)
        #expect(root["timeZone"] as? String == "Europe/Amsterdam")
        #expect(try users(url)["sam"]?["extra"] as? Int == 1)
        #expect(try users(url)["sam"]?["reminderLists"] as? [String] == ["Sam", "Groceries"])
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func aRemovedPersonStaysRemoved() throws {
        // The window still knows "sam"; the file no longer has them.
        let url = try file(handWritten.replacingOccurrences(
            of: #""sam": { "name": "Sam", "reminderLists": ["Sam"], "calendars": ["Family"], "readOnlyCalendars": [], "extra": 1 },"#,
            with: ""))
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try Data(contentsOf: url)
        #expect(throws: ConfigError.self) {
            try Config.update(user: "sam", at: url) { $0 }
        }
        #expect(try Data(contentsOf: url) == before)
        // Saving someone else does not bring them back either.
        let saved = try Config.update(user: "alex", at: url) { $0 }
        #expect(saved.users["sam"] == nil)
        #expect(try users(url)["sam"] == nil)
    }

    @Test func anUnreadableFileIsNotOverwritten() throws {
        let url = try file("{ not json")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: (any Error).self) {
            try Config.update(user: "alex", at: url) { $0 }
        }
        #expect(try Data(contentsOf: url) == Data("{ not json".utf8))

        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-\(UUID()).json")
        #expect(throws: (any Error).self) {
            try Config.update(user: "alex", at: missing) { $0 }
        }
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func anEmptyChoiceIsNotWritten() throws {
        let url = try file(handWritten)
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try Data(contentsOf: url)
        #expect(throws: ConfigError.self) {
            try Config.update(user: "alex", at: url) { old in
                UserScope(name: old.name, reminderLists: [], calendars: [])
            }
        }
        #expect(try Data(contentsOf: url) == before)
    }
}
