import CrispASRC
import Foundation

public enum CrispASRRuntimeError: LocalizedError {
    case failedToOpenModel(path: String, backend: String?)
    case transcriptionFailed(backend: String)
    case synthesisFailed(backend: String)

    public var errorDescription: String? {
        switch self {
        case .failedToOpenModel(let path, let backend):
            let suffix = backend.map { " (\($0))" } ?? ""
            return "Unable to load GGUF model at \(path)\(suffix)."
        case .transcriptionFailed(let backend):
            return "CrispASR (\(backend)) failed to transcribe audio."
        case .synthesisFailed(let backend):
            return "CrispASR (\(backend)) failed to synthesize speech."
        }
    }
}

public struct CrispASRSegment: Sendable, Equatable {
    public let text: String
    public let startSeconds: Double
    public let endSeconds: Double
    public let speaker: String?
}

public struct CrispASRTranscription: Sendable, Equatable {
    public let text: String
    public let languageCode: String?
    public let backend: String
    public let segments: [CrispASRSegment]
}

public struct CrispASRSynthesis: Sendable {
    public let samples: [Float]
    public let sampleRate: Int
    public let backend: String
}

private final class CallbackBox {
    var accumulatedText: String = ""
    let onPartial: (String) -> Void
    init(onPartial: @escaping (String) -> Void) {
        self.onPartial = onPartial
    }
}

private final class AudioChunkBox {
    let onChunk: ([Float], Bool) -> Void
    init(onChunk: @escaping ([Float], Bool) -> Void) {
        self.onChunk = onChunk
    }
}

public final class CrispASRSession: @unchecked Sendable {
    private let lock = NSLock()
    private var session: OpaquePointer?
    public let backend: String
    public let modelPath: String

    public init(
        modelPath: String,
        backend: String? = nil,
        threads: Int = 4,
        preferMetal: Bool = true,
        enableWordTimestamps: Bool = false
    ) throws {
        self.modelPath = modelPath
        crispasr_set_gpu_backend(preferMetal ? "metal" : "")
        let opened: OpaquePointer?
        if let backend, !backend.isEmpty {
            opened = crispasr_session_open_explicit(modelPath, backend, Int32(max(1, threads)))
        } else {
            opened = crispasr_session_open(modelPath, Int32(max(1, threads)))
        }
        guard let opened else {
            throw CrispASRRuntimeError.failedToOpenModel(path: modelPath, backend: backend)
        }
        self.session = opened
        self.backend = crispasr_session_backend(opened).map { String(cString: $0) } ?? (backend ?? "crispasr")
        _ = crispasr_session_set_word_timestamps(opened, enableWordTimestamps ? 1 : 0)
    }

    deinit {
        close()
    }

    public func close() {
        lock.lock()
        if let session {
            crispasr_session_close(session)
            self.session = nil
        }
        lock.unlock()
    }

