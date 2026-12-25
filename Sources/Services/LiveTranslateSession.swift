import Foundation

public protocol LiveAudioInputSource: AnyObject {
    func stream() -> AsyncThrowingStream<[Float], Error>
    func stop()
}

public final class LiveRecorderInputSource: LiveAudioInputSource {
    private let recorder: any LiveAudioRecording
    private let auditSession: LiveTranslateAuditSession?
    private var continuation: AsyncThrowingStream<[Float], Error>.Continuation?
    private var didStart = false
    private var emittedBufferCount = 0
    private var lastBufferAt = Date()
    private var watchdogTask: Task<Void, Never>?

    public init(
        recorder: any LiveAudioRecording,
        auditSession: LiveTranslateAuditSession? = nil
    ) {
        self.recorder = recorder
        self.auditSession = auditSession
    }

    public func stream() -> AsyncThrowingStream<[Float], Error> {
        AsyncThrowingStream { continuation in
            self.continuation = continuation
            recorder.onAudioBufferAvailable = { buffer in
                self.auditSession?.appendAudio(buffer)
                self.emittedBufferCount += 1
                self.lastBufferAt = Date()
                #if DEBUG
                if self.emittedBufferCount == 1 || self.emittedBufferCount % 50 == 0 {
                    LiveDiagnostics.log("LIVE_TRANSLATE_AUDIO_BUFFER count=\(self.emittedBufferCount) samples=\(buffer.count)")
                }
                #endif
                continuation.yield(buffer)
            }
            do {
                try recorder.startRecording()
                didStart = true
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_AUDIO_START")
                #endif
                startWatchdog()
            } catch {
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_AUDIO_START_ERROR error=\(error.localizedDescription)")
                #endif
                continuation.finish(throwing: error)
            }
            continuation.onTermination = { [weak self] _ in
                self?.stop()
            }
        }
    }

    public func stop() {
        if didStart {
            recorder.stopRecording()
        }
        didStart = false
        emittedBufferCount = 0
        watchdogTask?.cancel()
        watchdogTask = nil
        recorder.onAudioBufferAvailable = nil
        let activeContinuation = continuation
        continuation = nil
        activeContinuation?.finish()
    }

    private func startWatchdog() {
        watchdogTask?.cancel()
        lastBufferAt = Date()
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.didStart else { continue }
                let silenceDuration = Date().timeIntervalSince(self.lastBufferAt)
                guard silenceDuration >= 2 else { continue }
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_AUDIO_WATCHDOG silence=\(String(format: "%.2f", silenceDuration)) buffers=\(self.emittedBufferCount)")
                #endif
                self.recorder.recoverRecordingIfNeeded()
                self.lastBufferAt = Date()
            }
        }
    }
}

public struct LiveTranslationContextPair: Equatable {
    public let sourceText: String
    public let translatedText: String

    public init(sourceText: String, translatedText: String) {
        self.sourceText = sourceText
        self.translatedText = translatedText
    }
}

public enum LiveTranslationContextMode: String, Equatable {
    case normal
    case fastDraft
}

public struct LiveContextualTranslationRequest: Equatable {
    public let paragraphID: UUID
    public let version: Int
    public let currentText: String
    public let context: [LiveTranslationContextPair]
    public let sourceLanguage: AppLanguage
    public let targetLanguage: AppLanguage
    public let isFinal: Bool
    public let mode: LiveTranslationContextMode
}

public enum LiveParagraphAccumulatorEvent: Equatable {
    case updated(LiveContextualTranslationRequest)
    case finalized(LiveContextualTranslationRequest)
}

public enum LiveParagraphFinalizePolicy: Equatable {
    case keepDraft
    case naturalBoundary
    case force
}

public struct LiveParagraphAccumulatorConfiguration: Equatable {
    public let normalHardLimit: Int
    public let fastDraftHardLimit: Int
    public let softFinalizeCharacterLimit: Int
    public let contextPairLimit: Int
    public let contextSourceCharacterLimit: Int
    public let contextTranslationCharacterLimit: Int
    public let fastDraftMinimumDraftCharacters: Int

    public init(
        normalHardLimit: Int = 180,
        fastDraftHardLimit: Int = 100,
        softFinalizeCharacterLimit: Int = 120,
        contextPairLimit: Int = 2,
        contextSourceCharacterLimit: Int = 160,
        contextTranslationCharacterLimit: Int = 160,
        fastDraftMinimumDraftCharacters: Int = 12
    ) {
        self.normalHardLimit = max(1, normalHardLimit)
        self.fastDraftHardLimit = max(1, fastDraftHardLimit)
        self.softFinalizeCharacterLimit = max(1, softFinalizeCharacterLimit)
        self.contextPairLimit = max(0, contextPairLimit)
        self.contextSourceCharacterLimit = max(0, contextSourceCharacterLimit)
        self.contextTranslationCharacterLimit = max(0, contextTranslationCharacterLimit)
        self.fastDraftMinimumDraftCharacters = max(1, fastDraftMinimumDraftCharacters)
    }
}

public struct LiveContextWindow: Equatable {
    public let pairLimit: Int
    public let sourceCharacterLimit: Int
    public let translationCharacterLimit: Int
    private var pairs: [LiveTranslationContextPair] = []

    public init(
        pairLimit: Int = 2,
        sourceCharacterLimit: Int = 160,
        translationCharacterLimit: Int = 160
    ) {
        self.pairLimit = max(0, pairLimit)
        self.sourceCharacterLimit = max(0, sourceCharacterLimit)
        self.translationCharacterLimit = max(0, translationCharacterLimit)
    }

    public mutating func append(sourceText: String, translatedText: String) {
        let source = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !translation.isEmpty, pairLimit > 0 else { return }
        pairs.append(LiveTranslationContextPair(sourceText: source, translatedText: translation))
        if pairs.count > pairLimit {
            pairs.removeFirst(pairs.count - pairLimit)
        }
    }

    public func snapshot(pairLimit overridePairLimit: Int? = nil) -> [LiveTranslationContextPair] {
        let selectedPairLimit = max(0, overridePairLimit ?? pairLimit)
        guard selectedPairLimit > 0 else { return [] }
        var selected = Array(pairs.suffix(selectedPairLimit))
        trimPairs(&selected, keyPath: \.sourceText, limit: sourceCharacterLimit)
        trimPairs(&selected, keyPath: \.translatedText, limit: translationCharacterLimit)
        return selected
    }

    private func trimPairs(
        _ selected: inout [LiveTranslationContextPair],
        keyPath: KeyPath<LiveTranslationContextPair, String>,
        limit: Int
    ) {
        guard limit > 0 else {
            selected.removeAll()
            return
        }
        var total = selected.reduce(0) { $0 + $1[keyPath: keyPath].count }
        while total > limit, !selected.isEmpty {
            total -= selected.removeFirst()[keyPath: keyPath].count
        }
    }
}

public struct LiveParagraphAccumulator {
    private let configuration: LiveParagraphAccumulatorConfiguration
    private var contextWindow: LiveContextWindow
    private var finalizedPendingContext: [UUID: (sourceText: String, version: Int)] = [:]
    private var currentID = UUID()
    private var currentText = ""
    private var currentTranslatedText: String?
    private var version = 0
    private var sourceLanguage: AppLanguage?
    private var targetLanguage: AppLanguage?
    private var mode: LiveTranslationContextMode = .normal

    public init(configuration: LiveParagraphAccumulatorConfiguration = .init()) {
        self.configuration = configuration
        self.contextWindow = LiveContextWindow(
            pairLimit: configuration.contextPairLimit,
            sourceCharacterLimit: configuration.contextSourceCharacterLimit,
            translationCharacterLimit: configuration.contextTranslationCharacterLimit
        )
    }

    public mutating func reset() {
        contextWindow = LiveContextWindow(
            pairLimit: configuration.contextPairLimit,
            sourceCharacterLimit: configuration.contextSourceCharacterLimit,
            translationCharacterLimit: configuration.contextTranslationCharacterLimit
        )
        finalizedPendingContext.removeAll()
        startNewParagraph()
    }

