import Foundation

public enum LiveSpeechSegmentEndReason: String, Equatable {
    case silence
    case maxDuration
    case flush
}

public struct LiveSpeechLevel: Equatable {
    public let rms: Float
    public let smoothedRMS: Float
    public let noiseFloor: Float
    public let threshold: Float
    public let normalizedLevel: Double
    public let isSpeech: Bool

    public static let silent = LiveSpeechLevel(
        rms: 0,
        smoothedRMS: 0,
        noiseFloor: 0.004,
        threshold: 0.010,
        normalizedLevel: 0,
        isSpeech: false
    )
}

public struct LiveSpeechSegment: Identifiable, Equatable {
    public let id: UUID
    public let audio: [Float]
    public let voicedSamples: Int
    public let totalSamples: Int
    public let endReason: LiveSpeechSegmentEndReason

    public init(
        id: UUID = UUID(),
        audio: [Float],
        voicedSamples: Int,
        totalSamples: Int,
        endReason: LiveSpeechSegmentEndReason
    ) {
        self.id = id
        self.audio = audio
        self.voicedSamples = voicedSamples
        self.totalSamples = totalSamples
        self.endReason = endReason
    }
}

public struct LiveSpeechSegmenter: Equatable {
    public let sampleRate: Double
    public let sensitivity: Double
    public let silenceTimeoutSamples: Int
    public let preSpeechSamples: Int
    public let minimumSpeechSamples: Int
    public let firstMaxSegmentSamples: Int
    public let maxSegmentSamples: Int
    public let maxDurationOverlapSamples: Int
    public private(set) var latestLevel: LiveSpeechLevel = .silent

    private var preSpeechBuffer: [Float] = []
    private var activeBuffer: [Float] = []
    private var silentSamples = 0
    private var voicedSamples = 0
    private var emittedSegmentCount = 0
    private var noiseFloor: Float = 0.004
    private var smoothedRMS: Float = 0

    public init(
        sampleRate: Double = 16_000,
        sensitivity: Double,
        silenceTimeoutSeconds: Double = 0.8,
        preSpeechBufferSeconds: Double = 0.35,
        minimumSpeechSeconds: Double = 0.28,
        firstMaxSegmentSeconds: Double? = nil,
        maxSegmentSeconds: Double = 7.0,
        maxDurationOverlapSeconds: Double = 0
    ) {
        self.sampleRate = sampleRate
        self.sensitivity = min(max(sensitivity, 0.0), 1.0)
        self.silenceTimeoutSamples = max(1, Int(silenceTimeoutSeconds * sampleRate))
        self.preSpeechSamples = max(0, Int(preSpeechBufferSeconds * sampleRate))
        self.minimumSpeechSamples = max(1, Int(minimumSpeechSeconds * sampleRate))
        self.maxSegmentSamples = max(self.minimumSpeechSamples, Int(maxSegmentSeconds * sampleRate))
        self.maxDurationOverlapSamples = min(
            max(0, Int(maxDurationOverlapSeconds * sampleRate)),
            max(0, self.maxSegmentSamples - self.minimumSpeechSamples)
        )
        let firstMaxSeconds = firstMaxSegmentSeconds ?? maxSegmentSeconds
        self.firstMaxSegmentSamples = min(
            self.maxSegmentSamples,
            max(self.minimumSpeechSamples, Int(firstMaxSeconds * sampleRate))
        )
    }

    public mutating func consume(_ buffer: [Float]) -> LiveSpeechSegment? {
        consume(buffer, detectionBuffer: buffer)
    }

    public mutating func consume(
        _ buffer: [Float],
        detectionBuffer: [Float]
    ) -> LiveSpeechSegment? {
        guard !buffer.isEmpty else { return nil }

        let levelInput = detectionBuffer.count == buffer.count ? detectionBuffer : buffer
        let level = updateLevel(with: levelInput)
        if level.isSpeech {
            if activeBuffer.isEmpty {
                activeBuffer = preSpeechBuffer
                preSpeechBuffer.removeAll(keepingCapacity: true)
            }
            activeBuffer.append(contentsOf: buffer)
            silentSamples = 0
            voicedSamples += buffer.count

            if activeBuffer.count >= activeMaxSegmentSamples {
                return finishSegment(reason: .maxDuration)
            }
            return nil
        }

        updateNoiseFloor(with: level.rms)

        if activeBuffer.isEmpty {
            appendPreSpeech(buffer)
            return nil
        }

        activeBuffer.append(contentsOf: buffer)
        silentSamples += buffer.count
        guard silentSamples >= silenceTimeoutSamples else { return nil }

        return finishSegment(reason: .silence)
    }

    public mutating func flush() -> LiveSpeechSegment? {
        finishSegment(reason: .flush)
    }

