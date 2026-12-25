import Foundation

public struct AppLanguage: Codable, Hashable, Identifiable, Sendable {
    public let code: String
    public let name: String
    public let nativeName: String
    public let ttsCode: String
    public let isLowQuality: Bool
    public let textOnly: Bool

    public var id: String { code }

    public var menuTitle: String {
        nativeName == name ? name : "\(name) / \(nativeName)"
    }
}

public enum LanguageCatalog {
    public static let defaultCommonLanguageCodes: [String] = ["zh", "en", "vi", "id", "ms", "th"]

    public static let primary: [AppLanguage] = [
        .init(code: "ar", name: "Arabic", nativeName: "العربية", ttsCode: "ar", isLowQuality: false, textOnly: false),
        .init(code: "bg", name: "Bulgarian", nativeName: "Български", ttsCode: "bg-BG", isLowQuality: false, textOnly: false),
        .init(code: "ca", name: "Catalan", nativeName: "Català", ttsCode: "ca-ES", isLowQuality: false, textOnly: false),
        .init(code: "zh", name: "Chinese", nativeName: "中文", ttsCode: "zh-CN", isLowQuality: false, textOnly: false),
        .init(code: "hr", name: "Croatian", nativeName: "Hrvatski", ttsCode: "hr-HR", isLowQuality: false, textOnly: false),
        .init(code: "cs", name: "Czech", nativeName: "Čeština", ttsCode: "cs-CZ", isLowQuality: false, textOnly: false),
        .init(code: "da", name: "Danish", nativeName: "Dansk", ttsCode: "da-DK", isLowQuality: false, textOnly: false),
        .init(code: "nl", name: "Dutch", nativeName: "Nederlands", ttsCode: "nl-NL", isLowQuality: false, textOnly: false),
        .init(code: "en", name: "English", nativeName: "English", ttsCode: "en-US", isLowQuality: false, textOnly: false),
        .init(code: "fi", name: "Finnish", nativeName: "Suomi", ttsCode: "fi-FI", isLowQuality: false, textOnly: false),
        .init(code: "fr", name: "French", nativeName: "Français", ttsCode: "fr-FR", isLowQuality: false, textOnly: false),
        .init(code: "gl", name: "Galician", nativeName: "Galego", ttsCode: "gl-ES", isLowQuality: false, textOnly: false),
        .init(code: "de", name: "German", nativeName: "Deutsch", ttsCode: "de-DE", isLowQuality: false, textOnly: false),
        .init(code: "el", name: "Greek", nativeName: "Ελληνικά", ttsCode: "el-GR", isLowQuality: false, textOnly: false),
        .init(code: "id", name: "Indonesian", nativeName: "Bahasa Indonesia", ttsCode: "id-ID", isLowQuality: false, textOnly: false),
        .init(code: "it", name: "Italian", nativeName: "Italiano", ttsCode: "it-IT", isLowQuality: false, textOnly: false),
        .init(code: "ja", name: "Japanese", nativeName: "日本語", ttsCode: "ja-JP", isLowQuality: false, textOnly: false),
        .init(code: "ko", name: "Korean", nativeName: "한국어", ttsCode: "ko-KR", isLowQuality: false, textOnly: false),
        .init(code: "ms", name: "Malay", nativeName: "Melayu", ttsCode: "ms-MY", isLowQuality: false, textOnly: false),
        .init(code: "mk", name: "Macedonian", nativeName: "Македонски", ttsCode: "mk-MK", isLowQuality: false, textOnly: false),
        .init(code: "pl", name: "Polish", nativeName: "Polski", ttsCode: "pl-PL", isLowQuality: false, textOnly: false),
        .init(code: "pt", name: "Portuguese", nativeName: "Português", ttsCode: "pt-PT", isLowQuality: false, textOnly: false),
        .init(code: "ro", name: "Romanian", nativeName: "Română", ttsCode: "ro-RO", isLowQuality: false, textOnly: false),
        .init(code: "ru", name: "Russian", nativeName: "Русский", ttsCode: "ru-RU", isLowQuality: false, textOnly: false),
        .init(code: "sk", name: "Slovak", nativeName: "Slovenčina", ttsCode: "sk-SK", isLowQuality: false, textOnly: false),
        .init(code: "es", name: "Spanish", nativeName: "Español", ttsCode: "es-ES", isLowQuality: false, textOnly: false),
        .init(code: "sv", name: "Swedish", nativeName: "Svenska", ttsCode: "sv-SE", isLowQuality: false, textOnly: false),
        .init(code: "ta", name: "Tamil", nativeName: "தமிழ்", ttsCode: "ta-IN", isLowQuality: false, textOnly: false),
        .init(code: "th", name: "Thai", nativeName: "ไทย", ttsCode: "th-TH", isLowQuality: false, textOnly: false),
        .init(code: "tr", name: "Turkish", nativeName: "Türkçe", ttsCode: "tr-TR", isLowQuality: false, textOnly: false),
        .init(code: "uk", name: "Ukrainian", nativeName: "Українська", ttsCode: "uk-UA", isLowQuality: false, textOnly: false),
        .init(code: "ur", name: "Urdu", nativeName: "اردو", ttsCode: "ur-PK", isLowQuality: false, textOnly: false),
        .init(code: "vi", name: "Vietnamese", nativeName: "Tiếng Việt", ttsCode: "vi-VN", isLowQuality: false, textOnly: false)
    ]