    public mutating func setMode(_ mode: LiveTranslationContextMode) {
        self.mode = mode
    }

    public mutating func append(
        sourceText: String,
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage,
        finalizePolicy: LiveParagraphFinalizePolicy
    ) -> [LiveParagraphAccumulatorEvent] {
        let fragment = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fragment.isEmpty else { return [] }

        var events: [LiveParagraphAccumulatorEvent] = []

        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        currentText = appendText(currentText, fragment)
        version += 1

        let hardLimit = mode == .fastDraft
            ? configuration.fastDraftHardLimit
            : configuration.normalHardLimit
        let mustFinalize = shouldFinalize(
            policy: finalizePolicy,
            fragment: fragment,
            currentText: currentText,
            hardLimit: hardLimit
        )
        let request = makeRequest(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            isFinal: mustFinalize
        )

        if mustFinalize {
            events.append(contentsOf: finalize(with: request))
            return events
        }
        events.append(.updated(request))
        return events
    }

    public mutating func updateTranslation(
        paragraphID: UUID,
        version: Int,
        translatedText: String,
        isFinal: Bool
    ) {
        let translated = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pending = finalizedPendingContext[paragraphID],
           pending.version == version {
            if !translated.isEmpty {
                contextWindow.append(sourceText: pending.sourceText, translatedText: translated)
            }
            finalizedPendingContext.removeValue(forKey: paragraphID)
            return
        }

        guard paragraphID == currentID, version == self.version else { return }
        currentTranslatedText = translated
        if isFinal,
           let sourceLanguage,
           let targetLanguage {
            let request = makeRequest(
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage,
                isFinal: true
            )
            _ = finalize(with: request)
        }
    }

    public func currentParagraphID() -> UUID {
        currentID
    }

    public func currentVersion() -> Int {
        version
    }

    public mutating func finalizeCurrent(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) -> [LiveParagraphAccumulatorEvent] {
        guard !currentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              version > 0 else {
            return []
        }
        let request = makeRequest(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            isFinal: true
        )
        return finalize(with: request)
    }

    private mutating func finalize(with request: LiveContextualTranslationRequest) -> [LiveParagraphAccumulatorEvent] {
        let translated = currentTranslatedText?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let translated, !translated.isEmpty {
            contextWindow.append(sourceText: currentText, translatedText: translated)
        } else {
            finalizedPendingContext[request.paragraphID] = (sourceText: currentText, version: request.version)
        }
        startNewParagraph()
        return [.finalized(request)]
    }

    private mutating func startNewParagraph() {
        currentID = UUID()
        currentText = ""
        currentTranslatedText = nil
        version = 0
        sourceLanguage = nil
        targetLanguage = nil
    }

    private func shouldFinalize(
        policy: LiveParagraphFinalizePolicy,
        fragment: String,
        currentText: String,
        hardLimit: Int
    ) -> Bool {
        if currentText.count >= hardLimit {
            return true
        }
        switch policy {
        case .keepDraft:
            return false
        case .force:
            return true
        case .naturalBoundary:
            return currentText.count >= configuration.softFinalizeCharacterLimit
                || Self.endsWithSentenceBoundary(fragment)
        }
    }

    private func makeRequest(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage,
        isFinal: Bool
    ) -> LiveContextualTranslationRequest {
        LiveContextualTranslationRequest(
            paragraphID: currentID,
            version: version,
            currentText: currentText,
            context: contextWindow.snapshot(pairLimit: contextPairLimit(for: mode)),
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            isFinal: isFinal,
            mode: mode
        )
    }

    private func appendText(_ current: String, _ fragment: String) -> String {
        guard !current.isEmpty else { return fragment }
        if shouldJoinWithoutSpace(current, fragment) {
            return current + fragment
        }
        return current + " " + fragment
    }

    private func contextPairLimit(for mode: LiveTranslationContextMode) -> Int {
        switch mode {
        case .normal:
            return configuration.contextPairLimit
        case .fastDraft:
            return min(configuration.contextPairLimit, 1)
        }
    }

    private func shouldJoinWithoutSpace(_ current: String, _ fragment: String) -> Bool {
        guard let last = current.unicodeScalars.last,
              let first = fragment.unicodeScalars.first else {
            return false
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

    static func endsWithSentenceBoundary(_ text: String) -> Bool {
        guard let scalar = text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.last else {
            return false
        }
        return "。！？!?;；.".unicodeScalars.contains(scalar)
    }

    private func isCJK(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x3040...0x30FF, 0xAC00...0xD7AF:
            return true
        default:
            return false
        }
    }
}

public actor LiveSegmentQueue {
    private var segments: [LiveSpeechSegment] = []
    private var waiters: [CheckedContinuation<LiveSpeechSegment?, Never>] = []
    private var isClosed = false
    private let maxSegments: Int

    public init(maxSegments: Int = 3) {
        self.maxSegments = max(1, maxSegments)
    }

    public func enqueue(_ segment: LiveSpeechSegment) {
        guard !isClosed else { return }
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiter.resume(returning: segment)
            return
        }
        segments.append(segment)
        if segments.count > maxSegments {
            segments.removeFirst(segments.count - maxSegments)
        }
    }

    public func next() async -> LiveSpeechSegment? {
        if !segments.isEmpty {
            return segments.removeFirst()
        }
        if isClosed {
            return nil
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    public func close() {
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume(returning: nil) }
    }

    public func count() -> Int {
        segments.count
    }
}

public actor LiveTranslationRequestQueue {
    private var requests: [LiveContextualTranslationRequest] = []
    private var waiters: [CheckedContinuation<LiveContextualTranslationRequest?, Never>] = []
    private var latestVersionByParagraph: [UUID: Int] = [:]
    private var isClosed = false
    private let maxRequests: Int

    public init(maxRequests: Int = 24) {
        self.maxRequests = max(1, maxRequests)
    }

    public func enqueue(_ request: LiveContextualTranslationRequest) {
        guard !isClosed else { return }
        if let latestVersion = latestVersionByParagraph[request.paragraphID],
           request.version < latestVersion {
            return
        }
        latestVersionByParagraph[request.paragraphID] = max(
            latestVersionByParagraph[request.paragraphID] ?? 0,
            request.version
        )
        requests.removeAll { queued in
            queued.paragraphID == request.paragraphID
                && queued.version <= request.version
        }
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiter.resume(returning: request)
            return
        }
        requests.append(request)
        trimOverflow()
    }

