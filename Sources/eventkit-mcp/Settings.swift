import AppKit
import EventKitMCPCore
import EventKitMCPStore
import SwiftUI

// The selector: the window in which you pick, per person, which calendars and reminder lists
// the assistant may use. It opens when the app starts without arguments (double-click in Finder,
// or over Screen Sharing).
//
// The texts are in English, with a Dutch localization in support/nl.lproj; the app's bundle picks
// the one that matches the language of macOS. The key of each text is the English text itself, so
// a build outside the app bundle (no .lproj folders) simply shows English. Texts made in the
// model are localized with String(localized:); the views' literals are LocalizedStringKeys.
//
// Built from standard SwiftUI parts on purpose, following Apple's Human Interface Guidelines:
// the system draws the title bar, the toolbar and its segmented control in Liquid Glass, and
// the content (a grouped form) stays on the content layer without glass of its own. Changes
// apply at once, like macOS settings: there is no Save button. The running service reads
// config.json again on its next request.

@MainActor
final class SettingsModel: ObservableObject {
    /// A person added in the window who has no calendar or list yet. A config needs at least one
    /// per person (see `Config.validate`), so they live only here until one is chosen; then they
    /// are written. Closing the window drops them.
    struct Draft {
        var id: String
        var scope: UserScope
    }

    let url: URL
    private let store: EventKitStore?
    @Published private(set) var catalog = Catalog(calendars: [], lists: [])
    /// False until the calendars and lists are read (after macOS granted access).
    @Published private(set) var loaded = false
    /// Set when the calendars and lists could not be read.
    @Published private(set) var loadProblem: String?
    /// Empty when there is no config.json yet: the window then invites adding the first person.
    @Published private(set) var config: Config {
        didSet {
            // The id of the person being added is in config.json by now (added by hand while the
            // window was open): the saved person is the one to show, so the draft goes. Otherwise
            // the id would be in the window twice.
            if let draft, config.users[draft.id] != nil { self.draft = nil }
        }
    }
    @Published private(set) var draft: Draft?
    @Published var person: String
    @Published private(set) var savedAt: Date?
    /// Set when the last change could not be saved; the previous config then stays in use.
    @Published private(set) var problem: String?
    /// Also show accounts nobody uses (progressive disclosure). Kept here rather than in
    /// @State, which is a macro the Command Line Tools cannot expand; so is the rest below.
    @Published var showAllAccounts = false

    // The sheets and the confirmation, and what is typed in them.
    @Published var adding = false
    @Published private(set) var newName = ""
    @Published private(set) var newID = ""
    /// The id was typed rather than suggested from the name: a later name no longer replaces it.
    private var idTyped = false
    @Published var renaming = false
    @Published var renameText = ""
    @Published var confirmingRemoval = false

    init(url: URL, config: Config, store: EventKitStore) {
        self.url = url
        self.config = config
        self.store = store
        person = config.users.keys.sorted().first ?? ""
    }

    /// With a fixed catalog instead of EventKit: for snapshots of the layout, without asking
    /// macOS for access.
    init(url: URL, config: Config, catalog: Catalog) {
        self.url = url
        self.config = config
        self.store = nil
        self.catalog = catalog
        loaded = true
        person = config.users.keys.sorted().first ?? ""
    }

    /// Asks macOS for access (the first time) and reads the calendars and lists.
    func load() async {
        guard let store, !loaded else { return }
        do {
            _ = try? await store.requestAccess()
            catalog = Catalog(calendars: try await store.calendars(), lists: try await store.reminderLists())
            loaded = true
        } catch {
            loadProblem = "\(error)"
        }
    }

    /// The people in config.json by id, then the one being added.
    var people: [(id: String, name: String)] {
        config.users.keys.sorted().map { ($0, config.users[$0]!.name) } + (draft.map { [($0.id, $0.scope.name)] } ?? [])
    }

    /// The chosen person is not saved yet.
    var isDraft: Bool { draft != nil && draft?.id == person }

    var personName: String { isDraft ? draft!.scope.name : config.users[person]?.name ?? person }

    func selection(of id: String) -> Selection {
        if let draft, draft.id == id { return Selection(draft.scope, catalog: catalog) }
        return Selection(config.users[id] ?? UserScope(name: id, reminderLists: [], calendars: []), catalog: catalog)
    }

