import Foundation

@MainActor
public final class ScreenTranslationService {
    private let modelManager: ModelManager
    private let settings: AppSettings
    private let appleAI: AppleNativeAIService
    private let modelMemory: ModelMemoryCoordinator
    private let translationEngine: TranslationEngine
    private struct CacheKey: Hashable {
        let text: String
        let side: ScreenConversationSide
        let source: String
        let target: String
    }
    private var recentTranslations: [CacheKey: ScreenTranslationCaption] = [:]

    public init(
        modelManager: ModelManager,
        settings: AppSettings,
        appleAI: AppleNativeAIService = AppleNativeAIService(),
        modelMemory: ModelMemoryCoordinator? = nil,
        translationEngine: TranslationEngine? = nil
    ) {
        self.modelManager = modelManager
        self.settings = settings
        self.appleAI = appleAI
        let resolvedModelMemory = modelMemory ?? ModelMemoryCoordinator.shared
        self.modelMemory = resolvedModelMemory
        self.translationEngine = translationEngine ?? resolvedModelMemory.translationEngine
    }

    public func translate(_ recognizedTexts: [RecognizedScreenText]) async -> [ScreenTranslationCaption] {
        guard !recognizedTexts.isEmpty else { return [] }

        var results: [ScreenTranslationCaption?] = Array(repeating: nil, count: recognizedTexts.count)
        var pending: [CacheKey: [Int]] = [:]
        var requests: [CacheKey: TranslationRequest] = [:]
        var orderedPendingKeys: [CacheKey] = []
        for (index, item) in recognizedTexts.enumerated() {
            guard ImageTranslationTextFilter.shouldTranslate(item.text) else { continue }
            let request = makeRequest(item.text)
            guard request.sourceLanguage.code != settings.primaryLanguage.code else { continue }
            guard request.sourceLanguage.code != request.targetLanguage.code else { continue }
            let key = CacheKey(text: ScreenOCRService.normalize(item.text), side: item.conversationSide,
                               source: request.sourceLanguage.code, target: request.targetLanguage.code)
            if let cached = recentTranslations[key] {
                results[index] = cached
            } else {
                if pending[key] == nil {
                    orderedPendingKeys.append(key)
                }
                pending[key, default: []].append(index)
                requests[key] = request
            }
        }

        var keysByPair: [String: [CacheKey]] = [:]
        for key in orderedPendingKeys {
            keysByPair["\(key.source)->\(key.target)", default: []].append(key)
        }

        for pairKeys in keysByPair.values {
            guard !Task.isCancelled, let firstKey = pairKeys.first, let firstReq = requests[firstKey] else { break }
            let pairRequests = pairKeys.compactMap { requests[$0] }
            let useLocal = Self.shouldAttemptLocalTranslation(
                selectedRepo: modelManager.selectedTranslationModel.repo,
                translationState: modelManager.translationState,
                sourceLanguage: firstReq.sourceLanguage,
                targetLanguage: firstReq.targetLanguage
            )

            if !useLocal, pairRequests.count > 1,
               await appleAI.isTranslationInstalled(source: firstReq.sourceLanguage, target: firstReq.targetLanguage),
               let batchResults = try? await appleAI.translateBatchWithTranslationFramework(pairRequests),
               batchResults.count == pairKeys.count {
                for (key, result) in zip(pairKeys, batchResults) {
                    guard let indices = pending[key] else { continue }
                    let caption = caption(from: result).withConversationSide(key.side)
                    recentTranslations[key] = caption
                    for index in indices { results[index] = caption }
                }
                continue
            }

            for key in pairKeys {
                guard !Task.isCancelled, let request = requests[key], let indices = pending[key], let first = indices.first else { continue }
                let caption: ScreenTranslationCaption
                do {
                    let translated = try await translate(request)
                    caption = translated.withConversationSide(key.side)
                    recentTranslations[key] = caption
                } catch {
                    guard !Self.isCancellationError(error) else { continue }
                    caption = ScreenTranslationCaption(
                        sourceText: recognizedTexts[first].text, translatedText: error.localizedDescription,
                        sourceLanguageCode: key.source, targetLanguageCode: key.target,
                        provider: .appleTranslation, conversationSide: key.side
                    )
                }
                for index in indices { results[index] = caption }
            }
        }

        if recentTranslations.count > 80 {
            recentTranslations.removeAll(keepingCapacity: true)
        }

        return results.compactMap { $0 }
    }

    nonisolated public static func isCancellationMessage(_ message: String) -> Bool {
        message.localizedCaseInsensitiveContains("CancellationError")
            || message.localizedCaseInsensitiveContains("cancelled")
            || message.localizedCaseInsensitiveContains("canceled")
    }

    nonisolated private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return isCancellationMessage(error.localizedDescription)
    }

    public func translate(_ text: String) async throws -> ScreenTranslationCaption {
        try await translate(makeRequest(text))
    }

    private func makeRequest(_ text: String) -> TranslationRequest {
        let selection = languageSelection(for: text)
        return TranslationRequest(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceLanguage: selection.source,
            targetLanguage: selection.target
        )
    }

    private func translate(_ request: TranslationRequest) async throws -> ScreenTranslationCaption {
        try Task.checkCancellation()
        if Self.shouldAttemptLocalTranslation(
            selectedRepo: modelManager.selectedTranslationModel.repo,
            translationState: modelManager.translationState,
            sourceLanguage: request.sourceLanguage,
            targetLanguage: request.targetLanguage
        ) {
            do {
                let result = try await MLXRuntime.withTimeout(.seconds(12)) {
                    await self.modelMemory.markLocalModelAccessed()
                    try await self.translationEngine.loadModel(
                        repo: self.modelManager.selectedTranslationModel.repo,
                        directory: self.modelManager.selectedTranslationModelDirectory
                    )
                    let result = try await self.translationEngine.translate(request)
                    await self.modelMemory.markLocalModelAccessed()
                    return result
                }
                return caption(from: result)
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                return try await translateWithApple(request)
            }
        }

        return try await translateWithApple(request)
    }

    nonisolated public static func shouldAttemptLocalTranslation(
        selectedRepo: String,
        translationState: ModelState,
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) -> Bool {
        translationState == .ready
            && EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: selectedRepo,
                sourceCode: sourceLanguage.code,
                targetCode: targetLanguage.code
            )
    }

    private func translateWithApple(_ request: TranslationRequest) async throws -> ScreenTranslationCaption {
        let result = try await appleAI.translateWithTranslationFramework(request)
        return caption(from: result)
    }

    private func caption(from result: TranslationResult) -> ScreenTranslationCaption {
        ScreenTranslationCaption(
            sourceText: result.sourceText,
            translatedText: result.translatedText,
            sourceLanguageCode: result.sourceLanguage.code,
            targetLanguageCode: result.targetLanguage.code,
            provider: result.provider
        )
    }

    private func languageSelection(for text: String) -> CopyIslandLanguageSelection {
        CopyIslandLanguageResolver.selectLanguages(
            for: text,
            primary: settings.primaryLanguage,
            partner: settings.partnerLanguage,
            includeLowQuality: settings.snapshot.enableLowQualityLanguages
        )
    }
}
