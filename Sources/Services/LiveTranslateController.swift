import Foundation
import Combine

public protocol LiveAudioRecording: AnyObject {
    var onAudioBufferAvailable: (([Float]) -> Void)? { get set }
    func startRecording() throws
    func recoverRecordingIfNeeded()
    func stopRecording()
}

public extension LiveAudioRecording {
    func recoverRecordingIfNeeded() {}
}

extension AudioRecorder: LiveAudioRecording {}

@MainActor
public protocol LiveSpeechOutputControlling: AnyObject {
    var onSpeakingFinished: (() -> Void)? { get set }
    var isSpeaking: Bool { get }
    var isGenerating: Bool { get }
    func stop()
}

extension TTSService: LiveSpeechOutputControlling {}

@MainActor
public protocol LiveTranslationProcessing: AnyObject {
    var speechOutput: any LiveSpeechOutputControlling { get }
    func prewarm(
        source: AppLanguage,
        target: AppLanguage,
        includeSpeech: Bool,
        includeTranslation: Bool,
        includeTTS: Bool,
        bidirectional: Bool,
        refreshCache: Bool
    ) async
    func processSpeechSegment(_ audio: [Float], source: AppLanguage, target: AppLanguage) async throws -> (SpeechRecognitionResult, TranslationResult)
    func transcribeSpeechSegment(_ audio: [Float], source: AppLanguage) async throws -> SpeechRecognitionResult
    func streamSpeechSegment(_ audio: [Float], source: AppLanguage) -> AsyncThrowingStream<LiveASRStreamEvent, Error>
    func translateLiveParagraph(_ request: LiveContextualTranslationRequest) async throws -> TranslationResult
    func speak(_ text: String, language: AppLanguage, outputDestination: SpeechOutputDestination)
    func speakLiveTranslation(_ text: String, language: AppLanguage, outputDestination: SpeechOutputDestination)
    func liveASRCapability(source: AppLanguage) -> EngineCapabilityMatrix.LiveASRCapability?
    func liveTTSCapability(target: AppLanguage) -> EngineCapabilityMatrix.LiveTTSCapability?
    func liveASRDecisionReason(source: AppLanguage) -> LiveEngineCapabilityRouter.DecisionReason?
    func liveTTSDecisionReason(target: AppLanguage) -> LiveEngineCapabilityRouter.DecisionReason?
}

public extension LiveTranslationProcessing {
    func streamSpeechSegment(_ audio: [Float], source: AppLanguage) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    let speech = try await transcribeSpeechSegment(audio, source: source)
                    continuation.yield(.final(speech))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    func speakLiveTranslation(_ text: String, language: AppLanguage, outputDestination: SpeechOutputDestination) {
        speak(text, language: language, outputDestination: outputDestination)
    }

    func liveASRCapability(source: AppLanguage) -> EngineCapabilityMatrix.LiveASRCapability? {
        nil
    }

    func liveTTSCapability(target: AppLanguage) -> EngineCapabilityMatrix.LiveTTSCapability? {
        nil
    }

    func liveASRDecisionReason(source: AppLanguage) -> LiveEngineCapabilityRouter.DecisionReason? {
        nil
    }

    func liveTTSDecisionReason(target: AppLanguage) -> LiveEngineCapabilityRouter.DecisionReason? {
        nil
    }
}

extension TranslationPipeline: LiveTranslationProcessing {
    public var speechOutput: any LiveSpeechOutputControlling { tts }

    public func liveASRCapability(source: AppLanguage) -> EngineCapabilityMatrix.LiveASRCapability? {
        liveASRDecision(source: source).capability
    }

    public func liveTTSCapability(target: AppLanguage) -> EngineCapabilityMatrix.LiveTTSCapability? {
        liveTTSDecision(target: target).capability
    }

    public func liveASRDecisionReason(source: AppLanguage) -> LiveEngineCapabilityRouter.DecisionReason? {
        liveASRDecision(source: source).reason
    }

    public func liveTTSDecisionReason(target: AppLanguage) -> LiveEngineCapabilityRouter.DecisionReason? {
        liveTTSDecision(target: target).reason
    }
}

public enum LiveTranslateOutputMode: String, CaseIterable, Equatable, Identifiable {
    case headphoneLive
    case captionFallback

    public var id: String { rawValue }

    public static func resolved(hasHeadphones: Bool) -> LiveTranslateOutputMode {
        hasHeadphones ? .headphoneLive : .captionFallback
    }

    public var outputDestination: SpeechOutputDestination {
        switch self {
        case .headphoneLive:
            return .headphonesPreferred
        case .captionFallback:
            return .systemDefault
        }
    }

    public var speaksTranslation: Bool {
        self == .headphoneLive
    }
}

public enum LiveSpeaker: String, Equatable, Codable {
    case partner
    case user

    public var next: LiveSpeaker {
        self == .partner ? .user : .partner
    }
}

public enum LiveRecoverability: Equatable {
    case recoverable
    case blocking
}

public enum LiveUtterancePhase: Equatable {
    case draft
    case finalSource
    case translating
    case translated
    case speaking
    case complete
    case failed(LiveRecoverability)
}

public struct LiveUtterance: Identifiable, Equatable {
    public let id: UUID
    public let speaker: LiveSpeaker
    public let sourceLanguage: AppLanguage
    public let targetLanguage: AppLanguage
    public var sourceText: String
    public var translatedText: String?
    public var phase: LiveUtterancePhase
    public var startedAt: Date
    public var finalizedAt: Date?
    public var endsParagraph: Bool

    public init(
        id: UUID = UUID(),
        speaker: LiveSpeaker,
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage,
        sourceText: String,
        translatedText: String? = nil,
        phase: LiveUtterancePhase,
        startedAt: Date = Date(),
        finalizedAt: Date? = nil,
        endsParagraph: Bool = false
    ) {
        self.id = id
        self.speaker = speaker
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.phase = phase
        self.startedAt = startedAt
        self.finalizedAt = finalizedAt
        self.endsParagraph = endsParagraph
    }
}

public struct LiveTranscriptParagraph: Identifiable, Equatable {
    public let id: UUID
    public let speaker: LiveSpeaker
    public let sourceLanguage: AppLanguage
    public let targetLanguage: AppLanguage
    public var sourceText: String
    public var translatedText: String
    public var phase: LiveUtterancePhase
    public var endsParagraph: Bool

