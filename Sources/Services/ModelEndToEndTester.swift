import Foundation
import AVFoundation
import Combine
#if canImport(Darwin)
import Darwin
#endif

public struct ModelEndToEndStageTiming: Identifiable {
    public var id: String { name }
    public let name: String
    public let seconds: Double

    public var displayValue: String {
        String(format: "%.2fs", seconds)
    }
}

public struct ModelEndToEndReport {
    public let sourceLanguage: AppLanguage
    public let targetLanguage: AppLanguage
    public let recognizedText: String
    public let translatedText: String
    public let speechProvider: AIBackendProvider?
    public let translationProvider: AIBackendProvider?
    public let ttsProvider: AIBackendProvider?
    public let audioSampleCount: Int
    public let ttsAudioPreviewURL: URL?
    public let ttsAudioDurationSeconds: Double?
    public let totalSeconds: Double
    public let timings: [ModelEndToEndStageTiming]

    public var totalDisplayValue: String {
        String(format: "%.2fs", totalSeconds)
    }
}

public struct ModelEndToEndASRCandidate: Identifiable, Equatable, Hashable {
    public let backend: SpeechBackendPreference
    public let model: AIModelInfo?

    public var id: String {
        switch backend {
        case .appleSpeech:
            return "appleSpeech"
        case .moonshine, .mlxAudio:
            return model?.repo ?? backend.rawValue
        case .hybrid:
            return "hybridSpeech"
        }
    }

    public var title: String {
        switch backend {
        case .appleSpeech:
            return "Apple Speech"
        case .moonshine, .mlxAudio:
            return model?.name ?? backend.title
        case .hybrid:
            return backend.title
        }
    }

    public var modelName: String {
        model?.name ?? "System engine"
    }
}

public struct ModelEndToEndTranslationCandidate: Identifiable, Equatable, Hashable {
    public let route: AIBackendRouteStep
    public let model: AIModelInfo?

    public var id: String {
        switch route {
        case .appleFoundationModels:
            return "appleFoundationModels"
        case .appleTranslation:
            return "appleTranslation"
        case .mlxLocal:
            return model?.repo ?? "mlxLocal"
        }
    }

    public var title: String {
        switch route {
        case .appleFoundationModels:
            return "Apple Translation"
        case .appleTranslation:
            return "Apple Translation"
        case .mlxLocal:
            return model?.name ?? route.title
        }
    }

    public var modelName: String {
        model?.name ?? "System engine"
    }
}

public struct ModelEndToEndVoiceCandidate: Identifiable, Equatable, Hashable {
    public let backend: TTSBackendPreference
    public let model: AIModelInfo?
    public let piperVoice: PiperVoiceDefinition?

    public init(
        backend: TTSBackendPreference,
        model: AIModelInfo?,
        piperVoice: PiperVoiceDefinition? = nil
    ) {
        self.backend = backend
        self.model = model
        self.piperVoice = piperVoice
    }

    public var id: String {
        switch backend {
        case .system:
            return "system"
        case .piper, .metaMMS, .moonshine:
            if let piperVoice {
                return "\(model?.repo ?? backend.rawValue)|\(piperVoice.id)"
            }
            return model?.repo ?? backend.rawValue
        case .mlxAudio, .hybrid:
            return model?.repo ?? backend.rawValue
        }
    }

    public var title: String {
        switch backend {
        case .system:
            return "Apple System TTS"
        case .piper, .metaMMS, .moonshine:
            if let piperVoice {
                return piperVoice.displayName
            }
            return model?.name ?? backend.title
        case .mlxAudio, .hybrid:
            return model?.name ?? backend.title
        }
    }

    public var modelName: String {
        if let piperVoice {
            return "\(model?.name ?? backend.title) · \(piperVoice.gender.rawValue.capitalized)"
        }
        return model?.name ?? "System engine"
    }

    public var languagePreference: TTSLanguagePreference {
        TTSLanguagePreference(
            backend: backend,
            modelRepo: model?.repo,
            voiceID: piperVoice?.id
        )
    }
}

public enum ModelEndToEndStepKind: String, Identifiable, Equatable, Hashable {
    case asr = "ASR"
    case lm = "LM"
    case tts = "TTS"

    public var id: String { rawValue }
}

public struct ModelEndToEndStepSample: Identifiable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let sourceLanguage: AppLanguage
    public let targetLanguage: AppLanguage?
    public let inputText: String
    public let referenceText: String
    public let qualityKeywords: [String]
    public let scoresAgainstReference: Bool
    public let remoteASRAudioURL: URL?
    public let piperDemoVoice: PiperVoiceDefinition?

    public init(
        id: String,
        title: String,
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage?,
        inputText: String,
        referenceText: String,
        qualityKeywords: [String],
        scoresAgainstReference: Bool = true,
        remoteASRAudioURL: URL? = nil,
        piperDemoVoice: PiperVoiceDefinition? = nil
    ) {
        self.id = id
        self.title = title
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.inputText = inputText
        self.referenceText = referenceText
        self.qualityKeywords = qualityKeywords
        self.scoresAgainstReference = scoresAgainstReference
        self.remoteASRAudioURL = remoteASRAudioURL
        self.piperDemoVoice = piperDemoVoice
    }

    public var languageDisplayValue: String {
        let route: String
        if let targetLanguage {
            route = "\(sourceLanguage.name) -> \(targetLanguage.name)"
        } else {
            route = sourceLanguage.name
        }
        if title.isEmpty || title == route || title == sourceLanguage.name {
            return route
        }
        return "\(title) · \(route)"
    }
}

private struct OmniVoicePromptASRSampleDefinition: Equatable, Hashable, Sendable {
    let languageCode: String
    let audioPath: String
    let referenceText: String

    var audioURL: URL {
        URL(string: "https://zhu-han.github.io/omnivoice/\(audioPath)")!
    }
}

public struct ModelEndToEndStepCandidate: Identifiable, Equatable, Hashable {
    public let kind: ModelEndToEndStepKind
    public let id: String
    public let title: String
    public let engine: String
    public let modelName: String
    public let asr: ModelEndToEndASRCandidate?
    public let translation: ModelEndToEndTranslationCandidate?
    public let voice: ModelEndToEndVoiceCandidate?
}

public struct ModelEndToEndStepReport: Identifiable {
    public let candidate: ModelEndToEndStepCandidate
    public let sample: ModelEndToEndStepSample?
    public let provider: AIBackendProvider?
    public let outputPreview: String?
    public let referenceText: String?
    public let qualityScore: Double?
    public let qualitySummary: String?
    public let audioFrameCount: Int?
    public let audioDurationSeconds: Double?
    public let audioPreviewURL: URL?
    public let totalSeconds: Double?
    public let timings: [ModelEndToEndStageTiming]
    public let errorMessage: String?

    public var id: String {
        if let sample {
            return "\(candidate.id)|\(sample.id)"
        }
        return candidate.id
    }

    public var isSuccess: Bool {
        totalSeconds != nil && errorMessage == nil
    }

    public var totalDisplayValue: String {
        guard let totalSeconds else { return "Failed" }
        return String(format: "%.2fs", totalSeconds)
    }

    public var qualityDisplayValue: String {
        guard let qualityScore else { return "N/A" }
        return String(format: "%.0f%%", qualityScore * 100)
    }

    public var audioDurationDisplayValue: String? {
        guard let audioDurationSeconds else { return nil }
        return String(format: "%.2fs", audioDurationSeconds)
    }
}

public struct ModelEndToEndASRLanguageRecommendation: Identifiable {
    public let language: AppLanguage
    public let report: ModelEndToEndStepReport
    public let qualityScore: Double?
    public let speedSeconds: Double?
    public let reason: String

    public var id: String {
        EngineCapabilityMatrix.normalizedLanguageCode(language.code)
    }

    public var candidate: ModelEndToEndStepCandidate {
        report.candidate
    }

    public var qualityDisplayValue: String {
        guard let qualityScore else { return "N/A" }
        return String(format: "%.0f%%", qualityScore * 100)
    }

    public var speedDisplayValue: String {
        guard let speedSeconds else { return "N/A" }
        return String(format: "%.2fs", speedSeconds)
    }

    public var preference: ASRLanguagePreference? {
        guard let asr = candidate.asr else { return nil }
        return ASRLanguagePreference(backend: asr.backend, modelRepo: asr.model?.repo)
    }

    public var summary: String {
        "\(language.name): \(candidate.title) · Quality \(qualityDisplayValue) · Speed \(speedDisplayValue) · \(reason)"
    }
}

public struct ModelEndToEndTranslationLanguageRecommendation: Identifiable {
    public let sourceLanguage: AppLanguage
    public let targetLanguage: AppLanguage
    public let report: ModelEndToEndStepReport
    public let directionReports: [ModelEndToEndStepReport]
    public let qualityScore: Double?
    public let speedSeconds: Double?
    public let reason: String

    public var id: String {
        Self.pairID(source: sourceLanguage.code, target: targetLanguage.code)
    }

    public var candidate: ModelEndToEndStepCandidate {
        report.candidate
    }

    public var qualityDisplayValue: String {
        guard let qualityScore else { return "N/A" }
        return String(format: "%.0f%%", qualityScore * 100)
    }

    public var speedDisplayValue: String {
        guard let speedSeconds else { return "N/A" }
        return String(format: "%.2fs", speedSeconds)
    }

    public var preference: TranslationLanguagePreference? {
        guard let translation = candidate.translation else { return nil }
        let backend: AIBackendPreference
        switch translation.route {
        case .appleFoundationModels, .appleTranslation:
            backend = .appleTranslation
        case .mlxLocal:
            backend = .mlxLocal
        }
        return TranslationLanguagePreference(backend: backend, modelRepo: translation.model?.repo)
    }

    public var preferenceKeys: [String] {
        [
            AppSettingsSnapshot.translationPreferenceKey(
                source: sourceLanguage.code,
                target: targetLanguage.code
            ),
            AppSettingsSnapshot.translationPreferenceKey(
                source: targetLanguage.code,
                target: sourceLanguage.code
            )
        ]
    }

    public var summary: String {
        "\(sourceLanguage.name) <-> \(targetLanguage.name): \(candidate.title) · Quality \(qualityDisplayValue) · Speed \(speedDisplayValue) · \(reason)"
    }

    public static func pairID(source: String, target: String) -> String {
        let codes = [
            EngineCapabilityMatrix.normalizedLanguageCode(source),
            EngineCapabilityMatrix.normalizedLanguageCode(target)
        ].sorted()
        return "\(codes[0])<->\(codes[1])"
    }
}

public struct ModelEndToEndStepRecommendation {
    public let asr: ModelEndToEndStepReport?
    public let lm: ModelEndToEndStepReport?
    public let tts: ModelEndToEndStepReport?
    public let asrLanguageRecommendations: [ModelEndToEndASRLanguageRecommendation]
    public let lmLanguageRecommendations: [ModelEndToEndTranslationLanguageRecommendation]

    public init(
        asr: ModelEndToEndStepReport?,
        lm: ModelEndToEndStepReport?,
        tts: ModelEndToEndStepReport?,
        asrLanguageRecommendations: [ModelEndToEndASRLanguageRecommendation] = [],
        lmLanguageRecommendations: [ModelEndToEndTranslationLanguageRecommendation] = []
    ) {
        self.asr = asr
        self.lm = lm
        self.tts = tts
        self.asrLanguageRecommendations = asrLanguageRecommendations.sorted { $0.language.name < $1.language.name }
        self.lmLanguageRecommendations = lmLanguageRecommendations.sorted { $0.id < $1.id }
    }

    public var asrLanguagePreferences: [String: ASRLanguagePreference] {
        Dictionary(
            uniqueKeysWithValues: asrLanguageRecommendations.compactMap { recommendation in
                guard let preference = recommendation.preference else { return nil }
                return (recommendation.id, preference)
            }
        )
    }

    public var translationLanguagePreferences: [String: TranslationLanguagePreference] {
        var preferences: [(String, TranslationLanguagePreference)] = []
        for recommendation in lmLanguageRecommendations {
            guard let preference = recommendation.preference else { continue }
            preferences.append(
                contentsOf: recommendation.preferenceKeys.map { key in
                    (key, preference)
                }
            )
        }
        return Dictionary(
            preferences,
            uniquingKeysWith: { first, _ in
                first
            }
        )
    }

    public var summary: String {
        let asrSummary: String?
        if asrLanguageRecommendations.isEmpty {
            asrSummary = asr.map { "ASR: \($0.candidate.title)" }
        } else {
            asrSummary = "ASR: \(asrLanguageRecommendations.map { "\($0.language.name) -> \($0.candidate.title)" }.joined(separator: ", "))"
        }
        let lmSummary: String?
        if lmLanguageRecommendations.isEmpty {
            lmSummary = lm.map { "LM: \($0.candidate.title)" }
        } else {
            lmSummary = "LM: \(lmLanguageRecommendations.map { "\($0.sourceLanguage.name)<->\($0.targetLanguage.name) -> \($0.candidate.title)" }.joined(separator: ", "))"
        }

        return [
            asrSummary,
            lmSummary,
            tts.map { "TTS: \($0.candidate.title)" }
        ]
        .compactMap { $0 }
        .joined(separator: " / ")
    }
}

public enum BundledEndToEndAudio {
    public static let resourceName = "vtranslator-e2e-en"
    public static let vietnameseASRResourceName = "vtranslator-asr-vi"
    public static let chineseASRResourceName = "vtranslator-asr-zh"
    public static let fileExtension = "wav"

    public static func load16kMonoPCM(bundle: Bundle? = nil) throws -> [Float] {
        try load16kMonoPCM(resourceName: resourceName, bundle: bundle)
    }

    public static func loadVietnameseASR16kMonoPCM(bundle: Bundle? = nil) throws -> [Float] {
        try load16kMonoPCM(resourceName: vietnameseASRResourceName, bundle: bundle)
    }

    public static func loadChineseASR16kMonoPCM(bundle: Bundle? = nil) throws -> [Float] {
        try load16kMonoPCM(resourceName: chineseASRResourceName, bundle: bundle)
    }

    public static func loadPiperDemo16kMonoPCM(for voice: PiperVoiceDefinition) async throws -> [Float] {
        guard let url = voice.sampleURL else {
            throw VTranslatorError.operationFailed("Piper demo audio is missing for \(voice.displayName).")
        }
        return try await loadRemote16kMonoPCM(url: url, cacheID: "piper-demo-\(voice.id)")
    }

