import CrispASRRuntime
import Foundation
import MLX

public actor WhisperRecognizer {
    public struct StreamingSpeechRecognitionEvent: Equatable {
        public let result: SpeechRecognitionResult
        public let isFinal: Bool

        public init(result: SpeechRecognitionResult, isFinal: Bool) {
            self.result = result
            self.isFinal = isFinal
        }
    }

    private var session: CrispASRSession?
    private var loadedKey: String?

    public init() {}

    /// Compatibility entrypoint for callers that pass a repository identifier.
    public func loadModel(repo: String) async throws {
        guard session == nil || loadedKey != repo else { return }
        throw VTranslatorError.backendUnavailable("Load the local CrispASR directory for \(repo) instead.")
    }

    /// Loads the local GGUF speech model directory into CrispASR.
    public func loadModel(from path: URL) async throws {
        let key = path.standardizedFileURL.path
        guard session == nil || loadedKey != key else { return }
        let repo = path.lastPathComponent.replacingOccurrences(of: "__", with: "/")
        guard ModelManager.whisperModel(repo: repo) != nil else {
            throw VTranslatorError.backendUnavailable("Unknown or retired speech model")
        }
        guard let ggufURL = ModelManager.ggufModelFileURL(in: path, repo: repo) else {
            throw VTranslatorError.modelMissing("GGUF model file in \(path.lastPathComponent)")
        }
        session?.close()
        session = nil
        loadedKey = nil
        session = try CrispASRSession(
            modelPath: ggufURL.path,
            threads: 4,
            preferMetal: true,
            enableWordTimestamps: false
        )
        loadedKey = key
    }

    /// Transcribe a 16kHz mono PCM float buffer.
    public func transcribe(audioBuffer: [Float], languageCode: String? = nil) async throws -> SpeechRecognitionResult {
        guard let session else {
            throw VTranslatorError.modelMissing("Speech recognition model")
        }
        guard !audioBuffer.isEmpty else {
            throw VTranslatorError.noSpeechDetected
        }
        return try Self.transcribeCrispASR(
            session: session,
            pcm: audioBuffer,
            languageCode: languageCode
        )
    }

    public func streamTranscription(
        audioBuffer: [Float],
        languageCode: String? = nil,
        chunkMs: Int = 480
    ) throws -> AsyncThrowingStream<StreamingSpeechRecognitionEvent, Error> {
        _ = chunkMs
        guard let session else {
            throw VTranslatorError.modelMissing("Speech recognition model")
        }
        guard !audioBuffer.isEmpty else {
            throw VTranslatorError.noSpeechDetected
        }
        return Self.makeCrispASRStream(
            session: session,
            audioBuffer: audioBuffer,
            languageCode: languageCode
        )
    }

    public func streamTranscription(
        from path: URL,
        audioBuffer: [Float],
        languageCode: String? = nil,
        chunkMs: Int = 480
    ) async throws -> AsyncThrowingStream<StreamingSpeechRecognitionEvent, Error> {
        _ = chunkMs
        try await loadModel(from: path)
        return try streamTranscription(audioBuffer: audioBuffer, languageCode: languageCode, chunkMs: chunkMs)
    }

    public func unloadModel() async {
        session?.close()
        session = nil
        loadedKey = nil
    }

    func unloadModel(using access: MLXRuntime.ExclusiveAccess) {
        _ = access
        session?.close()
        session = nil
        loadedKey = nil
        Memory.clearCache()
    }

    private static func transcribeCrispASR(
        session: CrispASRSession,
        pcm: [Float],
        languageCode: String?
    ) throws -> SpeechRecognitionResult {
        let hint = languageCode.map { EngineCapabilityMatrix.normalizedLanguageCode($0) }
        let output = try session.transcribe(pcm: pcm, languageCode: hint, wordTimestamps: false)
        let sanitized = sanitizeQwenTranscript(output.text, forcedLanguage: hint)
        guard !sanitized.isEmpty else {
            throw VTranslatorError.noSpeechDetected
        }
        let segments = output.segments.map {
            SpeechRecognitionSegment(
                start: $0.startSeconds,
                end: $0.endSeconds,
                speakerLabel: $0.speaker,
                text: $0.text
            )
        }
        return SpeechRecognitionResult(
            text: sanitized,
            languageCode: output.languageCode ?? hint,
            provider: .crispASRSpeech,
            confidence: nil,
            segments: segments
        )
    }

    private static func makeCrispASRStream(
        session: CrispASRSession,
        audioBuffer: [Float],
        languageCode: String?
    ) -> AsyncThrowingStream<StreamingSpeechRecognitionEvent, Error> {
        let hint = languageCode.map { EngineCapabilityMatrix.normalizedLanguageCode($0) }
        return AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    var lastPartial = ""
                    let output = try session.transcribe(
                        pcm: audioBuffer,
                        languageCode: hint,
                        wordTimestamps: false
                    ) { partial in
                        let cleaned = sanitizeQwenTranscript(partial, forcedLanguage: hint)
                        guard !cleaned.isEmpty, cleaned != lastPartial else { return }
                        lastPartial = cleaned
                        continuation.yield(
                            StreamingSpeechRecognitionEvent(
                                result: SpeechRecognitionResult(
                                    text: cleaned,
                                    languageCode: hint,
                                    provider: .crispASRSpeech,
                                    confidence: nil
                                ),
                                isFinal: false
                            )
                        )
                    }
                    try Task.checkCancellation()
                    let finalText = sanitizeQwenTranscript(output.text, forcedLanguage: hint)
                    guard !finalText.isEmpty else {
                        throw VTranslatorError.noSpeechDetected
                    }
                    let segments = output.segments.map {
                        SpeechRecognitionSegment(
                            start: $0.startSeconds,
                            end: $0.endSeconds,
                            speakerLabel: $0.speaker,
                            text: $0.text
                        )
                    }
                    continuation.yield(
                        StreamingSpeechRecognitionEvent(
                            result: SpeechRecognitionResult(
                                text: finalText,
                                languageCode: output.languageCode ?? hint,
                                provider: .crispASRSpeech,
                                confidence: nil,
                                segments: segments
                            ),
                            isFinal: true
                        )
                    )
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func sanitizeQwenTranscript(_ text: String, forcedLanguage: String?) -> String {
        var sanitized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let barIndex = sanitized.firstIndex(of: "|") {
            sanitized = String(sanitized[..<barIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let markerRange = sanitized.range(of: "<asr_text>", options: .caseInsensitive) {
            sanitized = String(sanitized[markerRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        sanitized = sanitized.trimmingCharacters(
            in: CharacterSet.whitespacesAndNewlines.union(
                CharacterSet(charactersIn: "\u{0060}~")
            )
        )

        if let language = forcedLanguage?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !language.isEmpty {
            let bareControlText = "language \(language)"
            let lowercased = sanitized.lowercased()
            if sanitized.caseInsensitiveCompare(bareControlText) == .orderedSame
                || lowercased == "language"
                || (lowercased.hasPrefix("language ") && sanitized.split(separator: " ").count <= 3) {
                return ""
            }
        }
        return normalizeChineseSpacing(sanitized)
    }

    private static func normalizeChineseSpacing(_ text: String) -> String {
        var result = ""
        var previousWasCJK = false
        var pendingSpaces = ""

        for char in text {
            let isCurrentCJK = isCJKCharacter(char)
            if char.isWhitespace {
                pendingSpaces.append(char)
            } else {
                if !pendingSpaces.isEmpty {
                    if !(previousWasCJK && isCurrentCJK) {
                        result.append(pendingSpaces)
                    }
                    pendingSpaces.removeAll(keepingCapacity: true)
                }
                result.append(char)
                previousWasCJK = isCurrentCJK
            }
        }
        return result
    }

    private static func isCJKCharacter(_ char: Character) -> Bool {
        guard let scalar = char.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x4E00...0x9FFF,
             0x3400...0x4DBF,
             0x20000...0x2A6DF,
             0x3000...0x303F,
             0xFF01...0xFF5E:
            return true
        default:
            return false
        }
    }
}
