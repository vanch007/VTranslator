import Foundation

#if os(iOS)
import UIKit
#endif

public enum VoiceReplyState: Equatable {
    case ready
    case listening
    case recognizing
    case translating
    case copied
    case failed(String)

    public var isProcessing: Bool {
        switch self {
        case .recognizing, .translating:
            return true
        case .ready, .listening, .copied, .failed:
            return false
        }
    }

    public var isRecording: Bool {
        self == .listening
    }
}

public struct VoiceReplyResult: Equatable, Identifiable {
    public let id: UUID
    public let sourceText: String
    public let translatedText: String
    public let sourceLanguageCode: String
    public let targetLanguageCode: String
    public let speechProvider: AIBackendProvider?
    public let translationProvider: AIBackendProvider?
    public let createdAt: Date
    public var didCopy: Bool

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        sourceLanguageCode: String,
        targetLanguageCode: String,
        speechProvider: AIBackendProvider?,
        translationProvider: AIBackendProvider?,
        createdAt: Date = Date(),
        didCopy: Bool
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.speechProvider = speechProvider
        self.translationProvider = translationProvider
        self.createdAt = createdAt
        self.didCopy = didCopy
    }
}

@MainActor
enum VoiceReplySessionCache {
    static var lastResult: VoiceReplyResult?

    static func resetForTesting() {
        lastResult = nil
    }
}

private struct VoiceReplyLanguageDirection: Equatable {
    let source: AppLanguage
    let target: AppLanguage

    static func == (lhs: VoiceReplyLanguageDirection, rhs: VoiceReplyLanguageDirection) -> Bool {
        lhs.source.code == rhs.source.code && lhs.target.code == rhs.target.code
    }
}

@MainActor
public final class VoiceReplyController: ObservableObject {
    typealias StageHandler = (TranslationPipelineStageEvent) -> Void
    typealias FinishRecordingAndTranslate = (
        AppLanguage,
        AppLanguage,
        @escaping StageHandler
    ) async throws -> (SpeechRecognitionResult, TranslationResult)
    typealias TranslateEditedText = (String, AppLanguage, AppLanguage) async throws -> TranslationResult

    @Published public private(set) var state: VoiceReplyState = .ready
    @Published public private(set) var result: VoiceReplyResult?
    @Published public private(set) var errorMessage: String?
    @Published public var editableSourceText: String = ""
    @Published private var languageOverride: VoiceReplyLanguageDirection?

    private let sourceLanguageProvider: () -> AppLanguage
    private let targetLanguageProvider: () -> AppLanguage
    private let startRecordingAction: () throws -> Void
    private let prepareRecordingAction: () throws -> Void
    private let stopRecordingPreparationAction: () -> Void
    private let finishRecordingAndTranslateAction: FinishRecordingAndTranslate
    private let cancelRecordingAction: () -> Void
    private let translateEditedTextAction: TranslateEditedText
    private let speakTextAction: (String, AppLanguage) -> Void
    private let copyTextAction: (String) -> Bool
    private let appendHistoryAction: (TranslationHistoryRecord) -> Void
    private var processingTask: Task<Void, Never>?

    public var sourceLanguage: AppLanguage {
        languageOverride?.source ?? sourceLanguageProvider()
    }

    public var targetLanguage: AppLanguage {
        languageOverride?.target ?? targetLanguageProvider()
    }

    public var languageDirectionText: String {
        "\(sourceLanguage.name) -> \(targetLanguage.name)"
    }

    public convenience init(
        modelManager: ModelManager,
        settings: AppSettings
    ) {
        self.init(
            modelManager: modelManager,
            settings: settings,
            historyStore: TranslationHistoryStore.shared
        )
    }