    public static func paragraphs(from utterances: [LiveUtterance]) -> [LiveTranscriptParagraph] {
        var paragraphs: [LiveTranscriptParagraph] = []

        for utterance in utterances {
            let sourceText = utterance.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let translatedText = (utterance.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sourceText.isEmpty || !translatedText.isEmpty else { continue }
            guard !isFailed(utterance.phase) else { continue }

            if let last = paragraphs.last,
               !last.endsParagraph,
               last.canAppend(utterance) {
                paragraphs[paragraphs.count - 1].sourceText = appendParagraphText(last.sourceText, sourceText)
                paragraphs[paragraphs.count - 1].translatedText = appendParagraphText(last.translatedText, translatedText)
                paragraphs[paragraphs.count - 1].phase = utterance.phase
                paragraphs[paragraphs.count - 1].endsParagraph = utterance.endsParagraph
            } else {
                paragraphs.append(
                    LiveTranscriptParagraph(
                        id: utterance.id,
                        speaker: utterance.speaker,
                        sourceLanguage: utterance.sourceLanguage,
                        targetLanguage: utterance.targetLanguage,
                        sourceText: sourceText,
                        translatedText: translatedText,
                        phase: utterance.phase,
                        endsParagraph: utterance.endsParagraph
                    )
                )
            }
        }

        return paragraphs
    }

    private func canAppend(_ utterance: LiveUtterance) -> Bool {
        guard speaker == utterance.speaker,
              sourceLanguage.code == utterance.sourceLanguage.code,
              targetLanguage.code == utterance.targetLanguage.code else {
            return false
        }

        switch (phase, utterance.phase) {
        case (.failed, _), (_, .failed):
            return false
        default:
            return true
        }
    }

    private static func isFailed(_ phase: LiveUtterancePhase) -> Bool {
        switch phase {
        case .failed:
            return true
        default:
            return false
        }
    }

    private static func appendParagraphText(_ current: String, _ next: String) -> String {
        let current = current.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return next }
        guard !next.isEmpty else { return current }
        if shouldJoinWithoutSpace(current, next) {
            return current + next
        }
        return current + " " + next
    }

    private static func shouldJoinWithoutSpace(_ current: String, _ next: String) -> Bool {
        guard let last = current.unicodeScalars.last,
              let first = next.unicodeScalars.first else {
            return false
        }
        if CharacterSet.whitespacesAndNewlines.contains(last) || CharacterSet.whitespacesAndNewlines.contains(first) {
            return true
        }
        if isCJK(last) || isCJK(first) {
            return true
        }
        if "，。！？；：、,.!?;:)）]】".unicodeScalars.contains(first) {
            return true
        }
        if "([（【".unicodeScalars.contains(last) {
            return true
        }
        return false
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }
}

public struct LiveTranslateDebugSnapshot: Equatable {
    public var latestLevel: LiveSpeechLevel
    public var pendingSegmentCount: Int
    public var lastSegmentEndReason: LiveSpeechSegmentEndReason?
    public var provider: AIBackendProvider?
    public var processingDuration: TimeInterval?

    public static let empty = LiveTranslateDebugSnapshot(
        latestLevel: .silent,
        pendingSegmentCount: 0,
        lastSegmentEndReason: nil,
        provider: nil,
        processingDuration: nil
    )
}

public enum LiveTranslateState: Equatable {
    case idle
    case preflight
    case ready
    case listening
    case drafting
    case finalizing
    case translating
    case speaking
    case paused
    case recovering
    case blocked

    public var title: String {
        switch self {
        case .idle:
            return "Ready"
        case .preflight:
            return "Checking setup"
        case .ready:
            return "Ready"
        case .listening, .drafting:
            return "Listening"
        case .finalizing, .translating:
            return "Translating"
        case .speaking:
            return "Playing translation"
        case .paused:
            return "Paused"
        case .recovering:
            return "Recovering"
        case .blocked:
            return "Needs setup"
        }
    }
}

public enum LiveTranslatePreflightIssueKind: Equatable {
    case microphonePermission
    case headphonesRequired
    case unsupportedLanguagePair
    case missingSpeechModel
    case missingTranslationModel
    case missingTTSModel
}

public struct LiveTranslatePreflightIssue: Identifiable, Equatable {
    public let id = UUID()
    public let kind: LiveTranslatePreflightIssueKind
    public let message: String
    public let actionTitle: String?

    public init(kind: LiveTranslatePreflightIssueKind, message: String, actionTitle: String? = nil) {
        self.kind = kind
        self.message = message
        self.actionTitle = actionTitle
    }

    public static func == (lhs: LiveTranslatePreflightIssue, rhs: LiveTranslatePreflightIssue) -> Bool {
        lhs.kind == rhs.kind &&
        lhs.message == rhs.message &&
        lhs.actionTitle == rhs.actionTitle
    }
}

@MainActor
public protocol LiveTranslatePreflightChecking {
    func check(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage,
        outputMode: LiveTranslateOutputMode,
        settings: AppSettingsSnapshot,
        routeStatus: AudioRouteManager.RouteStatus
    ) -> LiveTranslatePreflightIssue?
}

public struct AllowingLiveTranslatePreflightChecker: LiveTranslatePreflightChecking {
    public init() {}

    public func check(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage,
        outputMode: LiveTranslateOutputMode,
        settings: AppSettingsSnapshot,
        routeStatus: AudioRouteManager.RouteStatus
    ) -> LiveTranslatePreflightIssue? {
        nil
    }
}

@MainActor
public final class ModelBackedLiveTranslatePreflightChecker: LiveTranslatePreflightChecking {
    private let modelManager: ModelManager

    public init(modelManager: ModelManager) {
        self.modelManager = modelManager
    }

