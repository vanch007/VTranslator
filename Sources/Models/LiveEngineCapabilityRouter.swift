import Foundation

public enum LiveEngineCapabilityRouter {
    public enum DecisionReason: String, Equatable {
        case explicitPreference
        case nativeStreamingPreferred
        case selectedModel
        case firstReadyCandidate
        case unsupportedFallback
        case systemFallback
    }

    public struct ASRCandidate: Equatable {
        public let model: AIModelInfo
        public let isReady: Bool

        public init(model: AIModelInfo, isReady: Bool) {
            self.model = model
            self.isReady = isReady
        }
    }

    public struct TTSCandidate: Equatable {
        public let model: AIModelInfo
        public let isReady: Bool

        public init(model: AIModelInfo, isReady: Bool) {
            self.model = model
            self.isReady = isReady
        }
    }

    public struct ASRDecision: Equatable {
        public let model: AIModelInfo?
        public let capability: EngineCapabilityMatrix.LiveASRCapability
        public let reason: DecisionReason

        public init(
            model: AIModelInfo?,
            capability: EngineCapabilityMatrix.LiveASRCapability,
            reason: DecisionReason
        ) {
            self.model = model
            self.capability = capability
            self.reason = reason
        }
    }

    public struct TTSDecision: Equatable {
        public let model: AIModelInfo?
        public let capability: EngineCapabilityMatrix.LiveTTSCapability
        public let reason: DecisionReason

        public init(
            model: AIModelInfo?,
            capability: EngineCapabilityMatrix.LiveTTSCapability,
            reason: DecisionReason
        ) {
            self.model = model
            self.capability = capability
            self.reason = reason
        }
    }

    public static func selectASR(
        languageCode: String,
        preference: ASRLanguagePreference?,
        selectedModel: AIModelInfo,
        candidates: [ASRCandidate],
        appleSpeechOfflineSupported: Bool = false
    ) -> ASRDecision {
        let supportedCandidates = deduplicatedASRCandidates(candidates).filter {
            EngineCapabilityMatrix.supportsMLXAudioASR(
                languageCode: languageCode,
                modelRepo: $0.model.repo
            )
        }

        if preference?.backend == .mlxAudio,
           let preferredRepo = preference?.modelRepo,
           let preferred = supportedCandidates.first(where: { $0.model.repo == preferredRepo }) {
            return ASRDecision(
                model: preferred.model,
                capability: EngineCapabilityMatrix.liveASRCapability(
                    modelRepo: preferred.model.repo,
                    languageCode: languageCode
                ),
                reason: .explicitPreference
            )
        }

        if let nativeReady = supportedCandidates.first(where: {
            $0.isReady
                && EngineCapabilityMatrix.liveASRCapability(
                    modelRepo: $0.model.repo,
                    languageCode: languageCode
                ).tier == .nativeStreaming
        }) {
            return ASRDecision(
                model: nativeReady.model,
                capability: EngineCapabilityMatrix.liveASRCapability(
                    modelRepo: nativeReady.model.repo,
                    languageCode: languageCode
                ),
                reason: .nativeStreamingPreferred
            )
        }

        if let selectedCandidate = supportedCandidates.first(where: { $0.model.repo == selectedModel.repo }),
           selectedCandidate.isReady {
            return ASRDecision(
                model: selectedModel,
                capability: EngineCapabilityMatrix.liveASRCapability(
                    modelRepo: selectedModel.repo,
                    languageCode: languageCode
                ),
                reason: .selectedModel
            )
        }

        if let firstReady = supportedCandidates.first(where: {
            $0.isReady
        }) {
            return ASRDecision(
                model: firstReady.model,
                capability: EngineCapabilityMatrix.liveASRCapability(
                    modelRepo: firstReady.model.repo,
                    languageCode: languageCode
                ),
                reason: .firstReadyCandidate
            )
        }

        if appleSpeechOfflineSupported {
            return ASRDecision(
                model: nil,
                capability: EngineCapabilityMatrix.appleSpeechLiveASRCapability(isSupported: true),
                reason: .systemFallback
            )
        }

        if EngineCapabilityMatrix.supportsMLXAudioASR(
            languageCode: languageCode,
            modelRepo: selectedModel.repo
        ) {
            return ASRDecision(
                model: selectedModel,
                capability: EngineCapabilityMatrix.liveASRCapability(
                    modelRepo: selectedModel.repo,
                    languageCode: languageCode
                ),
                reason: .selectedModel
            )
        }

        if let firstReady = supportedCandidates.first {
            return ASRDecision(
                model: firstReady.model,
                capability: EngineCapabilityMatrix.liveASRCapability(
                    modelRepo: firstReady.model.repo,
                    languageCode: languageCode
                ),
                reason: .firstReadyCandidate
            )
        }

        return ASRDecision(
            model: nil,
            capability: EngineCapabilityMatrix.appleSpeechLiveASRCapability(isSupported: false),
            reason: .unsupportedFallback
        )
    }

