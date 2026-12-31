import CoreGraphics
import Photos

/// Examining library photos through the cache.
extension PhotoMatcher {
    /// The saved findings, or new ones that are then saved. The image is included only if it had to be loaded.
    /// Returns nil if the photo or video can't be read.
    func examine(_ asset: PHAsset) async throws -> (findings: Findings, image: CGImage?)? {
        let id = asset.localIdentifier, signature = Self.signature(asset)
        if let saved = cache.read(id, signature: signature) { return (saved, nil) }
        let findings: Findings, image: CGImage
        if asset.mediaType == .video {
            let frames = await PhotoLibrary.frames(for: asset)
            guard let examined = try examine(video: frames) else { return nil }
            (findings, image) = examined
        } else {
            guard let still = await PhotoLibrary.image(for: asset) else { return nil }
            (findings, image) = (try examine(still), still)
        }
        // Stopping midway can leave out frames, so don't save that.
        try Task.checkCancellation()
        cache.write(findings, for: id, signature: signature)
        return (findings, image)
    }

    /// Forgets photos that are no longer in the library and reference photos that were removed.
    /// Call only with photo access, otherwise every photo looks deleted.
    func pruneCache(references: Set<String>) {
        let ids = cache.ids
        var known = references
        PHAsset.fetchAssets(withLocalIdentifiers: ids.filter { !references.contains($0) }, options: nil)
            .enumerateObjects { asset, _, _ in known.insert(asset.localIdentifier) }
        cache.remove(ids.filter { !known.contains($0) })
    }

    /// modificationDate also changes when only metadata does (such as Favorites), so it is used only for edited photos.
    private static func signature(_ asset: PHAsset) -> String {
        let edited = asset.hasAdjustments ? "\(asset.modificationDate?.timeIntervalSinceReferenceDate ?? 0)" : ""
        return "\(asset.pixelWidth)x\(asset.pixelHeight) \(edited)"
    }
}
