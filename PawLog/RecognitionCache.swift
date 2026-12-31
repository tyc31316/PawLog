import Foundation

/// What was found in one photo or video. It holds the dogs' features, not their names, so when dogs or
/// reference photos change, only the quick comparison runs again.
struct Findings: Codable, Equatable {
    /// The most dogs seen at once.
    var dogCount = 0
    /// The features of every dog, for each frame with a dog in it. A photo is a single frame.
    var frames: [[Data]] = []
    var quality: Float = 0
    /// Archived VNFeaturePrintObservation of the whole photo, for finding near duplicates; nil for videos and without dogs.
    var print: Data?
    /// JPEG of the best frame; nil for photos.
    var cover: Data?
}

/// Remembers findings on this phone, one file per photo, so each photo is examined only once.
/// Losing or failing to read a file only means that photo is examined again.
struct RecognitionCache {
    /// Increase this whenever the model or the way photos are examined changes; older files are then ignored.
    static let version = 1

    private struct Entry: Codable {
        var version: Int
        var signature: String
        var findings: Findings
    }

    let folder: URL

    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("PawLog/Recognition")) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // It can always be rebuilt, so keep it out of backups.
        var values = URLResourceValues(), url = folder
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// The signature changes when the picture itself is edited.
    func read(_ id: String, signature: String) -> Findings? {
        guard let data = try? Data(contentsOf: file(id)),
              let entry = try? PropertyListDecoder().decode(Entry.self, from: data),
              entry.version == Self.version, entry.signature == signature else { return nil }
        return entry.findings
    }

    func write(_ findings: Findings, for id: String, signature: String) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let entry = Entry(version: Self.version, signature: signature, findings: findings)
        try? encoder.encode(entry).write(to: file(id), options: .atomic)
    }

    var ids: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.replacingOccurrences(of: "_", with: "/") }
    }

    func remove(_ ids: some Sequence<String>) {
        for id in ids { try? FileManager.default.removeItem(at: file(id)) }
    }

    /// Photo IDs contain slashes but never underscores.
    private func file(_ id: String) -> URL { folder.appendingPathComponent(id.replacingOccurrences(of: "/", with: "_")) }
}

extension Data {
    init(floats: [Float]) { self = floats.withUnsafeBytes { Data($0) } }

    var floats: [Float] {
        var values = [Float](repeating: 0, count: count / MemoryLayout<Float>.size)
        _ = values.withUnsafeMutableBytes { copyBytes(to: $0) }
        return values
    }
}
