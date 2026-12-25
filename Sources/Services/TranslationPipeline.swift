import Foundation
import Combine
import AVFoundation

public protocol SpeechTranscribing {
    func transcribe(audioBuffer: [Float], languageCode: String?) async throws -> SpeechRecognitionResult
}

public protocol TextTranslating {
    func translate(_ request: TranslationRequest) async throws -> TranslationResult
}

public protocol LanguageDetecting {
    func detectLanguage(for text: String, candidates: [AppLanguage]) async throws -> AppLanguage?
}

@MainActor
public protocol SpeechSynthesizing {
    func speak(text: String, languageCode: String, outputDestination: SpeechOutputDestination)
}

public enum TranslationPipelineModelPolicy: Equatable {
    case allowDownloads
    case skipMissingLocalModels
}

public enum TranslationPipelineRoutePolicy: Equatable {
    case standard
    case fastOfflineFaceToFace
}

public struct TranslationBatchMetrics: Equatable {
    public let provider: AIBackendProvider
    public let modelRepo: String?
    public let requestCount: Int
    public let batchCount: Int
    public let modelLoadSeconds: TimeInterval
    public let generationSeconds: TimeInterval
    public let totalSeconds: TimeInterval
}

@MainActor
public final class ModelMemoryCoordinator {
    public static let shared = ModelMemoryCoordinator()

    public let speechRecognizer: WhisperRecognizer
    public let translationEngine: TranslationEngine

    private let idleReleaseInterval: TimeInterval
    private var idleReleaseTask: Task<Void, Never>?
    private var idleReleaseGeneration: UInt64 = 0

    public init(
        speechRecognizer: WhisperRecognizer = WhisperRecognizer(),
        translationEngine: TranslationEngine = TranslationEngine(),
        idleReleaseInterval: TimeInterval = 600
    ) {
        self.speechRecognizer = speechRecognizer
        self.translationEngine = translationEngine
        self.idleReleaseInterval = idleReleaseInterval
    }

    deinit {
        idleReleaseTask?.cancel()
    }

    public func markLocalModelAccessed() {
        idleReleaseGeneration &+= 1
        scheduleIdleRelease(generation: idleReleaseGeneration)
    }

    public func releaseLoadedModels() async {
        idleReleaseGeneration &+= 1
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
        await MLXRuntime.withExclusiveAccess { access in
            await speechRecognizer.unloadModel(using: access)
            await translationEngine.unloadModel(using: access)
            TTSService.clearLocalSessionCaches(using: access)
        }
    }

    private func scheduleIdleRelease(generation: UInt64) {
        idleReleaseTask?.cancel()
        let interval = idleReleaseInterval
        idleReleaseTask = Task { [weak self] in
            let nanoseconds = UInt64(max(interval, 0) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            await self?.releaseLoadedModelsIfIdle(generation: generation)
        }
    }

    private func releaseLoadedModelsIfIdle(generation: UInt64) async {
        guard idleReleaseGeneration == generation else { return }
        await MLXRuntime.withExclusiveAccess { access in
            guard idleReleaseGeneration == generation else { return }
            await speechRecognizer.unloadModel(using: access)
            guard idleReleaseGeneration == generation else { return }
            await translationEngine.unloadModel(using: access)
            guard idleReleaseGeneration == generation else { return }
            TTSService.clearLocalSessionCaches(using: access)
            if idleReleaseGeneration == generation { idleReleaseTask = nil }
        }
    }

}

public enum TranslationPipelineStageEvent: Equatable {
    case asrStarted
    case asrFinished(SpeechRecognitionResult)
    case translationStarted(sourceText: String, sourceLanguage: AppLanguage, targetLanguage: AppLanguage)
    case translationFinished(TranslationResult)
}

private final class AudioCaptureBuffer {
    private let lock = NSLock()
    private var samples: [Float] = []

    func reset(keepingCapacity: Bool) {
        lock.lock()
        samples.removeAll(keepingCapacity: keepingCapacity)
        lock.unlock()
    }

    func append(_ buffer: [Float]) {
        lock.lock()
        samples.append(contentsOf: buffer)
        lock.unlock()
    }

    func drain() -> [Float] {
        lock.lock()
        let audio = samples
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
        return audio
    }
}

@MainActor
public final class TranslationPipeline: ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var isBusy = false
    @Published public private(set) var lastError: String?
    @Published public private(set) var lastProvider: AIBackendProvider?
    @Published public private(set) var lastBatchMetrics: TranslationBatchMetrics?

    // Two target languages can run concurrently on the same pipeline.
    private var activeOperations = 0

    private func beginOperation() throws {
        try Task.checkCancellation()
        activeOperations += 1
        if activeOperations == 1 {
            isBusy = true
            if lastError != nil { lastError = nil }
        }
    }

    private func endOperation() {
        activeOperations -= 1
        if activeOperations == 0 { isBusy = false }
    }

    private func checkCancellation(after error: Error) throws {
        if error is CancellationError { throw error }
        try Task.checkCancellation()
    }

    private let modelManager: ModelManager
    private let settings: AppSettings
    private let modelPolicy: TranslationPipelineModelPolicy
    private let routePolicy: TranslationPipelineRoutePolicy
    private let modelMemory: ModelMemoryCoordinator
    private let appleAI = AppleNativeAIService()
    private let appleSpeechRecognizer = AppleSpeechRecognizer()
    private let speechRecognizer: WhisperRecognizer
    private let translationEngine: TranslationEngine
    private let audioRecorder = AudioRecorder(voiceProcessingEnabled: false)
    private let audioCaptureBuffer = AudioCaptureBuffer()
    private var holdToTalkPreparationTask: Task<Void, Never>?
    private let ttsService = TTSService()
    private var liveMLXUnavailableUntil: Date?
    private static var fastOfflineAppleTranslationFailures = Set<String>()
    private static let liveMLXLoadTimeoutSeconds: TimeInterval = 8
    private static let liveMLXGenerateTimeoutSeconds: TimeInterval = 8
    private static let liveMLXCooldownSeconds: TimeInterval = 30

    public init(
        modelManager: ModelManager,
        settings: AppSettings,
        modelPolicy: TranslationPipelineModelPolicy = .allowDownloads,
        routePolicy: TranslationPipelineRoutePolicy = .standard,
        modelMemory: ModelMemoryCoordinator? = nil
    ) {
        self.modelManager = modelManager
        self.settings = settings
        self.modelPolicy = modelPolicy
        self.routePolicy = routePolicy
        let resolvedModelMemory = modelMemory ?? ModelMemoryCoordinator.shared
        self.modelMemory = resolvedModelMemory
        self.speechRecognizer = resolvedModelMemory.speechRecognizer
        self.translationEngine = resolvedModelMemory.translationEngine
    }

    public var tts: TTSService { ttsService }

    public func liveASRDecision(source: AppLanguage) -> LiveEngineCapabilityRouter.ASRDecision {
        let model = settings.snapshot.liveASRModel
        guard EngineCapabilityMatrix.supportsMLXAudioASR(
            languageCode: source.code,
            modelRepo: model.repo
        ) else {
            return LiveEngineCapabilityRouter.ASRDecision(
                model: model,
                capability: EngineCapabilityMatrix.appleSpeechLiveASRCapability(isSupported: false),
                reason: .unsupportedFallback
            )
        }

        return LiveEngineCapabilityRouter.ASRDecision(
            model: model,
            capability: EngineCapabilityMatrix.liveASRCapability(
                modelRepo: model.repo,
                languageCode: source.code
            ),
            reason: .explicitPreference
        )
    }

