import Foundation
import AVFoundation
import Combine
import MLX
import MLXAudioCore

public struct GeneratedTTSAudio: Sendable {
    public let url: URL
    public let frames: Int
    public let sampleRate: Int

    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(frames) / Double(sampleRate)
    }
}

@MainActor
public final class TTSService: NSObject, ObservableObject, @preconcurrency AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var bufferedSynthesizer: AVSpeechSynthesizer?
    private let audioPlayer = AudioPlayer()
    private var speakTask: Task<Void, Never>?
    private var shouldNotifyWhenAudioStops = false
    private var streamingErrorFallback: ((Error) -> Void)?

    @Published public private(set) var isSpeaking = false
    @Published public private(set) var isGenerating = false
    @Published public private(set) var lastProvider: AIBackendProvider?
    @Published public private(set) var lastError: String?

    public var onSpeakingStarted: (() -> Void)?
    public var onSpeakingFinished: (() -> Void)?

    public static func clearLocalSessionCaches() async {
        await MLXRuntime.withExclusiveAccess { access in
            clearLocalSessionCaches(using: access)
        }
    }

    static func clearLocalSessionCaches(using access: MLXRuntime.ExclusiveAccess) {
        _ = access
        PiperTTSService.clearSessionCache()
        MetaMMSTTSService.clearSessionCache()
        Memory.clearCache()
    }

    public override init() {
        super.init()
        synthesizer.delegate = self
        audioPlayer.managesAudioSession = false
        #if os(iOS)
        audioPlayer.builtInSpeakerGainDB = 8
        #endif
        audioPlayer.onSpeakingStateChanged = { [weak self] speaking in
            guard let self else { return }
            if speaking, !self.isSpeaking {
                self.onSpeakingStarted?()
            }
            self.isSpeaking = speaking
            if !speaking {
                AudioRouteManager.deactivateSessionAsync(notifyOthers: true)
            }
            if !speaking, self.shouldNotifyWhenAudioStops {
                self.shouldNotifyWhenAudioStops = false
                self.streamingErrorFallback = nil
                self.onSpeakingFinished?()
            }
        }
        audioPlayer.onDidFinishStreaming = {
            AudioRouteManager.deactivateSessionAsync(notifyOthers: true)
        }
        audioPlayer.onStreamingError = { [weak self] error in
            guard let self else { return }
            self.isGenerating = false
            self.lastError = error.localizedDescription
            let fallback = self.streamingErrorFallback
            self.streamingErrorFallback = nil
            fallback?(error)
        }
    }

    /// Dynamic text speech synthesis.
    public func speak(text: String, languageCode: String) {
        speak(text: text, languageCode: languageCode, outputDestination: .systemDefault)
    }

    public func speak(
        text: String,
        languageCode: String,
        outputDestination: SpeechOutputDestination
    ) {
        speakSystem(
            text: text,
            languageCode: languageCode,
            rate: AVSpeechUtteranceDefaultSpeechRate,
            pitch: 1.0,
            outputDestination: outputDestination
        )
    }

    public func speakAppleBufferedLive(
        text: String,
        languageCode: String,
        rate: Double,
        pitch: Double,
        outputDestination: SpeechOutputDestination
    ) {
        speakSystemBuffered(
            text: text,
            languageCode: languageCode,
            rate: Float(rate),
            pitch: Float(pitch),
            outputDestination: outputDestination
        )
    }

    public func speak(
        text: String,
        languageCode: String,
        backend: TTSBackendPreference,
        mlxModelRepo: String,
        mlxModelDirectory: URL,
        mlxModelReady: Bool,
        voiceName: String,
        piperVoiceID: String? = nil,
        systemRate: Double,
        systemPitch: Double,
        mlxTemperature: Double,
        outputDestination: SpeechOutputDestination = .systemDefault
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stop()
        lastError = nil

        #if DEBUG
        LiveDiagnostics.log("LIVE_TTS_REQUEST backend=\(backend.rawValue) language=\(languageCode) destination=\(outputDestination.rawValue) chars=\(trimmed.count) ready=\(mlxModelReady) repo=\(mlxModelRepo)")
        #endif

        let canUsePiper = mlxModelReady
            && Self.isPiperTTS(repo: mlxModelRepo)
            && Self.readyPiperVoice(languageCode: languageCode, modelDirectory: mlxModelDirectory, voiceID: piperVoiceID) != nil
        let canUseMMS = mlxModelReady
            && EngineCapabilityMatrix.isMMSTTS(repo: mlxModelRepo)
            && EngineCapabilityMatrix.supportsMMSTTS(languageCode: languageCode)
            && MetaMMSTTSService.isReady(languageCode: languageCode, modelDirectory: mlxModelDirectory)
        switch backend {
        case .piper, .moonshine:
            guard canUsePiper else {
                reportLocalTTSUnavailable(modelRepo: mlxModelRepo, languageCode: languageCode)
                return
            }
            isGenerating = true
            speakTask = Task { [weak self] in
                guard let self else { return }
                await self.speakWithPiper(
                    text: trimmed,
                    languageCode: languageCode,
                    modelDirectory: mlxModelDirectory,
                    piperVoiceID: piperVoiceID,
                    fallbackToSystem: false,
                    systemRate: systemRate,
                    systemPitch: systemPitch,
                    outputDestination: outputDestination
                )
            }
        case .metaMMS:
            guard canUseMMS else {
                reportLocalTTSUnavailable(modelRepo: mlxModelRepo, languageCode: languageCode)
                return
            }
            isGenerating = true
            speakTask = Task { [weak self] in
                guard let self else { return }
                await self.speakWithMMS(
                    text: trimmed,
                    languageCode: languageCode,
                    modelDirectory: mlxModelDirectory,
                    fallbackToSystem: false,
                    systemRate: systemRate,
                    systemPitch: systemPitch,
                    outputDestination: outputDestination
                )
            }
        case .system:
            speakSystem(text: trimmed, languageCode: languageCode, rate: Float(systemRate), pitch: Float(systemPitch), outputDestination: outputDestination)
        case .mlxAudio:
            reportLocalTTSUnavailable(modelRepo: mlxModelRepo, languageCode: languageCode)
        case .hybrid:
            if canUsePiper {
                isGenerating = true
                speakTask = Task { [weak self] in
                    guard let self else { return }
                    await self.speakWithPiper(
                        text: trimmed,
                        languageCode: languageCode,
                        modelDirectory: mlxModelDirectory,
                        piperVoiceID: piperVoiceID,
                        fallbackToSystem: false,
                        systemRate: systemRate,
                        systemPitch: systemPitch,
                        outputDestination: outputDestination
                    )
                }
                return
            }
            if canUseMMS {
                isGenerating = true
                speakTask = Task { [weak self] in
                    guard let self else { return }
                    await self.speakWithMMS(
                        text: trimmed,
                        languageCode: languageCode,
                        modelDirectory: mlxModelDirectory,
                        fallbackToSystem: false,
                        systemRate: systemRate,
                        systemPitch: systemPitch,
                        outputDestination: outputDestination
                    )
                }
                return
            }
            if !EngineCapabilityMatrix.supportsPiperTTS(languageCode: languageCode),
               !EngineCapabilityMatrix.supportsMMSTTS(languageCode: languageCode) {
                speakSystem(text: trimmed, languageCode: languageCode, rate: Float(systemRate), pitch: Float(systemPitch), outputDestination: outputDestination)
                return
            }
            reportLocalTTSUnavailable(modelRepo: mlxModelRepo, languageCode: languageCode)
        }
    }

    private func reportLocalTTSUnavailable(modelRepo: String, languageCode: String) {
        lastError = "Local voice output is not ready for \(languageCode) with \(modelRepo). Download a local voice or switch to Text only."
        #if DEBUG
        LiveDiagnostics.log("LIVE_TTS_UNAVAILABLE language=\(languageCode) repo=\(modelRepo)")
        #endif
        isSpeaking = false
        isGenerating = false
    }

    public func stop() {
        speakTask?.cancel()
        speakTask = nil
        synthesizer.stopSpeaking(at: .immediate)
        bufferedSynthesizer?.stopSpeaking(at: .immediate)
        bufferedSynthesizer = nil
        audioPlayer.stop()
        isSpeaking = false
        isGenerating = false
        shouldNotifyWhenAudioStops = false
        streamingErrorFallback = nil
        AudioRouteManager.deactivateSession(notifyOthers: true)
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        isSpeaking = false
        AudioRouteManager.deactivateSession(notifyOthers: true)
        onSpeakingFinished?()
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        isSpeaking = false
        AudioRouteManager.deactivateSession(notifyOthers: true)
    }

    private func speakSystem(
        text: String,
        languageCode: String,
        rate: Float,
        pitch: Float,
        outputDestination: SpeechOutputDestination
    ) {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if outputDestination == .speaker ||
            (outputDestination == .systemDefault && outputs.count == 1 && outputs.first?.portType == .builtInSpeaker) {
            speakSystemBuffered(text: text, languageCode: languageCode, rate: rate, pitch: pitch,
                                outputDestination: outputDestination)
            return
        }
        let route = AudioRouteManager.prepareForPlayback(destination: outputDestination)
        if let warning = route.warning {
            lastError = warning
        }
        #if DEBUG
        LiveDiagnostics.log("LIVE_TTS_SYSTEM_ROUTE destination=\(outputDestination.rawValue) hasHeadphones=\(route.hasHeadphones) output=\(route.outputName ?? "unknown") warning=\(route.warning ?? "")")
        #endif
        #endif

        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AppleVoiceSelector.selectedVoice(languageCode: languageCode)
        utterance.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.pitchMultiplier = min(max(pitch, 0.5), 2.0)
        utterance.volume = 1.0

        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        lastProvider = .systemTTS
        isSpeaking = true
        onSpeakingStarted?()
        #if DEBUG
        LiveDiagnostics.log("LIVE_TTS_SYSTEM_SPEAK chars=\(text.count)")
        #endif
        synthesizer.speak(utterance)
    }

    private func speakSystemBuffered(
        text: String,
        languageCode: String,
        rate: Float,
        pitch: Float,
        outputDestination: SpeechOutputDestination
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stop()
        lastError = nil
        isGenerating = true
        lastProvider = .systemTTS

        #if os(iOS)
        let route = AudioRouteManager.prepareForPlayback(destination: outputDestination)
        if let warning = route.warning {
            lastError = warning
        }
        #if DEBUG
        LiveDiagnostics.log("LIVE_TTS_APPLE_BUFFER_ROUTE destination=\(outputDestination.rawValue) hasHeadphones=\(route.hasHeadphones) output=\(route.outputName ?? "unknown") warning=\(route.warning ?? "")")
        #endif
        #endif

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AppleVoiceSelector.selectedVoice(languageCode: languageCode)
        utterance.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.pitchMultiplier = min(max(pitch, 0.5), 2.0)
        utterance.volume = 1.0

        #if DEBUG
        let startedAt = Date()
        LiveDiagnostics.log("LIVE_TTS_APPLE_BUFFER_START language=\(languageCode) destination=\(outputDestination.rawValue) chars=\(trimmed.count) tier=nativeStreaming firstChunk=true")
        #endif

        // Keep synthesis completion independent from the player's audible completion.
        let writer = AVSpeechSynthesizer()
        bufferedSynthesizer = writer
        let stream = AsyncThrowingStream<AVAudioPCMBuffer, Error> { continuation in
            writer.write(utterance) { [weak self, weak writer] buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    continuation.finish()
                    Task { @MainActor [weak self, weak writer] in
                        guard let self, let writer, self.bufferedSynthesizer === writer else { return }
                        self.isGenerating = false
                        self.bufferedSynthesizer = nil
                    }
                    return
                }
                Task { @MainActor [weak self, weak writer] in
                    guard let self, let writer, self.bufferedSynthesizer === writer, self.isGenerating else { return }
                    self.isGenerating = false
                    #if DEBUG
                    LiveDiagnostics.log("LIVE_TTS_APPLE_BUFFER_FIRST_CHUNK elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt))) frames=\(pcm.frameLength)")
                    #endif
                }
                continuation.yield(pcm)
            }
        }

        isSpeaking = true
        onSpeakingStarted?()
        shouldNotifyWhenAudioStops = true
        audioPlayer.play(stream: stream)
        #if DEBUG
        LiveDiagnostics.log("LIVE_TTS_APPLE_BUFFER_PLAY_STREAM")
        #endif
    }

    private func speakWithPiper(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        piperVoiceID: String?,
        fallbackToSystem: Bool,
        systemRate: Double,
        systemPitch: Double,
        outputDestination: SpeechOutputDestination
    ) async {
        isGenerating = true
        lastProvider = .piperTTS
        #if DEBUG
        let startedAt = Date()
        let capability = EngineCapabilityMatrix.liveTTSCapability(modelRepo: ModelManager.piperTTSPackRepo, languageCode: languageCode)
        LiveDiagnostics.log("LIVE_TTS_PIPER_START language=\(languageCode) destination=\(outputDestination.rawValue) chars=\(text.count) tier=\(capability.tier.rawValue) firstChunk=\(capability.reportsFirstAudioChunk)")
        #endif

        do {
            let voice = Self.readyPiperVoice(
                languageCode: languageCode,
                modelDirectory: modelDirectory,
                voiceID: piperVoiceID
            )
            let stream = try PiperTTSService.audioStream(
                text: text,
                languageCode: languageCode,
                modelDirectory: modelDirectory,
                voice: voice,
                onFirstChunk: { [weak self] _ in
                    Task { @MainActor in
                        self?.isGenerating = false
                        #if DEBUG
                        LiveDiagnostics.log("LIVE_TTS_PIPER_FIRST_CHUNK elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
                        #endif
                    }
                },
                onComplete: { [weak self] _ in
                    Task { @MainActor in
                        self?.isGenerating = false
                        #if DEBUG
                        LiveDiagnostics.log("LIVE_TTS_PIPER_GENERATION_DONE elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
                        #endif
                    }
                }
            )

            let route = AudioRouteManager.prepareForPlayback(destination: outputDestination)
            #if DEBUG
            LiveDiagnostics.log("LIVE_TTS_PIPER_ROUTE destination=\(outputDestination.rawValue) hasHeadphones=\(route.hasHeadphones) output=\(route.outputName ?? "unknown") warning=\(route.warning ?? "")")
            #endif
            shouldNotifyWhenAudioStops = true
            streamingErrorFallback = fallbackToSystem ? { [weak self] _ in
                guard let self else { return }
                self.speakSystem(
                    text: text,
                    languageCode: languageCode,
                    rate: Float(systemRate),
                    pitch: Float(systemPitch),
                    outputDestination: outputDestination
                )
            } : nil
            audioPlayer.play(stream: stream)
            #if DEBUG
            LiveDiagnostics.log("LIVE_TTS_PIPER_PLAY_STREAM")
            #endif
        } catch is CancellationError {
            isGenerating = false
            #if DEBUG
            LiveDiagnostics.log("LIVE_TTS_PIPER_CANCELLED elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
            #endif
        } catch {
            isGenerating = false
            streamingErrorFallback = nil
            lastError = error.localizedDescription
            #if DEBUG
            LiveDiagnostics.log("LIVE_TTS_PIPER_ERROR error=\(error.localizedDescription)")
            #endif
            if fallbackToSystem {
                speakSystem(text: text, languageCode: languageCode, rate: Float(systemRate), pitch: Float(systemPitch), outputDestination: outputDestination)
            }
        }
    }

    private func speakWithMMS(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        fallbackToSystem: Bool,
        systemRate: Double,
        systemPitch: Double,
        outputDestination: SpeechOutputDestination
    ) async {
        isGenerating = true
        lastProvider = .metaMMSTTS
        #if DEBUG
        let startedAt = Date()
        let capability = EngineCapabilityMatrix.liveTTSCapability(modelRepo: ModelManager.metaMMSTTSRepo, languageCode: languageCode)
        LiveDiagnostics.log("LIVE_TTS_MMS_START language=\(languageCode) destination=\(outputDestination.rawValue) chars=\(text.count) tier=\(capability.tier.rawValue) requiresFullUtterance=\(capability.requiresFullUtterance)")
        #endif

        do {
            let output = try await MetaMMSTTSService.generatePCM(
                text: text,
                languageCode: languageCode,
                modelDirectory: modelDirectory
            )
            guard output.frames > 0 else {
                throw VTranslatorError.operationFailed("Meta MMS-TTS generated no audio.")
            }
            isGenerating = false
            let route = AudioRouteManager.prepareForPlayback(destination: outputDestination)
            #if DEBUG
            LiveDiagnostics.log("LIVE_TTS_MMS_GENERATION_DONE frames=\(output.frames) elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
            LiveDiagnostics.log("LIVE_TTS_MMS_ROUTE destination=\(outputDestination.rawValue) hasHeadphones=\(route.hasHeadphones) output=\(route.outputName ?? "unknown") warning=\(route.warning ?? "")")
            #endif
            shouldNotifyWhenAudioStops = true
            audioPlayer.play(samples: output.samples, sampleRate: Double(output.sampleRate))
        } catch is CancellationError {
            isGenerating = false
            #if DEBUG
            LiveDiagnostics.log("LIVE_TTS_MMS_CANCELLED elapsed=\(String(format: "%.3f", Date().timeIntervalSince(startedAt)))")
            #endif
        } catch {
            isGenerating = false
            lastError = error.localizedDescription
            #if DEBUG
            LiveDiagnostics.log("LIVE_TTS_MMS_ERROR error=\(error.localizedDescription)")
            #endif
            if fallbackToSystem {
                speakSystem(text: text, languageCode: languageCode, rate: Float(systemRate), pitch: Float(systemPitch), outputDestination: outputDestination)
            }
        }
    }

    public func generateMLXAudioFramesForValidation(
        text: String,
        languageCode: String,
        mlxModelRepo: String,
        mlxModelDirectory: URL,
        voiceName: String,
        temperature: Double,
        maxTokens: Int = 128
    ) async throws -> Int {
        let output = try await generateMLXAudioForValidation(
            text: text,
            languageCode: languageCode,
            mlxModelRepo: mlxModelRepo,
            mlxModelDirectory: mlxModelDirectory,
            voiceName: voiceName,
            temperature: temperature,
            maxTokens: maxTokens
        )
        try? FileManager.default.removeItem(at: output.url)
        return output.frames
    }

    public func generateMLXAudioForValidation(
        text: String,
        languageCode: String,
        mlxModelRepo: String,
        mlxModelDirectory: URL,
        voiceName: String,
        temperature: Double,
        maxTokens: Int = 128
    ) async throws -> GeneratedTTSAudio {
        _ = temperature
        _ = maxTokens
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return GeneratedTTSAudio(url: FileManager.default.temporaryDirectory, frames: 0, sampleRate: 0)
        }

        throw VTranslatorError.backendUnavailable("Unsupported local TTS model: \(mlxModelRepo)")
    }

    public func generatePiperAudioFramesForValidation(
        text: String,
        languageCode: String,
        modelDirectory: URL,
        piperVoiceID: String? = nil
    ) async throws -> Int {
        try await PiperTTSService.generateFramesForValidation(
            text: text,
            languageCode: languageCode,
            modelDirectory: modelDirectory,
            voice: Self.readyPiperVoice(
                languageCode: languageCode,
                modelDirectory: modelDirectory,
                voiceID: piperVoiceID
            )
        )
    }

    public func generateMMSAudioFramesForValidation(
        text: String,
        languageCode: String,
        modelDirectory: URL
    ) async throws -> Int {
        try await MetaMMSTTSService.generateFramesForValidation(
            text: text,
            languageCode: languageCode,
            modelDirectory: modelDirectory
        )
    }

    public func generateMMSAudioForValidation(
        text: String,
        languageCode: String,
        modelDirectory: URL
    ) async throws -> GeneratedTTSAudio {
        let output = try await MetaMMSTTSService.generateToWAV(
            text: text,
            languageCode: languageCode,
            modelDirectory: modelDirectory
        )
        return GeneratedTTSAudio(
            url: output.url,
            frames: output.frames,
            sampleRate: output.sampleRate
        )
    }

    private static func readyPiperVoice(
        languageCode: String,
        modelDirectory: URL,
        voiceID: String?
    ) -> PiperVoiceDefinition? {
        PiperVoiceCatalog.readyVoice(
            preferredID: voiceID,
            languageCode: languageCode,
            root: modelDirectory
        )
    }

    public static func generateSystemAudioFramesForValidation(
        text: String,
        languageCode: String,
        rate: Double,
        pitch: Double,
        timeoutSeconds: TimeInterval = 60
    ) async throws -> Int {
        let output = try await generateSystemAudioForValidation(
            text: text,
            languageCode: languageCode,
            rate: rate,
            pitch: pitch,
            timeoutSeconds: timeoutSeconds
        )
        try? FileManager.default.removeItem(at: output.url)
        return output.frames
    }

    public static func generateSystemAudioForValidation(
        text: String,
        languageCode: String,
        rate: Double,
        pitch: Double,
        timeoutSeconds: TimeInterval = 60
    ) async throws -> GeneratedTTSAudio {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return GeneratedTTSAudio(url: FileManager.default.temporaryDirectory, frames: 0, sampleRate: 0)
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtranslator-system-tts-\(UUID().uuidString)")
            .appendingPathExtension("wav")

        return try await withCheckedThrowingContinuation { continuation in
            let synthesizer = AVSpeechSynthesizer()
            let utterance = AVSpeechUtterance(string: trimmed)
            utterance.voice = AppleVoiceSelector.selectedVoice(languageCode: languageCode)
            utterance.rate = min(max(Float(rate), AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
            utterance.pitchMultiplier = min(max(Float(pitch), 0.5), 2.0)
            utterance.volume = 1.0

            let lock = NSLock()
            var didResume = false
            var frames = 0
            var sampleRate = 0
            var outputFile: AVAudioFile?

            func resumeOnce(_ result: Result<GeneratedTTSAudio, Error>) {
                lock.lock()
                defer { lock.unlock() }
                guard !didResume else { return }
                didResume = true
                outputFile = nil
                switch result {
                case .success(let output):
                    continuation.resume(returning: output)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }

            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                resumeOnce(.failure(VTranslatorError.operationFailed("Apple system TTS production timed out.")))
            }

            synthesizer.write(utterance) { [synthesizer] buffer in
                _ = synthesizer
                guard !didResume else { return }
                guard let pcmBuffer = buffer as? AVAudioPCMBuffer else {
                    resumeOnce(.success(GeneratedTTSAudio(url: outputURL, frames: frames, sampleRate: sampleRate)))
                    return
                }
                if pcmBuffer.frameLength == 0 {
                    resumeOnce(.success(GeneratedTTSAudio(url: outputURL, frames: frames, sampleRate: sampleRate)))
                } else {
                    do {
                        if outputFile == nil {
                            sampleRate = Int(pcmBuffer.format.sampleRate)
                            outputFile = try AVAudioFile(forWriting: outputURL, settings: pcmBuffer.format.settings)
                        }
                        try outputFile?.write(from: pcmBuffer)
                        frames += Int(pcmBuffer.frameLength)
                    } catch {
                        resumeOnce(.failure(error))
                    }
                }
            }
        }
    }

    nonisolated static func isPiperTTS(repo: String) -> Bool {
        EngineCapabilityMatrix.isPiperTTS(repo: repo)
    }

    nonisolated static func shouldUseSystemTTS(repo: String, languageCode: String) -> Bool {
        EngineCapabilityMatrix.shouldUseSystemTTS(modelRepo: repo, languageCode: languageCode)
    }

    private static func isMLXTTSDirectoryReady(repo: String, directory: URL) -> Bool {
        _ = repo
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent("config.json").path)
    }
}

extension TTSService: SpeechSynthesizing {}
