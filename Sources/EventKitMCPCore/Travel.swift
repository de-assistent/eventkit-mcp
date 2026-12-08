import Foundation
import MCP

/// Travel time on `calendar_add_event` and `calendar_update_event`: what the arguments ask for,
/// where the travel starts, and what the result says about it.
///
/// Travel time never stops an event from being saved. When it cannot be set (no location, no
/// place to start from, no route, or a calendar that does not allow it) the event is saved
/// without it and the result says why.
struct TravelRequest: Equatable {
    enum Amount: Equatable {
        /// Work it out with Apple Maps.
        case auto
        /// Remove it.
        case none
        case minutes(Int)
    }

    var amount: Amount
    /// Start here, whatever comes before the event.
    var from: String?
    /// Start here when no earlier appointment is close enough.
    var home: String?
    var mode: TravelMode?

    /// Longest travel time that can be given, in minutes.
    static let maxMinutes = 24 * 60

    /// The request in the arguments, or `nil` when there is none.
    init?(_ args: Args) throws {
        let from = try args.string("travel_from").flatMap(Self.nonEmpty)
        let home = try args.string("travel_home").flatMap(Self.nonEmpty)
        let mode = try args.string("travel_mode").map(Self.mode)
        guard let amount = try Self.amount(args) else {
            if from != nil || home != nil || mode != nil {
                throw ToolError("`travel_from`, `travel_home` and `travel_mode` need `travel` (\"auto\" or minutes)")
            }
            return nil
        }
        self.amount = amount
        self.from = from
        self.home = home
        self.mode = mode
    }

