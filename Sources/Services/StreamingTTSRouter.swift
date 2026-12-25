import Foundation

@MainActor
public final class StreamingTTSRouter {
    public typealias SpeechExecutor = @MainActor (
        _ text: String,
        _ language: AppLanguage,
        _ outputDestination: SpeechOutputDestination,
        _ decision: LiveEngineCapabilityRouter.TTSDecision
    ) -> Void

    private let nativeStreamingExecutor: SpeechExecutor
    private let clauseAdapterExecutor: SpeechExecutor
    private let utteranceOnlyExecutor: SpeechExecutor

    public init(
        nativeStreamingExecutor: @escaping SpeechExecutor,
        clauseAdapterExecutor: SpeechExecutor? = nil,
        utteranceOnlyExecutor: SpeechExecutor? = nil
    ) {
        self.nativeStreamingExecutor = nativeStreamingExecutor
        self.clauseAdapterExecutor = clauseAdapterExecutor ?? nativeStreamingExecutor
        self.utteranceOnlyExecutor = utteranceOnlyExecutor ?? nativeStreamingExecutor
    }

    public func speak(
        text: String,
        language: AppLanguage,
        outputDestination: SpeechOutputDestination,
        decision: LiveEngineCapabilityRouter.TTSDecision
    ) {
        switch decision.capability.tier {
        case .nativeStreaming:
            logRoute(decision: decision, language: language, mode: "nativeStreaming")
            nativeStreamingExecutor(text, language, outputDestination, decision)
        case .clauseAdapter:
            logRoute(decision: decision, language: language, mode: "clauseAdapter")
            clauseAdapterExecutor(text, language, outputDestination, decision)
        case .utteranceOnly:
            logRoute(decision: decision, language: language, mode: "utteranceOnly")
            utteranceOnlyExecutor(text, language, outputDestination, decision)
        case .chunkAdapter, .unsupported:
            logRoute(decision: decision, language: language, mode: "unsupportedFallback")
            utteranceOnlyExecutor(text, language, outputDestination, decision)
        }
    }

    private func logRoute(
        decision: LiveEngineCapabilityRouter.TTSDecision,
        language: AppLanguage,
        mode: String
    ) {
        #if DEBUG
        LiveDiagnostics.log(
            "LIVE_STREAMING_TTS_ROUTER_EXEC target=\(language.code) mode=\(mode) tier=\(decision.capability.tier.rawValue) reason=\(decision.reason.rawValue) model=\(decision.model?.repo ?? "none") firstChunk=\(decision.capability.reportsFirstAudioChunk)"
        )
        #endif
    }
}
