import CoreGraphics
import Foundation
import Photos

enum PhotoLibrary {
    static let albumName = "狗狗更新"
    static let scanLimit = 80

    static func requestAccess() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    /// 最新的在前；一次最多 scanLimit 張。
    static func photos(since date: Date) -> [PHAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate > %@", date as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = scanLimit
        let result = PHAsset.fetchAssets(with: .image, options: options)
        return (0..<result.count).map { result.object(at: $0) }
            .filter { !$0.mediaSubtypes.contains(.photoScreenshot) }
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

    /// 把相簿內容換成這次選的照片（只改相簿，不會刪除照片）。
    static func fillAlbum(with ids: [String]) async throws {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", albumName)
        let album = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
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
}