    public func next() async -> LiveContextualTranslationRequest? {
        while !requests.isEmpty {
            let request = requests.removeFirst()
            if isLatestQueuedRequest(request) {
                return request
            }
        }
        if isClosed {
            return nil
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    public func close() {
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume(returning: nil) }
    }

    public func count() -> Int {
        requests.count
    }

    private func isLatestQueuedRequest(_ request: LiveContextualTranslationRequest) -> Bool {
        latestVersionByParagraph[request.paragraphID] == request.version
    }

    private func trimOverflow() {
        while requests.count > maxRequests {
            if let index = requests.firstIndex(where: { !$0.isFinal }) {
                requests.remove(at: index)
            } else {
                requests.removeFirst()
            }
        }
    }
}

public actor LiveParagraphCoordinator {
    private var accumulator = LiveParagraphAccumulator()
    private var latestTranslationVersion: [UUID: Int] = [:]
    private var translationDurations: [TimeInterval] = []
    private var contextMode: LiveTranslationContextMode = .normal
    private let slowThreshold: TimeInterval
    private let recoveryThreshold: TimeInterval
    private let minimumFastDraftCharacters: Int

    public init(
        slowThreshold: TimeInterval = 1.5,
        recoveryThreshold: TimeInterval = 0.9,
        minimumFastDraftCharacters: Int = LiveParagraphAccumulatorConfiguration().fastDraftMinimumDraftCharacters
    ) {
        self.slowThreshold = slowThreshold
        self.recoveryThreshold = recoveryThreshold
        self.minimumFastDraftCharacters = max(1, minimumFastDraftCharacters)
    }

    public func currentParagraphID() -> UUID {
        accumulator.currentParagraphID()
    }

    public func appendSpeech(
        sourceText: String,
        endReason: LiveSpeechSegmentEndReason,
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) -> [LiveContextualTranslationRequest] {
        let finalizePolicy: LiveParagraphFinalizePolicy
        switch endReason {
        case .maxDuration:
            finalizePolicy = LiveParagraphAccumulator.endsWithSentenceBoundary(sourceText) ? .naturalBoundary : .keepDraft
        case .silence:
            finalizePolicy = .force
        case .flush:
            finalizePolicy = .force
        }
        let events = accumulator.append(
            sourceText: sourceText,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            finalizePolicy: finalizePolicy
        )
        return events.compactMap { event in
            let request: LiveContextualTranslationRequest
            switch event {
            case .updated(let updateRequest):
                request = updateRequest
            case .finalized(let finalizedRequest):
                request = finalizedRequest
            }
            let isFirstTranslationForParagraph =
                latestTranslationVersion[request.paragraphID] == nil
            guard shouldTranslate(
                request,
                isFirstTranslationForParagraph: isFirstTranslationForParagraph
            ) else {
                return nil
            }
            latestTranslationVersion[request.paragraphID] = request.version
            return request
        }
    }

    public func finalizeCurrentParagraph(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) -> [LiveContextualTranslationRequest] {
        let events = accumulator.finalizeCurrent(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        )
        return events.compactMap { event in
            guard case .finalized(let request) = event else {
                return nil
            }
            let isFirstTranslationForParagraph =
                latestTranslationVersion[request.paragraphID] == nil
            guard shouldTranslate(
                request,
                isFirstTranslationForParagraph: isFirstTranslationForParagraph
            ) else {
                return nil
            }
            latestTranslationVersion[request.paragraphID] = request.version
            return request
        }
    }

    public func acceptTranslation(
        request: LiveContextualTranslationRequest,
        translatedText: String,
        duration: TimeInterval
    ) -> Bool {
        translationDurations.append(duration)
        if translationDurations.count > 3 {
            translationDurations.removeFirst(translationDurations.count - 3)
        }
        updateContextMode()
        guard latestTranslationVersion[request.paragraphID] == request.version else {
            return false
        }
        accumulator.updateTranslation(
            paragraphID: request.paragraphID,
            version: request.version,
            translatedText: translatedText,
            isFinal: request.isFinal
        )
        return true
    }

    public func isLatestTranslationRequest(_ request: LiveContextualTranslationRequest) -> Bool {
        latestTranslationVersion[request.paragraphID] == request.version
    }

    private func updateContextMode() {
        guard translationDurations.count >= 3 else { return }
        let sorted = translationDurations.sorted()
        let p50 = sorted[sorted.count / 2]
        if p50 > slowThreshold, contextMode != .fastDraft {
            contextMode = .fastDraft
            accumulator.setMode(.fastDraft)
        } else if p50 < recoveryThreshold, contextMode != .normal {
            contextMode = .normal
            accumulator.setMode(.normal)
        }
    }

    private func shouldTranslate(
        _ request: LiveContextualTranslationRequest,
        isFirstTranslationForParagraph: Bool
    ) -> Bool {
        guard request.mode == .fastDraft,
              !request.isFinal,
              !isFirstTranslationForParagraph else {
            return true
        }
        return request.currentText.trimmingCharacters(in: .whitespacesAndNewlines).count
            >= minimumFastDraftCharacters
    }
}

public struct LiveSpeechOutputItem: Equatable {
    public let paragraphID: UUID
    public let text: String

    public init(paragraphID: UUID, text: String) {
        self.paragraphID = paragraphID
        self.text = text
    }
}

public actor LiveSpeechOutputQueue {
    private var items: [LiveSpeechOutputItem] = []
    private var waiters: [CheckedContinuation<LiveSpeechOutputItem?, Never>] = []
    private var isClosed = false
    private let maxItems: Int

    public init(maxItems: Int = 12) {
        self.maxItems = max(1, maxItems)
    }

    public func enqueue(_ item: LiveSpeechOutputItem) {
        guard !isClosed else { return }
        if let waiter = waiters.first {
            waiters.removeFirst()
            waiter.resume(returning: item)
            return
        }
        items.append(item)
        if items.count > maxItems {
            items.removeFirst(items.count - maxItems)
        }
    }

    public func next() async -> LiveSpeechOutputItem? {
        if !items.isEmpty {
            return items.removeFirst()
        }
        if isClosed {
            return nil
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    public func close() {
        isClosed = true
        let pending = waiters
        waiters.removeAll()
        pending.forEach { $0.resume(returning: nil) }
    }
}

private actor LiveSpeechDeltaTracker {
    private var spokenTextByParagraph: [UUID: String] = [:]

    func nextSpeechText(
        paragraphID: UUID,
        translatedText: String,
        isFinal: Bool
    ) -> String? {
        let fullText = normalized(translatedText)
        guard !fullText.isEmpty else { return nil }

        let previousText = spokenTextByParagraph[paragraphID] ?? ""
        let candidate: String
        if previousText.isEmpty {
            candidate = fullText
        } else if fullText == previousText {
            return nil
        } else if fullText.hasPrefix(previousText) {
            candidate = String(fullText.dropFirst(previousText.count))
        } else if isFinal {
            candidate = fullText
        } else {
            return nil
        }

        let speechText = trimmedSpeechDelta(candidate)
        guard !speechText.isEmpty else { return nil }
        if !isFinal, speechText.count < 2 {
            return nil
        }

        spokenTextByParagraph[paragraphID] = fullText
        return speechText
    }

    func reset() {
        spokenTextByParagraph.removeAll(keepingCapacity: false)
    }

    private func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func trimmedSpeechDelta(_ text: String) -> String {
        let boundaryCharacters = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "，,。.!！？?；;：:、"))
        return text.trimmingCharacters(in: boundaryCharacters)
    }
}

public enum LiveTranslateSessionEvent: Equatable {
    case started
    case listeningLevel(LiveSpeechLevel)
    case segmentQueued(id: UUID, reason: LiveSpeechSegmentEndReason, pendingCount: Int)
    case asrStarted(paragraphID: UUID)
    case asrPartial(paragraphID: UUID, sourceText: String)
    case asrUpdated(paragraphID: UUID, sourceText: String, version: Int)
    case translationStarted(paragraphID: UUID, version: Int, mode: LiveTranslationContextMode)
    case translationUpdated(paragraphID: UUID, translatedText: String, version: Int, isFinal: Bool, provider: AIBackendProvider?, duration: TimeInterval)
    case paragraphFinalized(paragraphID: UUID)
    case speechStarted(paragraphID: UUID)
    case speechFinished(paragraphID: UUID)
    case recoverableNotice(String, paragraphID: UUID?)
    case blocked(LiveTranslatePreflightIssue, paragraphID: UUID?)
    case ended
}

private struct LiveRecognitionUnit: Equatable {
    let text: String
}

public enum LiveASRStreamEvent: Equatable {
    case partial(SpeechRecognitionResult)
    case final(SpeechRecognitionResult)

    public var speech: SpeechRecognitionResult {
        switch self {
        case .partial(let speech), .final(let speech):
            return speech
        }
    }

    public var isFinal: Bool {
        switch self {
        case .partial:
            return false
        case .final:
            return true
        }
    }
}

private actor LiveASRStreamState {
    private var didFinish = false
    private var didSeeFinal = false

    func markFinal() {
        didSeeFinal = true
    }

    func hasSeenFinal() -> Bool {
        didSeeFinal
    }

    func markFinishedIfNeeded() -> Bool {
        guard !didFinish else { return false }
        didFinish = true
        return true
    }
}

public struct LiveSegmentStream {
    public var segmenter: LiveSpeechSegmenter
    public var enhancer: LiveAudioEnhancer
    public var preprocessor: (any LiveAudioPreprocessing)?

    public init(
        segmenter: LiveSpeechSegmenter,
        enhancer: LiveAudioEnhancer = LiveAudioEnhancer(),
        preprocessor: (any LiveAudioPreprocessing)? = nil
    ) {
        self.segmenter = segmenter
        self.enhancer = enhancer
        self.preprocessor = preprocessor
    }

