import AppIntents
import Foundation

/// The voice engine's two big files. Updates leave them out, which makes them 27 MB instead of 140. So a full copy of
/// the app keeps them on the phone, where they stay when the app is updated.
struct EngineFiles {
    static let big = ["model.int8.onnx", "voices.bin"]
    private static let lock = NSLock()

    var bundled = Bundle.main.url(forResource: "Kokoro", withExtension: nil)
    var kept = URL.applicationSupportDirectory.appending(path: "Engine")

    /// Where a file of the engine is: in the app itself, or else kept from an earlier version.
    func url(_ file: String) -> URL? {
        [bundled, kept].compactMap { $0?.appending(path: file) }.first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    var isComplete: Bool { bundled != nil && Self.big.allSatisfy { url($0) != nil } }

    /// Does nothing in an update, which has no big files, or when they are kept already.
    func keep() throws {
        try Self.lock.withLock {
            let disk = FileManager.default
            func size(_ url: URL) -> Int? { try? disk.attributesOfItem(atPath: url.path(percentEncoded: false))[.size] as? Int }
            for file in Self.big {
                guard let new = bundled?.appending(path: file), let length = size(new) else { continue }
                let place = kept.appending(path: file)
                if size(place) == length { continue }
                try disk.createDirectory(at: kept, withIntermediateDirectories: true)
                var folder = kept, notInBackups = URLResourceValues()
                notInBackups.isExcludedFromBackup = true
                try folder.setResourceValues(notInBackups)
                // First under another name, so a copy that was cut short is never taken for the real thing.
                let part = kept.appending(path: file + ".part")
                try? disk.removeItem(at: part)
                try disk.copyItem(at: new, to: part)
                try? disk.removeItem(at: place)
                try disk.moveItem(at: part, to: place)
            }
        }
    }
}

/// New versions of this app. GitHub builds one when the owner asks for a change, and the cloud passes it on once it passed its tests.
struct Updates {
    var cloud = Cloud.shared
    var files = EngineFiles()
    var installed = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0

    /// Where the newest version can be downloaded for the next ten minutes, or nothing if this is it.
    func link() async throws -> URL? {
        let out = try await cloud.post("glasses", ["action": "newest", "build": installed])
        guard let build = out["build"] as? Int, build > installed else { return nil }
        guard let link = (out["url"] as? String).flatMap({ URL(string: $0) }) else {
            throw CloudError(message: "The cloud sent no link to the new version. Try again.")
        }
        // After the update they are gone from the app.
        do { try files.keep() } catch {
            throw CloudError(message: "The voice engine couldn't be saved for the new version. \(error.localizedDescription)")
        }
        return link
    }
}

/// For the shortcut "Update VisionClaude": this, then "Get Contents of URL", then "Install IPA" from SideStore.
/// It gives a link and not the file, because iOS lets an app hand Shortcuts at most 10 MB. An update is 27.
struct GetUpdateLink: AppIntent {
    static var title: LocalizedStringResource = "Get Update Link"
    static var description = IntentDescription("Gives the link to the newest version of VisionClaude, for SideStore to install. Stops the shortcut if this phone already has it.")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<URL> {
        guard let link = try await Updates().link() else {
            throw CloudError(message: "This phone already has the newest version of VisionClaude.")
        }
        await WatchLink.shared.model?.makeWayForUpdate()
        return .result(value: link)
    }
}
