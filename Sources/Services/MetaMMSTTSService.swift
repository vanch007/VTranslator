import Foundation
import MLXAudioCore
import SherpaOnnxC

public struct MetaMMSGeneratedAudio: Sendable {
    public let url: URL
    public let frames: Int
    public let sampleRate: Int
    public let nativeGenerationSeconds: TimeInterval
    public let wavPackagingSeconds: TimeInterval
    public let totalGenerationSeconds: TimeInterval

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(frames) / Double(sampleRate)
    }
}

public struct MetaMMSGeneratedPCM: Sendable {
    public let samples: [Float]
    public let frames: Int
    public let sampleRate: Int
    public let nativeGenerationSeconds: TimeInterval

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(frames) / Double(sampleRate)
    }
}

private final class MetaMMSSession: @unchecked Sendable {
    private let session: OpaquePointer
    private let lock = NSLock()

    init(modelURL: URL, tokensURL: URL, lengthScale: Float, numThreads: Int32) throws {
        guard let session = VTSherpaCreateVits(
            modelURL.path,
            tokensURL.path,
            lengthScale,
            numThreads
        ) else {
            throw VTranslatorError.operationFailed("Sherpa VITS TTS could not create the OfflineTts instance.")
        }
        self.session = session
    }

    deinit {
        VTSherpaFreeOfflineTts(session)
    }

    func generate(text: String) throws -> MetaMMSGeneratedPCM {
        lock.lock()
        defer { lock.unlock() }

        let start = CFAbsoluteTimeGetCurrent()
        let result = VTSherpaGenerateWithSession(session, text)
        defer { VTSherpaFreeGeneratedAudio(result) }

        if let errorMessage = result.error_message {
            throw VTranslatorError.operationFailed(String(cString: errorMessage))
        }
        guard let samplesPointer = result.samples,
              result.sample_count > 0,
              result.sample_rate > 0 else {
            throw VTranslatorError.operationFailed("Meta MMS-TTS generated no audio.")
        }

        let sampleCount = Int(result.sample_count)
        let sampleRate = Int(result.sample_rate)
        let samples = Array(UnsafeBufferPointer(start: samplesPointer, count: sampleCount))
        return MetaMMSGeneratedPCM(
            samples: samples,
            frames: sampleCount,
            sampleRate: sampleRate,
            nativeGenerationSeconds: CFAbsoluteTimeGetCurrent() - start
        )
    }
}

private final class MetaMMSSessionCache: @unchecked Sendable {
    static let shared = MetaMMSSessionCache()

    private let maxSessions = 2
    private let lock = NSLock()
    private var sessions: [String: MetaMMSSession] = [:]
    private var sessionOrder: [String] = []

    func session(
        modelURL: URL,
        tokensURL: URL,
        lengthScale: Float,
        numThreads: Int32
    ) throws -> MetaMMSSession {
        let key = [
            modelURL.path,
            tokensURL.path,
            String(lengthScale),
            String(numThreads)
        ].joined(separator: "\u{1f}")

        lock.lock()
        if let existing = sessions[key] {
            touch(key)
            lock.unlock()
            return existing
        }
        lock.unlock()

        let created = try MetaMMSSession(
            modelURL: modelURL,
            tokensURL: tokensURL,
            lengthScale: lengthScale,
            numThreads: numThreads
        )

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
}

public enum MetaMMSTTSService {
    public static func clearSessionCache() {
        MetaMMSSessionCache.shared.removeAll()
    }

    public static func prewarm(
        languageCode: String,
        modelDirectory: URL,
        threads: Int = 2
    ) throws {
        guard let assets = assets(for: languageCode, modelDirectory: modelDirectory) else {
            throw VTranslatorError.backendUnavailable("Meta MMS-TTS does not support \(languageCode).")
        }
        guard hasUsableFile(assets.modelURL), hasUsableFile(assets.tokensURL) else {
            throw VTranslatorError.modelMissing("Meta MMS-TTS Common Pack")
        }
        _ = try MetaMMSSessionCache.shared.session(
            modelURL: assets.modelURL,
            tokensURL: assets.tokensURL,
            lengthScale: 1.0,
            numThreads: Int32(threads)
        )
    }

