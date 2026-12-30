import Foundation

/// Pictures on their way to Docket. Each one is on disk until Docket has it, so losing signal or closing the app
/// doesn't lose a picture.
actor PictureOutbox {
    static let shared = PictureOutbox(cloud: .shared)

    struct Report: Equatable {
        var sent = 0
        var waiting = 0
        var problem: String?
    }

    private let cloud: Cloud
    private let folder: URL
    private var running: Task<Report, Never>?
    private var added = 0

    init(cloud: Cloud, folder: URL? = nil) {
        self.cloud = cloud
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "Pictures for Docket", directoryHint: .isDirectory)
    }

    func add(_ jpeg: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The count keeps the order of pictures saved in the same millisecond.
        added += 1
        let name = String(format: "%015.3f-%06d-", Date().timeIntervalSince1970, added) + UUID().uuidString + ".jpg"
        // Must open while the phone is locked in a pocket.
        try jpeg.write(to: folder.appending(path: name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Sends everything waiting, oldest first. A second call waits for the first, then sends what is left.
    func send() async -> Report {
        while let running { _ = await running.value }
        let task = Task {
            let report = await sendAll()
            running = nil
            return report
        }
        running = task
        return await task.value
    }

    private var waiting: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jpg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func sendAll() async -> Report {
        var report = Report()
        for file in waiting {
            guard let jpeg = try? Data(contentsOf: file) else { continue }
            do {
                try await cloud.sendPicture(jpeg)
                try? FileManager.default.removeItem(at: file)
                report.sent += 1
            } catch {
                report.problem = error.localizedDescription
                // Docket will never take this one, so don't let it block the rest.
                if (error as? CloudError)?.status == 400 {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }
                break
            }
        }
        report.waiting = waiting.count
        return report
    }
}
