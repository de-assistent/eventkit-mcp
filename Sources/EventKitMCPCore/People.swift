import Foundation

/// The rules for adding, renaming and removing people in the settings window, kept out of the
/// view so they can be tested. The file operations that apply them are in ConfigFile.swift.
public enum People {
    /// Why a person cannot be added, renamed or removed. The window says it in its own language.
    public enum Problem: Error, Equatable, CustomStringConvertible {
        case emptyName
        case emptyID
        /// The id has a character other than a letter, a digit, `-`, `_` or `.`.
        case invalidID(String)
        /// Someone already has this id (compared in lowercase).
        case takenID(String)
        /// Removing them would leave config.json without people, and the service then refuses
        /// every request.
        case lastPerson(String)

        public var description: String {
            switch self {
            case .emptyName: "a person needs a name"
            case .emptyID: "a person needs an id"
            case .invalidID(let id): "the id \(id) may only have letters, digits, -, _ and ."
            case .takenID(let id): "someone already has the id \(id)"
            case .lastPerson(let id): "\(id) is the only person; config.json needs at least one"
            }
        }
    }

    /// The characters an id may have. ASCII only: the id travels in the `X-Assistent-User`
    /// header, and an HTTP header has no agreed encoding for anything else.
    private static let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")

    /// The id the window suggests for a name: lowercased, without spaces. Accents are dropped
    /// and other characters an id may not have are left out, so "José Smit" becomes "josesmit".
    public static func suggestedID(for name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
        return String(folded.filter { allowed.contains($0) })
    }

    /// The name as it is saved: without spaces around it.
    public static func cleanName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The id as it is saved and looked up: in lowercase, without spaces around it.
    public static func cleanID(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Checks a name.
    public static func check(name: String) throws {
        if cleanName(name).isEmpty { throw Problem.emptyName }
    }

    /// Checks a new person's id against the ids in use (in any case).
    public static func check(id: String, taken: some Collection<String>) throws {
        let id = cleanID(id)
        if id.isEmpty { throw Problem.emptyID }
        if !id.allSatisfy({ allowed.contains($0) }) { throw Problem.invalidID(id) }
        if taken.contains(where: { $0.lowercased() == id }) { throw Problem.takenID(id) }
    }

    /// The first problem with a new person, or nil when they can be added.
    public static func problem(name: String, id: String, taken: some Collection<String>) -> Problem? {
        do {
            try check(name: name)
            try check(id: id, taken: taken)
            return nil
        } catch let problem as Problem {
            return problem
        } catch {
            return nil
        }
    }
}

extension UserScope {
    /// No calendar or list at all: such a person makes the config invalid (see `Config.validate`).
    public var isEmpty: Bool { reminderLists.isEmpty && calendars.isEmpty && readOnlyCalendars.isEmpty }
}

extension Selection {
    /// What became of a change to a person who is not in config.json yet.
    public enum DraftResult: Equatable {
        /// Still nothing chosen: the person stays in the window only, with this scope.
        case draft(UserScope)
        /// Something chosen: the person is in config.json now, which is this.
        case saved(Config)
    }

    /// Changes the selection of a person the window added but has not saved (a draft). A config
    /// needs every person to have at least one calendar or list, so the draft is written only
    /// once it has one; then it is added to config.json as the file is on disk now (see
    /// `Config.add`), which also makes the file when there is none yet.
    public static func update(
        draft id: String, _ scope: UserScope, at url: URL, catalog: Catalog, _ change: (inout Selection) -> Void
    ) throws -> DraftResult {
        var selection = Selection(scope, catalog: catalog)
        change(&selection)
        let next = selection.saved
        if next.isEmpty { return .draft(next) }
        return .saved(try Config.add(user: id, next, at: url))
    }
}
