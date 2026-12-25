import AVFoundation
import Foundation

#if canImport(FoundationModels)
import FoundationModels
#endif

#if canImport(Speech)
import Speech
#endif

#if canImport(Translation)
import Translation
#endif

public struct AppleAIAvailability: Equatable {
    public let foundationModelsAvailable: Bool
    public let foundationModelsStatus: String
    public let foundationModelsDetail: String
    public let speechAnalyzerAvailable: Bool
    public let speechStatus: String
    public let speechDetail: String
    public let translationStatus: String
    public let systemTTSAvailable: Bool
    public let systemTTSStatus: String
    public let systemTTSDetail: String
    public let detail: String
}

public struct AppleTranslationFrameworkDiagnostic: Codable, Equatable {
    public let sourceIdentifier: String
    public let targetIdentifier: String
    public let availabilityStatus: String
    public let prepareSucceeded: Bool
    public let translationSucceeded: Bool
    public let translatedText: String?
    public let error: String?
}

#if canImport(Translation)
@available(iOS 26.0, macOS 26.0, *)
private actor AppleTranslationSessionPool {
    static let shared = AppleTranslationSessionPool()
    private var sessions: [String: TranslationSession] = [:]

    private func cacheKey(source: Locale.Language, target: Locale.Language) -> String {
        "\(source.languageCode?.identifier ?? "")_\(target.languageCode?.identifier ?? "")"
    }

    func session(source: Locale.Language, target: Locale.Language) async throws -> TranslationSession {
        let key = cacheKey(source: source, target: target)
        if let existing = sessions[key] {
            return existing
        }
        let session: TranslationSession
        if #available(iOS 26.4, macOS 26.4, *) {
            session = TranslationSession(
                installedSource: source,
                target: target,
                preferredStrategy: .lowLatency
            )
        } else {
            session = TranslationSession(installedSource: source, target: target)
        }
        try await session.prepareTranslation()
        sessions[key] = session
        return session
    }

    func removeSession(source: Locale.Language, target: Locale.Language) {
        sessions.removeValue(forKey: cacheKey(source: source, target: target))
    }
}
#endif

public final class AppleNativeAIService {
    public init() {}

    public func availability(source: AppLanguage, target: AppLanguage) async -> AppleAIAvailability {
        let foundation = await foundationModelsStatus(source: source, target: target)
        let speech = await speechAvailability(for: source)
        let translation = await translationAvailability(source: source, target: target)
        let tts = systemTTSAvailability(for: target)

        return AppleAIAvailability(
            foundationModelsAvailable: foundation.available,
            foundationModelsStatus: foundation.status,
            foundationModelsDetail: foundation.detail,
            speechAnalyzerAvailable: speech.available,
            speechStatus: speech.status,
            speechDetail: speech.detail,
            translationStatus: translation,
            systemTTSAvailable: tts.available,
            systemTTSStatus: tts.status,
            systemTTSDetail: tts.detail,
            detail: foundation.detail
        )
    }

