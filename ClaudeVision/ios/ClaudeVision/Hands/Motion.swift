import CoreMotion

/// Steps. iOS keeps the last seven days.
extension Hands {
    private static let steps = CMPedometer()

    func addMotion() {
        addLook("motion", words: #"steps?|walked|how far (?:did|have) i"#, allowed: { CMPedometer.authorizationStatus() == .authorized }) { [screen] ask, _ in
            guard CMPedometer.isStepCountingAvailable() else { throw CloudError(message: "This iPhone doesn't count steps.") }
            try screen.needs("your steps", unless: CMPedometer.authorizationStatus() != .notDetermined)
            let now = Date(), today = Calendar.current.startOfDay(for: now)
            var lines: [String] = []
            for back in 0..<7 {
                let from = today.addingTimeInterval(Double(-back) * 86400), to = back == 0 ? now : from.addingTimeInterval(86400)
                guard let day = try await Self.count(from, to) else { continue }
                lines.append("\(back == 0 ? "today" : from.formatted(.dateTime.weekday(.wide).month().day())): \(day.numberOfSteps) steps" + (day.distance.map { ", " + Places.miles($0.doubleValue) } ?? ""))
            }
            return .text(lines.joined(separator: "\n"))
        }
    }

    private static func count(_ from: Date, _ to: Date) async throws -> CMPedometerData? {
        try await withCheckedThrowingContinuation { done in
            steps.queryPedometerData(from: from, to: to) { data, error in
                if let error, data == nil {
                    done.resume(throwing: (error as NSError).code == Int(CMErrorMotionActivityNotAuthorized.rawValue) ? CloudError(message: "I may not see your steps. Allow Motion & Fitness for Sidekick in iPhone Settings.") : error)
                } else { done.resume(returning: data) }
            }
        }
    }
}
