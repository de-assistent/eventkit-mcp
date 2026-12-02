import EventKitMCPCore
import Foundation
import Testing

/// Adding, renaming and removing people: the rules and what they do to config.json.
@Suite struct PeopleTests {
    let catalog = Catalog(
        calendars: [info("C-FAM", "Family"), info("C-HOL", "Holidays", writable: false)],
        lists: [info("L-GRO", "Groceries")])

    let handWritten = """
        {
          "comment": "edited by hand",
          "host": "127.0.0.1",
          "port": 8791,
          "timeZone": "Europe/Amsterdam",
          "users": {
            "Alex": { "name": "Alex", "reminderLists": ["Groceries"], "note": "keep me" },
            "sam": { "name": "Sam", "calendars": ["Family"], "extra": 1 }
          }
        }
        """

    /// A folder of its own, removed afterwards by the caller.
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("people-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func file(_ text: String, in folder: URL, mode: Int = 0o600) throws -> URL {
        let url = folder.appendingPathComponent("config.json")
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

    func mode(_ path: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
    }

    let sam = UserScope(name: "Sam", reminderLists: [], calendars: [CalendarRef(id: "C-FAM", name: "Family")])

    // MARK: The rules

    @Test func suggestsAnIDFromTheName() {
        #expect(People.suggestedID(for: "Sam") == "sam")
        #expect(People.suggestedID(for: "Anne Marie") == "annemarie")
        #expect(People.suggestedID(for: "José de Vries-Smit") == "josedevries-smit")
        #expect(People.suggestedID(for: "  ") == "")
    }

    @Test func checksNamesAndIDs() {
        #expect(People.problem(name: "Sam", id: "sam", taken: ["alex"]) == nil)
        #expect(People.problem(name: "Sam", id: "s.a_m-2", taken: []) == nil)
        #expect(People.problem(name: "  ", id: "sam", taken: []) == .emptyName)
        #expect(People.problem(name: "Sam", id: " ", taken: []) == .emptyID)
        #expect(People.problem(name: "Sam", id: "sam smit", taken: []) == .invalidID("sam smit"))
        #expect(People.problem(name: "Sam", id: "sam/1", taken: []) == .invalidID("sam/1"))
        #expect(People.problem(name: "Sam", id: "josé", taken: []) == .invalidID("josé"))
        // Compared in lowercase, as the service looks ids up.
        #expect(People.problem(name: "Sam", id: "SAM", taken: ["Sam"]) == .takenID("sam"))
    }

    // MARK: Adding

    @Test func theFirstPersonMakesTheFile() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Also the folder: config.json in a folder that is not there yet.
        let url = dir.appendingPathComponent("eventkit-mcp/config.json")
        let saved = try Config.add(user: "Sam", sam, at: url)
        #expect(saved.users.keys.sorted() == ["sam"])
        #expect(saved == (try Config.load(from: url)))
        #expect(try mode(url.path) == 0o600)
        #expect(try mode(url.deletingLastPathComponent().path) == 0o700)
        // Only users: host, port and timeZone keep their defaults.
        #expect(try object(url).keys.sorted() == ["users"])
        #expect(try users(url)["sam"]?["name"] as? String == "Sam")
        let loaded = try Config.load(from: url)
        #expect(loaded.timeZone == nil && loaded.port == 8790 && loaded.host == "127.0.0.1")
        // No temporary file is left behind.
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["config.json"])
    }

    @Test func addsToTheFileAsItIs() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(handWritten, in: dir, mode: 0o640)
        let before = try users(url)
        let kid = UserScope(name: " Kid ", reminderLists: [], calendars: [], readOnlyCalendars: [CalendarRef(id: "C-HOL", name: "Holidays")])
        let saved = try Config.add(user: "kid", kid, at: url)
        #expect(saved.users.keys.sorted() == ["alex", "kid", "sam"])
        #expect(saved.users["kid"]?.name == "Kid")
        #expect(saved == (try Config.load(from: url)))
        let root = try object(url)
        #expect(root["comment"] as? String == "edited by hand")
        #expect(root["port"] as? Int == 8791)
        #expect(root["timeZone"] as? String == "Europe/Amsterdam")
        #expect(NSDictionary(dictionary: try users(url)["Alex"] ?? [:]).isEqual(to: before["Alex"] ?? [:]))
        #expect(NSDictionary(dictionary: try users(url)["sam"] ?? [:]).isEqual(to: before["sam"] ?? [:]))
        #expect(try mode(url.path) == 0o640)
    }

    @Test func refusesAnIDThatIsTakenByNow() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(handWritten, in: dir)
        let before = try Data(contentsOf: url)
        // "Alex" is in the file with a capital.
        #expect(throws: People.Problem.takenID("alex")) { try Config.add(user: "alex", sam, at: url) }
        #expect(throws: People.Problem.takenID("sam")) { try Config.add(user: "SAM", sam, at: url) }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func refusesAnInvalidPerson() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        #expect(throws: People.Problem.invalidID("sam smit")) { try Config.add(user: "sam smit", sam, at: url) }
        #expect(throws: People.Problem.emptyID) { try Config.add(user: "", sam, at: url) }
        var nameless = sam
        nameless.name = " "
        #expect(throws: People.Problem.emptyName) { try Config.add(user: "sam", nameless, at: url) }
        // Nothing chosen is not a valid config: no file is made for it.
        #expect(throws: ConfigError.self) {
            try Config.add(user: "sam", UserScope(name: "Sam", reminderLists: [], calendars: []), at: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aBrokenFileIsNotOverwritten() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file("{ not json", in: dir)
        #expect(throws: (any Error).self) { try Config.add(user: "sam", sam, at: url) }
        #expect(throws: (any Error).self) { try Config.rename(user: "alex", to: "Al", at: url) }
        #expect(throws: (any Error).self) { try Config.remove(user: "alex", at: url) }
        #expect(try Data(contentsOf: url) == Data("{ not json".utf8))
    }

    @Test func followsASymbolicLink() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real.json")
        try Data(handWritten.utf8).write(to: real)
        let link = dir.appendingPathComponent("config.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        _ = try Config.add(user: "kid", sam, at: link)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
        #expect(try users(real)["kid"] != nil)
        // A link to nothing is not replaced by a file of its own.
        let dangling = dir.appendingPathComponent("dangling.json")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: dir.appendingPathComponent("gone.json"))
        #expect(throws: (any Error).self) { try Config.add(user: "sam", sam, at: dangling) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: dangling.path).hasSuffix("gone.json"))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("gone.json").path))
    }

    // MARK: Renaming

    @Test func renamesOnlyTheName() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(handWritten, in: dir)
        let before = try users(url)
        let saved = try Config.rename(user: "alex", to: " Alexandra ", at: url)
        #expect(saved.users["alex"]?.name == "Alexandra")
        let alex = try users(url)["Alex"]
        #expect(alex?["name"] as? String == "Alexandra")
        #expect(alex?["note"] as? String == "keep me")
        #expect(alex?["reminderLists"] as? [String] == ["Groceries"])
        #expect(NSDictionary(dictionary: try users(url)["sam"] ?? [:]).isEqual(to: before["sam"] ?? [:]))
        #expect(try object(url)["comment"] as? String == "edited by hand")
        #expect(saved == (try Config.load(from: url)))

        let text = try Data(contentsOf: url)
        #expect(throws: People.Problem.emptyName) { try Config.rename(user: "alex", to: "  ", at: url) }
        #expect(throws: ConfigError.self) { try Config.rename(user: "nobody", to: "Nobody", at: url) }
        #expect(try Data(contentsOf: url) == text)
    }

    // MARK: Removing

    @Test func removesAPersonAndKeepsTheRest() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(handWritten, in: dir, mode: 0o640)
        let saved = try Config.remove(user: "ALEX", at: url)
        #expect(saved.users.keys.sorted() == ["sam"])
        #expect(try users(url).keys.sorted() == ["sam"])
        #expect(try users(url)["sam"]?["extra"] as? Int == 1)
        #expect(try object(url)["comment"] as? String == "edited by hand")
        #expect(try object(url)["timeZone"] as? String == "Europe/Amsterdam")
        #expect(try mode(url.path) == 0o640)

        // Someone already gone: nothing to do, and the file is not written.
        let text = try Data(contentsOf: url)
        #expect(try Config.remove(user: "alex", at: url).users.keys.sorted() == ["sam"])
        #expect(try Data(contentsOf: url) == text)
    }

    @Test func refusesToRemoveTheLastPerson() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try file(handWritten, in: dir)
        _ = try Config.remove(user: "sam", at: url)
        let before = try Data(contentsOf: url)
        #expect(throws: People.Problem.lastPerson("alex")) { try Config.remove(user: "alex", at: url) }
        #expect(try Data(contentsOf: url) == before)
    }

    // MARK: A person added in the window

    @Test func aDraftIsWrittenOnceSomethingIsChosen() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        let empty = UserScope(name: "Sam", reminderLists: [], calendars: [])
        // A change that leaves nothing chosen keeps the draft in the window; no file is made.
        let still = try Selection.update(draft: "sam", empty, at: url, catalog: catalog) { _ in }
        #expect(still == .draft(empty))
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // Read access to one calendar is enough to save them.
        let result = try Selection.update(draft: "sam", empty, at: url, catalog: catalog) {
            $0.setAccess(.read, calendar: "C-HOL")
        }
        guard case .saved(let config) = result else {
            Issue.record("not saved: \(result)")
            return
        }
        #expect(config == (try Config.load(from: url)))
        #expect(Selection(config.users["sam"]!, catalog: catalog).access("C-HOL") == .read)
        #expect(try mode(url.path) == 0o600)
    }
}
