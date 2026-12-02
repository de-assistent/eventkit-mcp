import EventKitMCPCore
import EventKitMCPTestSupport
import Foundation
import MCP
import Testing

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("hardening-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func health(_ app: App) async -> String {
    let r = await app.handle(HTTPRequest(method: "GET", path: "/health"))
    return String(decoding: r.bodyData ?? Data(), as: UTF8.self)
}

@Suite struct HeaderTests {
    @Test func joinsRepeatsWhateverTheirSpelling() throws {
        let headers = try App.headers([("Accept", "application/json"), ("accept", "text/event-stream")])
        #expect(headers == ["accept": "application/json, text/event-stream"])
    }

    @Test func refusesATokenPersonOrHostSentTwice() {
        #expect(throws: App.RepeatedHeader.self) {
            try App.headers([("x-assistent-user", "alex"), ("X-Assistent-User", "sam")])
        }
        #expect(throws: App.RepeatedHeader.self) {
            try App.headers([("Authorization", "Bearer a"), ("authorization", "Bearer b")])
        }
        #expect(throws: App.RepeatedHeader.self) {
            try App.headers([("Host", "evil.example"), ("host", "localhost")])
        }
        #expect(throws: App.RepeatedHeader.self) {
            try App.headers([("Host", "localhost"), ("Host", "localhost")])
        }
    }

    @Test func twoPeopleInOneHeaderAreRefused() async {
        let (app, _) = makeApp()
        #expect(await app.handle(post(initialize, user: "alex, sam")).statusCode == 403)
    }
}

@Suite struct ConfigReloadTests {
    let config = Config(timeZone: "Europe/Amsterdam", users: ["alex": alex])

    @Test func aMissingOrBrokenFileRefusesRequestsUntilItIsBack() async throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        try config.save(to: url)
        let file = try ConfigFile(url: url)
        let app = App(config: { try file.current() }, store: FakeStore(lists: ["Reminders"], calendars: []), token: token)
        #expect(await app.handle(post(initialize)).statusCode == 200)
        #expect(await health(app) == "ok\nconfig: ok\n")

        try FileManager.default.removeItem(at: url)
        #expect(await app.handle(post(initialize)).statusCode == 503)
        #expect(await health(app) == "ok\nconfig: not loaded\n")

        try config.save(to: url)
        #expect(await app.handle(post(initialize)).statusCode == 200)

        // A file that is not JSON at all; it is tried again on each request, also when the fix
        // keeps the same modification time.
        let stamp = Date().addingTimeInterval(10)
        try Data("{ not json".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        #expect(throws: (any Error).self) { try file.current() }
        #expect(await app.handle(post(initialize)).statusCode == 503)
        try config.save(to: url)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        #expect(try file.current() == config)
        #expect(await app.handle(post(initialize)).statusCode == 200)
    }

    @Test func aFileThatFailsValidationIsNotUsed() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        try config.save(to: url)
        let file = try ConfigFile(url: url)
        try Data(#"{"users":{}}"#.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: url.path)
        #expect(throws: (any Error).self) { try file.current() }
    }

    @Test func listsWhatChanged() {
        var wider = alex
        wider.readOnlyCalendars = ["Work", "Holidays"]
        let next = Config(port: 8791, timeZone: "Europe/Amsterdam", users: ["alex": wider, "sam": sam])
        let changes = next.changes(from: config)
        #expect(changes.contains("port 8790 -> 8791"))
        #expect(changes.contains { $0.hasPrefix("user alex readOnlyCalendars ") && $0.hasSuffix(#"-> ["Work","Holidays"]"#) })
        #expect(changes.contains { $0.hasPrefix("user sam added ") })
        #expect(changes.count == 3)
        #expect(config.changes(from: next).contains("user sam removed"))
        #expect(config.changes(from: config).isEmpty)
    }
}

@Suite struct ConfigLocationTests {
    @Test func onlyTheSupportFolder() throws {
        let support = try tempDir()
        let other = try tempDir()
        defer {
            try? FileManager.default.removeItem(at: support)
            try? FileManager.default.removeItem(at: other)
        }
        #expect(ConfigLocation.allowed(support.appendingPathComponent("config.json"), supportDir: support))
        #expect(ConfigLocation.allowed(URL(fileURLWithPath: support.path + "/x/../config.json"), supportDir: support))
        #expect(!ConfigLocation.allowed(other.appendingPathComponent("config.json"), supportDir: support))
        #expect(!ConfigLocation.allowed(support.appendingPathComponent("x/config.json"), supportDir: support))
        // A link to another folder does not count as the support folder.
        let link = support.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        #expect(!ConfigLocation.allowed(link.appendingPathComponent("config.json"), supportDir: support))
    }

    @Test func anAppBundleIsInstalled() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("Test.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        #expect(ConfigLocation.isInstalled(try #require(Bundle(url: app))))
        #expect(!ConfigLocation.isInstalled(try #require(Bundle(url: dir))))
        // The app copied to a folder without ".app" is still the app.
        let renamed = dir.appendingPathComponent("Renamed")
        try FileManager.default.createDirectory(at: renamed.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let plist = ["CFBundleIdentifier": ConfigLocation.bundleIdentifier, "CFBundleExecutable": "eventkit-mcp"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: renamed.appendingPathComponent("Contents/Info.plist"))
        #expect(ConfigLocation.isInstalled(try #require(Bundle(url: renamed))))
    }
}
