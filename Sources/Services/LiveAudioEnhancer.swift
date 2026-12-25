import Foundation

public protocol LiveAudioPreprocessing: AnyObject {
    var diagnosticName: String { get }

    func process(_ buffer: [Float]) -> [Float]
    func reset()
}

public struct LiveVoiceActivityFeatures: Equatable {
    public let rms: Float
    public let peak: Float
    public let meanAbsoluteDelta: Float
    public let crestFactor: Float
    public let deltaRatio: Float
    public let zeroCrossingRate: Float
    public let envelopeVariation: Float
    public let envelopeRange: Float

    public static let silent = LiveVoiceActivityFeatures(
        rms: 0,
        peak: 0,
        meanAbsoluteDelta: 0,
        crestFactor: 0,
        deltaRatio: 0,
        zeroCrossingRate: 0,
        envelopeVariation: 0,
        envelopeRange: 0
    )

    public static func analyze(_ buffer: [Float], envelopeWindowCount: Int = 8) -> LiveVoiceActivityFeatures {
        guard !buffer.isEmpty else { return .silent }

        let count = buffer.count
        let windowCount = min(max(envelopeWindowCount, 2), max(2, count))
        var windowSquares = [Float](repeating: 0, count: windowCount)
        var windowSamples = [Int](repeating: 0, count: windowCount)
        var totalSquares = Float(0)
        var peak = Float(0)
        var totalDelta = Float(0)
        var zeroCrossings = 0
        var previous = buffer[0]

        for (index, sample) in buffer.enumerated() {
            let absSample = abs(sample)
            let square = sample * sample
            totalSquares += square
            peak = max(peak, absSample)

            if index > 0 {
                totalDelta += abs(sample - previous)
                if (sample >= 0 && previous < 0) || (sample < 0 && previous >= 0) {
                    zeroCrossings += 1
                }
                previous = sample
            }

            let windowIndex = min((index * windowCount) / count, windowCount - 1)
            windowSquares[windowIndex] += square
            windowSamples[windowIndex] += 1
        }

        let rms = sqrt(totalSquares / Float(count))
        let meanAbsoluteDelta = count > 1 ? totalDelta / Float(count - 1) : 0
        let crestFactor = peak / max(rms, 0.0001)
        let deltaRatio = meanAbsoluteDelta / max(rms, 0.0001)
        let zeroCrossingRate = count > 1 ? Float(zeroCrossings) / Float(count - 1) : 0
        let envelopes = zip(windowSquares, windowSamples).map { square, sampleCount -> Float in
            guard sampleCount > 0 else { return 0 }
            return sqrt(square / Float(sampleCount))
        }
        let meanEnvelope = envelopes.reduce(Float(0), +) / Float(max(envelopes.count, 1))
        guard meanEnvelope > 0.000_001 else {
            return LiveVoiceActivityFeatures(
                rms: rms,
                peak: peak,
                meanAbsoluteDelta: meanAbsoluteDelta,
                crestFactor: crestFactor,
                deltaRatio: deltaRatio,
                zeroCrossingRate: zeroCrossingRate,
                envelopeVariation: 0,
                envelopeRange: 0
            )
        }

        let envelopeVariance = envelopes.reduce(Float(0)) { partial, value in
            let delta = value - meanEnvelope
            return partial + (delta * delta)
        } / Float(envelopes.count)
        let envelopeRange = ((envelopes.max() ?? meanEnvelope) - (envelopes.min() ?? meanEnvelope)) / meanEnvelope

        return LiveVoiceActivityFeatures(
            rms: rms,
            peak: peak,
            meanAbsoluteDelta: meanAbsoluteDelta,
            crestFactor: crestFactor,
            deltaRatio: deltaRatio,
            zeroCrossingRate: zeroCrossingRate,
            envelopeVariation: sqrt(envelopeVariance) / meanEnvelope,
            envelopeRange: envelopeRange
        )
    }

    public func isStableSustainedTone(noiseFloor: Float) -> Bool {
        rms >= max(0.0014, noiseFloor * 1.2)
            && crestFactor <= 1.68
            && deltaRatio >= 0.05
            && deltaRatio <= 0.88
            && zeroCrossingRate >= 0.015
            && zeroCrossingRate <= 0.145
            && envelopeVariation <= 0.20
            && envelopeRange <= 0.62
    }

    public func hasSpeechEnvelope(noiseFloor: Float) -> Bool {
        envelopeVariation >= 0.10
            || envelopeRange >= 0.34
            || crestFactor >= 1.72
            || deltaRatio >= max(0.62, noiseFloor * 8)
    }
}

public struct LiveAudioEnhancer: Equatable {
    public let targetRMS: Float
    public let maxGain: Float
    public let minGateGain: Float

    private var previousInput: Float = 0
    private var previousHighPassOutput: Float = 0
    private var previousLowPassOutput: Float = 0
    private var smoothedGain: Float = 1
    private var noiseRMS: Float = 0.0015

    public init(
        targetRMS: Float = 0.045,
        maxGain: Float = 14,
        minGateGain: Float = 0.18
    ) {
        self.targetRMS = targetRMS
        self.maxGain = max(1, maxGain)
        self.minGateGain = min(max(minGateGain, 0.0), 1.0)
    }