    public func check(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage,
        outputMode: LiveTranslateOutputMode,
        settings: AppSettingsSnapshot,
        routeStatus: AudioRouteManager.RouteStatus
    ) -> LiveTranslatePreflightIssue? {
        if sourceLanguage.code == targetLanguage.code {
            return LiveTranslatePreflightIssue(
                kind: .unsupportedLanguagePair,
                message: "Choose two different languages before starting.",
                actionTitle: "Swap languages"
            )
        }

        let liveASRModel = settings.liveASRModel
        guard EngineCapabilityMatrix.supportsMLXAudioASR(
            languageCode: sourceLanguage.code,
            modelRepo: liveASRModel.repo
        ) else {
            return LiveTranslatePreflightIssue(
                kind: .unsupportedLanguagePair,
                message: "\(liveASRModel.name) does not support \(sourceLanguage.name) recognition.",
                actionTitle: "Choose ASR model"
            )
        }

        let speechPreference = ASRLanguagePreference(
            backend: .mlxAudio,
            modelRepo: liveASRModel.repo
        )
        if requiresLocalSpeechModel(speechPreference.backend),
           !isSelectedSpeechModelReady(for: sourceLanguage, preference: speechPreference) {
            return LiveTranslatePreflightIssue(
                kind: .missingSpeechModel,
                message: "Download \(liveASRModel.name) before starting Live Translate.",
                actionTitle: "Open Settings"
            )
        }

        let translationPreference = settings.backendPreference == .hybrid
            ? (settings.translationLanguagePreference(
                source: sourceLanguage.code,
                target: targetLanguage.code
            ) ?? TranslationLanguagePreference(backend: .hybrid, modelRepo: nil))
            : TranslationLanguagePreference(backend: settings.backendPreference, modelRepo: nil)
        if requiresLocalTranslationModel(translationPreference.backend) {
            let translationModel = translationPreference.modelRepo.flatMap(ModelManager.translationModel(repo:))
                ?? modelManager.selectedTranslationModel
            guard EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: translationModel.repo,
                sourceCode: sourceLanguage.code,
                targetCode: targetLanguage.code
            ) else {
                return LiveTranslatePreflightIssue(
                    kind: .unsupportedLanguagePair,
                    message: EngineCapabilityMatrix.unsupportedTranslationReason(
                        source: sourceLanguage,
                        target: targetLanguage
                    ),
                    actionTitle: "Switch translation engine"
                )
            }

            if !modelManager.isTranslationModelReady(translationModel) {
                return LiveTranslatePreflightIssue(
                    kind: .missingTranslationModel,
                    message: "Download \(translationModel.name) before starting.",
                    actionTitle: "Open Settings"
                )
            }
        }

        let ttsLanguagePreference = settings.ttsBackendPreference == .hybrid
            ? settings.ttsLanguagePreference(for: targetLanguage.code)
            : nil
        let resolvedTTSBackend = TranslationPipeline.resolvedTTSBackend(
            snapshot: settings,
            languageCode: targetLanguage.code,
            routePolicy: .standard
        )
        let explicitTTSModelRepo: String? = {
            switch resolvedTTSBackend {
            case .piper:
                return ttsLanguagePreference?.modelRepo ?? ModelManager.piperTTSPackRepo
            case .metaMMS:
                return ttsLanguagePreference?.modelRepo ?? ModelManager.metaMMSTTSRepo
            case .mlxAudio:
                if let preferredRepo = ttsLanguagePreference?.modelRepo {
                    return preferredRepo
                }
                if EngineCapabilityMatrix.supportsMLXTTS(
                    modelRepo: modelManager.selectedTTSModel.repo,
                    languageCode: targetLanguage.ttsCode
                ) {
                    return modelManager.selectedTTSModel.repo
                }
                return nil
            case .system, .moonshine, .hybrid:
                return ttsLanguagePreference?.modelRepo
            }
        }()
        let ttsPreference = TTSLanguagePreference(
            backend: resolvedTTSBackend,
            modelRepo: explicitTTSModelRepo,
            voiceID: ttsLanguagePreference?.voiceID
        )
        if settings.autoSpeakTranslations,
           outputMode.speaksTranslation,
           requiresLocalTTSModel(ttsPreference.backend),
           !isSelectedTTSModelReady(for: targetLanguage, preference: ttsPreference) {
            return LiveTranslatePreflightIssue(
                kind: .missingTTSModel,
                message: "Voice output is not ready for \(targetLanguage.name).",
                actionTitle: "Open Settings"
            )
        }

        return nil
    }

    private func requiresLocalSpeechModel(_ preference: SpeechBackendPreference) -> Bool {
        preference == .mlxAudio || preference == .moonshine
    }

    private func requiresLocalTranslationModel(_ preference: AIBackendPreference) -> Bool {
        preference == .mlxLocal
    }

    private func requiresLocalTTSModel(_ preference: TTSBackendPreference) -> Bool {
        preference == .piper || preference == .metaMMS || preference == .mlxAudio
    }

    private func isSelectedTTSModelReady(for language: AppLanguage, preference: TTSLanguagePreference) -> Bool {
        switch preference.backend {
        case .piper:
            let model = preference.modelRepo.flatMap(ModelManager.ttsModel(repo:)) ?? ModelManager.piperTTSModel
            guard modelManager.isTTSModelReady(model),
                  EngineCapabilityMatrix.supportsPiperTTS(languageCode: language.ttsCode) else {
                return false
            }
            return PiperVoiceCatalog.readyVoice(
                preferredID: preference.voiceID,
                languageCode: language.ttsCode,
                root: modelManager.ttsModelDirectory(for: model)
            ) != nil
        case .mlxAudio:
            guard let model = preference.modelRepo.flatMap(ModelManager.ttsModel(repo:)) else { return false }
            return modelManager.isTTSModelReady(model)
                && EngineCapabilityMatrix.supportsMLXTTS(modelRepo: model.repo, languageCode: language.ttsCode)
        case .metaMMS:
            let model = preference.modelRepo.flatMap(ModelManager.ttsModel(repo:)) ?? ModelManager.metaMMSTTSModel
            return modelManager.isTTSModelReady(model)
                && EngineCapabilityMatrix.supportsMMSTTS(languageCode: language.ttsCode)
                && MetaMMSTTSService.isReady(
                    languageCode: language.ttsCode,
                    modelDirectory: modelManager.ttsModelDirectory(for: model)
                )
        case .system, .moonshine, .hybrid:
            return true
        }
    }

    private func isSelectedSpeechModelReady(for language: AppLanguage, preference: ASRLanguagePreference) -> Bool {
        switch preference.backend {
        case .moonshine, .mlxAudio:
            let model = preference.modelRepo.flatMap(ModelManager.whisperModel(repo:)) ?? ModelManager.qwen3ASRGGUFModel
            return modelManager.isSpeechModelReady(model) &&
            EngineCapabilityMatrix.supportsMLXAudioASR(
                languageCode: language.code,
                modelRepo: model.repo
            )
        case .appleSpeech, .hybrid:
            return true
        }
    }
}

