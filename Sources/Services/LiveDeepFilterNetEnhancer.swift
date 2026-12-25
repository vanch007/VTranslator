import Foundation
import MLXAudioSTS

public final class LiveDeepFilterNetEnhancer: LiveAudioPreprocessing {
    public let diagnosticName = "DeepFilterNet3"
    public static let enabledDefaultsKey = "VTranslator.LiveTranslate.DeepFilterNetEnabled"
    public static let enabledEnvironmentKey = "LIVE_TRANSLATE_ENABLE_DFN"

    public enum AdaptiveState: String, Equatable {
        case balanced
        case conservative
        case bypass
    }

    struct OutputDecision {
        let audio: [Float]
        let reason: String
        let oversuppressed: Bool
    }

    private let streamer: DeepFilterNetStreamer
    private let modelSampleRate: Int
    private let inputSampleRate: Int
    private let postEnhancementTargetRMS: Float
    private let postEnhancementMaxGain: Float
    private var previousInputSample: Float?
    private var downsampleRemainder: [Float] = []
    private var enhancedOutputQueue: [Float] = []
    private var hasLoggedFirstOutput = false
    private var emptyOutputCount = 0
    private var adaptiveState: AdaptiveState = .balanced
    private var consecutiveBudgetPressureCount = 0
    private var oversuppressionCount = 0
    private var processedWindowCount = 0
    private var bypassCooldownRemaining = 0
    private let bypassCooldownWindows = 16
    private let persistentBypassWindows = 240
    private let latencyBypassWindows = 40
    private let cleanSpeechBypassWindows = 24

    public init(
        model: DeepFilterNetModel,
        inputSampleRate: Int = 16_000,
        postEnhancementTargetRMS: Float = 0.040,
        postEnhancementMaxGain: Float = 2.2
    ) {
        self.streamer = model.createStreamer(
            config: DeepFilterNetStreamingConfig(
                padEndFrames: 0,
                compensateDelay: true,
                enableStageSkipping: true,
                materializeEveryHops: 128
            )
        )
        self.modelSampleRate = model.sampleRate
        self.inputSampleRate = max(1, inputSampleRate)
        self.postEnhancementTargetRMS = max(0.01, postEnhancementTargetRMS)
        self.postEnhancementMaxGain = max(1, postEnhancementMaxGain)
        logState(reason: "created")
    }