    var selection: Selection { selection(of: person) }

    /// The names the window shows, by identifier: unique on this Mac.
    var calendarNames: [String: String] { CalendarInfo.names(catalog.calendars) }
    var listNames: [String: String] { CalendarInfo.names(catalog.lists) }

    /// Everyone's selection, for which accounts to show.
    var selections: [Selection] { people.map { selection(of: $0.id) } }

    /// Changes this person's selection and saves at once, and only theirs (see `Selection.update`);
    /// afterwards the window shows what is in the file, also for the other people. A draft is
    /// saved once something is chosen for them.
    func update(_ change: (inout Selection) -> Void) {
        if isDraft, let draft {
            do {
                switch try Selection.update(draft: draft.id, draft.scope, at: url, catalog: catalog, change) {
                case .draft(let scope):
                    self.draft?.scope = scope
                case .saved(let config):
                    self.config = config
                    self.draft = nil
                    savedAt = Date()
                }
                problem = nil
            } catch {
                problem = String(localized: "\(draft.scope.name) is not saved: \(describe(error))")
            }
            return
        }
        do {
            config = try Selection.update(user: person, at: url, catalog: catalog, change)
            savedAt = Date()
            problem = nil
        } catch let nothing as Selection.NothingChosen {
            problem = String(localized: "Choose at least one calendar or list for \(nothing.name). Until then, the previous choice stays in effect.")
        } catch {
            problem = String(localized: "Not saved: \(describe(error)). The previous choice stays in effect.")
        }
    }

    // MARK: Adding, renaming and removing people

    func startAdding() {
        newName = ""
        newID = ""
        idTyped = false
        adding = true
    }

    /// The id follows the name until it is typed itself.
    func setNewName(_ name: String) {
        newName = name
        if !idTyped { newID = People.suggestedID(for: name) }
    }

    func setNewID(_ id: String) {
        newID = id
        idTyped = id != People.suggestedID(for: newName)
    }

    /// Why the person in the add sheet cannot be added yet, or nil. Checked against the people
    /// the window knows; `Config.add` checks the file again when they are saved.
    var addProblem: People.Problem? {
        People.problem(name: newName, id: newID, taken: people.map(\.id))
    }

    /// Adds the person as a draft and shows them: they are written once something is chosen.
    func add() {
        guard addProblem == nil else { return }
        let id = People.cleanID(newID)
        draft = Draft(id: id, scope: UserScope(name: People.cleanName(newName), reminderLists: [], calendars: []))
        person = id
        problem = nil
        adding = false
    }

    func startRenaming() {
        renameText = personName
        renaming = true
    }

    func rename() {
        renaming = false
        if isDraft {
            guard !People.cleanName(renameText).isEmpty else { return }
            draft?.scope.name = People.cleanName(renameText)
            return
        }
        do {
            config = try Config.rename(user: person, to: renameText, at: url)
            savedAt = Date()
            problem = nil
        } catch {
            problem = String(localized: "Name not changed: \(describe(error))")
        }
    }

    /// A draft goes at once (nothing of them is saved); a saved person after a confirmation,
    /// unless they are the only one.
    func askToRemove() {
        if isDraft {
            draft = nil
            person = config.users.keys.sorted().first ?? ""
            problem = nil
        } else if config.users.count == 1 {
            problem = describe(People.Problem.lastPerson(person))
        } else {
            confirmingRemoval = true
        }
    }

    func remove() {
        do {
            config = try Config.remove(user: person, at: url)
            person = config.users.keys.sorted().first ?? draft?.id ?? ""
            savedAt = Date()
            problem = nil
        } catch {
            problem = String(localized: "Not removed: \(describe(error))")
        }
    }

    /// A reason, in the window's language, for the rules of `People`; other errors as they are
    /// (the core's errors are in English).
    func describe(_ error: Error) -> String {
        guard let problem = error as? People.Problem else { return "\(error)" }
        switch problem {
        case .emptyName: return String(localized: "enter a name")
        case .emptyID: return String(localized: "enter an ID")
        case .invalidID: return String(localized: "only letters without accents, digits, -, _ and . can be in an ID")
        case .takenID(let id): return String(localized: "the ID \(id) is already in use")
        case .lastPerson(let id):
            let name = config.users[id]?.name ?? id
            return String(localized: "\(name) is the only person. Without people the service refuses every request; add someone else first.")
        }
    }

