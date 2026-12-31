import AVFoundation
import CoreGraphics
import CoreML
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

struct Suggestion: Equatable {
    var dogID: UUID
    /// true means clearly closer than the runner-up; false means it needs a careful look.
    var isClear: Bool
}

struct RankedPhoto {
    var id: String
    var date: Date
    var quality: Float
    var isClear: Bool
}

/// Matching rules (no Vision, so they are easy to test).
enum MatchRules {
    /// The best distance must be below this fraction of the runner-up's to count as a clear match. Can be tuned after trying real photos.
    static let clearRatio: Float = 0.88
    /// The two distances must differ by at least this much; nearly identical features can't count as clear.
    static let minimumGap: Float = 0.05
    static let burstSeconds: TimeInterval = 10

    static func suggest(_ distances: [UUID: Float]) -> Suggestion? {
        let sorted = distances.sorted { $0.value < $1.value }
        guard let best = sorted.first else { return nil }
        // With only one dog to compare there is no contrast, so always mark it as needing confirmation.
        guard sorted.count > 1 else { return Suggestion(dogID: best.key, isClear: false) }
        return Suggestion(dogID: best.key, isClear: best.value < sorted[1].value * clearRatio
            && sorted[1].value - best.value >= minimumGap)
    }

    /// Merges the suggestions from the frames of one video; pass only frames that contain a dog. A photo is a single frame.
    /// A dog counts if it is clear in any frame or appears in at least half of them. If none does, the most frequent one is kept.
    /// It is a clear match only if at least half of the frames suggesting it are clear, so one lucky frame is not enough.
    static func combine(_ frames: [[Suggestion]]) -> [Suggestion] {
        var seen: [UUID: Int] = [:], clear: [UUID: Int] = [:]
        for suggestion in frames.joined() {
            seen[suggestion.dogID, default: 0] += 1
            if suggestion.isClear { clear[suggestion.dogID, default: 0] += 1 }
        }
        let ordered = seen.sorted { ($0.value, $0.key.uuidString) > ($1.value, $1.key.uuidString) }
        var kept = ordered.filter { clear[$0.key] != nil || $0.value * 2 >= frames.count }
        if kept.isEmpty { kept = Array(ordered.prefix(1)) }
        return kept.map { Suggestion(dogID: $0.key, isClear: clear[$0.key, default: 0] * 2 >= $0.value) }
    }

    /// Prefers clear matches, then quality; keeps only one photo from a burst or a set of near duplicates.
    static func pick(_ photos: [RankedPhoto], limit: Int = 5,
                     isDuplicate: (String, String) -> Bool = { _, _ in false }) -> [String] {
        let ordered = photos.sorted { ($0.isClear ? 1 : 0, $0.quality) > ($1.isClear ? 1 : 0, $1.quality) }
        var picked: [RankedPhoto] = []
        for photo in ordered where picked.count < limit {
            let repeated = picked.contains {
                abs($0.date.timeIntervalSince(photo.date)) < burstSeconds || isDuplicate($0.id, photo.id)
            }
            if !repeated { picked.append(photo) }
        }
        return picked.map(\.id)
    }
}

