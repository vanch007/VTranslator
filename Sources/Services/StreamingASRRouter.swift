import Foundation

@MainActor
public final class StreamingASRRouter {
    public typealias StreamExecutor = @MainActor (
        _ audio: [Float],
        _ source: AppLanguage,
        _ decision: LiveEngineCapabilityRouter.ASRDecision
    ) -> AsyncThrowingStream<LiveASRStreamEvent, Error>

    private let nativeStreamingExecutor: StreamExecutor?
    private let chunkAdapterExecutor: StreamExecutor
    private let utteranceOnlyExecutor: StreamExecutor

    public init(
        nativeStreamingExecutor: StreamExecutor? = nil,
        chunkAdapterExecutor: @escaping StreamExecutor,
        utteranceOnlyExecutor: StreamExecutor? = nil
    ) {
        self.nativeStreamingExecutor = nativeStreamingExecutor
        self.chunkAdapterExecutor = chunkAdapterExecutor
        self.utteranceOnlyExecutor = utteranceOnlyExecutor ?? chunkAdapterExecutor
    }

    public func stream(
        audio: [Float],
        source: AppLanguage,
        decision: LiveEngineCapabilityRouter.ASRDecision
    ) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        switch decision.capability.tier {
        case .nativeStreaming:
            if let nativeStreamingExecutor {
                logRoute(decision: decision, source: source, mode: "nativeStreaming")
                return nativeStreamingExecutor(audio, source, decision)
            }
            logRoute(decision: decision, source: source, mode: "nativeStreamingMissingFallback")
            return chunkAdapterExecutor(audio, source, decision)
        case .chunkAdapter:
            logRoute(decision: decision, source: source, mode: "chunkAdapter")
            return chunkAdapterExecutor(audio, source, decision)
        case .utteranceOnly:
            logRoute(decision: decision, source: source, mode: "utteranceOnly")
            return utteranceOnlyExecutor(audio, source, decision)
        case .clauseAdapter, .unsupported:
            logRoute(decision: decision, source: source, mode: "unsupportedFallback")
            return utteranceOnlyExecutor(audio, source, decision)
        }
    }

    public static func finalOnlyAdapter(
        _ transcribe: @escaping @MainActor (
            _ audio: [Float],
            _ source: AppLanguage,
            _ decision: LiveEngineCapabilityRouter.ASRDecision
        ) async throws -> SpeechRecognitionResult
    ) -> StreamExecutor {
        { audio, source, decision in
            AsyncThrowingStream { continuation in
                Task { @MainActor in
                    do {
                        let speech = try await transcribe(audio, source, decision)
                        continuation.yield(.final(speech))
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
        }
    }

    private func logRoute(
        decision: LiveEngineCapabilityRouter.ASRDecision,
        source: AppLanguage,
        mode: String
    ) {
        #if DEBUG
        LiveDiagnostics.log(
            "LIVE_STREAMING_ASR_ROUTER_EXEC source=\(source.code) mode=\(mode) tier=\(decision.capability.tier.rawValue) reason=\(decision.reason.rawValue) model=\(decision.model?.repo ?? "none")"
        )
        #endif
    }
}