    public static func selectTTS(
        languageCode: String,
        preference: TTSLanguagePreference?,
        selectedModel: AIModelInfo,
        candidates: [TTSCandidate]
    ) -> TTSDecision {
        let supportedCandidates = deduplicatedTTSCandidates(candidates).filter {
            EngineCapabilityMatrix.liveTTSCapability(
                modelRepo: $0.model.repo,
                languageCode: languageCode
            ).tier != .unsupported
        }

        if let preferredRepo = preference?.modelRepo,
           let preferred = supportedCandidates.first(where: { $0.model.repo == preferredRepo }) {
            return TTSDecision(
                model: preferred.model,
                capability: EngineCapabilityMatrix.liveTTSCapability(
                    modelRepo: preferred.model.repo,
                    languageCode: languageCode
                ),
                reason: .explicitPreference
            )
        }

        if let nativeReady = supportedCandidates.first(where: {
            $0.isReady
                && EngineCapabilityMatrix.liveTTSCapability(
                    modelRepo: $0.model.repo,
                    languageCode: languageCode
                ).tier == .nativeStreaming
        }) {
            return TTSDecision(
                model: nativeReady.model,
                capability: EngineCapabilityMatrix.liveTTSCapability(
                    modelRepo: nativeReady.model.repo,
                    languageCode: languageCode
                ),
                reason: .nativeStreamingPreferred
            )
        }

        if EngineCapabilityMatrix.liveTTSCapability(
            modelRepo: selectedModel.repo,
            languageCode: languageCode
        ).tier != .unsupported {
            return TTSDecision(
                model: selectedModel,
                capability: EngineCapabilityMatrix.liveTTSCapability(
                    modelRepo: selectedModel.repo,
                    languageCode: languageCode
                ),
                reason: .selectedModel
            )
        }

        if let firstReady = supportedCandidates.first(where: { $0.isReady }) ?? supportedCandidates.first {
            return TTSDecision(
                model: firstReady.model,
                capability: EngineCapabilityMatrix.liveTTSCapability(
                    modelRepo: firstReady.model.repo,
                    languageCode: languageCode
                ),
                reason: .firstReadyCandidate
            )
        }

        return TTSDecision(
            model: nil,
            capability: EngineCapabilityMatrix.appleSystemTTSLiveCapability(),
            reason: .systemFallback
        )
    }

    private static func deduplicatedASRCandidates(_ candidates: [ASRCandidate]) -> [ASRCandidate] {
        var seen = Set<String>()
        return candidates.filter { candidate in
            guard !seen.contains(candidate.model.repo) else { return false }
            seen.insert(candidate.model.repo)
            return true
        }
    }

    private static func deduplicatedTTSCandidates(_ candidates: [TTSCandidate]) -> [TTSCandidate] {
        var seen = Set<String>()
        return candidates.filter { candidate in
            guard !seen.contains(candidate.model.repo) else { return false }
            seen.insert(candidate.model.repo)
            return true
        }
    }
}