    public static let lowQuality: [AppLanguage] = [
        .init(code: "af", name: "Afrikaans", nativeName: "Afrikaans", ttsCode: "af-ZA", isLowQuality: true, textOnly: false),
        .init(code: "am", name: "Amharic", nativeName: "አማርኛ", ttsCode: "am-ET", isLowQuality: true, textOnly: false),
        .init(code: "as", name: "Assamese", nativeName: "অসমীয়া", ttsCode: "as-IN", isLowQuality: true, textOnly: false),
        .init(code: "bn", name: "Bangla", nativeName: "বাংলা", ttsCode: "bn-BD", isLowQuality: true, textOnly: false),
        .init(code: "eu", name: "Basque", nativeName: "Euskara", ttsCode: "eu-ES", isLowQuality: true, textOnly: false),
        .init(code: "et", name: "Estonian", nativeName: "Eesti", ttsCode: "et-EE", isLowQuality: true, textOnly: false),
        .init(code: "gu", name: "Gujarati", nativeName: "ગુજરાતી", ttsCode: "gu-IN", isLowQuality: true, textOnly: false),
        .init(code: "he", name: "Hebrew", nativeName: "עברית", ttsCode: "he-IL", isLowQuality: true, textOnly: false),
        .init(code: "hi", name: "Hindi", nativeName: "हिन्दी", ttsCode: "hi-IN", isLowQuality: true, textOnly: false),
        .init(code: "hu", name: "Hungarian", nativeName: "Magyar", ttsCode: "hu-HU", isLowQuality: true, textOnly: false),
        .init(code: "ka", name: "Georgian", nativeName: "ქართული", ttsCode: "ka-GE", isLowQuality: true, textOnly: false),
        .init(code: "kn", name: "Kannada", nativeName: "ಕನ್ನಡ", ttsCode: "kn-IN", isLowQuality: true, textOnly: false),
        .init(code: "kk", name: "Kazakh", nativeName: "Қазақ", ttsCode: "kk-KZ", isLowQuality: true, textOnly: false),
        .init(code: "lo", name: "Lao", nativeName: "ລາວ", ttsCode: "lo-LA", isLowQuality: true, textOnly: false),
        .init(code: "lt", name: "Lithuanian", nativeName: "Lietuvių", ttsCode: "lt-LT", isLowQuality: true, textOnly: false),
        .init(code: "tl", name: "Tagalog", nativeName: "Tagalog", ttsCode: "fil-PH", isLowQuality: true, textOnly: true)
    ]

    public static func languages(includeLowQuality: Bool) -> [AppLanguage] {
        includeLowQuality ? (primary + lowQuality).sorted { $0.name < $1.name } : primary
    }

    public static func languages(
        matching codes: [String],
        includeLowQuality: Bool
    ) -> [AppLanguage] {
        let available = languages(includeLowQuality: includeLowQuality)
        var seen = Set<String>()
        return codes.compactMap { code in
            let normalized = EngineCapabilityMatrix.normalizedLanguageCode(code)
            guard !seen.contains(normalized),
                  let language = available.first(where: { EngineCapabilityMatrix.normalizedLanguageCode($0.code) == normalized }) else {
                return nil
            }
            seen.insert(normalized)
            return language
        }
    }

    public static func language(for code: String, includeLowQuality: Bool = true) -> AppLanguage {
        languages(includeLowQuality: includeLowQuality).first { $0.code == code }
            ?? primary.first { $0.code == "en" }
            ?? AppLanguage(code: "en", name: "English", nativeName: "English", ttsCode: "en-US", isLowQuality: false, textOnly: false)
    }

    public static func speechName(for code: String) -> String {
        switch code {
        case "zh":
            return "Chinese"
        case "en":
            return "English"
        case "ja":
            return "Japanese"
        case "ko":
            return "Korean"
        case "de":
            return "German"
        case "es":
            return "Spanish"
        case "fr":
            return "French"
        case "it":
            return "Italian"
        case "pt":
            return "Portuguese"
        case "ru":
            return "Russian"
        default:
            return language(for: code).name
        }
    }

    public static func qwen3ASRLanguageName(for code: String) -> String? {
        EngineCapabilityMatrix.qwen3ASRLanguageName(for: code)
    }

    public static func mlxAudioASRLanguageName(for code: String, modelRepo: String) -> String? {
        EngineCapabilityMatrix.mlxAudioASRLanguageName(for: code, modelRepo: modelRepo)
    }
}
