import Foundation
import Testing

/// The texts of the settings window: support/en.lproj and support/nl.lproj against each other,
/// and against the literals in Sources/eventkit-mcp/Settings.swift. The window is not in a target
/// these tests can import, so its source is read as text.
@Suite struct LocalizationTests {
    /// Texts whose Dutch is the same as the English on purpose. Any other Dutch value that equals
    /// its key is a text that was not translated.
    static let sameInBothLanguages: Set<String> = []

    /// Literals in Settings.swift that look like a text but are never shown, so have no key.
    static let notShown: Set<String> = [
        "Subscribed Calendars", // the name macOS gives an account; matched, then shown translated
        "snapshot: the window gave no image\n", // for the developer, on standard error
    ]

    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func strings(_ language: String, _ table: String = "Localizable") throws -> [String: String] {
        let url = root.appendingPathComponent("support/\(language).lproj/\(table).strings")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try #require(plist as? [String: String], "\(url.path) is not a strings file")
    }

    /// The keys in the order of the file, duplicates included: reading the file as a property
    /// list keeps only the last of two equal keys.
    static func keysAsWritten(_ language: String) throws -> [String] {
        let url = root.appendingPathComponent("support/\(language).lproj/Localizable.strings")
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("\""), let end = line.range(of: "\" = ") else { return nil }
            return String(line[line.index(after: line.startIndex)..<end.lowerBound])
        }
    }

    /// The format specifiers in a text, in order: a translation needs the same ones.
    static func placeholders(_ text: String) -> [String] {
        let regex = /%(\d+\$)?(@|lld|ld|d)/
        return text.matches(of: regex).map { String($0.output.2) }
    }

    @Test func bothLanguagesHaveTheSameTexts() throws {
        let english = try Self.strings("en")
        let dutch = try Self.strings("nl")
        #expect(Set(english.keys) == Set(dutch.keys), "only in en: \(Set(english.keys).subtracting(dutch.keys).sorted()); only in nl: \(Set(dutch.keys).subtracting(english.keys).sorted())")
        for language in ["en", "nl"] {
            let keys = try Self.keysAsWritten(language)
            let duplicates = Dictionary(grouping: keys, by: { $0 }).filter { $1.count > 1 }.keys.sorted()
            #expect(duplicates.isEmpty, "\(language): keys more than once: \(duplicates)")
        }
        for (key, value) in english {
            #expect(value == key, "en: \"\(key)\" should map to itself, not to \"\(value)\"")
        }
        for (key, value) in dutch {
            #expect(!value.trimmingCharacters(in: .whitespaces).isEmpty, "nl: \"\(key)\" has no text")
            #expect(value != key || Self.sameInBothLanguages.contains(key), "nl: \"\(key)\" is not translated")
            #expect(Self.placeholders(value) == Self.placeholders(key), "nl: \"\(key)\" needs the placeholders \(Self.placeholders(key))")
        }
    }

    @Test func dutchAccessReasonsMatchInfoPlist() throws {
        let url = Self.root.appendingPathComponent("support/Info.plist")
        let info = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        let dutch = try Self.strings("nl", "InfoPlist")
        for key in ["NSCalendarsFullAccessUsageDescription", "NSRemindersFullAccessUsageDescription"] {
            #expect(info[key] is String, "Info.plist has no \(key)")
            #expect(dutch[key].map { !$0.isEmpty } == true, "nl InfoPlist.strings has no \(key)")
        }
        #expect(info["CFBundleDevelopmentRegion"] as? String == "en")
    }

    @Test func settingsWindowUsesExactlyTheseTexts() throws {
        let source = try String(contentsOf: Self.root.appendingPathComponent("Sources/eventkit-mcp/Settings.swift"), encoding: .utf8)
        let literals = SwiftLiterals.scan(source)
        let texts = Set(literals.map(\.text))
        let keys = Set(try Self.strings("en").keys)

        let unused = keys.subtracting(texts).sorted()
        #expect(unused.isEmpty, "keys no literal in Settings.swift has: \(unused)")

        let shown = literals.filter { $0.looksShown && !Self.notShown.contains($0.text) }
        let missing = Set(shown.map(\.text)).subtracting(keys).sorted()
        #expect(missing.isEmpty, "texts in Settings.swift without a key in the strings files: \(missing)")

        // `cond ? "a" : "b"` is a String, not a LocalizedStringKey: SwiftUI shows it untranslated.
        let branches = shown.filter(\.isTernaryBranch).map(\.text)
        #expect(branches.isEmpty, "use String(localized:) or Text(\"…\") in each branch of: \(branches)")
    }

    @Test func scannerReadsInterpolationsAndSkipsComments() {
        let literals = SwiftLiterals.scan("""
            // "not this"
            Text("Calendars in \\(name(for: "inner")), \\"quoted\\"") /* "nor this" */
            .help(a ? "Yes" : "No")
            """)
        #expect(literals.map(\.text) == ["inner", "Calendars in %@, \"quoted\"", "Yes", "No"])
        #expect(literals.map(\.isTernaryBranch) == [false, false, true, true])
    }
}