    public mutating func reset() {
        preSpeechBuffer.removeAll(keepingCapacity: false)
        activeBuffer.removeAll(keepingCapacity: false)
        silentSamples = 0
        voicedSamples = 0
        emittedSegmentCount = 0
        noiseFloor = 0.004
        smoothedRMS = 0
        latestLevel = .silent
    }

    public static func rms(_ buffer: [Float]) -> Float {
        guard !buffer.isEmpty else { return 0 }
        let sum = buffer.reduce(Float(0)) { partial, sample in
            partial + (sample * sample)
        }
        return sqrt(sum / Float(buffer.count))
    }

    private mutating func updateLevel(with buffer: [Float]) -> LiveSpeechLevel {
        let features = LiveVoiceActivityFeatures.analyze(buffer)
        let rms = features.rms
        smoothedRMS = smoothedRMS == 0 ? rms : ((smoothedRMS * 0.72) + (rms * 0.28))
        let threshold = dynamicThreshold()
        let displayRMS = max(rms, smoothedRMS)
        let isSpeech = isSpeechLike(features: features, threshold: threshold)
        let normalized = max(0, min(1, Double((displayRMS - noiseFloor) / max(threshold * 4, 0.001))))
        let level = LiveSpeechLevel(
            rms: rms,
            smoothedRMS: smoothedRMS,
            noiseFloor: noiseFloor,
            threshold: threshold,
            normalizedLevel: normalized,
            isSpeech: isSpeech
        )
        latestLevel = level
        return level
    }

    private mutating func updateNoiseFloor(with rms: Float) {
        guard activeBuffer.isEmpty else { return }
        let clampedRMS = min(max(rms, 0.0008), 0.025)
        noiseFloor = (noiseFloor * 0.94) + (clampedRMS * 0.06)
    }

    private func dynamicThreshold() -> Float {
        let quietRoomMinimum = Float(0.0075 + ((1.0 - sensitivity) * 0.004))
        let noiseMultiplier = Float(1.55 + ((1.0 - sensitivity) * 0.90))
        return max(0.0075, quietRoomMinimum, noiseFloor * noiseMultiplier)
    }

    private func isSpeechLike(features: LiveVoiceActivityFeatures, threshold: Float) -> Bool {
        let rms = features.rms
        if features.isStableSustainedTone(noiseFloor: noiseFloor) {
            return false
        }
        if rms >= threshold {
            return features.hasSpeechEnvelope(noiseFloor: noiseFloor)
                || rms >= max(threshold * 1.45, noiseFloor * 2.4)
        }

        let floorLift = rms - noiseFloor
        let relativeLift = rms >= max(0.0045, noiseFloor * 1.35)
            && floorLift >= 0.0018
        let shapedLikeSpeech = features.crestFactor >= 1.75
            || features.peak >= threshold * 1.8
            || features.peak >= noiseFloor + 0.008
        let lowLevelMediaSpeech = rms >= max(0.0028, min(noiseFloor * 0.72, 0.0065))
            && features.peak >= max(0.0048, noiseFloor * 1.18)
            && features.meanAbsoluteDelta >= max(0.00055, rms * 0.10)
            && features.crestFactor >= 1.25
            && features.hasSpeechEnvelope(noiseFloor: noiseFloor)

        return (relativeLift && shapedLikeSpeech && features.hasSpeechEnvelope(noiseFloor: noiseFloor))
            || lowLevelMediaSpeech
    }

    private mutating func appendPreSpeech(_ buffer: [Float]) {
        guard preSpeechSamples > 0 else { return }
        preSpeechBuffer.append(contentsOf: buffer)
        if preSpeechBuffer.count > preSpeechSamples {
            preSpeechBuffer.removeFirst(preSpeechBuffer.count - preSpeechSamples)
        }
    }

    private mutating func finishSegment(reason: LiveSpeechSegmentEndReason) -> LiveSpeechSegment? {
        guard voicedSamples >= minimumSpeechSamples, !activeBuffer.isEmpty else { return nil }
        let completedAudio = activeBuffer
        let completedVoicedSamples = voicedSamples
        if reason == .maxDuration, maxDurationOverlapSamples > 0 {
            let overlapCount = min(maxDurationOverlapSamples, activeBuffer.count)
            activeBuffer = Array(activeBuffer.suffix(overlapCount))
            voicedSamples = min(completedVoicedSamples, overlapCount)
        } else {
            activeBuffer.removeAll(keepingCapacity: true)
            voicedSamples = 0
        }
        silentSamples = 0
        emittedSegmentCount += 1
        return LiveSpeechSegment(
            audio: completedAudio,
            voicedSamples: completedVoicedSamples,
            totalSamples: completedAudio.count,
            endReason: reason
        )
    }

    private var activeMaxSegmentSamples: Int {
        emittedSegmentCount == 0 ? firstMaxSegmentSamples : maxSegmentSamples
    }
}