@MainActor
public final class LiveTranslateController: ObservableObject {
    @Published public private(set) var outputMode: LiveTranslateOutputMode = .captionFallback
    @Published public private(set) var state: LiveTranslateState = .idle
    @Published public private(set) var isRunning = false
    @Published public private(set) var utterances: [LiveUtterance] = []
    @Published public private(set) var activeDraftText: String?
    @Published public private(set) var blockingIssue: LiveTranslatePreflightIssue?
    @Published public private(set) var recoverableNotice: String?
    @Published public private(set) var routeWarning: String?
    @Published public private(set) var inputName: String?
    @Published public private(set) var outputName: String?
    @Published public private(set) var hasHeadphones = false
    @Published public private(set) var debugSnapshot: LiveTranslateDebugSnapshot = .empty

    private struct QueuedSegment {
        let segment: LiveSpeechSegment
        let outputMode: LiveTranslateOutputMode
        let speaker: LiveSpeaker
        let sourceLanguage: AppLanguage
        let targetLanguage: AppLanguage
        let token: UUID
    }

    private let pipeline: any LiveTranslationProcessing
    private let settings: AppSettings
    private let microphoneRecorder: any LiveAudioRecording
    private let preflightChecker: any LiveTranslatePreflightChecking
    private let historyStore: TranslationHistoryStore
    private var recorder: any LiveAudioRecording
    private let segmenterFactory: (AppSettingsSnapshot) -> LiveSpeechSegmenter
    private let routeStatusProvider: () -> AudioRouteManager.RouteStatus
    private var segmenter: LiveSpeechSegmenter
    private var audioEnhancer = LiveAudioEnhancer()
    private var pendingSegments: [QueuedSegment] = []
    private var isProcessingSegment = false
    private var isRecording = false
    private var runID = UUID()
    private var prewarmTask: Task<Void, Never>?
    private var speakingFallbackTask: Task<Void, Never>?
    private var currentOutputDestination: SpeechOutputDestination = .systemDefault
    private var liveSession: LiveTranslateSession?
    private var paragraphUtteranceIDs: [UUID: UUID] = [:]
    #if DEBUG
    private var debugForceSpeakerTTS = false
    private var liveAuditSession: LiveTranslateAuditSession?
    #endif

    public convenience init(modelManager: ModelManager, settings: AppSettings) {
        let pipeline = TranslationPipeline(
            modelManager: modelManager,
            settings: settings,
            modelPolicy: .skipMissingLocalModels
        )
        self.init(
            pipeline: pipeline,
            settings: settings,
            recorder: AudioRecorder(voiceProcessingEnabled: false),
            preflightChecker: ModelBackedLiveTranslatePreflightChecker(modelManager: modelManager)
        )
    }

    public init(
        pipeline: any LiveTranslationProcessing,
        settings: AppSettings,
        recorder: any LiveAudioRecording = AudioRecorder(),
        preflightChecker: (any LiveTranslatePreflightChecking)? = nil,
        historyStore: TranslationHistoryStore? = nil,
        segmenterFactory: @escaping (AppSettingsSnapshot) -> LiveSpeechSegmenter = LiveTranslateController.makeSegmenter(settings:),
        routeStatusProvider: @escaping () -> AudioRouteManager.RouteStatus = AudioRouteManager.currentRouteStatus
    ) {
        self.settings = settings
        self.pipeline = pipeline
        self.microphoneRecorder = recorder
        self.recorder = recorder
        self.preflightChecker = preflightChecker ?? AllowingLiveTranslatePreflightChecker()
        self.historyStore = historyStore ?? TranslationHistoryStore.shared
        self.segmenterFactory = segmenterFactory
        self.routeStatusProvider = routeStatusProvider
        self.segmenter = segmenterFactory(settings.snapshot)
        refreshRouteStatus()
    }

    public var sourceLanguage: AppLanguage {
        settings.partnerLanguage
    }

    public var targetLanguage: AppLanguage {
        settings.primaryLanguage
    }

    public var userFacingStatus: String {
        state.title
    }

