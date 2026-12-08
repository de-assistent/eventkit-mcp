import EventKitMCPCore
@preconcurrency import EventKit
import Foundation

/// Travel time on an event, as Apple Calendar shows it: a block before the start, from a start
/// location, by a mode of travel.
///
/// EventKit has no public API for it. These are the private properties Apple Calendar itself
/// uses, read and set through key-value coding, and only after checking that the event answers
/// to them: a macOS that drops them gets events without travel time, not a crash. Proven on
/// macOS 27.2 against iCloud (2026-12-08): set, read back from a fresh store, and shown on an
/// iPhone after the sync.
///
/// - `travelTime`: seconds (double).
/// - `travelStartLocation`: an `EKStructuredLocation`, whose private `routing` holds the mode
///   (`CAR`, `WALKING`, `TRANSIT`, `BICYCLE`); an unknown text reads back as no mode.
/// - `allowsTravelTimeModifications`: false for a calendar whose account does not keep travel
///   time (birthdays, subscriptions).
enum TravelTime {
    private static let eventSelectors = [
        "travelTime", "setTravelTime:", "travelStartLocation", "setTravelStartLocation:",
        "allowsTravelTimeModifications",
    ]

    /// Whether this macOS has the private properties at all.
    static func available(_ event: EKEvent) -> Bool {
        eventSelectors.allSatisfy { event.responds(to: NSSelectorFromString($0)) }
    }

    /// Whether travel time can be set on `event`, in the calendar it is in now.
    static func allowed(_ event: EKEvent) -> Bool {
        available(event) && (event.value(forKey: "allowsTravelTimeModifications") as? Bool ?? false)
    }

    static func routing(_ mode: TravelMode) -> String {
        switch mode {
        case .car: "CAR"
        case .transit: "TRANSIT"
        case .walking: "WALKING"
        case .bicycle: "BICYCLE"
        }
    }

    static func mode(routing: String?) -> TravelMode? {
        switch routing {
        case "CAR": .car
        case "TRANSIT": .transit
        case "WALKING": .walking
        case "BICYCLE": .bicycle
        default: nil
        }
    }

    /// Sets the travel time, or removes it with `nil`. Does nothing where it is not allowed;
    /// the event read back then says so.
    static func set(_ travel: Travel?, on event: EKEvent) {
        guard allowed(event) else { return }
        guard let travel, travel.minutes > 0 else {
            event.setValue(0.0, forKey: "travelTime")
            event.setValue(nil, forKey: "travelStartLocation")
            return
        }
        event.setValue(Double(travel.minutes * 60), forKey: "travelTime")
        event.setValue(travel.from.map { location($0, mode: travel.mode) }, forKey: "travelStartLocation")
    }

    private static func location(_ place: Place, mode: TravelMode?) -> EKStructuredLocation {
        let location = EKStructuredLocation(title: place.name)
        if let address = place.address, location.responds(to: NSSelectorFromString("setAddress:")) {
            location.setValue(address, forKey: "address")
        }
        if let latitude = place.latitude, let longitude = place.longitude {
            location.geoLocation = CLLocation(latitude: latitude, longitude: longitude)
        }
        if let mode, location.responds(to: NSSelectorFromString("setRouting:")) {
            location.setValue(routing(mode), forKey: "routing")
        }
        return location
    }

    /// The travel time `event` has, or `nil`.
    static func read(_ event: EKEvent) -> Travel? {
        guard available(event), let seconds = event.value(forKey: "travelTime") as? Double, seconds > 0 else {
            return nil
        }
        var from: Place?
        var mode: TravelMode?
        if let location = event.value(forKey: "travelStartLocation") as? EKStructuredLocation {
            let address =
                location.responds(to: NSSelectorFromString("address")) ? location.value(forKey: "address") as? String : nil
            let geo = location.geoLocation?.coordinate
            from = Place(
                name: location.title ?? address ?? "", address: address, latitude: geo?.latitude,
                longitude: geo?.longitude)
            if location.responds(to: NSSelectorFromString("routing")) {
                mode = Self.mode(routing: location.value(forKey: "routing") as? String)
            }
        }
        return Travel(minutes: Int((seconds / 60).rounded()), from: from, mode: mode)
    }
}
