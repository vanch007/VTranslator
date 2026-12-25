import CoreGraphics
import CoreVideo
import Foundation

public struct ScreenCaptureFrame: Identifiable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let imageSize: CGSize
    public let imageURL: URL
    public let pixelBufferReference: CVPixelBuffer?

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        imageSize: CGSize,
        imageURL: URL,
        pixelBufferReference: CVPixelBuffer? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.imageSize = imageSize
        self.imageURL = imageURL
        self.pixelBufferReference = pixelBufferReference
    }

    public static func == (lhs: ScreenCaptureFrame, rhs: ScreenCaptureFrame) -> Bool {
        lhs.id == rhs.id
            && lhs.timestamp == rhs.timestamp
            && lhs.imageSize == rhs.imageSize
            && lhs.imageURL == rhs.imageURL
    }
}

public struct RecognizedScreenText: Identifiable, Equatable {
    public let id: UUID
    public let text: String
    public let boundingBox: CGRect
    public let confidence: Float
    public let conversationSide: ScreenConversationSide

    public init(
        id: UUID = UUID(),
        text: String,
        boundingBox: CGRect,
        confidence: Float,
        conversationSide: ScreenConversationSide = .unknown
    ) {
        self.id = id
        self.text = text
        self.boundingBox = boundingBox
        self.confidence = confidence
        self.conversationSide = conversationSide
    }
}

public struct ScreenTranslationCaption: Identifiable, Equatable {
    public let id: UUID
    public let sourceText: String
    public let translatedText: String
    public let sourceLanguageCode: String
    public let targetLanguageCode: String
    public let provider: AIBackendProvider
    public let timestamp: Date
    public let conversationSide: ScreenConversationSide

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        sourceLanguageCode: String,
        targetLanguageCode: String,
        provider: AIBackendProvider,
        timestamp: Date = Date(),
        conversationSide: ScreenConversationSide = .unknown
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.provider = provider
        self.timestamp = timestamp
        self.conversationSide = conversationSide
    }

    static func latest(_ incoming: [Self], keeping previous: [Self]) -> [Self] {
        var seen = Set<UUID>()
        var captions: [Self] = []
        for caption in incoming + previous where seen.insert(caption.id).inserted {
            captions.append(caption)
            if captions.count == 12 { break }
        }
        return captions
    }

    public func withConversationSide(_ side: ScreenConversationSide) -> ScreenTranslationCaption {
        ScreenTranslationCaption(
            id: id,
            sourceText: sourceText,
            translatedText: translatedText,
            sourceLanguageCode: sourceLanguageCode,
            targetLanguageCode: targetLanguageCode,
            provider: provider,
            timestamp: timestamp,
            conversationSide: side
        )
    }
}
