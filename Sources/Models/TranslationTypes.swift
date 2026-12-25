import Foundation

public enum AIBackendPreference: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case hybrid
    case appleFoundationModels
    case appleNative
    case appleTranslation
    case mlxLocal

    public static var allCases: [AIBackendPreference] {
        [.hybrid, .appleTranslation, .mlxLocal]
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hybrid:
            return "Smart Model"
        case .appleFoundationModels:
            return "Apple Foundation Models"
        case .appleNative:
            return "Apple Translation"
        case .appleTranslation:
            return "Apple Translation"
        case .mlxLocal:
            return "Local MLX"
        }
    }
}

public enum AIBackendProvider: String, Codable, Sendable {
    case appleTranslation
    case appleFoundationModels
    case appleSpeech
    case mlxSpeech
    case moonshineASR
    case cohereASR
    case cohereMetalASR
    case crispASRSpeech
    case coreAISpeech
    case coreAITTS
    case phononTTS
    case mlxLLM
    case mlxAudioTTS
    case metaMMSTTS
    case moonshineTTS
    case piperTTS
    case systemTTS
    case debugReplay
}

public extension AIBackendProvider {
    var title: String {
        switch self {
        case .appleTranslation:
            return "Apple Translation"
        case .appleFoundationModels:
            return "Apple Foundation Models"
        case .appleSpeech:
            return "Apple Speech"
        case .moonshineASR: return "Moonshine Tiny Streaming"
        case .cohereASR: return "Cohere Transcribe 2 Nano"
        case .cohereMetalASR: return "Cohere Transcribe 2 Nano · Metal"
        case .crispASRSpeech: return "CrispASR · Metal GGUF"
        case .coreAISpeech: return "Core AI Speech"
        case .coreAITTS: return "Audio8-TTS 0.6B · Core AI"
        case .phononTTS: return "Phonon 31M"
        case .mlxSpeech:
            return "MLX Speech"
        case .mlxLLM:
            return "MLX LLM"
        case .mlxAudioTTS:
            return "MLXAudio TTS"
        case .metaMMSTTS:
            return "Meta MMS-TTS"
        case .moonshineTTS:
            return "Moonshine TTS"
        case .piperTTS:
            return "Piper TTS"
        case .systemTTS:
            return "System TTS"
        case .debugReplay:
            return "Debug Replay"
        }
    }
}

public enum SpeechBackendPreference: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case hybrid
    case appleSpeech
    case moonshine
    case mlxAudio

    public static var allCases: [SpeechBackendPreference] {
        [.hybrid, .mlxAudio, .appleSpeech]
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hybrid:
            return "Smart Model"
        case .appleSpeech:
            return "Apple Speech"
        case .moonshine:
            return "Removed Moonshine ASR"
        case .mlxAudio:
            return "Local MLXAudio"
        }
    }
}

public struct ASRLanguagePreference: Codable, Equatable, Hashable {
    public let backend: SpeechBackendPreference
    public let modelRepo: String?

    public init(backend: SpeechBackendPreference, modelRepo: String?) {
        self.backend = backend
        self.modelRepo = modelRepo
    }
}

public struct TranslationLanguagePreference: Codable, Equatable, Hashable {
    public let backend: AIBackendPreference
    public let modelRepo: String?

    public init(backend: AIBackendPreference, modelRepo: String?) {
        self.backend = backend
        self.modelRepo = modelRepo
    }
}

public enum TTSBackendPreference: String, CaseIterable, Codable, Identifiable, Hashable {
    case hybrid
    case piper
    case metaMMS
    case moonshine
    case mlxAudio
    case system

    public static var allCases: [TTSBackendPreference] {
        [.hybrid, .piper, .metaMMS, .system]
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hybrid:
            return "Smart Model"
        case .piper:
            return "Piper TTS"
        case .metaMMS:
            return "Meta MMS-TTS"
        case .moonshine:
            return "Moonshine TTS"
        case .mlxAudio:
            return "Local MLXAudio"
        case .system:
            return "Apple system voice"
        }
    }
}

