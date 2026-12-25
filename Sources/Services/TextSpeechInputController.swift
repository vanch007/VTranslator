import Foundation

@MainActor
public enum TextSpeechInputState: Equatable {
    case ready
    case listening
    case recognizing
    case failed(String)

    public var isRecording: Bool {
        self == .listening
    }

    public var isProcessing: Bool {
        self == .recognizing
    }
}

@MainActor
public final class TextSpeechInputController: ObservableObject {
    @Published public private(set) var state: TextSpeechInputState = .ready

    private let pipeline: TranslationPipeline
    private var processingTask: Task<Void, Never>?

    public init(modelManager: ModelManager, settings: AppSettings) {
        self.pipeline = TranslationPipeline(
            modelManager: modelManager,
            settings: settings,
            modelPolicy: .skipMissingLocalModels
        )
    }

    deinit {
        processingTask?.cancel()
    }

    public func prepareForHoldToTalk() {
        do {
            try pipeline.prepareForHoldToTalk()
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    public func stopHoldToTalkPreparation() {
        processingTask?.cancel()
        pipeline.stopHoldToTalkPreparation()
        if state.isRecording { state = .ready }
    }

    public func startRecording() {
        guard !state.isRecording, !state.isProcessing else { return }
        processingTask?.cancel()
        do {
            try pipeline.startRecording()
            state = .listening
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    public func finishRecording(
        sourceLanguage: AppLanguage,
        onRecognized: @escaping (String, AIBackendProvider?) -> Void
    ) {
        guard state.isRecording else { return }
        state = .recognizing
        processingTask?.cancel()
        processingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await pipeline.stopRecordingAndTranscribe(
                    source: sourceLanguage,
                    preserveAudioSession: true
                )
                guard !Task.isCancelled else { return }
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty {
                    state = .failed(VTranslatorError.noSpeechDetected.localizedDescription)
                } else {
                    state = .ready
                    onRecognized(text, result.provider)
                }
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error.localizedDescription)
            }
        }
    }

    public func cancelRecording() {
        processingTask?.cancel()
        pipeline.cancelRecording(preservePreparation: true)
        state = .ready
    }
}
