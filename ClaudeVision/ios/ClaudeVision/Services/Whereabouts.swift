import CoreLocation

/// Where he is, for questions that need it. Looked up only then, sent with that one question, and kept only if he asks to remember it.
@MainActor
final class Whereabouts {
    static let shared = Whereabouts()
    private let manager = CLLocationManager()

    /// "How do I get home", "what's the weather", "anything open near me", "remember I parked here".
    nonisolated static func matters(_ text: String) -> Bool {
        let words = #"\b(near(by|est)?|closest|around here|from here|where am i|where i am|i am here|i'm here|(i|we) parked|how far|directions?|navigate|way (home|back|to)|get (home|back)|(do|can) (i|we) get to|weather|forecast|raining|snowing|temperature|umbrella|open now|this (place|street|town|city|neighborhood))\b"#
        return text.replacingOccurrences(of: "\u{2019}", with: "'").range(of: words, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Asks once. "Always" is what makes it work with the phone locked in a pocket.
    func prepare() {
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse: manager.requestAlwaysAuthorization()
        default: break
        }
    }

    /// The address, or the coordinates if there is none. Nothing if it isn't allowed or takes too long: Claire then asks him.
    func place() async -> String? {
        guard [.authorizedAlways, .authorizedWhenInUse].contains(manager.authorizationStatus) else { return nil }
        var spot = await Self.within(4, Self.look)
        if spot == nil, let last = manager.location, last.timestamp.timeIntervalSinceNow > -900 { spot = last }
        guard let spot else { return nil }
        let address = await Self.within(2) {
            let mark = try? await CLGeocoder().reverseGeocodeLocation(spot).first
            let parts = [mark?.name, mark?.locality, mark?.administrativeArea].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        return address ?? String(format: "%.4f, %.4f", spot.coordinate.latitude, spot.coordinate.longitude)
    }

    nonisolated private static func look() async -> CLLocation? {
        do {
            for try await update in CLLocationUpdate.liveUpdates() {
                if let spot = update.location, spot.horizontalAccuracy >= 0, spot.horizontalAccuracy < 200 { return spot }
            }
        } catch { print("location: \(error)") }
        return nil
    }

    nonisolated private static func within<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> T?) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask {
                try? await Task.sleep(for: .seconds(seconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