    public mutating func process(_ buffer: [Float]) -> [Float] {
        guard !buffer.isEmpty else { return buffer }

        let inputFeatures = LiveVoiceActivityFeatures.analyze(buffer)
        let inputIsSilence = inputFeatures.rms <= 0.00045 && inputFeatures.peak <= 0.0010
        var voiceBand = [Float]()
        voiceBand.reserveCapacity(buffer.count)
        for sample in buffer {
            let highPassed = sample - previousInput + (0.985 * previousHighPassOutput)
            previousInput = sample
            previousHighPassOutput = highPassed
            let lowPassed = previousLowPassOutput + (0.58 * (highPassed - previousLowPassOutput))
            previousLowPassOutput = lowPassed
            voiceBand.append(lowPassed)
        }

        let features = LiveVoiceActivityFeatures.analyze(voiceBand)
        let voiceLike = !inputIsSilence && isVoiceLike(features)

        if !voiceLike {
            let clampedNoise = min(max(features.rms, 0.0005), 0.015)
            noiseRMS = (noiseRMS * 0.97) + (clampedNoise * 0.03)
        }

        let rawGain: Float
        if inputIsSilence {
            rawGain = 1
        } else if voiceLike {
            rawGain = min(maxGain, max(1.6, targetRMS / max(features.rms, 0.0008)))
        } else {
            rawGain = 1
        }
        if inputIsSilence {
            smoothedGain = min((smoothedGain * 0.25) + 0.75, 1)
            previousHighPassOutput *= 0.25
            previousLowPassOutput *= 0.25
        } else {
            smoothedGain = (smoothedGain * 0.55) + (rawGain * 0.45)
        }

        let gateGain = inputIsSilence
            ? minGateGain * 0.12
            : extractionGain(features: features, voiceLike: voiceLike)
        return voiceBand.map { sample in
            softLimit(sample * smoothedGain * gateGain)
        }
    }

    public mutating func reset() {
        previousInput = 0
        previousHighPassOutput = 0
        previousLowPassOutput = 0
        smoothedGain = 1
        noiseRMS = 0.0015
    }

    public static func rms(_ buffer: [Float]) -> Float {
        guard !buffer.isEmpty else { return 0 }
        let sum = buffer.reduce(Float(0)) { partial, sample in
            partial + (sample * sample)
        }
        return sqrt(sum / Float(buffer.count))
    }

    public static func peakAmplitude(_ buffer: [Float]) -> Float {
        buffer.reduce(Float(0)) { partial, sample in
            max(partial, abs(sample))
        }
    }

    public static func meanAbsoluteDelta(_ buffer: [Float]) -> Float {
        guard buffer.count > 1 else { return 0 }
        var total = Float(0)
        for index in 1..<buffer.count {
            total += abs(buffer[index] - buffer[index - 1])
        }
        return total / Float(buffer.count - 1)
    }

    public static func selectFailOpenOutput(input: [Float], enhanced: [Float]) -> [Float] {
        guard !input.isEmpty, input.count == enhanced.count else { return enhanced }
        let inputRMS = rms(input)
        let inputPeak = peakAmplitude(input)
        let enhancedRMS = rms(enhanced)
        guard inputRMS >= 0.0015,
              inputPeak >= 0.005,
              enhancedRMS < inputRMS * 0.35 else {
            return enhanced
        }

        let gain = min(Float(3.0), Float(0.012) / max(inputRMS, 0.0015))
        return input.map { sample in
            tanh(sample * gain * 1.03) / 1.03
        }
    }

    private func isVoiceLike(_ features: LiveVoiceActivityFeatures) -> Bool {
        guard features.rms >= 0.00055, features.peak >= 0.0011 else { return false }
        if features.isStableSustainedTone(noiseFloor: noiseRMS) {
            return false
        }
        if features.rms >= max(0.0011, noiseRMS * 0.62),
           features.meanAbsoluteDelta >= max(0.00012, features.rms * 0.035),
           features.crestFactor >= 1.05,
           features.hasSpeechEnvelope(noiseFloor: noiseRMS) || features.rms >= max(0.012, noiseRMS * 2.2) {
            return true
        }
        return features.peak >= max(0.0022, noiseRMS * 1.05)
            && features.meanAbsoluteDelta >= max(0.00016, noiseRMS * 0.08)
            && features.hasSpeechEnvelope(noiseFloor: noiseRMS)
    }

    private func extractionGain(features: LiveVoiceActivityFeatures, voiceLike: Bool) -> Float {
        if voiceLike {
            return 1
        }
        if features.isStableSustainedTone(noiseFloor: noiseRMS) {
            return minGateGain * 0.35
        }
        let floor = max(noiseRMS, 0.0008)
        let levelRatio = features.rms / max(floor, 0.0001)
        let motionRatio = features.meanAbsoluteDelta / max(floor * 0.18, 0.0001)
        let envelopeRatio = max(features.envelopeVariation * 2.2, features.envelopeRange * 0.75)
        let openness = min(max((min(levelRatio, motionRatio) - 0.75) / 1.4, 0), 1)
        let voiceOpenness = min(openness, max(0.18, envelopeRatio))
        return minGateGain + ((1 - minGateGain) * voiceOpenness)
    }

    private func softLimit(_ sample: Float) -> Float {
        tanh(sample * 1.15) / 1.15
    }
}
