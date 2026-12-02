import Foundation

extension Config {
    /// What differs from `old`, one line per changed setting or person, for the log when
    /// config.json is reloaded. Worked out from the encoded JSON, so it covers every key that
    /// `Config` and `UserScope` write.
    public func changes(from old: Config) -> [String] {
        let before = Self.fields(old)
        let after = Self.fields(self)
        var lines: [String] = []
        for key in Set(before.keys).union(after.keys).sorted() where key != "users" {
            let (a, b) = (Self.text(before[key]), Self.text(after[key]))
            if a != b { lines.append("\(key) \(a) -> \(b)") }
        }
        let oldUsers = before["users"] as? [String: Any] ?? [:]
        let newUsers = after["users"] as? [String: Any] ?? [:]
        for id in Set(oldUsers.keys).union(newUsers.keys).sorted() {
            switch (oldUsers[id] as? [String: Any], newUsers[id] as? [String: Any]) {
            case (nil, let added?):
                lines.append("user \(id) added \(Self.text(added))")
            case (_?, nil):
                lines.append("user \(id) removed")
            case (let a?, let b?):
                for key in Set(a.keys).union(b.keys).sorted() {
                    let (x, y) = (Self.text(a[key]), Self.text(b[key]))
                    if x != y { lines.append("user \(id) \(key) \(x) -> \(y)") }
                }
            case (nil, nil):
                break
            }
        }
        return lines
    }

    private static func fields(_ config: Config) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(config),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return object
    }

    private static func text(_ value: Any?) -> String {
        guard let value else { return "(none)" }
        guard let data = try? JSONSerialization.data(
            withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }
}