    public static func makeIfAvailable(inputSampleRate: Int = 16_000, isEnabled: Bool = false) -> LiveDeepFilterNetEnhancer? {
        guard isRuntimeEnabled(isEnabled: isEnabled) else {
            #if DEBUG
            LiveDiagnostics.log("LIVE_DFN_DISABLED reason=runtimeFlag")
            #endif
            return nil
        }
        guard let directory = localModelDirectory() else {
            #if DEBUG
            LiveDiagnostics.log("LIVE_DFN_UNAVAILABLE reason=missingLocalModel")
            #endif
            return nil
        }

        #if DEBUG
        LiveDiagnostics.log("LIVE_DFN_LOAD_START path=\(directory.path)")
        let startedAt = Date()
        #endif
        do {
            let model = try DeepFilterNetModel.fromLocal(directory, subfolder: DeepFilterNetModel.defaultSubfolder)
            guard model.supportsStreaming else {
                #if DEBUG
                LiveDiagnostics.log("LIVE_DFN_UNAVAILABLE reason=streamingUnsupported version=\(model.modelVersion)")
                #endif
                return nil
            }
            let enhancer = LiveDeepFilterNetEnhancer(model: model, inputSampleRate: inputSampleRate)
            #if DEBUG
            LiveDiagnostics.log("LIVE_DFN_LOAD_DONE version=\(model.modelVersion) sampleRate=\(model.sampleRate) elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
            #endif
            return enhancer
        } catch {
            #if DEBUG
            LiveDiagnostics.log("LIVE_DFN_UNAVAILABLE reason=loadFailed error=\(error.localizedDescription)")
            #endif
            return nil
        }
    }

    public func process(_ buffer: [Float]) -> [Float] {
        guard !buffer.isEmpty else { return buffer }
        if adaptiveState == .bypass, bypassCooldownRemaining > 0 {
            bypassCooldownRemaining -= 1
            #if DEBUG
            if bypassCooldownRemaining == 0 || bypassCooldownRemaining.isMultiple(of: 8) {
                LiveDiagnostics.log("LIVE_DFN_BYPASS reason=adaptiveCooldown input=\(buffer.count) remaining=\(bypassCooldownRemaining)")
            }
            #endif
            return buffer
        }
        if adaptiveState == .bypass {
            consecutiveBudgetPressureCount = 0
            oversuppressionCount = max(0, oversuppressionCount - 1)
            transition(to: .conservative, reason: "cooldownProbe")
        }
        if processedWindowCount < 8, LiveAudioEnhancer.rms(buffer) >= 0.02 {
            transition(to: .bypass, reason: "cleanSpeechLevel")
            #if DEBUG
            LiveDiagnostics.log("LIVE_DFN_BYPASS reason=cleanSpeechLevel input=\(buffer.count)")
            #endif
            return buffer
        }
        let startedAt = Date()
        let budgetSeconds = Double(buffer.count) / Double(inputSampleRate)
        var modelInputCount = 0
        var modelOutputCount = 0
        var selectedReason = "unknown"
        var selectedOversuppressed = false
        do {
            let modelInput = resampleToModelRate(buffer)
            modelInputCount = modelInput.count
            let modelOutput = try streamer.processChunk(modelInput)
            modelOutputCount = modelOutput.count
            if !modelOutput.isEmpty {
                emptyOutputCount = 0
                let downsampledOutput = resampleFromModelRate(modelOutput)
                if !downsampledOutput.isEmpty {
                    enhancedOutputQueue.append(contentsOf: downsampledOutput)
                }
            } else {
                emptyOutputCount += 1
                #if DEBUG
                if emptyOutputCount == 1 || emptyOutputCount.isMultiple(of: 25) {
                    LiveDiagnostics.log("LIVE_DFN_BYPASS reason=emptyOutput count=\(emptyOutputCount) input=\(buffer.count) modelInput=\(modelInput.count)")
                }
                #endif
            }

            var candidate = takeEnhancedOutput(matching: buffer)
            guard !candidate.isEmpty else {
                #if DEBUG
                LiveDiagnostics.log("LIVE_DFN_BYPASS reason=noQueuedOutput input=\(buffer.count) modelOutput=\(modelOutput.count)")
                #endif
                logMetrics(
                    raw: buffer,
                    enhanced: buffer,
                    elapsed: Date().timeIntervalSince(startedAt),
                    budget: budgetSeconds,
                    modelInputCount: modelInputCount,
                    modelOutputCount: modelOutputCount,
                    reason: "noQueuedOutput",
                    oversuppressed: false
                )
                return buffer
            }
            candidate = applyPostEnhancementGain(candidate)
            let decision = Self.decideOutput(raw: buffer, enhanced: candidate, state: adaptiveState)
            selectedReason = decision.reason
            selectedOversuppressed = decision.oversuppressed
            let output = decision.audio
            let elapsed = Date().timeIntervalSince(startedAt)
            updateAdaptiveState(
                elapsed: elapsed,
                budget: budgetSeconds,
                oversuppressed: selectedOversuppressed,
                reason: selectedReason
            )
            logMetrics(
                raw: buffer,
                enhanced: candidate,
                elapsed: elapsed,
                budget: budgetSeconds,
                modelInputCount: modelInputCount,
                modelOutputCount: modelOutputCount,
                reason: selectedReason,
                oversuppressed: selectedOversuppressed
            )
            #if DEBUG
            if !hasLoggedFirstOutput {
                hasLoggedFirstOutput = true
                LiveDiagnostics.log("LIVE_DFN_FIRST_OUTPUT input=\(buffer.count) modelInput=\(modelInput.count) modelOutput=\(modelOutput.count) output=\(output.count) queued=\(enhancedOutputQueue.count)")
            }
            #endif
            return output
        } catch {
            #if DEBUG
            LiveDiagnostics.log("LIVE_DFN_PROCESS_ERROR error=\(error.localizedDescription)")
            #endif
            transition(to: .bypass, reason: "processError")
            logMetrics(
                raw: buffer,
                enhanced: buffer,
                elapsed: Date().timeIntervalSince(startedAt),
                budget: budgetSeconds,
                modelInputCount: modelInputCount,
                modelOutputCount: modelOutputCount,
                reason: "processError",
                oversuppressed: false
            )
            return buffer
        }
    }

    public func reset() {
        streamer.reset()
        previousInputSample = nil
        downsampleRemainder.removeAll(keepingCapacity: true)
        enhancedOutputQueue.removeAll(keepingCapacity: true)
        hasLoggedFirstOutput = false
        emptyOutputCount = 0
        adaptiveState = .balanced
        consecutiveBudgetPressureCount = 0
        oversuppressionCount = 0
        processedWindowCount = 0
        bypassCooldownRemaining = 0
        logState(reason: "reset")
    }

    private func takeEnhancedOutput(matching input: [Float]) -> [Float] {
        guard !input.isEmpty, !enhancedOutputQueue.isEmpty else { return [] }
        let enhancedCount = min(input.count, enhancedOutputQueue.count)
        var output = Array(enhancedOutputQueue.prefix(enhancedCount))
        if enhancedCount < enhancedOutputQueue.count {
            enhancedOutputQueue.removeFirst(enhancedCount)
        } else {
            enhancedOutputQueue.removeAll(keepingCapacity: true)
        }
        if output.count < input.count {
            output.append(contentsOf: input[output.count..<input.count])
        }
        return output
    }

    private func applyPostEnhancementGain(_ buffer: [Float]) -> [Float] {
        guard !buffer.isEmpty else { return buffer }
        let rms = LiveAudioEnhancer.rms(buffer)
        let peak = LiveAudioEnhancer.peakAmplitude(buffer)
        guard rms > 0.000_1, peak < 0.92 else { return buffer }
        let rmsGain = postEnhancementTargetRMS / max(rms, 0.000_1)
        let peakGain = 0.92 / max(peak, 0.000_1)
        let gain = min(postEnhancementMaxGain, rmsGain, peakGain)
        guard gain > 1.02 else { return buffer }
        return buffer.map { sample in
            tanh(sample * gain * 1.08) / 1.08
        }
    }

    static func selectOutput(raw: [Float], enhanced: [Float]) -> [Float] {
        decideOutput(raw: raw, enhanced: enhanced).audio
    }

    static func decideOutput(
        raw: [Float],
        enhanced: [Float],
        state: AdaptiveState = .balanced
    ) -> OutputDecision {
        guard !raw.isEmpty else {
            return OutputDecision(audio: enhanced, reason: "emptyRaw", oversuppressed: false)
        }
        guard enhanced.count == raw.count else {
            return OutputDecision(audio: raw, reason: "lengthMismatch", oversuppressed: false)
        }

        let rawRMS = LiveAudioEnhancer.rms(raw)
        let enhancedRMS = LiveAudioEnhancer.rms(enhanced)
        let rawPeak = LiveAudioEnhancer.peakAmplitude(raw)
        let enhancedPeak = LiveAudioEnhancer.peakAmplitude(enhanced)

        if rawRMS >= 0.0015 {
            if enhancedRMS < rawRMS * 0.20 || enhancedPeak < rawPeak * 0.18 {
                let severeCollapse = enhancedRMS < rawRMS * 0.05
                    || enhancedPeak < rawPeak * 0.05
                let wet: Float = severeCollapse ? 0 : 0.15
                let dry = 1 - wet
                let mixed = zip(raw, enhanced).map { rawSample, enhancedSample in
                    tanh(((enhancedSample * wet) + (rawSample * dry)) * 1.02) / 1.02
                }
                #if DEBUG
                LiveDiagnostics.log("LIVE_DFN_DRY_MIX reason=overSuppressed rawRMS=\(String(format: "%.5f", rawRMS)) enhancedRMS=\(String(format: "%.5f", enhancedRMS)) wet=\(String(format: "%.2f", wet))")
                #endif
                return OutputDecision(audio: mixed, reason: "overSuppressedDryMix", oversuppressed: true)
            }
        }
        guard enhancedRMS.isFinite, enhancedPeak.isFinite, enhancedPeak <= 1.2 else {
            #if DEBUG
            LiveDiagnostics.log("LIVE_DFN_BYPASS reason=invalidEnhanced enhancedRMS=\(enhancedRMS) enhancedPeak=\(enhancedPeak)")
            #endif
            return OutputDecision(audio: raw, reason: "invalidEnhanced", oversuppressed: false)
        }

        let wet: Float
        if rawRMS >= 0.0015 {
            wet = state == .conservative ? 0.35 : 0.55
        } else {
            wet = state == .conservative ? 0.45 : 0.65
        }
        let dry = 1 - wet
        let mixed = zip(raw, enhanced).map { rawSample, enhancedSample in
            tanh(((enhancedSample * wet) + (rawSample * dry)) * 1.02) / 1.02
        }
        return OutputDecision(audio: mixed, reason: "mixed", oversuppressed: false)
    }

    private func updateAdaptiveState(
        elapsed: TimeInterval,
        budget: TimeInterval,
        oversuppressed: Bool,
        reason: String
    ) {
        processedWindowCount += 1
        let pressureRatio = budget > 0 ? elapsed / budget : 0
        if pressureRatio >= 1.25 {
            consecutiveBudgetPressureCount += 2
        } else if pressureRatio >= 0.85 {
            consecutiveBudgetPressureCount += 1
        } else {
            consecutiveBudgetPressureCount = max(0, consecutiveBudgetPressureCount - 1)
        }

        if oversuppressed {
            oversuppressionCount += 1
        } else if reason == "mixed" {
            oversuppressionCount = max(0, oversuppressionCount - 1)
        }

        if oversuppressionCount >= 2 {
            transition(to: .bypass, reason: "persistentOversuppression")
        } else if consecutiveBudgetPressureCount >= 2 {
            transition(to: .bypass, reason: "persistentLatencyBudgetExceeded")
        } else if oversuppressionCount >= 1 || emptyOutputCount >= 3 {
            transition(to: .conservative, reason: reason)
        } else if adaptiveState == .conservative,
                  consecutiveBudgetPressureCount == 0,
                  oversuppressionCount == 0,
                  processedWindowCount.isMultiple(of: 24) {
            transition(to: .balanced, reason: "stableProbe")
        }
    }

    private func transition(to newState: AdaptiveState, reason: String) {
        guard adaptiveState != newState else { return }
        adaptiveState = newState
        if newState == .bypass {
            switch reason {
            case "persistentOversuppression":
                bypassCooldownRemaining = persistentBypassWindows
            case "persistentLatencyBudgetExceeded":
                bypassCooldownRemaining = latencyBypassWindows
            case "cleanSpeechLevel":
                bypassCooldownRemaining = cleanSpeechBypassWindows
            default:
                bypassCooldownRemaining = bypassCooldownWindows
            }
        } else {
            bypassCooldownRemaining = 0
        }
        logState(reason: reason)
    }

    private func logState(reason: String) {
        #if DEBUG
        LiveDiagnostics.log("LIVE_DFN_STATE state=\(adaptiveState.rawValue) reason=\(reason) budgetPressure=\(consecutiveBudgetPressureCount) oversuppression=\(oversuppressionCount) emptyOutput=\(emptyOutputCount) cooldown=\(bypassCooldownRemaining)")
        #endif
    }

    private func logMetrics(
        raw: [Float],
        enhanced: [Float],
        elapsed: TimeInterval,
        budget: TimeInterval,
        modelInputCount: Int,
        modelOutputCount: Int,
        reason: String,
        oversuppressed: Bool
    ) {
        #if DEBUG
        if processedWindowCount <= 5 || processedWindowCount.isMultiple(of: 25) || oversuppressed || adaptiveState != .balanced {
            let ratio = budget > 0 ? elapsed / budget : 0
            LiveDiagnostics.log(
                "LIVE_DFN_METRICS state=\(adaptiveState.rawValue) reason=\(reason) rawRMS=\(String(format: "%.5f", LiveAudioEnhancer.rms(raw))) enhancedRMS=\(String(format: "%.5f", LiveAudioEnhancer.rms(enhanced))) rawPeak=\(String(format: "%.5f", LiveAudioEnhancer.peakAmplitude(raw))) enhancedPeak=\(String(format: "%.5f", LiveAudioEnhancer.peakAmplitude(enhanced))) elapsed=\(String(format: "%.4f", elapsed)) budget=\(String(format: "%.4f", budget)) budgetRatio=\(String(format: "%.3f", ratio)) oversuppressed=\(oversuppressed) modelInput=\(modelInputCount) modelOutput=\(modelOutputCount)"
            )
        }
        #endif
    }

    private static func isRuntimeEnabled(isEnabled: Bool) -> Bool {
        if let environmentValue = ProcessInfo.processInfo.environment[enabledEnvironmentKey] {
            return environmentValue == "1"
        }
        return isEnabled || UserDefaults.standard.bool(forKey: enabledDefaultsKey)
    }

    private static func localModelDirectory() -> URL? {
        let fileManager = FileManager.default
        for candidate in localModelCandidates() {
            let configURL = candidate.appendingPathComponent("config.json")
            let v3ConfigURL = candidate
                .appendingPathComponent(DeepFilterNetModel.defaultSubfolder, isDirectory: true)
                .appendingPathComponent("config.json")
            if fileManager.fileExists(atPath: configURL.path) || fileManager.fileExists(atPath: v3ConfigURL.path) {
                return candidate
            }
        }
        return nil
    }

    private static func localModelCandidates() -> [URL] {
        let fileManager = FileManager.default
        var roots: [URL] = []
        if let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            roots.append(applicationSupport)
        }
        if let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(documents)
        }
        if let resource = Bundle.main.resourceURL {
            roots.append(resource)
        }