    public func transcribe(
        pcm: [Float],
        languageCode: String? = nil,
        wordTimestamps: Bool = false,
        onPartial: ((String) -> Void)? = nil
    ) throws -> CrispASRTranscription {
        try Task.checkCancellation()
        lock.lock()
        defer { lock.unlock() }
        guard let session else {
            throw CrispASRRuntimeError.transcriptionFailed(backend: backend)
        }
        _ = crispasr_session_set_word_timestamps(session, wordTimestamps ? 1 : 0)

        var callbackBox: CallbackBox?
        var retainedPtr: Unmanaged<CallbackBox>?
        if let onPartial {
            let box = CallbackBox(onPartial: onPartial)
            callbackBox = box
            let ptr = Unmanaged.passRetained(box)
            retainedPtr = ptr
            crispasr_session_set_token_callback(session, { tokenPtr, _, userData in
                guard let tokenPtr, let userData else { return }
                let box = Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue()
                let piece = String(cString: tokenPtr)
                if !piece.isEmpty {
                    box.accumulatedText += piece
                    box.onPartial(box.accumulatedText.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }, ptr.toOpaque())
        }
        defer {
            if let retainedPtr {
                crispasr_session_set_token_callback(session, nil, nil)
                retainedPtr.release()
            }
            _ = callbackBox
        }

        let resultPtr: OpaquePointer? = pcm.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return nil }
            if let languageCode, !languageCode.isEmpty {
                return crispasr_session_transcribe_lang(session, base, Int32(pcm.count), languageCode)
            }
            return crispasr_session_transcribe(session, base, Int32(pcm.count))
        }
        guard let resultPtr else {
            throw CrispASRRuntimeError.transcriptionFailed(backend: backend)
        }
        defer { crispasr_session_result_free(resultPtr) }

        let count = Int(crispasr_session_result_n_segments(resultPtr))
        var segments: [CrispASRSegment] = []
        segments.reserveCapacity(max(0, count))
        for i in 0..<count {
            let text = crispasr_session_result_segment_text(resultPtr, Int32(i)).map { String(cString: $0) } ?? ""
            let t0 = Double(crispasr_session_result_segment_t0(resultPtr, Int32(i))) / 100.0
            let t1 = Double(crispasr_session_result_segment_t1(resultPtr, Int32(i))) / 100.0
            let speakerRaw = crispasr_session_result_segment_speaker(resultPtr, Int32(i)).map { String(cString: $0) }
            let trimmedSpeaker = speakerRaw?.trimmingCharacters(in: .whitespacesAndNewlines)
            let speaker = (trimmedSpeaker?.isEmpty == false) ? trimmedSpeaker : nil
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            segments.append(CrispASRSegment(text: trimmed, startSeconds: t0, endSeconds: t1, speaker: speaker))
        }

        var langBuf = [CChar](repeating: 0, count: 32)
        let langLen = crispasr_session_detected_language(session, &langBuf, Int32(langBuf.count))
        let detectedLang: String?
        if langLen > 0 {
            let raw = String(cString: langBuf).trimmingCharacters(in: .whitespacesAndNewlines)
            detectedLang = (raw.isEmpty || raw == "unknown") ? languageCode : raw
        } else {
            detectedLang = languageCode
        }

        let joined = segments.map(\.text).joined(separator: (detectedLang == "zh" || detectedLang == "ja") ? "" : " ")
        return CrispASRTranscription(
            text: joined,
            languageCode: detectedLang,
            backend: backend,
            segments: segments
        )
    }

    public func synthesize(text: String) throws -> CrispASRSynthesis {
        try Task.checkCancellation()
        lock.lock()
        defer { lock.unlock() }
        guard let session else {
            throw CrispASRRuntimeError.synthesisFailed(backend: backend)
        }
        var sampleCount: Int32 = 0
        let pcmPtr = crispasr_session_synthesize(session, text, &sampleCount)
        guard let pcmPtr, sampleCount > 0 else {
            throw CrispASRRuntimeError.synthesisFailed(backend: backend)
        }
        defer { crispasr_pcm_free(pcmPtr) }
        let samples = Array(UnsafeBufferPointer(start: pcmPtr, count: Int(sampleCount)))
        let rate = max(8000, Int(crispasr_session_output_sample_rate(session)))
        return CrispASRSynthesis(samples: samples, sampleRate: rate, backend: backend)
    }

    public func synthesizeStreaming(text: String, onChunk: @escaping ([Float], Bool) -> Void) throws -> Int {
        try Task.checkCancellation()
        lock.lock()
        defer { lock.unlock() }
        guard let session else {
            throw CrispASRRuntimeError.synthesisFailed(backend: backend)
        }
        let rate = max(8000, Int(crispasr_session_output_sample_rate(session)))
        let box = AudioChunkBox(onChunk: onChunk)
        let ptr = Unmanaged.passRetained(box)
        defer { ptr.release() }
        let rc = crispasr_session_synthesize_streaming(session, text, { pcm, count, isFinal, userData in
            guard let userData else { return }
            let box = Unmanaged<AudioChunkBox>.fromOpaque(userData).takeUnretainedValue()
            let samples: [Float]
            if let pcm, count > 0 {
                samples = Array(UnsafeBufferPointer(start: pcm, count: Int(count)))
            } else {
                samples = []
            }
            box.onChunk(samples, isFinal != 0)
        }, ptr.toOpaque())
        guard rc == 0 else {
            throw CrispASRRuntimeError.synthesisFailed(backend: backend)
        }
        return rate
    }
}
