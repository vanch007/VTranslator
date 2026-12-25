import Foundation

public enum EngineCapabilityMatrix {
    public enum LiveCapabilityTier: String, Equatable {
        case nativeStreaming = "nativeStreaming"
        case chunkAdapter = "chunkAdapter"
        case clauseAdapter = "clauseAdapter"
        case utteranceOnly = "utteranceOnly"
        case unsupported = "unsupported"
    }

    public enum LiveTTSPreferredTextUnit: String, Equatable {
        case word
        case clause
        case sentence
        case utterance
    }

    public struct LiveASRCapability: Equatable {
        public let tier: LiveCapabilityTier
        public let acceptsLiveFrames: Bool
        public let emitsPartialText: Bool
        public let emitsFinalSegments: Bool
        public let usesStateCache: Bool
        public let recommendedFrameMs: Int
        public let maxWindowMs: Int
        public let supportsCancellation: Bool
        public let memoryClass: String

        public init(
            tier: LiveCapabilityTier,
            acceptsLiveFrames: Bool,
            emitsPartialText: Bool,
            emitsFinalSegments: Bool,
            usesStateCache: Bool,
            recommendedFrameMs: Int,
            maxWindowMs: Int,
            supportsCancellation: Bool,
            memoryClass: String
        ) {
            self.tier = tier
            self.acceptsLiveFrames = acceptsLiveFrames
            self.emitsPartialText = emitsPartialText
            self.emitsFinalSegments = emitsFinalSegments
            self.usesStateCache = usesStateCache
            self.recommendedFrameMs = recommendedFrameMs
            self.maxWindowMs = maxWindowMs
            self.supportsCancellation = supportsCancellation
            self.memoryClass = memoryClass
        }
    }

    public struct LiveTTSCapability: Equatable {
        public let tier: LiveCapabilityTier
        public let emitsAudioBeforeCompletion: Bool
        public let reportsFirstAudioChunk: Bool
        public let requiresFullUtterance: Bool
        public let preferredTextUnit: LiveTTSPreferredTextUnit
        public let supportsCancellation: Bool
        public let supportsHeadphoneNonblocking: Bool
        public let pausesCaptureForSpeakerPlayback: Bool
        public let sampleRate: Int?
        public let bufferFormat: String
        public let memoryClass: String

        public init(
            tier: LiveCapabilityTier,
            emitsAudioBeforeCompletion: Bool,
            reportsFirstAudioChunk: Bool,
            requiresFullUtterance: Bool,
            preferredTextUnit: LiveTTSPreferredTextUnit,
            supportsCancellation: Bool,
            supportsHeadphoneNonblocking: Bool,
            pausesCaptureForSpeakerPlayback: Bool,
            sampleRate: Int?,
            bufferFormat: String,
            memoryClass: String
        ) {
            self.tier = tier
            self.emitsAudioBeforeCompletion = emitsAudioBeforeCompletion
            self.reportsFirstAudioChunk = reportsFirstAudioChunk
            self.requiresFullUtterance = requiresFullUtterance
            self.preferredTextUnit = preferredTextUnit
            self.supportsCancellation = supportsCancellation
            self.supportsHeadphoneNonblocking = supportsHeadphoneNonblocking
            self.pausesCaptureForSpeakerPlayback = pausesCaptureForSpeakerPlayback
            self.sampleRate = sampleRate
            self.bufferFormat = bufferFormat
            self.memoryClass = memoryClass
        }
    }

    public static let qwen3ASRLanguageNames: [String: String] = [
        "zh": "Chinese",
        "yue": "Cantonese",
        "en": "English",
        "ar": "Arabic",
        "de": "German",
        "fr": "French",
        "es": "Spanish",
        "pt": "Portuguese",
        "id": "Indonesian",
        "it": "Italian",
        "ko": "Korean",
        "ru": "Russian",
        "th": "Thai",
        "vi": "Vietnamese",
        "ja": "Japanese",
        "tr": "Turkish",
        "hi": "Hindi",
        "ms": "Malay",
        "nl": "Dutch",
        "sv": "Swedish",
        "da": "Danish",
        "fi": "Finnish",
        "pl": "Polish",
        "cs": "Czech",
        "tl": "Filipino",
        "fil": "Filipino",
        "fa": "Persian",
        "el": "Greek",
        "ro": "Romanian",
        "hu": "Hungarian",
        "mk": "Macedonian"
    ]

    public static let qwen3ASRGGUFRepo = "cstr/qwen3-asr-0.6b-GGUF"