        let names = [
            "DeepFilterNet3",
            "DeepFilterNet",
            "DeepFilterNet-mlx",
            "mlx-community__DeepFilterNet-mlx"
        ]
        var candidates: [URL] = []
        for root in roots {
            candidates.append(root)
            for name in names {
                candidates.append(root.appendingPathComponent(name, isDirectory: true))
                candidates.append(root.appendingPathComponent("Models", isDirectory: true).appendingPathComponent(name, isDirectory: true))
            }
        }
        return candidates
    }

    private func resampleToModelRate(_ buffer: [Float]) -> [Float] {
        guard modelSampleRate != inputSampleRate else { return buffer }
        guard modelSampleRate == inputSampleRate * 3 else {
            return linearResample(buffer, from: inputSampleRate, to: modelSampleRate)
        }

        var output: [Float] = []
        output.reserveCapacity(buffer.count * 3)
        var previous = previousInputSample ?? buffer[0]
        for sample in buffer {
            output.append(previous)
            output.append(previous + ((sample - previous) / 3))
            output.append(previous + ((sample - previous) * 2 / 3))
            previous = sample
        }
        previousInputSample = buffer.last
        return output
    }

    private func resampleFromModelRate(_ buffer: [Float]) -> [Float] {
        guard modelSampleRate != inputSampleRate else { return buffer }
        guard modelSampleRate == inputSampleRate * 3 else {
            return linearResample(buffer, from: modelSampleRate, to: inputSampleRate)
        }

        var samples = downsampleRemainder + buffer
        let outputCount = samples.count / 3
        guard outputCount > 0 else {
            downsampleRemainder = samples
            return []
        }

        var output: [Float] = []
        output.reserveCapacity(outputCount)
        for index in 0..<outputCount {
            let base = index * 3
            output.append((samples[base] + samples[base + 1] + samples[base + 2]) / 3)
        }

        let consumed = outputCount * 3
        if consumed < samples.count {
            downsampleRemainder = Array(samples[consumed...])
        } else {
            downsampleRemainder.removeAll(keepingCapacity: true)
        }
        samples.removeAll(keepingCapacity: false)
        return output
    }

    private func linearResample(_ buffer: [Float], from sourceRate: Int, to targetRate: Int) -> [Float] {
        guard sourceRate > 0, targetRate > 0, sourceRate != targetRate, buffer.count > 1 else { return buffer }
        let ratio = Double(sourceRate) / Double(targetRate)
        let outputCount = max(1, Int((Double(buffer.count) * Double(targetRate) / Double(sourceRate)).rounded()))
        var output = [Float]()
        output.reserveCapacity(outputCount)
        for index in 0..<outputCount {
            let position = Double(index) * ratio
            let lower = min(Int(position), buffer.count - 1)
            let upper = min(lower + 1, buffer.count - 1)
            let fraction = Float(position - Double(lower))
            output.append(buffer[lower] + ((buffer[upper] - buffer[lower]) * fraction))
        }
        return output
    }
}