    public convenience init(
        modelManager: ModelManager,
        settings: AppSettings,
        historyStore: TranslationHistoryStore
    ) {
        let pipeline = TranslationPipeline(
            modelManager: modelManager,
            settings: settings,
            modelPolicy: .skipMissingLocalModels
        )
        self.init(
            sourceLanguageProvider: { settings.primaryLanguage },
            targetLanguageProvider: { settings.partnerLanguage },
            startRecording: {
                try pipeline.startRecording()
            },
            prepareRecording: {
                try pipeline.prepareForHoldToTalk()
            },
            stopRecordingPreparation: {
                pipeline.stopHoldToTalkPreparation()
            },
            finishRecordingAndTranslate: { source, target, onStage in
                try await pipeline.stopRecordingAndTranslate(
                    source: source,
                    target: target,
                    preserveAudioSession: true,
                    detectLanguage: false,
                    rejectSourceCopies: true,
                    onStage: onStage
                )
            },
            cancelRecording: {
                pipeline.cancelRecording(preservePreparation: true)
            },
            translateEditedText: { text, source, target in
                try await pipeline.translateText(text, source: source, target: target, rejectSourceCopies: true)
            },
            speakText: { text, language in
                pipeline.speak(text, language: language, outputDestination: .speaker)
            },
            copyText: Self.copyToPasteboard,
            appendHistory: { record in
                historyStore.append(record)
            },
            initialResult: VoiceReplySessionCache.lastResult
        )
    }

    init(
        sourceLanguageProvider: @escaping () -> AppLanguage,
        targetLanguageProvider: @escaping () -> AppLanguage,
        startRecording: @escaping () throws -> Void,
        prepareRecording: @escaping () throws -> Void = {},
        stopRecordingPreparation: @escaping () -> Void = {},
        finishRecordingAndTranslate: @escaping FinishRecordingAndTranslate,
        cancelRecording: @escaping () -> Void,
        translateEditedText: @escaping TranslateEditedText,
        speakText: @escaping (String, AppLanguage) -> Void,
        copyText: @escaping (String) -> Bool,
        appendHistory: @escaping (TranslationHistoryRecord) -> Void,
        initialResult: VoiceReplyResult? = nil
    ) {
        self.sourceLanguageProvider = sourceLanguageProvider
        self.targetLanguageProvider = targetLanguageProvider
        self.startRecordingAction = startRecording
        self.prepareRecordingAction = prepareRecording
        self.stopRecordingPreparationAction = stopRecordingPreparation
        self.finishRecordingAndTranslateAction = finishRecordingAndTranslate
        self.cancelRecordingAction = cancelRecording
        self.translateEditedTextAction = translateEditedText
        self.speakTextAction = speakText
        self.copyTextAction = copyText
        self.appendHistoryAction = appendHistory
        self.result = initialResult
        self.editableSourceText = initialResult?.sourceText ?? ""
    }

    deinit {
        processingTask?.cancel()
    }

    public func prepareForHoldToTalk() {
        guard !state.isRecording, !state.isProcessing else { return }
        do {
            try prepareRecordingAction()
        } catch {
            fail(error.localizedDescription)
        }
    }

    public func stopHoldToTalkPreparation() {
        stopRecordingPreparationAction()
        if state.isRecording { state = .ready }
    }

    public func setLanguageDirection(source: AppLanguage, target: AppLanguage) {
        guard !state.isRecording, !state.isProcessing else { return }
        let next = VoiceReplyLanguageDirection(source: source, target: target)
        guard languageOverride != next else { return }
        languageOverride = next
        if result?.sourceLanguageCode != source.code || result?.targetLanguageCode != target.code {
            result = nil
            editableSourceText = ""
            errorMessage = nil
            state = .ready
        }
    }

    public func startHoldRecording() {
        guard !state.isRecording, !state.isProcessing else { return }
        processingTask?.cancel()
        errorMessage = nil
        do {
            try startRecordingAction()
            state = .listening
        } catch {
            fail(error.localizedDescription)
        }
    }