    public static let hyMT3LanguageCodes: Set<String> = [
        "zh", "zh-hant", "en", "fr", "pt", "es", "ja", "tr", "ru", "ar",
        "ko", "th", "it", "de", "vi", "ms", "id", "tl", "hi", "pl",
        "cs", "nl", "km", "my", "fa", "gu", "ur", "te", "mr", "he",
        "bn", "ta", "uk", "bo", "kk", "mn", "ug", "yue", "af", "am",
        "as", "bg", "ca", "da", "el", "et", "eu", "fi", "gl", "hr",
        "hu", "ka", "kn", "lo", "lt", "mk", "ro", "sk", "sv"
    ]
    public static let hyMT2LanguageCodes: Set<String> = hyMT3LanguageCodes
    public static let hyMT2ChinesePivotCodes: Set<String> = ["zh", "zh-hant", "yue"]
    public static let piperTTSLanguageCodes: Set<String> = [
        "ar", "bg", "ca", "cs", "cy", "da", "de", "el", "en", "es",
        "eu", "fa", "fi", "fr", "hi", "hu", "id", "is", "it", "ka",
        "kk", "ku", "lb", "lv", "ml", "ne", "nl", "no", "pl", "pt",
        "ro", "ru", "sk", "sl", "sq", "sr", "sv", "sw", "te", "tr",
        "uk", "ur", "vi", "zh", "zh-hant", "yue"
    ]

    public static let mmsTTSAudioAssetSubdirectories: [String: String] = [
        "en": "eng",
        "id": "ind",
        "ms": "zlm",
        "th": "tha",
        "vi": "vie"
    ]

    public static let defaultScreenOCRRecognitionLanguages: [String] = [
        "vi-VN", "en-US", "zh-Hans", "zh-Hant"
    ]

    public static func normalizedLanguageCode(_ code: String) -> String {
        let lower = code
            .replacingOccurrences(of: "_", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if lower == "zh-hant" || lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" {
            return "zh-hant"
        }
        if lower == "zh-hans" || lower == "zh-cn" || lower == "zh-sg" {
            return "zh"
        }
        if lower == "fil" {
            return "tl"
        }

        return lower
            .split(separator: "-", maxSplits: 1)
            .first
            .map(String.init) ?? lower
    }

    public static func qwen3ASRLanguageName(for code: String) -> String? {
        qwen3ASRLanguageNames[normalizedLanguageCode(code)]
    }

    public static func mlxAudioASRLanguageName(for code: String, modelRepo: String) -> String? {
        guard isQwen3ASR(repo: modelRepo) else { return nil }
        return qwen3ASRLanguageName(for: code)
    }

    public static func supportsMLXAudioASR(languageCode: String, modelRepo: String) -> Bool {
        mlxAudioASRLanguageName(for: languageCode, modelRepo: modelRepo) != nil
    }

    public static func liveASRCapability(modelRepo: String, languageCode: String) -> LiveASRCapability {
        guard supportsMLXAudioASR(languageCode: languageCode, modelRepo: modelRepo) else {
            return LiveASRCapability(
                tier: .unsupported,
                acceptsLiveFrames: false,
                emitsPartialText: false,
                emitsFinalSegments: false,
                usesStateCache: false,
                recommendedFrameMs: 0,
                maxWindowMs: 0,
                supportsCancellation: false,
                memoryClass: "unsupported"
            )
        }
        return LiveASRCapability(
            tier: .chunkAdapter,
            acceptsLiveFrames: false,
            emitsPartialText: true,
            emitsFinalSegments: true,
            usesStateCache: true,
            recommendedFrameMs: 0,
            maxWindowMs: 2_400,
            supportsCancellation: true,
            memoryClass: "medium"
        )
    }

    public static func appleSpeechLiveASRCapability(isSupported: Bool) -> LiveASRCapability {
        LiveASRCapability(
            tier: isSupported ? .nativeStreaming : .unsupported,
            acceptsLiveFrames: isSupported,
            emitsPartialText: isSupported,
            emitsFinalSegments: isSupported,
            usesStateCache: false,
            recommendedFrameMs: isSupported ? 160 : 0,
            maxWindowMs: isSupported ? 2_400 : 0,
            supportsCancellation: true,
            memoryClass: isSupported ? "system" : "unsupported"
        )
    }

    public static func supportsMLXTranslation(modelRepo: String, sourceCode: String, targetCode: String) -> Bool {
        let source = normalizedLanguageCode(sourceCode)
        let target = normalizedLanguageCode(targetCode)
        guard source != target else { return false }
        guard modelRepo == "illitan/Hy-MT3-1.8B-4bit" else { return false }
        return hyMT3LanguageCodes.contains(source) && hyMT3LanguageCodes.contains(target)
    }

    public static func supportsHyMT2Translation(sourceCode: String, targetCode: String) -> Bool {
        let source = normalizedLanguageCode(sourceCode)
        let target = normalizedLanguageCode(targetCode)
        guard hyMT2LanguageCodes.contains(source), hyMT2LanguageCodes.contains(target) else {
            return false
        }

        return hyMT2ChinesePivotCodes.contains(source) || hyMT2ChinesePivotCodes.contains(target)
    }

