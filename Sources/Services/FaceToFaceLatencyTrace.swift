import Foundation

public enum FaceToFaceLatencyStageName: String, Codable, Equatable, CaseIterable {
    case release
    case asrStart
    case asrEnd
    case translationStart
    case translationEnd
    case ttsRequest
    case ttsStart
    case complete
    case failed
}

public struct FaceToFaceLatencyStage: Codable, Equatable, Identifiable {
    public var id: String { name.rawValue }
    public let name: FaceToFaceLatencyStageName
    public let secondsSinceRelease: Double

    public init(name: FaceToFaceLatencyStageName, secondsSinceRelease: Double) {
        self.name = name
        self.secondsSinceRelease = secondsSinceRelease
    }
}

public struct FaceToFaceLatencyTrace: Codable, Equatable, Identifiable {
    public let id: UUID
    public let createdAt: Date
    public let sourceLanguageCode: String
    public let targetLanguageCode: String
    public let audioSampleCount: Int
    public private(set) var stages: [FaceToFaceLatencyStage]
    public private(set) var recognizedText: String?
    public private(set) var translatedText: String?
    public private(set) var speechProvider: AIBackendProvider?
    public private(set) var translationProvider: AIBackendProvider?
    public private(set) var ttsProvider: AIBackendProvider?
    public private(set) var errorMessage: String?

    public init(
        id: UUID = UUID(),
        releasedAt: Date = Date(),
        sourceLanguageCode: String,
        targetLanguageCode: String,
        audioSampleCount: Int
    ) {
        self.id = id
        self.createdAt = releasedAt
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.audioSampleCount = audioSampleCount
        self.stages = [
            FaceToFaceLatencyStage(name: .release, secondsSinceRelease: 0)
        ]
    }

    public mutating func mark(_ name: FaceToFaceLatencyStageName, at date: Date = Date()) {
        stages.append(
            FaceToFaceLatencyStage(
                name: name,
                secondsSinceRelease: max(0, date.timeIntervalSince(createdAt))
            )
        )
    }

    public mutating func recordSpeech(_ speech: SpeechRecognitionResult) {
        recognizedText = speech.text
        speechProvider = speech.provider
    }

    public mutating func recordTranslation(_ translation: TranslationResult) {
        translatedText = translation.translatedText
        translationProvider = translation.provider
    }

    public mutating func recordTTSProvider(_ provider: AIBackendProvider?) {
        ttsProvider = provider
    }

    public mutating func recordFailure(_ error: Error, at date: Date = Date()) {
        errorMessage = error.localizedDescription
        mark(.failed, at: date)
    }

    public func seconds(for name: FaceToFaceLatencyStageName) -> Double? {
        stages.first { $0.name == name }?.secondsSinceRelease
    }

    public var releaseToTranslationSeconds: Double? {
        seconds(for: .translationEnd)
    }

    public var releaseToSpeechStartSeconds: Double? {
        seconds(for: .ttsStart)
    }
}
