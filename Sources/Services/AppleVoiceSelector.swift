import AVFoundation
import Foundation

public struct AppleVoiceCandidate: Equatable {
    public let name: String
    public let identifier: String
    public let language: String
    public let quality: AVSpeechSynthesisVoiceQuality
    public let isNoveltyVoice: Bool
    public let isPersonalVoice: Bool

    public init(
        name: String,
        identifier: String,
        language: String,
        quality: AVSpeechSynthesisVoiceQuality,
        isNoveltyVoice: Bool = false,
        isPersonalVoice: Bool = false
    ) {
        self.name = name
        self.identifier = identifier
        self.language = language
        self.quality = quality
        self.isNoveltyVoice = isNoveltyVoice
        self.isPersonalVoice = isPersonalVoice
    }
}

public enum AppleVoiceSelector {
    public static func selectedVoice(languageCode: String) -> AVSpeechSynthesisVoice? {
        let candidates = candidates(from: AVSpeechSynthesisVoice.speechVoices())
        if let selected = selectedCandidate(languageCode: languageCode, candidates: candidates),
           let voice = AVSpeechSynthesisVoice(identifier: selected.identifier) {
            return voice
        }
        return AVSpeechSynthesisVoice(language: languageCode)
    }

    public static func selectedCandidate(languageCode: String) -> AppleVoiceCandidate? {
        selectedCandidate(languageCode: languageCode, candidates: candidates(from: AVSpeechSynthesisVoice.speechVoices()))
    }

    public static func selectedCandidate(
        languageCode: String,
        candidates: [AppleVoiceCandidate]
    ) -> AppleVoiceCandidate? {
        let candidates = candidates.filter { !$0.isPersonalVoice }
        let normalizedLanguage = normalized(languageCode)
        let exactMatches = candidates.filter {
            normalized($0.language).caseInsensitiveCompare(normalizedLanguage) == .orderedSame
        }
        if let exact = sortedByQuality(exactMatches).first {
            return exact
        }

        guard let baseLanguage = baseLanguageCode(normalizedLanguage) else {
            return nil
        }
        let baseMatches = candidates.filter {
            baseLanguageCode(normalized($0.language))?.caseInsensitiveCompare(baseLanguage) == .orderedSame
        }
        return sortedByQuality(baseMatches).first
    }

    public static func qualityLabel(_ quality: AVSpeechSynthesisVoiceQuality) -> String {
        switch quality {
        case .premium:
            return "Premium"
        case .enhanced:
            return "Enhanced"
        case .default:
            return "Default"
        @unknown default:
            return "Unknown"
        }
    }

    public static func candidates(from voices: [AVSpeechSynthesisVoice]) -> [AppleVoiceCandidate] {
        voices.map {
            AppleVoiceCandidate(
                name: $0.name,
                identifier: $0.identifier,
                language: $0.language,
                quality: $0.quality,
                isNoveltyVoice: isNoveltyVoice($0),
                isPersonalVoice: isPersonalVoice($0)
            )
        }
    }

    private static func sortedByQuality(_ candidates: [AppleVoiceCandidate]) -> [AppleVoiceCandidate] {
        candidates.sorted { lhs, rhs in
            if lhs.isNoveltyVoice != rhs.isNoveltyVoice {
                return !lhs.isNoveltyVoice
            }
            let lhsRank = qualityRank(lhs.quality)
            let rhsRank = qualityRank(rhs.quality)
            if lhsRank != rhsRank {
                return lhsRank > rhsRank
            }
            let lhsPreferredRank = preferredVoiceRank(lhs)
            let rhsPreferredRank = preferredVoiceRank(rhs)
            if lhsPreferredRank != rhsPreferredRank {
                return lhsPreferredRank > rhsPreferredRank
            }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.identifier.localizedStandardCompare(rhs.identifier) == .orderedAscending
        }
    }

    private static func qualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium:
            return 3
        case .enhanced:
            return 2
        case .default:
            return 1
        @unknown default:
            return 0
        }
    }

    private static func normalized(_ languageCode: String) -> String {
        languageCode.replacingOccurrences(of: "_", with: "-").lowercased()
    }

    private static func baseLanguageCode(_ languageCode: String) -> String? {
        languageCode.split(separator: "-").first.map(String.init)
    }

    private static func preferredVoiceRank(_ candidate: AppleVoiceCandidate) -> Int {
        let language = normalized(candidate.language)
        let preferredNames = preferredVoiceNames[language] ?? preferredVoiceNames[baseLanguageCode(language) ?? ""] ?? []
        guard let index = preferredNames.firstIndex(where: {
            $0.caseInsensitiveCompare(candidate.name) == .orderedSame
        }) else {
            return 0
        }
        return preferredNames.count - index
    }

    private static let preferredVoiceNames: [String: [String]] = [
        "en-us": ["Samantha", "Ava", "Allison", "Susan", "Tom", "Nicky"],
        "en": ["Samantha", "Ava", "Allison", "Susan", "Tom", "Nicky"],
        "zh-cn": ["Tingting", "Yu-shu", "Sinji", "Meijia"],
        "zh": ["Tingting", "Yu-shu", "Sinji", "Meijia"],
        "vi-vn": ["Linh"],
        "vi": ["Linh"]
    ]

    private static let noveltyVoiceNames: Set<String> = [
        "Albert", "Bad News", "Bahh", "Bells", "Boing", "Bubbles",
        "Cellos", "Good News", "Jester", "Junior", "Organ", "Superstar",
        "Ralph", "Trinoids", "Whisper", "Wobble", "Zarvox"
    ]

    private static func isNoveltyVoice(_ voice: AVSpeechSynthesisVoice) -> Bool {
        if voice.voiceTraits.contains(.isNoveltyVoice) {
            return true
        }
        return noveltyVoiceNames.contains(voice.name)
            || voice.identifier.localizedCaseInsensitiveContains(".eloquence.")
    }

    private static func isPersonalVoice(_ voice: AVSpeechSynthesisVoice) -> Bool {
        voice.voiceTraits.contains(.isPersonalVoice)
    }
}
