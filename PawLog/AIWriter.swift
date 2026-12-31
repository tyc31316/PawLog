import CoreGraphics
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Writes the opening of an update from the chosen photos and videos, using Apple's on-device model.
/// Nothing leaves the phone. Logged events are not given to the model; DraftWriter lists them word for word.
enum AIWriter {
    /// One photo, or a few frames of one video in order.
    struct Media {
        var images: [CGImage]
        var isVideo = false
        var hasOtherDogs = false
    }

    enum Failure: Error {
        case needsNewerSystem, unsupportedDevice, turnedOff, notReady, noMedia, emptyReply

        /// Shown in the app.
        var message: String {
            switch self {
            case .needsNewerSystem: "AI 撰寫需要 iOS 27 以上。"
            case .unsupportedDevice: "這支手機不支援用 AI 看照片撰寫。"
            case .turnedOff: "請先到「設定」打開 Apple Intelligence，才能用 AI 撰寫。"
            case .notReady: "AI 模型還在下載，請稍後再試。"
            case .noMedia: "沒有可以給 AI 看的照片或影片。"
            case .emptyReply: "AI 沒有寫出內容，請再試一次。"
            }
        }
    }

    /// The model's context is small, so only this many photos and videos are shown to it.
    static let mediaLimit = 5
    static let framesPerVideo = 3

    /// `count` items spread evenly over the list, in order.
    static func spread<T>(_ items: [T], count: Int) -> [T] {
        guard count > 0, items.count > count else { return count > 0 ? items : [] }
        return (0..<count).map { items[(2 * $0 + 1) * items.count / (2 * count)] }
    }

    static func instructions(dogName: String, breed: String) -> String {
        """
        You are a friendly pet sitter texting a dog's owner about their dog, \(dogName)\(breed.isEmpty ? "" : " (\(breed))"). \
        You took the attached photos and videos of \(dogName) yourself.
        Write 2 to 4 short, warm sentences in natural English, starting with a brief greeting. Use at most one emoji.
        Only mention what is clearly visible: what \(dogName) is doing, the setting, toys, expression.
        Never guess about meals, medicine, toilet breaks, health, how long something lasted, or anything not shown.
        If other dogs appear, call them "a friend" or "friends". Do not describe people.
        Do not mention photos, videos, images or frames. Do not ask questions, use placeholders or sign off.
        Reply with the message text only.
        """
    }

    static func write(dogName: String, breed: String, media: [Media]) async throws -> String {
        let media = spread(media.filter { !$0.images.isEmpty }, count: mediaLimit)
        guard !media.isEmpty else { throw Failure.noMedia }
        #if canImport(FoundationModels)
        guard #available(iOS 27.0, macOS 27.0, *) else { throw Failure.needsNewerSystem }
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available: break
        case .unavailable(.appleIntelligenceNotEnabled): throw Failure.turnedOff
        case .unavailable(.modelNotReady): throw Failure.notReady
        case .unavailable: throw Failure.unsupportedDevice
        }
        guard model.capabilities.contains(.vision) else { throw Failure.unsupportedDevice }

        var shown = media
        while true {
            do {
                let session = LanguageModelSession(model: model, instructions: instructions(dogName: dogName, breed: breed))
                let reply = try await session.respond(to: prompt(dogName: dogName, media: shown),
                                                      options: GenerationOptions(maximumResponseTokens: 300))
                let text = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw Failure.emptyReply }
                return text
            } catch LanguageModelError.contextSizeExceeded {
                // Show less and try again: first one frame per video, then fewer photos and videos.
                if shown.contains(where: { $0.images.count > 1 }) {
                    for i in shown.indices { shown[i].images = spread(shown[i].images, count: 1) }
                } else if shown.count > 1 {
                    shown = spread(shown, count: shown.count / 2)
                } else { throw Failure.unsupportedDevice }
            }
        }
        #else
        throw Failure.needsNewerSystem
        #endif
    }

    #if canImport(FoundationModels)
    @available(iOS 27.0, macOS 27.0, *)
    private static func prompt(dogName: String, media: [Media]) -> Prompt {
        Prompt {
            for (index, item) in media.enumerated() {
                let others = item.hasOtherDogs ? " Other dogs may also be in it." : ""
                item.isVideo ? "Video \(index + 1), as frames in order.\(others)" : "Photo \(index + 1).\(others)"
                for image in item.images { Attachment(image) }
            }
            "Write the message about \(dogName)."
        }
    }
    #endif
}
