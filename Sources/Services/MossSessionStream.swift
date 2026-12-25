import Foundation

// MARK: - Policy

/// Rolling-window policy for continuous MOSS live capture (P1–P3).
public struct MossSessionPolicy: Equatable, Sendable {
    public var sampleRate: Double
    /// Primary decode window length.
    public var windowSeconds: Double
    /// Overlap retained from the previous commit for speaker continuity.
    public var overlapSeconds: Double
    /// Silence after speech that seals a window.
    public var silenceTimeoutSeconds: Double
    /// Minimum voiced audio before a window may emit.
    public var minSpeechSeconds: Double
    /// First window can be shorter so users see text sooner.
    public var firstWindowSeconds: Double
    /// Force emit during continuous speech.
    public var maxHoldSeconds: Double
    /// Max samples kept for session-end polish.
    public var sessionBufferSeconds: Double
    /// Audio length for stop-time polish pass.
    public var polishSeconds: Double

    public init(
        sampleRate: Double = 16_000,
        windowSeconds: Double = 30,
        overlapSeconds: Double = 8,
        silenceTimeoutSeconds: Double = 0.65,
        minSpeechSeconds: Double = 0.8,
        firstWindowSeconds: Double = 12,
        maxHoldSeconds: Double = 45,
        sessionBufferSeconds: Double = 120,
        polishSeconds: Double = 90
    ) {
        self.sampleRate = sampleRate
        self.windowSeconds = max(8, windowSeconds)
        self.overlapSeconds = min(max(0, overlapSeconds), self.windowSeconds * 0.5)
        self.silenceTimeoutSeconds = max(0.25, silenceTimeoutSeconds)
        self.minSpeechSeconds = max(0.2, minSpeechSeconds)
        self.firstWindowSeconds = min(max(0.5, firstWindowSeconds), self.windowSeconds)
        self.maxHoldSeconds = max(self.windowSeconds, maxHoldSeconds)
        self.sessionBufferSeconds = max(self.maxHoldSeconds, sessionBufferSeconds)
        self.polishSeconds = min(self.sessionBufferSeconds, max(self.windowSeconds, polishSeconds))
    }

    public static let liveDefault = MossSessionPolicy()

    public var windowSamples: Int { samples(windowSeconds) }
    public var overlapSamples: Int { samples(overlapSeconds) }
    public var silenceTimeoutSamples: Int { samples(silenceTimeoutSeconds) }
    public var minSpeechSamples: Int { samples(minSpeechSeconds) }
    public var firstWindowSamples: Int { samples(firstWindowSeconds) }
    public var maxHoldSamples: Int { samples(maxHoldSeconds) }
    public var sessionBufferSamples: Int { samples(sessionBufferSeconds) }
    public var polishSamples: Int { samples(polishSeconds) }

    private func samples(_ seconds: Double) -> Int {
        max(1, Int(seconds * sampleRate))
    }
}

public enum MossWindowTrigger: String, Equatable, Sendable {
    case silence
    case maxHold
    case firstWindow
    case flush
    case polish
}

public struct MossAudioWindow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let audio: [Float]
    public let absoluteStartSample: Int
    public let absoluteEndSample: Int
    public let trigger: MossWindowTrigger
    public let revision: Int

    public var durationSeconds: Double {
        Double(max(0, absoluteEndSample - absoluteStartSample)) / 16_000
    }

    public init(
        id: UUID = UUID(),
        audio: [Float],
        absoluteStartSample: Int,
        absoluteEndSample: Int,
        trigger: MossWindowTrigger,
        revision: Int
    ) {
        self.id = id
        self.audio = audio
        self.absoluteStartSample = absoluteStartSample
        self.absoluteEndSample = absoluteEndSample
        self.trigger = trigger
        self.revision = revision
    }
}

// MARK: - Rolling capture

/// Continuous capture buffer that emits overlapping decode windows.
public struct MossRollingCapture: Equatable {
    public let policy: MossSessionPolicy
    public private(set) var latestLevel: LiveSpeechLevel = .silent

    /// Ring-ish linear buffer of enhanced mono PCM.
    private var samples: [Float] = []
    /// Absolute sample index of `samples[0]`.
    private var bufferStartAbsolute = 0
    /// Absolute end of last committed decode window (exclusive).
    private var committedEndAbsolute = 0
    private var silentSamples = 0
    private var voicedSinceCommit = 0
    private var hasSpeechSinceCommit = false
    private var emittedWindowCount = 0
    private var revision = 0
    private var noiseFloor: Float = 0.004
    private var smoothedRMS: Float = 0