    /// The title bar's subtitle.
    var status: String {
        if problem != nil { return String(localized: "Not saved") }
        if isDraft { return String(localized: "Not saved yet") }
        guard let savedAt else { return String(localized: "Changes apply immediately") }
        return String(localized: "Saved at \(savedAt.formatted(date: .omitted, time: .shortened))")
    }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Group {
            if model.people.isEmpty {
                // The first start, without config.json.
                ContentUnavailableView {
                    Label("No one added yet", systemImage: "person.2")
                } description: {
                    Text("Add the people for whom your assistant may use calendars and reminders, and choose which ones for each person. config.json is created as soon as the first person has a calendar or list.")
                } actions: {
                    Button("Add person…") { model.startAdding() }
                }
            } else if model.loaded {
                form
            } else if let problem = model.loadProblem {
                ContentUnavailableView {
                    Label("No access", systemImage: "lock")
                } description: {
                    Text(problem)
                }
            } else {
                ProgressView("Reading calendars and lists…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 480, idealWidth: 560, minHeight: 420, idealHeight: 680)
        .navigationTitle("Access")
        .navigationSubtitle(model.people.isEmpty ? String(localized: "No one added yet") : model.status)
        .toolbar {
            if !model.people.isEmpty {
                ToolbarItem(placement: .principal) {
                    Picker("Person", selection: $model.person) {
                        ForEach(model.people, id: \.id) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .help("Who you are setting access for")
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.startAdding()
                } label: {
                    Label("Add person", systemImage: "person.badge.plus")
                }
                // String(localized:) on both sides: a choice between two literals would otherwise
                // be read as a plain String and not be translated.
                .help(model.draft == nil
                    ? String(localized: "Add person")
                    : String(localized: "First choose something for \(model.draft!.scope.name), or discard that draft"))
                .disabled(model.draft != nil)
                if !model.people.isEmpty {
                    Menu {
                        Button("Rename…") { model.startRenaming() }
                        Divider()
                        Button(model.isDraft ? String(localized: "Discard draft") : String(localized: "Remove \(model.personName)…"), role: .destructive) {
                            model.askToRemove()
                        }
                    } label: {
                        Label("Person", systemImage: "person.crop.circle")
                    }
                    .help("Rename \(model.personName) or remove \(model.personName)")
                }
            }
        }
        .sheet(isPresented: $model.adding) { AddPersonSheet(model: model) }
        .sheet(isPresented: $model.renaming) { RenamePersonSheet(model: model) }
        .alert("Remove \(model.personName)?", isPresented: $model.confirmingRemoval) {
            Button("Remove", role: .destructive) { model.remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(model.personName) and the chosen calendars and lists are removed from config.json. After that, your assistant can no longer do anything for \(model.personName).")
        }
        .task { await model.load() }
    }

    private var form: some View {
        Form {
            if let problem = model.problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            if model.isDraft {
                Section {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(model.personName) is not saved yet")
                            Text("Choose at least one calendar or reminder list below; then \(model.personName) is saved, with the ID \(model.person). If you close the window before that, \(model.personName) is dropped.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                    }
                }
            }
            let unresolved = model.selection.unresolved
            if !unresolved.isEmpty {
                Section {
                    ForEach(unresolved, id: \.self) { entry in
                        HStack {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: "\(kind(entry.kind)) \(entry.ref.description)")
                                    (entry.ambiguous
                                        ? Text("More than one has this name, so none of them is used. Choose the right one below, then remove this one.")
                                        : Text("Not found on this Mac. Kept in case the account comes back."))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                            }
                            Spacer()
                            Button("Remove") { model.update { $0.remove(entry) } }
                                .help("Remove this from the choice for \(model.personName)")
                        }
                    }
                }
            }

            Section {
                defaultPickers
            } header: {
                Text("New events and reminders")
            } footer: {
                Text("Your assistant puts new items here when \(model.personName) does not name a calendar or list.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Distinct ids for the calendar and the list sections: both are per account, and two
            // sections with the same id in one form make SwiftUI mix up their rows.
            ForEach(visible(model.catalog.calendars).map { "calendars/\($0)" }, id: \.self) { key in
                let account = String(key.dropFirst("calendars/".count))
                Section("Calendars in \(displayName(account))") {
                    ForEach(Catalog.items(model.catalog.calendars, in: account), id: \.id) { calendar in
                        calendarRow(calendar)
                    }
                }
            }

            ForEach(visible(model.catalog.lists).map { "lists/\($0)" }, id: \.self) { key in
                let account = String(key.dropFirst("lists/".count))
                Section("Reminders in \(displayName(account))") {
                    ForEach(Catalog.items(model.catalog.lists, in: account), id: \.id) { list in
                        Toggle(model.listNames[list.id] ?? list.title, isOn: listOn(list.id))
                            .toggleStyle(.checkbox)
                    }
                }
            }

            let others = otherAccounts
            if !others.isEmpty || model.showAllAccounts {
                Section {
                    Toggle("Show other accounts", isOn: $model.showAllAccounts)
                } footer: {
                    (model.showAllAccounts
                        ? Text("Accounts nobody uses are at the bottom.")
                        : Text("Not shown because nobody uses them: \(others.map(displayName).joined(separator: ", "))."))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var defaultPickers: some View {
        // A default this Mac does not have right now (or whose name more than one has) stays the
        // default; it shows as such.
        let selection = model.selection
        let writable = selection.writableCalendars
        Picker("Calendar", selection: defaultCalendar) {
            if let missing = selection.missingDefaultCalendar {
                Text(unusableDefault(missing, .calendar, selection)).tag(String?.none)
            } else if writable.isEmpty {
                Text("No writable calendar").tag(String?.none)
            }
            ForEach(writable, id: \.self) { Text(model.calendarNames[$0] ?? $0).tag(String?.some($0)) }
        }
        .disabled(writable.isEmpty)

        let lists = selection.chosenLists
        Picker("Reminder list", selection: defaultList) {
            if let missing = selection.missingDefaultList {
                Text(unusableDefault(missing, .reminderList, selection)).tag(String?.none)
            } else if lists.isEmpty {
                Text("No list chosen").tag(String?.none)
            }
            ForEach(lists, id: \.self) { Text(model.listNames[$0] ?? $0).tag(String?.some($0)) }
        }
        .disabled(lists.isEmpty)
    }

    /// A default that is not exactly one calendar or list on this Mac, with the reason.
    private func unusableDefault(_ ref: CalendarRef, _ kind: Selection.Kind, _ selection: Selection) -> String {
        let ambiguous = selection.unresolved.contains { $0.kind == kind && $0.ref == ref && $0.ambiguous }
        return ambiguous
            ? String(localized: "\(ref.description) (more than one with this name)")
            : String(localized: "\(ref.description) (not found)")
    }

    private func calendarRow(_ calendar: CalendarInfo) -> some View {
        let name = model.calendarNames[calendar.id] ?? calendar.title
        return Picker(selection: access(calendar.id)) {
            Text("No access").tag(Selection.Access.none)
            Text("Read").tag(Selection.Access.read)
            if calendar.writable { Text("Read and write").tag(Selection.Access.write) }
        } label: {
            if calendar.writable {
                Text(name)
            } else {
                // Said in words, not only with the lock, so it is clear without colour or icons.
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    Label("Read-only", systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func kind(_ kind: Selection.Kind) -> String {
        switch kind {
        case .calendar: String(localized: "Calendar")
        case .readOnlyCalendar: String(localized: "Calendar (read)")
        case .reminderList: String(localized: "Reminder list")
        }
    }

    // MARK: Which accounts to show

    /// macOS names some accounts in English whatever its language; they get the window's
    /// language. The rest are the names people gave them.
    private func displayName(_ account: String) -> String {
        switch account {
        case "Other": String(localized: "Other")
        case "Subscribed Calendars": String(localized: "Subscriptions")
        default: account
        }
    }

    /// iCloud, and any account someone uses, always; the rest only on request (see
    /// `Catalog.shownAccounts`).
    private func visible(_ items: [CalendarInfo]) -> [String] {
        model.catalog.shownAccounts(items, all: model.showAllAccounts, people: model.selections)
    }

    private var otherAccounts: [String] { model.catalog.unusedAccounts(by: model.selections) }

    // MARK: Bindings

    private func access(_ calendar: String) -> Binding<Selection.Access> {
        Binding(
            get: { model.selection.access(calendar) },
            set: { value in model.update { $0.setAccess(value, calendar: calendar) } })
    }

    private func listOn(_ list: String) -> Binding<Bool> {
        Binding(
            get: { model.selection.contains(list: list) },
            set: { on in model.update { $0.set(list: list, on: on) } })
    }

    private var defaultCalendar: Binding<String?> {
        Binding(
            get: { model.selection.defaultCalendar },
            set: { value in if let value { model.update { $0.makeDefault(calendar: value) } } })
    }

    private var defaultList: Binding<String?> {
        Binding(
            get: { model.selection.defaultList },
            set: { value in if let value { model.update { $0.makeDefault(list: value) } } })
    }
}

// MARK: - Adding and renaming

/// Adds a person: a name, and the id the assistant sends for them, suggested from the name.
struct AddPersonSheet: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: Binding(get: { model.newName }, set: { model.setNewName($0) }), prompt: Text("For example, Sam"))
                    TextField("ID", text: Binding(get: { model.newID }, set: { model.setNewID($0) }))
                } header: {
                    Text("Add person")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        // Only about the id, and only once there is one: an empty sheet is not an error.
                        if !model.newID.isEmpty, let problem = model.addProblem, problem != .emptyName {
                            let reason = model.describe(problem)
                            Label(reason.prefix(1).uppercased() + reason.dropFirst() + ".", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        }
                        Text("The ID is what your assistant sends for this person (X-Assistent-User), so use the ID your assistant knows them by. Only letters without accents, digits, -, _ and .; it cannot be changed after adding.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.adding = false }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { model.add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.addProblem != nil)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Gives the chosen person another name; their id stays.
struct RenamePersonSheet: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $model.renameText)
                } header: {
                    Text("Rename")
                } footer: {
                    Text("The name is what this window shows. The ID, \(model.person), stays the same.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.renaming = false }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { model.rename() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(People.cleanName(model.renameText).isEmpty)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 400)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - The app

/// Handed to `SelectorApp` before it starts; SwiftUI creates the app itself.
@MainActor var selectorModel: SettingsModel!
/// When set: draw the window into this PNG and quit (for checking the layout).
@MainActor var selectorSnapshot: URL?

final class SelectorDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct SelectorApp: SwiftUI.App {
    @NSApplicationDelegateAdaptor(SelectorDelegate.self) private var delegate
    @ObservedObject private var model: SettingsModel

    @MainActor init() {
        _model = ObservedObject(wrappedValue: selectorModel)
    }

    var body: some Scene {
        Window("Access", id: "access") {
            SettingsView(model: model)
                .task {
                    if let url = selectorSnapshot {
                        await model.load()
                        await snapshot(to: url)
                    }
                }
        }
        .defaultSize(width: 560, height: 680)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .commands {
            // The app has no menu bar (LSUIElement in Info.plist); this menu only gives the
            // people their ⌘1, ⌘2, … shortcuts.
            CommandMenu("Person") {
                ForEach(Array(model.people.enumerated()), id: \.element.id) { index, person in
                    // ⌘1 to ⌘9 only: a tenth person has no single key, and making a Character
                    // from "10" stops the app.
                    if index < 9 {
                        Button(person.name) { model.person = person.id }
                            .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    } else {
                        Button(person.name) { model.person = person.id }
                    }
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Add person…") { model.startAdding() }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(model.draft != nil)
            }
        }
    }
}

/// Waits for the window to be drawn, writes it (title bar and toolbar included) to a PNG, quits.
/// The window draws itself into the image: its frame view holds the title bar, the toolbar and
/// the content. No screen capture is involved, so macOS asks for no screen recording access.
@MainActor
func snapshot(to url: URL) async {
    try? await Task.sleep(for: .seconds(3))
    defer { NSApp.terminate(nil) }
    guard let window = NSApp.windows.first(where: { $0.isVisible }) else { return }
    guard
        let frame = window.contentView?.superview,
        let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)
    else {
        FileHandle.standardError.write(Data("snapshot: the window gave no image\n".utf8))
        return
    }
    frame.cacheDisplay(in: frame.bounds, to: image)
    try? image.representation(using: .png, properties: [:])?.write(to: url)
}
