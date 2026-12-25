import AVFoundation
import Foundation
import MLXAudioCore
import PiperNativeRuntime

public struct PiperGeneratedAudio: Sendable {
    public let url: URL
    public let frames: Int
    public let sampleRate: Int
    public let firstChunkSeconds: TimeInterval
    public let totalGenerationSeconds: TimeInterval
    public let chunks: Int

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(frames) / Double(sampleRate)
    }
}

private final class PiperSessionCache: @unchecked Sendable {
    static let shared = PiperSessionCache()

    private let maxSessions = 2
    private let lock = NSLock()
    private var sessions: [String: PiperNativeRuntime.Session] = [:]
    private var sessionOrder: [String] = []

    func session(for voice: PiperNativeVoice) throws -> PiperNativeRuntime.Session {
        let key = Self.key(for: voice)
        lock.lock()
        if let existing = sessions[key] {
            touch(key)
            lock.unlock()
            return existing
        }
        lock.unlock()

        let created = try PiperNativeRuntime.Session(voice: voice)

        lock.lock()
        if let existing = sessions[key] {
            touch(key)
            lock.unlock()
            return existing
        }
        sessions[key] = created
        sessionOrder.append(key)
        evictIfNeeded()
        lock.unlock()
        return created
    }

    func removeAll() {
        lock.lock()
        sessions.removeAll()
        sessionOrder.removeAll()
        lock.unlock()
    }

    private func touch(_ key: String) {
        sessionOrder.removeAll { $0 == key }
        sessionOrder.append(key)
    }

    private func evictIfNeeded() {
        while sessions.count > maxSessions, let evicted = sessionOrder.first {
            sessionOrder.removeFirst()
            sessions.removeValue(forKey: evicted)
        }
    }

    private static func key(for voice: PiperNativeVoice) -> String {
        [
            voice.modelURL.path,
            voice.configURL.path,
            voice.espeakDataURL?.path ?? "",
            voice.phonemeMode,
            String(voice.sampleRate)
        ].joined(separator: "\u{1f}")
    }
}

public enum PiperTTSService {
    public static let defaultLengthScale: Float = 0.80

    public static func clearSessionCache() {
        PiperSessionCache.shared.removeAll()
    }

    public static func prewarm(
        languageCode: String,
        modelDirectory: URL,
        voice: PiperVoiceDefinition? = nil
    ) throws {
        let resolvedVoice = try voice ?? readyVoice(languageCode: languageCode, modelDirectory: modelDirectory)
        let nativeVoice = try nativeVoice(for: resolvedVoice, modelDirectory: modelDirectory)
        _ = try PiperSessionCache.shared.session(for: nativeVoice)
    }

