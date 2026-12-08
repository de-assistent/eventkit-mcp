import EventKitMCPCore
import Foundation
import MapKit

/// Routes through Apple Maps (MapKit). Works from a process without location access and
/// without an app sandbox: a place is found by its address or name with a search, not from
/// where the Mac is. MapKit answers on the main queue, which `serve` keeps running
/// (`dispatchMain`).
enum Routes {
    /// How long one lookup (two searches and a route) may take. The request as a whole has 18
    /// seconds (`App.deadline`), and the event still has to be saved after this.
    static let timeout: TimeInterval = 8
    /// How far around the start a search for the destination looks first, in meters.
    static let searchRadius: CLLocationDistance = 100_000

    static func route(from: String, to: String, mode: TravelMode, arrival: Date) async throws -> Route {
        try await withTimeout(timeout) {
            let origin = try await place(from, near: nil)
            let destination = try await place(to, near: coordinate(origin))
            let request = MKDirections.Request()
            request.source = origin
            request.destination = destination
            request.transportType = try transport(mode)
            request.arrivalDate = arrival
            let eta: MKDirections.ETAResponse
            do {
                eta = try await MKDirections(request: request).calculateETA()
            } catch {
                throw StoreError.failed("Apple Maps has no \(mode.rawValue) route from \"\(from)\" to \"\(to)\"")
            }
            return Route(
                from: Self.place(origin, asked: from), to: Self.place(destination, asked: to),
                seconds: eta.expectedTravelTime, meters: eta.distance)
        }
    }

    /// The place an address or name stands for, with its coordinates: for a location reminder.
    static func findPlace(_ query: String) async throws -> Place {
        try await withTimeout(timeout) {
            Self.place(try await place(query, near: nil), asked: query)
        }
    }

    private static func transport(_ mode: TravelMode) throws -> MKDirectionsTransportType {
        switch mode {
        case .car: return .automobile
        case .transit: return .transit
        case .walking: return .walking
        case .bicycle:
            if #available(macOS 26.0, *) { return .cycling }
            throw StoreError.failed("Bicycle routes need macOS 26 or later")
        }
    }

    private static func place(_ query: String, near: CLLocationCoordinate2D?) async throws -> MKMapItem {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let near {
            request.region = MKCoordinateRegion(center: near, latitudinalMeters: searchRadius, longitudinalMeters: searchRadius)
        }
        let found: MKLocalSearch.Response
        do {
            found = try await MKLocalSearch(request: request).start()
        } catch {
            throw StoreError.failed("Apple Maps does not know \"\(query)\"")
        }
        guard let item = found.mapItems.first else { throw StoreError.failed("Apple Maps does not know \"\(query)\"") }
        return item
    }

    /// The place as Calendar shows it: the name Maps gives it, and its address.
    private static func place(_ item: MKMapItem, asked: String) -> Place {
        let coordinate = coordinate(item)
        let address = address(item)?.replacingOccurrences(of: "\n", with: ", ")
        return Place(
            name: item.name ?? asked, address: address ?? asked, latitude: coordinate.latitude,
            longitude: coordinate.longitude)
    }

    private static func coordinate(_ item: MKMapItem) -> CLLocationCoordinate2D {
        if #available(macOS 26.0, *) { return item.location.coordinate }
        return item.placemark.coordinate
    }

    private static func address(_ item: MKMapItem) -> String? {
        if #available(macOS 26.0, *) { return item.address?.fullAddress }
        return item.placemark.title
    }

    /// Runs `work`, or throws when it takes longer than `seconds`. The work is left to finish on
    /// its own: MapKit offers no reliable way to stop a lookup.
    private static func withTimeout<T: Sendable>(
        _ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let once = Once<T>()
        return try await withCheckedThrowingContinuation { continuation in
            once.set(continuation)
            Task {
                do { once.resume(.success(try await work())) } catch { once.resume(.failure(error)) }
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                once.resume(.failure(StoreError.failed("Apple Maps did not answer within \(Int(seconds)) seconds")))
            }
        }
    }
}

/// Resumes a continuation once, whichever of two tasks comes first.
private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?

    func set(_ continuation: CheckedContinuation<T, Error>) { lock.withLock { self.continuation = continuation } }

    func resume(_ result: Result<T, Error>) {
        let continuation = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }
}
