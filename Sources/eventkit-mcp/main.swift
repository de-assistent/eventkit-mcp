import EventKitMCPCore
import EventKitMCPStore
import EventKitMCPHTTP
import AppKit
import Foundation

// EventKit MCP: Apple Calendar and Reminders as an MCP server, the binary inside
// "EventKit MCP.app". Installing and the LaunchAgent are the `eventkit-mcp` command's job
// (support/eventkit-mcp); this binary only does:
//
//   [settings] [--config <path>]   the selector window (also: double-click the app); without a
//                                  config.json it starts empty and makes one for the first person
//   serve  [--config <path>]       the local MCP server (what the LaunchAgent does)
//   access                         ask macOS for access to Calendar and Reminders
//   check  [--config <path>]       show which configured lists and calendars exist
//   validate [--config <path>]     only read the config (no EventKit), for `eventkit-mcp settings`
//
// The config defaults to ~/Library/Application Support/eventkit-mcp/config.json; the installed
// app refuses a --config outside that folder.
// The bearer token is in the file "token" next to the config (see `Token`).

let supportDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/eventkit-mcp")
let defaultConfig = supportDir.appendingPathComponent("config.json")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("eventkit-mcp: \(message)\n".utf8))
    exit(1)
}

func log(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) \(message)\n".utf8))
}

/// The token lives next to the config file (by default in Application Support).
func readToken(_ args: [String]) -> String {
    let tokenFile = configURL(args).deletingLastPathComponent().appendingPathComponent("token")
    do {
        return try Token.read(file: tokenFile)
    } catch {
        fail("\(error)")
    }
}

func option(_ name: String, _ args: [String]) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return (args[i + 1] as NSString).expandingTildeInPath
}

func configURL(_ args: [String]) -> URL {
    guard let path = option("--config", args) else { return defaultConfig }
    let url = URL(fileURLWithPath: path)
    if ConfigLocation.isInstalled() && !ConfigLocation.allowed(url, supportDir: supportDir) {
        fail("the installed app only uses a config in \(supportDir.path), not \(url.path)")
    }
    return url
}

func loadConfig(_ args: [String]) -> Config {
    let url = configURL(args)
    do {
        return try Config.load(from: url)
    } catch {
        fail("cannot read \(url.path): \(error)")
    }
}

// Finder used to add a -psn_... argument; ignore anything like it.
let args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-psn") }
let command = args.first.flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "settings"

func run(_ command: String) async {
        switch command {
    case "access":
        let store = EventKitStore()
        do {
            let granted = try await store.requestAccess()
            print("Reminders: \(granted.reminders ? "allowed" : "NOT allowed")")
            print("Calendar:  \(granted.calendar ? "allowed" : "NOT allowed")")
            if !(granted.reminders && granted.calendar) {
                print("Allow it in System Settings > Privacy & Security > Calendars / Reminders (full access).")
                exit(1)
            }
            // `eventkit-mcp install` requires this line; `open` does not pass on an exit status.
            print("ACCESS OK")
        } catch {
            fail("asking for access failed: \(error)")
        }

    case "check":
        let config = loadConfig(args)
        let store = EventKitStore()
        do {
            let catalog = Catalog(calendars: try await store.calendars(), lists: try await store.reminderLists())
            let report = checkReport(config, catalog)
            print(report.text)
            // `eventkit-mcp install` requires one of these lines; `open` does not pass on an exit
            // status. With warnings it still installs: the service leaves those entries out.
            print(report.ok ? "CHECK OK" : "CHECK WARNINGS")
            exit(report.ok ? 0 : 1)
        } catch {
            fail("\(error)")
        }

    case "validate":
        let config = loadConfig(args)
        print("config.json is valid: \(config.users.keys.sorted().joined(separator: ", "))")

    case "serve":
        let file: ConfigFile
        do {
            file = try ConfigFile(url: configURL(args))
        } catch {
            fail("cannot read \(configURL(args).path): \(error)")
        }
        let config: Config
        do {
            config = try file.current()
        } catch {
            fail("cannot read \(file.url.path): \(error)")
        }
        let store = EventKitStore()
        Task { await store.keepSyncing() }
        let app = App(config: { try file.current() }, store: store, token: readToken(args))
        let server = HTTPServer(host: config.host, port: config.port, app: app, log: log)
        log("listening on http://\(config.host):\(config.port)\(App.endpoint) for \(config.users.keys.sorted().joined(separator: ", "))")
        do {
            try await server.run()
        } catch {
            fail("server stopped: \(error)")
        }

    default:
        fail("unknown command \(command); use settings, serve, access, check or validate")
    }
}

// The selector runs the AppKit/SwiftUI run loop on the main thread itself, so it must not start
// from inside an async task (that would keep the main actor busy and stall every `.task`).
// The other commands are async and run in a Task while the main queue is served.
if command == "settings" {
    // Without config.json the window opens empty and invites adding the first person; the file is
    // made when that person is saved. One that is there but does not load is refused, as before:
    // the window cannot show who is in it.
    let config = FileManager.default.fileExists(atPath: configURL(args).path) ? loadConfig(args) : Config(users: [:])
    let model: SettingsModel
    if let path = option("--catalog", args) {
        // A fixed list of calendars and lists (JSON), for layout snapshots without EventKit.
        do {
            let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            model = SettingsModel(url: configURL(args), config: config, catalog: catalog)
        } catch {
            fail("cannot read \(path): \(error)")
        }
    } else {
        model = SettingsModel(url: configURL(args), config: config, store: EventKitStore())
    }
    if let person = option("--person", args) { model.person = person.lowercased() }
    selectorModel = model
    selectorSnapshot = option("--snapshot", args).map(URL.init(fileURLWithPath:))
    // For snapshots in both looks: --appearance light|dark (default: the system's).
    switch option("--appearance", args) {
    case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
    case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    default: break
    }
    SelectorApp.main()
    exit(0)
}

Task {
    await run(command)
    exit(0)
}
dispatchMain()
