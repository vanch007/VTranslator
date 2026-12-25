import Foundation
import AVFoundation

#if DEBUG
public final class LiveAudioReplayRecorder: LiveAudioRecording {
    public static let replayDirectoryName = "LiveTranslateReplay"
    public static let replayFilename = "replay.wav"
    public static let replayTranscriptFilename = "replay-transcript.txt"

    public var onAudioBufferAvailable: (([Float]) -> Void)?

    private let fileURL: URL
    private let playbackSpeed: Double
    private let chunkSamples: Int
    private let maxDurationSeconds: Double?
    private let queue = DispatchQueue(label: "com.vanch.VTranslator.LiveAudioReplayRecorder")
    private var shouldStop = false
    private var isRecording = false

    public init(
        fileURL: URL,
        playbackSpeed: Double = 1,
        chunkSamples: Int = 1_024,
        maxDurationSeconds: Double? = 180
    ) {
        self.fileURL = fileURL
        self.playbackSpeed = max(0.1, playbackSpeed)
        self.chunkSamples = max(128, chunkSamples)
        self.maxDurationSeconds = maxDurationSeconds
    }

    public func startRecording() throws {
        guard !isRecording else { return }
        let samples = try Self.load16kMonoPCM(from: fileURL, maxDurationSeconds: maxDurationSeconds)
        guard !samples.isEmpty else { throw VTranslatorError.noSpeechDetected }
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_RECORDER_START samples=\(samples.count) seconds=\(String(format: "%.3f", Double(samples.count) / 16_000.0)) speed=\(playbackSpeed)")
        #endif

        shouldStop = false
        isRecording = true
        let speed = playbackSpeed
        let chunkSize = chunkSamples

        queue.async { [weak self] in
            var offset = 0
            var emitted = 0
            while offset < samples.count {
                guard let self, !self.shouldStop else { break }
                let end = min(samples.count, offset + chunkSize)
                let chunk = Array(samples[offset..<end])
                emitted += 1
                #if DEBUG
                if emitted == 1 || emitted % 50 == 0 {
                    LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_RECORDER_BUFFER count=\(emitted) offset=\(offset) samples=\(chunk.count)")
                }
                #endif
                self.onAudioBufferAvailable?(chunk)
                #if DEBUG
                if emitted == 1 || emitted % 50 == 0 {
                    LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_RECORDER_BUFFER_DELIVERED count=\(emitted)")
                }
                #endif
                offset = end
                Thread.sleep(forTimeInterval: (Double(chunk.count) / 16_000.0) / speed)
            }
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_RECORDER_FINISH emitted=\(emitted) stopped=\(self?.shouldStop == true)")
            #endif
            self?.isRecording = false
        }
    }

    public func stopRecording() {
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_RECORDER_STOP")
        #endif
        shouldStop = true
        isRecording = false
    }

    public static var defaultReplayURL: URL {
        documentsDirectory
            .appendingPathComponent(replayDirectoryName, isDirectory: true)
            .appendingPathComponent(replayFilename)
    }

    public static var defaultReplayTranscriptURL: URL {
        documentsDirectory
            .appendingPathComponent(replayDirectoryName, isDirectory: true)
            .appendingPathComponent(replayTranscriptFilename)
    }