    public static func loadRemote16kMonoPCM(url: URL, cacheID: String) async throws -> [Float] {
        let (data, response) = try await URLSession.shared.data(from: url)
        if let httpResponse = response as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode) {
            throw VTranslatorError.operationFailed("Remote ASR audio download failed: HTTP \(httpResponse.statusCode).")
        }

        let safeID = cacheID.replacingOccurrences(
            of: #"[^A-Za-z0-9_-]+"#,
            with: "-",
            options: .regularExpression
        )
        let fileExtension = url.pathExtension.isEmpty ? "mp3" : url.pathExtension
        let localURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtranslator-asr-audio-\(safeID)-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
        try data.write(to: localURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: localURL) }

        return try load16kMonoPCM(audioURL: localURL)
    }

    public static func vietnameseASRReferenceText() -> String {
        "Xin chào, tôi đang kiểm tra nhận dạng tiếng Việt trên V Translator."
    }

    public static func chineseASRReferenceText() -> String {
        "你好，这是 V Translator 中文语音识别测试。"
    }

    private static func load16kMonoPCM(resourceName: String, bundle: Bundle? = nil) throws -> [Float] {
        let bundle = bundle ?? defaultBundle
        guard let url = bundle.url(forResource: resourceName, withExtension: fileExtension) else {
            throw VTranslatorError.operationFailed("Bundled test audio \(resourceName).\(fileExtension) is missing.")
        }

        return try load16kMonoPCM(audioURL: url)
    }

    private static func load16kMonoPCM(audioURL: URL) throws -> [Float] {
        let audioFile = try AVAudioFile(forReading: audioURL)
        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: audioFile.processingFormat,
            frameCapacity: AVAudioFrameCount(audioFile.length)
        ) else {
            throw VTranslatorError.operationFailed("Unable to read test audio.")
        }
        try audioFile.read(into: inputBuffer)

        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            throw VTranslatorError.operationFailed("Unable to prepare test audio format.")
        }

        guard let converter = AVAudioConverter(from: audioFile.processingFormat, to: outputFormat) else {
            throw VTranslatorError.operationFailed("Unable to convert bundled test audio.")
        }

        let outputCapacity = AVAudioFrameCount(
            ceil(Double(inputBuffer.frameLength) * outputFormat.sampleRate / audioFile.processingFormat.sampleRate)
        ) + 1
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputCapacity) else {
            throw VTranslatorError.operationFailed("Unable to allocate converted test audio.")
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
            throw VTranslatorError.operationFailed(conversionError.localizedDescription)
        }

        let frameLength = Int(outputBuffer.frameLength)
        guard frameLength > 0, let channelData = outputBuffer.floatChannelData else {
            throw VTranslatorError.operationFailed("Converted test audio is empty.")
        }
        return Array(UnsafeBufferPointer(start: channelData[0], count: frameLength))
    }

    private static var defaultBundle: Bundle {
        #if SWIFT_PACKAGE
        return .module
        #else
        return .main
        #endif
    }
}

private struct TranslationPairCandidateScore {
    let representative: ModelEndToEndStepReport
    let directionReports: [ModelEndToEndStepReport]
    let qualityScore: Double?
    let speedSeconds: Double?
}

@MainActor
public final class ModelEndToEndTester: ObservableObject {
    @Published public private(set) var isRunning = false
    @Published public private(set) var statusMessage = "Ready"
    @Published public private(set) var report: ModelEndToEndReport?
    @Published public private(set) var stepReports: [ModelEndToEndStepReport] = []
    @Published public private(set) var stepRecommendation: ModelEndToEndStepRecommendation?
    @Published public private(set) var errorMessage: String?

    private let modelManager: ModelManager
    private let settings: AppSettings
    private let benchmarkWhisperRecognizer = WhisperRecognizer()
    private let currentTranslationEngine = TranslationEngine()

    public init(modelManager: ModelManager, settings: AppSettings) {
        self.modelManager = modelManager
        self.settings = settings
    }

    public func run() async {
        guard !isRunning else { return }
        isRunning = true
        report = nil
        stepReports = []
        stepRecommendation = nil
        errorMessage = nil
        statusMessage = "Starting"

        let totalStartedAt = Date()
        var timings: [ModelEndToEndStageTiming] = []

        do {
            let currentSample = try currentTestASRSample()
            let audio = try await measure("Load test audio", timings: &timings) {
                try await Self.audioSamples(for: currentSample)
            }

            let sourceLanguage = currentSample.sourceLanguage
            let targetLanguage = currentTestTargetLanguage(for: sourceLanguage)

            let speech: SpeechRecognitionResult
            do {
                let candidate = currentASRCandidate(for: sourceLanguage)
                speech = try await runASRStep(
                    candidate,
                    audio: audio,
                    sourceLanguage: sourceLanguage,
                    timings: &timings,
                    releaseAfterRun: false
                )
            }

            let translation: TranslationResult
            do {
                let candidate = currentTranslationCandidate(source: sourceLanguage, target: targetLanguage)
                translation = try await runLMStep(
                    candidate,
                    sample: ModelEndToEndStepSample(
                        id: "current-lm-\(sourceLanguage.code)-\(targetLanguage.code)",
                        title: "\(sourceLanguage.name) to \(targetLanguage.name)",
                        sourceLanguage: sourceLanguage,
                        targetLanguage: targetLanguage,
                        inputText: speech.text,
                        referenceText: "",
                        qualityKeywords: []
                    ),
                    timings: &timings,
                    translationEngine: currentTranslationEngine,
                    releaseAfterRun: false
                )
            }

            let ttsOutput: (provider: AIBackendProvider, frames: Int, preview: String, audioURL: URL?, durationSeconds: Double?)
            do {
                let candidate = currentVoiceCandidate(for: targetLanguage)
                ttsOutput = try await runTTSStep(
                    candidate,
                    sample: ModelEndToEndStepSample(
                        id: "current-tts-\(targetLanguage.code)",
                        title: targetLanguage.name,
                        sourceLanguage: targetLanguage,
                        targetLanguage: nil,
                        inputText: translation.translatedText,
                        referenceText: translation.translatedText,
                        qualityKeywords: []
                    ),
                    timings: &timings
                )
            }

            let ttsProvider = ttsOutput.provider
            let ttsPreviewURL = ttsOutput.audioURL
            let ttsPreviewDuration = ttsOutput.durationSeconds

            report = ModelEndToEndReport(
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage,
                recognizedText: speech.text,
                translatedText: translation.translatedText,
                speechProvider: speech.provider,
                translationProvider: translation.provider,
                ttsProvider: ttsProvider,
                audioSampleCount: audio.count,
                ttsAudioPreviewURL: ttsPreviewURL,
                ttsAudioDurationSeconds: ttsPreviewDuration,
                totalSeconds: Date().timeIntervalSince(totalStartedAt),
                timings: timings
            )
            statusMessage = "Passed"
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "Failed"
        }

        isRunning = false
    }

    public func prewarmCurrentTest() async {
        guard !isRunning else { return }
        do {
            let currentSample = try currentTestASRSample()
            let sourceLanguage = currentSample.sourceLanguage
            let targetLanguage = currentTestTargetLanguage(for: sourceLanguage)
            await prewarmCurrentASR(currentASRCandidate(for: sourceLanguage), sourceLanguage: sourceLanguage)
            await prewarmCurrentTranslation(
                currentTranslationCandidate(source: sourceLanguage, target: targetLanguage)
            )
            await prewarmCurrentTTS(currentVoiceCandidate(for: targetLanguage), targetLanguage: targetLanguage)
            _ = AppleVoiceSelector.selectedVoice(languageCode: targetLanguage.ttsCode)
        } catch {
            return
        }
    }

    public func runStepBenchmarks() async {
        guard !isRunning else { return }
        isRunning = true
        report = nil
        stepReports = []
        stepRecommendation = nil
        errorMessage = nil
        statusMessage = "Starting"

        let originalWhisper = modelManager.selectedWhisperModel
        let originalTranslation = modelManager.selectedTranslationModel
        let originalTTS = modelManager.selectedTTSModel
        let originalTTSBackend = settings.snapshot.ttsBackendPreference

        do {
            let audio = try BundledEndToEndAudio.load16kMonoPCM()
            let sourceLanguage = Self.testSourceLanguage()
            let targetLanguage = Self.testTargetLanguage(
                primary: settings.primaryLanguage,
                partner: settings.partnerLanguage
            )
            let candidates = Self.stepCandidates(targetLanguage: targetLanguage)

            for (index, candidate) in candidates.enumerated() {
                statusMessage = "Testing \(index + 1)/\(candidates.count)"
                do {
                    let result = try await runStepCandidate(
                        candidate,
                        audio: audio,
                        sourceLanguage: sourceLanguage,
                        targetLanguage: targetLanguage
                    )
                    stepReports.append(result)
                } catch {
                    stepReports.append(
                        ModelEndToEndStepReport(
                            candidate: candidate,
                            sample: nil,
                            provider: nil,
                            outputPreview: nil,
                            referenceText: nil,
                            qualityScore: nil,
                            qualitySummary: nil,
                            audioFrameCount: nil,
                            audioDurationSeconds: nil,
                            audioPreviewURL: nil,
                            totalSeconds: nil,
                            timings: [],
                            errorMessage: error.localizedDescription
                        )
                    )
                }
            }

            stepRecommendation = Self.stepRecommendation(from: stepReports)
            statusMessage = stepRecommendation == nil ? "No pass" : "Recommended"
            if stepRecommendation == nil {
                errorMessage = "No benchmark step completed successfully."
            }
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = "Failed"
        }

        await restoreSelection(
            whisper: originalWhisper,
            translation: originalTranslation,
            tts: originalTTS,
            ttsBackend: originalTTSBackend
        )
        isRunning = false
    }

    public func runASRStageBenchmarks() async {
        await runStageBenchmarks(kinds: [.asr])
    }

    public func runTranslationStageBenchmarks() async {
        await runStageBenchmarks(kinds: [.lm])
    }

    public func runTTSStageBenchmarks() async {
        await runStageBenchmarks(kinds: [.tts])
    }

    private func runStageBenchmarks(kinds: [ModelEndToEndStepKind]) async {
        guard !isRunning else { return }
        isRunning = true
        report = nil
        stepReports = []
        stepRecommendation = nil
        errorMessage = nil
        statusMessage = "Starting"

        let originalWhisper = modelManager.selectedWhisperModel
        let originalTranslation = modelManager.selectedTranslationModel
        let originalTTS = modelManager.selectedTTSModel
        let originalTTSBackend = settings.snapshot.ttsBackendPreference

        let samplesByKind = stageBenchmarkSamplesByKind(for: kinds)
        var asrAudioCache: [String: [Float]] = [:]

        let totalCount = samplesByKind.reduce(0) { count, item in
            count + item.1.reduce(0) { sampleCount, sample in
                sampleCount + stageBenchmarkCandidates(kind: item.0, sample: sample).count
            }
        }

        var completedCount = 0
        for (kind, samples) in samplesByKind {
            for sample in samples {
                let candidates = stageBenchmarkCandidates(kind: kind, sample: sample)

                for candidate in candidates {
                    completedCount += 1
                    statusMessage = "Testing \(completedCount)/\(max(totalCount, 1))"
                    Self.logStageBenchmarkStart(
                        kind: kind,
                        sample: sample,
                        candidate: candidate,
                        index: completedCount,
                        total: totalCount
                    )
                    do {
                        let result: ModelEndToEndStepReport
                        if kind == .asr {
                            let audio: [Float]
                            if let cachedAudio = asrAudioCache[sample.id] {
                                audio = cachedAudio
                            } else {
                                audio = try await Self.audioSamples(for: sample)
                                asrAudioCache[sample.id] = audio
                            }
                            result = try await runStepCandidate(candidate, sample: sample, overrideASRAudio: audio)
                        } else {
                            result = try await runStepCandidate(candidate, sample: sample)
                        }
                        stepReports.append(result)
                    } catch {
                        stepReports.append(
                            ModelEndToEndStepReport(
                                candidate: candidate,
                                sample: sample,
                                provider: nil,
                                outputPreview: nil,
                                referenceText: sample.referenceText,
                                qualityScore: nil,
                                qualitySummary: nil,
                                audioFrameCount: nil,
                                audioDurationSeconds: nil,
                                audioPreviewURL: nil,
                                totalSeconds: nil,
                                timings: [],
                                errorMessage: error.localizedDescription
                            )
                        )
                    }
                }
            }
        }

        stepRecommendation = Self.stepRecommendation(from: stepReports)
        statusMessage = stepReports.contains(where: \.isSuccess) ? "Stage compared" : "No pass"
        if !stepReports.contains(where: \.isSuccess) {
            if kinds == [.asr] && totalCount == 0 {
                errorMessage = "No downloaded ASR language model is available for OmniVoice prompt ASR tests."
            } else {
                errorMessage = "No benchmark stage completed successfully."
            }
        }

        await restoreSelection(
            whisper: originalWhisper,
            translation: originalTranslation,
            tts: originalTTS,
            ttsBackend: originalTTSBackend
        )
        isRunning = false
    }

    nonisolated private static func logStageBenchmarkStart(
        kind: ModelEndToEndStepKind,
        sample: ModelEndToEndStepSample,
        candidate: ModelEndToEndStepCandidate,
        index: Int,
        total: Int
    ) {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("--run-tts-stage-benchmark")
            || ProcessInfo.processInfo.environment["RUN_TTS_STAGE_BENCHMARK"] == "1"
            || ProcessInfo.processInfo.environment["VTRANSLATOR_RUN_TTS_STAGE_BENCHMARK"] == "1" else {
            return
        }
        let voiceID = candidate.voice?.piperVoice?.id ?? ""
        let repo = candidate.voice?.model?.repo
            ?? candidate.asr?.model?.repo
            ?? candidate.translation?.model?.repo
            ?? ""
        print("TTS_STAGE_CANDIDATE_START index=\(index)/\(total) kind=\(kind.rawValue) sample=\(sample.id) language=\(sample.sourceLanguage.ttsCode) candidate=\(candidate.title) engine=\(candidate.engine) repo=\(repo) voice=\(voiceID)")
        fflush(stdout)
        #endif
    }

