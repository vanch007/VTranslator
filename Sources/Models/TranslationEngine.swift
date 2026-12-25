import Foundation
import MLX
import MLXLMCommon
import MLXLLM
#if canImport(MLXHuggingFace)
import MLXHuggingFace
import HuggingFace
import Tokenizers
#endif

public actor TranslationEngine {
    private final class UnsafeSendableBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private struct PrefixCacheKey: Hashable {
        let modelKey: String
        let scope: String
    }

    private final class PrefixCacheEntry {
        let tokens: [Int]
        let kvCache: [KVCache]

        init(tokens: [Int], kvCache: [KVCache]) {
            self.tokens = tokens
            self.kvCache = kvCache
        }
    }

    private var modelContainer: ModelContainer?
    private var loadedRepo: String?
    private var loadedModelKey: String?
    private var modelLoadTasks: [String: Task<ModelContainer, Error>] = [:]
    private var modelLoadGeneration: UInt64 = 0
    private var prefixCacheEntries: [PrefixCacheKey: PrefixCacheEntry] = [:]
    private var prefixCacheOrder: [PrefixCacheKey] = []
    private let maxPrefixCacheEntries = 4

    public init() {}

    public func loadModel() async throws {
        try await loadModel(repo: ModelManager.translationModels[0].repo)
    }

    /// Initialize the local MLX LLM translation model.
    public func loadModel(repo: String) async throws {
        try await loadModel(repo: repo, directory: nil)
    }

    /// Initialize the local MLX LLM translation model from the app-managed cache.
    public func loadModel(repo: String, directory: URL?) async throws {
        try Task.checkCancellation()
        let modelKey = directory?.standardizedFileURL.path ?? repo
        guard modelContainer == nil || loadedModelKey != modelKey else { return }

        #if canImport(MLXHuggingFace)
        if let directory {
            try Self.validateSupportedModelType(in: directory)
        }

        if loadedModelKey != modelKey, modelLoadTasks[modelKey] == nil, modelContainer != nil || !modelLoadTasks.isEmpty {
            await unloadModel()
            try Task.checkCancellation()
        }
        let generation = modelLoadGeneration
        let loadTask: Task<ModelContainer, Error>
        if let inFlightTask = modelLoadTasks[modelKey] {
            loadTask = inFlightTask
        } else {
            let configuration = directory.map {
                ModelConfiguration(directory: $0)
            } ?? ModelConfiguration(id: repo)
            let newTask = Task {
                try await MLXRuntime.run {
                    try await #huggingFaceLoadModelContainer(configuration: configuration)
                }
            }
            modelLoadTasks[modelKey] = newTask
            loadTask = newTask
        }

        do {
            let container = try await loadTask.value
            guard generation == modelLoadGeneration else {
                throw CancellationError()
            }
            modelLoadTasks[modelKey] = nil
            guard modelContainer == nil || loadedModelKey != modelKey else { return }
            modelContainer = container
            loadedModelKey = modelKey
            loadedRepo = repo
        } catch {
            if modelLoadTasks[modelKey] == loadTask {
                modelLoadTasks[modelKey] = nil
            }
            throw error
        }
        #else
        throw VTranslatorError.backendUnavailable("MLX HuggingFace loader is not linked.")
        #endif
    }

    nonisolated static func modelPrompt(repo: String?, source: AppLanguage, target: AppLanguage, text: String) -> String? {
        switch repo {
        case ModelManager.hyMT3Repo:
            return "Translate the following text into \(target.name). Note that you should only output the translated result without any additional explanation:\n\n\(text)"
        default:
            return nil
        }
    }

    public func translate(text: String, sourceLang: String, targetLang: String) async throws -> String {
        let source = AppLanguage(code: sourceLang, name: sourceLang, nativeName: sourceLang, ttsCode: sourceLang, isLowQuality: false, textOnly: false)
        let target = AppLanguage(code: targetLang, name: targetLang, nativeName: targetLang, ttsCode: targetLang, isLowQuality: false, textOnly: false)
        let result = try await translate(TranslationRequest(text: text, sourceLanguage: source, targetLanguage: target))
        return result.translatedText
    }

    public func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        let prompt = Self.modelPrompt(
            repo: loadedRepo, source: request.sourceLanguage, target: request.targetLanguage, text: request.text
        ) ?? """
        Translate from \(request.sourceLanguage.name) to \(request.targetLanguage.name).
        Output only the direct translation. Do not add notes, quotes, markdown, or explanations.

        Text:
        \(request.text)

        Translation:
        """

        let sourceCount = max(1, request.text.count)
        let maxTokens = max(24, min(480, sourceCount * 3 + 24))
        let scope = "\(request.sourceLanguage.code)->\(request.targetLanguage.code):std"
        let rawText = try await respond(to: prompt, maxTokens: maxTokens, prefixScope: scope)
        let translated = Self.cleanTranslation(rawText)

        guard !translated.isEmpty else {
            throw VTranslatorError.operationFailed("The local translation model returned an empty response.")
        }

        return TranslationResult(
            sourceText: request.text,
            translatedText: translated,
            sourceLanguage: request.sourceLanguage,
            targetLanguage: request.targetLanguage,
            provider: .mlxLLM
        )
    }

    public func translateBatch(_ requests: [TranslationRequest]) async throws -> [TranslationResult] {
        guard let first = requests.first else { return [] }
        guard requests.allSatisfy({
            $0.sourceLanguage.code == first.sourceLanguage.code
                && $0.targetLanguage.code == first.targetLanguage.code
        }) else {
            throw VTranslatorError.operationFailed("Batch translation requires one language pair.")
        }

        if loadedRepo == ModelManager.hyMT3Repo {
            // Dedicated translation models can discard list numbering. Preserve segment boundaries.
            guard let modelContainer else {
                throw VTranslatorError.modelMissing("Translation LLM")
            }
            let key = loadedModelKey
            let scope = "\(first.sourceLanguage.code)->\(first.targetLanguage.code):std"
            return try await MLXRuntime.run {
                var results: [TranslationResult] = []
                results.reserveCapacity(requests.count)
                for request in requests {
                    try Task.checkCancellation()
                    guard key == loadedModelKey else { throw CancellationError() }
                    let prompt = Self.modelPrompt(
                        repo: loadedRepo, source: request.sourceLanguage, target: request.targetLanguage, text: request.text
                    ) ?? """
                    Translate from \(request.sourceLanguage.name) to \(request.targetLanguage.name).
                    Output only the direct translation. Do not add notes, quotes, markdown, or explanations.

                    Text:
                    \(request.text)

                    Translation:
                    """
                    let sourceCount = max(1, request.text.count)
                    let maxTokens = max(24, min(480, sourceCount * 3 + 24))
                    let rawText = try await self.respondLocked(
                        container: modelContainer,
                        to: prompt,
                        maxTokens: maxTokens,
                        prefixScope: scope
                    )
                    let translated = Self.cleanTranslation(rawText)
                    guard !translated.isEmpty else {
                        throw VTranslatorError.operationFailed("The local translation model returned an empty response.")
                    }
                    results.append(
                        TranslationResult(
                            sourceText: request.text,
                            translatedText: translated,
                            sourceLanguage: request.sourceLanguage,
                            targetLanguage: request.targetLanguage,
                            provider: .mlxLLM
                        )
                    )
                }
                return results
            }
        }
        let items = requests.enumerated().map { index, request in
            "\(index + 1). \(request.text.replacingOccurrences(of: "\n", with: " "))"
        }.joined(separator: "\n")
        let prompt = """
        Translate each numbered item from \(first.sourceLanguage.name) to \(first.targetLanguage.name).
        Return exactly \(requests.count) numbered lines, preserving the same numbers and order.
        Do not merge items. Do not add notes, quotes, markdown, or explanations.

        Items:
        \(items)

        Translations:
        """

        let totalCount = requests.reduce(0) { $0 + $1.text.count }
        let maxTokens = max(48, min(960, totalCount * 3 + requests.count * 16))
        let rawText = try await respond(to: prompt, maxTokens: maxTokens)
        guard let translatedItems = Self.parseBatchTranslations(rawText, expectedCount: requests.count) else {
            throw VTranslatorError.operationFailed("The local translation model returned an invalid batch response.")
        }

        return zip(requests, translatedItems).map { request, translated in
            TranslationResult(
                sourceText: request.text,
                translatedText: translated,
                sourceLanguage: request.sourceLanguage,
                targetLanguage: request.targetLanguage,
                provider: .mlxLLM
            )
        }
    }

    public func translateLiveParagraph(_ request: LiveContextualTranslationRequest) async throws -> TranslationResult {
        try await translateLiveParagraph(request, enforceTargetLanguage: false)
    }

    public func retryLiveParagraphInTargetLanguage(
        _ request: LiveContextualTranslationRequest
    ) async throws -> TranslationResult {
        try await translateLiveParagraph(request, enforceTargetLanguage: true)
    }

    private func translateLiveParagraph(
        _ request: LiveContextualTranslationRequest,
        enforceTargetLanguage: Bool
    ) async throws -> TranslationResult {
        let context = request.context.enumerated().map { index, pair in
            """
            \(index + 1). \(pair.sourceText.replacingOccurrences(of: "\n", with: " ")) => \(pair.translatedText.replacingOccurrences(of: "\n", with: " "))
            """
        }.joined(separator: "\n")
        let contextBlock = context.isEmpty ? "none" : context
        let targetLanguageGuard: String
        if enforceTargetLanguage, request.targetLanguage.code == "zh" {
            targetLanguageGuard = """
            REQUIRED OUTPUT LANGUAGE: Simplified Chinese.
            The answer must contain Chinese characters. Do not answer in English or Vietnamese.
            """
        } else {
            targetLanguageGuard = "REQUIRED OUTPUT LANGUAGE: \(request.targetLanguage.name)."
        }
        let prompt = Self.modelPrompt(
            repo: loadedRepo, source: request.sourceLanguage, target: request.targetLanguage, text: request.currentText
        ) ?? """
        You are translating live subtitles from \(request.sourceLanguage.name) to \(request.targetLanguage.name).
        \(targetLanguageGuard)
        PRIOR_CONTEXT is reference only. Never output or retranslate PRIOR_CONTEXT.
        Translate only CURRENT_TEXT.
        Return one concise direct translation. No labels, notes, markdown, quotes, or explanations.

        PRIOR_CONTEXT:
        \(contextBlock)

        CURRENT_TEXT:
        \(request.currentText)

        DIRECT_TRANSLATION:
        """

        let scope = "\(request.sourceLanguage.code)->\(request.targetLanguage.code):live:\(enforceTargetLanguage)"
        let rawText = try await respond(
            to: prompt,
            maxTokens: Self.liveTranslationMaxTokens(
                sourceText: request.currentText,
                targetLanguageCode: request.targetLanguage.code,
                isFinal: request.isFinal
            ),
            prefixScope: scope
        )
        let translated = Self.cleanLiveTranslation(
            rawText,
            sourceText: request.currentText,
            targetLanguage: request.targetLanguage,
            context: request.context,
            isFinal: request.isFinal
        )

        guard !translated.isEmpty else {
            throw VTranslatorError.operationFailed("The local translation model returned an empty response.")
        }

        return TranslationResult(
            sourceText: request.currentText,
            translatedText: translated,
            sourceLanguage: request.sourceLanguage,
            targetLanguage: request.targetLanguage,
            provider: .mlxLLM
        )
    }

    public func unloadModel() async {
        await MLXRuntime.withExclusiveAccess { access in
            unloadModel(using: access)
        }
    }

    func unloadModel(using access: MLXRuntime.ExclusiveAccess) {
        modelLoadGeneration &+= 1
        modelLoadTasks.values.forEach { $0.cancel() }
        modelLoadTasks.removeAll()
        prefixCacheEntries.removeAll()
        prefixCacheOrder.removeAll()
        modelContainer = nil
        loadedModelKey = nil
        loadedRepo = nil
        Memory.clearCache()
    }

    private func respond(to prompt: String, maxTokens: Int, prefixScope: String? = nil) async throws -> String {
        guard let modelContainer else {
            throw VTranslatorError.modelMissing("Translation LLM")
        }
        return try await MLXRuntime.run {
            try await self.respondLocked(
                container: modelContainer,
                to: prompt,
                maxTokens: maxTokens,
                prefixScope: prefixScope
            )
        }
    }

    private func respondLocked(
        container: ModelContainer,
        to prompt: String,
        maxTokens: Int,
        prefixScope: String?
    ) async throws -> String {
        let instructions: String? = loadedRepo == ModelManager.hyMT3Repo
            ? nil
            : "You are an offline translation engine. Return only the direct translation."
        let parameters = GenerateParameters(maxTokens: maxTokens, temperature: 0.0, topP: 0.9)
        let additionalContext: [String: any Sendable]? = nil

        var messages: [Chat.Message] = []
        if let instructions {
            messages.append(.system(instructions))
        }
        messages.append(.user(prompt))

        let userInput = UserInput(
            chat: messages,
            processing: .init(resize: CGSize(width: 512, height: 512)),
            tools: nil,
            additionalContext: additionalContext
        )
        let fullInput = try await container.prepare(input: userInput)
        let fullTokens = fullInput.text.tokens.asArray(Int.self)

        let cacheKey = prefixScope.flatMap { scope in
            loadedModelKey.map { PrefixCacheKey(modelKey: $0, scope: scope) }
        }
        let cachedEntry = cacheKey.flatMap { prefixCacheEntries[$0] }

        let (tokenizer, modelConfiguration) = await (
            container.tokenizer,
            container.configuration
        )
        let model = await container.perform { context in
            UnsafeSendableBox(context.model)
        }.value

        let kvCache: [KVCache]
        let workingInput: LMInput
        if let cachedEntry,
           fullTokens.count >= 12,
           canTrimPromptCache(cachedEntry.kvCache) {
            let lcp = Self.longestCommonPrefixLength(cachedEntry.tokens, fullTokens)
            if lcp >= 8 && lcp < fullTokens.count {
                let cloned = cachedEntry.kvCache.map { $0.copy() }
                let excess = cachedEntry.tokens.count - lcp
                if excess == 0 || trimPromptCache(cloned, numTokens: excess) == excess {
                    kvCache = cloned
                    workingInput = LMInput(text: LMInput.Text(tokens: MLXArray(Array(fullTokens[lcp...]))))
                } else {
                    kvCache = model.newCache(parameters: parameters)
                    workingInput = fullInput
                }
            } else {
                kvCache = model.newCache(parameters: parameters)
                workingInput = fullInput
            }
        } else {
            kvCache = model.newCache(parameters: parameters)
            workingInput = fullInput
        }

        let iterator = try TokenIterator(
            input: workingInput,
            model: model,
            cache: kvCache,
            parameters: parameters
        )
        let (genStream, genTask) = MLXLMCommon.generateTask(
            promptTokenCount: workingInput.text.tokens.size,
            modelConfiguration: modelConfiguration,
            tokenizer: tokenizer,
            iterator: iterator,
            tools: nil
        )

        var output = ""
        for await item in genStream {
            if let chunk = item.chunk {
                output += chunk
            }
        }
        await genTask.value

        if let cacheKey,
           fullTokens.count >= 12,
           canTrimPromptCache(kvCache),
           let currentOffset = kvCache.first?.offset {
            let saveLen = min(fullTokens.count - 1, 96)
            if saveLen >= 8 && currentOffset >= saveLen {
                let snapshot = kvCache.map { $0.copy() }
                let trimAmount = currentOffset - saveLen
                if trimAmount == 0 || trimPromptCache(snapshot, numTokens: trimAmount) == trimAmount {
                    eval(snapshot.flatMap { $0.innerState() })
                    storePrefixCache(
                        PrefixCacheEntry(tokens: Array(fullTokens[0..<saveLen]), kvCache: snapshot),
                        for: cacheKey
                    )
                }
            }
        }

        return output
    }

    private func storePrefixCache(_ entry: PrefixCacheEntry, for key: PrefixCacheKey) {
        prefixCacheEntries[key] = entry
        prefixCacheOrder.removeAll { $0 == key }
        prefixCacheOrder.append(key)
        while prefixCacheOrder.count > maxPrefixCacheEntries {
            let evicted = prefixCacheOrder.removeFirst()
            prefixCacheEntries.removeValue(forKey: evicted)
        }
    }

    nonisolated static func longestCommonPrefixLength(_ lhs: [Int], _ rhs: [Int]) -> Int {
        let limit = min(lhs.count, rhs.count)
        var idx = 0
        while idx < limit, lhs[idx] == rhs[idx] {
            idx += 1
        }
        return idx
    }

    private func makeSession(_ container: ModelContainer, maxTokens: Int) -> ChatSession {
        ChatSession(
            container,
            instructions: loadedRepo == ModelManager.hyMT3Repo
                ? nil : "You are an offline translation engine. Return only the direct translation.",
            generateParameters: GenerateParameters(maxTokens: maxTokens, temperature: 0.0, topP: 0.9),
            additionalContext: nil
        )
    }

    nonisolated static func isSupportedMLXLLMModelType(_ modelType: String) -> Bool {
        supportedMLXLLMModelTypes.contains(modelType)
    }

    nonisolated static func modelType(in directory: URL) throws -> String {
        let configURL = directory.appendingPathComponent("config.json")
        let data = try Data(contentsOf: configURL)
        let config = try JSONDecoder().decode(BaseModelTypeConfiguration.self, from: data)
        return config.modelType
    }

    private nonisolated static func validateSupportedModelType(in directory: URL) throws {
        let type = try modelType(in: directory)
        guard isSupportedMLXLLMModelType(type) else {
            throw VTranslatorError.backendUnavailable(
                "Local MLX LLM does not support model_type '\(type)' on iOS. Select a supported local model."
            )
        }
    }

    private nonisolated static func cleanTranslation(_ text: String) -> String {
        var cleaned = removeThinkBlocks(from: text).trimmingCharacters(in: .whitespacesAndNewlines)
        if let marker = cleaned.range(of: "Translation:", options: [.caseInsensitive, .backwards]) {
            cleaned = String(cleaned[marker.upperBound...])
        }
        if let marker = cleaned.range(of: "DIRECT_TRANSLATION:", options: [.caseInsensitive, .backwards]) {
            cleaned = String(cleaned[marker.upperBound...])
        }
        return cleaned
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    nonisolated static func cleanLiveTranslationForTesting(
        _ text: String,
        sourceText: String,
        targetLanguageCode: String = "zh",
        context: [LiveTranslationContextPair] = [],
        isFinal: Bool = true
    ) -> String {
        cleanLiveTranslation(
            text,
            sourceText: sourceText,
            targetLanguage: AppLanguage(
                code: targetLanguageCode,
                name: targetLanguageCode,
                nativeName: targetLanguageCode,
                ttsCode: targetLanguageCode,
                isLowQuality: false,
                textOnly: false
            ),
            context: context,
            isFinal: isFinal
        )
    }

    nonisolated static func liveTranslationCharacterLimitForTesting(
        sourceText: String,
        targetLanguageCode: String,
        isFinal: Bool = true
    ) -> Int {
        liveTranslationCharacterLimit(
            sourceText: sourceText,
            targetLanguageCode: targetLanguageCode,
            isFinal: isFinal
        )
    }

    private nonisolated static func cleanLiveTranslation(
        _ text: String,
        sourceText: String,
        targetLanguage: AppLanguage,
        context: [LiveTranslationContextPair],
        isFinal: Bool = true
    ) -> String {
        var cleaned = removeThinkBlocks(from: text)
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let marker = lastOutputMarker(in: cleaned) {
            cleaned = String(cleaned[marker.upperBound...])
        }
        cleaned = removeInlineStopSections(from: cleaned)

        let sourceFingerprint = normalizedFingerprint(sourceText)
        let contextFingerprints = Set(
            context.flatMap { pair in
                [normalizedFingerprint(pair.sourceText), normalizedFingerprint(pair.translatedText)]
            }.filter { !$0.isEmpty }
        )

        var lines: [String] = []
        for rawLine in cleaned.components(separatedBy: .newlines) {
            var line = normalizeLiveTranslationLine(rawLine)
            guard !line.isEmpty else { continue }
            if isLiveStopLine(line) {
                break
            }
            if let stripped = stripLiveOutputLabel(from: line) {
                line = stripped
            }
            line = normalizeLiveTranslationLine(line)
            guard !line.isEmpty else { continue }
            let fingerprint = normalizedFingerprint(line)
            if fingerprint == sourceFingerprint || contextFingerprints.contains(fingerprint) {
                continue
            }
            if isPromptEchoLine(line) {
                continue
            }
            lines.append(line)
        }

        var result = lines.joined(separator: compactTargetLanguage(targetLanguage.code) ? "" : " ")
        if result.isEmpty {
            result = cleanTranslation(cleaned)
        }
        result = stripLiveOutputLabel(from: result) ?? result
        result = normalizeLiveTranslationLine(result)
        result = removeInlineStopSections(from: result)
        result = removeExplanatoryTail(from: result)
        result = normalizeLiveTranslationLine(result)

        return enforceLiveTranslationLength(
            result,
            sourceText: sourceText,
            targetLanguageCode: targetLanguage.code,
            isFinal: isFinal
        )
    }

    nonisolated static func parseBatchTranslationsForTesting(_ text: String, expectedCount: Int) -> [String]? {
        parseBatchTranslations(text, expectedCount: expectedCount)
    }

    private nonisolated static func parseBatchTranslations(_ text: String, expectedCount: Int) -> [String]? {
        guard expectedCount > 0 else { return [] }
        let cleaned = cleanTranslation(text)
        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { !$0.lowercased().hasPrefix("translations:") }

        var numbered = Array(repeating: "", count: expectedCount)
        var seen = Set<Int>()
        for line in lines {
            guard let parsed = parseNumberedBatchLine(line),
                  parsed.index >= 1,
                  parsed.index <= expectedCount,
                  !parsed.text.isEmpty else {
                continue
            }
            numbered[parsed.index - 1] = parsed.text
            seen.insert(parsed.index)
        }
        if seen.count == expectedCount, numbered.allSatisfy({ !$0.isEmpty }) {
            return numbered
        }

        let stripped = lines
            .map(stripNumberPrefix)
            .filter { !$0.isEmpty }
        if stripped.count == expectedCount {
            return stripped
        }
        return nil
    }

    private nonisolated static func parseNumberedBatchLine(_ line: String) -> (index: Int, text: String)? {
        let pattern = #"^\s*[\[\(]?(\d{1,3})[\]\)]?\s*(?:[\.\:\-\t、）]\s*)?(.+?)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              match.numberOfRanges == 3,
              let indexRange = Range(match.range(at: 1), in: line),
              let textRange = Range(match.range(at: 2), in: line),
              let index = Int(line[indexRange]) else {
            return nil
        }
        let text = String(line[textRange])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return (index, text)
    }

    private nonisolated static func stripNumberPrefix(_ line: String) -> String {
        guard let parsed = parseNumberedBatchLine(line) else {
            return line.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return parsed.text
    }

    private nonisolated static func removeThinkBlocks(from text: String) -> String {
        var cleaned = text
        while let start = cleaned.range(of: "<think>", options: [.caseInsensitive]) {
            guard let end = cleaned.range(
                of: "</think>",
                options: [.caseInsensitive],
                range: start.upperBound..<cleaned.endIndex
            ) else {
                cleaned.removeSubrange(start.lowerBound..<cleaned.endIndex)
                break
            }
            cleaned.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return cleaned
    }

    private nonisolated static func lastOutputMarker(in text: String) -> Range<String.Index>? {
        let markers = [
            "DIRECT_TRANSLATION:",
            "Direct translation:",
            "Translation:",
            "Translated text:",
            "Output:",
            "Answer:",
            "译文：",
            "译文:",
            "翻译：",
            "翻译:",
            "<translation>"
        ]
        return markers.compactMap {
            text.range(of: $0, options: [.caseInsensitive, .backwards])
        }.max { lhs, rhs in
            lhs.lowerBound < rhs.lowerBound
        }
    }

    private nonisolated static func removeInlineStopSections(from text: String) -> String {
        let markers = [
            "\nSOURCE:",
            "\nSource:",
            "\nCURRENT_TEXT:",
            "\nCurrent text:",
            "\nPRIOR_CONTEXT:",
            "\nPrior context:",
            "\nContext:",
            "\nNote:",
            "\nExplanation:",
            "\n原文：",
            "\n原文:",
            "\n上下文：",
            "\n上下文:",
            "\n说明：",
            "\n说明:"
        ]
        var result = text
        for marker in markers {
            if let range = result.range(of: marker, options: [.caseInsensitive]) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result
    }

    private nonisolated static func removeExplanatoryTail(from text: String) -> String {
        let markers = [
            "这里需要注意",
            "需要注意",
            "结合上下文",
            "语气应该",
            "可以理解为",
            "意思是",
            "说明：",
            "说明:",
            "备注：",
            "备注:",
            "注意：",
            "注意:",
            "Note:",
            "Explanation:",
            "This means",
            "In context",
            "The tone should"
        ]
        var result = text
        for marker in markers {
            if let range = result.range(of: marker, options: [.caseInsensitive]) {
                result = String(result[..<range.lowerBound])
            }
        }
        return result
    }

    private nonisolated static func normalizeLiveTranslationLine(_ line: String) -> String {
        var cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(">") || cleaned.hasPrefix("-") || cleaned.hasPrefix("*") {
            cleaned.removeFirst()
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        cleaned = stripNumberPrefix(cleaned)
        cleaned = cleaned
            .replacingOccurrences(of: "</translation>", with: "", options: [.caseInsensitive])
            .replacingOccurrences(of: "<translation>", with: "", options: [.caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’"))
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func stripLiveOutputLabel(from line: String) -> String? {
        let labels = [
            "DIRECT_TRANSLATION",
            "Direct translation",
            "Translation",
            "Translated text",
            "Output",
            "Target",
            "Answer",
            "译文",
            "翻译",
            "目标译文"
        ]
        for label in labels {
            let prefixes = ["\(label):", "\(label)："]
            for prefix in prefixes {
                if line.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil {
                    let value = String(line.dropFirst(prefix.count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return value.isEmpty ? nil : value
                }
            }
        }
        return nil
    }

    private nonisolated static func isLiveStopLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        let stopPrefixes = [
            "source:",
            "current_text:",
            "current text:",
            "prior_context:",
            "prior context:",
            "context:",
            "note:",
            "explanation:",
            "原文：",
            "原文:",
            "上下文：",
            "上下文:",
            "说明：",
            "说明:"
        ]
        return stopPrefixes.contains { lower.hasPrefix($0) }
    }

    private nonisolated static func isPromptEchoLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        let fragments = [
            "prior_context",
            "current_text",
            "direct_translation",
            "translate only",
            "return one concise",
            "never output",
            "reference only"
        ]
        return fragments.contains { lower.contains($0) }
    }

    private nonisolated static func normalizedFingerprint(_ text: String) -> String {
        text.lowercased().unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    private nonisolated static func enforceLiveTranslationLength(
        _ text: String,
        sourceText: String,
        targetLanguageCode: String,
        isFinal: Bool
    ) -> String {
        let limit = liveTranslationCharacterLimit(
            sourceText: sourceText,
            targetLanguageCode: targetLanguageCode,
            isFinal: isFinal
        )
        guard text.count > limit else { return text }

        var result = ""
        for sentence in splitSentences(text) {
            guard !sentence.isEmpty else { continue }
            if result.count + sentence.count <= limit {
                result += sentence
            } else {
                break
            }
        }
        if !result.isEmpty {
            return result.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let prefix = String(text.prefix(limit))
        if compactTargetLanguage(targetLanguageCode) {
            return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let lastSpace = prefix.lastIndex(where: { $0 == " " || $0 == "\t" }) {
            let wordBoundaryPrefix = String(prefix[..<lastSpace])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !wordBoundaryPrefix.isEmpty {
                return wordBoundaryPrefix
            }
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func splitSentences(_ text: String) -> [String] {
        let terminators = Set("。！？!?；;")
        var sentences: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if terminators.contains(character) {
                sentences.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            sentences.append(current)
        }
        return sentences
    }

    private nonisolated static func liveTranslationCharacterLimit(
        sourceText: String,
        targetLanguageCode: String,
        isFinal: Bool = true
    ) -> Int {
        let sourceCount = max(1, sourceText.trimmingCharacters(in: .whitespacesAndNewlines).count)
        if compactTargetLanguage(targetLanguageCode) {
            let cap = isFinal ? 64 : 48
            return max(20, min(cap, sourceCount + 18))
        }
        let cap = isFinal ? 84 : 60
        return max(32, min(cap, sourceCount + 24))
    }

    private nonisolated static func liveTranslationMaxTokens(
        sourceText: String,
        targetLanguageCode: String,
        isFinal: Bool = true
    ) -> Int {
        let sourceCount = max(1, sourceText.trimmingCharacters(in: .whitespacesAndNewlines).count)
        if compactTargetLanguage(targetLanguageCode) {
            let cap = isFinal ? 56 : 40
            return max(28, min(cap, sourceCount + 22))
        }
        let cap = isFinal ? 72 : 52
        return max(36, min(cap, sourceCount + 24))
    }

    private nonisolated static func compactTargetLanguage(_ code: String) -> Bool {
        let normalized = code.lowercased()
        return normalized.hasPrefix("zh")
            || normalized.hasPrefix("ja")
            || normalized.hasPrefix("ko")
            || normalized.hasPrefix("th")
    }

    private nonisolated static let supportedMLXLLMModelTypes: Set<String> = [
        "qwen3",
        "qwen2",
        "llama",
        "mistral",
        "phi",
        "phi3",
        "gemma",
        "gemma2",
        "gemma3",
        "hunyuan_v1_dense",
        "minicpm",
        "openelm"
    ]

    private struct BaseModelTypeConfiguration: Decodable {
        let modelType: String

        enum CodingKeys: String, CodingKey {
            case modelType = "model_type"
        }
    }
}