    public static var availableReplayURL: URL? {
        if FileManager.default.fileExists(atPath: defaultReplayURL.path) {
            return defaultReplayURL
        }
        let legacyFlatURL = documentsDirectory.appendingPathComponent(replayDirectoryName)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: legacyFlatURL.path, isDirectory: &isDirectory),
           !isDirectory.boolValue {
            return legacyFlatURL
        }
        return nil
    }

    public static var defaultReplayFileExists: Bool {
        availableReplayURL != nil
    }

    public static func load16kMonoPCM(from url: URL, maxDurationSeconds: Double? = nil) throws -> [Float] {
        let audioFile = try AVAudioFile(
            forReading: url,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        if Int(audioFile.processingFormat.sampleRate.rounded()) == 16_000,
           audioFile.processingFormat.channelCount == 1 {
            guard let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: audioFile.processingFormat,
                frameCapacity: AVAudioFrameCount(audioFile.length)
            ) else {
                throw VTranslatorError.operationFailed("Unable to read replay audio.")
            }
            try audioFile.read(into: inputBuffer)
            guard let channelData = inputBuffer.floatChannelData?[0] else { return [] }
            let available = Int(inputBuffer.frameLength)
            let requestedFrames = maxDurationSeconds.map { max(1, Int($0 * 16_000)) }
            let count = requestedFrames.map { min($0, available) } ?? available
            return Array(UnsafeBufferPointer(start: channelData, count: count))
        }

        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: audioFile.processingFormat,
            frameCapacity: AVAudioFrameCount(audioFile.length)
        ) else {
            throw VTranslatorError.operationFailed("Unable to read replay audio.")
        }
        try audioFile.read(into: inputBuffer)

        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            throw VTranslatorError.operationFailed("Unable to prepare replay audio format.")
        }

        guard let converter = AVAudioConverter(from: audioFile.processingFormat, to: outputFormat) else {
            throw VTranslatorError.operationFailed("Unable to convert replay audio.")
        }

        let requestedFrames = maxDurationSeconds.map { max(1, Int($0 * outputFormat.sampleRate)) }
        let outputCapacity = AVAudioFrameCount(
            ceil(Double(inputBuffer.frameLength) * outputFormat.sampleRate / audioFile.processingFormat.sampleRate)
        ) + 1
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputCapacity) else {
            throw VTranslatorError.operationFailed("Unable to allocate replay audio buffer.")
        }

        var didProvideInput = false
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            guard !didProvideInput else {
                outStatus.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        var conversionError: NSError?
        converter.convert(to: outputBuffer, error: &conversionError, withInputFrom: inputBlock)
        if let conversionError {
            throw conversionError
        }

        guard let channelData = outputBuffer.floatChannelData?[0] else { return [] }
        let available = Int(outputBuffer.frameLength)
        let count = requestedFrames.map { min($0, available) } ?? available
        return Array(UnsafeBufferPointer(start: channelData, count: count))
    }

    private static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
}

public final class LiveReplayAudioInputSource: LiveAudioInputSource {
    private let fileURL: URL
    private let playbackSpeed: Double
    private let chunkSamples: Int
    private let maxDurationSeconds: Double?
    private var task: Task<Void, Never>?
    private var continuation: AsyncThrowingStream<[Float], Error>.Continuation?

    public init(
        fileURL: URL,
        playbackSpeed: Double = 1,
        chunkSamples: Int = 1_024,
        maxDurationSeconds: Double? = 180
    ) {
        self.fileURL = fileURL
        self.playbackSpeed = max(0.1, playbackSpeed)
        self.chunkSamples = max(128, chunkSamples)
        self.maxDurationSeconds = maxDurationSeconds
    }