    public static func unsupportedTranslationReason(source: AppLanguage, target: AppLanguage) -> String {
        "\(source.name) to \(target.name) is unsupported by the selected local translation model."
    }

    public static func piperTTSLanguage(for languageCode: String) -> String? {
        let normalized = normalizedLanguageCode(languageCode)
        guard piperTTSLanguageCodes.contains(normalized) else { return nil }
        switch normalized {
        case "zh-hant", "yue":
            return "zh"
        default:
            return normalized
        }
    }

    public static func supportsPiperTTS(languageCode: String) -> Bool {
        piperTTSLanguage(for: languageCode) != nil
    }

    public static func mmsTTSAssetSubdirectory(for languageCode: String) -> String? {
        mmsTTSAudioAssetSubdirectories[normalizedLanguageCode(languageCode)]
    }

    public static func supportsMMSTTS(languageCode: String) -> Bool {
        mmsTTSAssetSubdirectory(for: languageCode) != nil
    }

    public static func supportsMLXTTS(modelRepo: String, languageCode: String) -> Bool {
        if isPiperTTS(repo: modelRepo) {
            return false
        }
        if isMMSTTS(repo: modelRepo) {
            return supportsMMSTTS(languageCode: languageCode)
        }
        return false
    }

    public static func liveTTSCapability(modelRepo: String, languageCode: String) -> LiveTTSCapability {
        if isPiperTTS(repo: modelRepo) {
            let supported = supportsPiperTTS(languageCode: languageCode)
            return LiveTTSCapability(
                tier: supported ? .nativeStreaming : .unsupported,
                emitsAudioBeforeCompletion: supported,
                reportsFirstAudioChunk: supported,
                requiresFullUtterance: false,
                preferredTextUnit: .clause,
                supportsCancellation: true,
                supportsHeadphoneNonblocking: true,
                pausesCaptureForSpeakerPlayback: true,
                sampleRate: 22_050,
                bufferFormat: "monoFloatPCM",
                memoryClass: supported ? "medium" : "unsupported"
            )
        }

        if isMMSTTS(repo: modelRepo) {
            let supported = supportsMMSTTS(languageCode: languageCode)
            return LiveTTSCapability(
                tier: supported ? .clauseAdapter : .unsupported,
                emitsAudioBeforeCompletion: false,
                reportsFirstAudioChunk: false,
                requiresFullUtterance: true,
                preferredTextUnit: .clause,
                supportsCancellation: true,
                supportsHeadphoneNonblocking: true,
                pausesCaptureForSpeakerPlayback: true,
                sampleRate: nil,
                bufferFormat: "monoFloatPCM",
                memoryClass: supported ? "medium" : "unsupported"
            )
        }

        return LiveTTSCapability(
            tier: .utteranceOnly,
            emitsAudioBeforeCompletion: false,
            reportsFirstAudioChunk: false,
            requiresFullUtterance: true,
            preferredTextUnit: .utterance,
            supportsCancellation: true,
            supportsHeadphoneNonblocking: false,
            pausesCaptureForSpeakerPlayback: true,
            sampleRate: nil,
            bufferFormat: "systemUtterance",
            memoryClass: "system"
        )
    }

    public static func appleSystemTTSLiveCapability(isSupported: Bool = true) -> LiveTTSCapability {
        LiveTTSCapability(
            tier: isSupported ? .nativeStreaming : .unsupported,
            emitsAudioBeforeCompletion: isSupported,
            reportsFirstAudioChunk: isSupported,
            requiresFullUtterance: false,
            preferredTextUnit: .clause,
            supportsCancellation: true,
            supportsHeadphoneNonblocking: true,
            pausesCaptureForSpeakerPlayback: true,
            sampleRate: nil,
            bufferFormat: "AVAudioPCMBuffer",
            memoryClass: isSupported ? "system" : "unsupported"
        )
    }

    public static func shouldUseSystemTTS(modelRepo: String, languageCode: String) -> Bool {
        if isPiperTTS(repo: modelRepo) {
            return !supportsPiperTTS(languageCode: languageCode)
        }
        if isMMSTTS(repo: modelRepo) {
            return !supportsMMSTTS(languageCode: languageCode)
        }
        return false
    }

    public static func isCrispASRGGUF(repo: String) -> Bool {
        repo == qwen3ASRGGUFRepo
    }

    public static func isQwen3ASR(repo: String) -> Bool {
        repo == qwen3ASRGGUFRepo || repo.lowercased().contains("qwen3-asr")
    }

    public static func isPiperTTS(repo: String) -> Bool {
        let lower = repo.lowercased()
        return lower == "vanch007/vtranslator-piper-tts-int8" || lower.contains("piper-tts")
    }

    public static func isMMSTTS(repo: String) -> Bool {
        repo.lowercased() == "willwade/mms-tts-multilingual-models-onnx"
    }

}
