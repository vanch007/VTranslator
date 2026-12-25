import ExtensionKit
import NaturalLanguage
import SwiftUI
import Translation
import TranslationUIProvider

// Uses Apple's on-device TranslationSession instead of the main app's ~1 GB
// 4-bit MLX LLM because ExtensionKit translation provider processes enforce
// strict memory limits that cannot safely host a quantized LLM runtime.
@available(iOS 18.4, *)
@main
final class VTranslatorTranslationProviderExtension: TranslationUIProviderExtension {
    required init() {}

    var body: some TranslationUIProviderExtensionScene {
        TranslationUIProviderSelectedTextScene { context in
            VTranslatorTranslationProviderView(context: context)
        }
    }
}

private struct SharedLanguagePreferences: Codable {
    let primaryLanguageCode: String
    let partnerLanguageCode: String
    let bridgeLanguageCode: String?

    private static let stateKey = "VTranslator.WidgetState.v1"
    private static let defaultAppGroupID = "group.com.vanch.VTranslator"

    static var appGroupID: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "VTAppGroupIdentifier") as? String,
           !configured.isEmpty,
           !configured.contains("$(") {
            return configured
        }
        return defaultAppGroupID
    }

    static func load(defaults: UserDefaults? = UserDefaults(suiteName: appGroupID)) -> SharedLanguagePreferences? {
        guard let defaults,
              let data = defaults.data(forKey: stateKey) else {
            return nil
        }
        return try? JSONDecoder().decode(SharedLanguagePreferences.self, from: data)
    }
}

@available(iOS 18.4, *)
struct VTranslatorTranslationProviderView: View {
    @State private var context: any TranslationUIProviderContext
    @State private var translatedText = ""
    @State private var statusText = "Ready"
    @State private var isTranslating = false

    init(context: any TranslationUIProviderContext) {
        _context = State(initialValue: context)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(sourceText.isEmpty ? "No selected text." : sourceText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(4)
                .textSelection(.enabled)

            if isTranslating {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Translating with VTranslator")
                        .font(.headline)
                }
            } else if !translatedText.isEmpty {
                Text(translatedText)
                    .font(.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(statusText)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button(action: startTranslation) {
                    Label("Translate", systemImage: "translate")
                }
                .buttonStyle(.borderedProminent)
                .disabled(sourceText.isEmpty || isTranslating)

                Button(action: replaceText) {
                    Label("Replace", systemImage: "arrowshape.turn.up.left.fill")
                }
                .buttonStyle(.bordered)
                .disabled(translatedText.isEmpty || !context.allowsReplacement)
            }
        }
        .padding(12)
        .task {
            guard translatedText.isEmpty, !sourceText.isEmpty else { return }
            startTranslation()
        }
    }

    private var sourceText: String {
        guard let inputText = context.inputText else { return "" }
        return String(inputText.characters).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func startTranslation() {
        guard !isTranslating, !sourceText.isEmpty else { return }
        isTranslating = true
        statusText = "Preparing translation..."

        Task {
            do {
                let result = try await translate(sourceText)
                await MainActor.run {
                    translatedText = result
                    statusText = "Done"
                    isTranslating = false
                }
            } catch {
                await MainActor.run {
                    statusText = error.localizedDescription
                    isTranslating = false
                }
            }
        }
    }

    private func translate(_ text: String) async throws -> String {
        guard #available(iOS 26.0, *) else {
            throw ProviderError.requiresModernIOS
        }

        let source = detectedSourceLanguage(for: text)
        let target = targetLanguage(for: source)
        let status = await LanguageAvailability().status(from: source, to: target)
        guard status != .unsupported else {
            throw ProviderError.unsupportedLanguagePair
        }

        let session = TranslationSession(installedSource: source, target: target)
        try await session.prepareTranslation()
        let response = try await session.translate(text)
        return response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func detectedSourceLanguage(for text: String) -> Locale.Language {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let code = recognizer.dominantLanguage?.rawValue ?? "en"
        return normalizedLocaleLanguage(for: code)
    }

    private func targetLanguage(for source: Locale.Language) -> Locale.Language {
        let sourceKey = baseLanguageCode(source.minimalIdentifier)
        if let prefs = SharedLanguagePreferences.load() {
            let primaryKey = baseLanguageCode(prefs.primaryLanguageCode)
            let partnerKey = baseLanguageCode(prefs.partnerLanguageCode)
            if !primaryKey.isEmpty, sourceKey != primaryKey {
                return normalizedLocaleLanguage(for: prefs.primaryLanguageCode)
            }
            if !partnerKey.isEmpty, sourceKey != partnerKey {
                return normalizedLocaleLanguage(for: prefs.partnerLanguageCode)
            }
            if let bridge = prefs.bridgeLanguageCode, !bridge.isEmpty, baseLanguageCode(bridge) != sourceKey {
                return normalizedLocaleLanguage(for: bridge)
            }
        }

        // Safe fallback when App Group state is unavailable (for example,
        // before opening the main app or under a restricted signing profile).
        if let preferred = Locale.preferredLanguages.first {
            let preferredKey = baseLanguageCode(preferred)
            if !preferredKey.isEmpty, preferredKey != sourceKey {
                return normalizedLocaleLanguage(for: preferred)
            }
        }
        return sourceKey == "en"
            ? Locale.Language(identifier: "zh-Hans")
            : Locale.Language(identifier: "en")
    }

    private func baseLanguageCode(_ code: String) -> String {
        let lower = code
            .replacingOccurrences(of: "_", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if lower == "zh-hant" || lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" {
            return "zh-hant"
        }
        if lower.hasPrefix("zh") || lower.hasPrefix("cmn") || lower.hasPrefix("yue") {
            return "zh"
        }
        if lower == "fil" {
            return "tl"
        }
        return lower.split(separator: "-", maxSplits: 1).first.map(String.init) ?? lower
    }

    private func normalizedLocaleLanguage(for code: String) -> Locale.Language {
        let lower = code
            .replacingOccurrences(of: "_", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if lower == "zh-hant" || lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" {
            return Locale.Language(identifier: "zh-Hant")
        }
        if lower.hasPrefix("zh") || lower.hasPrefix("cmn") || lower.hasPrefix("yue") {
            return Locale.Language(identifier: "zh-Hans")
        }
        if lower.hasPrefix("pt") {
            return Locale.Language(identifier: "pt-PT")
        }
        if lower == "fil" || lower == "tl" {
            return Locale.Language(identifier: "tl")
        }
        let base = lower.split(separator: "-", maxSplits: 1).first.map(String.init) ?? lower
        return Locale.Language(identifier: base)
    }

    private func replaceText() {
        guard !translatedText.isEmpty else { return }
        context.finish(translation: AttributedString(translatedText))
    }
}

private enum ProviderError: LocalizedError {
    case requiresModernIOS
    case unsupportedLanguagePair

    var errorDescription: String? {
        switch self {
        case .requiresModernIOS:
            return "VTranslator system translation overlay requires iOS 26 or later."
        case .unsupportedLanguagePair:
            return "This language pair is not supported by Apple Translation on this device."
        }
    }
}