    public func prewarmLiveSession(refreshCache: Bool = true) {
        prewarmTask?.cancel()
        let source = sourceLanguage
        let target = targetLanguage
        let selectedMode = outputMode
        let includeTTS = settings.snapshot.autoSpeakTranslations && selectedMode.speaksTranslation
        prewarmTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.prewarmLiveSessionNow(
                source: source,
                target: target,
                includeTTS: includeTTS,
                refreshCache: refreshCache
            )
        }
    }

    public func prewarmLiveSessionNow(refreshCache: Bool = true) async {
        await prewarmLiveSessionNow(
            source: sourceLanguage,
            target: targetLanguage,
            includeTTS: settings.snapshot.autoSpeakTranslations && outputMode.speaksTranslation,
            refreshCache: refreshCache
        )
    }

    private func prewarmLiveSessionNow(
        source: AppLanguage,
        target: AppLanguage,
        includeTTS: Bool,
        refreshCache: Bool
    ) async {
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_PREWARM_START source=\(source.code) target=\(target.code) includeTTS=\(includeTTS)")
        let startedAt = Date()
        #endif
        await pipeline.prewarm(
            source: source,
            target: target,
            includeSpeech: true,
            includeTranslation: true,
            includeTTS: includeTTS,
            bidirectional: false,
            refreshCache: refreshCache
        )
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_PREWARM_DONE elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
        #endif
    }

    public func start() {
        guard !isRunning else { return }
        recorder = microphoneRecorder
        #if DEBUG
        let shouldAudit = ProcessInfo.processInfo.arguments.contains("--live-audit")
        if shouldAudit {
            do {
                liveAuditSession = try LiveTranslateAuditSession(
                    sourceLanguageCode: sourceLanguage.code,
                    targetLanguageCode: targetLanguage.code
                )
            } catch {
                liveAuditSession = nil
                LiveDiagnostics.log("LIVE_AUDIT_START_ERROR error=\(error.localizedDescription)")
            }
        }
        startLiveSession(
            inputSource: LiveRecorderInputSource(
                recorder: recorder,
                auditSession: liveAuditSession
            ),
            auditSession: liveAuditSession
        )
        #else
        startLiveSession(inputSource: LiveRecorderInputSource(recorder: recorder))
        #endif
    }

    #if DEBUG
    public func startReplay(
        from fileURL: URL = LiveAudioReplayRecorder.defaultReplayURL,
        playbackSpeed: Double = 1,
        maxDurationSeconds: Double? = 180,
        allowsAssistedTranslation: Bool = true,
        forceSpeakerTTS: Bool = false
    ) {
        guard !isRunning else {
            LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_START_SKIP reason=alreadyRunning")
            return
        }
        LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_START_REQUEST path=\(fileURL.path) speed=\(String(format: "%.3f", playbackSpeed)) maxDuration=\(maxDurationSeconds.map { String(format: "%.3f", $0) } ?? "none") assisted=\(allowsAssistedTranslation) forceSpeakerTTS=\(forceSpeakerTTS)")
        debugForceSpeakerTTS = forceSpeakerTTS
        recorder = LiveAudioReplayRecorder(
            fileURL: fileURL,
            playbackSpeed: playbackSpeed,
            maxDurationSeconds: maxDurationSeconds
        )
        routeWarning = "Debug replay: \(fileURL.lastPathComponent)"
        startLiveSession(
            inputSource: LiveReplayAudioInputSource(
                fileURL: fileURL,
                playbackSpeed: playbackSpeed,
                maxDurationSeconds: maxDurationSeconds
            ),
            debugReplayTranscriptProvider: LiveReplayTranscriptProvider.defaultProviderIfAvailable(),
            debugAllowsReplayAssistedTranslation: allowsAssistedTranslation
        )
    }
    #endif

    private func startLiveSession(
        inputSource: any LiveAudioInputSource,
        debugReplayTranscriptProvider: LiveReplayTranscriptProvider? = nil,
        debugAllowsReplayAssistedTranslation: Bool = true,
        auditSession: LiveTranslateAuditSession? = nil
    ) {
        guard !isRunning else {
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_START_SKIP reason=alreadyRunning")
            #endif
            return
        }
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_CONTROLLER_START source=\(sourceLanguage.code) target=\(targetLanguage.code)")
        #endif
        recoverableNotice = nil
        blockingIssue = nil
        pendingSegments.removeAll(keepingCapacity: false)
        activeDraftText = nil
        isProcessingSegment = false
        #if DEBUG
        let forceSpeakerTTS = debugForceSpeakerTTS
        #else
        let forceSpeakerTTS = false
        #endif
        paragraphUtteranceIDs.removeAll(keepingCapacity: false)
        state = .preflight
        runID = UUID()

        let route = routeStatusProvider()
        let selectedMode = LiveTranslateOutputMode.resolved(hasHeadphones: route.hasHeadphones)
        let speechOutputDestination: SpeechOutputDestination = forceSpeakerTTS ? .speaker : selectedMode.outputDestination
        outputMode = selectedMode
        currentOutputDestination = speechOutputDestination
        applyRouteStatus(route, outputMode: selectedMode)
        if forceSpeakerTTS {
            currentOutputDestination = .speaker
        }
        if let issue = preflightChecker.check(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            outputMode: selectedMode,
            settings: settings.snapshot,
            routeStatus: route
        ) {
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_PREFLIGHT_BLOCK kind=\(issue.kind) message=\(issue.message)")
            auditSession?.recordEvent(
                type: "preflight_blocked",
                payload: [
                    "kind": String(describing: issue.kind),
                    "message": issue.message
                ]
            )
            auditSession?.finalize(completionState: "aborted")
            liveAuditSession = nil
            #endif
            blockRun(issue)
            return
        }

        let liveASRCapability = pipeline.liveASRCapability(source: sourceLanguage)
        let liveTTSCapability = pipeline.liveTTSCapability(target: targetLanguage)
        let liveASRReason = pipeline.liveASRDecisionReason(source: sourceLanguage)
        let liveTTSReason = pipeline.liveTTSDecisionReason(target: targetLanguage)
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_SESSION_CREATE mode=\(selectedMode.rawValue) output=\(speechOutputDestination.rawValue) headphones=\(route.hasHeadphones) forceSpeakerTTS=\(forceSpeakerTTS) asrTier=\(liveASRCapability?.tier.rawValue ?? "unknown") asrReason=\(liveASRReason?.rawValue ?? "unknown") ttsTier=\(liveTTSCapability?.tier.rawValue ?? "unknown") ttsReason=\(liveTTSReason?.rawValue ?? "unknown")")
        auditSession?.recordEvent(
            type: "configuration",
            payload: [
                "outputMode": selectedMode.rawValue,
                "speechOutputDestination": speechOutputDestination.rawValue,
                "asrTier": liveASRCapability?.tier.rawValue ?? "unknown",
                "asrReason": liveASRReason?.rawValue ?? "unknown",
                "ttsTier": liveTTSCapability?.tier.rawValue ?? "unknown",
                "ttsReason": liveTTSReason?.rawValue ?? "unknown",
                "translationBackend": settings.snapshot.backendPreference.rawValue,
                "deepFilterNetEnabled": settings.snapshot.liveDeepFilterNetEnabled
            ]
        )
        #endif
        isRunning = true
        isRecording = true
        let sessionSegmenter = segmenterFactory(settings.snapshot)
        let session = LiveTranslateSession(
            inputSource: inputSource,
            pipeline: pipeline,
            configuration: LiveTranslateSession.Configuration(
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage,
                outputMode: selectedMode,
                autoSpeakTranslations: settings.snapshot.autoSpeakTranslations,
                segmenter: sessionSegmenter,
                speechOutputDestination: speechOutputDestination,
                debugReplayTranscriptProvider: debugReplayTranscriptProvider,
                debugAllowsReplayAssistedTranslation: debugAllowsReplayAssistedTranslation,
                debugForceSpeakerTTS: forceSpeakerTTS,
                liveDeepFilterNetEnabled: settings.snapshot.liveDeepFilterNetEnabled,
                liveASRCapability: liveASRCapability,
                liveTTSCapability: liveTTSCapability,
                auditSession: auditSession
            ),
            eventHandler: { [weak self] event in
                self?.handleSessionEvent(event)
            }
        )
        liveSession = session
        session.start()
    }

    private func handleSessionEvent(_ event: LiveTranslateSessionEvent) {
        switch event {
        case .started:
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_SESSION_STARTED")
            #endif
            state = .listening
        case .listeningLevel(let level):
            updateDebugSnapshot(level: level)
            if level.isSpeech {
                activeDraftText = "Listening..."
                if !isProcessingSegment {
                    state = .drafting
                }
            } else if !isProcessingSegment && state != .translating && state != .speaking {
                state = .listening
                activeDraftText = nil
            }
        case .segmentQueued(_, let reason, let pendingCount):
            activeDraftText = nil
            debugSnapshot = LiveTranslateDebugSnapshot(
                latestLevel: debugSnapshot.latestLevel,
                pendingSegmentCount: pendingCount,
                lastSegmentEndReason: reason,
                provider: debugSnapshot.provider,
                processingDuration: debugSnapshot.processingDuration
            )
        case .asrStarted(let paragraphID):
            isProcessingSegment = true
            state = .translating
            _ = paragraphUtteranceID(for: paragraphID)
        case .asrPartial(let paragraphID, let sourceText):
            let utteranceID = paragraphUtteranceID(for: paragraphID)
            updateUtterance(id: utteranceID, sourceText: sourceText, phase: .draft)
        case .asrUpdated(let paragraphID, let sourceText, _):
            let utteranceID = paragraphUtteranceID(for: paragraphID)
            updateUtterance(id: utteranceID, sourceText: sourceText, phase: .translating)
        case .translationStarted:
            isProcessingSegment = true
            state = .translating
        case .translationUpdated(let paragraphID, let translatedText, _, let isFinal, let provider, let duration):
            let utteranceID = paragraphUtteranceID(for: paragraphID)
            updateUtterance(
                id: utteranceID,
                translatedText: translatedText,
                phase: .translated
            )
            updateDebugSnapshot(level: debugSnapshot.latestLevel, provider: provider, duration: duration)
            isProcessingSegment = false
            if !isFinal, state != .speaking, !debugSnapshot.latestLevel.isSpeech {
                state = .listening
            }
        case .paragraphFinalized(let paragraphID):
            if let utteranceID = paragraphUtteranceIDs[paragraphID] {
                updateUtterance(id: utteranceID, phase: .translated, endsParagraph: true)
            }
            isProcessingSegment = false
            if state != .speaking {
                state = .listening
            }
        case .speechStarted(let paragraphID):
            if let utteranceID = paragraphUtteranceIDs[paragraphID] {
                updateUtterance(id: utteranceID, phase: .speaking)
            }
            if currentOutputDestination != .headphonesPreferred {
                state = .speaking
                isRecording = false
            }
        case .speechFinished(let paragraphID):
            if let utteranceID = paragraphUtteranceIDs[paragraphID] {
                updateUtterance(id: utteranceID, phase: .complete)
            }
            isRecording = true
            isProcessingSegment = false
            if state == .speaking {
                state = .listening
            }
        case .recoverableNotice(let message, let paragraphID):
            if let paragraphID,
               let utteranceID = paragraphUtteranceIDs[paragraphID] {
                removeEmptyDraftUtterance(id: utteranceID)
                if !utterances.contains(where: { $0.id == utteranceID }) {
                    paragraphUtteranceIDs.removeValue(forKey: paragraphID)
                }
            }
            recoverableNotice = message.isEmpty ? nil : message
            isProcessingSegment = false
            if state != .speaking {
                state = .listening
            }
        case .blocked(let issue, let paragraphID):
            if let paragraphID {
                let utteranceID = paragraphUtteranceID(for: paragraphID)
                updateUtterance(id: utteranceID, phase: .failed(.blocking))
            }
            blockRun(issue)
        case .ended:
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_SESSION_ENDED")
            #endif
            if isRunning {
                isRunning = false
                state = .idle
            }
            #if DEBUG
            debugForceSpeakerTTS = false
            liveAuditSession = nil
            #endif
            isRecording = false
            isProcessingSegment = false
        }
    }

    private func paragraphUtteranceID(for paragraphID: UUID) -> UUID {
        if let id = paragraphUtteranceIDs[paragraphID] {
            return id
        }
        let id = appendUtterance(
            speaker: .partner,
            source: sourceLanguage,
            target: targetLanguage,
            sourceText: "",
            translatedText: nil,
            phase: .translating
        )
        paragraphUtteranceIDs[paragraphID] = id
        return id
    }

    public func stop() {
        isRunning = false
        state = .idle
        runID = UUID()
        prewarmTask?.cancel()
        prewarmTask = nil
        speakingFallbackTask?.cancel()
        speakingFallbackTask = nil
        liveSession?.stop()
        liveSession = nil
        #if DEBUG
        liveAuditSession = nil
        #endif
        recorder.stopRecording()
        isRecording = false
        pipeline.speechOutput.stop()
        AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
        segmenter.reset()
        audioEnhancer.reset()
        activeDraftText = nil
        pendingSegments.removeAll(keepingCapacity: false)
        paragraphUtteranceIDs.removeAll(keepingCapacity: false)
        debugSnapshot = .empty
        isProcessingSegment = false
        recoverableNotice = nil
        refreshRouteStatus()
    }

    public func clearHistory() {
        utterances.removeAll()
        paragraphUtteranceIDs.removeAll(keepingCapacity: true)
        activeDraftText = nil
        recoverableNotice = nil
    }

    public func refreshRouteStatus() {
        let route = routeStatusProvider()
        let selectedMode = LiveTranslateOutputMode.resolved(hasHeadphones: route.hasHeadphones)
        applyRouteStatus(route, outputMode: selectedMode)
    }

    private func beginListening(resetSegmenter: Bool) throws {
        speakingFallbackTask?.cancel()
        speakingFallbackTask = nil
        if resetSegmenter {
            segmenter = segmenterFactory(settings.snapshot)
            audioEnhancer.reset()
            updateDebugSnapshot(level: segmenter.latestLevel)
        }
        recorder.onAudioBufferAvailable = { [weak self] buffer in
            Task { @MainActor in
                self?.handleAudioBuffer(buffer)
            }
        }
        try recorder.startRecording()
        isRecording = true
        if !isProcessingSegment {
            state = .listening
        }
        let route = routeStatusProvider()
        let selectedMode = LiveTranslateOutputMode.resolved(hasHeadphones: route.hasHeadphones)
        currentOutputDestination = selectedMode.outputDestination
        applyRouteStatus(route, outputMode: selectedMode)
    }

    private func handleAudioBuffer(_ buffer: [Float]) {
        guard isRunning,
              state != .preflight,
              state != .recovering,
              state != .speaking || canCaptureWhileSpeaking else {
            return
        }
        let enhancedBuffer = audioEnhancer.process(buffer)
        let emittedSegment = segmenter.consume(enhancedBuffer)
        updateDebugSnapshot(level: segmenter.latestLevel)

        if let emittedSegment {
            activeDraftText = nil
            enqueue(emittedSegment)
            return
        }

        guard !isProcessingSegment else { return }
        if segmenter.latestLevel.isSpeech {
            state = .drafting
            activeDraftText = "Listening..."
        } else {
            state = .listening
            activeDraftText = nil
        }
    }

    private func enqueue(_ segment: LiveSpeechSegment) {
        pendingSegments.append(
            QueuedSegment(
                segment: segment,
                outputMode: outputMode,
                speaker: .partner,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage,
                token: runID
            )
        )
        updateDebugSnapshot(level: segmenter.latestLevel, endReason: segment.endReason)
        processNextSegmentIfNeeded()
    }

    private func processNextSegmentIfNeeded() {
        guard isRunning, !isProcessingSegment, !pendingSegments.isEmpty, state != .speaking else { return }
        let queued = pendingSegments.removeFirst()
        isProcessingSegment = true
        state = .translating
        updateDebugSnapshot(level: debugSnapshot.latestLevel)
        Task { [weak self] in
            await self?.processSegment(queued)
        }
    }

    private func processSegment(_ queued: QueuedSegment) async {
        let utteranceID = appendUtterance(
            speaker: queued.speaker,
            source: queued.sourceLanguage,
            target: queued.targetLanguage,
            sourceText: "",
            translatedText: nil,
            phase: .translating
        )
        let startedAt = Date()
        do {
            let (speech, translation) = try await pipeline.processSpeechSegment(
                queued.segment.audio,
                source: queued.sourceLanguage,
                target: queued.targetLanguage
            )
            guard isRunning, queued.token == runID else { return }
            let duration = Date().timeIntervalSince(startedAt)
            updateUtterance(
                id: utteranceID,
                sourceText: speech.text,
                translatedText: translation.translatedText,
                phase: .translated
            )
            historyStore.append(result: translation, mode: .liveTranslate)
            updateDebugSnapshot(
                level: debugSnapshot.latestLevel,
                endReason: queued.segment.endReason,
                provider: translation.provider,
                duration: duration
            )

            let latestRoute = routeStatusProvider()
            let playbackMode = LiveTranslateOutputMode.resolved(hasHeadphones: latestRoute.hasHeadphones)
            applyRouteStatus(latestRoute, outputMode: playbackMode)
            guard shouldSpeak(outputMode: playbackMode) else {
                finishCurrentSegmentAndContinue()
                return
            }

            let destination = playbackMode.outputDestination
            currentOutputDestination = destination
            let blocksCapture = shouldPauseCaptureForSpeechOutput(destination: destination)
            if blocksCapture {
                state = .speaking
                updateUtterance(id: utteranceID, phase: .speaking)
                pauseRecordingForSpeechOutput()
            } else {
                updateUtterance(id: utteranceID, phase: .speaking)
            }
            applyRouteStatus(
                AudioRouteManager.prepareForPlayback(destination: destination),
                outputMode: playbackMode
            )
            pipeline.speak(
                translation.translatedText,
                language: queued.targetLanguage,
                outputDestination: destination
            )
            if blocksCapture {
                scheduleSpeakingFallback(token: queued.token, utteranceID: utteranceID)
            } else {
                finishCurrentSegmentAndContinue()
            }
        } catch {
            guard queued.token == runID else { return }
            recoverFromSegmentFailure(error, utteranceID: utteranceID)
        }
    }

    private func shouldSpeak(outputMode: LiveTranslateOutputMode) -> Bool {
        settings.snapshot.autoSpeakTranslations && outputMode.speaksTranslation
    }

    private var canCaptureWhileSpeaking: Bool {
        isRecording && currentOutputDestination == .headphonesPreferred
    }

    private func shouldPauseCaptureForSpeechOutput(destination: SpeechOutputDestination) -> Bool {
        destination != .headphonesPreferred
    }

    private func appendUtterance(
        speaker: LiveSpeaker,
        source: AppLanguage,
        target: AppLanguage,
        sourceText: String,
        translatedText: String?,
        phase: LiveUtterancePhase
    ) -> UUID {
        let utterance = LiveUtterance(
            speaker: speaker,
            sourceLanguage: source,
            targetLanguage: target,
            sourceText: sourceText,
            translatedText: translatedText,
            phase: phase
        )
        utterances.append(utterance)
        return utterance.id
    }

    private func updateUtterance(
        id: UUID,
        sourceText: String? = nil,
        translatedText: String? = nil,
        phase: LiveUtterancePhase? = nil,
        endsParagraph: Bool? = nil
    ) {
        guard let index = utterances.firstIndex(where: { $0.id == id }) else { return }
        if let sourceText {
            utterances[index].sourceText = sourceText
            utterances[index].finalizedAt = Date()
        }
        if let translatedText {
            utterances[index].translatedText = translatedText
        }
        if let phase {
            utterances[index].phase = phase
        }
        if let endsParagraph {
            utterances[index].endsParagraph = endsParagraph
        }
    }

    private func removeUtterance(id: UUID) {
        utterances.removeAll { $0.id == id }
    }

    private func removeEmptyDraftUtterance(id: UUID) {
        guard let utterance = utterances.first(where: { $0.id == id }) else { return }
        let sourceText = utterance.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let translatedText = (utterance.translatedText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard sourceText.isEmpty, translatedText.isEmpty else { return }
        removeUtterance(id: id)
    }

    private func finishSpeakingAndResume() {
        guard isRunning else {
            state = .idle
            return
        }
        speakingFallbackTask?.cancel()
        speakingFallbackTask = nil
        if let index = utterances.lastIndex(where: { $0.phase == .speaking }) {
            utterances[index].phase = .complete
        }
        guard state == .speaking else { return }
        finishCurrentSegmentAndContinue()
    }

    private func finishCurrentSegmentAndContinue() {
        isProcessingSegment = false
        if !isRecording {
            do {
                try beginListening(resetSegmenter: true)
            } catch {
                blockRun(
                    LiveTranslatePreflightIssue(
                        kind: .microphonePermission,
                        message: error.localizedDescription,
                        actionTitle: "Open Settings"
                    )
                )
                return
            }
        }
        if pendingSegments.isEmpty {
            state = segmenter.latestLevel.isSpeech ? .drafting : .listening
        }
        processNextSegmentIfNeeded()
    }

    private func pauseRecordingForSpeechOutput() {
        guard isRecording else { return }
        recorder.stopRecording()
        isRecording = false
        segmenter.reset()
        audioEnhancer.reset()
        updateDebugSnapshot(level: .silent)
    }

    private func recoverFromSegmentFailure(_ error: Error, utteranceID: UUID) {
        let message = error.localizedDescription
        if shouldBlockAfterSegmentFailure(error) {
            updateUtterance(id: utteranceID, phase: .failed(.blocking))
            blockRun(
                LiveTranslatePreflightIssue(
                    kind: blockingKind(for: error),
                    message: message,
                    actionTitle: "Open Settings"
                )
            )
            return
        }

        removeUtterance(id: utteranceID)
        recoverableNotice = shouldHideRecoverableSpeechMiss(error) ? nil : message
        state = .recovering
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            await MainActor.run {
                guard let self, self.isRunning else { return }
                self.finishCurrentSegmentAndContinue()
            }
        }
    }

    private func shouldHideRecoverableSpeechMiss(_ error: Error) -> Bool {
        if case .noSpeechDetected = error as? VTranslatorError {
            return true
        }
        let message = error.localizedDescription
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return message == "retry"
            || message.contains("no speech")
            || message.contains("try speaking closer")
    }

    private func shouldBlockAfterSegmentFailure(_ error: Error) -> Bool {
        if isRecoverableSpeechBackendUnavailable(error) {
            return false
        }
        switch error as? VTranslatorError {
        case .modelMissing, .backendUnavailable, .unsupportedLanguagePair, .permissionRequired:
            return true
        case .emptyInput, .noSpeechDetected, .operationFailed, .none:
            return false
        }
    }

    private func isRecoverableSpeechBackendUnavailable(_ error: Error) -> Bool {
        let message = error.localizedDescription
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return message.contains("apple speech offline recognition is not available")
            || message.contains("apple speech is not available")
            || message.contains("no speech recognition backend is available")
    }

    private func blockingKind(for error: Error) -> LiveTranslatePreflightIssueKind {
        switch error as? VTranslatorError {
        case .modelMissing:
            return .missingTranslationModel
        case .unsupportedLanguagePair, .backendUnavailable:
            return .unsupportedLanguagePair
        case .permissionRequired:
            return .microphonePermission
        default:
            return .unsupportedLanguagePair
        }
    }

    private func blockRun(_ issue: LiveTranslatePreflightIssue) {
        recorder.stopRecording()
        isRecording = false
        pipeline.speechOutput.stop()
        segmenter.reset()
        audioEnhancer.reset()
        activeDraftText = nil
        speakingFallbackTask?.cancel()
        speakingFallbackTask = nil
        pendingSegments.removeAll(keepingCapacity: false)
        isProcessingSegment = false
        isRunning = false
        blockingIssue = issue
        state = .blocked
        updateDebugSnapshot(level: .silent)
        refreshRouteStatus()
    }

    private func scheduleSpeakingFallback(token: UUID, utteranceID: UUID) {
        speakingFallbackTask?.cancel()
        speakingFallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            await MainActor.run {
                guard let self,
                      self.isRunning,
                      self.runID == token,
                      self.state == .speaking,
                      !self.pipeline.speechOutput.isGenerating,
                      !self.pipeline.speechOutput.isSpeaking else { return }
                self.updateUtterance(id: utteranceID, phase: .complete)
                self.finishCurrentSegmentAndContinue()
            }
        }
    }

    private func applyRouteStatus(_ status: AudioRouteManager.RouteStatus, outputMode: LiveTranslateOutputMode) {
        hasHeadphones = status.hasHeadphones
        self.outputMode = outputMode
        currentOutputDestination = outputMode.outputDestination
        inputName = status.inputName
        outputName = status.outputName
        if let warning = status.warning {
            routeWarning = warning
        } else if outputMode == .captionFallback {
            routeWarning = "No headphones connected. Showing captions only."
        } else {
            routeWarning = nil
        }
    }

    private func updateDebugSnapshot(
        level: LiveSpeechLevel,
        endReason: LiveSpeechSegmentEndReason? = nil,
        provider: AIBackendProvider? = nil,
        duration: TimeInterval? = nil
    ) {
        debugSnapshot = LiveTranslateDebugSnapshot(
            latestLevel: level,
            pendingSegmentCount: pendingSegments.count,
            lastSegmentEndReason: endReason ?? debugSnapshot.lastSegmentEndReason,
            provider: provider ?? debugSnapshot.provider,
            processingDuration: duration ?? debugSnapshot.processingDuration
        )
    }

    nonisolated public static func makeSegmenter(settings: AppSettingsSnapshot) -> LiveSpeechSegmenter {
        return LiveSpeechSegmenter(
            sensitivity: settings.micSensitivity,
            silenceTimeoutSeconds: min(max(settings.speechTimeoutSeconds, 0.48), 0.72),
            preSpeechBufferSeconds: min(max(settings.preSpeechBufferSeconds, 0.18), 0.40),
            minimumSpeechSeconds: 0.40,
            firstMaxSegmentSeconds: 1.6,
            maxSegmentSeconds: 4.0,
            maxDurationOverlapSeconds: 1.0
        )
    }
}