/// All recognition runs on the phone; photos in the library are never uploaded.
actor PhotoMatcher {
    /// Vision in the simulator returns nearly identical features for every image, so photos can only be tagged by hand.
    #if targetEnvironment(simulator)
    static let canCompare = false
    #else
    static let canCompare = true
    #endif

    let cache: RecognitionCache
    private var references: [UUID: [[Float]]] = [:]

    init(cache: RecognitionCache = RecognitionCache()) { self.cache = cache }

    /// Returns the dogs that have no usable reference photos.
    func loadReferences(_ files: [UUID: [URL]]) throws -> Set<UUID> {
        references = [:]
        guard Self.canCompare else { return [] }
        let embedder = try PetEmbedder.shared.get()
        for (id, urls) in files {
            for url in urls {
                // A reference file never changes, so its name is enough to recognize it.
                let name = url.lastPathComponent
                if let saved = cache.read(name, signature: "")?.frames.first?.first {
                    references[id, default: []].append(saved.floats)
                    continue
                }
                guard let data = try? Data(contentsOf: url), let image = ImageTools.decode(data) else { continue }
                let crop = try Self.dogCrops(image).max { $0.width * $0.height < $1.width * $1.height } ?? image
                let features = try embedder.embedding(crop)
                references[id, default: []].append(features)
                cache.write(Findings(dogCount: 1, frames: [[Data(floats: features)]]), for: name, signature: "")
            }
        }
        return Set(files.keys).subtracting(references.keys)
    }

    func examine(_ image: CGImage) throws -> Findings {
        let dogs = try Self.dogFeatures(image)
        guard dogs.count > 0 else { return Findings() }
        return Findings(dogCount: dogs.count, frames: [dogs.features], quality: Self.quality(image),
                        print: Self.canCompare ? try Self.archive(Self.featurePrint(image)) : nil)
    }

    /// Examines each frame. The cover is the best-looking frame with a dog in it. Returns nil without frames.
    func examine(video frames: [CGImage]) throws -> (findings: Findings, cover: CGImage)? {
        guard var cover = frames.first else { return nil }
        var findings = Findings()
        for frame in frames {
            try Task.checkCancellation()
            let dogs = try Self.dogFeatures(frame)
            guard dogs.count > 0 else { continue }
            let quality = Self.quality(frame)
            if findings.frames.isEmpty || quality > findings.quality { (cover, findings.quality) = (frame, quality) }
            findings.dogCount = max(findings.dogCount, dogs.count)
            findings.frames.append(dogs.features)
        }
        findings.cover = ImageTools.jpeg(cover)
        return (findings, cover)
    }

    /// Compares the dogs found with the reference photos. Quick, so it runs every time.
    func identify(_ findings: Findings, candidates: Set<UUID>) -> [Suggestion] {
        let known = references.filter { candidates.contains($0.key) }
        return MatchRules.combine(findings.frames.map { dogs in
            var found: [Suggestion] = []
            for dog in dogs {
                let features = dog.floats
                guard let match = MatchRules.suggest(known.compactMapValues { prints in
                    prints.map { PetEmbedder.distance($0, features) }.min()
                }) else { continue }
                if let i = found.firstIndex(where: { $0.dogID == match.dogID }) {
                    found[i].isClear = found[i].isClear || match.isClear
                } else {
                    found.append(match)
                }
            }
            return found
        })
    }

    /// The features are empty where dogs can't be compared.
    private static func dogFeatures(_ image: CGImage) throws -> (count: Int, features: [Data]) {
        let crops = try dogCrops(image)
        guard !crops.isEmpty, canCompare else { return (crops.count, []) }
        let embedder = try PetEmbedder.shared.get()
        return (crops.count, try crops.map { Data(floats: try embedder.embedding($0)) })
    }

    static func archive(_ print: VNFeaturePrintObservation) throws -> Data {
        try NSKeyedArchiver.archivedData(withRootObject: print, requiringSecureCoding: true)
    }

    static func unarchive(_ data: Data) -> VNFeaturePrintObservation? {
        try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: data)
    }

    static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) throws -> Float {
        var value: Float = 0
        try a.computeDistance(&value, to: b)
        return value
    }

    static func dogCrops(_ image: CGImage) throws -> [CGImage] {
        let request = VNRecognizeAnimalsRequest()
        try perform(request, image)
        let size = CGSize(width: image.width, height: image.height)
        return (request.results ?? [])
            .filter { $0.labels.first?.identifier == VNAnimalIdentifier.dog.rawValue }
            .compactMap { image.cropping(to: ImageTools.pixelRect($0.boundingBox, in: size)) }
    }

    static func featurePrint(_ image: CGImage) throws -> VNFeaturePrintObservation {
        let request = VNGenerateImageFeaturePrintRequest()
        try perform(request, image)
        guard let print = request.results?.first else { throw CocoaError(.featureUnsupported) }
        return print
    }

    /// The quality score only affects ordering; on failure, treat the photo as average.
    private static func quality(_ image: CGImage) -> Float {
        let request = VNCalculateImageAestheticsScoresRequest()
        try? perform(request, image)
        return request.results?.first?.overallScore ?? 0
    }

    private static func perform(_ request: VNRequest, _ image: CGImage) throws {
        #if targetEnvironment(simulator)
        // The simulator has no Neural Engine, so use the CPU.
        for (stage, devices) in try request.supportedComputeStageDevices {
            if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) {
                request.setComputeDevice(cpu, for: stage)
            }
        }
        #endif
        try VNImageRequestHandler(cgImage: image).perform([request])
    }
}

enum VideoTools {
    static let frameCount = 6

    /// The middle of each of `count` equal parts, which avoids the often shaky start and end.
    static func sampleTimes(duration: Double, count: Int = frameCount) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [] }
        return (0..<count).map { duration * (Double($0) + 0.5) / Double(count) }
    }

    /// Upright frames with the long side at most maxSide; frames that can't be decoded are skipped.
    static func frames(of video: AVAsset, maxSide: Int = 1024) async -> [CGImage] {
        guard let duration = try? await video.load(.duration) else { return [] }
        let generator = AVAssetImageGenerator(asset: video)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        // By default it returns the nearest keyframe however far away, so several times could give the same frame.
        let tolerance = CMTime(seconds: min(0.5, duration.seconds / Double(frameCount * 2)), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let times = sampleTimes(duration: duration.seconds).map { CMTime(seconds: $0, preferredTimescale: 600) }
        var frames: [CGImage] = []
        for await result in generator.images(for: times) {
            if let image = try? result.image { frames.append(image) }
        }
        return frames
    }
}

enum ImageTools {
    /// Decodes and applies the orientation; the long side is at most maxSide.
    static func decode(_ data: Data, maxSide: Int = 1024) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ] as CFDictionary)
    }

    /// Re-encodes as JPEG, which also strips GPS and other original metadata.
    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    /// Makes a JPEG fit into that many bytes by scaling it down.
    static func shrink(_ data: Data, toBytes limit: Int) -> Data? {
        for side in [1024, 768, 512] {
            if let smaller = decode(data, maxSide: side).flatMap(jpeg), smaller.count <= limit { return smaller }
        }
        return nil
    }

    /// Vision's origin is at the bottom left; CGImage's is at the top left.
    static func pixelRect(_ box: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
               width: box.width * size.width, height: box.height * size.height)
            .integral.intersection(CGRect(origin: .zero, size: size))
    }
}
