import AVFoundation
import Foundation

#if canImport(Speech)
@preconcurrency import Speech

private final class SpeechRecognitionTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedTask: SFSpeechRecognitionTask?

    var task: SFSpeechRecognitionTask? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedTask
        }
        set {
            lock.lock()
            storedTask = newValue
            lock.unlock()
        }
    }

    func cancel() {
        lock.lock()
        let task = storedTask
        storedTask = nil
        lock.unlock()
        task?.cancel()
    }
}
#endif

public actor AppleSpeechRecognizer {
    public init() {}

    public nonisolated static func supportsOfflineRecognition(languageCode: String?) -> Bool {
        #if canImport(Speech)
        if #available(iOS 13.0, macOS 10.15, *) {
            let locale = Locale(identifier: languageCode ?? Locale.current.identifier)
            return SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition == true
        }
        return false
        #else
        return false
        #endif
    }

    public func transcribe(audioBuffer: [Float], languageCode: String?) async throws -> SpeechRecognitionResult {
        guard !audioBuffer.isEmpty else {
            throw VTranslatorError.noSpeechDetected
        }

        #if canImport(Speech)
        let authorizationStatus = await requestSpeechAuthorization()
        guard authorizationStatus == .authorized else {
            throw VTranslatorError.permissionRequired("Speech recognition permission is required for Apple Speech.")
        }

        let locale = Locale(identifier: languageCode ?? Locale.current.identifier)
        let audioURL = try writeAudioFile(audioBuffer)
        defer { try? FileManager.default.removeItem(at: audioURL) }

        return try await transcribeAudioFile(audioURL, locale: locale, requestedLanguageCode: languageCode)
        #else
        throw VTranslatorError.backendUnavailable("Apple Speech is unavailable on this platform.")
        #endif
    }

    public nonisolated func streamTranscription(
        audioBuffer: [Float],
        languageCode: String?,
        chunkMs: Int = 160
    ) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                guard !audioBuffer.isEmpty else {
                    continuation.finish(throwing: VTranslatorError.noSpeechDetected)
                    return
                }

                #if canImport(Speech)
                let authorizationStatus = await requestSpeechAuthorization()
                guard authorizationStatus == .authorized else {
                    continuation.finish(
                        throwing: VTranslatorError.permissionRequired("Speech recognition permission is required for Apple Speech.")
                    )
                    return
                }

                let locale = Locale(identifier: languageCode ?? Locale.current.identifier)
                do {
                    try streamAudioBuffer(
                        audioBuffer,
                        locale: locale,
                        requestedLanguageCode: languageCode,
                        chunkMs: chunkMs,
                        continuation: continuation
                    )
                } catch {
                    continuation.finish(throwing: error)
                }
                #else
                continuation.finish(throwing: VTranslatorError.backendUnavailable("Apple Speech is unavailable on this platform."))
                #endif
            }
        }
    }

    #if canImport(Speech)
    private nonisolated func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }

        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private func transcribeAudioFile(_ audioURL: URL, locale: Locale, requestedLanguageCode: String?) async throws -> SpeechRecognitionResult {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw VTranslatorError.backendUnavailable("Apple Speech is not available for \(locale.identifier).")
        }

        let request = SFSpeechURLRecognitionRequest(url: audioURL)
        request.shouldReportPartialResults = false

        if #available(iOS 13.0, macOS 10.15, *) {
            #if targetEnvironment(simulator)
            request.requiresOnDeviceRecognition = false
            #else
            guard recognizer.supportsOnDeviceRecognition else {
                throw VTranslatorError.backendUnavailable("Apple Speech offline recognition is not available for \(locale.identifier).")
            }
            request.requiresOnDeviceRecognition = true
            #endif
        } else {
            throw VTranslatorError.backendUnavailable("Apple Speech offline recognition requires iOS 13 or later.")
        }

        if #available(iOS 16.0, macOS 13.0, *) {
            request.addsPunctuation = true
        }

        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var didResume = false
            var recognitionTask: SFSpeechRecognitionTask?

            func resumeOnce(_ result: Result<SpeechRecognitionResult, Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !didResume else { return }
                didResume = true
                recognitionTask?.cancel()
                switch result {
                case .success(let speechResult):
                    continuation.resume(returning: speechResult)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }

            recognitionTask = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else {
                        resumeOnce(.failure(VTranslatorError.noSpeechDetected))
                        return
                    }

                    let confidence = result.bestTranscription.segments.last.map { Double($0.confidence) }
                    resumeOnce(.success(SpeechRecognitionResult(
                        text: text,
                        languageCode: requestedLanguageCode ?? locale.language.languageCode?.identifier,
                        provider: .appleSpeech,
                        confidence: confidence
                    )))
                } else if let error {
                    resumeOnce(.failure(error))
                }
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 8) {
                resumeOnce(.failure(VTranslatorError.operationFailed("Apple Speech recognition timed out.")))
            }
        }
    }

    private nonisolated func streamAudioBuffer(
        _ audioBuffer: [Float],
        locale: Locale,
        requestedLanguageCode: String?,
        chunkMs: Int,
        continuation: AsyncThrowingStream<LiveASRStreamEvent, Error>.Continuation
    ) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            throw VTranslatorError.backendUnavailable("Apple Speech is not available for \(locale.identifier).")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true

        if #available(iOS 13.0, macOS 10.15, *) {
            guard recognizer.supportsOnDeviceRecognition else {
                throw VTranslatorError.backendUnavailable("Apple Speech offline recognition is not available for \(locale.identifier).")
            }
            request.requiresOnDeviceRecognition = true
        } else {
            throw VTranslatorError.backendUnavailable("Apple Speech offline recognition requires iOS 13 or later.")
        }

        if #available(iOS 16.0, macOS 13.0, *) {
            request.addsPunctuation = true
        }

        let lock = NSLock()
        var didFinish = false
        var didYieldText = false
        let taskBox = SpeechRecognitionTaskBox()

        func finishOnce(_ error: Error? = nil) {
            lock.lock()
            defer { lock.unlock() }
            guard !didFinish else { return }
            didFinish = true
            taskBox.cancel()
            if let error {
                continuation.finish(throwing: error)
            } else if didYieldText {
                continuation.finish()
            } else {
                continuation.finish(throwing: VTranslatorError.noSpeechDetected)
            }
        }

        taskBox.task = recognizer.recognitionTask(with: request) { result, error in
            if let result {
                let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    didYieldText = true
                    let confidence = result.bestTranscription.segments.last.map { Double($0.confidence) }
                    let speech = SpeechRecognitionResult(
                        text: text,
                        languageCode: requestedLanguageCode ?? locale.language.languageCode?.identifier,
                        provider: .appleSpeech,
                        confidence: confidence
                    )
                    continuation.yield(result.isFinal ? .final(speech) : .partial(speech))
                }
                if result.isFinal {
                    finishOnce()
                }
            } else if let error {
                finishOnce(error)
            }
        }

        continuation.onTermination = { _ in
            taskBox.cancel()
        }

        let samplesPerChunk = max(1, Int(Double(max(chunkMs, 20)) * 16_000.0 / 1_000.0))
        var offset = 0
        while offset < audioBuffer.count {
            lock.lock()
            let shouldStop = didFinish
            lock.unlock()
            if shouldStop { return }

            let end = min(audioBuffer.count, offset + samplesPerChunk)
            do {
                let buffer = try Self.makePCMBuffer(Array(audioBuffer[offset..<end]))
                request.append(buffer)
            } catch {
                finishOnce(error)
                return
            }
            offset = end
        }
        request.endAudio()

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 8) {
            finishOnce(VTranslatorError.operationFailed("Apple Speech live recognition timed out."))
        }
    }

    private nonisolated static func makePCMBuffer(_ audioBuffer: [Float]) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audioBuffer.count)) else {
            throw VTranslatorError.operationFailed("Unable to prepare Apple Speech audio buffer.")
        }
        buffer.frameLength = AVAudioFrameCount(audioBuffer.count)
        if let channelData = buffer.floatChannelData?[0] {
            audioBuffer.withUnsafeBufferPointer { source in
                if let baseAddress = source.baseAddress {
                    channelData.update(from: baseAddress, count: audioBuffer.count)
                }
            }
        }
        return buffer
    }

    private func writeAudioFile(_ audioBuffer: [Float]) throws -> URL {
        let buffer = try Self.makePCMBuffer(audioBuffer)

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtranslator-apple-speech-\(UUID().uuidString)")
            .appendingPathExtension("caf")
        let file = try AVAudioFile(forWriting: outputURL, settings: buffer.format.settings)
        try file.write(from: buffer)
        return outputURL
    }
    #endif
}

extension AppleSpeechRecognizer: SpeechTranscribing {}