    public static func audioStream(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        voice: PiperVoiceDefinition? = nil,
        lengthScale: Float = defaultLengthScale,
        onFirstChunk: (@Sendable (PiperNativeGenerationMetrics) -> Void)? = nil,
        onComplete: (@Sendable (PiperNativeGenerationMetrics) -> Void)? = nil
    ) throws -> AsyncThrowingStream<AVAudioPCMBuffer, Error> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AsyncThrowingStream { continuation in
                continuation.finish()
            }
        }
        if let voice {
            guard voice.isReady(root: modelDirectory) else {
                throw VTranslatorError.modelMissing(voice.displayName)
            }
            let nativeVoice = try nativeVoice(for: voice, modelDirectory: modelDirectory)
            let segments = synthesisSubsegments(
                for: MixedTTSTextSegment(text: trimmed, languageCode: languageCode),
                voice: voice
            )
            return try audioStream(
                preparedSegments: segments.map { ($0, try PiperSessionCache.shared.session(for: nativeVoice)) },
                lengthScale: lengthScale,
                onFirstChunk: onFirstChunk,
                onComplete: onComplete
            )
        }
        let segments = MixedTTSTextSegmenter.segments(for: trimmed, baseLanguageCode: languageCode)
        let preparedSegments = try segments.flatMap { segment -> [(MixedTTSTextSegment, PiperNativeRuntime.Session)] in
            let voice = try readyVoice(languageCode: segment.languageCode, modelDirectory: modelDirectory)
            let nativeVoice = try nativeVoice(for: voice, modelDirectory: modelDirectory)
            let session = try PiperSessionCache.shared.session(for: nativeVoice)
            return synthesisSubsegments(for: segment, voice: voice).map { ($0, session) }
        }

        return audioStream(
            preparedSegments: preparedSegments,
            lengthScale: lengthScale,
            onFirstChunk: onFirstChunk,
            onComplete: onComplete
        )
    }

    private static func audioStream(
        preparedSegments: [(MixedTTSTextSegment, PiperNativeRuntime.Session)],
        lengthScale: Float,
        onFirstChunk: (@Sendable (PiperNativeGenerationMetrics) -> Void)?,
        onComplete: (@Sendable (PiperNativeGenerationMetrics) -> Void)?
    ) -> AsyncThrowingStream<AVAudioPCMBuffer, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    for (index, item) in preparedSegments.enumerated() {
                        try Task.checkCancellation()
                        let isFirstSegment = index == 0
                        let isLastSegment = index == preparedSegments.count - 1
                        let stream = item.1.audioStream(
                            text: item.0.text,
                            lengthScale: lengthScale,
                            onFirstChunk: isFirstSegment ? onFirstChunk : nil,
                            onComplete: isLastSegment ? onComplete : nil
                        )

                        for try await buffer in stream {
                            continuation.yield(buffer)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public static func generateToWAV(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        voice: PiperVoiceDefinition? = nil,
        lengthScale: Float = defaultLengthScale
    ) async throws -> PiperGeneratedAudio {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return PiperGeneratedAudio(
                url: FileManager.default.temporaryDirectory,
                frames: 0,
                sampleRate: 0,
                firstChunkSeconds: 0,
                totalGenerationSeconds: 0,
                chunks: 0
            )
        }
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtranslator-piper-\(UUID().uuidString)")
            .appendingPathExtension("wav")
        let segments: [(MixedTTSTextSegment, PiperVoiceDefinition, PiperNativeVoice)]
        if let voice {
            guard voice.isReady(root: modelDirectory) else {
                throw VTranslatorError.modelMissing(voice.displayName)
            }
            let nativeVoice = try nativeVoice(for: voice, modelDirectory: modelDirectory)
            segments = synthesisSubsegments(
                for: MixedTTSTextSegment(text: trimmed, languageCode: languageCode),
                voice: voice
            )
            .map { ($0, voice, nativeVoice) }
        } else {
            segments = try MixedTTSTextSegmenter.segments(for: trimmed, baseLanguageCode: languageCode)
                .flatMap { segment -> [(MixedTTSTextSegment, PiperVoiceDefinition, PiperNativeVoice)] in
                    let voice = try readyVoice(languageCode: segment.languageCode, modelDirectory: modelDirectory)
                    let nativeVoice = try nativeVoice(for: voice, modelDirectory: modelDirectory)
                    return synthesisSubsegments(for: segment, voice: voice).map { ($0, voice, nativeVoice) }
                }
        }

        return try await Task.detached(priority: .userInitiated) {
            let start = CFAbsoluteTimeGetCurrent()
            var firstChunkSeconds: TimeInterval?
            var chunks = 0
            let sampleRate = segments.first?.1.sampleRate ?? 0
            let writer = try StreamingWAVWriter(url: outputURL, sampleRate: Double(sampleRate))

            for item in segments {
                try Task.checkCancellation()
                let metrics = try PiperSessionCache.shared.session(for: item.2).synthesizeRaw(
                    text: item.0.text,
                    lengthScale: lengthScale,
                    emit: { samples, count, chunkSampleRate, _ in
                        guard count > 0 else { return }
                        guard chunkSampleRate == sampleRate else {
                            throw VTranslatorError.operationFailed("Piper mixed voice sample rates do not match.")
                        }
                        if firstChunkSeconds == nil {
                            firstChunkSeconds = CFAbsoluteTimeGetCurrent() - start
                        }
                        chunks += 1
                        try writer.writeChunk(samples: samples, sampleCount: count)
                    }
                )
                guard metrics.sampleRate == sampleRate else {
                    throw VTranslatorError.operationFailed("Piper mixed voice sample rates do not match.")
                }
            }

            let finalURL = writer.finalize()
            return PiperGeneratedAudio(
                url: finalURL,
                frames: writer.framesWritten,
                sampleRate: sampleRate,
                firstChunkSeconds: firstChunkSeconds ?? 0,
                totalGenerationSeconds: CFAbsoluteTimeGetCurrent() - start,
                chunks: chunks
            )
        }.value
    }

    public static func generateFramesForValidation(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        voice: PiperVoiceDefinition? = nil
    ) async throws -> Int {
        let output = try await generateToWAV(
            text: text,
            languageCode: languageCode,
            modelDirectory: modelDirectory,
            voice: voice
        )
        try? FileManager.default.removeItem(at: output.url)
        return output.frames
    }

    public static func generateMetricsForValidation(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        voice: PiperVoiceDefinition? = nil,
        lengthScale: Float = defaultLengthScale
    ) async throws -> PiperNativeGenerationMetrics {
        let resolvedVoice: PiperVoiceDefinition
        if let voice {
            resolvedVoice = voice
        } else {
            resolvedVoice = try readyVoice(languageCode: languageCode, modelDirectory: modelDirectory)
        }
        let nativeVoice = try nativeVoice(for: resolvedVoice, modelDirectory: modelDirectory)
        return try await PiperSessionCache.shared.session(for: nativeVoice).generateMetrics(
            text: text,
            lengthScale: lengthScale
        )
    }

    private static func readyVoice(
        languageCode: String,
        modelDirectory: URL
    ) throws -> PiperVoiceDefinition {
        guard PiperVoiceCatalog.voice(for: languageCode) != nil else {
            throw VTranslatorError.backendUnavailable("Piper TTS does not support \(languageCode).")
        }
        guard let voice = PiperVoiceCatalog.readyVoice(for: languageCode, root: modelDirectory) else {
            throw VTranslatorError.modelMissing("Piper TTS Pack")
        }
        return voice
    }

    private static func synthesisSubsegments(
        for segment: MixedTTSTextSegment,
        voice: PiperVoiceDefinition
    ) -> [MixedTTSTextSegment] {
        let chunks: [String]
        if voice.phonemeMode == .pinyin {
            chunks = splitForSynthesis(segment.text, firstChunkMaxCharacters: 18, maxCharacters: 18, preserveWordBoundaries: false)
        } else {
            chunks = splitForSynthesis(segment.text, firstChunkMaxCharacters: 28, maxCharacters: 44, preserveWordBoundaries: true)
        }
        return chunks.map { MixedTTSTextSegment(text: $0, languageCode: segment.languageCode) }
    }

    static func synthesisSubsegmentsForTesting(
        text: String,
        languageCode: String,
        phonemeMode: PiperPhonemeMode
    ) -> [String] {
        if phonemeMode == .pinyin {
            return splitForSynthesis(text, firstChunkMaxCharacters: 18, maxCharacters: 18, preserveWordBoundaries: false)
        }
        return splitForSynthesis(text, firstChunkMaxCharacters: 28, maxCharacters: 44, preserveWordBoundaries: true)
    }

    private static func splitForSynthesis(
        _ text: String,
        firstChunkMaxCharacters: Int,
        maxCharacters: Int,
        preserveWordBoundaries: Bool
    ) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > firstChunkMaxCharacters else { return trimmed.isEmpty ? [] : [trimmed] }

        var chunks: [String] = []
        var current = ""
        var lastWhitespaceIndex: String.Index?

        func activeLimit() -> Int {
            chunks.isEmpty ? firstChunkMaxCharacters : maxCharacters
        }

        func flush() {
            let value = current.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                current.removeAll(keepingCapacity: true)
                lastWhitespaceIndex = nil
                return
            }
            chunks.append(value)
            current.removeAll(keepingCapacity: true)
            lastWhitespaceIndex = nil
        }

        for character in trimmed {
            current.append(character)
            if preserveWordBoundaries && character.isWhitespace {
                lastWhitespaceIndex = current.index(before: current.endIndex)
            }
            if isSynthesisBoundary(character) {
                if !preserveWordBoundaries || current.count >= 6 || !chunks.isEmpty {
                    flush()
                }
                continue
            }
            if current.count >= activeLimit() {
                if preserveWordBoundaries, let spaceIdx = lastWhitespaceIndex {
                    let head = String(current[..<spaceIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let tail = String(current[current.index(after: spaceIdx)...])
                    if !head.isEmpty {
                        chunks.append(head)
                        current = tail
                        lastWhitespaceIndex = nil
                        continue
                    }
                }
                flush()
            }
        }
        flush()
        return chunks.isEmpty ? [trimmed] : chunks
    }

    private static func isSynthesisBoundary(_ character: Character) -> Bool {
        "。！？!?；;，,、".contains(character)
    }

    private static func nativeVoice(
        for voice: PiperVoiceDefinition,
        modelDirectory: URL
    ) throws -> PiperNativeVoice {
        guard voice.supportsNativeSynthesis else {
            throw VTranslatorError.backendUnavailable("\(voice.displayName) is disabled for Piper native synthesis on iOS. Use Meta MMS-TTS or Apple System TTS for this language.")
        }

        let espeakDataURL: URL?
        if let source = voice.espeakDataURL(root: modelDirectory) {
            espeakDataURL = try shortEspeakDataAlias(for: source, voiceID: voice.id)
        } else {
            espeakDataURL = nil
        }

        return PiperNativeVoice(
            modelURL: voice.modelURL(root: modelDirectory),
            configURL: voice.configURL(root: modelDirectory),
            espeakDataURL: espeakDataURL,
            phonemeMode: voice.phonemeMode.rawValue,
            displayName: voice.displayName,
            sampleRate: voice.sampleRate
        )
    }

    static func espeakDataAliasForTesting(
        source: URL,
        voiceID: String
    ) throws -> URL {
        try shortEspeakDataAlias(for: source, voiceID: voiceID)
    }

    private static func shortEspeakDataAlias(
        for source: URL,
        voiceID: String
    ) throws -> URL {
        let fileManager = FileManager.default
        let safeID = voiceID.replacingOccurrences(
            of: #"[^A-Za-z0-9_-]+"#,
            with: "-",
            options: .regularExpression
        )
        let legacyParent = fileManager.temporaryDirectory
            .appendingPathComponent("vt-espeak-\(safeID)", isDirectory: true)
        let aliasID = stableShortID("\(source.standardizedFileURL.path)|\(safeID)")
        let parent = fileManager.temporaryDirectory
            .appendingPathComponent("ve\(aliasID)", isDirectory: true)
        let alias = parent.appendingPathComponent("espeak-ng-data", isDirectory: true)

        // eSpeak-ng's iOS build keeps its data path in a small fixed buffer.
        // Keep the alias short and stable so repeated generations do not churn
        // symlinks before creating the native session.
        try? fileManager.removeItem(at: legacyParent)
        if PiperVoiceDefinition.hasUsableEspeakData(at: alias) {
            return alias
        }
        try? fileManager.removeItem(at: parent)
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: alias, withDestinationURL: source)

        guard PiperVoiceDefinition.hasUsableEspeakData(at: alias) else {
            throw VTranslatorError.modelMissing("Piper espeak-ng-data")
        }
        return alias
    }

    private static func stableShortID(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(String(hash, radix: 36).prefix(10))
    }
}
