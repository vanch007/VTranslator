import Foundation

/// The input and language choices that own a displayed or in-flight result.
struct TextTranslationDraft: Equatable {
    let text: String
    let source: String
    let target: String
    let bridge: String
    let secondTargetEnabled: Bool

    func sharesPrimaryTranslation(with other: Self) -> Bool {
        text == other.text && source == other.source && target == other.target
    }
}

public enum TextTranslationOutputPlanner {
    public static func resultLanguages(
        source: AppLanguage,
        primaryTarget: AppLanguage,
        bridgeTarget: AppLanguage
    ) -> [AppLanguage] {
        var languages: [AppLanguage] = [primaryTarget]
        let sourceCode = EngineCapabilityMatrix.normalizedLanguageCode(source.code)
        let primaryCode = EngineCapabilityMatrix.normalizedLanguageCode(primaryTarget.code)
        let bridgeCode = EngineCapabilityMatrix.normalizedLanguageCode(bridgeTarget.code)

        if bridgeCode != sourceCode, bridgeCode != primaryCode {
            languages.append(bridgeTarget)
        }

        return languages
    }
}