    public func selectedLiveASRModel(for source: AppLanguage) -> AIModelInfo {
        liveASRDecision(source: source).model ?? settings.snapshot.liveASRModel
    }

    public func liveTTSDecision(target: AppLanguage) -> LiveEngineCapabilityRouter.TTSDecision {
        let languagePreference = settings.snapshot.ttsBackendPreference == .hybrid
            ? settings.snapshot.ttsLanguagePreference(for: target.code)
            : nil
        var candidates: [AIModelInfo] = []
        if let repo = languagePreference?.modelRepo,
           let preferred = ModelManager.ttsModel(repo: repo) {
            candidates.append(preferred)
        }
        let selected = modelManager.selectedTTSModel
        candidates.append(contentsOf: ModelManager.ttsModels)

        return LiveEngineCapabilityRouter.selectTTS(
            languageCode: target.ttsCode,
            preference: languagePreference,
            selectedModel: selected,
            candidates: candidates.map {
                LiveEngineCapabilityRouter.TTSCandidate(
                    model: $0,
                    isReady: modelManager.isTTSModelReady($0)
                )
            }
        )
    }

    public func selectedLiveTTSModel(for target: AppLanguage) -> AIModelInfo {
        liveTTSDecision(target: target).model
            ?? modelManager.selectedTTSModel
    }

    public func appleAvailability(source: AppLanguage, target: AppLanguage) async -> AppleAIAvailability {
        await appleAI.availability(source: source, target: target)
    }