    private static func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private static func mode(_ s: String) throws -> TravelMode {
        guard let mode = TravelMode(rawValue: s.trimmingCharacters(in: .whitespaces).lowercased()) else {
            throw ToolError("`travel_mode` must be one of: \(TravelMode.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return mode
    }

    private static func amount(_ args: Args) throws -> Amount? {
        guard let value = args.values["travel"], value != .null else { return nil }
        let problem = ToolError("`travel` must be \"auto\", \"none\" or a number of minutes (0 to \(maxMinutes))")
        let minutes: Int
        if let n = value.intValue {
            minutes = n
        } else if let d = value.doubleValue, let n = Int(exactly: d) {
            minutes = n
        } else if let s = value.stringValue?.trimmingCharacters(in: .whitespaces).lowercased() {
            switch s {
            case "auto": return .auto
            case "none", "": return Amount.none
            default:
                guard let n = Int(s) else { throw problem }
                minutes = n
            }
        } else {
            throw problem
        }
        guard (0...maxMinutes).contains(minutes) else { throw problem }
        return minutes == 0 ? Amount.none : .minutes(minutes)
    }
}

/// What to do with the travel time of one event, and what to tell about it.
struct TravelPlan: Equatable {
    enum Origin: String { case given, previousEvent = "previous_event", home }

    /// The travel time to set; `nil` with `clear` false leaves it as it is.
    var travel: Travel?
    /// Remove the travel time.
    var clear = false
    /// Why there is no travel time, when one was asked for.
    var reason: String?
    var origin: Origin?
    /// The title of the earlier appointment the travel starts from.
    var previousEvent: String?

    static func skipped(_ reason: String) -> TravelPlan { TravelPlan(reason: reason) }

    /// What the result says, given the event as it was saved.
    func report(_ saved: Event) -> Value {
        if clear { return .object(["set": .bool(false), "removed": .bool(saved.travel == nil)]) }
        guard let planned = travel else {
            var o: [String: Value] = ["set": .bool(false), "reason": .string(reason ?? "not set")]
            // On an update the event keeps the travel time it had.
            if let kept = saved.travel { o["kept_minutes"] = .int(kept.minutes) }
            return .object(o)
        }
        // What was saved, not what was planned: a calendar that does not keep travel time leaves
        // the old one, or none.
        guard let saved = saved.travel, saved.minutes == planned.minutes else {
            return .object([
                "set": .bool(false),
                "reason": .string("Apple Calendar does not allow travel time on this calendar (or on this version of macOS)"),
            ])
        }
        let travel = Travel(minutes: saved.minutes, from: saved.from ?? planned.from, mode: saved.mode ?? planned.mode)
        var o: [String: Value] = ["set": .bool(true), "minutes": .int(travel.minutes)]
        if let from = travel.from {
            o["from"] = .string(from.name)
            if let address = from.address, address != from.name { o["from_address"] = .string(address) }
        }
        if let mode = travel.mode, travel.from != nil { o["mode"] = .string(mode.rawValue) }
        if let origin { o["origin"] = .string(origin.rawValue) }
        if let previousEvent { o["previous_event"] = .string(previousEvent) }
        return .object(o)
    }
}

enum TravelRules {
    /// An earlier appointment that ended longer ago than this is not where the travel starts.
    static let window: TimeInterval = 3 * 3600
    /// A route shorter than this is the same place: no travel time.
    static let samePlaceMeters = 150.0

    /// Whole minutes for `seconds` of travel, rounded up to the next 5.
    static func minutes(_ seconds: TimeInterval) -> Int {
        max(5, Int((seconds / 300).rounded(.up)) * 5)
    }

    /// The appointment the travel to an event at `start` starts from: of `events`, the one that
    /// ends last at or before `start` and at most `window` before it, that started on the same
    /// day, has a location, and is not all-day, cancelled, declined or the event itself
    /// (`excluding`).
    static func previous(_ events: [Event], before start: Date, dayStart: Date, excluding: String?) -> Event? {
        let earliest = max(dayStart, start.addingTimeInterval(-window))
        return events.filter {
            !$0.allDay && !$0.cancelled && !$0.declined && $0.id != excluding
                && $0.start >= dayStart && $0.end <= start && $0.end >= earliest
                && !($0.location ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        .max { ($0.end, $0.start) < ($1.end, $1.start) }
    }
}

extension Tools {
    /// Works out the travel time `request` asks for, for an event at `start` with `location`.
    /// `excluding` is the id of the event itself on an update.
    /// `current` is the travel time the event has now, on an update: new minutes without a new
    /// start place keep its start place and mode.
    func planTravel(
        _ request: TravelRequest, start: Date, allDay: Bool, location: String?, excluding: String?,
        current: Travel? = nil, _ granted: Granted
    ) async throws -> TravelPlan {
        let mode = request.mode ?? .car
        switch request.amount {
        case .none:
            return TravelPlan(clear: true)
        case .minutes(let minutes):
            if allDay { return .skipped("An all-day event has no travel time") }
            if request.from == nil, let current, let from = current.from {
                return TravelPlan(travel: Travel(minutes: minutes, from: from, mode: request.mode ?? current.mode))
            }
            let from = request.from.map { Place(name: $0) }
            return TravelPlan(
                travel: Travel(minutes: minutes, from: from, mode: from == nil ? nil : mode),
                origin: from == nil ? nil : .given)
        case .auto:
            if allDay { return .skipped("An all-day event has no travel time") }
            guard let destination = location?.trimmingCharacters(in: .whitespacesAndNewlines), !destination.isEmpty
            else { return .skipped("The event has no location to travel to") }
            var origin: (place: String, kind: TravelPlan.Origin, event: String?)?
            if let from = request.from {
                origin = (from, .given, nil)
            } else {
                let dayStart = dates.startOfDay(start)
                let from = max(dayStart, start.addingTimeInterval(-TravelRules.window)).addingTimeInterval(-1)
                let earlier = try await store.events(
                    calendars: granted.items.map(\.info.id), from: from, to: start, timeZone: dates.timeZone)
                if let previous = TravelRules.previous(earlier, before: start, dayStart: dayStart, excluding: excluding),
                    let place = previous.location
                {
                    origin = (place, .previousEvent, previous.title)
                } else if let home = request.home {
                    origin = (home, .home, nil)
                }
            }
            guard let origin else {
                return .skipped("No earlier appointment with a location in the \(Int(TravelRules.window / 3600)) hours before, and no `travel_home` to start from")
            }
            let route: Route
            do {
                route = try await store.route(from: origin.place, to: destination, mode: mode, arrival: start)
            } catch StoreError.cancelled {
                throw StoreError.cancelled
            } catch {
                return .skipped("No route: \(error)")
            }
            if route.meters < TravelRules.samePlaceMeters {
                return .skipped("The travel would start at the same place as the event")
            }
            return TravelPlan(
                travel: Travel(minutes: TravelRules.minutes(route.seconds), from: route.from, mode: mode),
                origin: origin.kind, previousEvent: origin.event)
        }
    }
}