public struct TTSLanguagePreference: Codable, Equatable, Hashable {
    public let backend: TTSBackendPreference
    public let modelRepo: String?
    public let voiceID: String?

    public init(backend: TTSBackendPreference, modelRepo: String?, voiceID: String? = nil) {
        self.backend = backend
        self.modelRepo = modelRepo
        self.voiceID = voiceID
    }
}

public enum SpeechOutputDestination: String, Codable, Equatable, Hashable {
    case systemDefault
    case headphonesPreferred
    case speaker
}

public enum SpeechBackendRouteStep: Equatable {
    case appleSpeech
    case mlxLocal
}

public extension SpeechBackendRouteStep {
    var title: String {
        switch self {
        case .appleSpeech:
            return "Apple Speech"
        case .mlxLocal:
            return "MLXAudio ASR"
        }
    }
}

public enum AIBackendRouteStep: Equatable, Hashable {
    case appleFoundationModels
    case appleTranslation
    case mlxLocal
}

public extension AIBackendRouteStep {
    var title: String {
        switch self {
        case .appleFoundationModels:
            return "Apple Foundation Models"
        case .appleTranslation:
            return "Apple Translation"
        case .mlxLocal:
            return "MLX"
        }
    }
}

public enum AIBackendRouter {
    public static func speechRoute(for preference: SpeechBackendPreference) -> [SpeechBackendRouteStep] {
        switch preference {
        case .hybrid:
            return [.mlxLocal, .appleSpeech]
        case .appleSpeech:
            return [.appleSpeech, .mlxLocal]
        case .moonshine:
            return [.mlxLocal, .appleSpeech]
        case .mlxAudio:
            return [.mlxLocal, .appleSpeech]
        }
    }

    public static func speechRoute(for languagePreference: ASRLanguagePreference) -> [SpeechBackendRouteStep] {
        switch languagePreference.backend {
        case .hybrid:
            return speechRoute(for: .hybrid)
        case .appleSpeech:
            return [.appleSpeech, .mlxLocal]
        case .moonshine:
            return [.mlxLocal, .appleSpeech]
        case .mlxAudio:
            return [.mlxLocal, .appleSpeech]
        }
    }

    public static func translationRoute(for preference: AIBackendPreference) -> [AIBackendRouteStep] {
        switch preference {
        case .hybrid:
            return [.mlxLocal, .appleTranslation]
        case .appleFoundationModels:
            return [.appleTranslation, .mlxLocal]
        case .appleNative:
            return [.appleTranslation]
        case .appleTranslation:
            return [.appleTranslation, .mlxLocal]
        case .mlxLocal:
            return [.mlxLocal, .appleTranslation]
        }
    }

    public static func translationRoute(for languagePreference: TranslationLanguagePreference) -> [AIBackendRouteStep] {
        switch languagePreference.backend {
        case .hybrid:
            return translationRoute(for: .hybrid)
        case .appleFoundationModels:
            return [.appleTranslation, .mlxLocal]
        case .appleNative:
            return [.appleTranslation]
        case .appleTranslation:
            return [.appleTranslation]
        case .mlxLocal:
            return [.mlxLocal, .appleTranslation]
        }
    }
}

public enum VTranslatorError: LocalizedError, Equatable {
    case emptyInput
    case noSpeechDetected
    case modelMissing(String)
    case backendUnavailable(String)
    case unsupportedLanguagePair(String, String)
    case permissionRequired(String)
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Nothing to translate."
        case .noSpeechDetected:
            return "No speech was detected. Try speaking closer to the microphone."
        case .modelMissing(let model):
            return "\(model) is not available locally yet."
        case .backendUnavailable(let message):
            return message
        case .unsupportedLanguagePair(let source, let target):
            return "\(source) to \(target) is not supported by the selected backend."
        case .permissionRequired(let message):
            return message
        case .operationFailed(let message):
            return message
        }
    }
}

public struct SpeechRecognitionSegment: Equatable, Sendable {
    public let start: Double?
    public let end: Double?
    public let speakerLabel: String?
    public let text: String

    public init(
        start: Double? = nil,
        end: Double? = nil,
        speakerLabel: String? = nil,
        text: String
    ) {
        self.start = start
        self.end = end
        self.speakerLabel = speakerLabel
        self.text = text
    }
}