    public func translateText(
        _ text: String,
        source: AppLanguage,
        target: AppLanguage,
        rejectSourceCopies: Bool = false
    ) async throws -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VTranslatorError.emptyInput }

        let request = TranslationRequest(text: trimmed, sourceLanguage: source, targetLanguage: target)
        try beginOperation()
        defer { endOperation() }

        do {
            let result = try await translate(request, rejectSourceCopies: rejectSourceCopies)
            lastProvider = result.provider
            return result
        } catch {
            try checkCancellation(after: error)
            lastError = error.localizedDescription
            throw error
        }
    }

    public func translateTexts(_ texts: [String], source: AppLanguage, target: AppLanguage) async throws -> [TranslationResult] {
        let trimmedTexts = texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !trimmedTexts.isEmpty else { return [] }

        let requests = trimmedTexts.map {
            TranslationRequest(text: $0, sourceLanguage: source, targetLanguage: target)
        }
        try beginOperation()
        lastBatchMetrics = nil
        defer { endOperation() }

        do {
            let results = try await translateBatch(requests)
            try Task.checkCancellation()
            lastProvider = results.first?.provider
            return results
        } catch {
            try checkCancellation(after: error)
            lastError = error.localizedDescription
            throw error
        }
    }

    public func translate(
        _ request: TranslationRequest,
        rejectSourceCopies: Bool = false
    ) async throws -> TranslationResult {
        var lastFailure: Error?
        var localFailure: Error?
        let languagePreference = settings.snapshot.backendPreference == .hybrid
            ? settings.snapshot.translationLanguagePreference(
                source: request.sourceLanguage.code,
                target: request.targetLanguage.code
            )
            : nil
        let translationModel = languagePreference?.modelRepo.flatMap(ModelManager.translationModel(repo:))
            ?? modelManager.selectedTranslationModel
        let translationRoute = resolvedTranslationRoute(
            request: request,
            languagePreference: languagePreference,
            model: translationModel
        )
        for route in translationRoute {
            try Task.checkCancellation()
            do {
                let result: TranslationResult
                switch route {
                case .appleFoundationModels:
                    result = try await appleAI.translateWithTranslationFramework(request)
                case .appleTranslation:
                    result = try await appleAI.translateWithTranslationFramework(request)
                case .mlxLocal:
                    result = try await translateWithMLX(request, model: translationModel)
                }
                try Task.checkCancellation()
                try validateTranslationResult(result, rejectSourceCopies: rejectSourceCopies)
                return result
            } catch {
                try checkCancellation(after: error)
                if route == .mlxLocal {
                    localFailure = error
                }
                if routePolicy == .fastOfflineFaceToFace,
                   route == .appleTranslation || route == .appleFoundationModels {
                    Self.recordFastOfflineAppleTranslationFailure(
                        sourceCode: request.sourceLanguage.code,
                        targetCode: request.targetLanguage.code
                    )
                }
                lastFailure = error
            }
        }

        if let localFailure,
           let lastFailure,
           shouldPreferLocalTranslationFailure(localFailure, over: lastFailure) {
            throw localFailure
        }
        throw lastFailure ?? VTranslatorError.backendUnavailable("No translation backend is available.")
    }

    private func translateBatch(_ requests: [TranslationRequest]) async throws -> [TranslationResult] {
        guard let first = requests.first else { return [] }
        var lastFailure: Error?
        var localFailure: Error?
        let languagePreference = settings.snapshot.backendPreference == .hybrid
            ? settings.snapshot.translationLanguagePreference(
                source: first.sourceLanguage.code,
                target: first.targetLanguage.code
            )
            : nil
        let translationModel = languagePreference?.modelRepo.flatMap(ModelManager.translationModel(repo:))
            ?? modelManager.selectedTranslationModel
        var translationRoute = resolvedTranslationRoute(
            request: first,
            languagePreference: languagePreference,
            model: translationModel
        )
        if settings.snapshot.backendPreference == .hybrid,
           languagePreference == nil,
           requests.count >= 4,
           await appleAI.isTranslationInstalled(source: first.sourceLanguage, target: first.targetLanguage) {
            translationRoute = [.appleTranslation, .mlxLocal]
        }

        for route in translationRoute {
            try Task.checkCancellation()
            do {
                switch route {
                case .appleFoundationModels:
                    return try await appleAI.translateBatchWithTranslationFramework(requests)
                case .appleTranslation:
                    return try await appleAI.translateBatchWithTranslationFramework(requests)
                case .mlxLocal:
                    return try await translateBatchWithMLX(requests, model: translationModel)
                }
            } catch {
                try checkCancellation(after: error)
                if route == .mlxLocal {
                    localFailure = error
                }
                if routePolicy == .fastOfflineFaceToFace,
                   route == .appleTranslation || route == .appleFoundationModels {
                    Self.recordFastOfflineAppleTranslationFailure(
                        sourceCode: first.sourceLanguage.code,
                        targetCode: first.targetLanguage.code
                    )
                }
                lastFailure = error
            }
        }

        do {
            var serialResults: [TranslationResult] = []
            serialResults.reserveCapacity(requests.count)
            for request in requests {
                try Task.checkCancellation()
                serialResults.append(try await translate(request))
            }
            return serialResults
        } catch {
            try checkCancellation(after: error)
            lastFailure = error
        }

        if let localFailure,
           let lastFailure,
           shouldPreferLocalTranslationFailure(localFailure, over: lastFailure) {
            throw localFailure
        }
        throw lastFailure ?? VTranslatorError.backendUnavailable("No translation backend is available.")
    }

    public func detectLanguage(for text: String, candidates: [AppLanguage]) async throws -> AppLanguage? {
        let lower = text.lowercased()
        if lower.range(of: #"\p{Han}"#, options: .regularExpression) != nil {
            return candidates.first { $0.code == "zh" }
        }
        if lower.range(of: #"[а-яё]"#, options: .regularExpression) != nil {
            return candidates.first { $0.code == "ru" || $0.code == "uk" }
        }
        if lower.range(of: #"[ぁ-んァ-ン]"#, options: .regularExpression) != nil {
            return candidates.first { $0.code == "ja" }
        }
        return nil
    }

    public func startRecording() throws {
        guard !isRecording else { return }
        audioCaptureBuffer.reset(keepingCapacity: true)
        lastError = nil
        audioRecorder.onAudioBufferAvailable = { [weak self] buffer in
            self?.audioCaptureBuffer.append(buffer)
        }
        try audioRecorder.startRecording()
        isRecording = true
    }

    public func prepareForHoldToTalk() throws {
        holdToTalkPreparationTask?.cancel()
        holdToTalkPreparationTask = nil
        guard !isRecording else { return }
        audioCaptureBuffer.reset(keepingCapacity: true)
        audioRecorder.onAudioBufferAvailable = { [weak self] buffer in
            self?.audioCaptureBuffer.append(buffer)
        }
    }

    public func stopHoldToTalkPreparation() {
        holdToTalkPreparationTask?.cancel()
        holdToTalkPreparationTask = nil
        if isRecording {
            audioRecorder.stopRecording(deactivateSession: true)
            audioCaptureBuffer.reset(keepingCapacity: false)
            isRecording = false
        }
        AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
    }

    public func cancelRecording(preservePreparation: Bool = false) {
        audioRecorder.stopRecording(deactivateSession: !preservePreparation)
        audioCaptureBuffer.reset(keepingCapacity: false)
        isRecording = false
    }

    public func stopRecordingAndTranslate(
        source: AppLanguage,
        target: AppLanguage,
        preserveAudioSession: Bool = false,
        detectLanguage: Bool = true,
        rejectSourceCopies: Bool = false,
        onStage: ((TranslationPipelineStageEvent) -> Void)? = nil
    ) async throws -> (SpeechRecognitionResult, TranslationResult) {
        audioRecorder.stopRecording(deactivateSession: !preserveAudioSession)
        isRecording = false

        let audio = audioCaptureBuffer.drain()
        return try await processSpeechSegment(
            audio,
            source: source,
            target: target,
            detectLanguage: detectLanguage,
            rejectSourceCopies: rejectSourceCopies,
            onStage: onStage
        )
    }

    public func stopRecordingAndTranscribe(
        source: AppLanguage,
        preserveAudioSession: Bool = false
    ) async throws -> SpeechRecognitionResult {
        audioRecorder.stopRecording(deactivateSession: !preserveAudioSession)
        isRecording = false

        let audio = audioCaptureBuffer.drain()
        guard hasEnoughAudio(audio) else { throw VTranslatorError.noSpeechDetected }

        try beginOperation()
        defer { endOperation() }

        do {
            let speech = try await transcribeAudio(audio, language: source)
            lastProvider = speech.provider
            return speech
        } catch {
            try checkCancellation(after: error)
            lastError = error.localizedDescription
            throw error
        }
    }

    public func processSpeechSegment(
        _ audio: [Float],
        source: AppLanguage,
        target: AppLanguage
    ) async throws -> (SpeechRecognitionResult, TranslationResult) {
        try await processSpeechSegment(
            audio,
            source: source,
            target: target,
            detectLanguage: true,
            onStage: nil
        )
    }

    public func processSpeechSegment(
        _ audio: [Float],
        source: AppLanguage,
        target: AppLanguage,
        detectLanguage shouldDetectLanguage: Bool = true,
        rejectSourceCopies: Bool = false,
        onStage: ((TranslationPipelineStageEvent) -> Void)? = nil
    ) async throws -> (SpeechRecognitionResult, TranslationResult) {
        guard hasEnoughAudio(audio) else { throw VTranslatorError.noSpeechDetected }
        try beginOperation()
        defer { endOperation() }

        do {
            onStage?(.asrStarted)
            let speech = try await transcribeAudio(audio, language: source)
            onStage?(.asrFinished(speech))
            let detectedSource = shouldDetectLanguage
                ? (try await detectLanguage(for: speech.text, candidates: [source, target]) ?? source)
                : source
            onStage?(.translationStarted(sourceText: speech.text, sourceLanguage: detectedSource, targetLanguage: target))
            let translation = try await translate(
                TranslationRequest(text: speech.text, sourceLanguage: detectedSource, targetLanguage: target),
                rejectSourceCopies: rejectSourceCopies
            )
            lastProvider = translation.provider
            onStage?(.translationFinished(translation))
            return (speech, translation)
        } catch {
            try checkCancellation(after: error)
            lastError = error.localizedDescription
            throw error
        }
    }

    public func transcribeSpeechSegment(_ audio: [Float], source: AppLanguage) async throws -> SpeechRecognitionResult {
        guard hasEnoughAudio(audio) else { throw VTranslatorError.noSpeechDetected }
        try beginOperation()
        defer { endOperation() }

        do {
            let speech = try await transcribeAudio(audio, language: source)
            lastProvider = speech.provider
            return speech
        } catch {
            try checkCancellation(after: error)
            lastError = error.localizedDescription
            throw error
        }
    }

    public func streamSpeechSegment(_ audio: [Float], source: AppLanguage) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        let decision = liveASRDecision(source: source)
        let router = StreamingASRRouter(
            nativeStreamingExecutor: { [weak self] audio, source, decision in
                guard let self else {
                    return AsyncThrowingStream { continuation in
                        continuation.finish(
                            throwing: VTranslatorError.operationFailed(
                                "Translation pipeline was released before live native ASR started."
                            )
                        )
                    }
                }
                if decision.reason == .systemFallback || decision.model == nil {
                    return self.streamLiveASRWithApple(audio, source: source, decision: decision)
                }
                return self.streamLiveASRWithMLX(audio, source: source, decision: decision)
            },
            chunkAdapterExecutor: { [weak self] audio, source, decision in
                guard let self else {
                    return AsyncThrowingStream { continuation in
                        continuation.finish(
                            throwing: VTranslatorError.operationFailed(
                                "Translation pipeline was released before live ASR completed."
                            )
                        )
                    }
                }
                if let model = decision.model,
                   decision.capability.emitsPartialText {
                    return self.streamLiveASRWithMLX(audio, source: source, decision: decision)
                }
                return StreamingASRRouter.finalOnlyAdapter { [weak self] audio, source, _ in
                    guard let self else {
                        throw VTranslatorError.operationFailed(
                            "Translation pipeline was released before live ASR completed."
                        )
                    }
                    guard let model = decision.model else {
                        return try await self.appleSpeechRecognizer.transcribe(
                            audioBuffer: audio,
                            languageCode: source.ttsCode
                        )
                    }
                    return try await self.transcribeWithMLX(audio, language: source, model: model)
                }(audio, source, decision)
            }
        )
        return router.stream(audio: audio, source: source, decision: decision)
    }

    private func streamLiveASRWithApple(
        _ audio: [Float],
        source: AppLanguage,
        decision: LiveEngineCapabilityRouter.ASRDecision
    ) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_ASR_APPLE_STREAM_START source=\(source.code) tier=\(decision.capability.tier.rawValue) reason=\(decision.reason.rawValue) chunkMs=\(decision.capability.recommendedFrameMs)")
        #endif
        return appleSpeechRecognizer.streamTranscription(
            audioBuffer: audio,
            languageCode: source.ttsCode,
            chunkMs: max(decision.capability.recommendedFrameMs, 160)
        )
    }

    private func streamLiveASRWithMLX(
        _ audio: [Float],
        source: AppLanguage,
        decision: LiveEngineCapabilityRouter.ASRDecision
    ) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task { @MainActor in
                do {
                    guard hasEnoughAudio(audio) else { throw VTranslatorError.noSpeechDetected }
                    guard let model = decision.model else {
                        throw VTranslatorError.backendUnavailable("No native streaming ASR model is selected.")
                    }
                    guard EngineCapabilityMatrix.isQwen3ASR(repo: model.repo) else {
                        throw VTranslatorError.backendUnavailable("\(model.name) is not a streaming-capable ASR engine.")
                    }
                    guard EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: source.code, modelRepo: model.repo) else {
                        throw VTranslatorError.backendUnavailable("\(model.name) does not support \(source.name) speech recognition.")
                    }
                    if !modelManager.isSpeechModelReady(model), modelPolicy == .allowDownloads {
                        await modelManager.ensureSpeechModel(model)
                    }
                    if !modelManager.isSpeechModelReady(model) {
                        throw VTranslatorError.modelMissing(model.name)
                    }
                    modelMemory.markLocalModelAccessed()
                    #if DEBUG
                    let capability = decision.capability
                    LiveDiagnostics.log("LIVE_TRANSLATE_ASR_NATIVE_STREAM_LOAD_START source=\(source.code) model=\(model.repo) tier=\(capability.tier.rawValue) chunkMs=\(capability.recommendedFrameMs)")
                    let loadStartedAt = Date()
                    #endif
                    let modelDirectory = modelManager.speechModelDirectory(for: model)
                    try await speechRecognizer.loadModel(from: modelDirectory)
                    #if DEBUG
                    LiveDiagnostics.log("LIVE_TRANSLATE_ASR_NATIVE_STREAM_LOAD_DONE model=\(model.repo) elapsed=\(String(format: "%.3f", Date().timeIntervalSince(loadStartedAt)))")
                    #endif
                    let stream = try await speechRecognizer.streamTranscription(
                        from: modelDirectory,
                        audioBuffer: audio,
                        languageCode: source.code,
                        chunkMs: max(decision.capability.recommendedFrameMs, 160)
                    )
                    var yieldedFinal = false
                    for try await event in stream {
                        modelMemory.markLocalModelAccessed()
                        lastProvider = event.result.provider
                        if event.isFinal {
                            yieldedFinal = true
                            continuation.yield(.final(event.result))
                        } else {
                            continuation.yield(.partial(event.result))
                        }
                    }
                    if !yieldedFinal {
                        throw VTranslatorError.operationFailed("Native streaming ASR produced no final result.")
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    public func translateLiveParagraph(_ request: LiveContextualTranslationRequest) async throws -> TranslationResult {
        let trimmed = request.currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw VTranslatorError.emptyInput }

        try beginOperation()
        defer { endOperation() }

        do {
            let translationRequest = TranslationRequest(
                text: trimmed,
                sourceLanguage: request.sourceLanguage,
                targetLanguage: request.targetLanguage
            )
            let languagePreference = settings.snapshot.backendPreference == .hybrid
                ? settings.snapshot.translationLanguagePreference(
                    source: request.sourceLanguage.code,
                    target: request.targetLanguage.code
                )
                : nil
            let translationModel = languagePreference?.modelRepo.flatMap(ModelManager.translationModel(repo:))
                ?? modelManager.selectedTranslationModel
            let route = resolvedTranslationRoute(
                request: translationRequest,
                languagePreference: languagePreference,
                model: translationModel
            )
            #if DEBUG
            let routeDescription = route.map(\.title).joined(separator: ">")
            LiveDiagnostics.log(
                "LIVE_TRANSLATE_TRANSLATION_ROUTE source=\(request.sourceLanguage.code) target=\(request.targetLanguage.code) preference=\(languagePreference?.backend.rawValue ?? settings.snapshot.backendPreference.rawValue) model=\(translationModel.repo) ready=\(modelManager.isTranslationModelReady(translationModel)) route=\(routeDescription)"
            )
            #endif
            var lastFailure: Error?
            for step in route {
                try Task.checkCancellation()
                if step == .mlxLocal, let liveMLXUnavailableUntil, liveMLXUnavailableUntil > Date() {
                    let remaining = liveMLXUnavailableUntil.timeIntervalSinceNow
                    #if DEBUG
                    LiveDiagnostics.log("LIVE_TRANSLATE_MLX_SKIP_COOLDOWN remaining=\(String(format: "%.3f", remaining))")
                    #endif
                    lastFailure = VTranslatorError.operationFailed("Local MLX translation is cooling down after a live timeout.")
                    continue
                }
                do {
                    let result: TranslationResult
                    switch step {
                    case .appleFoundationModels, .appleTranslation:
                        result = try await appleAI.translateWithTranslationFramework(translationRequest)
                    case .mlxLocal:
                        result = try await translateLiveParagraphWithMLX(request, model: translationModel)
                    }
                    try Task.checkCancellation()
                    try validateLiveTranslationTargetLanguage(result)
                    lastProvider = result.provider
                    return result
                } catch {
                    try checkCancellation(after: error)
                    #if DEBUG
                    LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_STEP_ERROR step=\(step.title) error=\(error.localizedDescription)")
                    #endif
                    lastFailure = error
                }
            }
            throw lastFailure ?? VTranslatorError.backendUnavailable("No translation backend is available.")
        } catch {
            try checkCancellation(after: error)
            lastError = error.localizedDescription
            throw error
        }
    }

    public func prewarm(
        source: AppLanguage,
        target: AppLanguage,
        includeSpeech: Bool = false,
        includeTranslation: Bool = true,
        includeTTS: Bool = true,
        bidirectional: Bool = false,
        refreshCache: Bool = true
    ) async {
        guard !Task.isCancelled else { return }
        if refreshCache {
            await modelManager.refreshCacheState()
        }
        _ = AudioRouteManager.currentRouteStatus()

        let directions: [(source: AppLanguage, target: AppLanguage)] = bidirectional
            ? [(source, target), (target, source)]
            : [(source, target)]

        for direction in directions {
            if Task.isCancelled { return }
            let speechUsesMLX = includeSpeech && selectedSpeechUsesMLX(language: direction.source)
            async let ttsWarmup: Void = {
                if includeTTS, !Task.isCancelled {
                    await self.prewarmTTS(language: direction.target)
                }
            }()
            async let nonMLXSpeechWarmup: Void = {
                if includeSpeech, !Task.isCancelled, !speechUsesMLX {
                    _ = AppleSpeechRecognizer.supportsOfflineRecognition(languageCode: direction.source.ttsCode)
                    await self.prewarmSpeech(language: direction.source)
                }
            }()
            if speechUsesMLX {
                _ = AppleSpeechRecognizer.supportsOfflineRecognition(languageCode: direction.source.ttsCode)
                await prewarmSpeech(language: direction.source)
            }
            if includeTranslation, !Task.isCancelled {
                await prewarmTranslation(source: direction.source, target: direction.target)
            }
            _ = await nonMLXSpeechWarmup
            _ = await ttsWarmup
        }
    }

    public func prewarmFaceToFace(source: AppLanguage, target: AppLanguage, refreshCache: Bool = true) async {
        let ttsBackend = Self.resolvedTTSBackend(
            snapshot: settings.snapshot,
            languageCode: target.code,
            routePolicy: routePolicy
        )
        await prewarm(
            source: source,
            target: target,
            includeSpeech: true,
            includeTranslation: true,
            includeTTS: ttsBackend != .mlxAudio,
            bidirectional: false,
            refreshCache: refreshCache
        )
    }

    public static func resetFastOfflineTranslationFailureCacheForTesting() {
        fastOfflineAppleTranslationFailures.removeAll()
    }

    public static func recordFastOfflineAppleTranslationFailure(sourceCode: String, targetCode: String) {
        fastOfflineAppleTranslationFailures.insert(translationFailureKey(sourceCode: sourceCode, targetCode: targetCode))
    }

    public static func fastOfflineSpeechRoute(
        appleSpeechOfflineSupported: Bool,
        mlxSupported: Bool
    ) -> [SpeechBackendRouteStep] {
        var route: [SpeechBackendRouteStep] = []
        if appleSpeechOfflineSupported {
            route.append(.appleSpeech)
        }
        if mlxSupported {
            route.append(.mlxLocal)
        }
        return route
    }

    public static func fastOfflineTranslationRoute(
        sourceCode: String,
        targetCode: String,
        localModelReady: Bool,
        localModelSupportsPair: Bool
    ) -> [AIBackendRouteStep] {
        let appleFailed = fastOfflineAppleTranslationFailures.contains(
            translationFailureKey(sourceCode: sourceCode, targetCode: targetCode)
        )
        var route: [AIBackendRouteStep] = []
        if localModelReady, localModelSupportsPair {
            route.append(.mlxLocal)
        }
        if !appleFailed {
            route.append(.appleTranslation)
        }
        if !localModelReady, localModelSupportsPair {
            route.append(.mlxLocal)
        }
        return route
    }

    public static func resolvedTTSBackend(
        snapshot: AppSettingsSnapshot,
        languageCode: String,
        routePolicy: TranslationPipelineRoutePolicy
    ) -> TTSBackendPreference {
        let languagePreference = snapshot.ttsBackendPreference == .hybrid
            ? snapshot.ttsLanguagePreference(for: languageCode)
            : nil
        _ = routePolicy
        if let languagePreference, languagePreference.backend != .hybrid {
            return languagePreference.backend
        }
        if snapshot.ttsBackendPreference != .hybrid {
            return snapshot.ttsBackendPreference
        }
        return preferredLocalTTSBackend(languageCode: languageCode) ?? .system
    }

    private func resolvedSpeechRoute(
        languagePreference: ASRLanguagePreference?,
        language: AppLanguage
    ) -> [SpeechBackendRouteStep] {
        let configured = languagePreference
            .map(AIBackendRouter.speechRoute(for:))
            ?? AIBackendRouter.speechRoute(for: settings.snapshot.speechBackendPreference)
        guard routePolicy == .fastOfflineFaceToFace,
              settings.snapshot.speechBackendPreference == .hybrid else {
            return configured
        }
        if languagePreference != nil {
            return configured
        }

        let mlxSupported = ModelManager.whisperModels.contains { model in
            EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: language.code, modelRepo: model.repo)
        }
        return Self.fastOfflineSpeechRoute(
            appleSpeechOfflineSupported: AppleSpeechRecognizer.supportsOfflineRecognition(languageCode: language.ttsCode),
            mlxSupported: mlxSupported
        )
    }

    private func resolvedTranslationRoute(
        request: TranslationRequest,
        languagePreference: TranslationLanguagePreference?,
        model: AIModelInfo
    ) -> [AIBackendRouteStep] {
        let configured = languagePreference
            .map(AIBackendRouter.translationRoute(for:))
            ?? AIBackendRouter.translationRoute(for: settings.snapshot.backendPreference)
        guard routePolicy == .fastOfflineFaceToFace,
              settings.snapshot.backendPreference == .hybrid else {
            return configured
        }
        if languagePreference != nil {
            return configured
        }

        return Self.fastOfflineTranslationRoute(
            sourceCode: request.sourceLanguage.code,
            targetCode: request.targetLanguage.code,
            localModelReady: modelManager.isTranslationModelReady(model),
            localModelSupportsPair: EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: model.repo,
                sourceCode: request.sourceLanguage.code,
                targetCode: request.targetLanguage.code
            )
        )
    }

    private static func translationFailureKey(sourceCode: String, targetCode: String) -> String {
        AppSettingsSnapshot.translationPreferenceKey(source: sourceCode, target: targetCode)
    }

    public static func preferredLocalTTSBackend(languageCode: String) -> TTSBackendPreference? {
        if EngineCapabilityMatrix.supportsPiperTTS(languageCode: languageCode) {
            return .piper
        }
        if EngineCapabilityMatrix.supportsMMSTTS(languageCode: languageCode) {
            return .metaMMS
        }
        return nil
    }

    private static func isLocalTTSBackend(_ backend: TTSBackendPreference) -> Bool {
        switch backend {
        case .piper, .metaMMS, .moonshine, .mlxAudio:
            return true
        case .hybrid, .system:
            return false
        }
    }

    private func resolvedTTSModel(
        backend: TTSBackendPreference,
        preference: TTSLanguagePreference?,
        language: AppLanguage
    ) -> AIModelInfo {
        if let model = preference?.modelRepo.flatMap(ModelManager.ttsModel(repo:)) {
            return model
        }
        switch backend {
        case .piper, .moonshine:
            return ModelManager.piperTTSModel
        case .metaMMS:
            return ModelManager.metaMMSTTSModel
        case .mlxAudio:
            if EngineCapabilityMatrix.supportsMLXTTS(modelRepo: modelManager.selectedTTSModel.repo, languageCode: language.ttsCode) {
                return modelManager.selectedTTSModel
            }
            return modelManager.selectedTTSModel
        case .hybrid:
            let preferred = Self.preferredLocalTTSBackend(languageCode: language.ttsCode)
            if preferred == .piper {
                return ModelManager.piperTTSModel
            }
            if preferred == .metaMMS {
                return ModelManager.metaMMSTTSModel
            }
            return modelManager.selectedTTSModel
        case .system:
            return modelManager.selectedTTSModel
        }
    }

    public func speak(
        _ text: String,
        language: AppLanguage,
        outputDestination: SpeechOutputDestination = .systemDefault
    ) {
        let ttsPreference = settings.snapshot.ttsBackendPreference == .hybrid
            ? settings.snapshot.ttsLanguagePreference(for: language.code)
            : nil
        let baseBackend = Self.resolvedTTSBackend(
            snapshot: settings.snapshot,
            languageCode: language.code,
            routePolicy: routePolicy
        )
        let ttsModel = resolvedTTSModel(
            backend: baseBackend,
            preference: ttsPreference,
            language: language
        )
        let ttsBackend: TTSBackendPreference = {
            if baseBackend == .mlxAudio, EngineCapabilityMatrix.isPiperTTS(repo: ttsModel.repo) {
                return .piper
            }
            return baseBackend
        }()
        let ttsVoiceName = ttsPreference?.voiceID ?? settings.snapshot.ttsVoiceName
        if Self.isLocalTTSBackend(ttsBackend), modelManager.isTTSModelReady(ttsModel) {
            modelMemory.markLocalModelAccessed()
        }
        ttsService.speak(
            text: text,
            languageCode: language.ttsCode,
            backend: ttsBackend,
            mlxModelRepo: ttsModel.repo,
            mlxModelDirectory: modelManager.ttsModelDirectory(for: ttsModel),
            mlxModelReady: modelManager.isTTSModelReady(ttsModel),
            voiceName: ttsVoiceName,
            piperVoiceID: ttsBackend == .piper ? ttsPreference?.voiceID : nil,
            systemRate: settings.snapshot.systemTTSRate,
            systemPitch: settings.snapshot.systemTTSPitch,
            mlxTemperature: settings.snapshot.mlxTTSTemperature,
            outputDestination: outputDestination
        )
    }

    public func speakLiveTranslation(
        _ text: String,
        language: AppLanguage,
        outputDestination: SpeechOutputDestination
    ) {
        let decision = liveTTSDecision(target: language)
        let router = StreamingTTSRouter(
            nativeStreamingExecutor: { [weak self] text, language, outputDestination, decision in
                if decision.reason == .systemFallback || decision.model == nil {
                    self?.ttsService.speakAppleBufferedLive(
                        text: text,
                        languageCode: language.ttsCode,
                        rate: self?.settings.snapshot.systemTTSRate ?? Double(AVSpeechUtteranceDefaultSpeechRate),
                        pitch: self?.settings.snapshot.systemTTSPitch ?? 1.0,
                        outputDestination: outputDestination
                    )
                } else {
                    self?.speak(text, language: language, outputDestination: outputDestination)
                }
            },
            clauseAdapterExecutor: { [weak self] text, language, outputDestination, _ in
                self?.speak(text, language: language, outputDestination: outputDestination)
            },
            utteranceOnlyExecutor: { [weak self] text, language, outputDestination, _ in
                self?.speak(text, language: language, outputDestination: outputDestination)
            }
        )
        router.speak(
            text: text,
            language: language,
            outputDestination: outputDestination,
            decision: decision
        )
    }

    private func transcribeAudio(_ audio: [Float], language: AppLanguage) async throws -> SpeechRecognitionResult {
        var lastFailure: Error?
        var localFailure: Error?
        let languagePreference = settings.snapshot.speechBackendPreference == .hybrid
            ? settings.snapshot.asrLanguagePreference(for: language.code)
            : nil
        let speechRoute = resolvedSpeechRoute(languagePreference: languagePreference, language: language)
        #if DEBUG
        LiveDiagnostics.log(
            "LIVE_TRANSLATE_ASR_ROUTE source=\(language.code) preference=\(languagePreference?.backend.rawValue ?? settings.snapshot.speechBackendPreference.rawValue) route=\(speechRoute.map(\.title).joined(separator: "->"))"
        )
        #endif

        for route in speechRoute {
            try Task.checkCancellation()
            do {
                switch route {
                case .appleSpeech:
                    #if DEBUG
                    LiveDiagnostics.log("LIVE_TRANSLATE_ASR_STEP_START step=\(route.title) source=\(language.code) locale=\(language.ttsCode)")
                    #endif
                    let result = try await appleSpeechRecognizer.transcribe(audioBuffer: audio, languageCode: language.ttsCode)
                    lastProvider = result.provider
                    #if DEBUG
                    LiveDiagnostics.log("LIVE_TRANSLATE_ASR_STEP_DONE step=\(route.title) provider=\(result.provider.rawValue) language=\(result.languageCode ?? "unknown") confidence=\(result.confidence.map { String(format: "%.3f", $0) } ?? "unknown") chars=\(result.text.count)")
                    #endif
                    return result
                case .mlxLocal:
                    return try await transcribeWithMLXFallback(
                        audio,
                        language: language,
                        languagePreference: languagePreference
                    )
                }
            } catch {
                try checkCancellation(after: error)
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_ASR_STEP_ERROR step=\(route.title) source=\(language.code) error=\(error.localizedDescription)")
                #endif
                if route == .appleSpeech {
                    lastFailure = error
                } else if isMissingSkippedLocalSpeechModel(error) {
                    if lastFailure == nil {
                        lastFailure = error
                    }
                } else {
                    lastFailure = error
                    localFailure = error
                }
            }
        }

        if let localFailure,
           let lastFailure,
           shouldPreferLocalSpeechFailure(localFailure, over: lastFailure) {
            throw localFailure
        }

        throw lastFailure ?? VTranslatorError.backendUnavailable("No speech recognition backend is available.")
    }

    private func mlxASRModels(
        for languagePreference: ASRLanguagePreference?,
        language: AppLanguage
    ) throws -> [AIModelInfo] {
        var candidates: [AIModelInfo] = []
        if languagePreference?.backend == .mlxAudio,
           let repo = languagePreference?.modelRepo,
           let model = ModelManager.whisperModel(repo: repo) {
            candidates.append(model)
        }
        if settings.snapshot.speechBackendPreference == .mlxAudio {
            let selected = modelManager.selectedWhisperModel
            candidates.append(selected)
        }
        candidates.append(contentsOf: preferredFallbackMLXASRModels(for: language))
        candidates.append(modelManager.selectedWhisperModel)
        candidates.append(contentsOf: ModelManager.whisperModels)

        var seen = Set<String>()
        let supported = candidates.filter { model in
            guard !seen.contains(model.repo) else { return false }
            seen.insert(model.repo)
            return EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: language.code, modelRepo: model.repo)
        }

        if supported.isEmpty {
            throw VTranslatorError.backendUnavailable("No local MLX ASR model supports \(language.name).")
        }
        return supported
    }

    private func selectedSpeechUsesMLX(language: AppLanguage) -> Bool {
        let languagePreference = settings.snapshot.speechBackendPreference == .hybrid
            ? settings.snapshot.asrLanguagePreference(for: language.code)
            : nil
        guard let model = try? mlxASRModels(for: languagePreference, language: language)
            .first(where: { modelManager.isSpeechModelReady($0) }) else {
            return false
        }
        return !EngineCapabilityMatrix.isCrispASRGGUF(repo: model.repo)
    }

    private func preferredFallbackMLXASRModels(for language: AppLanguage) -> [AIModelInfo] {
        _ = language
        return [ModelManager.qwen3ASRGGUFModel]
    }

    private func transcribeWithMLXFallback(
        _ audio: [Float],
        language: AppLanguage,
        languagePreference: ASRLanguagePreference?
    ) async throws -> SpeechRecognitionResult {
        let models = try mlxASRModels(for: languagePreference, language: language)
        var lastFailure: Error?
        var localFailure: Error?

        for model in models {
            try Task.checkCancellation()
            #if DEBUG
            let capability = EngineCapabilityMatrix.liveASRCapability(modelRepo: model.repo, languageCode: language.code)
            LiveDiagnostics.log("LIVE_TRANSLATE_ASR_STEP_START step=\(SpeechBackendRouteStep.mlxLocal.title) source=\(language.code) model=\(model.repo) ready=\(modelManager.isSpeechModelReady(model)) tier=\(capability.tier.rawValue) partial=\(capability.emitsPartialText)")
            #endif
            do {
                return try await transcribeWithMLX(audio, language: language, model: model)
            } catch {
                try checkCancellation(after: error)
                lastFailure = error
                if !isMissingSkippedLocalSpeechModel(error) {
                    localFailure = error
                }
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_ASR_MLX_MODEL_ERROR source=\(language.code) model=\(model.repo) error=\(error.localizedDescription)")
                #endif
            }
        }

        if let localFailure {
            throw localFailure
        }
        throw lastFailure ?? VTranslatorError.backendUnavailable("No local MLX ASR model is available for \(language.name).")
    }

    private func transcribeWithMLX(
        _ audio: [Float],
        language: AppLanguage,
        model: AIModelInfo = ModelManager.qwen3ASRGGUFModel
    ) async throws -> SpeechRecognitionResult {
        guard LanguageCatalog.mlxAudioASRLanguageName(for: language.code, modelRepo: model.repo) != nil else {
            throw VTranslatorError.backendUnavailable("\(model.name) does not support \(language.name) speech recognition.")
        }
        if !modelManager.isSpeechModelReady(model), modelPolicy == .allowDownloads {
            await modelManager.ensureSpeechModel(model)
        }
        if !modelManager.isSpeechModelReady(model) {
            throw VTranslatorError.modelMissing(model.name)
        }
        modelMemory.markLocalModelAccessed()
        #if DEBUG
        let capability = EngineCapabilityMatrix.liveASRCapability(modelRepo: model.repo, languageCode: language.code)
        LiveDiagnostics.log("LIVE_TRANSLATE_ASR_MLX_LOAD_START source=\(language.code) model=\(model.repo) tier=\(capability.tier.rawValue) cache=\(capability.usesStateCache)")
        let loadStartedAt = Date()
        #endif
        try await speechRecognizer.loadModel(from: modelManager.speechModelDirectory(for: model))
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_ASR_MLX_LOAD_DONE model=\(model.repo) elapsed=\(String(format: "%.3f", Date().timeIntervalSince(loadStartedAt)))")
        #endif
        let result = try await speechRecognizer.transcribe(audioBuffer: audio, languageCode: language.code)
        modelMemory.markLocalModelAccessed()
        lastProvider = result.provider
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_ASR_STEP_DONE step=\(SpeechBackendRouteStep.mlxLocal.title) provider=\(result.provider.rawValue) language=\(result.languageCode ?? "unknown") confidence=\(result.confidence.map { String(format: "%.3f", $0) } ?? "unknown") chars=\(result.text.count) tier=\(capability.tier.rawValue)")
        #endif
        return result
    }

    private func prewarmSpeech(language: AppLanguage) async {
        let languagePreference = settings.snapshot.speechBackendPreference == .hybrid
            ? settings.snapshot.asrLanguagePreference(for: language.code)
            : nil
        guard resolvedSpeechRoute(
            languagePreference: languagePreference,
            language: language
        ).contains(.mlxLocal),
              let model = try? mlxASRModels(for: languagePreference, language: language)
                .first(where: { modelManager.isSpeechModelReady($0) }) else {
            return
        }
        modelMemory.markLocalModelAccessed()
        try? await speechRecognizer.loadModel(from: modelManager.speechModelDirectory(for: model))
    }

    private func prewarmTranslation(source: AppLanguage, target: AppLanguage) async {
        let request = TranslationRequest(text: "", sourceLanguage: source, targetLanguage: target)
        let languagePreference = settings.snapshot.backendPreference == .hybrid
            ? settings.snapshot.translationLanguagePreference(source: source.code, target: target.code)
            : nil
        let model = languagePreference?.modelRepo.flatMap(ModelManager.translationModel(repo:))
            ?? modelManager.selectedTranslationModel
        guard resolvedTranslationRoute(
            request: request,
            languagePreference: languagePreference,
            model: model
        ).contains(.mlxLocal),
              EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: model.repo,
                sourceCode: source.code,
                targetCode: target.code
              ),
              modelManager.isTranslationModelReady(model) else {
            return
        }
        modelMemory.markLocalModelAccessed()
        try? await translationEngine.loadModel(
            repo: model.repo,
            directory: modelManager.translationModelDirectory(for: model)
        )
    }

    private func prewarmTTS(language: AppLanguage) async {
        let ttsPreference = settings.snapshot.ttsBackendPreference == .hybrid
            ? settings.snapshot.ttsLanguagePreference(for: language.code)
            : nil
        let backend = Self.resolvedTTSBackend(
            snapshot: settings.snapshot,
            languageCode: language.code,
            routePolicy: routePolicy
        )
        let model = resolvedTTSModel(
            backend: backend,
            preference: ttsPreference,
            language: language
        )
        let modelDirectory = modelManager.ttsModelDirectory(for: model)

        switch backend {
        case .piper, .moonshine:
            guard modelManager.isTTSModelReady(model),
                  EngineCapabilityMatrix.supportsPiperTTS(languageCode: language.ttsCode) else {
                return
            }
            modelMemory.markLocalModelAccessed()
            let voice = PiperVoiceCatalog.readyVoice(
                preferredID: ttsPreference?.voiceID,
                languageCode: language.ttsCode,
                root: modelDirectory
            )
            try? PiperTTSService.prewarm(
                languageCode: language.ttsCode,
                modelDirectory: modelDirectory,
                voice: voice
            )
        case .metaMMS:
            guard modelManager.isTTSModelReady(model),
                  EngineCapabilityMatrix.supportsMMSTTS(languageCode: language.ttsCode) else {
                return
            }
            modelMemory.markLocalModelAccessed()
            try? MetaMMSTTSService.prewarm(
                languageCode: language.ttsCode,
                modelDirectory: modelDirectory
            )
        case .system:
            _ = AppleVoiceSelector.selectedVoice(languageCode: language.ttsCode)
        case .mlxAudio, .hybrid:
            break
        }
    }

    private func requireTranslationModel(_ model: AIModelInfo) async throws {
        try Task.checkCancellation()
        if modelManager.isTranslationModelReady(model) { return }
        guard modelPolicy == .allowDownloads else { throw VTranslatorError.modelMissing(model.name) }
        await modelManager.changeTranslationModel(to: model)
        try Task.checkCancellation()
        guard modelManager.isTranslationModelReady(model) else { throw VTranslatorError.modelMissing(model.name) }
    }

    private func translateWithMLX(_ request: TranslationRequest, model: AIModelInfo? = nil) async throws -> TranslationResult {
        let translationModel = model ?? modelManager.selectedTranslationModel
        guard EngineCapabilityMatrix.supportsMLXTranslation(
            modelRepo: translationModel.repo,
            sourceCode: request.sourceLanguage.code,
            targetCode: request.targetLanguage.code
        ) else {
            throw VTranslatorError.backendUnavailable(
                EngineCapabilityMatrix.unsupportedTranslationReason(
                    source: request.sourceLanguage,
                    target: request.targetLanguage
                )
            )
        }

        try await requireTranslationModel(translationModel)
        modelMemory.markLocalModelAccessed()
        try await translationEngine.loadModel(
            repo: translationModel.repo,
            directory: modelManager.translationModelDirectory(for: translationModel)
        )
        let result = try await translationEngine.translate(request)
        modelMemory.markLocalModelAccessed()
        lastProvider = result.provider
        return result
    }

    private func translateLiveParagraphWithMLX(
        _ request: LiveContextualTranslationRequest,
        model: AIModelInfo? = nil
    ) async throws -> TranslationResult {
        let translationModel = model ?? modelManager.selectedTranslationModel
        guard EngineCapabilityMatrix.supportsMLXTranslation(
            modelRepo: translationModel.repo,
            sourceCode: request.sourceLanguage.code,
            targetCode: request.targetLanguage.code
        ) else {
            throw VTranslatorError.backendUnavailable(
                EngineCapabilityMatrix.unsupportedTranslationReason(
                    source: request.sourceLanguage,
                    target: request.targetLanguage
                )
            )
        }

        if MLXRuntime.isSimulatorBuild {
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_MLX_SIMULATOR_BLOCK model=\(translationModel.repo)")
            #endif
            throw VTranslatorError.backendUnavailable(
                "Live MLX translation is disabled in iOS Simulator because model loading can block the live session. Use a physical iPhone for real local MLX validation."
            )
        }

        try await requireTranslationModel(translationModel)
        modelMemory.markLocalModelAccessed()
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_MLX_LOAD_START model=\(translationModel.repo)")
        let loadStartedAt = Date()
        #endif
        do {
            try await withLiveMLXTimeout(
                seconds: Self.liveMLXLoadTimeoutSeconds,
                stage: "load"
            ) {
                try await self.translationEngine.loadModel(
                    repo: translationModel.repo,
                    directory: self.modelManager.translationModelDirectory(for: translationModel)
                )
            }
        } catch {
            markLiveMLXUnavailableIfTimeout(error)
            throw error
        }
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_MLX_LOAD_DONE elapsed=\(String(format: "%.3f", Date().timeIntervalSince(loadStartedAt)))")
        LiveDiagnostics.log("LIVE_TRANSLATE_MLX_GENERATE_START chars=\(request.currentText.count) final=\(request.isFinal)")
        let generateStartedAt = Date()
        #endif
        var result: TranslationResult
        do {
            result = try await withLiveMLXTimeout(
                seconds: Self.liveMLXGenerateTimeoutSeconds,
                stage: "generate"
            ) {
                try await self.translationEngine.translateLiveParagraph(request)
            }
            if !Self.isPlausibleTargetLanguage(result) {
                #if DEBUG
                LiveDiagnostics.log(
                    "LIVE_TRANSLATE_TARGET_LANGUAGE_RETRY target=\(request.targetLanguage.code) chars=\(result.translatedText.count)"
                )
                #endif
                result = try await withLiveMLXTimeout(
                    seconds: Self.liveMLXGenerateTimeoutSeconds,
                    stage: "target-language-retry"
                ) {
                    try await self.translationEngine.retryLiveParagraphInTargetLanguage(request)
                }
            }
        } catch {
            markLiveMLXUnavailableIfTimeout(error)
            throw error
        }
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_MLX_GENERATE_DONE elapsed=\(String(format: "%.3f", Date().timeIntervalSince(generateStartedAt))) chars=\(result.translatedText.count)")
        #endif
        modelMemory.markLocalModelAccessed()
        lastProvider = result.provider
        return result
    }

    private func markLiveMLXUnavailableIfTimeout(_ error: Error) {
        guard Self.isLiveMLXTimeout(error) else { return }
        liveMLXUnavailableUntil = Date().addingTimeInterval(Self.liveMLXCooldownSeconds)
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_MLX_COOLDOWN seconds=\(Self.liveMLXCooldownSeconds)")
        #endif
    }

    private static func isLiveMLXTimeout(_ error: Error) -> Bool {
        error.localizedDescription.contains("Live MLX translation")
            && error.localizedDescription.contains("timed out")
    }

    private func withLiveMLXTimeout<T: Sendable>(
        seconds: TimeInterval,
        stage: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        do {
            return try await MLXRuntime.withTimeout(.seconds(seconds), operation: operation)
        } catch is MLXRuntime.Timeout {
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_MLX_\(stage.uppercased())_TIMEOUT seconds=\(seconds)")
            #endif
            throw VTranslatorError.operationFailed("Live MLX translation \(stage) timed out after \(String(format: "%.0f", seconds))s.")
        }
    }

    private func translateBatchWithMLX(_ requests: [TranslationRequest], model: AIModelInfo? = nil) async throws -> [TranslationResult] {
        guard let first = requests.first else { return [] }
        let totalStartedAt = Date()
        let translationModel = model ?? modelManager.selectedTranslationModel
        guard requests.allSatisfy({
            EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: translationModel.repo,
                sourceCode: $0.sourceLanguage.code,
                targetCode: $0.targetLanguage.code
            )
        }) else {
            throw VTranslatorError.backendUnavailable(
                EngineCapabilityMatrix.unsupportedTranslationReason(
                    source: first.sourceLanguage,
                    target: first.targetLanguage
                )
            )
        }

        try await requireTranslationModel(translationModel)
        modelMemory.markLocalModelAccessed()
        let loadStartedAt = Date()
        try await translationEngine.loadModel(
            repo: translationModel.repo,
            directory: modelManager.translationModelDirectory(for: translationModel)
        )
        let modelLoadSeconds = Date().timeIntervalSince(loadStartedAt)

        let batchSize = 8
        var results: [TranslationResult] = []
        results.reserveCapacity(requests.count)
        var startIndex = 0
        var batchCount = 0
        let generationStartedAt = Date()
        while startIndex < requests.count {
            try Task.checkCancellation()
            let endIndex = min(startIndex + batchSize, requests.count)
            let chunk = Array(requests[startIndex..<endIndex])
            results.append(contentsOf: try await translationEngine.translateBatch(chunk))
            batchCount += 1
            startIndex = endIndex
        }
        let generationSeconds = Date().timeIntervalSince(generationStartedAt)
        modelMemory.markLocalModelAccessed()
        lastProvider = results.first?.provider
        if let provider = results.first?.provider {
            lastBatchMetrics = TranslationBatchMetrics(
                provider: provider,
                modelRepo: translationModel.repo,
                requestCount: requests.count,
                batchCount: batchCount,
                modelLoadSeconds: modelLoadSeconds,
                generationSeconds: generationSeconds,
                totalSeconds: Date().timeIntervalSince(totalStartedAt)
            )
        }
        return results
    }

    private func hasEnoughAudio(_ audio: [Float]) -> Bool {
        audio.count >= 1_600
    }

    private func validateTranslationResult(
        _ result: TranslationResult,
        rejectSourceCopies: Bool
    ) throws {
        guard rejectSourceCopies, Self.looksLikeSourceCopy(result) else { return }
        throw VTranslatorError.operationFailed("Translation output matched the source text.")
    }

    private func validateLiveTranslationTargetLanguage(_ result: TranslationResult) throws {
        guard Self.isPlausibleTargetLanguage(result) else {
            throw VTranslatorError.operationFailed(
                "Translation output did not match the selected target language."
            )
        }
    }

    nonisolated static func isPlausibleTargetLanguage(_ result: TranslationResult) -> Bool {
        guard result.targetLanguage.code == "zh" else { return true }
        if containsHan(result.translatedText) { return true }

        let sourceLetters = result.sourceText.unicodeScalars.filter {
            CharacterSet.letters.contains($0)
        }.count
        let translatedLetters = result.translatedText.unicodeScalars.filter {
            CharacterSet.letters.contains($0)
        }.count
        return sourceLetters <= 3 && translatedLetters <= 3
    }

    private static func looksLikeSourceCopy(_ result: TranslationResult) -> Bool {
        guard result.sourceLanguage.code != result.targetLanguage.code else { return false }
        let source = normalizedForTranslationIdentity(result.sourceText)
        let translated = normalizedForTranslationIdentity(result.translatedText)
        guard !source.isEmpty, !translated.isEmpty else { return false }
        if source == translated { return true }
        if result.sourceLanguage.code == "zh",
           result.targetLanguage.code != "zh",
           containsHan(result.translatedText) {
            return true
        }
        return false
    }

    private static func normalizedForTranslationIdentity(_ text: String) -> String {
        text
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            .joined()
    }

    private nonisolated static func containsHan(_ text: String) -> Bool {
        text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
    }

    private func isMissingSkippedLocalSpeechModel(_ error: Error) -> Bool {
        guard modelPolicy == .skipMissingLocalModels else { return false }
        if case .modelMissing = error as? VTranslatorError {
            return true
        }
        return false
    }

    private func shouldPreferLocalSpeechFailure(_ localFailure: Error, over finalFailure: Error) -> Bool {
        if isMissingSkippedLocalSpeechModel(localFailure),
           isRecoverableAppleSpeechFailure(finalFailure) {
            return false
        }
        if isRecoverableAppleSpeechFailure(finalFailure) {
            return true
        }
        switch finalFailure as? VTranslatorError {
        case .noSpeechDetected:
            return true
        default:
            return false
        }
    }

    private func isRecoverableAppleSpeechFailure(_ error: Error) -> Bool {
        let message = error.localizedDescription
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return message == "retry"
            || message.contains("try again")
            || message.contains("speech recognition request failed")
            || message.contains("apple speech offline recognition is not available")
            || message.contains("apple speech is not available")
    }

    private func shouldPreferLocalTranslationFailure(_ localFailure: Error, over finalFailure: Error) -> Bool {
        guard case .unsupportedLanguagePair = finalFailure as? VTranslatorError else {
            return false
        }
        switch localFailure as? VTranslatorError {
        case .modelMissing, .backendUnavailable, .unsupportedLanguagePair:
            return true
        default:
            return false
        }
    }
}