    public mutating func consume(_ buffer: [Float]) -> (level: LiveSpeechLevel, segment: LiveSpeechSegment?, enhancedRMS: Float) {
        let processed = preprocessor?.process(buffer) ?? buffer
        let preprocessed = processed.isEmpty && !buffer.isEmpty ? buffer : processed
        let enhanced = enhancer.process(preprocessed)
        let selected = LiveAudioEnhancer.selectFailOpenOutput(
            input: preprocessed,
            enhanced: enhanced
        )
        let segment = segmenter.consume(
            selected,
            detectionBuffer: preprocessed
        )
        return (segmenter.latestLevel, segment, LiveAudioEnhancer.rms(selected))
    }

    public mutating func reset() {
        segmenter.reset()
        enhancer.reset()
        preprocessor?.reset()
    }
}

public final class LiveTranslateSession {
    public struct Configuration {
        public let sourceLanguage: AppLanguage
        public let targetLanguage: AppLanguage
        public let outputMode: LiveTranslateOutputMode
        public let autoSpeakTranslations: Bool
        public let segmenter: LiveSpeechSegmenter
        public let speechOutputDestination: SpeechOutputDestination
        public let speakerCapturePauseNanoseconds: UInt64
        public let speechOutputStartGraceNanoseconds: UInt64
        public let speechOutputTimeoutNanoseconds: UInt64
        public let translationSlowThresholdSeconds: TimeInterval
        public let translationRecoveryThresholdSeconds: TimeInterval
        public let debugReplayTranscriptProvider: LiveReplayTranscriptProvider?
        public let debugAllowsReplayAssistedTranslation: Bool
        public let debugForceSpeakerTTS: Bool
        public let liveDeepFilterNetEnabled: Bool
        public let liveASRCapability: EngineCapabilityMatrix.LiveASRCapability?
        public let liveTTSCapability: EngineCapabilityMatrix.LiveTTSCapability?
        public let auditSession: LiveTranslateAuditSession?

        public init(
            sourceLanguage: AppLanguage,
            targetLanguage: AppLanguage,
            outputMode: LiveTranslateOutputMode,
            autoSpeakTranslations: Bool,
            segmenter: LiveSpeechSegmenter,
            speechOutputDestination: SpeechOutputDestination,
            speakerCapturePauseNanoseconds: UInt64 = 700_000_000,
            speechOutputStartGraceNanoseconds: UInt64 = 300_000_000,
            speechOutputTimeoutNanoseconds: UInt64 = 180_000_000_000,
            translationSlowThresholdSeconds: TimeInterval = 1.5,
            translationRecoveryThresholdSeconds: TimeInterval = 1.0,
            debugReplayTranscriptProvider: LiveReplayTranscriptProvider? = nil,
            debugAllowsReplayAssistedTranslation: Bool = true,
            debugForceSpeakerTTS: Bool = false,
            liveDeepFilterNetEnabled: Bool = false,
            liveASRCapability: EngineCapabilityMatrix.LiveASRCapability? = nil,
            liveTTSCapability: EngineCapabilityMatrix.LiveTTSCapability? = nil,
            auditSession: LiveTranslateAuditSession? = nil
        ) {
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.outputMode = outputMode
            self.autoSpeakTranslations = autoSpeakTranslations
            self.segmenter = segmenter
            self.speechOutputDestination = speechOutputDestination
            self.speakerCapturePauseNanoseconds = speakerCapturePauseNanoseconds
            self.speechOutputStartGraceNanoseconds = speechOutputStartGraceNanoseconds
            self.speechOutputTimeoutNanoseconds = speechOutputTimeoutNanoseconds
            self.translationSlowThresholdSeconds = translationSlowThresholdSeconds
            self.translationRecoveryThresholdSeconds = translationRecoveryThresholdSeconds
            self.debugReplayTranscriptProvider = debugReplayTranscriptProvider
            self.debugAllowsReplayAssistedTranslation = debugAllowsReplayAssistedTranslation
            self.debugForceSpeakerTTS = debugForceSpeakerTTS
            self.liveDeepFilterNetEnabled = liveDeepFilterNetEnabled
            self.liveASRCapability = liveASRCapability
            self.liveTTSCapability = liveTTSCapability
            self.auditSession = auditSession
        }
    }

    private let inputSource: any LiveAudioInputSource
    private let pipeline: any LiveTranslationProcessing
    private let configuration: Configuration
    private let eventHandler: @MainActor (LiveTranslateSessionEvent) -> Void
    private let queue = LiveSegmentQueue()
    private let translationQueue = LiveTranslationRequestQueue()
    private let speechOutputQueue = LiveSpeechOutputQueue()
    private let speechDeltaTracker = LiveSpeechDeltaTracker()
    private let paragraphCoordinator: LiveParagraphCoordinator
    private let auditSession: LiveTranslateAuditSession?

    private var rootTask: Task<Void, Never>?

    public init(
        inputSource: any LiveAudioInputSource,
        pipeline: any LiveTranslationProcessing,
        configuration: Configuration,
        eventHandler: @escaping @MainActor (LiveTranslateSessionEvent) -> Void
    ) {
        self.inputSource = inputSource
        self.pipeline = pipeline
        self.configuration = configuration
        self.eventHandler = eventHandler
        self.auditSession = configuration.auditSession
        self.paragraphCoordinator = LiveParagraphCoordinator(
            slowThreshold: configuration.translationSlowThresholdSeconds,
            recoveryThreshold: configuration.translationRecoveryThresholdSeconds
        )
    }

    public func start() {
        guard rootTask == nil else { return }
        let audioStream = inputSource.stream()
        rootTask = Task { [weak self] in
            await self?.run(audioStream: audioStream)
        }
    }

    public func stop(flushTrailingAudio: Bool = false) {
        // Stop capture first so the audio task can exit the stream loop and
        // (for MOSS session) run flush + polish before closing the ASR queue.
        inputSource.stop()
        let running = rootTask
        rootTask = nil
        if flushTrailingAudio {
            let timeoutNanoseconds: UInt64 = 3_000_000_000
            Task {
                let timeoutTask = Task {
                    try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                    running?.cancel()
                }
                await running?.value
                timeoutTask.cancel()
                await self.closeSessionResources()
            }
        } else {
            running?.cancel()
            Task {
                await self.closeSessionResources()
            }
        }
    }

    private func closeSessionResources() async {
        await queue.close()
        await translationQueue.close()
        await speechOutputQueue.close()
        await speechDeltaTracker.reset()
    }

