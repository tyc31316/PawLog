import CoreImage
import CoreML
import Vision

/// Recognizes dogs: removes the background, then extracts features with a pet re-identification model. Also runs only on the phone.
final class PetEmbedder {
    /// The model is loaded once and then reused.
    static let shared = Result { try PetEmbedder() }

    private let model: MLModel
    private let constraint: MLImageConstraint
    private let context = CIContext()

    private init() throws {
        guard let url = Bundle.main.url(forResource: "PetRecognition", withExtension: "mlmodelc") else {
            throw CocoaError(.fileNoSuchFile)
        }
        model = try MLModel(contentsOf: url)
        guard let constraint = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else {
            throw CocoaError(.featureUnsupported)
        }
        self.constraint = constraint
    }

    /// Takes an image cropped to the dog. Falls back to the original crop if background removal fails.
    func embedding(_ crop: CGImage) throws -> [Float] {
        let image = (try? cutout(crop)) ?? crop
        let input = try MLFeatureValue(cgImage: image, constraint: constraint, options: [
            .cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue,
        ])
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input]))
        guard let array = output.featureValue(for: "embedding")?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
        return (0..<array.count).map { array[$0].floatValue }
    }

    /// Replaces the background with the mean color used in model training; returns nil if no subject is found.
    func cutout(_ image: CGImage) throws -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let result = request.results?.first, !result.allInstances.isEmpty else { return nil }
        let masked = CIImage(cvPixelBuffer: try result.generateMaskedImage(
            ofInstances: result.allInstances, from: handler, croppedToInstancesExtent: false))
        let background = CIImage(color: CIColor(red: 0.485, green: 0.456, blue: 0.406)).cropped(to: masked.extent)
        return context.createCGImage(masked.composited(over: background), from: masked.extent)
    }

    /// Features are unit length, so the dot product is the similarity; 0 means identical.
    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        1 - zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}
