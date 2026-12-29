import CoreImage
import CoreML
import Vision

/// 認狗：先去背，再用寵物個體辨識模型取特徵。同樣只在手機上執行。
final class PetEmbedder {
    /// 模型只載入一次，之後重複使用。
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

    /// 輸入裁切好的狗。去背失敗時改用原本的裁切圖。
    func embedding(_ crop: CGImage) throws -> [Float] {
        let image = (try? cutout(crop)) ?? crop
        let input = try MLFeatureValue(cgImage: image, constraint: constraint, options: [
            .cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue,
        ])
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input]))
        guard let array = output.featureValue(for: "embedding")?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
        return (0..<array.count).map { array[$0].floatValue }
    }

    /// 把背景換成模型訓練時的平均色；找不到主體時回傳 nil。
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

    /// 特徵都是單位長度，所以內積就是相似度；0 代表相同。
    static func distance(_ a: [Float], _ b: [Float]) -> Float {
        1 - zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
    }
}