    public init(policy: MossSessionPolicy = .liveDefault) {
        self.policy = policy
    }

    public mutating func consume(_ buffer: [Float]) -> (level: LiveSpeechLevel, window: MossAudioWindow?) {
        guard !buffer.isEmpty else { return (latestLevel, nil) }
        samples.append(contentsOf: buffer)
        trimSessionBuffer()

        let level = updateLevel(with: buffer)
        latestLevel = level
        if level.isSpeech {
            silentSamples = 0
            hasSpeechSinceCommit = true
            voicedSinceCommit += buffer.count
        } else if hasSpeechSinceCommit {
            silentSamples += buffer.count
        }

        if let window = maybeEmitWindow(force: false) {
            return (level, window)
        }
        return (level, nil)
    }

    /// Flush remaining speech as a final live window (not polish).
    public mutating func flush() -> MossAudioWindow? {
        guard hasSpeechSinceCommit, voicedSinceCommit >= policy.minSpeechSamples / 2 else {
            return nil
        }
        return maybeEmitWindow(force: true, trigger: .flush)
    }

    /// Snapshot last N seconds for session-end polish (P3).
    public func polishWindow() -> MossAudioWindow? {
        let available = samples.count
        guard available >= policy.minSpeechSamples else { return nil }
        let take = min(policy.polishSamples, available)
        let startLocal = available - take
        let audio = Array(samples[startLocal..<available])
        let absoluteStart = bufferStartAbsolute + startLocal
        let absoluteEnd = bufferStartAbsolute + available
        return MossAudioWindow(
            audio: audio,
            absoluteStartSample: absoluteStart,
            absoluteEndSample: absoluteEnd,
            trigger: .polish,
            revision: revision + 1
        )
    }

    public mutating func reset() {
        samples.removeAll(keepingCapacity: false)
        bufferStartAbsolute = 0
        committedEndAbsolute = 0
        silentSamples = 0
        voicedSinceCommit = 0
        hasSpeechSinceCommit = false
        emittedWindowCount = 0
        revision = 0
        noiseFloor = 0.004
        smoothedRMS = 0
        latestLevel = .silent
    }

    // MARK: Internals

    private mutating func maybeEmitWindow(
        force: Bool,
        trigger forcedTrigger: MossWindowTrigger? = nil
    ) -> MossAudioWindow? {
        let absoluteEnd = bufferStartAbsolute + samples.count
        let sinceCommit = absoluteEnd - committedEndAbsolute
        guard sinceCommit > 0 else { return nil }
        guard hasSpeechSinceCommit else { return nil }

        let targetWindow = emittedWindowCount == 0
            ? policy.firstWindowSamples
            : policy.windowSamples

        let silenceReady = silentSamples >= policy.silenceTimeoutSamples
            && voicedSinceCommit >= policy.minSpeechSamples
        let holdReady = sinceCommit >= policy.maxHoldSamples
            && voicedSinceCommit >= policy.minSpeechSamples
        let firstReady = emittedWindowCount == 0
            && sinceCommit >= targetWindow
            && voicedSinceCommit >= policy.minSpeechSamples

        let trigger: MossWindowTrigger?
        if let forcedTrigger {
            trigger = forcedTrigger
        } else if silenceReady {
            trigger = .silence
        } else if holdReady {
            trigger = .maxHold
        } else if firstReady {
            trigger = .firstWindow
        } else if force {
            trigger = .flush
        } else {
            trigger = nil
        }
        guard let trigger else { return nil }

        // Build window: [committedEnd - overlap, absoluteEnd], clipped to buffer.
        let desiredStart = max(0, committedEndAbsolute - policy.overlapSamples)
        let localStart = max(0, desiredStart - bufferStartAbsolute)
        let localEnd = samples.count
        guard localEnd > localStart else { return nil }
        let audio = Array(samples[localStart..<localEnd])
        guard audio.count >= policy.minSpeechSamples / 2 else { return nil }

        revision += 1
        let window = MossAudioWindow(
            audio: audio,
            absoluteStartSample: bufferStartAbsolute + localStart,
            absoluteEndSample: absoluteEnd,
            trigger: trigger,
            revision: revision
        )

        committedEndAbsolute = absoluteEnd
        silentSamples = 0
        voicedSinceCommit = 0
        hasSpeechSinceCommit = false
        emittedWindowCount += 1
        return window
    }