    private func run(audioStream: AsyncThrowingStream<[Float], Error>) async {
        #if DEBUG
        LiveDiagnostics.log(
            "LIVE_TRANSLATE_CAPABILITIES asrTier=\(configuration.liveASRCapability?.tier.rawValue ?? "unknown") ttsTier=\(configuration.liveTTSCapability?.tier.rawValue ?? "unknown") asrPartial=\(configuration.liveASRCapability?.emitsPartialText == true) ttsFirstChunk=\(configuration.liveTTSCapability?.reportsFirstAudioChunk == true)"
        )
        #endif
        await emit(.started)
        #if DEBUG
        auditSession?.recordEvent(type: "live_session_started")
        #endif
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                await self?.runAudioTask(audioStream: audioStream)
            }
            group.addTask { [weak self] in
                await self?.runRecognitionTask()
            }
            group.addTask { [weak self] in
                await self?.runTranslationTask()
            }
            group.addTask { [weak self] in
                await self?.runSpeechOutputTask()
            }
            await group.waitForAll()
        }
        await emit(.ended)
        #if DEBUG
        auditSession?.recordEvent(type: "live_session_ended")
        auditSession?.finalize()
        #endif
    }

    private func runAudioTask(audioStream: AsyncThrowingStream<[Float], Error>) async {
        let deepFilterEnhancer = LiveDeepFilterNetEnhancer.makeIfAvailable(
            inputSampleRate: Int(configuration.segmenter.sampleRate),
            isEnabled: configuration.liveDeepFilterNetEnabled
        )
        await runClassicAudioTask(
            audioStream: audioStream,
            preprocessor: deepFilterEnhancer
        )
    }

    private func runClassicAudioTask(
        audioStream: AsyncThrowingStream<[Float], Error>,
        preprocessor: (any LiveAudioPreprocessing)?
    ) async {
        var stream = LiveSegmentStream(segmenter: configuration.segmenter, preprocessor: preprocessor)
        var audioBufferCount = 0
        var audioFramesSeen: Int64 = 0
        do {
            for try await buffer in audioStream {
                guard !Task.isCancelled else { break }
                let result = stream.consume(buffer)
                audioBufferCount += 1
                audioFramesSeen += Int64(buffer.count)
                #if DEBUG
                if audioBufferCount == 1 || audioBufferCount.isMultiple(of: 50) {
                    LiveDiagnostics.log("LIVE_TRANSLATE_VAD_LEVEL buffer=\(audioBufferCount) rawRMS=\(String(format: "%.5f", LiveAudioEnhancer.rms(buffer))) enhancedRMS=\(String(format: "%.5f", result.enhancedRMS)) smoothed=\(String(format: "%.5f", result.level.smoothedRMS)) noise=\(String(format: "%.5f", result.level.noiseFloor)) threshold=\(String(format: "%.5f", result.level.threshold)) speech=\(result.level.isSpeech)")
                }
                #endif
                await emit(.listeningLevel(result.level))
                if let segment = result.segment {
                    let endSeconds = Double(audioFramesSeen) / configuration.segmenter.sampleRate
                    let startSeconds = max(
                        0,
                        endSeconds - Double(segment.audio.count) / configuration.segmenter.sampleRate
                    )
                    await enqueueSegment(
                        segment,
                        audioStartSeconds: startSeconds,
                        audioEndSeconds: endSeconds
                    )
                }
            }
            if !Task.isCancelled, let flushed = stream.segmenter.flush() {
                let endSeconds = Double(audioFramesSeen) / configuration.segmenter.sampleRate
                let startSeconds = max(
                    0,
                    endSeconds - Double(flushed.audio.count) / configuration.segmenter.sampleRate
                )
                await enqueueSegment(
                    flushed,
                    audioStartSeconds: startSeconds,
                    audioEndSeconds: endSeconds
                )
            }
        } catch {
            await blockWithInputError(error)
        }
        await queue.close()
    }

    private func enqueueSegment(
        _ segment: LiveSpeechSegment,
        audioStartSeconds: Double? = nil,
        audioEndSeconds: Double? = nil
    ) async {
        await queue.enqueue(segment)
        #if DEBUG
        if let audioStartSeconds, let audioEndSeconds {
            auditSession?.rememberSegment(
                id: segment.id,
                startSeconds: audioStartSeconds,
                endSeconds: audioEndSeconds
            )
        }
        auditSession?.recordEvent(
            type: "segment_queued",
            segmentID: segment.id,
            audioStartSeconds: audioStartSeconds,
            audioEndSeconds: audioEndSeconds,
            payload: [
                "reason": segment.endReason.rawValue,
                "samples": segment.audio.count
            ]
        )
        #endif
        let pendingCount = await queue.count()
        #if DEBUG
        LiveDiagnostics.log(
            "LIVE_TRANSLATE_SEGMENT_QUEUED id=\(segment.id) reason=\(segment.endReason.rawValue) samples=\(segment.audio.count) voiced=\(segment.voicedSamples) pending=\(pendingCount)"
        )
        #endif
        await emit(.segmentQueued(id: segment.id, reason: segment.endReason, pendingCount: pendingCount))
    }

    private func runSpeechOutputTask() async {
        while !Task.isCancelled {
            guard let item = await speechOutputQueue.next() else { break }
            await speakNow(text: item.text, paragraphID: item.paragraphID)
        }
    }

    private func runRecognitionTask() async {
        var acceptedRollingText = ""
        while !Task.isCancelled {
            guard let segment = await queue.next() else { break }
            let paragraphID = await paragraphCoordinator.currentParagraphID()
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_ASR_START segment=\(segment.id) paragraph=\(paragraphID) reason=\(segment.endReason.rawValue) samples=\(segment.audio.count) tier=\(configuration.liveASRCapability?.tier.rawValue ?? "unknown")")
            let asrStartedAt = Date()
            #endif
            await emit(.asrStarted(paragraphID: paragraphID))
            #if DEBUG
            let auditInterval = auditSession?.interval(for: segment.id)
            auditSession?.recordEvent(
                type: "asr_started",
                paragraphID: paragraphID,
                segmentID: segment.id,
                audioStartSeconds: auditInterval?.start,
                audioEndSeconds: auditInterval?.end,
                payload: [
                    "reason": segment.endReason.rawValue,
                    "samples": segment.audio.count
                ]
            )
            #endif
            do {
                var finalSpeech: SpeechRecognitionResult?
                let stream = asrStream(for: segment.audio)
                for try await event in stream {
                    guard !Task.isCancelled else { return }
                    let speech = event.speech
                    if event.isFinal {
                        finalSpeech = speech
                    } else {
                        let partialText = speech.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !partialText.isEmpty else { continue }
                        #if DEBUG
                        LiveDiagnostics.log("LIVE_TRANSLATE_ASR_PARTIAL paragraph=\(paragraphID) source=\(configuration.sourceLanguage.code) provider=\(speech.provider.rawValue) language=\(speech.languageCode ?? "unknown") confidence=\(speech.confidence.map { String(format: "%.3f", $0) } ?? "unknown") chars=\(partialText.count) elapsed=\(String(format: "%.3f", Date().timeIntervalSince(asrStartedAt))) tier=\(configuration.liveASRCapability?.tier.rawValue ?? "unknown") text=\(partialText)")
                        #endif
                        await emit(
                            .asrPartial(
                                paragraphID: paragraphID,
                                sourceText: partialText
                            )
                        )
                        #if DEBUG
                        auditSession?.recordEvent(
                            type: "asr_partial",
                            paragraphID: paragraphID,
                            segmentID: segment.id,
                            audioStartSeconds: auditInterval?.start,
                            audioEndSeconds: auditInterval?.end,
                            payload: [
                                "text": partialText,
                                "provider": speech.provider.rawValue,
                                "language": speech.languageCode ?? "unknown"
                            ]
                        )
                        #endif
                    }
                }
                guard let speech = finalSpeech else {
                    throw VTranslatorError.operationFailed("Live speech recognition produced no final result.")
                }
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_ASR_DONE paragraph=\(paragraphID) source=\(configuration.sourceLanguage.code) provider=\(speech.provider.rawValue) language=\(speech.languageCode ?? "unknown") confidence=\(speech.confidence.map { String(format: "%.3f", $0) } ?? "unknown") chars=\(speech.text.count) segs=\(speech.segments.count) elapsed=\(String(format: "%.3f", Date().timeIntervalSince(asrStartedAt))) tier=\(configuration.liveASRCapability?.tier.rawValue ?? "unknown") text=\(speech.text)")
                auditSession?.recordEvent(
                    type: "asr_final",
                    paragraphID: paragraphID,
                    segmentID: segment.id,
                    audioStartSeconds: auditInterval?.start,
                    audioEndSeconds: auditInterval?.end,
                    payload: [
                        "text": speech.text,
                        "provider": speech.provider.rawValue,
                        "language": speech.languageCode ?? "unknown",
                        "elapsedSeconds": Date().timeIntervalSince(asrStartedAt)
                    ]
                )
                #endif
                guard Self.shouldAcceptSpeechResult(
                    speech,
                    segment: segment,
                    sourceLanguage: configuration.sourceLanguage
                ) else {
                    #if DEBUG
                    LiveDiagnostics.log("LIVE_TRANSLATE_ASR_DROP_MISMATCH paragraph=\(paragraphID) source=\(configuration.sourceLanguage.code) provider=\(speech.provider.rawValue) text=\(speech.text)")
                    #endif
                    await emit(.recoverableNotice("", paragraphID: paragraphID))
                    continue
                }

                let recognizedText = speech.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = Self.novelSpeechText(
                    recognizedText,
                    comparedTo: acceptedRollingText
                )
                guard !text.isEmpty else {
                    #if DEBUG
                    LiveDiagnostics.log("LIVE_TRANSLATE_ASR_DROP_DUPLICATE paragraph=\(paragraphID) text=\(recognizedText)")
                    #endif
                    continue
                }
                acceptedRollingText = Self.appendRollingSpeechText(
                    acceptedRollingText,
                    text
                )
                let units = text.isEmpty
                    ? []
                    : [LiveRecognitionUnit(text: text)]
                for (index, unit) in units.enumerated() {
                    guard !Task.isCancelled else { return }
                    let unitEndReason: LiveSpeechSegmentEndReason =
                        index == units.count - 1 ? segment.endReason : .maxDuration
                    let requests = await paragraphCoordinator.appendSpeech(
                        sourceText: unit.text,
                        endReason: unitEndReason,
                        sourceLanguage: configuration.sourceLanguage,
                        targetLanguage: configuration.targetLanguage
                    )
                    for request in requests {
                        guard !Task.isCancelled else { return }
                        await emit(
                            .asrUpdated(
                                paragraphID: request.paragraphID,
                                sourceText: request.currentText,
                                version: request.version
                            )
                        )
                        await translationQueue.enqueue(request)
                        let pendingTranslations = await translationQueue.count()
                        #if DEBUG
                        LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_ENQUEUE paragraph=\(request.paragraphID) version=\(request.version) final=\(request.isFinal) pending=\(pendingTranslations)")
                        #endif
                    }
                }
            } catch {
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_ASR_ERROR paragraph=\(paragraphID) error=\(error.localizedDescription)")
                auditSession?.recordEvent(
                    type: "asr_error",
                    paragraphID: paragraphID,
                    segmentID: segment.id,
                    audioStartSeconds: auditInterval?.start,
                    audioEndSeconds: auditInterval?.end,
                    payload: ["error": error.localizedDescription]
                )
                #endif
                if segment.endReason == .silence,
                   shouldHideRecoverableSpeechMiss(error) {
                    let boundaryRequests = await paragraphCoordinator.finalizeCurrentParagraph(
                        sourceLanguage: configuration.sourceLanguage,
                        targetLanguage: configuration.targetLanguage
                    )
                    for request in boundaryRequests {
                        guard !Task.isCancelled else { return }
                        await emit(
                            .asrUpdated(
                                paragraphID: request.paragraphID,
                                sourceText: request.currentText,
                                version: request.version
                            )
                        )
                        await translationQueue.enqueue(request)
                        let pendingTranslations = await translationQueue.count()
                        #if DEBUG
                        LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_ENQUEUE paragraph=\(request.paragraphID) version=\(request.version) final=\(request.isFinal) pending=\(pendingTranslations) reason=silenceNoSpeechBoundary")
                        #endif
                    }
                }
                await recover(error, paragraphID: paragraphID)
            }
        }
        await translationQueue.close()
    }

    private func asrStream(for audio: [Float]) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        #if DEBUG
        if let transcriptProvider = configuration.debugReplayTranscriptProvider {
            return AsyncThrowingStream { continuation in
                Task {
                    if let replaySpeech = await transcriptProvider.nextResult(languageCode: configuration.sourceLanguage.code) {
                        LiveDiagnostics.log("LIVE_TRANSLATE_ASR_REPLAY_TRANSCRIPT chars=\(replaySpeech.text.count)")
                        continuation.yield(.final(replaySpeech))
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: VTranslatorError.operationFailed("Debug replay transcript is exhausted."))
                    }
                }
            }
        }
        #endif
        return asrStreamWithFinalTimeout(audio)
    }

    private func asrStreamWithFinalTimeout(_ audio: [Float]) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let state = LiveASRStreamState()
            var streamTask: Task<Void, Never>?
            var timeoutTask: Task<Void, Never>?

            func finishOnce(throwing error: Error? = nil) {
                Task {
                    guard await state.markFinishedIfNeeded() else { return }
                    streamTask?.cancel()
                    timeoutTask?.cancel()
                    if let error {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                }
            }

            streamTask = Task { [pipeline, configuration] in
                do {
                    let eventStream = await MainActor.run {
                        pipeline.streamSpeechSegment(audio, source: configuration.sourceLanguage)
                    }
                    for try await event in eventStream {
                        guard !Task.isCancelled else { return }
                        if event.isFinal {
                            await state.markFinal()
                        }
                        continuation.yield(event)
                    }
                    finishOnce()
                } catch {
                    finishOnce(throwing: error)
                }
            }
            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled else { return }
                if await !state.hasSeenFinal() {
                    finishOnce(throwing: VTranslatorError.operationFailed("Live speech recognition timed out."))
                }
            }
        }
    }

    private func runTranslationTask() async {
        while !Task.isCancelled {
            guard let request = await translationQueue.next() else { break }
            guard await paragraphCoordinator.isLatestTranslationRequest(request) else {
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_SKIP_STALE paragraph=\(request.paragraphID) version=\(request.version) final=\(request.isFinal)")
                #endif
                continue
            }
            await emit(.translationStarted(paragraphID: request.paragraphID, version: request.version, mode: request.mode))
            #if DEBUG
            auditSession?.recordEvent(
                type: "translation_started",
                paragraphID: request.paragraphID,
                version: request.version,
                payload: [
                    "sourceText": request.currentText,
                    "isFinal": request.isFinal,
                    "mode": request.mode.rawValue
                ]
            )
            #endif
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_START paragraph=\(request.paragraphID) version=\(request.version) final=\(request.isFinal) mode=\(request.mode.rawValue) chars=\(request.currentText.count) context=\(request.context.count)")
            #endif
            let startedAt = Date()
            do {
                let translation = try await pipeline.translateLiveParagraph(request)
                _ = await acceptTranslation(translation, request: request, startedAt: startedAt)
            } catch {
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_ERROR paragraph=\(request.paragraphID) version=\(request.version) error=\(error.localizedDescription)")
                if configuration.debugAllowsReplayAssistedTranslation,
                   let replayProvider = configuration.debugReplayTranscriptProvider {
                    let translation = await replayProvider.assistedTranslation(for: request)
                    LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_REPLAY_ASSISTED paragraph=\(request.paragraphID) version=\(request.version) reason=\(error.localizedDescription)")
                    if await acceptTranslation(translation, request: request, startedAt: startedAt) {
                        continue
                    }
                }
                #endif
                #if DEBUG
                auditSession?.recordEvent(
                    type: "translation_error",
                    paragraphID: request.paragraphID,
                    version: request.version,
                    payload: ["error": error.localizedDescription]
                )
                #endif
                await recover(error, paragraphID: request.paragraphID)
            }
        }
        await speechOutputQueue.close()
    }

    private func acceptTranslation(
        _ translation: TranslationResult,
        request: LiveContextualTranslationRequest,
        startedAt: Date
    ) async -> Bool {
        let duration = Date().timeIntervalSince(startedAt)
        #if DEBUG
        let normalizedTranslation = Self.normalizedTranslationFingerprintInput(translation.translatedText)
        LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_DONE paragraph=\(request.paragraphID) version=\(request.version) final=\(request.isFinal) chars=\(translation.translatedText.count) empty=\(normalizedTranslation.isEmpty) fingerprint=\(Self.translationFingerprint(normalizedTranslation)) elapsed=\(String(format: "%.3f", duration)) provider=\(translation.provider.rawValue)")
        auditSession?.recordEvent(
            type: "translation_completed",
            paragraphID: request.paragraphID,
            version: request.version,
            payload: [
                "sourceText": request.currentText,
                "translatedText": translation.translatedText,
                "provider": translation.provider.rawValue,
                "isFinal": request.isFinal,
                "elapsedSeconds": duration
            ]
        )
        #endif
        let accepted = await paragraphCoordinator.acceptTranslation(
            request: request,
            translatedText: translation.translatedText,
            duration: duration
        )
        guard accepted else {
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_DROP_STALE paragraph=\(request.paragraphID) version=\(request.version) final=\(request.isFinal)")
            #endif
            return false
        }
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_TRANSLATION_ACCEPT paragraph=\(request.paragraphID) version=\(request.version) final=\(request.isFinal)")
        auditSession?.recordEvent(
            type: "translation_accepted",
            paragraphID: request.paragraphID,
            version: request.version,
            payload: [
                "sourceText": request.currentText,
                "translatedText": translation.translatedText,
                "provider": translation.provider.rawValue,
                "isFinal": request.isFinal,
                "elapsedSeconds": duration
            ]
        )
        #endif
        await emit(
            .translationUpdated(
                paragraphID: request.paragraphID,
                translatedText: translation.translatedText,
                version: request.version,
                isFinal: request.isFinal,
                provider: translation.provider,
                duration: duration
            )
        )
        await enqueueSpeechIfNeeded(
            text: translation.translatedText,
            paragraphID: request.paragraphID,
            isFinal: request.isFinal
        )
        if request.isFinal {
            await emit(.paragraphFinalized(paragraphID: request.paragraphID))
        }
        return true
    }

    private func transcribeWithTimeout(_ audio: [Float]) async throws -> SpeechRecognitionResult {
        try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var didResume = false
            var recognitionTask: Task<Void, Never>?
            var timeoutTask: Task<Void, Never>?

            func resumeOnce(_ result: Result<SpeechRecognitionResult, Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !didResume else { return }
                didResume = true
                recognitionTask?.cancel()
                timeoutTask?.cancel()
                switch result {
                case .success(let speech):
                    continuation.resume(returning: speech)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }

            recognitionTask = Task { [pipeline, configuration] in
                do {
                    let speech = try await pipeline.transcribeSpeechSegment(
                        audio,
                        source: configuration.sourceLanguage
                    )
                    resumeOnce(.success(speech))
                } catch {
                    resumeOnce(.failure(error))
                }
            }
            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled else { return }
                resumeOnce(.failure(VTranslatorError.operationFailed("Live speech recognition timed out.")))
            }
        }
    }

    private static func normalizedTranslationFingerprintInput(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace && !$0.isNewline }
    }

    private static func translationFingerprint(_ text: String) -> String {
        guard !text.isEmpty else { return "empty" }
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    private func enqueueSpeechIfNeeded(text: String, paragraphID: UUID, isFinal: Bool) async {
        guard configuration.autoSpeakTranslations,
              (configuration.outputMode.speaksTranslation || configuration.debugForceSpeakerTTS),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        guard let speechText = await speechDeltaTracker.nextSpeechText(
            paragraphID: paragraphID,
            translatedText: text,
            isFinal: isFinal
        ) else {
            return
        }
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_TTS_ENQUEUE paragraph=\(paragraphID) final=\(isFinal) chars=\(speechText.count)")
        #endif
        await speechOutputQueue.enqueue(LiveSpeechOutputItem(paragraphID: paragraphID, text: speechText))
    }

    private func speakNow(text: String, paragraphID: UUID) async {
        #if DEBUG
        let startedAt = Date()
        LiveDiagnostics.log("LIVE_TRANSLATE_TTS_START paragraph=\(paragraphID) destination=\(configuration.speechOutputDestination.rawValue) chars=\(text.count) tier=\(configuration.liveTTSCapability?.tier.rawValue ?? "unknown") firstChunk=\(configuration.liveTTSCapability?.reportsFirstAudioChunk == true)")
        #endif
        await emit(.speechStarted(paragraphID: paragraphID))
        await MainActor.run {
            pipeline.speakLiveTranslation(
                text,
                language: configuration.targetLanguage,
                outputDestination: configuration.speechOutputDestination
            )
        }
        await waitForSpeechOutputToFinish()
        if configuration.speechOutputDestination != .headphonesPreferred {
            try? await Task.sleep(nanoseconds: configuration.speakerCapturePauseNanoseconds)
        }
        await emit(.speechFinished(paragraphID: paragraphID))
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_TTS_FINISH paragraph=\(paragraphID) elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
        #endif
    }

    private func waitForSpeechOutputToFinish() async {
        let pollNanoseconds: UInt64 = 100_000_000
        var elapsed: UInt64 = 0
        var sawActiveOutput = false
        while !Task.isCancelled {
            let isActive = await MainActor.run {
                pipeline.speechOutput.isGenerating || pipeline.speechOutput.isSpeaking
            }
            if isActive {
                sawActiveOutput = true
            } else if sawActiveOutput || elapsed >= configuration.speechOutputStartGraceNanoseconds {
                return
            }
            if elapsed >= configuration.speechOutputTimeoutNanoseconds {
                #if DEBUG
                LiveDiagnostics.log("LIVE_TRANSLATE_TTS_WAIT_TIMEOUT elapsed=\(Double(elapsed) / 1_000_000_000)")
                #endif
                return
            }
            try? await Task.sleep(nanoseconds: pollNanoseconds)
            elapsed += pollNanoseconds
        }
    }

    private static func latestTranslationRequestsByParagraph(
        _ requests: [LiveContextualTranslationRequest]
    ) -> [LiveContextualTranslationRequest] {
        var latestByParagraph: [UUID: LiveContextualTranslationRequest] = [:]
        var order: [UUID] = []
        for request in requests {
            if latestByParagraph[request.paragraphID] == nil {
                order.append(request.paragraphID)
            }
            if let existing = latestByParagraph[request.paragraphID],
               existing.version > request.version {
                continue
            }
            latestByParagraph[request.paragraphID] = request
        }
        return order.compactMap { latestByParagraph[$0] }
    }

    static func shouldAcceptSpeechResult(
        _ speech: SpeechRecognitionResult,
        segment: LiveSpeechSegment,
        sourceLanguage: AppLanguage
    ) -> Bool {
        let text = speech.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        guard !isLikelyCrossLanguageFillerHallucination(text, sourceLanguage: sourceLanguage) else {
            return false
        }
        guard !isLikelyWrongLanguageTranslation(text, sourceLanguage: sourceLanguage) else {
            return false
        }
        guard !isLikelyRepeatedTokenHallucination(text) else {
            return false
        }
        guard !isLikelyRepeatedPhraseHallucination(text) else {
            return false
        }
        guard segment.voicedSamples < 16_000 || text.count <= 6 else { return true }
        if let confidence = speech.confidence, confidence >= 0.28 {
            return true
        }
        let scalarCount = text.unicodeScalars.filter {
            CharacterSet.letters.union(.decimalDigits).contains($0)
        }.count
        let punctuationCount = text.unicodeScalars.filter {
            CharacterSet.punctuationCharacters.contains($0)
        }.count
        let repeatedPunctuation = punctuationCount >= max(2, scalarCount)
        let shortLowConfidence = text.count <= 4 && (speech.confidence ?? 0) < 0.18
        let mostlyFillers = ["h", "hm", "uh", "um", "ah", "la", "na", "哦", "啊", "嗯"].contains(text.lowercased())
        return !(repeatedPunctuation || shortLowConfidence || mostlyFillers)
    }

    static func novelSpeechText(
        _ currentText: String,
        comparedTo previousText: String
    ) -> String {
        let current = words(in: currentText)
        let previous = words(in: previousText)
        guard !current.isEmpty else { return "" }
        guard !previous.isEmpty else {
            return currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let maximumOverlap = min(min(current.count, previous.count), 16)
        var overlapCount = 0
        if maximumOverlap > 0 {
            for count in stride(from: maximumOverlap, through: 1, by: -1) {
                if Array(previous.suffix(count)) == Array(current.prefix(count)) {
                    overlapCount = count
                    break
                }
            }
        }
        if overlapCount == current.count {
            return ""
        }

        let novelWords = current.dropFirst(overlapCount)
        if novelWords.count <= 3 {
            let normalizedNovel = novelWords.joined(separator: " ")
            let recentWords = previous.suffix(24).joined(separator: " ")
            if recentWords.contains(normalizedNovel) {
                return ""
            }
        }
        guard overlapCount > 0 else {
            return currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return droppingLeadingWords(overlapCount, from: currentText)
    }

    private static func appendRollingSpeechText(
        _ previousText: String,
        _ novelText: String
    ) -> String {
        let combined = [previousText, novelText]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return words(in: combined).suffix(64).joined(separator: " ")
    }

    private static func words(in text: String) -> [String] {
        text
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private static func droppingLeadingWords(
        _ count: Int,
        from text: String
    ) -> String {
        guard count > 0 else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let pattern = #"\p{L}[\p{L}\p{N}]*|\p{N}+"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        let matches = expression.matches(in: text, range: range)
        guard matches.count > count,
              let start = Range(matches[count].range, in: text)?.lowerBound else {
            return ""
        }
        return String(text[start...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isLikelyRepeatedTokenHallucination(_ text: String) -> Bool {
        let tokens = text
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map { String($0) }
        guard tokens.count >= 8 else { return false }

        var counts: [String: Int] = [:]
        var longestRun = 1
        var currentRun = 1
        var previous: String?
        for token in tokens {
            counts[token, default: 0] += 1
            if token == previous {
                currentRun += 1
                longestRun = max(longestRun, currentRun)
            } else {
                currentRun = 1
            }
            previous = token
        }

        let dominantCount = counts.values.max() ?? 0
        let dominantRatio = Double(dominantCount) / Double(tokens.count)
        if longestRun >= 5, dominantRatio >= 0.45 {
            return true
        }
        return tokens.count >= 12 && dominantRatio >= 0.60
    }

    private static func isLikelyRepeatedPhraseHallucination(_ text: String) -> Bool {
        let tokens = text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        guard tokens.count >= 12 else { return false }

        for ngramSize in 3...8 where tokens.count >= ngramSize * 2 {
            var counts: [String: Int] = [:]
            var longestRun = 1
            var currentRun = 1
            var previous: String?
            for index in 0...(tokens.count - ngramSize) {
                let phrase = tokens[index..<(index + ngramSize)].joined(separator: " ")
                counts[phrase, default: 0] += 1
                if phrase == previous {
                    currentRun += 1
                    longestRun = max(longestRun, currentRun)
                } else {
                    currentRun = 1
                }
                previous = phrase
            }

            let repeatedCount = counts.values.max() ?? 0
            let repeatedCoverage = Double(repeatedCount * ngramSize) / Double(tokens.count)
            if longestRun >= 2, repeatedCoverage >= 0.45 {
                return true
            }
            if repeatedCount >= 3, repeatedCoverage >= 0.55 {
                return true
            }
        }
        return false
    }

    private static func isLikelyCrossLanguageFillerHallucination(
        _ text: String,
        sourceLanguage: AppLanguage
    ) -> Bool {
        guard requiresNativeScriptForShortLiveASR(sourceLanguage.code) else { return false }

        let scalars = text.unicodeScalars
        let letterScalars = scalars.filter { CharacterSet.letters.contains($0) }
        guard !letterScalars.isEmpty else { return false }

        let nativeScalarCount = letterScalars.filter { isExpectedNativeScript($0, sourceLanguageCode: sourceLanguage.code) }.count
        guard nativeScalarCount == 0 else { return false }

        let latinScalarCount = letterScalars.filter { scalar in
            (0x0041...0x005A).contains(scalar.value) || (0x0061...0x007A).contains(scalar.value)
        }.count
        guard Double(latinScalarCount) / Double(letterScalars.count) >= 0.85 else { return false }

        let tokens = text
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        guard !tokens.isEmpty, tokens.count <= 10 else { return false }

        let fillerTokens: Set<String> = [
            "ah", "aha", "amen", "hello", "hey", "hm", "hmm", "huh",
            "la", "na", "no", "oh", "okay", "ok", "thank", "thanks",
            "uh", "um", "yeah", "yes", "you"
        ]
        let fillerCount = tokens.filter { fillerTokens.contains($0) }.count
        return Double(fillerCount) / Double(tokens.count) >= 0.55
    }

    private static func requiresNativeScriptForShortLiveASR(_ languageCode: String) -> Bool {
        switch EngineCapabilityMatrix.normalizedLanguageCode(languageCode) {
        case "ko", "ja", "zh", "zh-hant", "th":
            return true
        default:
            return false
        }
    }

    private static func isLikelyWrongLanguageTranslation(
        _ text: String,
        sourceLanguage: AppLanguage
    ) -> Bool {
        switch EngineCapabilityMatrix.normalizedLanguageCode(sourceLanguage.code) {
        case "vi":
            return isLikelyEnglishInsteadOfVietnamese(text)
        default:
            return false
        }
    }

    private static func isLikelyEnglishInsteadOfVietnamese(_ text: String) -> Bool {
        if ScreenVietnameseTextHints.isLikelyVietnamese(text) {
            return false
        }

        let normalized = text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "vi_VN"))
            .lowercased()
        let tokens = normalized
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        guard tokens.count >= 4 else { return false }

        let latinLetterCount = normalized.unicodeScalars.filter {
            (0x0041...0x005A).contains($0.value) || (0x0061...0x007A).contains($0.value)
        }.count
        let letterCount = normalized.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount > 0, Double(latinLetterCount) / Double(letterCount) >= 0.90 else {
            return false
        }

        let englishFunctionWords: Set<String> = [
            "a", "about", "after", "all", "also", "am", "an", "and", "are",
            "as", "at", "be", "because", "but", "by", "can", "could", "do",
            "does", "for", "from", "get", "go", "had", "has", "have", "he",
            "her", "here", "him", "his", "how", "i", "if", "in", "is", "it",
            "just", "like", "me", "my", "not", "of", "on", "one", "or", "our",
            "out", "people", "said", "she", "so", "that", "the", "their",
            "there", "they", "this", "to", "up", "was", "we", "were", "what",
            "when", "with", "would", "you", "your"
        ]
        let englishHits = tokens.filter { englishFunctionWords.contains($0) }.count
        let englishRatio = Double(englishHits) / Double(tokens.count)
        return englishHits >= 3 && englishRatio >= 0.30
    }

    private static func isExpectedNativeScript(_ scalar: UnicodeScalar, sourceLanguageCode: String) -> Bool {
        let value = scalar.value
        switch EngineCapabilityMatrix.normalizedLanguageCode(sourceLanguageCode) {
        case "ko":
            return (0xAC00...0xD7AF).contains(value) || (0x1100...0x11FF).contains(value) || (0x3130...0x318F).contains(value)
        case "ja":
            return (0x3040...0x30FF).contains(value) || (0x4E00...0x9FFF).contains(value)
        case "zh", "zh-hant":
            return (0x4E00...0x9FFF).contains(value)
        case "th":
            return (0x0E00...0x0E7F).contains(value)
        default:
            return true
        }
    }

    private func recover(_ error: Error, paragraphID: UUID?) async {
        if shouldBlockAfterSegmentFailure(error) {
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_RECOVER_BLOCK paragraph=\(paragraphID?.uuidString ?? "nil") error=\(error.localizedDescription)")
            #endif
            await emit(
                .blocked(
                    LiveTranslatePreflightIssue(
                        kind: blockingKind(for: error),
                        message: error.localizedDescription,
                        actionTitle: "Open Settings"
                    ),
                    paragraphID: paragraphID
                )
            )
            stop()
            return
        }
        if shouldHideRecoverableSpeechMiss(error) {
            await emit(.recoverableNotice("", paragraphID: paragraphID))
            return
        }
        await emit(.recoverableNotice(error.localizedDescription, paragraphID: paragraphID))
    }

    private func blockWithInputError(_ error: Error) async {
        await emit(
            .blocked(
                LiveTranslatePreflightIssue(
                    kind: .microphonePermission,
                    message: error.localizedDescription,
                    actionTitle: "Open Settings"
                ),
                paragraphID: nil
            )
        )
        stop()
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

    private func emit(_ event: LiveTranslateSessionEvent) async {
        await MainActor.run {
            eventHandler(event)
        }
    }
}