    public func isTranslationInstalled(source: AppLanguage, target: AppLanguage) async -> Bool {
        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *) {
            let status = await LanguageAvailability().status(
                from: translationLanguage(for: source),
                to: translationLanguage(for: target)
            )
            return status == .installed
        }
        #endif
        return false
    }

    public func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        do {
            return try await translateWithFoundationModels(request)
        } catch {
            if error is CancellationError { throw error }
            try Task.checkCancellation()
            return try await translateWithTranslationFramework(request)
        }
    }

    public func translateWithFoundationModels(_ request: TranslationRequest) async throws -> TranslationResult {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else {
                throw VTranslatorError.backendUnavailable(foundationModelUnavailableMessage(model.availability))
            }

            let sourceLocale = Locale(identifier: request.sourceLanguage.ttsCode)
            let targetLocale = Locale(identifier: request.targetLanguage.ttsCode)
            guard model.supportsLocale(sourceLocale), model.supportsLocale(targetLocale) else {
                throw VTranslatorError.unsupportedLanguagePair(request.sourceLanguage.name, request.targetLanguage.name)
            }

            let prompt = """
            Translate the text from \(request.sourceLanguage.name) to \(request.targetLanguage.name).
            Return only the translated text, with no explanation.

            Text:
            \(request.text)
            """

            let session = LanguageModelSession(
                model: model,
                instructions: "You are a precise translation engine. Output only the requested translation."
            )
            let response = try await session.respond(
                to: prompt,
                options: GenerationOptions(temperature: 0.1, maximumResponseTokens: 600)
            )
            return TranslationResult(
                sourceText: request.text,
                translatedText: response.content.cleanedModelText(),
                sourceLanguage: request.sourceLanguage,
                targetLanguage: request.targetLanguage,
                provider: .appleFoundationModels
            )
        }
        #endif

        throw VTranslatorError.backendUnavailable("Apple Foundation Models requires iOS 26 and Apple Intelligence.")
    }

    public func translateWithTranslationFramework(_ request: TranslationRequest) async throws -> TranslationResult {
        #if canImport(Translation)
        if #available(iOS 26.0, macOS 26.0, *) {
            let source = translationLanguage(for: request.sourceLanguage)
            let target = translationLanguage(for: request.targetLanguage)
            let status = await LanguageAvailability().status(from: source, to: target)

            guard status != .unsupported else {
                throw VTranslatorError.unsupportedLanguagePair(request.sourceLanguage.name, request.targetLanguage.name)
            }

            try Task.checkCancellation()
            let session = try await AppleTranslationSessionPool.shared.session(source: source, target: target)
            try Task.checkCancellation()
            let response: TranslationSession.Response
            do {
                response = try await session.translate(request.text)
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                await AppleTranslationSessionPool.shared.removeSession(source: source, target: target)
                let freshSession = try await AppleTranslationSessionPool.shared.session(source: source, target: target)
                response = try await freshSession.translate(request.text)
            }

            return TranslationResult(
                sourceText: request.text,
                translatedText: response.targetText.cleanedModelText(),
                sourceLanguage: request.sourceLanguage,
                targetLanguage: request.targetLanguage,
                provider: .appleTranslation
            )
        }
        #endif
        throw VTranslatorError.backendUnavailable("Apple Translation framework is unavailable on this OS.")
    }

    public func translateBatchWithTranslationFramework(_ requests: [TranslationRequest]) async throws -> [TranslationResult] {
        guard let first = requests.first else { return [] }
        guard requests.allSatisfy({
            $0.sourceLanguage.code == first.sourceLanguage.code
                && $0.targetLanguage.code == first.targetLanguage.code
        }) else {
            throw VTranslatorError.operationFailed("Batch translation requires one language pair.")
        }

        #if canImport(Translation)
        if #available(iOS 26.0, macOS 26.0, *) {
            let source = translationLanguage(for: first.sourceLanguage)
            let target = translationLanguage(for: first.targetLanguage)
            let status = await LanguageAvailability().status(from: source, to: target)

            guard status != .unsupported else {
                throw VTranslatorError.unsupportedLanguagePair(first.sourceLanguage.name, first.targetLanguage.name)
            }

            try Task.checkCancellation()
            let session = try await AppleTranslationSessionPool.shared.session(source: source, target: target)
            try Task.checkCancellation()
            let batch = requests.enumerated().map { index, request in
                TranslationSession.Request(sourceText: request.text, clientIdentifier: String(index))
            }
            let responses: [TranslationSession.Response]
            do {
                responses = try await session.translations(from: batch)
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                await AppleTranslationSessionPool.shared.removeSession(source: source, target: target)
                let freshSession = try await AppleTranslationSessionPool.shared.session(source: source, target: target)
                responses = try await freshSession.translations(from: batch)
            }
            try Task.checkCancellation()
            let texts = try TranslationBatch.orderedTexts(
                responses.map { ($0.clientIdentifier, $0.targetText.cleanedModelText()) },
                count: requests.count
            )
            return zip(requests, texts).map { request, text in
                TranslationResult(
                    sourceText: request.text,
                    translatedText: text,
                    sourceLanguage: request.sourceLanguage,
                    targetLanguage: request.targetLanguage,
                    provider: .appleTranslation
                )
            }
        }
        #endif
        throw VTranslatorError.backendUnavailable("Apple Translation framework is unavailable on this OS.")
    }

    public func translationFrameworkDiagnostic(
        source: AppLanguage,
        target: AppLanguage,
        text: String
    ) async -> AppleTranslationFrameworkDiagnostic {
        let sourceIdentifier = translationLanguageIdentifier(for: source)
        let targetIdentifier = translationLanguageIdentifier(for: target)
        #if canImport(Translation)
        if #available(iOS 26.0, macOS 26.0, *) {
            let sourceLanguage = translationLanguage(for: source)
            let targetLanguage = translationLanguage(for: target)
            let status = await LanguageAvailability().status(from: sourceLanguage, to: targetLanguage)
            let statusText = Self.translationAvailabilityStatusText(status)

            guard status != .unsupported else {
                return AppleTranslationFrameworkDiagnostic(
                    sourceIdentifier: sourceIdentifier,
                    targetIdentifier: targetIdentifier,
                    availabilityStatus: statusText,
                    prepareSucceeded: false,
                    translationSucceeded: false,
                    translatedText: nil,
                    error: "\(source.name) to \(target.name) is unsupported by Apple Translation on this runtime."
                )
            }

            do {
                let session = TranslationSession(installedSource: sourceLanguage, target: targetLanguage)
                try await session.prepareTranslation()
                do {
                    let response = try await session.translate(text)
                    return AppleTranslationFrameworkDiagnostic(
                        sourceIdentifier: sourceIdentifier,
                        targetIdentifier: targetIdentifier,
                        availabilityStatus: statusText,
                        prepareSucceeded: true,
                        translationSucceeded: true,
                        translatedText: response.targetText.cleanedModelText(),
                        error: nil
                    )
                } catch {
                    return AppleTranslationFrameworkDiagnostic(
                        sourceIdentifier: sourceIdentifier,
                        targetIdentifier: targetIdentifier,
                        availabilityStatus: statusText,
                        prepareSucceeded: true,
                        translationSucceeded: false,
                        translatedText: nil,
                        error: error.localizedDescription
                    )
                }
            } catch {
                return AppleTranslationFrameworkDiagnostic(
                    sourceIdentifier: sourceIdentifier,
                    targetIdentifier: targetIdentifier,
                    availabilityStatus: statusText,
                    prepareSucceeded: false,
                    translationSucceeded: false,
                    translatedText: nil,
                    error: error.localizedDescription
                )
            }
        }
        #endif
        return AppleTranslationFrameworkDiagnostic(
            sourceIdentifier: sourceIdentifier,
            targetIdentifier: targetIdentifier,
            availabilityStatus: "Unavailable",
            prepareSucceeded: false,
            translationSucceeded: false,
            translatedText: nil,
            error: "Apple Translation framework is unavailable on this OS."
        )
    }

    public func generateWithFoundationModels(
        prompt: String,
        instructions: String = "You are a helpful on-device assistant.",
        maximumResponseTokens: Int = 600
    ) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            guard case .available = model.availability else {
                throw VTranslatorError.backendUnavailable(foundationModelUnavailableMessage(model.availability))
            }

            let session = LanguageModelSession(model: model, instructions: instructions)
            let response = try await session.respond(
                to: prompt,
                options: GenerationOptions(temperature: 0.2, maximumResponseTokens: maximumResponseTokens)
            )
            return response.content.cleanedModelText()
        }
        #endif
        throw VTranslatorError.backendUnavailable("Apple Foundation Models requires iOS 26 and Apple Intelligence.")
    }

    private func foundationModelsStatus(source: AppLanguage, target: AppLanguage) async -> (available: Bool, status: String, detail: String) {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                let sourceSupported = model.supportsLocale(Locale(identifier: source.ttsCode))
                let targetSupported = model.supportsLocale(Locale(identifier: target.ttsCode))
                if sourceSupported && targetSupported {
                    return (true, "Available", "Apple Intelligence on-device model is ready for this language pair.")
                }
                return (false, "Language Unsupported", "Apple Foundation Models is ready, but this language pair is not supported.")
            case .unavailable:
                return (false, "Unavailable", foundationModelUnavailableMessage(model.availability))
            @unknown default:
                return (false, "Unknown", "Apple Foundation Models returned an unknown availability state.")
            }
        }
        #endif
        return (false, "Requires iOS 26", "Apple Foundation Models requires iOS 26 and Apple Intelligence.")
    }

    private func speechAvailability(for language: AppLanguage) async -> (available: Bool, status: String, detail: String) {
        #if canImport(Speech)
        if #available(iOS 26.0, macOS 26.0, *) {
            guard SpeechTranscriber.isAvailable else {
                return (false, "Unavailable", "Apple SpeechTranscriber is not available on this device.")
            }
            let locale = Locale(identifier: language.ttsCode)
            if let supportedLocale = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                return (true, "Offline Available", "Apple SpeechTranscriber supports on-device recognition for \(supportedLocale.identifier).")
            }
            return (false, "Language Unsupported", "Apple SpeechTranscriber does not support \(language.name).")
        } else {
            let locale = Locale(identifier: language.ttsCode)
            if let recognizer = SFSpeechRecognizer(locale: locale),
               recognizer.supportsOnDeviceRecognition {
                return (true, "Offline Available", "Apple SFSpeechRecognizer supports on-device recognition for \(locale.identifier).")
            }
            if SFSpeechRecognizer(locale: locale) != nil {
                return (false, "Offline Unavailable", "Apple Speech supports \(locale.identifier), but not on-device recognition.")
            }
            return (false, "Language Unsupported", "Apple Speech does not support \(language.name).")
        }
        #else
        return (false, "Unavailable", "Apple Speech is unavailable on this platform.")
        #endif
    }

    private func systemTTSAvailability(for language: AppLanguage) -> (available: Bool, status: String, detail: String) {
        if let voice = AppleVoiceSelector.selectedCandidate(languageCode: language.ttsCode) {
            let quality = AppleVoiceSelector.qualityLabel(voice.quality)
            return (true, "Available", "Apple system voice: \(voice.name) (\(voice.language), \(quality)).")
        }
        if let voice = AppleVoiceSelector.selectedVoice(languageCode: language.ttsCode) {
            return (true, "Available", "Apple system voice: \(voice.name) (\(voice.language)).")
        }
        return (false, "Voice Missing", "No Apple system TTS voice is installed for \(language.name).")
    }

    private func translationAvailability(source: AppLanguage, target: AppLanguage) async -> String {
        #if canImport(Translation)
        if #available(iOS 18.0, macOS 15.0, *) {
            let sourceLanguage = translationLanguage(for: source)
            let targetLanguage = translationLanguage(for: target)
            let status = await LanguageAvailability().status(from: sourceLanguage, to: targetLanguage)
            switch status {
            case .installed:
                return "Installed"
            case .supported:
                return "Supported"
            case .unsupported:
                return "Unsupported"
            @unknown default:
                return "Unknown"
            }
        }
        #endif
        return "Unavailable"
    }

    private func translationLanguage(for language: AppLanguage) -> Locale.Language {
        Locale.Language(identifier: translationLanguageIdentifier(for: language))
    }

    private func translationLanguageIdentifier(for language: AppLanguage) -> String {
        switch language.code {
        case "zh":
            return "zh-Hans"
        case "pt":
            return "pt-PT"
        default:
            return language.code
        }
    }

    #if canImport(Translation)
    @available(iOS 18.0, macOS 15.0, *)
    private static func translationAvailabilityStatusText(_ status: LanguageAvailability.Status) -> String {
        switch status {
        case .installed:
            return "installed"
        case .supported:
            return "supported"
        case .unsupported:
            return "unsupported"
        @unknown default:
            return "unknown"
        }
    }
    #endif

    private func foundationModelUnavailableMessage(_ availability: Any) -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *),
           let typedAvailability = availability as? SystemLanguageModel.Availability {
            switch typedAvailability {
            case .available:
                return "Apple Foundation Models is available."
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return "This device is not eligible for Apple Intelligence on-device models."
                case .appleIntelligenceNotEnabled:
                    return "Apple Intelligence is not enabled in Settings."
                case .modelNotReady:
                    return "The Apple Intelligence on-device model is not ready yet."
                @unknown default:
                    return "Apple Foundation Models is unavailable for an unknown reason."
                }
            @unknown default:
                return "Apple Foundation Models returned an unknown availability state."
            }
        }
        #endif
        return "Apple Foundation Models is unavailable."
    }
}

private extension String {
    func cleanedModelText() -> String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }
}
