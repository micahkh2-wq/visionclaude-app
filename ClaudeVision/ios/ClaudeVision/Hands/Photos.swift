import Photos
import UIKit

/// Saves what the glasses took to Photos, and shows Claire his newest screenshot or photo when he asks about it.
extension Hands {
    func addPictures() {
        addLook("screenshot", words: #"(?:my |the |that |this |last |latest )screen ?shot"#, allowed: { PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized }) { [screen] _, _ in .picture(try await Self.newest(.photoScreenshot, screen)) }
        addLook("photo") { [screen] _, _ in .picture(try await Self.newest(nil, screen)) }
        add("save_picture") { [screen, weak self] _ in
            guard let jpeg = self?.lastPicture?() else { throw CloudError(message: "There is no new picture from your glasses to save.") }
            try screen.needs("Photos", unless: PHPhotoLibrary.authorizationStatus(for: .addOnly) != .notDetermined)
            guard [.authorized, .limited].contains(await PHPhotoLibrary.requestAuthorization(for: .addOnly)) else { throw CloudError(message: "I may not add to Photos. Allow it for Sidekick in iPhone Settings.") }
            do { try await Self.save(jpeg) } catch { throw CloudError(message: "Photos didn't take the picture.") }
        }
    }

    nonisolated private static func save(_ jpeg: Data) async throws {
        try await PHPhotoLibrary.shared().performChanges { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: jpeg, options: nil) }
    }

    private static func newest(_ kind: PHAssetMediaSubtype?, _ screen: OnScreen) async throws -> Data {
        try screen.needs("your photos", unless: PHPhotoLibrary.authorizationStatus(for: .readWrite) != .notDetermined)
        let may = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard may == .authorized else { throw CloudError(message: "I may not see \(may == .limited ? "all of " : "")your photos. Allow full access for Sidekick in iPhone Settings.") }
        let options = PHFetchOptions()
        options.fetchLimit = 1
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if let kind { options.predicate = NSPredicate(format: "(mediaSubtypes & %d) != 0", kind.rawValue) }
        guard let one = PHAsset.fetchAssets(with: .image, options: options).firstObject else { throw CloudError(message: "There is none in Photos.") }
        let ask = PHImageRequestOptions()
        ask.deliveryMode = .highQualityFormat // one answer, not a small one first
        ask.isNetworkAccessAllowed = true
        let data: Data? = await withCheckedContinuation { done in
            PHImageManager.default().requestImageDataAndOrientation(for: one, options: ask) { data, _, _, _ in done.resume(returning: data) }
        }
        guard let data, let jpeg = Pictures.jpeg(from: data, side: 1568, quality: 0.8) else { throw CloudError(message: "Photos didn't give me the picture.") }
        return jpeg
    }
}
