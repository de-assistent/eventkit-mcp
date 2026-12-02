import Foundation

/// Reads and writes the dates the tools exchange with the model.
///
/// In: `2026-12-05` (a day), `2026-12-05T10:00` or `2026-12-05T10:00:00` (local time), or an
/// ISO 8601 time with `Z` or an offset, with or without seconds.
/// Out: `2026-12-05` for a day, `2026-12-05T10:00:00+01:00` for a time, plus the Dutch
/// weekday, because models get weekdays wrong when they work them out themselves.
public struct Dates: Sendable {
    public let timeZone: TimeZone

    public init(timeZone: TimeZone) {
        self.timeZone = timeZone
    }

    public var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return cal
    }

    public enum Parsed: Equatable {
        case day(Date)  // start of that day, local
        case time(Date)

        public var date: Date {
            switch self {
            case .day(let d), .time(let d): d
            }
        }

        public var isDay: Bool {
            if case .day = self { return true }
            return false
        }
    }

    public func parse(_ text: String) -> Parsed? {
        let s = text.trimmingCharacters(in: .whitespaces)
        if let day = parseDay(s) { return .day(day) }
        guard s.prefix(4).allSatisfy(\.isASCII), s.prefix(4).allSatisfy(\.isNumber) else { return nil }

        if s.count >= 16 {
            let iso = ISO8601DateFormatter()
            for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
                iso.formatOptions = options
                if let d = iso.date(from: s) ?? iso.date(from: Self.withSeconds(s)) { return .time(d) }
            }
        }

        // Local time without an offset; also accept a space instead of the T.
        guard case .time(let d)? = local(s) else { return nil }
        return .time(d)
    }

    /// Why `parse` could not read a text, for the model.
    public func problem(_ text: String) -> String {
        let s = text.trimmingCharacters(in: .whitespaces)
        if case .gap? = local(s) {
            return "\"\(text)\" does not exist in \(timeZone.identifier): the clocks move forward then; use a time an hour later"
        }
        return "Cannot read the date \"\(text)\""
    }

    private enum Local {
        case time(Date)
        /// A local time that the change to daylight saving time skips.
        case gap
    }

    /// `2026-12-05T10:00` or `2026-12-05T10:00:00` (or with a space), in `timeZone`. The year
    /// has four digits and every field is checked, so `26-12-05T10:00` is not the year 26. The
    /// other fields may miss their leading zero (`2026-12-5T9:00`), as they could before.
    private func local(_ s: String) -> Local? {
        let text = s.replacingOccurrences(of: " ", with: "T")
        let parts = text.split(separator: "T", omittingEmptySubsequences: false)
        guard parts.count == 2, let day = parseDayComponents(String(parts[0]), padded: false) else { return nil }
        let time = parts[1].split(separator: ":", omittingEmptySubsequences: false)
        guard time.count == 2 || time.count == 3, time.allSatisfy(Self.isShortNumber),
            let hour = Int(time[0]), let minute = Int(time[1]), hour < 24, minute < 60
        else { return nil }
        let second = time.count == 3 ? Int(time[2]) : 0
        guard let second, second < 60 else { return nil }
        let comps = DateComponents(
            year: day.year, month: day.month, day: day.day, hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: comps) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard back.day == day.day, back.hour == hour, back.minute == minute else { return .gap }
        return .time(date)
    }

    /// `2026-12-05T10:00+01:00` or `...Z` with `:00` seconds put in, as ISO8601DateFormatter needs.
    private static func withSeconds(_ s: String) -> String {
        guard s.count > 16 else { return s }
        let i = s.index(s.startIndex, offsetBy: 16)
        guard s[s.index(before: i)].isNumber, s[i] == "Z" || s[i] == "+" || s[i] == "-" else { return s }
        return String(s[..<i]) + ":00" + String(s[i...])
    }

    /// One or two ASCII digits, without a sign.
    private static func isShortNumber(_ s: Substring) -> Bool {
        (1...2).contains(s.count) && s.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private func parseDay(_ s: String) -> Date? {
        guard let c = parseDayComponents(s, padded: true) else { return nil }
        return calendar.date(from: DateComponents(year: c.year, month: c.month, day: c.day))
    }

    /// A day as `yyyy-MM-dd` with four digits for the year, that the calendar has. Unless
    /// `padded`, the month and the day may have one digit.
    private func parseDayComponents(_ s: String, padded: Bool) -> (year: Int, month: Int, day: Int)? {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
            Self.isShortNumber(parts[1]), Self.isShortNumber(parts[2]),
            !padded || (parts[1].count == 2 && parts[2].count == 2),
            let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2])
        else { return nil }
        guard let date = calendar.date(from: DateComponents(year: y, month: m, day: d)),
            calendar.component(.day, from: date) == d, calendar.component(.month, from: date) == m
        else { return nil }
        return (y, m, d)
    }

    public func formatDay(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    public func formatTime(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    public func weekday(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "nl_NL")
        f.timeZone = timeZone
        f.dateFormat = "EEEE"
        return f.string(from: date)
    }

    public func startOfDay(_ date: Date) -> Date {
        calendar.startOfDay(for: date)
    }

    /// The same time of day, `days` days later. For the start of a later day, use
    /// `startOfDay(_:after:)`: this keeps the time, also where it is not the start of that day.
    public func addDays(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: date)!
    }

    /// The start of the day `days` days after the day `date` falls on. Built from that day
    /// itself, not by adding days to a start of a day: where the clocks move to daylight saving
    /// time at midnight (America/Havana, for one), that day starts at 01:00, and adding days to
    /// it would keep the 01:00 on days that start at 00:00. The end the tools give an all-day
    /// event is made with this.
    public func startOfDay(_ days: Int, after date: Date) -> Date {
        calendar.startOfDay(for: addDays(days, to: noon(date)))
    }

    /// Whole days from the day `start` falls on to the day `end` falls on, counted with the
    /// calendar: a day with a daylight-saving change still counts as one day although it is 23
    /// or 25 hours long, or starts at 01:00.
    public func days(from start: Date, to end: Date) -> Int {
        calendar.dateComponents([.day], from: noon(start), to: noon(end)).day!
    }

    /// Noon on the day `date` falls on: a time every day has once.
    private func noon(_ date: Date) -> Date {
        calendar.date(bySettingHour: 12, minute: 0, second: 0, of: calendar.startOfDay(for: date))!
    }
}