    public func stream() -> AsyncThrowingStream<[Float], Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(512)) { continuation in
            self.continuation = continuation
            task?.cancel()
            task = Task { [fileURL, playbackSpeed, chunkSamples, maxDurationSeconds] in
                do {
                    let samples = try LiveAudioReplayRecorder.load16kMonoPCM(
                        from: fileURL,
                        maxDurationSeconds: maxDurationSeconds
                    )
                    guard !samples.isEmpty else { throw VTranslatorError.noSpeechDetected }
                    LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_SOURCE_START samples=\(samples.count) seconds=\(String(format: "%.3f", Double(samples.count) / 16_000.0)) speed=\(playbackSpeed) pacing=wall-clock")

                    var offset = 0
                    var emitted = 0
                    let chunkDuration = Double(chunkSamples) / 16_000.0 / max(playbackSpeed, 0.1)
                    while offset < samples.count, !Task.isCancelled {
                        let end = min(samples.count, offset + chunkSamples)
                        let chunk = Array(samples[offset..<end])
                        emitted += 1
                        if emitted == 1 || emitted % 50 == 0 {
                            LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_SOURCE_BUFFER count=\(emitted) offset=\(offset) samples=\(chunk.count)")
                        }
                        let yieldResult = continuation.yield(chunk)
                        if emitted == 1 || emitted % 50 == 0 {
                            LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_SOURCE_DELIVERED count=\(emitted) result=\(yieldResult)")
                            LiveDiagnostics.log("LIVE_TRANSLATE_AUDIO_BUFFER count=\(emitted) samples=\(chunk.count)")
                        }
                        offset = end
                        if offset < samples.count {
                            let nanoseconds = UInt64(chunkDuration * 1_000_000_000)
                            try? await Task.sleep(nanoseconds: nanoseconds)
                        }
                    }

                    LiveDiagnostics.log("LIVE_TRANSLATE_AUDIO_BUFFER count=\(emitted) samples=0")
                    LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_SOURCE_FINISH emitted=\(emitted) cancelled=\(Task.isCancelled)")
                    continuation.finish()
                } catch {
                    LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_SOURCE_ERROR error=\(error.localizedDescription)")
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { [weak self] _ in
                LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_SOURCE_TERMINATED")
                self?.stop()
            }
        }
    }

    public func stop() {
        LiveDiagnostics.log("LIVE_TRANSLATE_REPLAY_SOURCE_STOP")
        task?.cancel()
        task = nil
        let activeContinuation = continuation
        continuation = nil
        activeContinuation?.finish()
    }
}
#endif

public actor LiveReplayTranscriptProvider {
    private static let replayDirectoryName = "LiveTranslateReplay"
    private static let replayTranscriptFilename = "replay-transcript.txt"

    private var segments: [String]
    private var index = 0

    public init(text: String) {
        self.segments = Self.makeSegments(from: text)
    }

    public static func defaultProviderIfAvailable() -> LiveReplayTranscriptProvider? {
        guard let text = try? String(contentsOf: defaultReplayTranscriptURL, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return LiveReplayTranscriptProvider(text: text)
    }

    public func nextResult(languageCode: String) -> SpeechRecognitionResult? {
        guard index < segments.count else { return nil }
        let text = segments[index]
        index += 1
        return SpeechRecognitionResult(
            text: text,
            languageCode: languageCode,
            provider: .appleSpeech,
            confidence: 1
        )
    }

    public func assistedTranslation(for request: LiveContextualTranslationRequest) -> TranslationResult {
        TranslationResult(
            sourceText: request.currentText,
            translatedText: Self.assistedTranslationNotice(for: request),
            sourceLanguage: request.sourceLanguage,
            targetLanguage: request.targetLanguage,
            provider: .debugReplay
        )
    }

    private static func assistedTranslationNotice(for request: LiveContextualTranslationRequest) -> String {
        switch request.targetLanguage.code {
        case "zh":
            return "（回放辅助，真实翻译待验证）已捕获\(request.sourceLanguage.name)片段，真实\(request.targetLanguage.name)翻译需要真机后端通过。"
        default:
            return "[Replay assisted, real translation pending] Captured \(request.sourceLanguage.name) speech. Validate the real \(request.targetLanguage.name) translation on a production backend."
        }
    }

    private static func makeSegments(from text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        var segments: [String] = []
        var current = ""
        for token in normalized.split(separator: " ") {
            current = current.isEmpty ? String(token) : "\(current) \(token)"
            let shouldBreak = current.count >= 96 || current.last.map { ".!?。！？".contains($0) } == true
            if shouldBreak {
                segments.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            segments.append(current)
        }
        return segments
    }

    private static var defaultReplayTranscriptURL: URL {
        documentsDirectory
            .appendingPathComponent(replayDirectoryName, isDirectory: true)
            .appendingPathComponent(replayTranscriptFilename)
    }

    private static var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
}