    public func finishHoldRecording() {
        guard state.isRecording else { return }
        state = .recognizing
        let source = sourceLanguage
        let target = targetLanguage

        processingTask?.cancel()
        processingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (speech, translation) = try await finishRecordingAndTranslateAction(
                    source,
                    target,
                    { [weak self] event in
                        self?.handleStage(event)
                    }
                )
                guard !Task.isCancelled else { return }
                complete(
                    sourceText: speech.text,
                    translatedText: translation.translatedText,
                    sourceLanguage: source,
                    targetLanguage: target,
                    speechProvider: speech.provider,
                    translationProvider: translation.provider
                )
            } catch {
                guard !Task.isCancelled else { return }
                fail(error.localizedDescription)
            }
        }
    }

    public func cancelRecording() {
        processingTask?.cancel()
        processingTask = nil
        cancelRecordingAction()
        errorMessage = nil
        state = .ready
    }

    public func retryWithEditedSourceText(_ text: String? = nil) {
        let rawText = text ?? editableSourceText
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            fail(VTranslatorError.emptyInput.localizedDescription)
            return
        }
        guard !state.isProcessing else { return }

        let source = sourceLanguage
        let target = targetLanguage
        errorMessage = nil
        state = .translating

        processingTask?.cancel()
        processingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let translation = try await translateEditedTextAction(trimmed, source, target)
                guard !Task.isCancelled else { return }
                complete(
                    sourceText: trimmed,
                    translatedText: translation.translatedText,
                    sourceLanguage: source,
                    targetLanguage: target,
                    speechProvider: nil,
                    translationProvider: translation.provider
                )
            } catch {
                guard !Task.isCancelled else { return }
                fail(error.localizedDescription)
            }
        }
    }

    public func copyTranslation() {
        guard var current = result else { return }
        guard copyTextAction(current.translatedText) else {
            result = current
            fail("Translation is ready, but it could not be copied.")
            return
        }
        current.didCopy = true
        result = current
        VoiceReplySessionCache.lastResult = current
        errorMessage = nil
        state = .copied
    }

    public func speakTranslation() {
        guard let result else { return }
        speakTextAction(result.translatedText, targetLanguage)
    }

    private func handleStage(_ event: TranslationPipelineStageEvent) {
        switch event {
        case .asrStarted:
            state = .recognizing
        case .translationStarted:
            state = .translating
        case .asrFinished, .translationFinished:
            break
        }
    }

    private func complete(
        sourceText: String,
        translatedText: String,
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage,
        speechProvider: AIBackendProvider?,
        translationProvider: AIBackendProvider?
    ) {
        let trimmedTranslation = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTranslation.isEmpty else {
            fail(VTranslatorError.emptyInput.localizedDescription)
            return
        }

        let trimmedSource = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Self.looksLikeSourceCopy(
            sourceText: trimmedSource,
            translatedText: trimmedTranslation,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        ) else {
            editableSourceText = trimmedSource
            fail(Self.sourceCopyErrorMessage)
            return
        }

        let didCopy = copyTextAction(trimmedTranslation)
        let nextResult = VoiceReplyResult(
            sourceText: trimmedSource,
            translatedText: trimmedTranslation,
            sourceLanguageCode: sourceLanguage.code,
            targetLanguageCode: targetLanguage.code,
            speechProvider: speechProvider,
            translationProvider: translationProvider,
            didCopy: didCopy
        )
        result = nextResult
        editableSourceText = nextResult.sourceText
        VoiceReplySessionCache.lastResult = nextResult

        guard didCopy else {
            fail("Translation is ready, but it could not be copied.")
            return
        }

        appendHistoryAction(
            TranslationHistoryRecord(
                mode: .voiceReply,
                sourceText: nextResult.sourceText,
                translatedText: nextResult.translatedText,
                sourceLanguageCode: nextResult.sourceLanguageCode,
                targetLanguageCode: nextResult.targetLanguageCode,
                provider: translationProvider,
                timestamp: nextResult.createdAt
            )
        )
        errorMessage = nil
        state = .copied
    }

    private func fail(_ message: String) {
        errorMessage = message
        state = .failed(message)
    }

    private static let sourceCopyErrorMessage = "Translation output matched the recognized text. Edit the recognition text and retry."

    private static func looksLikeSourceCopy(
        sourceText: String,
        translatedText: String,
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) -> Bool {
        guard sourceLanguage.code != targetLanguage.code else { return false }
        let source = normalizedForTranslationIdentity(sourceText)
        let translated = normalizedForTranslationIdentity(translatedText)
        guard !source.isEmpty, !translated.isEmpty else { return false }
        if source == translated { return true }
        if sourceLanguage.code == "zh",
           targetLanguage.code != "zh",
           containsHan(translatedText) {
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

    private static func containsHan(_ text: String) -> Bool {
        text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
    }

    private static func copyToPasteboard(_ text: String) -> Bool {
        #if os(iOS)
        UIPasteboard.general.string = text
        return true
        #else
        _ = text
        return false
        #endif
    }
}
