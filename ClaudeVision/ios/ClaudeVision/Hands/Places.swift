import CoreLocation
import MapKit

/// Places near him and the way there, from Apple Maps. Works with the phone locked if he allowed his location "Always".
enum Places {
    @MainActor
    static func near() -> MKCoordinateRegion? {
        CLLocationManager().location.map { MKCoordinateRegion(center: $0.coordinate, latitudinalMeters: 15_000, longitudinalMeters: 15_000) }
    }

    @MainActor
    static func search(_ words: String) async throws -> [MKMapItem] {
        let ask = MKLocalSearch.Request()
        ask.naturalLanguageQuery = words
        if let near = near() { ask.region = near }
        do { return try await MKLocalSearch(request: ask).start().mapItems } catch { throw CloudError(message: "I can't find \(words) on the map.") }
    }

    @MainActor
    static func find(_ words: String) async throws -> MKMapItem {
        guard let first = try await search(words).first else { throw CloudError(message: "I can't find \(words) on the map.") }
        return first
    }

    static func miles(_ meters: Double) -> String { meters < 300 ? "\(Int((meters * 3.28 / 10).rounded()) * 10) feet" : String(format: "%.1f miles", meters / 1609.34) }
}

extension Hands {
    func addPlaces() {
        addLook("places") { ask, _ in
            let here = CLLocationManager().location, found = try await Places.search(ask)
            let lines = found.prefix(8).map { item -> String in
                let spot = item.placemark
                let far = here.flatMap { here in spot.location.map { Places.miles($0.distance(from: here)) + " away in a straight line" } }
                return [item.name, [spot.subThoroughfare, spot.thoroughfare].compactMap { $0 }.joined(separator: " "), spot.locality, item.phoneNumber, far].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "; ")
            }
            return .text(lines.isEmpty ? "Nothing found." : lines.joined(separator: "\n"))
        }
        addLook("route") { ask, input in
            let to = try await Places.find(ask), by = input["by"] as? String ?? "car"
            let wanted = MKDirections.Request()
            wanted.source = .forCurrentLocation()
            wanted.destination = to
            wanted.transportType = by == "foot" ? .walking : by == "transit" ? .transit : .automobile
            let goal = [to.name, to.placemark.title].compactMap { $0 }.joined(separator: ", ")
            do {
                if by == "transit" { // Apple gives other apps no steps for this, only the time
                    let eta = try await MKDirections(request: wanted).calculateETA()
                    return .text("To \(goal) by public transport: \(Int(eta.expectedTravelTime / 60)) minutes, there at \(eta.expectedArrivalDate.formatted(date: .omitted, time: .shortened)).")
                }
                guard let route = try await MKDirections(request: wanted).calculate().routes.first else { throw CloudError(message: "") }
                let steps = route.steps.filter { !$0.instructions.isEmpty }.prefix(40).map { "\($0.instructions) (after \(Places.miles($0.distance)))" }
                return .text("To \(goal) by \(by): \(Int(route.expectedTravelTime / 60)) minutes with the traffic right now, \(Places.miles(route.distance)).\n" + steps.joined(separator: "\n"))
            } catch { throw CloudError(message: "Apple Maps gave no route to \(to.name ?? ask). My access to your location may be off.") }
        }
    }
}