    func stageBenchmarkSamplesByKind(
        for kinds: [ModelEndToEndStepKind]
    ) -> [(ModelEndToEndStepKind, [ModelEndToEndStepSample])] {
        let commonLanguages = settings.commonLanguages
        let samplesByKind: [(ModelEndToEndStepKind, [ModelEndToEndStepSample])] = [
            (
                ModelEndToEndStepKind.asr,
                Self.asrBenchmarkSamples(commonLanguages: commonLanguages).filter {
                    !stageBenchmarkCandidates(kind: .asr, sample: $0).isEmpty
                }
            ),
            (ModelEndToEndStepKind.lm, Self.translationBenchmarkSamples(commonLanguages: commonLanguages)),
            (ModelEndToEndStepKind.tts, Self.ttsBenchmarkSamples(commonLanguages: commonLanguages))
        ]
        return samplesByKind.filter { kinds.contains($0.0) }
    }

    func stageBenchmarkCandidates(
        kind: ModelEndToEndStepKind,
        sample: ModelEndToEndStepSample
    ) -> [ModelEndToEndStepCandidate] {
        let target = sample.targetLanguage ?? sample.sourceLanguage
        let candidates = Self.stepCandidates(
            sourceLanguage: sample.sourceLanguage,
            targetLanguage: target
        )
        .filter { $0.kind == kind }

        if kind == .tts {
            return candidates.filter { isDownloadedTTSCandidate($0, language: target) }
        }

        guard kind == .asr else { return candidates }

        let readyLocalCandidates = candidates.filter { candidate in
            guard let asr = candidate.asr else { return false }
            return isDownloadedASRCandidate(asr, language: sample.sourceLanguage)
        }
        guard !readyLocalCandidates.isEmpty else { return [] }

        return candidates.filter { candidate in
            guard let asr = candidate.asr else { return false }
            return asr.backend == .appleSpeech
                || isDownloadedASRCandidate(asr, language: sample.sourceLanguage)
        }
    }

    private func isDownloadedTTSCandidate(
        _ candidate: ModelEndToEndStepCandidate,
        language: AppLanguage
    ) -> Bool {
        guard let voice = candidate.voice else { return false }
        switch voice.backend {
        case .system:
            return true
        case .piper:
            guard let model = voice.model,
                  modelManager.isTTSModelReady(model) else {
                return false
            }
            let root = modelManager.ttsModelDirectory(for: model)
            if let piperVoice = voice.piperVoice {
                return piperVoice.isReadyForSynthesis(root: root)
            }
            return PiperVoiceCatalog.readyVoice(for: language.ttsCode, root: root) != nil
        case .metaMMS:
            guard let model = voice.model,
                  modelManager.isTTSModelReady(model),
                  EngineCapabilityMatrix.supportsMMSTTS(languageCode: language.ttsCode) else {
                return false
            }
            return MetaMMSTTSService.isReady(
                languageCode: language.ttsCode,
                modelDirectory: modelManager.ttsModelDirectory(for: model)
            )
        case .mlxAudio:
            guard let model = voice.model,
                  modelManager.isTTSModelReady(model),
                  EngineCapabilityMatrix.supportsMLXTTS(modelRepo: model.repo, languageCode: language.ttsCode) else {
                return false
            }
            return Self.isMLXTTSDirectoryReady(model: model, directory: modelManager.ttsModelDirectory(for: model))
        case .moonshine, .hybrid:
            return false
        }
    }

    private func isDownloadedASRCandidate(
        _ candidate: ModelEndToEndASRCandidate,
        language: AppLanguage
    ) -> Bool {
        guard let model = candidate.model else { return false }
        switch candidate.backend {
        case .mlxAudio:
            return modelManager.isSpeechModelReady(model)
        case .moonshine:
            return false
        case .appleSpeech, .hybrid:
            return false
        }
    }

    nonisolated public static func testSourceLanguage() -> AppLanguage {
        LanguageCatalog.language(for: "en")
    }

    nonisolated public static func testTargetLanguage(primary: AppLanguage, partner: AppLanguage) -> AppLanguage {
        primary.code == "en" ? partner : primary
    }

    nonisolated public static func benchmarkSourceText() -> String {
        "Hello, this is a V Translator end-to-end test."
    }

    nonisolated public static func benchmarkTTSOutputText(for language: AppLanguage) -> String {
        switch language.code {
        case "zh":
            return "你好，这是 V Translator 端到端测试。"
        case "vi":
            return "Xin chao, day la bai kiem tra dau cuoi cua V Translator."
        default:
            return benchmarkSourceText()
        }
    }

    private func currentTestASRSample() throws -> ModelEndToEndStepSample {
        let samples = Self.asrBenchmarkSamples(commonLanguages: settings.commonLanguages)
        let preferredCodes = [
            settings.partnerLanguage.code,
            settings.primaryLanguage.code
        ] + settings.commonLanguages.map(\.code)
        for code in preferredCodes {
            let normalized = EngineCapabilityMatrix.normalizedLanguageCode(code)
            if let sample = samples.first(where: {
                EngineCapabilityMatrix.normalizedLanguageCode($0.sourceLanguage.code) == normalized
            }) {
                return sample
            }
        }
        guard let fallback = Self.asrBenchmarkSamples().first else {
            throw VTranslatorError.operationFailed("No ASR prompt audio is available for current test.")
        }
        return fallback
    }

    private func currentTestTargetLanguage(for sourceLanguage: AppLanguage) -> AppLanguage {
        if settings.primaryLanguage.code != sourceLanguage.code {
            return settings.primaryLanguage
        }
        if settings.partnerLanguage.code != sourceLanguage.code {
            return settings.partnerLanguage
        }
        return Self.translationBenchmarkSamples(commonLanguages: settings.commonLanguages)
            .first { $0.sourceLanguage.code == sourceLanguage.code }?
            .targetLanguage
            ?? Self.testTargetLanguage(primary: settings.primaryLanguage, partner: settings.partnerLanguage)
    }

    private func currentASRCandidate(for sourceLanguage: AppLanguage) -> ModelEndToEndASRCandidate {
        let preference = settings.snapshot.speechBackendPreference == .hybrid
            ? settings.snapshot.asrLanguagePreference(for: sourceLanguage.code)
            : nil
        if settings.snapshot.speechBackendPreference == .hybrid {
            if let preferred = preference.flatMap({
                currentPreferredASRCandidate($0, sourceLanguage: sourceLanguage)
            }) {
                return preferred
            }
            if Self.supportsOfflineAppleSpeech(language: sourceLanguage) {
                return ModelEndToEndASRCandidate(backend: .appleSpeech, model: nil)
            }
            if let model = Self.defaultMLXASRModel(for: sourceLanguage, selected: modelManager.selectedWhisperModel),
               modelManager.isSpeechModelReady(model) {
                return ModelEndToEndASRCandidate(backend: .mlxAudio, model: model)
            }
        }
        let backend = preference?.backend ?? settings.snapshot.speechBackendPreference
        switch backend {
        case .appleSpeech:
            return ModelEndToEndASRCandidate(backend: .appleSpeech, model: nil)
        case .moonshine:
            let model = Self.defaultMLXASRModel(for: sourceLanguage, selected: modelManager.selectedWhisperModel)
                ?? ModelManager.qwen3ASRGGUFModel
            return ModelEndToEndASRCandidate(backend: .mlxAudio, model: model)
        case .mlxAudio:
            let model = preference?.modelRepo.flatMap(ModelManager.whisperModel(repo:))
                ?? Self.defaultMLXASRModel(for: sourceLanguage, selected: modelManager.selectedWhisperModel)
                ?? ModelManager.qwen3ASRGGUFModel
            return ModelEndToEndASRCandidate(backend: .mlxAudio, model: model)
        case .hybrid:
            if let selected = Self.defaultASRModel(for: sourceLanguage, selected: modelManager.selectedWhisperModel) {
                return ModelEndToEndASRCandidate(backend: Self.asrBackend(for: selected), model: selected)
            }
            if Self.supportsOfflineAppleSpeech(language: sourceLanguage) {
                return ModelEndToEndASRCandidate(backend: .appleSpeech, model: nil)
            }
            return ModelEndToEndASRCandidate(backend: .mlxAudio, model: modelManager.selectedWhisperModel)
        }
    }