    public static func isReady(languageCode: String, modelDirectory: URL) -> Bool {
        guard let assets = assets(for: languageCode, modelDirectory: modelDirectory) else {
            return false
        }
        return hasUsableFile(assets.modelURL) && hasUsableFile(assets.tokensURL)
    }

    public static func generateFramesForValidation(
        text: String,
        languageCode: String,
        modelDirectory: URL
    ) async throws -> Int {
        let output = try await generatePCM(
            text: text,
            languageCode: languageCode,
            modelDirectory: modelDirectory
        )
        return output.frames
    }

    public static func generatePCM(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        lengthScale: Float = 1.0,
        numThreads: Int32 = 2
    ) async throws -> MetaMMSGeneratedPCM {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return MetaMMSGeneratedPCM(samples: [], frames: 0, sampleRate: 0, nativeGenerationSeconds: 0)
        }
        guard let assets = assets(for: languageCode, modelDirectory: modelDirectory) else {
            throw VTranslatorError.backendUnavailable("Meta MMS-TTS does not support \(languageCode).")
        }
        guard isReady(languageCode: languageCode, modelDirectory: modelDirectory) else {
            throw VTranslatorError.modelMissing("Meta MMS-TTS")
        }

        return try await Task.detached(priority: .userInitiated) {
            let session = try MetaMMSSessionCache.shared.session(
                modelURL: assets.modelURL,
                tokensURL: assets.tokensURL,
                lengthScale: lengthScale,
                numThreads: numThreads
            )
            return try session.generate(text: trimmed)
        }.value
    }

    public static func generateToWAV(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        lengthScale: Float = 1.0,
        numThreads: Int32 = 2
    ) async throws -> MetaMMSGeneratedAudio {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return MetaMMSGeneratedAudio(
                url: FileManager.default.temporaryDirectory,
                frames: 0,
                sampleRate: 0,
                nativeGenerationSeconds: 0,
                wavPackagingSeconds: 0,
                totalGenerationSeconds: 0
            )
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtranslator-mms-tts-\(UUID().uuidString)")
            .appendingPathExtension("wav")

        let pcm = try await generatePCM(
            text: trimmed,
            languageCode: languageCode,
            modelDirectory: modelDirectory,
            lengthScale: lengthScale,
            numThreads: numThreads
        )

        return try await Task.detached(priority: .userInitiated) {
            let packagingStart = CFAbsoluteTimeGetCurrent()
            let writer = try StreamingWAVWriter(url: outputURL, sampleRate: Double(pcm.sampleRate))
            try writer.writeChunk(pcm.samples)
            let finalURL = writer.finalize()
            let packagingSeconds = CFAbsoluteTimeGetCurrent() - packagingStart

            return MetaMMSGeneratedAudio(
                url: finalURL,
                frames: writer.framesWritten,
                sampleRate: pcm.sampleRate,
                nativeGenerationSeconds: pcm.nativeGenerationSeconds,
                wavPackagingSeconds: packagingSeconds,
                totalGenerationSeconds: pcm.nativeGenerationSeconds + packagingSeconds
            )
        }.value
    }

    private static func assets(
        for languageCode: String,
        modelDirectory: URL
    ) -> (modelURL: URL, tokensURL: URL)? {
        guard let subdirectory = EngineCapabilityMatrix.mmsTTSAssetSubdirectory(for: languageCode) else {
            return nil
        }
        let root = modelDirectory.appendingPathComponent(subdirectory, isDirectory: true)
        return (
            modelURL: root.appendingPathComponent("model.onnx"),
            tokensURL: root.appendingPathComponent("tokens.txt")
        )
    }

    private static func hasUsableFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize else {
            return false
        }
        return size > 2
    }
}