public struct SpeechRecognitionResult: Equatable {
    public let text: String
    public let languageCode: String?
    public let provider: AIBackendProvider
    public let confidence: Double?
    /// Diarized sub-segments when the ASR engine emits speaker labels (e.g. MOSS).
    public let segments: [SpeechRecognitionSegment]

    public init(
        text: String,
        languageCode: String?,
        provider: AIBackendProvider,
        confidence: Double?,
        segments: [SpeechRecognitionSegment] = []
    ) {
        self.text = text
        self.languageCode = languageCode
        self.provider = provider
        self.confidence = confidence
        self.segments = segments
    }
}

public struct TranslationRequest: Equatable, Sendable {
    public let text: String
    public let sourceLanguage: AppLanguage
    public let targetLanguage: AppLanguage
}

public struct TranslationResult: Equatable, Sendable {
    public let sourceText: String
    public let translatedText: String
    public let sourceLanguage: AppLanguage
    public let targetLanguage: AppLanguage
    public let provider: AIBackendProvider
}

/// Incomplete or ambiguous translations must fall back before they are attached to OCR or subtitle rows.
enum TranslationBatch {
    static func orderedTexts(_ responses: [(id: String?, text: String)], count: Int) throws -> [String] {
        let invalid = VTranslatorError.operationFailed("Invalid translation batch response.")
        guard responses.count == count else { throw invalid }
        var ordered = Array(repeating: "", count: count)
        for (id, text) in responses {
            guard let id, let index = Int(id), String(index) == id, ordered.indices.contains(index),
                  ordered[index].isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw invalid }
            ordered[index] = text
        }
        return ordered
    }
}

public enum TranslationMode: String, Codable, CaseIterable, Identifiable, Equatable {
    case textTranslation = "text_translation"
    case liveTranslate = "live_translate"
    case walkieTalkie = "walkie_talkie"
    case conversation
    case copyIsland = "copy_island"
    case voiceReply = "voice_reply"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .textTranslation:
            return "Text Translation"
        case .liveTranslate:
            return "Live Translate"
        case .walkieTalkie:
            return "WalkieTalkie"
        case .conversation:
            return "Conversation"
        case .copyIsland:
            return "Copy Island"
        case .voiceReply:
            return "Voice Reply"
        }
    }
}

public struct PeerTranslationMessage: Codable, Identifiable, Equatable {
    public let version: Int
    public let id: UUID
    public let mode: TranslationMode
    public let senderName: String
    public let sourceLanguage: String
    public let targetLanguage: String
    public let originalText: String
    public let translatedText: String?
    public let isFinal: Bool
    public let timestamp: Date

    public init(
        version: Int = 1,
        id: UUID = UUID(),
        mode: TranslationMode = .conversation,
        senderName: String,
        sourceLanguage: String,
        targetLanguage: String = "",
        originalText: String,
        translatedText: String? = nil,
        isFinal: Bool = true,
        timestamp: Date = Date()
    ) {
        self.version = version
        self.id = id
        self.mode = mode
        self.senderName = senderName
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.originalText = originalText
        self.translatedText = translatedText
        self.isFinal = isFinal
        self.timestamp = timestamp
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case id
        case mode
        case senderName
        case sourceLanguage
        case targetLanguage
        case originalText
        case translatedText
        case isFinal
        case timestamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        mode = try container.decodeIfPresent(TranslationMode.self, forKey: .mode) ?? .conversation
        senderName = try container.decode(String.self, forKey: .senderName)
        sourceLanguage = try container.decode(String.self, forKey: .sourceLanguage)
        targetLanguage = try container.decodeIfPresent(String.self, forKey: .targetLanguage) ?? ""
        originalText = try container.decode(String.self, forKey: .originalText)
        translatedText = try container.decodeIfPresent(String.self, forKey: .translatedText)
        isFinal = try container.decodeIfPresent(Bool.self, forKey: .isFinal) ?? true
        timestamp = try container.decodeIfPresent(Date.self, forKey: .timestamp) ?? Date()
    }
}