    private func currentTranslationCandidate(
        source: AppLanguage,
        target: AppLanguage
    ) -> ModelEndToEndTranslationCandidate {
        let preference = settings.snapshot.backendPreference == .hybrid
            ? settings.snapshot.translationLanguagePreference(source: source.code, target: target.code)
            : nil
        if settings.snapshot.backendPreference == .hybrid {
            if let preferred = preference.flatMap({
                currentPreferredTranslationCandidate($0, source: source, target: target)
            }) {
                return preferred
            }
            let model = modelManager.selectedTranslationModel
            if modelManager.isTranslationModelReady(model),
               EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: model.repo,
                sourceCode: source.code,
                targetCode: target.code
               ) {
                return ModelEndToEndTranslationCandidate(route: .mlxLocal, model: model)
            }
            return ModelEndToEndTranslationCandidate(route: .appleTranslation, model: nil)
        }
        let backend = preference?.backend ?? settings.snapshot.backendPreference
        switch backend {
        case .mlxLocal:
            let model = preference?.modelRepo.flatMap(ModelManager.translationModel(repo:))
                ?? modelManager.selectedTranslationModel
            return ModelEndToEndTranslationCandidate(route: .mlxLocal, model: model)
        case .hybrid:
            if EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: modelManager.selectedTranslationModel.repo,
                sourceCode: source.code,
                targetCode: target.code
            ) {
                return ModelEndToEndTranslationCandidate(route: .mlxLocal, model: modelManager.selectedTranslationModel)
            }
            return ModelEndToEndTranslationCandidate(route: .appleTranslation, model: nil)
        case .appleFoundationModels, .appleNative, .appleTranslation:
            return ModelEndToEndTranslationCandidate(route: .appleTranslation, model: nil)
        }
    }

    private func currentVoiceCandidate(for language: AppLanguage) -> ModelEndToEndVoiceCandidate {
        let preference = settings.snapshot.ttsLanguagePreference(for: language.code)
        if let preference,
           preference.backend != .system,
           preference.backend != .hybrid,
           let voiceID = preference.voiceID,
           !voiceID.isEmpty {
            let model = preference.modelRepo.flatMap(ModelManager.ttsModel(repo:))
                ?? modelManager.selectedTTSModel
            return ModelEndToEndVoiceCandidate(
                backend: preference.backend,
                model: preference.backend == .system ? nil : model,
                piperVoice: resolvedPiperVoice(preferredID: preference.voiceID, language: language, model: model)
            )
        }
        let manualPreference: TTSLanguagePreference? = nil
        let backend = preference?.backend ?? settings.snapshot.ttsBackendPreference
        switch backend {
        case .system:
            return ModelEndToEndVoiceCandidate(backend: .system, model: nil)
        case .piper:
            let model = preference?.modelRepo.flatMap(ModelManager.ttsModel(repo:))
                ?? ModelManager.piperTTSModel
            let voice = resolvedPiperVoice(preferredID: preference?.voiceID, language: language, model: model)
            return ModelEndToEndVoiceCandidate(backend: .piper, model: model, piperVoice: voice)
        case .mlxAudio:
            let model = preference?.modelRepo.flatMap(ModelManager.ttsModel(repo:))
                ?? modelManager.selectedTTSModel
            return ModelEndToEndVoiceCandidate(backend: .mlxAudio, model: model)
        case .metaMMS:
            let model = preference?.modelRepo.flatMap(ModelManager.ttsModel(repo:))
                ?? ModelManager.metaMMSTTSModel
            return ModelEndToEndVoiceCandidate(backend: .metaMMS, model: model)
        case .moonshine:
            return ModelEndToEndVoiceCandidate(backend: .system, model: nil)
        case .hybrid:
            if let preference = manualPreference {
                let model = preference.modelRepo.flatMap(ModelManager.ttsModel(repo:))
                    ?? modelManager.selectedTTSModel
                return ModelEndToEndVoiceCandidate(
                    backend: preference.backend,
                    model: preference.backend == .system ? nil : model,
                    piperVoice: resolvedPiperVoice(preferredID: preference.voiceID, language: language, model: model)
                )
            }
            let localBackend = TranslationPipeline.preferredLocalTTSBackend(languageCode: language.ttsCode) ?? .piper
            switch localBackend {
            case .piper:
                let model = ModelManager.piperTTSModel
                return ModelEndToEndVoiceCandidate(
                    backend: .piper,
                    model: model,
                    piperVoice: resolvedPiperVoice(preferredID: nil, language: language, model: model)
                )
            case .metaMMS:
                return ModelEndToEndVoiceCandidate(backend: .metaMMS, model: ModelManager.metaMMSTTSModel)
            case .mlxAudio, .system, .moonshine, .hybrid:
                return ModelEndToEndVoiceCandidate(backend: .piper, model: ModelManager.piperTTSModel)
            }
        }
    }

    private func resolvedPiperVoice(
        preferredID: String?,
        language: AppLanguage,
        model: AIModelInfo
    ) -> PiperVoiceDefinition? {
        guard EngineCapabilityMatrix.isPiperTTS(repo: model.repo) else {
            return preferredID.flatMap(PiperVoiceCatalog.voice(id:))
        }
        let root = modelManager.ttsModelDirectory(for: model)
        return PiperVoiceCatalog.readyVoice(
            preferredID: preferredID,
            languageCode: language.ttsCode,
            root: root
        ) ?? preferredID.flatMap(PiperVoiceCatalog.voice(id:))
            ?? PiperVoiceCatalog.voice(for: language.ttsCode)
    }

    private func currentPreferredASRCandidate(
        _ preference: ASRLanguagePreference,
        sourceLanguage: AppLanguage
    ) -> ModelEndToEndASRCandidate? {
        switch preference.backend {
        case .appleSpeech:
            return ModelEndToEndASRCandidate(backend: .appleSpeech, model: nil)
        case .moonshine:
            return nil
        case .mlxAudio:
            let model = preference.modelRepo.flatMap(ModelManager.whisperModel(repo:))
                ?? Self.defaultMLXASRModel(for: sourceLanguage, selected: modelManager.selectedWhisperModel)
            guard let model,
                  modelManager.isSpeechModelReady(model),
                  Self.supportsASRModel(model, language: sourceLanguage) else {
                return nil
            }
            return ModelEndToEndASRCandidate(backend: .mlxAudio, model: model)
        case .hybrid:
            return nil
        }
    }

    private func currentPreferredTranslationCandidate(
        _ preference: TranslationLanguagePreference,
        source: AppLanguage,
        target: AppLanguage
    ) -> ModelEndToEndTranslationCandidate? {
        switch preference.backend {
        case .appleFoundationModels, .appleNative, .appleTranslation:
            return ModelEndToEndTranslationCandidate(route: .appleTranslation, model: nil)
        case .mlxLocal:
            let model = preference.modelRepo.flatMap(ModelManager.translationModel(repo:))
                ?? modelManager.selectedTranslationModel
            guard modelManager.isTranslationModelReady(model),
                  EngineCapabilityMatrix.supportsMLXTranslation(
                    modelRepo: model.repo,
                    sourceCode: source.code,
                    targetCode: target.code
                  ) else {
                return nil
            }
            return ModelEndToEndTranslationCandidate(route: .mlxLocal, model: model)
        case .hybrid:
            return nil
        }
    }

    nonisolated public static func requiresLocalTTS(
        backend: TTSBackendPreference,
        modelRepo: String,
        languageCode: String
    ) -> Bool {
        switch backend {
        case .piper:
            return EngineCapabilityMatrix.isPiperTTS(repo: modelRepo)
                && EngineCapabilityMatrix.supportsPiperTTS(languageCode: languageCode)
        case .metaMMS:
            return EngineCapabilityMatrix.isMMSTTS(repo: modelRepo)
                && EngineCapabilityMatrix.supportsMMSTTS(languageCode: languageCode)
        case .mlxAudio:
            return EngineCapabilityMatrix.supportsMLXTTS(modelRepo: modelRepo, languageCode: languageCode)
        case .moonshine, .system, .hybrid:
            return false
        }
    }

    nonisolated public static func stepCandidates(targetLanguage: AppLanguage) -> [ModelEndToEndStepCandidate] {
        stepCandidates(sourceLanguage: LanguageCatalog.language(for: "en"), targetLanguage: targetLanguage)
    }

    nonisolated public static func stepCandidates(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) -> [ModelEndToEndStepCandidate] {
        let asrCandidates = ModelManager.whisperModels
                .filter { supportsASRModel($0, language: sourceLanguage) }
                .map { ModelEndToEndASRCandidate(backend: asrBackend(for: $0), model: $0) }
            + offlineAppleSpeechCandidates(language: sourceLanguage)
        let translationCandidates = [
            ModelEndToEndTranslationCandidate(route: .appleTranslation, model: nil)
        ] + ModelManager.translationModels
            .filter {
                EngineCapabilityMatrix.supportsMLXTranslation(
                    modelRepo: $0.repo,
                    sourceCode: sourceLanguage.code,
                    targetCode: targetLanguage.code
                )
            }
            .map { ModelEndToEndTranslationCandidate(route: .mlxLocal, model: $0) }
        let voiceCandidates = stepTTSCandidates(for: targetLanguage)

        return asrCandidates.map {
            ModelEndToEndStepCandidate(
                kind: .asr,
                id: "asr|\($0.id)",
                title: $0.title,
                engine: $0.backend.title,
                modelName: $0.modelName,
                asr: $0,
                translation: nil,
                voice: nil
            )
        } + translationCandidates.map {
            ModelEndToEndStepCandidate(
                kind: .lm,
                id: "lm|\($0.id)",
                title: $0.title,
                engine: $0.route.title,
                modelName: $0.modelName,
                asr: nil,
                translation: $0,
                voice: nil
            )
        } + voiceCandidates.map {
            ModelEndToEndStepCandidate(
                kind: .tts,
                id: "tts|\($0.id)",
                title: $0.title,
                engine: $0.backend.title,
                modelName: $0.modelName,
                asr: nil,
                translation: nil,
                voice: $0
            )
        }
    }

    nonisolated private static func stepTTSCandidates(for language: AppLanguage) -> [ModelEndToEndVoiceCandidate] {
        let system = [ModelEndToEndVoiceCandidate(backend: .system, model: nil)]
        let localCandidates = ModelManager.ttsModels.flatMap { model -> [ModelEndToEndVoiceCandidate] in
            guard supportsTTSModel(model, language: language) else { return [] }
            let backend = ttsBackend(for: model)
            guard backend == .piper else {
                return [ModelEndToEndVoiceCandidate(backend: backend, model: model)]
            }
            let voices = PiperVoiceCatalog.voices(for: language.ttsCode)
            guard !voices.isEmpty else {
                return [ModelEndToEndVoiceCandidate(backend: backend, model: model)]
            }
            return voices.map {
                ModelEndToEndVoiceCandidate(backend: backend, model: model, piperVoice: $0)
            }
        }
        return system + localCandidates
    }

    nonisolated public static func asrBenchmarkSamples() -> [ModelEndToEndStepSample] {
        asrBenchmarkSamples(commonLanguages: nil)
    }

    nonisolated public static func asrBenchmarkSamples(commonLanguages: [AppLanguage]?) -> [ModelEndToEndStepSample] {
        let commonCodes = commonLanguages.map {
            Set($0.map { EngineCapabilityMatrix.normalizedLanguageCode($0.code) })
        }
        return omnivoicePromptASRSampleDefinitions.map { definition in
            let sourceLanguage = LanguageCatalog.language(for: definition.languageCode)
            return ModelEndToEndStepSample(
                id: "asr-omnivoice-\(definition.languageCode)",
                title: "OmniVoice prompt",
                sourceLanguage: sourceLanguage,
                targetLanguage: nil,
                inputText: definition.referenceText,
                referenceText: definition.referenceText,
                qualityKeywords: [],
                scoresAgainstReference: true,
                remoteASRAudioURL: definition.audioURL
            )
        }
        .filter { sample in
            commonCodes?.contains(EngineCapabilityMatrix.normalizedLanguageCode(sample.sourceLanguage.code)) ?? true
        }
    }

    nonisolated private static let omnivoicePromptASRSampleDefinitions: [OmniVoicePromptASRSampleDefinition] = [
        .init(
            languageCode: "en",
            audioPath: "audios/seedtts/prompt/seedtts_ref_en_3.wav",
            referenceText: "You don't know how much trouble you've gotten yourself into? Look, if one of the others get to you first, they'll report you. Alpha Grant has a search out. And if they see you on human territory, they'll be shunned."
        ),
        .init(
            languageCode: "zh",
            audioPath: "audios/seedtts/prompt/seedtts_ref_zh_2.wav",
            referenceText: "事情怎么这么多啊！明天又要开会了，做不完啊！说了你又不听，听又不懂，懂又不做，做又做错，错又不认，认又不改，改又不服，不服又不说，你说叫我怎么办？"
        ),
        .init(
            languageCode: "ja",
            audioPath: "audios/minimax/prompt/common_voice_ja_40899872.mp3",
            referenceText: "議員内閣制と大統領制の違いは、立法府と行政府の関係にある。議員内閣制では、国民から選挙で選ばれた議員が議会を構成し、議会の多数派から首相が指名され、首相が内閣を組織する。"
        ),
        .init(
            languageCode: "es",
            audioPath: "audios/fleurs/prompt/es_fleurs_es_419_18415054103001228749.wav",
            referenceText: "En la cúspide de una de las montañas al norte de La Meca, yace una cueva totalmente abstraída del resto del planeta."
        ),
        .init(
            languageCode: "ko",
            audioPath: "audios/minimax/prompt/common_voice_ko_41341820.mp3",
            referenceText: "그러나 나 같은 명상을 즐기는 사람에게는 다른 데서 구하기 힘들도록 온갖 것을 가진 집이었습니다."
        ),
        .init(
            languageCode: "vi",
            audioPath: "audios/fleurs/prompt/vi_fleurs_vi_vn_5080253653527714871.wav",
            referenceText: "Họ thường cung cấp những thức ăn, đồ uống và giải trí đặc biệt để giữ khách hàng thoải mái, và giữ họ ở lại."
        ),
        .init(
            languageCode: "id",
            audioPath: "audios/fleurs/prompt/id_fleurs_id_id_10030207972417551421.wav",
            referenceText: "Semua nomina, di samping kata Sie untuk Anda, selalu dimulai dengan huruf kapital, bahkan di tengah kalimat."
        ),
        .init(
            languageCode: "ms",
            audioPath: "audios/fleurs/prompt/ms_fleurs_ms_my_11905645566001229462.wav",
            referenceText: "Atom tertentu mempunyai nukleus yang tidak stabil yang bermaksud ia boleh terpisah dengan sedikit atau tanpa sentuhan."
        ),
        .init(
            languageCode: "th",
            audioPath: "audios/fleurs/prompt/th_fleurs_th_th_12454841202875400668.wav",
            referenceText: "เขาไม่ได้กำหนดตัวเลขสำหรับการตัดงบประมาณ โดยกล่าวว่าการกำหนดจะขึ้นอยู่กับผลผลิตทางเศรษฐกิจของจีน"
        ),
        .init(
            languageCode: "uk",
            audioPath: "audios/fleurs/prompt/uk_fleurs_uk_ua_13121319791550323993.wav",
            referenceText: "Це сімейні, інколи велелюдні пляжі з великою кількістю магазинчиків уздовж узбережжя. Купатися безпечно."
        ),
        .init(
            languageCode: "ar",
            audioPath: "audios/fleurs/prompt/ar_fleurs_ar_eg_9008327299026004526.wav",
            referenceText: "بدأت الثقافات والقبائل القديمة في الاحتفاظ بها لسهولة الوصول إلى الحليب والشعر واللحوم والجلود."
        )
    ]

    nonisolated private static let translationReferenceTexts: [String: String] = [
        AppSettingsSnapshot.translationPreferenceKey(source: "en", target: "zh"):
            "你不知道自己惹了多大的麻烦吗？听着，如果其他人先找到你，他们会举报你。阿尔法格兰特已经派人在找你了。如果他们看到你出现在人类领地上，你会被驱逐。",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "en"):
            "Why are there so many things going on? There is another meeting tomorrow, and I cannot finish everything. I told you but you would not listen; you listened but did not understand; you understood but did not act; you acted but made mistakes; you made mistakes but would not admit them; you admitted them but would not change; you changed but were still unconvinced; you were unconvinced but would not say anything. What am I supposed to do?",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "ja"):
            "どうしてこんなにやることが多いの？明日また会議があるのに、終わらないよ。言っても聞かないし、聞いても分からないし、分かってもやらないし、やっても間違えるし、間違えても認めないし、認めても直さないし、直しても納得しないし、納得しなくても何も言わない。どうすればいいの？",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "es"):
            "¿Por qué hay tantas cosas? Mañana hay otra reunión y no puedo terminarlo todo. Te lo digo y no escuchas; escuchas y no entiendes; entiendes y no haces nada; lo haces y te equivocas; te equivocas y no lo admites; lo admites y no cambias; cambias y sigues sin estar convencido; no estás convencido y no dices nada. ¿Qué se supone que debo hacer?",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "ko"):
            "왜 이렇게 일이 많은 거야? 내일 또 회의가 있는데 다 못 끝내겠어. 말해도 듣지 않고, 들어도 이해하지 못하고, 이해해도 하지 않고, 해도 틀리고, 틀려도 인정하지 않고, 인정해도 고치지 않고, 고쳐도 납득하지 않고, 납득하지 못해도 아무 말도 안 하니, 나더러 어떻게 하라는 거야?",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "vi"):
            "Sao lại có nhiều việc thế này? Ngày mai lại phải họp, tôi làm không xong. Nói thì bạn không nghe, nghe thì không hiểu, hiểu thì không làm, làm thì làm sai, sai thì không nhận, nhận rồi lại không sửa, sửa rồi vẫn không phục, không phục lại không nói, bạn bảo tôi phải làm sao?",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "id"):
            "Mengapa ada begitu banyak hal? Besok ada rapat lagi, dan saya tidak bisa menyelesaikan semuanya. Sudah diberi tahu tetapi kamu tidak mendengarkan; mendengarkan tetapi tidak mengerti; mengerti tetapi tidak melakukan; melakukan tetapi salah; salah tetapi tidak mengaku; mengaku tetapi tidak memperbaiki; memperbaiki tetapi masih tidak puas; tidak puas tetapi tidak mengatakan apa-apa. Menurutmu saya harus bagaimana?",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "ms"):
            "Kenapa begitu banyak perkara? Esok ada mesyuarat lagi, dan saya tidak sempat menyiapkan semuanya. Sudah diberitahu tetapi kamu tidak mendengar; mendengar tetapi tidak faham; faham tetapi tidak buat; buat tetapi salah; salah tetapi tidak mengaku; mengaku tetapi tidak baiki; baiki tetapi masih tidak puas hati; tidak puas hati tetapi tidak berkata apa-apa. Kamu mahu saya buat apa?",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "th"):
            "ทำไมมีเรื่องเยอะขนาดนี้นะ พรุ่งนี้ก็ต้องประชุมอีกแล้ว ทำไม่ทันแล้ว บอกแล้วคุณก็ไม่ฟัง ฟังแล้วก็ไม่เข้าใจ เข้าใจแล้วก็ไม่ทำ ทำแล้วก็ทำผิด ผิดแล้วก็ไม่ยอมรับ ยอมรับแล้วก็ไม่แก้ แก้แล้วก็ยังไม่พอใจ ไม่พอใจแล้วก็ไม่พูด คุณจะให้ฉันทำอย่างไร?",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "uk"):
            "Чому справ так багато? Завтра знову нарада, а я не встигаю все доробити. Кажу тобі, але ти не слухаєш; слухаєш, але не розумієш; розумієш, але не робиш; робиш, але помиляєшся; помиляєшся, але не визнаєш; визнаєш, але не виправляєш; виправляєш, але все одно не погоджуєшся; не погоджуєшся, але нічого не кажеш. Що мені робити?",
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "ar"):
            "لماذا توجد كل هذه الأمور؟ غدًا لدينا اجتماع آخر، ولا أستطيع إنهاء كل شيء. أخبرك فلا تستمع؛ تستمع فلا تفهم؛ تفهم فلا تفعل؛ تفعل فتخطئ؛ تخطئ فلا تعترف؛ تعترف فلا تصحح؛ تصحح ولا تقتنع؛ لا تقتنع ولا تقول شيئًا. ماذا تريدني أن أفعل؟",
        AppSettingsSnapshot.translationPreferenceKey(source: "ja", target: "zh"):
            "议会内阁制和总统制的区别在于立法机关与行政机关的关系。议会内阁制中，由国民选举产生的议员组成议会，首相由议会多数派提名，并由首相组织内阁。",
        AppSettingsSnapshot.translationPreferenceKey(source: "es", target: "zh"):
            "在麦加北部一座山的山顶上，有一个与世界其他地方完全隔绝的洞穴。",
        AppSettingsSnapshot.translationPreferenceKey(source: "ko", target: "zh"):
            "然而，对于像我这样喜欢冥想的人来说，这所房子拥有在别处难以找到的一切。",
        AppSettingsSnapshot.translationPreferenceKey(source: "vi", target: "zh"):
            "他们通常提供特别的食物、饮料和娱乐，让顾客保持舒适并愿意留下来。",
        AppSettingsSnapshot.translationPreferenceKey(source: "id", target: "zh"):
            "所有名词，除了表示“您”的 Sie 一词外，总是以大写字母开头，即使在句子中间也是如此。",
        AppSettingsSnapshot.translationPreferenceKey(source: "ms", target: "zh"):
            "某些原子具有不稳定的原子核，这意味着它们可以在很少或没有接触的情况下分裂。",
        AppSettingsSnapshot.translationPreferenceKey(source: "th", target: "zh"):
            "他没有给出削减预算的具体数字，并表示具体数额将取决于中国的经济产出。",
        AppSettingsSnapshot.translationPreferenceKey(source: "uk", target: "zh"):
            "这些是适合家庭、有时人很多的海滩，沿着海岸有许多小商店。游泳是安全的。",
        AppSettingsSnapshot.translationPreferenceKey(source: "ar", target: "zh"):
            "古老的文化和部落开始饲养它们，以便更容易获得牛奶、毛发、肉和皮革。"
    ]

    nonisolated private static let translationQualityKeywords: [String: [String]] = [
        AppSettingsSnapshot.translationPreferenceKey(source: "en", target: "zh"):
            ["麻烦", "举报", "格兰特", "人类领地", "驱逐"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "en"):
            ["meeting", "finish", "listen", "understand", "mistake", "admit", "change"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "ja"):
            ["会議", "聞かない", "分からない", "間違", "認め"],
        AppSettingsSnapshot.translationPreferenceKey(source: "ja", target: "zh"):
            ["议会", "内阁制", "总统制", "立法", "行政"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "es"):
            ["reunión", "escuchas", "entiendes", "equivocas", "admites"],
        AppSettingsSnapshot.translationPreferenceKey(source: "es", target: "zh"):
            ["麦加", "北部", "山顶", "洞穴", "隔绝"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "ko"):
            ["회의", "듣지", "이해", "틀리고", "인정"],
        AppSettingsSnapshot.translationPreferenceKey(source: "ko", target: "zh"):
            ["冥想", "房子", "别处", "找到"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "vi"):
            ["họp", "nghe", "hiểu", "làm", "sai", "sửa"],
        AppSettingsSnapshot.translationPreferenceKey(source: "vi", target: "zh"):
            ["食物", "饮料", "娱乐", "顾客", "舒适", "留下"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "id"):
            ["rapat", "mendengarkan", "mengerti", "salah", "memperbaiki"],
        AppSettingsSnapshot.translationPreferenceKey(source: "id", target: "zh"):
            ["名词", "Sie", "大写", "字母", "句子"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "ms"):
            ["mesyuarat", "mendengar", "faham", "salah", "baiki"],
        AppSettingsSnapshot.translationPreferenceKey(source: "ms", target: "zh"):
            ["原子", "不稳定", "原子核", "分裂", "接触"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "th"):
            ["ประชุม", "ไม่ฟัง", "เข้าใจ", "ทำผิด", "แก้"],
        AppSettingsSnapshot.translationPreferenceKey(source: "th", target: "zh"):
            ["削减", "预算", "数字", "取决", "经济产出"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "uk"):
            ["нарада", "слухаєш", "розумієш", "помиляєшся", "виправляєш"],
        AppSettingsSnapshot.translationPreferenceKey(source: "uk", target: "zh"):
            ["家庭", "海滩", "商店", "游泳", "安全"],
        AppSettingsSnapshot.translationPreferenceKey(source: "zh", target: "ar"):
            ["اجتماع", "تستمع", "تفهم", "تخطئ", "تعترف"],
        AppSettingsSnapshot.translationPreferenceKey(source: "ar", target: "zh"):
            ["文化", "部落", "牛奶", "肉", "皮革"]
    ]

    nonisolated private static func promptTranslationQualityKeywords(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) -> [String] {
        translationQualityKeywords[
            AppSettingsSnapshot.translationPreferenceKey(
                source: sourceLanguage.code,
                target: targetLanguage.code
            )
        ] ?? []
    }

    nonisolated private static let vietnameseTranscriptScalars = Set(
        "ăâđêôơưĂÂĐÊÔƠƯáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵÁÀẢÃẠẮẰẲẴẶẤẦẨẪẬÉÈẺẼẸẾỀỂỄỆÍÌỈĨỊÓÒỎÕỌỐỒỔỖỘỚỜỞỠỢÚÙỦŨỤỨỪỬỮỰÝỲỶỸỴ"
            .unicodeScalars
    )

    nonisolated private static let vietnameseTranscriptMarkers: Set<String> = [
        "ban", "cap", "cho", "cua", "cung", "duoc", "giu", "hang", "khach", "khong",
        "la", "mai", "nguoi", "nhung", "thich", "thoai", "thuong", "thuc", "tieng",
        "toi", "va", "viet"
    ]

    nonisolated private static let vietnameseTranscriptStopwords: Set<String> = [
        "ay", "bi", "cac", "cho", "cua", "da", "de", "den", "duoc", "hay", "ho",
        "hon", "khi", "kia", "la", "ma", "minh", "mot", "nay", "neu", "nhu", "nhung",
        "o", "ra", "rat", "sau", "thi", "toi", "trong", "tu", "va", "vao", "ve", "voi"
    ]

    nonisolated private static let vietnameseShortContentTokens: Set<String> = [
        "an", "do"
    ]

    nonisolated public static func translationBenchmarkSamples() -> [ModelEndToEndStepSample] {
        translationBenchmarkSamples(commonLanguages: nil)
    }

    nonisolated public static func translationBenchmarkSamples(commonLanguages: [AppLanguage]?) -> [ModelEndToEndStepSample] {
        let promptSamples = asrBenchmarkSamples(commonLanguages: commonLanguages)
        let sampleByLanguageCode = Dictionary(
            uniqueKeysWithValues: promptSamples.map {
                (EngineCapabilityMatrix.normalizedLanguageCode($0.sourceLanguage.code), $0)
            }
        )
        let orderedLanguages = commonLanguages ?? promptSamples.map(\.sourceLanguage)
        let orderedCodes = orderedLanguages
            .map { EngineCapabilityMatrix.normalizedLanguageCode($0.code) }
            .filter { sampleByLanguageCode[$0] != nil }
        let anchorCode = orderedCodes.contains("zh") ? "zh" : orderedCodes.first
        guard let anchorCode,
              let anchorSample = sampleByLanguageCode[anchorCode] else {
            return []
        }

        var samples: [ModelEndToEndStepSample] = []
        for languageCode in orderedCodes where languageCode != anchorCode {
            guard let languageSample = sampleByLanguageCode[languageCode] else { continue }
            if let forward = promptTranslationSample(from: languageSample, to: anchorSample.sourceLanguage) {
                samples.append(forward)
            }
            if let reverse = promptTranslationSample(from: anchorSample, to: languageSample.sourceLanguage) {
                samples.append(reverse)
            }
        }
        return samples
    }

    nonisolated private static func promptTranslationSample(
        from sample: ModelEndToEndStepSample,
        to targetLanguage: AppLanguage
    ) -> ModelEndToEndStepSample? {
        let referenceText = promptTranslationReferenceText(
            sourceLanguage: sample.sourceLanguage,
            targetLanguage: targetLanguage
        )
        guard !referenceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return ModelEndToEndStepSample(
            id: "lm-\(sample.id)-\(targetLanguage.code)",
            title: "OmniVoice prompt translation",
            sourceLanguage: sample.sourceLanguage,
            targetLanguage: targetLanguage,
            inputText: sample.referenceText,
            referenceText: referenceText,
            qualityKeywords: promptTranslationQualityKeywords(
                sourceLanguage: sample.sourceLanguage,
                targetLanguage: targetLanguage
            )
        )
    }

    nonisolated public static func ttsBenchmarkSamples() -> [ModelEndToEndStepSample] {
        ttsBenchmarkSamples(commonLanguages: nil)
    }

    nonisolated public static func ttsBenchmarkSamples(commonLanguages: [AppLanguage]?) -> [ModelEndToEndStepSample] {
        asrBenchmarkSamples(commonLanguages: commonLanguages).map { sample in
            ModelEndToEndStepSample(
                id: "tts-\(sample.id)",
                title: "OmniVoice prompt voice",
                sourceLanguage: sample.sourceLanguage,
                targetLanguage: nil,
                inputText: sample.referenceText,
                referenceText: sample.referenceText,
                qualityKeywords: []
            )
        }
    }

    nonisolated private static func promptTranslationTargetLanguage(
        for sourceLanguage: AppLanguage,
        commonLanguages: [AppLanguage]?
    ) -> AppLanguage? {
        let available = commonLanguages ?? LanguageCatalog.defaultCommonLanguageCodes.map {
            LanguageCatalog.language(for: $0)
        }
        let availableCodes = Set(available.map { EngineCapabilityMatrix.normalizedLanguageCode($0.code) })
        if sourceLanguage.code == "zh", availableCodes.contains("en") {
            return LanguageCatalog.language(for: "en")
        }
        if sourceLanguage.code != "zh", availableCodes.contains("zh") {
            return LanguageCatalog.language(for: "zh")
        }
        return available.first { EngineCapabilityMatrix.normalizedLanguageCode($0.code) != EngineCapabilityMatrix.normalizedLanguageCode(sourceLanguage.code) }
    }

    nonisolated private static func promptTranslationReferenceText(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) -> String {
        translationReferenceTexts[
            AppSettingsSnapshot.translationPreferenceKey(
                source: sourceLanguage.code,
                target: targetLanguage.code
            )
        ] ?? ""
    }

    nonisolated public static func transcriptAccuracy(_ recognized: String, reference: String) -> Double {
        let referenceWords = normalizedTranscriptWords(reference)
        let recognizedWords = normalizedTranscriptWords(recognized)
        guard !referenceWords.isEmpty else { return recognizedWords.isEmpty ? 1.0 : 0.0 }
        let wordScore = wordAccuracy(referenceWords: referenceWords, recognizedWords: recognizedWords)
        if shouldUseCharacterFallback(reference) {
            return max(wordScore, transcriptCharacterSimilarity(recognized: recognized, reference: reference))
        }
        if isLikelyVietnameseTranscript(reference) {
            return vietnameseTranscriptAccuracy(
                recognized: recognized,
                reference: reference,
                referenceWords: referenceWords,
                recognizedWords: recognizedWords,
                wordScore: wordScore
            )
        }
        return wordScore
    }

    nonisolated public static func translationQualityScore(
        _ output: String,
        reference: String,
        keywords: [String]
    ) -> Double? {
        if let keywordScore = keywordQualityScore(output, keywords: keywords) {
            return keywordScore
        }
        guard !reference.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return transcriptAccuracy(output, reference: reference)
    }

    nonisolated public static func keywordQualityScore(_ output: String, keywords: [String]) -> Double? {
        guard !keywords.isEmpty else { return nil }
        let normalizedOutput = normalizedQualityText(output)
        let matches = keywords.filter {
            normalizedOutput.contains(normalizedQualityText($0))
        }
        return Double(matches.count) / Double(keywords.count)
    }

    public static func audioSamples(for sample: ModelEndToEndStepSample) async throws -> [Float] {
        if let remoteURL = sample.remoteASRAudioURL {
            guard !sample.referenceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw VTranslatorError.operationFailed("Remote ASR transcript is missing for \(sample.title).")
            }
            return try await BundledEndToEndAudio.loadRemote16kMonoPCM(url: remoteURL, cacheID: sample.id)
        }

        if let voice = sample.piperDemoVoice {
            guard !sample.referenceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw VTranslatorError.operationFailed("Piper demo transcript is missing for \(voice.displayName).")
            }
            return try await BundledEndToEndAudio.loadPiperDemo16kMonoPCM(for: voice)
        }

        switch sample.id {
        case "asr-en", "asr-current":
            return try BundledEndToEndAudio.load16kMonoPCM()
        case "asr-vi":
            return try BundledEndToEndAudio.loadVietnameseASR16kMonoPCM()
        case "asr-zh":
            return try BundledEndToEndAudio.loadChineseASR16kMonoPCM()
        default:
            throw VTranslatorError.operationFailed("No bundled ASR audio for \(sample.title).")
        }
    }

    nonisolated public static func asrRecognitionSeconds(from timings: [ModelEndToEndStageTiming]) -> Double? {
        timings.first {
            $0.name == "ASR" || $0.name == "ASR Apple Speech"
        }?.seconds
    }

    nonisolated public static func stepRecommendation(
        from reports: [ModelEndToEndStepReport]
    ) -> ModelEndToEndStepRecommendation? {
        func best(_ kind: ModelEndToEndStepKind) -> ModelEndToEndStepReport? {
            reports
                .filter { $0.candidate.kind == kind && $0.isSuccess }
                .min { ($0.totalSeconds ?? .greatestFiniteMagnitude) < ($1.totalSeconds ?? .greatestFiniteMagnitude) }
        }

        let asrLanguageRecommendations = asrLanguageRecommendations(from: reports)
        let lmLanguageRecommendations = translationLanguageRecommendations(from: reports)
        let hasSampledTTSReports = reports.contains {
            $0.candidate.kind == .tts && $0.isSuccess && $0.sample != nil
        }
        let recommendation = ModelEndToEndStepRecommendation(
            asr: asrLanguageRecommendations.isEmpty ? best(.asr) : nil,
            lm: lmLanguageRecommendations.isEmpty ? best(.lm) : nil,
            tts: hasSampledTTSReports ? nil : best(.tts),
            asrLanguageRecommendations: asrLanguageRecommendations,
            lmLanguageRecommendations: lmLanguageRecommendations
        )
        return recommendation.asr == nil
            && recommendation.lm == nil
            && recommendation.tts == nil
            && recommendation.asrLanguageRecommendations.isEmpty
            && recommendation.lmLanguageRecommendations.isEmpty
            ? nil
            : recommendation
    }

    nonisolated public static func asrLanguageRecommendations(
        from reports: [ModelEndToEndStepReport]
    ) -> [ModelEndToEndASRLanguageRecommendation] {
        let grouped = Dictionary(grouping: reports) { report in
            report.sample.map { EngineCapabilityMatrix.normalizedLanguageCode($0.sourceLanguage.code) } ?? ""
        }

        return grouped.compactMap { languageCode, languageReports in
            guard !languageCode.isEmpty else { return nil }
            return asrLanguageRecommendation(from: languageReports)
        }
        .sorted { $0.language.name < $1.language.name }
    }

    nonisolated private static func asrLanguageRecommendation(
        from reports: [ModelEndToEndStepReport]
    ) -> ModelEndToEndASRLanguageRecommendation? {
        let successful = reports.filter { report in
            report.candidate.kind == .asr && report.isSuccess && report.sample != nil
        }
        guard !successful.isEmpty, let sample = successful.first?.sample else { return nil }

        let qualityScored = successful.filter { $0.qualityScore != nil }
        let candidates = qualityScored.isEmpty ? successful : qualityScored
        let selected: ModelEndToEndStepReport
        let reason: String
        if let bestQuality = candidates.compactMap(\.qualityScore).max() {
            let closeQualityCandidates = candidates.filter { report in
                bestQuality - (report.qualityScore ?? 0) < 0.10
            }
            let speedPool = closeQualityCandidates.isEmpty ? candidates : closeQualityCandidates
            selected = speedPool.min(by: asrSpeedSort) ?? candidates[0]
            reason = speedPool.count < candidates.count
                ? "quality gap >= 10%, selected higher accuracy"
                : "quality gap < 10%, selected faster ASR"
        } else {
            selected = candidates.min(by: asrSpeedSort) ?? candidates[0]
            reason = "quality unavailable, selected faster ASR"
        }

        return ModelEndToEndASRLanguageRecommendation(
            language: sample.sourceLanguage,
            report: selected,
            qualityScore: selected.qualityScore,
            speedSeconds: asrRecommendationSpeedSeconds(for: selected),
            reason: reason
        )
    }

    nonisolated public static func translationLanguageRecommendations(
        from reports: [ModelEndToEndStepReport]
    ) -> [ModelEndToEndTranslationLanguageRecommendation] {
        let grouped = Dictionary(grouping: reports) { report in
            guard let sample = report.sample,
                  let targetLanguage = sample.targetLanguage,
                  report.candidate.kind == .lm else {
                return ""
            }
            return ModelEndToEndTranslationLanguageRecommendation.pairID(
                source: sample.sourceLanguage.code,
                target: targetLanguage.code
            )
        }

        return grouped.compactMap { key, languageReports in
            guard !key.isEmpty else { return nil }
            return translationLanguageRecommendation(from: languageReports)
        }
        .sorted { $0.id < $1.id }
    }

    nonisolated private static func translationLanguageRecommendation(
        from reports: [ModelEndToEndStepReport]
    ) -> ModelEndToEndTranslationLanguageRecommendation? {
        let attempted = reports.filter { report in
            report.candidate.kind == .lm && report.sample?.targetLanguage != nil
        }
        let directionKeys = Set(attempted.compactMap(translationDirectionKey))
        guard !attempted.isEmpty,
              !directionKeys.isEmpty else {
            return nil
        }

        let candidateGroups = Dictionary(grouping: attempted) { $0.candidate.id }
        let aggregatedCandidates = candidateGroups.compactMap { _, candidateReports -> TranslationPairCandidateScore? in
            let successful = candidateReports.filter(\.isSuccess)
            let successfulDirectionKeys = Set(successful.compactMap(translationDirectionKey))
            guard !successful.isEmpty,
                  successfulDirectionKeys == directionKeys,
                  let representative = successful.sorted(by: translationDirectionSort).first else {
                return nil
            }

            return TranslationPairCandidateScore(
                representative: representative,
                directionReports: successful.sorted(by: translationDirectionSort),
                qualityScore: bidirectionalTranslationQualityScore(for: successful),
                speedSeconds: bidirectionalTranslationSpeedSeconds(for: successful)
            )
        }
        guard !aggregatedCandidates.isEmpty,
              let firstReport = aggregatedCandidates.first?.representative,
              let sourceLanguage = firstReport.sample?.sourceLanguage,
              let targetLanguage = firstReport.sample?.targetLanguage else {
            return nil
        }

        let qualityScored = aggregatedCandidates.filter { $0.qualityScore != nil }
        let candidates = qualityScored.isEmpty ? aggregatedCandidates : qualityScored
        let selected: TranslationPairCandidateScore
        let reason: String
        if let bestQuality = candidates.compactMap(\.qualityScore).max() {
            let closeQualityCandidates = candidates.filter { score in
                bestQuality - (score.qualityScore ?? 0) < 0.10
            }
            let speedPool = closeQualityCandidates.isEmpty ? candidates : closeQualityCandidates
            selected = speedPool.min(by: translationPairSpeedSort) ?? candidates[0]
            reason = speedPool.count < candidates.count
                ? "bidirectional quality gap >= 10%, selected higher quality"
                : "bidirectional quality gap < 10%, selected faster translation"
        } else {
            selected = candidates.min(by: translationPairSpeedSort) ?? candidates[0]
            reason = "bidirectional quality unavailable, selected faster translation"
        }

        return ModelEndToEndTranslationLanguageRecommendation(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            report: selected.representative,
            directionReports: selected.directionReports,
            qualityScore: selected.qualityScore,
            speedSeconds: selected.speedSeconds,
            reason: reason
        )
    }

    nonisolated private static func asrSpeedSort(
        _ lhs: ModelEndToEndStepReport,
        _ rhs: ModelEndToEndStepReport
    ) -> Bool {
        let lhsSeconds = asrRecommendationSpeedSeconds(for: lhs) ?? .greatestFiniteMagnitude
        let rhsSeconds = asrRecommendationSpeedSeconds(for: rhs) ?? .greatestFiniteMagnitude
        if lhsSeconds == rhsSeconds {
            return lhs.candidate.title < rhs.candidate.title
        }
        return lhsSeconds < rhsSeconds
    }

    nonisolated private static func asrRecommendationSpeedSeconds(
        for report: ModelEndToEndStepReport
    ) -> Double? {
        asrRecognitionSeconds(from: report.timings) ?? report.totalSeconds
    }

    nonisolated private static func translationSpeedSort(
        _ lhs: ModelEndToEndStepReport,
        _ rhs: ModelEndToEndStepReport
    ) -> Bool {
        let lhsSeconds = translationRecommendationSpeedSeconds(for: lhs) ?? .greatestFiniteMagnitude
        let rhsSeconds = translationRecommendationSpeedSeconds(for: rhs) ?? .greatestFiniteMagnitude
        if lhsSeconds == rhsSeconds {
            return lhs.candidate.title < rhs.candidate.title
        }
        return lhsSeconds < rhsSeconds
    }

    nonisolated private static func translationPairSpeedSort(
        _ lhs: TranslationPairCandidateScore,
        _ rhs: TranslationPairCandidateScore
    ) -> Bool {
        let lhsSeconds = lhs.speedSeconds ?? .greatestFiniteMagnitude
        let rhsSeconds = rhs.speedSeconds ?? .greatestFiniteMagnitude
        if lhsSeconds == rhsSeconds {
            return lhs.representative.candidate.title < rhs.representative.candidate.title
        }
        return lhsSeconds < rhsSeconds
    }

    nonisolated private static func translationDirectionSort(
        _ lhs: ModelEndToEndStepReport,
        _ rhs: ModelEndToEndStepReport
    ) -> Bool {
        let lhsKey = translationDirectionKey(for: lhs) ?? ""
        let rhsKey = translationDirectionKey(for: rhs) ?? ""
        if lhsKey == rhsKey {
            return lhs.candidate.title < rhs.candidate.title
        }
        return lhsKey < rhsKey
    }

    nonisolated private static func translationDirectionKey(
        for report: ModelEndToEndStepReport
    ) -> String? {
        guard let sample = report.sample,
              let targetLanguage = sample.targetLanguage else {
            return nil
        }
        return AppSettingsSnapshot.translationPreferenceKey(
            source: sample.sourceLanguage.code,
            target: targetLanguage.code
        )
    }

    nonisolated private static func bidirectionalTranslationQualityScore(
        for reports: [ModelEndToEndStepReport]
    ) -> Double? {
        let scores = reports.compactMap(\.qualityScore)
        guard scores.count == reports.count,
              let worstScore = scores.min() else {
            return nil
        }
        return worstScore
    }

    nonisolated private static func bidirectionalTranslationSpeedSeconds(
        for reports: [ModelEndToEndStepReport]
    ) -> Double? {
        let speeds = reports.compactMap(translationRecommendationSpeedSeconds)
        guard speeds.count == reports.count else {
            return nil
        }
        return speeds.reduce(0, +)
    }

    nonisolated private static func translationRecommendationSpeedSeconds(
        for report: ModelEndToEndStepReport
    ) -> Double? {
        report.timings.first {
            $0.name == "Translate" || $0.name == "Translate Apple Translation"
        }?.seconds ?? report.totalSeconds
    }

    private func measure<T>(
        _ name: String,
        timings: inout [ModelEndToEndStageTiming],
        operation: () async throws -> T
    ) async throws -> T {
        statusMessage = name
        let startedAt = Date()
        do {
            let value = try await operation()
            timings.append(.init(name: name, seconds: Date().timeIntervalSince(startedAt)))
            return value
        } catch {
            timings.append(.init(name: name, seconds: Date().timeIntervalSince(startedAt)))
            throw error
        }
    }

    private func requireReady(_ state: ModelState, name: String) throws {
        if case .ready = state {
            return
        }
        throw VTranslatorError.modelMissing(name)
    }

    private func speakAndWait(_ text: String, language: AppLanguage) async throws -> AIBackendProvider? {
            try await speakAndWait(
                text,
                language: language,
                backend: settings.snapshot.ttsBackendPreference,
                ttsModel: modelManager.selectedTTSModel
            )
    }

    private func produceTTSForValidation(
        _ text: String,
        language: AppLanguage,
        backend: TTSBackendPreference,
        ttsModel: AIModelInfo?
    ) async throws -> (provider: AIBackendProvider, frames: Int) {
        let model = ttsModel ?? modelManager.selectedTTSModel
        let useSystem: () async throws -> (AIBackendProvider, Int) = {
            let frames = try await TTSService.generateSystemAudioFramesForValidation(
                text: text,
                languageCode: language.ttsCode,
                rate: self.settings.snapshot.systemTTSRate,
                pitch: self.settings.snapshot.systemTTSPitch
            )
            return (.systemTTS, frames)
        }

        if TTSService.shouldUseSystemTTS(repo: model.repo, languageCode: language.ttsCode) {
            let result = try await useSystem()
            return (result.0, result.1)
        }

        switch backend {
        case .piper:
            guard EngineCapabilityMatrix.isPiperTTS(repo: model.repo) else {
                let result = try await useSystem()
                return (result.0, result.1)
            }
            try requireReady(modelManager.ttsState, name: model.name)
            let frames = try await generatePiperTTSFrames(text: text, language: language, model: model)
            return (.piperTTS, frames)
        case .metaMMS:
            guard EngineCapabilityMatrix.isMMSTTS(repo: model.repo),
                  EngineCapabilityMatrix.supportsMMSTTS(languageCode: language.ttsCode) else {
                let result = try await useSystem()
                return (result.0, result.1)
            }
            try requireReady(modelManager.ttsState, name: model.name)
            let frames = try await generateMMSTTSFrames(text: text, language: language, model: model)
            return (.metaMMSTTS, frames)
        case .moonshine:
            let result = try await useSystem()
            return (result.0, result.1)
        case .system:
            let result = try await useSystem()
            return (result.0, result.1)
        case .mlxAudio:
            try requireReady(modelManager.ttsState, name: model.name)
            let frames = try await generateMLXTTSFrames(text: text, language: language, model: model)
            return (Self.resolvedLocalTTSProvider(for: model.repo), frames)
        case .hybrid:
            if EngineCapabilityMatrix.isPiperTTS(repo: model.repo),
               modelManager.ttsState == .ready,
               PiperVoiceCatalog.readyVoice(for: language.ttsCode, root: modelManager.ttsModelDirectory(for: model)) != nil {
                let frames = try await generatePiperTTSFrames(text: text, language: language, model: model)
                return (.piperTTS, frames)
            }
            if EngineCapabilityMatrix.isMMSTTS(repo: model.repo),
               modelManager.ttsState == .ready,
               EngineCapabilityMatrix.supportsMMSTTS(languageCode: language.ttsCode),
               MetaMMSTTSService.isReady(languageCode: language.ttsCode, modelDirectory: modelManager.ttsModelDirectory(for: model)) {
                let frames = try await generateMMSTTSFrames(text: text, language: language, model: model)
                return (.metaMMSTTS, frames)
            }
            if modelManager.ttsState == .ready,
               Self.isMLXTTSDirectoryReady(model: model, directory: modelManager.ttsModelDirectory(for: model)) {
                let frames = try await generateMLXTTSFrames(text: text, language: language, model: model)
                return (Self.resolvedLocalTTSProvider(for: model.repo), frames)
            }
            let result = try await useSystem()
            return (result.0, result.1)
        }
    }

    private func generateMLXTTSFrames(
        text: String,
        language: AppLanguage,
        model: AIModelInfo
    ) async throws -> Int {
        let modelDirectory = modelManager.ttsModelDirectory(for: model)
        guard Self.isMLXTTSDirectoryReady(model: model, directory: modelDirectory) else {
            throw VTranslatorError.modelMissing(model.name)
        }

        let tts = TTSService()
        return try await tts.generateMLXAudioFramesForValidation(
            text: text,
            languageCode: language.ttsCode,
            mlxModelRepo: model.repo,
            mlxModelDirectory: modelDirectory,
            voiceName: settings.snapshot.ttsVoiceName,
            temperature: settings.snapshot.mlxTTSTemperature
        )
    }

    nonisolated private static func isMLXTTSDirectoryReady(model: AIModelInfo, directory: URL) -> Bool {
        _ = model
        return FileManager.default.fileExists(atPath: directory.appendingPathComponent("config.json").path)
    }

    nonisolated private static func resolvedLocalTTSProvider(for repo: String) -> AIBackendProvider {
        _ = repo
        return .mlxAudioTTS
    }

    private func generatePiperTTSFrames(
        text: String,
        language: AppLanguage,
        model: AIModelInfo,
        piperVoice: PiperVoiceDefinition? = nil
    ) async throws -> Int {
        let output = try await generatePiperTTSAudio(text: text, language: language, model: model, piperVoice: piperVoice)
        try? FileManager.default.removeItem(at: output.url)
        return output.frames
    }

    private func generateMMSTTSFrames(
        text: String,
        language: AppLanguage,
        model: AIModelInfo
    ) async throws -> Int {
        let tts = TTSService()
        return try await tts.generateMMSAudioFramesForValidation(
            text: text,
            languageCode: language.ttsCode,
            modelDirectory: modelManager.ttsModelDirectory(for: model)
        )
    }

    private func generatePiperTTSAudio(
        text: String,
        language: AppLanguage,
        model: AIModelInfo,
        piperVoice: PiperVoiceDefinition? = nil
    ) async throws -> PiperGeneratedAudio {
        let modelDirectory = modelManager.ttsModelDirectory(for: model)
        if let piperVoice {
            guard PiperVoiceCatalog.readyVoice(id: piperVoice.id, languageCode: language.ttsCode, root: modelDirectory) != nil else {
                throw VTranslatorError.modelMissing(piperVoice.displayName)
            }
        } else if PiperVoiceCatalog.readyVoice(for: language.ttsCode, root: modelDirectory) == nil {
            throw VTranslatorError.modelMissing(model.name)
        }

        return try await PiperTTSService.generateToWAV(
            text: text,
            languageCode: language.ttsCode,
            modelDirectory: modelDirectory,
            voice: piperVoice
        )
    }

    private func speakAndWait(
        _ text: String,
        language: AppLanguage,
        backend: TTSBackendPreference,
        ttsModel: AIModelInfo?
    ) async throws -> AIBackendProvider? {
        let tts = TTSService()
        var didFinish = false
        tts.onSpeakingFinished = {
            didFinish = true
        }
        let model = ttsModel ?? modelManager.selectedTTSModel
        tts.speak(
            text: text,
            languageCode: language.ttsCode,
            backend: backend,
            mlxModelRepo: model.repo,
            mlxModelDirectory: modelManager.ttsModelDirectory(for: model),
            mlxModelReady: modelManager.ttsState == .ready,
            voiceName: settings.snapshot.ttsVoiceName,
            systemRate: settings.snapshot.systemTTSRate,
            systemPitch: settings.snapshot.systemTTSPitch,
            mlxTemperature: settings.snapshot.mlxTTSTemperature,
            outputDestination: .systemDefault
        )

        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            if didFinish {
                return tts.lastProvider
            }
            if let error = tts.lastError, !tts.isGenerating, !tts.isSpeaking {
                throw VTranslatorError.operationFailed(error)
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }

        tts.stop()
        throw VTranslatorError.operationFailed("TTS output timed out.")
    }

    private func runStepCandidate(
        _ candidate: ModelEndToEndStepCandidate,
        audio: [Float],
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage
    ) async throws -> ModelEndToEndStepReport {
        let sample: ModelEndToEndStepSample
        switch candidate.kind {
        case .asr:
            sample = ModelEndToEndStepSample(
                id: "asr-current",
                title: sourceLanguage.name,
                sourceLanguage: sourceLanguage,
                targetLanguage: nil,
                inputText: Self.benchmarkSourceText(),
                referenceText: Self.benchmarkSourceText(),
                qualityKeywords: []
            )
        case .lm:
            sample = ModelEndToEndStepSample(
                id: "lm-current",
                title: "\(sourceLanguage.name) to \(targetLanguage.name)",
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage,
                inputText: Self.benchmarkSourceText(),
                referenceText: Self.benchmarkTTSOutputText(for: targetLanguage),
                qualityKeywords: []
            )
        case .tts:
            sample = ModelEndToEndStepSample(
                id: "tts-current",
                title: targetLanguage.name,
                sourceLanguage: targetLanguage,
                targetLanguage: nil,
                inputText: Self.benchmarkTTSOutputText(for: targetLanguage),
                referenceText: Self.benchmarkTTSOutputText(for: targetLanguage),
                qualityKeywords: []
            )
        }
        return try await runStepCandidate(candidate, sample: sample, overrideASRAudio: audio)
    }

    private func runStepCandidate(
        _ candidate: ModelEndToEndStepCandidate,
        sample: ModelEndToEndStepSample,
        overrideASRAudio: [Float]? = nil
    ) async throws -> ModelEndToEndStepReport {
        let startedAt = Date()
        var timings: [ModelEndToEndStageTiming] = []
        var provider: AIBackendProvider?
        var outputPreview: String?
        var qualityScore: Double?
        var qualitySummary: String?
        var audioFrameCount: Int?
        var audioDurationSeconds: Double?
        var audioPreviewURL: URL?

        switch candidate.kind {
        case .asr:
            guard let asr = candidate.asr else {
                throw VTranslatorError.modelMissing("ASR benchmark candidate")
            }
            let audio: [Float]
            if let overrideASRAudio {
                audio = overrideASRAudio
            } else {
                audio = try await Self.audioSamples(for: sample)
            }
            let result = try await runASRStep(
                asr,
                audio: audio,
                sourceLanguage: sample.sourceLanguage,
                timings: &timings
            )
            provider = result.provider
            outputPreview = result.text
            if sample.scoresAgainstReference {
                qualityScore = Self.transcriptAccuracy(result.text, reference: sample.referenceText)
                qualitySummary = "Reference match"
            } else {
                qualityScore = nil
                qualitySummary = sample.piperDemoVoice == nil ? nil : "Piper demo audio"
            }
        case .lm:
            guard let translation = candidate.translation else {
                throw VTranslatorError.modelMissing("LM benchmark candidate")
            }
            let result = try await runLMStep(
                translation,
                sample: sample,
                timings: &timings
            )
            provider = result.provider
            outputPreview = result.translatedText
            qualityScore = Self.translationQualityScore(
                result.translatedText,
                reference: sample.referenceText,
                keywords: sample.qualityKeywords
            )
            qualitySummary = sample.qualityKeywords.isEmpty
                ? (qualityScore == nil ? nil : "Reference match")
                : "Keyword match"
        case .tts:
            guard let voice = candidate.voice else {
                throw VTranslatorError.modelMissing("TTS benchmark candidate")
            }
            let result = try await runTTSStep(
                voice,
                sample: sample,
                timings: &timings
            )
            provider = result.provider
            outputPreview = result.preview
            audioFrameCount = result.frames
            audioDurationSeconds = result.durationSeconds
            audioPreviewURL = result.audioURL
            qualityScore = nil
            qualitySummary = result.frames > 0 ? "Preview and choose" : "Empty audio"
        }

        return ModelEndToEndStepReport(
            candidate: candidate,
            sample: sample,
            provider: provider,
            outputPreview: outputPreview,
            referenceText: sample.referenceText,
            qualityScore: qualityScore,
            qualitySummary: qualitySummary,
            audioFrameCount: audioFrameCount,
            audioDurationSeconds: audioDurationSeconds,
            audioPreviewURL: audioPreviewURL,
            totalSeconds: Date().timeIntervalSince(startedAt),
            timings: timings,
            errorMessage: nil
        )
    }

    private func runASRStep(
        _ candidate: ModelEndToEndASRCandidate,
        audio: [Float],
        sourceLanguage: AppLanguage,
        timings: inout [ModelEndToEndStageTiming],
        releaseAfterRun: Bool = true
    ) async throws -> SpeechRecognitionResult {
        switch candidate.backend {
        case .appleSpeech:
            let recognizer = AppleSpeechRecognizer()
            return try await measure("ASR Apple Speech", timings: &timings) {
                try await recognizer.transcribe(audioBuffer: audio, languageCode: sourceLanguage.ttsCode)
            }
        case .moonshine:
            throw VTranslatorError.backendUnavailable("The legacy Moonshine backend is retired. Select a Moonshine Tiny Streaming language pack.")
        case .mlxAudio:
            guard let asrModel = candidate.model else {
                throw VTranslatorError.modelMissing("MLXAudio ASR")
            }
            try Self.validateASRCandidate(candidate, language: sourceLanguage)
            try await measure("Prepare ASR model", timings: &timings) {
                await modelManager.changeWhisperModel(to: asrModel)
                try requireReady(modelManager.whisperState, name: asrModel.name)
            }
            try await measure("Load ASR", timings: &timings) {
                try await benchmarkWhisperRecognizer.loadModel(from: modelManager.speechModelDirectory(for: asrModel))
            }
            do {
                let result = try await measure("ASR", timings: &timings) {
                    try await benchmarkWhisperRecognizer.transcribe(audioBuffer: audio, languageCode: sourceLanguage.code)
                }
                if releaseAfterRun {
                    try await measure("Release ASR", timings: &timings) {
                        await benchmarkWhisperRecognizer.unloadModel()
                    }
                }
                return result
            } catch {
                if releaseAfterRun {
                    try? await measure("Release ASR", timings: &timings) {
                        await benchmarkWhisperRecognizer.unloadModel()
                    }
                }
                throw error
            }
        case .hybrid:
            throw VTranslatorError.backendUnavailable("Hybrid ASR is a routing mode, not a benchmark engine.")
        }
    }

    private func runLMStep(
        _ candidate: ModelEndToEndTranslationCandidate,
        sample: ModelEndToEndStepSample,
        timings: inout [ModelEndToEndStageTiming],
        translationEngine: TranslationEngine? = nil,
        releaseAfterRun: Bool = true
    ) async throws -> TranslationResult {
        guard let targetLanguage = sample.targetLanguage else {
            throw VTranslatorError.unsupportedLanguagePair(sample.sourceLanguage.name, sample.sourceLanguage.name)
        }
        let request = TranslationRequest(
            text: sample.inputText,
            sourceLanguage: sample.sourceLanguage,
            targetLanguage: targetLanguage
        )

        switch candidate.route {
        case .appleFoundationModels:
            let appleAI = AppleNativeAIService()
            return try await measure("Translate Apple Translation", timings: &timings) {
                try await appleAI.translateWithTranslationFramework(request)
            }
        case .appleTranslation:
            let appleAI = AppleNativeAIService()
            return try await measure("Translate Apple Translation", timings: &timings) {
                try await appleAI.translateWithTranslationFramework(request)
            }
        case .mlxLocal:
            guard let translationModel = candidate.model else {
                throw VTranslatorError.modelMissing("MLX LLM")
            }
            try Self.validateTranslationCandidate(candidate, source: sample.sourceLanguage, target: targetLanguage)
            try await measure("Prepare LLM model", timings: &timings) {
                await modelManager.changeTranslationModel(to: translationModel)
                try requireReady(modelManager.translationState, name: translationModel.name)
            }
            let translationEngine = translationEngine ?? TranslationEngine()
            try await measure("Load LLM", timings: &timings) {
                try await translationEngine.loadModel(
                    repo: translationModel.repo,
                    directory: modelManager.translationModelDirectory(for: translationModel)
                )
            }
            let result = try await measure("Translate", timings: &timings) {
                try await translationEngine.translate(request)
            }
            if releaseAfterRun {
                try await measure("Release LLM", timings: &timings) {
                    await translationEngine.unloadModel()
                }
            }
            return result
        }
    }

    private func prewarmCurrentASR(
        _ candidate: ModelEndToEndASRCandidate,
        sourceLanguage: AppLanguage
    ) async {
        switch candidate.backend {
        case .appleSpeech, .moonshine, .hybrid:
            return
        case .mlxAudio:
            guard let model = candidate.model,
                  modelManager.isSpeechModelReady(model) else {
                return
            }
            try? await benchmarkWhisperRecognizer.loadModel(from: modelManager.speechModelDirectory(for: model))
        }
    }

    private func prewarmCurrentTranslation(_ candidate: ModelEndToEndTranslationCandidate) async {
        guard candidate.route == .mlxLocal,
              let model = candidate.model,
              modelManager.isTranslationModelReady(model) else {
            return
        }
        try? await currentTranslationEngine.loadModel(
            repo: model.repo,
            directory: modelManager.translationModelDirectory(for: model)
        )
    }

    private func prewarmCurrentTTS(
        _ candidate: ModelEndToEndVoiceCandidate,
        targetLanguage: AppLanguage
    ) async {
        guard let model = candidate.model,
              modelManager.isTTSModelReady(model) else {
            return
        }
        let directory = modelManager.ttsModelDirectory(for: model)
        switch candidate.backend {
        case .piper:
            try? PiperTTSService.prewarm(
                languageCode: targetLanguage.ttsCode,
                modelDirectory: directory,
                voice: candidate.piperVoice
            )
        case .metaMMS:
            try? MetaMMSTTSService.prewarm(languageCode: targetLanguage.ttsCode, modelDirectory: directory)
        case .system, .mlxAudio, .moonshine, .hybrid:
            return
        }
    }

    private func runTTSStep(
        _ candidate: ModelEndToEndVoiceCandidate,
        sample: ModelEndToEndStepSample,
        timings: inout [ModelEndToEndStageTiming]
    ) async throws -> (provider: AIBackendProvider, frames: Int, preview: String, audioURL: URL?, durationSeconds: Double?) {
        let targetLanguage = sample.sourceLanguage
        let text = sample.inputText

        switch candidate.backend {
        case .piper:
            guard let ttsModel = candidate.model else {
                throw VTranslatorError.modelMissing("Piper TTS")
            }
            try Self.validateVoiceCandidate(candidate, language: targetLanguage)
            try await measure("Prepare TTS model", timings: &timings) {
                await modelManager.changeTTSModel(to: ttsModel)
                try requireReady(modelManager.ttsState, name: ttsModel.name)
                try PiperTTSService.prewarm(
                    languageCode: targetLanguage.ttsCode,
                    modelDirectory: modelManager.ttsModelDirectory(for: ttsModel),
                    voice: candidate.piperVoice
                )
            }
            let output = try await measure("TTS production", timings: &timings) {
                try await generatePiperTTSAudio(
                    text: text,
                    language: targetLanguage,
                    model: ttsModel,
                    piperVoice: candidate.piperVoice
                )
            }
            return (.piperTTS, output.frames, text, output.url, output.durationSeconds)
        case .metaMMS:
            guard let ttsModel = candidate.model else {
                throw VTranslatorError.modelMissing("Meta MMS-TTS")
            }
            try Self.validateVoiceCandidate(candidate, language: targetLanguage)
            try await measure("Prepare TTS model", timings: &timings) {
                await modelManager.changeTTSModel(to: ttsModel)
                try requireReady(modelManager.ttsState, name: ttsModel.name)
                try MetaMMSTTSService.prewarm(
                    languageCode: targetLanguage.ttsCode,
                    modelDirectory: modelManager.ttsModelDirectory(for: ttsModel)
                )
            }
            let tts = TTSService()
            let output = try await measure("TTS production", timings: &timings) {
                try await tts.generateMMSAudioForValidation(
                    text: text,
                    languageCode: targetLanguage.ttsCode,
                    modelDirectory: modelManager.ttsModelDirectory(for: ttsModel)
                )
            }
            return (.metaMMSTTS, output.frames, text, output.url, output.durationSeconds)
        case .moonshine:
            throw VTranslatorError.backendUnavailable("Moonshine TTS has been removed. Benchmark Piper or Apple System TTS.")
        case .system:
            let output = try await measure("TTS production", timings: &timings) {
                try await TTSService.generateSystemAudioForValidation(
                    text: text,
                    languageCode: targetLanguage.ttsCode,
                    rate: settings.snapshot.systemTTSRate,
                    pitch: settings.snapshot.systemTTSPitch
                )
            }
            return (.systemTTS, output.frames, text, output.url, output.durationSeconds)
        case .mlxAudio:
            guard let ttsModel = candidate.model else {
                throw VTranslatorError.modelMissing("MLXAudio TTS")
            }
            try Self.validateVoiceCandidate(candidate, language: targetLanguage)
            try await measure("Prepare TTS model", timings: &timings) {
                await modelManager.changeTTSModel(to: ttsModel)
                try requireReady(modelManager.ttsState, name: ttsModel.name)
            }
            let tts = TTSService()
            let output = try await measure("TTS production", timings: &timings) {
                try await tts.generateMLXAudioForValidation(
                    text: text,
                    languageCode: targetLanguage.ttsCode,
                    mlxModelRepo: ttsModel.repo,
                    mlxModelDirectory: modelManager.ttsModelDirectory(for: ttsModel),
                    voiceName: settings.snapshot.ttsVoiceName,
                    temperature: settings.snapshot.mlxTTSTemperature
                )
            }
            return (Self.resolvedLocalTTSProvider(for: ttsModel.repo), output.frames, text, output.url, output.durationSeconds)
        case .hybrid:
            throw VTranslatorError.backendUnavailable("Hybrid TTS is a routing mode, not a benchmark engine.")
        }
    }

    private func restoreSelection(
        whisper: AIModelInfo,
        translation: AIModelInfo,
        tts: AIModelInfo,
        ttsBackend: TTSBackendPreference
    ) async {
        await modelManager.changeWhisperModel(to: whisper)
        await modelManager.changeTranslationModel(to: translation)
        await modelManager.changeTTSModel(to: tts)
        settings.snapshot.ttsBackendPreference = ttsBackend
    }

    nonisolated private static func validateASRCandidate(
        _ candidate: ModelEndToEndASRCandidate,
        language: AppLanguage
    ) throws {
        guard let model = candidate.model else {
            if candidate.backend == .appleSpeech {
                guard supportsOfflineAppleSpeech(language: language) else {
                    throw VTranslatorError.backendUnavailable("Apple Speech offline recognition is not available for \(language.name).")
                }
                return
            }
            throw VTranslatorError.modelMissing(candidate.backend.title)
        }
        let supportsLanguage: Bool
        switch candidate.backend {
        case .appleSpeech:
            return
        case .moonshine:
            throw VTranslatorError.backendUnavailable("The legacy Moonshine backend is retired. Select a Moonshine Tiny Streaming language pack.")
        case .mlxAudio:
            supportsLanguage = LanguageCatalog.mlxAudioASRLanguageName(for: language.code, modelRepo: model.repo) != nil
        case .hybrid:
            throw VTranslatorError.backendUnavailable("Hybrid ASR is a routing mode, not a benchmark engine.")
        }
        guard supportsLanguage else {
            throw VTranslatorError.backendUnavailable("\(model.name) does not support \(language.name) speech recognition.")
        }
    }

    nonisolated private static func validateTranslationCandidate(
        _ candidate: ModelEndToEndTranslationCandidate,
        source: AppLanguage,
        target: AppLanguage
    ) throws {
        guard candidate.route == .mlxLocal, let model = candidate.model else { return }
        guard EngineCapabilityMatrix.supportsMLXTranslation(
            modelRepo: model.repo,
            sourceCode: source.code,
            targetCode: target.code
        ) else {
            throw VTranslatorError.backendUnavailable(
                EngineCapabilityMatrix.unsupportedTranslationReason(source: source, target: target)
            )
        }
    }

    nonisolated private static func validateVoiceCandidate(
        _ candidate: ModelEndToEndVoiceCandidate,
        language: AppLanguage
    ) throws {
        guard let model = candidate.model else { return }
        switch candidate.backend {
        case .piper:
            guard EngineCapabilityMatrix.isPiperTTS(repo: model.repo),
                  EngineCapabilityMatrix.supportsPiperTTS(languageCode: language.ttsCode) else {
                throw VTranslatorError.backendUnavailable("Piper TTS does not support \(language.name) output. Benchmark Apple System TTS for this language.")
            }
            if let piperVoice = candidate.piperVoice,
               !PiperVoiceCatalog.voices(for: language.ttsCode).contains(piperVoice) {
                throw VTranslatorError.backendUnavailable("\(piperVoice.displayName) does not support \(language.name) output.")
            }
        case .metaMMS:
            guard EngineCapabilityMatrix.isMMSTTS(repo: model.repo),
                  EngineCapabilityMatrix.supportsMMSTTS(languageCode: language.ttsCode) else {
                throw VTranslatorError.backendUnavailable("Meta MMS-TTS does not support \(language.name) output. Benchmark Apple System TTS for this language.")
            }
        case .moonshine:
            throw VTranslatorError.backendUnavailable("Moonshine TTS has been removed. Benchmark Piper or Apple System TTS.")
        case .mlxAudio:
            if !EngineCapabilityMatrix.supportsMLXTTS(modelRepo: model.repo, languageCode: language.ttsCode) {
                throw VTranslatorError.backendUnavailable("Local MLXAudio TTS does not support \(language.name) output. Benchmark Apple System TTS for this language.")
            }
        case .system:
            return
        case .hybrid:
            throw VTranslatorError.backendUnavailable("Hybrid TTS is a routing mode, not a benchmark engine.")
        }
    }

    nonisolated private static func normalizedTranscriptWords(_ text: String) -> [String] {
        var tokens: [String] = []
        var currentWord = ""

        func flushCurrentWord() {
            guard !currentWord.isEmpty else { return }
            tokens.append(currentWord)
            currentWord = ""
        }

        for scalar in normalizedQualityText(text).unicodeScalars {
            if isCJKTranscriptScalar(scalar) {
                flushCurrentWord()
                tokens.append(String(scalar))
            } else if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                currentWord.unicodeScalars.append(scalar)
            } else {
                flushCurrentWord()
            }
        }

        flushCurrentWord()
        return tokens
    }

    nonisolated private static func normalizedQualityText(_ text: String) -> String {
        let folded = text
            .folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        return folded.replacingOccurrences(of: "đ", with: "d")
    }

    nonisolated private static func isCJKTranscriptScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xF900...0xFAFF,
             0x20000...0x2A6DF,
             0x2A700...0x2B73F,
             0x2B740...0x2B81F,
             0x2B820...0x2CEAF:
            return true
        default:
            return false
        }
    }

    nonisolated private static func shouldUseCharacterFallback(_ reference: String) -> Bool {
        reference.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0E00...0x0E7F,     // Thai
                 0x3040...0x30FF,     // Hiragana and Katakana
                 0xAC00...0xD7AF:     // Hangul syllables
                return true
            default:
                return false
            }
        }
    }

    nonisolated private static func wordAccuracy(referenceWords: [String], recognizedWords: [String]) -> Double {
        guard !referenceWords.isEmpty else { return recognizedWords.isEmpty ? 1.0 : 0.0 }
        let distance = wordEditDistance(referenceWords, recognizedWords)
        return max(0.0, 1.0 - Double(distance) / Double(referenceWords.count))
    }

    nonisolated private static func vietnameseTranscriptAccuracy(
        recognized: String,
        reference: String,
        referenceWords: [String],
        recognizedWords: [String],
        wordScore: Double
    ) -> Double {
        let charScore = transcriptCharacterSimilarity(recognized: recognized, reference: reference)
        let contentScore = vietnameseContentTokenF1(referenceWords: referenceWords, recognizedWords: recognizedWords)
        let blendedScore = 0.50 * wordScore + 0.20 * charScore + 0.30 * contentScore
        return min(1.0, max(0.0, blendedScore))
    }

    nonisolated private static func transcriptCharacterSimilarity(recognized: String, reference: String) -> Double {
        let referenceCharacters = normalizedTranscriptCharacters(reference)
        let recognizedCharacters = normalizedTranscriptCharacters(recognized)
        guard !referenceCharacters.isEmpty else { return recognizedCharacters.isEmpty ? 1.0 : 0.0 }
        let distance = wordEditDistance(referenceCharacters, recognizedCharacters)
        return max(0.0, 1.0 - Double(distance) / Double(referenceCharacters.count))
    }

    nonisolated private static func normalizedTranscriptCharacters(_ text: String) -> [String] {
        normalizedQualityText(text).unicodeScalars.compactMap { scalar in
            if isCJKTranscriptScalar(scalar)
                || CharacterSet.letters.contains(scalar)
                || CharacterSet.decimalDigits.contains(scalar) {
                return String(scalar)
            }
            return nil
        }
    }

    nonisolated private static func vietnameseContentTokenF1(
        referenceWords: [String],
        recognizedWords: [String]
    ) -> Double {
        let referenceTokens = vietnameseContentTokens(referenceWords)
        let recognizedTokens = vietnameseContentTokens(recognizedWords)
        guard !referenceTokens.isEmpty else { return recognizedTokens.isEmpty ? 1.0 : 0.0 }
        guard !recognizedTokens.isEmpty else { return 0.0 }

        var recognizedCounts = Dictionary(grouping: recognizedTokens, by: { $0 }).mapValues(\.count)
        let matches = referenceTokens.reduce(into: 0) { count, token in
            guard let remaining = recognizedCounts[token], remaining > 0 else { return }
            count += 1
            recognizedCounts[token] = remaining - 1
        }
        let recall = Double(matches) / Double(referenceTokens.count)
        let precision = Double(matches) / Double(recognizedTokens.count)
        guard recall + precision > 0 else { return 0.0 }
        return (2 * recall * precision) / (recall + precision)
    }

    nonisolated private static func vietnameseContentTokens(_ words: [String]) -> [String] {
        words.filter { word in
            if vietnameseShortContentTokens.contains(word) { return true }
            if vietnameseTranscriptStopwords.contains(word) { return false }
            return word.count >= 3
        }
    }

    nonisolated private static func isLikelyVietnameseTranscript(_ text: String) -> Bool {
        if text.unicodeScalars.contains(where: { vietnameseTranscriptScalars.contains($0) }) {
            return true
        }
        let words = normalizedTranscriptWords(text)
        let markerCount = words.filter { vietnameseTranscriptMarkers.contains($0) }.count
        return markerCount >= 3
    }

    nonisolated private static func wordEditDistance(_ lhs: [String], _ rhs: [String]) -> Int {
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }

        var previous = Array(0...rhs.count)
        var current = Array(repeating: 0, count: rhs.count + 1)

        for lhsIndex in 1...lhs.count {
            current[0] = lhsIndex
            for rhsIndex in 1...rhs.count {
                let substitutionCost = lhs[lhsIndex - 1] == rhs[rhsIndex - 1] ? 0 : 1
                current[rhsIndex] = min(
                    previous[rhsIndex] + 1,
                    current[rhsIndex - 1] + 1,
                    previous[rhsIndex - 1] + substitutionCost
                )
            }
            previous = current
        }

        return previous[rhs.count]
    }

    nonisolated private static func asrBackend(for model: AIModelInfo) -> SpeechBackendPreference {
        .mlxAudio
    }

    nonisolated private static func ttsBackend(for model: AIModelInfo) -> TTSBackendPreference {
        if EngineCapabilityMatrix.isPiperTTS(repo: model.repo) {
            return .piper
        }
        if EngineCapabilityMatrix.isMMSTTS(repo: model.repo) {
            return .metaMMS
        }
        return .mlxAudio
    }

    nonisolated private static func defaultASRModel(
        for language: AppLanguage,
        selected: AIModelInfo
    ) -> AIModelInfo? {
        uniqueASRModels([selected] + ModelManager.whisperModels).first {
            supportsASRModel($0, language: language)
        }
    }

    nonisolated private static func defaultMLXASRModel(
        for language: AppLanguage,
        selected: AIModelInfo
    ) -> AIModelInfo? {
        uniqueASRModels([selected] + ModelManager.whisperModels).first {
            supportsASRModel($0, language: language)
        }
    }

    nonisolated private static func uniqueASRModels(_ models: [AIModelInfo]) -> [AIModelInfo] {
        var seen = Set<String>()
        return models.filter { model in
            guard !seen.contains(model.repo) else { return false }
            seen.insert(model.repo)
            return true
        }
    }

    nonisolated private static func supportsASRModel(_ model: AIModelInfo, language: AppLanguage) -> Bool {
        return EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: language.code, modelRepo: model.repo)
    }

    nonisolated public static func supportsOfflineAppleSpeech(language: AppLanguage) -> Bool {
        AppleSpeechRecognizer.supportsOfflineRecognition(languageCode: language.ttsCode)
    }

    nonisolated private static func offlineAppleSpeechCandidates(language: AppLanguage) -> [ModelEndToEndASRCandidate] {
        supportsOfflineAppleSpeech(language: language)
            ? [ModelEndToEndASRCandidate(backend: .appleSpeech, model: nil)]
            : []
    }

    nonisolated private static func supportsTTSModel(_ model: AIModelInfo, language: AppLanguage) -> Bool {
        if EngineCapabilityMatrix.isPiperTTS(repo: model.repo) {
            return EngineCapabilityMatrix.supportsPiperTTS(languageCode: language.ttsCode)
        }
        if EngineCapabilityMatrix.isMMSTTS(repo: model.repo) {
            return EngineCapabilityMatrix.supportsMMSTTS(languageCode: language.ttsCode)
        }
        return EngineCapabilityMatrix.supportsMLXTTS(modelRepo: model.repo, languageCode: language.ttsCode)
    }

}
