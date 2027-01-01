import AVFoundation
import CoreGraphics
import Foundation
import Photos

enum PhotoLibrary {
    static let albumName = "狗狗更新"
    static let toDeleteAlbumName = "待刪除"
    /// How far back the cleanup screen looks.
    static let cleanupDays = 60
    static let scanLimit = 80
    /// Videos take much longer to check than photos, so they have their own, smaller limit.
    static let videoScanLimit = 20

    static func requestAccess() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    /// Newest first; at most scanLimit photos at a time.
    static func photos(since date: Date) -> [PHAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate > %@", date as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = scanLimit
        let result = PHAsset.fetchAssets(with: .image, options: options)
        return (0..<result.count).map { result.object(at: $0) }
            .filter { !$0.mediaSubtypes.contains(.photoScreenshot) }
    }

    /// Newest first; at most videoScanLimit videos at a time, without screen recordings.
    static func videos(since date: Date) -> [PHAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate > %@", date as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = videoScanLimit
        let result = PHAsset.fetchAssets(with: .video, options: options)
        return (0..<result.count).map { result.object(at: $0) }
            .filter { !$0.mediaSubtypes.contains(.videoScreenRecording) }
    }

    /// nil if it can't be read. Videos only in iCloud are fetched in a smaller version.
    static func video(for asset: PHAsset) async -> AVAsset? {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .mediumQualityFormat
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in
                continuation.resume(returning: video)
            }
        }
    }

    static func video(forID id: String) async -> AVAsset? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        return await video(for: asset)
    }

    /// Still frames sampled from a video; empty if it can't be read.
    static func frames(for asset: PHAsset) async -> [CGImage] {
        guard let video = await video(for: asset) else { return [] }
        return await VideoTools.frames(of: video)
    }

    static func frames(forID id: String) async -> [CGImage] {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return [] }
        return await frames(for: asset)
    }

    static func image(for asset: PHAsset) async -> CGImage? {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data.flatMap { ImageTools.decode($0) })
            }
        }
    }

    /// Replaces the album's contents with the photos chosen this time (changes only the album; never deletes photos).
    static func fillAlbum(with ids: [String]) async throws {
        let album = album(named: albumName)
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        try await PHPhotoLibrary.shared().performChanges {
            if let album {
                let change = PHAssetCollectionChangeRequest(for: album)
                change?.removeAssets(PHAsset.fetchAssets(in: album, options: nil))
                change?.addAssets(assets)
            } else {
                PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumName).addAssets(assets)
            }
        }
    }

    /// Photos and videos from the last cleanupDays days, oldest first, without screenshots and screen recordings.
    static func cleanupCandidates(now: Date = .now) -> [PHAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate > %@ AND (mediaType == %d OR mediaType == %d)",
                                        now.addingTimeInterval(-Double(cleanupDays) * 86_400) as NSDate,
                                        PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let result = PHAsset.fetchAssets(with: options)
        return (0..<result.count).map { result.object(at: $0) }
            .filter { !$0.mediaSubtypes.contains(.photoScreenshot) && !$0.mediaSubtypes.contains(.videoScreenRecording) }
    }

    /// The photos already in the to-delete album.
    static func toDeleteIDs() -> Set<String> {
        guard let album = album(named: toDeleteAlbumName) else { return [] }
        var ids: Set<String> = []
        PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in ids.insert(asset.localIdentifier) }
        return ids
    }

    /// Only ever adds: photos already in the album stay, and nothing is deleted from the library.
    static func addToDeleteAlbum(_ ids: [String]) async throws {
        let existing = toDeleteIDs()
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids.filter { !existing.contains($0) }, options: nil)
        guard assets.count > 0 else { return }
        let album = album(named: toDeleteAlbumName)
        try await PHPhotoLibrary.shared().performChanges {
            if let album {
                PHAssetCollectionChangeRequest(for: album)?.addAssets(assets)
            } else {
                PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: toDeleteAlbumName).addAssets(assets)
            }
        }
    }

    private static func album(named name: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", name)
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }
}
