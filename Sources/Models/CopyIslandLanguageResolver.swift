import Foundation
import NaturalLanguage

public struct CopyIslandLanguageSelection: Equatable {
    public let source: AppLanguage
    public let target: AppLanguage
    public let detectedCode: String?
}

public enum CopyIslandLanguageResolver {
    public static func selectChineseTargetLanguages(
        for text: String,
        primary: AppLanguage,
        partner: AppLanguage,
        includeLowQuality: Bool
    ) -> CopyIslandLanguageSelection {
        let chinese = LanguageCatalog.language(for: "zh", includeLowQuality: includeLowQuality)
        let target = partner.code == chinese.code ? primary : partner
        let detectedCode = detectLanguageCode(
            in: text,
            preferredLanguages: [primary.code, partner.code, chinese.code],
            includeLowQuality: includeLowQuality
        )
        let source = detectedCode
            .map { LanguageCatalog.language(for: $0, includeLowQuality: includeLowQuality) }
            ?? target
        let resolvedTarget = source.code == chinese.code ? target : chinese

        return CopyIslandLanguageSelection(
            source: source,
            target: resolvedTarget,
            detectedCode: detectedCode
        )
    }

    public static func selectLanguages(
        for text: String,
        primary: AppLanguage,
        partner: AppLanguage,
        includeLowQuality: Bool
    ) -> CopyIslandLanguageSelection {
        let detectedCode = detectLanguageCode(
            in: text,
            preferredLanguages: [primary.code, partner.code],
            includeLowQuality: includeLowQuality
        )
        let source = detectedCode
            .map { LanguageCatalog.language(for: $0, includeLowQuality: includeLowQuality) }
            ?? partner
        let target = source.code == primary.code ? partner : primary

        return CopyIslandLanguageSelection(source: source, target: target, detectedCode: detectedCode)
    }

    public static func detectLanguageCode(
        in text: String,
        preferredLanguages: [String] = [],
        includeLowQuality: Bool
    ) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if ScreenVietnameseTextHints.isLikelyVietnamese(trimmed),
           LanguageCatalog.languages(includeLowQuality: includeLowQuality).contains(where: { $0.code == "vi" }) {
            return "vi"
        }

        let normalizedPreferred = preferredLanguages.map(EngineCapabilityMatrix.normalizedLanguageCode)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let unconstrained = recognizer.dominantLanguage.flatMap {
            normalizedCatalogCode(for: $0.rawValue, includeLowQuality: includeLowQuality)
        }
        if let unconstrained {
            if normalizedPreferred.isEmpty || normalizedPreferred.contains(unconstrained) {
                return unconstrained
            }
            if trimmed.count >= 64 && !shortTextFalsePositiveCodes.contains(unconstrained) {
                return unconstrained
            }
        }

        if trimmed.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
            return "zh"
        }

        let constraintCodes = normalizedPreferred.count >= 2
            ? Array(Set(normalizedPreferred))
            : Array(Set(normalizedPreferred + LanguageCatalog.defaultCommonLanguageCodes))
        let nlConstraints = constraintCodes.compactMap(nlLanguage(for:))
        if !nlConstraints.isEmpty {
            let constrainedRecognizer = NLLanguageRecognizer()
            constrainedRecognizer.languageConstraints = nlConstraints
            constrainedRecognizer.processString(trimmed)
            if let constrained = constrainedRecognizer.dominantLanguage,
               let mapped = normalizedCatalogCode(for: constrained.rawValue, includeLowQuality: includeLowQuality) {
                return mapped
            }
        }

        if normalizedPreferred.count >= 2 && trimmed.count < 48 {
            return nil
        }
        return unconstrained
    }

    private static let shortTextFalsePositiveCodes: Set<String> = [
        "da", "nb", "nn", "sv", "nl", "af", "et", "ca", "gl", "cy", "la", "ro", "pt", "it"
    ]

    private static func nlLanguage(for code: String) -> NLLanguage? {
        switch EngineCapabilityMatrix.normalizedLanguageCode(code) {
        case "zh": return .simplifiedChinese
        case "zh-hant": return .traditionalChinese
        case "en": return .english
        case "vi": return .vietnamese
        case "ja": return .japanese
        case "ko": return .korean
        case "id": return .indonesian
        case "ms": return .malay
        case "th": return .thai
        case "fr": return .french
        case "de": return .german
        case "es": return .spanish
        case "ru": return .russian
        case "ar": return .arabic
        case "pt": return .portuguese
        case "it": return .italian
        case "hi": return .hindi
        case "tr": return .turkish
        default: return nil
        }
    }

    public static func normalizedCatalogCode(for rawLanguageCode: String, includeLowQuality: Bool) -> String? {
        let lower = rawLanguageCode.lowercased()
        let base = lower.split(separator: "-", maxSplits: 1).first.map(String.init) ?? lower
        let mapped: String

        switch base {
        case "zh", "cmn", "yue":
            mapped = "zh"
        case "fil":
            mapped = "tl"
        case "iw":
            mapped = "he"
        default:
            mapped = base
        }

        let catalog = LanguageCatalog.languages(includeLowQuality: includeLowQuality)
        return catalog.contains { $0.code == mapped } ? mapped : nil
    }
}