/// The string literals in Swift source, with each interpolation as %@ (what SwiftUI and
/// String(localized:) make of a String; this file interpolates nothing else into a text). A
/// simple scanner: it knows comments, escapes and nested interpolations, not raw or multi-line
/// strings, which Settings.swift does not use for texts.
struct SwiftLiterals {
    struct Literal {
        var text: String
        /// Directly after `?`, or after a `:` that belongs to one: a branch of a ternary.
        var isTernaryBranch: Bool

        /// Has letters and is not a symbol name, an id or a path ("person.badge.plus", "access",
        /// "calendars/%@").
        var looksShown: Bool {
            text.contains(where: \.isLetter) && text.wholeMatch(of: /[a-z0-9.\/%@]+/) == nil
        }
    }

    private let chars: [Character]
    private var i = 0
    private var found: [Literal] = []

    static func scan(_ source: String) -> [Literal] {
        var scanner = SwiftLiterals(chars: Array(source))
        scanner.code(untilParen: false)
        return scanner.found
    }

    private init(chars: [Character]) { self.chars = chars }

    private func peek(_ offset: Int = 0) -> Character? {
        i + offset < chars.count ? chars[i + offset] : nil
    }

    /// Code, up to the `)` that closes an interpolation when `untilParen`.
    private mutating func code(untilParen: Bool) {
        var depth = 0
        while let c = peek() {
            if c == "/" && peek(1) == "/" {
                while let d = peek(), d != "\n" { i += 1 }
            } else if c == "/" && peek(1) == "*" {
                i += 2
                while peek() != nil && !(peek() == "*" && peek(1) == "/") { i += 1 }
                i += 2
            } else if c == "\"" {
                let branch = ternaryBefore(i)
                i += 1
                let text = string()
                found.append(Literal(text: text, isTernaryBranch: branch))
            } else if c == "(" {
                depth += 1
                i += 1
            } else if c == ")" {
                if untilParen && depth == 0 { i += 1; return }
                depth -= 1
                i += 1
            } else {
                i += 1
            }
        }
    }

    /// The rest of a literal whose opening quote was read.
    private mutating func string() -> String {
        var text = ""
        var inner: [Literal] = []
        while let c = peek() {
            i += 1
            switch c {
            case "\"":
                // Literals inside an interpolation come after the one around them.
                found.append(contentsOf: inner)
                return text
            case "\\":
                guard let e = peek() else { return text }
                i += 1
                switch e {
                case "(":
                    let outer = found
                    found = []
                    code(untilParen: true)
                    inner += found
                    found = outer
                    text += "%@"
                case "n": text += "\n"
                case "t": text += "\t"
                default: text.append(e)
                }
            default:
                text.append(c)
            }
        }
        return text
    }

    /// Whether the literal at `index` is a branch of a ternary: right after `?`, or after a `:`
    /// with a space or the start of the line before it. The colon of an argument label
    /// (`localized: "…"`) follows the label directly, so it does not count.
    private func ternaryBefore(_ index: Int) -> Bool {
        var j = index - 1
        while j >= 0, chars[j] == " " { j -= 1 }
        guard j >= 0 else { return false }
        if chars[j] == "?" { return true }
        return chars[j] == ":" && (j == 0 || chars[j - 1] == " " || chars[j - 1] == "\n")
    }
}