    private mutating func trimSessionBuffer() {
        let maxSamples = policy.sessionBufferSamples
        guard samples.count > maxSamples else { return }
        let drop = samples.count - maxSamples
        samples.removeFirst(drop)
        bufferStartAbsolute += drop
        if committedEndAbsolute < bufferStartAbsolute {
            committedEndAbsolute = bufferStartAbsolute
        }
    }

    private mutating func updateLevel(with buffer: [Float]) -> LiveSpeechLevel {
        let rms = LiveAudioEnhancer.rms(buffer)
        smoothedRMS = smoothedRMS == 0 ? rms : (smoothedRMS * 0.85 + rms * 0.15)
        if !isSpeech(rms: smoothedRMS) {
            noiseFloor = min(0.02, max(0.0015, noiseFloor * 0.98 + smoothedRMS * 0.02))
        }
        let threshold = max(noiseFloor * 2.4, 0.008)
        let isSpeechNow = smoothedRMS >= threshold
        let normalized = min(1, Double(max(0, smoothedRMS - noiseFloor) / max(threshold, 0.001)))
        return LiveSpeechLevel(
            rms: rms,
            smoothedRMS: smoothedRMS,
            noiseFloor: noiseFloor,
            threshold: threshold,
            normalizedLevel: normalized,
            isSpeech: isSpeechNow
        )
    }

    private func isSpeech(rms: Float) -> Bool {
        rms >= max(noiseFloor * 2.4, 0.008)
    }
}

// MARK: - Seal / revision tracker

/// Deduplicates overlapping-window segments so only new sealed text is translated (P1/P2).
public struct MossSealTracker: Equatable {
    public struct SealedUnit: Equatable {
        public let key: String
        public let text: String
        public let speakerLabel: String?
    }

    private var sealedKeys: Set<String> = []
    private var orderedKeys: [String] = []
    private let maxKeys: Int

    public init(maxKeys: Int = 256) {
        self.maxKeys = max(32, maxKeys)
    }

    public mutating func reset() {
        sealedKeys.removeAll(keepingCapacity: false)
        orderedKeys.removeAll(keepingCapacity: false)
    }

    /// Returns newly sealed units not previously translated.
    public mutating func takeNewSealedUnits(
        from speech: SpeechRecognitionResult
    ) -> [SealedUnit] {
        let segments = speech.segments.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var units: [SealedUnit] = []
        if segments.isEmpty {
            let text = speech.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return [] }
            let key = Self.key(speaker: nil, text: text)
            if insertIfNew(key) {
                units.append(
                    SealedUnit(
                        key: key,
                        text: text,
                        speakerLabel: nil
                    )
                )
            }
            return units
        }

        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let key = Self.key(speaker: segment.speakerLabel, text: text)
            guard insertIfNew(key) else { continue }
            units.append(
                SealedUnit(
                    key: key,
                    text: text,
                    speakerLabel: segment.speakerLabel
                )
            )
        }
        return units
    }

    /// Partial text for UI only — never enqueued for translation.
    public func partialDisplayText(from speech: SpeechRecognitionResult) -> String {
        let sealed = speech.segments
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !sealed.isEmpty {
            return sealed.joined(separator: " ")
        }
        return speech.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private mutating func insertIfNew(_ key: String) -> Bool {
        guard !sealedKeys.contains(key) else { return false }
        sealedKeys.insert(key)
        orderedKeys.append(key)
        if orderedKeys.count > maxKeys {
            let drop = orderedKeys.count - maxKeys
            for old in orderedKeys.prefix(drop) {
                sealedKeys.remove(old)
            }
            orderedKeys.removeFirst(drop)
        }
        return true
    }

    public static func key(speaker: String?, text: String) -> String {
        let normalized = text
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let speakerKey = (speaker ?? "S00").uppercased()
        return "\(speakerKey)|\(normalized)"
    }
}

// MARK: - Window → LiveSpeechSegment bridge

public extension MossAudioWindow {
    func asLiveSpeechSegment() -> LiveSpeechSegment {
        let reason: LiveSpeechSegmentEndReason
        switch trigger {
        case .silence:
            reason = .silence
        case .maxHold, .firstWindow:
            reason = .maxDuration
        case .flush, .polish:
            reason = .flush
        }
        return LiveSpeechSegment(
            id: id,
            audio: audio,
            voicedSamples: audio.count,
            totalSamples: audio.count,
            endReason: reason
        )
    }
}
