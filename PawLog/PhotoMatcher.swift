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

struct PhotoAnalysis {
    var dogCount = 0
    var suggestions: [Suggestion] = []
    var quality: Float = 0
    var wholePrint: VNFeaturePrintObservation?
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

    private var references: [UUID: [[Float]]] = [:]

    /// Returns the dogs that have no usable reference photos.
    func loadReferences(_ files: [UUID: [URL]]) throws -> Set<UUID> {
        references = [:]
        guard Self.canCompare else { return [] }
        let embedder = try PetEmbedder.shared.get()
        for (id, urls) in files {
            for url in urls {
                guard let data = try? Data(contentsOf: url), let image = ImageTools.decode(data) else { continue }
                let crop = try Self.dogCrops(image).max { $0.width * $0.height < $1.width * $1.height } ?? image
                references[id, default: []].append(try embedder.embedding(crop))
            }
        }
        return Set(files.keys).subtracting(references.keys)
    }

    func analyze(_ image: CGImage, candidates: Set<UUID>) throws -> PhotoAnalysis {
        let crops = try Self.dogCrops(image)
        guard !crops.isEmpty else { return PhotoAnalysis() }
        var result = PhotoAnalysis(dogCount: crops.count)
        result.quality = Self.quality(image)
        guard Self.canCompare else { return result }
        let embedder = try PetEmbedder.shared.get()
        for crop in crops {
            let print = try embedder.embedding(crop)
            var distances: [UUID: Float] = [:]
            for (id, prints) in references where candidates.contains(id) {
                distances[id] = prints.map { PetEmbedder.distance($0, print) }.min()
            }
            guard let match = MatchRules.suggest(distances) else { continue }
            if let i = result.suggestions.firstIndex(where: { $0.dogID == match.dogID }) {
                result.suggestions[i].isClear = result.suggestions[i].isClear || match.isClear
            } else {
                result.suggestions.append(match)
            }
        }
        result.wholePrint = try Self.featurePrint(image)
        return result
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

    /// Vision's origin is at the bottom left; CGImage's is at the top left.
    static func pixelRect(_ box: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
               width: box.width * size.width, height: box.height * size.height)
            .integral.intersection(CGRect(origin: .zero, size: size))
    }
}
