#if DEBUG
import CoreGraphics
import Darwin
import Foundation
#if canImport(UIKit)
import UIKit
#endif

@MainActor
enum DebugQwenTTSSmokeRunner {
    private static let generationArgument = "--run-tts-smoke"
    private static let speakArgument = "--run-tts-speak-smoke"
    private static let legacyGenerationArgument = "--run-qwen-tts-smoke"
    private static let legacySpeakArgument = "--run-qwen-tts-speak-smoke"
    private static let localModelArgument = "--run-local-model-smoke"
    private static let engineBenchmarkArgument = "--run-engine-benchmark"
    private static let faceToFaceLatencyArgument = "--run-face-to-face-latency-benchmark"
    private static let imageTranslationBenchmarkArgument = "--run-image-translation-benchmark"
    private static let ttsGenerationBenchmarkArgument = "--run-tts-generation-benchmark"
    private static let ttsStageBenchmarkArgument = "--run-tts-stage-benchmark"
    private static let appleTranslationSmokeArgument = "--run-apple-translation-smoke"
    private static let fileSmokeTriggerName = "run-tts-smoke.json"
    private static let fileSmokeResultName = "tts-smoke-result.txt"

    private struct FileTriggeredSmokeConfig: Decodable {
        let modelRepo: String?
        let text: String?
        let language: String?
        let maxTokens: Int?
        let speak: Bool?
    }

    private static func finish(_ code: Int32) -> Never {
        fflush(stdout)
        fflush(stderr)
        _exit(code)
    }

    private static func fileSmokeDirectoryURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("VTranslator", isDirectory: true)
            .appendingPathComponent("Debug", isDirectory: true)
    }

    private static func loadFileTriggeredSmokeConfig() -> FileTriggeredSmokeConfig? {
        guard let directory = fileSmokeDirectoryURL() else { return nil }
        let triggerURL = directory.appendingPathComponent(fileSmokeTriggerName)
        guard FileManager.default.fileExists(atPath: triggerURL.path) else { return nil }
        defer { try? FileManager.default.removeItem(at: triggerURL) }

        guard
            let data = try? Data(contentsOf: triggerURL),
            !data.isEmpty,
            let config = try? JSONDecoder().decode(FileTriggeredSmokeConfig.self, from: data)
        else {
            return FileTriggeredSmokeConfig(
                modelRepo: ModelManager.piperTTSPackRepo,
                text: "Hello from Piper TTS on iPhone.",
                language: "en-US",
                maxTokens: 8,
                speak: false
            )
        }
        return config
    }

    private static func writeFileTriggeredSmokeResult(_ line: String, code: Int32) {
        guard let directory = fileSmokeDirectoryURL() else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let payload = "timestamp=\(timestamp)\nexit_code=\(code)\n\(line)\n"
        try? payload.write(
            to: directory.appendingPathComponent(fileSmokeResultName),
            atomically: true,
            encoding: .utf8
        )
    }

    static func runIfRequested(modelManager: ModelManager, settings: AppSettings) {
        let process = ProcessInfo.processInfo
        let fileSmokeConfig = loadFileTriggeredSmokeConfig()
        let shouldRunGeneration = process.arguments.contains(generationArgument)
            || process.arguments.contains(legacyGenerationArgument)
            || process.environment["RUN_TTS_SMOKE"] == "1"
            || process.environment["RUN_QWEN_TTS_SMOKE"] == "1"
            || (fileSmokeConfig != nil && fileSmokeConfig?.speak != true)
        let shouldRunSpeak = process.arguments.contains(speakArgument)
            || process.arguments.contains(legacySpeakArgument)
            || process.environment["RUN_TTS_SPEAK_SMOKE"] == "1"
            || process.environment["RUN_QWEN_TTS_SPEAK_SMOKE"] == "1"
            || fileSmokeConfig?.speak == true
        let shouldRunLocalModel = process.arguments.contains(localModelArgument)
            || process.environment["RUN_LOCAL_MODEL_SMOKE"] == "1"
        let shouldRunEngineBenchmark = process.arguments.contains(engineBenchmarkArgument)
            || process.environment["RUN_ENGINE_BENCHMARK"] == "1"
            || process.environment["VTRANSLATOR_RUN_ENGINE_BENCHMARK"] == "1"
        let shouldRunFaceToFaceLatency = process.arguments.contains(faceToFaceLatencyArgument)
            || process.environment["RUN_FACE_TO_FACE_LATENCY_BENCHMARK"] == "1"
            || process.environment["VTRANSLATOR_RUN_FACE_TO_FACE_LATENCY_BENCHMARK"] == "1"
        let shouldRunImageTranslationBenchmark = process.arguments.contains(imageTranslationBenchmarkArgument)
            || process.environment["RUN_IMAGE_TRANSLATION_BENCHMARK"] == "1"
            || process.environment["VTRANSLATOR_RUN_IMAGE_TRANSLATION_BENCHMARK"] == "1"
        let shouldRunTTSGenerationBenchmark = process.arguments.contains(ttsGenerationBenchmarkArgument)
            || process.environment["RUN_TTS_GENERATION_BENCHMARK"] == "1"
            || process.environment["VTRANSLATOR_RUN_TTS_GENERATION_BENCHMARK"] == "1"
        let shouldRunTTSStageBenchmark = process.arguments.contains(ttsStageBenchmarkArgument)
            || process.environment["RUN_TTS_STAGE_BENCHMARK"] == "1"
            || process.environment["VTRANSLATOR_RUN_TTS_STAGE_BENCHMARK"] == "1"
        let shouldRunAppleTranslationSmoke = process.arguments.contains(appleTranslationSmokeArgument)
            || process.environment["RUN_APPLE_TRANSLATION_SMOKE"] == "1"
            || process.environment["VTRANSLATOR_RUN_APPLE_TRANSLATION_SMOKE"] == "1"
        guard shouldRunGeneration || shouldRunSpeak || shouldRunLocalModel || shouldRunEngineBenchmark || shouldRunFaceToFaceLatency || shouldRunImageTranslationBenchmark || shouldRunTTSGenerationBenchmark || shouldRunTTSStageBenchmark || shouldRunAppleTranslationSmoke else {
            return
        }

        Task { @MainActor in
            do {
                if shouldRunAppleTranslationSmoke {
                    await runAppleTranslationSmoke(settings: settings)
                    finish(0)
                }

                if shouldRunTTSStageBenchmark {
                    try await runTTSStageBenchmark(modelManager: modelManager, settings: settings)
                    finish(0)
                }

                if shouldRunTTSGenerationBenchmark {
                    try await runTTSGenerationBenchmark(modelManager: modelManager, settings: settings)
                    finish(0)
                }

                if shouldRunFaceToFaceLatency {
                    try await runFaceToFaceLatencyBenchmark(modelManager: modelManager, settings: settings)
                    finish(0)
                }

                if shouldRunImageTranslationBenchmark {
                    try await runImageTranslationBenchmark(modelManager: modelManager, settings: settings)
                    finish(0)
                }

                if shouldRunEngineBenchmark {
                    try await runEngineBenchmark(modelManager: modelManager, settings: settings)
                    finish(0)
                }

                if shouldRunLocalModel {
                    try await runLocalModelSmoke(modelManager: modelManager)
                    finish(0)
                }

                let mode = shouldRunSpeak ? "speak" : "generation"
                let text = fileSmokeConfig?.text
                    ?? process.environment["TTS_SMOKE_TEXT"]
                    ?? process.environment["QWEN_TTS_SMOKE_TEXT"]
                    ?? "Hello."
                let language = fileSmokeConfig?.language
                    ?? process.environment["TTS_SMOKE_LANGUAGE"]
                    ?? process.environment["QWEN_TTS_SMOKE_LANGUAGE"]
                    ?? "en-US"
                let maxTokens = fileSmokeConfig?.maxTokens
                    ?? Int(process.environment["TTS_SMOKE_MAX_TOKENS"] ?? "")
                    ?? Int(process.environment["QWEN_TTS_SMOKE_MAX_TOKENS"] ?? "")
                    ?? 96
                let requestedRepo = fileSmokeConfig?.modelRepo
                    ?? process.environment["TTS_SMOKE_MODEL_REPO"]
                    ?? process.environment["QWEN_TTS_SMOKE_MODEL_REPO"]

                print("TTS_SMOKE_START mode=\(mode)")
                await modelManager.refreshCacheState()
                let selectedModel: AIModelInfo?
                if let requestedRepo {
                    selectedModel = ModelManager.ttsModels.first(where: { $0.repo == requestedRepo })
                } else {
                    selectedModel = ModelManager.ttsModels.first
                }
                guard let selectedModel else {
                    let line = "TTS_SMOKE_FAIL missing_model repo=\(requestedRepo ?? "default")"
                    print(line)
                    if fileSmokeConfig != nil { writeFileTriggeredSmokeResult(line, code: 2) }
                    finish(2)
                }
                print("TTS_SMOKE_MODEL repo=\(selectedModel.repo)")
                await modelManager.changeTTSModel(to: selectedModel)

                guard modelManager.ttsState == .ready else {
                    let line = "TTS_SMOKE_FAIL state=\(modelManager.ttsState)"
                    print(line)
                    if fileSmokeConfig != nil { writeFileTriggeredSmokeResult(line, code: 2) }
                    finish(2)
                }

                let service = TTSService()
                if shouldRunSpeak {
                    await runSpeakSmoke(
                        service: service,
                        text: text,
                        language: language,
                        modelManager: modelManager
                    )
                } else {
                    let startedAt = Date()
                    let frames: Int
                    let provider: AIBackendProvider
                    let chunkCount: Int
                    if EngineCapabilityMatrix.isPiperTTS(repo: modelManager.selectedTTSModel.repo) {
                        frames = try await service.generatePiperAudioFramesForValidation(
                            text: text,
                            languageCode: language,
                            modelDirectory: modelManager.selectedTTSModelDirectory
                        )
                        provider = .piperTTS
                        chunkCount = 1
                    } else if EngineCapabilityMatrix.isMMSTTS(repo: modelManager.selectedTTSModel.repo) {
                        frames = try await service.generateMMSAudioFramesForValidation(
                            text: text,
                            languageCode: language,
                            modelDirectory: modelManager.selectedTTSModelDirectory
                        )
                        provider = .metaMMSTTS
                        chunkCount = 1
                    } else {
                        frames = try await service.generateMLXAudioFramesForValidation(
                            text: text,
                            languageCode: language,
                            mlxModelRepo: modelManager.selectedTTSModel.repo,
                            mlxModelDirectory: modelManager.selectedTTSModelDirectory,
                            voiceName: "",
                            temperature: 0.6,
                            maxTokens: maxTokens
                        )
                        provider = .coreAITTS
                        chunkCount = 1
                    }
                    let elapsed = Date().timeIntervalSince(startedAt)

                    guard frames > 0 else {
                        let line = "TTS_SMOKE_FAIL frames=0"
                        print(line)
                        if fileSmokeConfig != nil { writeFileTriggeredSmokeResult(line, code: 3) }
                        finish(3)
                    }

                    let effectiveMaxTokens = maxTokens
                    let line = "TTS_SMOKE_PASS provider=\(provider.title) frames=\(frames) elapsed=\(String(format: "%.3f", elapsed))s chunks=\(chunkCount) max_tokens=\(effectiveMaxTokens) requested_max_tokens=\(maxTokens) chars=\(text.count)"
                    print(line)
                    if fileSmokeConfig != nil { writeFileTriggeredSmokeResult(line, code: 0) }
                    finish(0)
                }
            } catch {
                let line = "TTS_SMOKE_FAIL error=\(error.localizedDescription)"
                print(line)
                if fileSmokeConfig != nil { writeFileTriggeredSmokeResult(line, code: 1) }
                finish(1)
            }
        }
    }

    private static func runAppleTranslationSmoke(settings: AppSettings) async {
        let environment = ProcessInfo.processInfo.environment
        let sourceCode = environment["APPLE_TRANSLATION_SMOKE_SOURCE"]
            ?? environment["LIVE_REPLAY_SOURCE_LANGUAGE"]
            ?? settings.primaryLanguage.code
        let targetCode = environment["APPLE_TRANSLATION_SMOKE_TARGET"]
            ?? environment["LIVE_REPLAY_TARGET_LANGUAGE"]
            ?? settings.partnerLanguage.code
        let text = environment["APPLE_TRANSLATION_SMOKE_TEXT"]
            ?? "Whether it's video or image, we need a fixed monthly content calendar."
        let source = LanguageCatalog.language(for: sourceCode)
        let target = LanguageCatalog.language(for: targetCode)
        print("APPLE_TRANSLATION_SMOKE_START source=\(source.code) target=\(target.code) chars=\(text.count)")
        let diagnostic = await AppleNativeAIService().translationFrameworkDiagnostic(
            source: source,
            target: target,
            text: text
        )
        let translated = diagnostic.translatedText?
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: "/")
            ?? ""
        let error = diagnostic.error?
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: "/")
            ?? ""
        print(
            "APPLE_TRANSLATION_SMOKE_RESULT sourceIdentifier=\(diagnostic.sourceIdentifier) targetIdentifier=\(diagnostic.targetIdentifier) status=\(diagnostic.availabilityStatus) prepare=\(diagnostic.prepareSucceeded) translate=\(diagnostic.translationSucceeded) translated=\(translated) error=\(error)"
        )
        if let data = try? JSONEncoder().encode(diagnostic),
           let json = String(data: data, encoding: .utf8) {
            print("APPLE_TRANSLATION_SMOKE_JSON \(json)")
        }
    }

    private static func runSpeakSmoke(
        service: TTSService,
        text: String,
        language: String,
        modelManager: ModelManager
    ) async {
        var didFinish = false
        service.onSpeakingFinished = {
            didFinish = true
        }
        service.speak(
            text: text,
            languageCode: language,
            backend: ttsBackend(for: modelManager.selectedTTSModel.repo),
            mlxModelRepo: modelManager.selectedTTSModel.repo,
            mlxModelDirectory: modelManager.selectedTTSModelDirectory,
            mlxModelReady: modelManager.ttsState == .ready,
            voiceName: "",
            systemRate: AppSettingsSnapshot.defaultValue.systemTTSRate,
            systemPitch: AppSettingsSnapshot.defaultValue.systemTTSPitch,
            mlxTemperature: AppSettingsSnapshot.defaultValue.mlxTTSTemperature
        )

        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            if didFinish {
                print("TTS_SPEAK_SMOKE_PASS provider=\(service.lastProvider?.title ?? "unknown")")
                finish(0)
            }
            if let error = service.lastError {
                print("TTS_SPEAK_SMOKE_FAIL error=\(error)")
                finish(1)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        print("TTS_SPEAK_SMOKE_FAIL timeout generating=\(service.isGenerating) speaking=\(service.isSpeaking)")
        finish(4)
    }

    private static func ttsBackend(for repo: String) -> TTSBackendPreference {
        if EngineCapabilityMatrix.isPiperTTS(repo: repo) {
            return .piper
        }
        if EngineCapabilityMatrix.isMMSTTS(repo: repo) {
            return .metaMMS
        }
        return .mlxAudio
    }

    private static func runLocalModelSmoke(modelManager: ModelManager) async throws {
        print("LOCAL_MODEL_SMOKE_START")
        await modelManager.refreshCacheState()

        print("LOCAL_MODEL_SMOKE_ASR_MODEL repo=\(modelManager.selectedWhisperModel.repo)")
        await modelManager.changeWhisperModel(to: modelManager.selectedWhisperModel)
        guard modelManager.whisperState == .ready else {
            print("LOCAL_MODEL_SMOKE_FAIL asr_state=\(modelManager.whisperState)")
            finish(2)
        }
        let recognizer = WhisperRecognizer()
        try await recognizer.loadModel(from: modelManager.selectedWhisperModelDirectory)
        print("LOCAL_MODEL_SMOKE_ASR_LOAD_PASS")

        print("LOCAL_MODEL_SMOKE_LLM_MODEL repo=\(modelManager.selectedTranslationModel.repo)")
        await modelManager.changeTranslationModel(to: modelManager.selectedTranslationModel)
        guard modelManager.translationState == .ready else {
            print("LOCAL_MODEL_SMOKE_FAIL llm_state=\(modelManager.translationState)")
            finish(2)
        }
        let engine = TranslationEngine()
        try await engine.loadModel(
            repo: modelManager.selectedTranslationModel.repo,
            directory: modelManager.selectedTranslationModelDirectory
        )
        let result = try await engine.translate(
            TranslationRequest(
                text: "Hello.",
                sourceLanguage: LanguageCatalog.language(for: "en"),
                targetLanguage: LanguageCatalog.language(for: "zh")
            )
        )
        guard !result.translatedText.isEmpty else {
            print("LOCAL_MODEL_SMOKE_FAIL empty_translation")
            finish(3)
        }
        print("LOCAL_MODEL_SMOKE_LLM_PASS text=\(result.translatedText)")
        print("LOCAL_MODEL_SMOKE_PASS")
    }

    private static func runEngineBenchmark(modelManager: ModelManager, settings: AppSettings) async throws {
        print("ENGINE_BENCHMARK_START")
        await modelManager.refreshCacheState()

        let tester = ModelEndToEndTester(modelManager: modelManager, settings: settings)
        let startedAt = Date()
        await tester.runStepBenchmarks()
        let elapsed = Date().timeIntervalSince(startedAt)
        let output = EngineBenchmarkOutput(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            elapsedSeconds: elapsed,
            sourceLanguage: ModelEndToEndTester.testSourceLanguage().code,
            targetLanguage: ModelEndToEndTester.testTargetLanguage(
                primary: settings.primaryLanguage,
                partner: settings.partnerLanguage
            ).code,
            totalSteps: tester.stepReports.count,
            successCount: tester.stepReports.filter(\.isSuccess).count,
            failureCount: tester.stepReports.filter { !$0.isSuccess }.count,
            recommendation: tester.stepRecommendation.map(EngineBenchmarkRecommendation.init),
            results: tester.stepReports.map(EngineBenchmarkResult.init)
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(output)
        let outputURL = try engineBenchmarkOutputURL()
        try data.write(to: outputURL, options: .atomic)

        print("ENGINE_BENCHMARK_PASS steps=\(output.totalSteps) success=\(output.successCount) failed=\(output.failureCount) elapsed=\(String(format: "%.2f", elapsed))")
        if let recommendation = output.recommendation {
            print("ENGINE_BENCHMARK_RECOMMENDATION asr=\(recommendation.asr) lm=\(recommendation.lm) tts=\(recommendation.tts)")
        }
        print("ENGINE_BENCHMARK_REPORT path=\(outputURL.path)")
    }

    private static func runFaceToFaceLatencyBenchmark(modelManager: ModelManager, settings: AppSettings) async throws {
        print("FACE_TO_FACE_LATENCY_START")
        let iterations = Int(ProcessInfo.processInfo.environment["FACE_TO_FACE_LATENCY_ITERATIONS"] ?? "") ?? 5
        let report = try await FaceToFaceLatencyBenchmarkRunner.run(
            modelManager: modelManager,
            settings: settings,
            iterations: iterations
        )
        let outputDirectory = try faceToFaceLatencyOutputDirectory()
        let output = try FaceToFaceLatencyBenchmarkRunner.writeReports(report, outputDirectory: outputDirectory)
        print("FACE_TO_FACE_LATENCY_PASS runs=\(report.runCount) translation_p50=\(format(report.releaseToTranslationP50)) speech_start_p50=\(format(report.releaseToSpeechStartP50))")
        print("FACE_TO_FACE_LATENCY_JSON path=\(output.json.path)")
        print("FACE_TO_FACE_LATENCY_MARKDOWN path=\(output.markdown.path)")
    }

    private static func runImageTranslationBenchmark(modelManager: ModelManager, settings: AppSettings) async throws {
        print("IMAGE_TRANSLATION_BENCHMARK_START")
        await modelManager.refreshCacheState()

        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")
        let pipeline = TranslationPipeline(modelManager: modelManager, settings: settings)
        let totalStart = Date()

        let imageStart = Date()
        let image = try makeImageTranslationBenchmarkImage()
        let imageSeconds = Date().timeIntervalSince(imageStart)

        let languageStart = Date()
        let recognitionLanguages = ImageTranslationOCRLanguageBuilder.recognitionLanguages(
            source: source,
            target: target
        )
        let languageSeconds = Date().timeIntervalSince(languageStart)

        let analysisStart = Date()
        let analysis = try await ImageTranslationLayoutAnalyzer().analyzeWithMetrics(
            in: image,
            recognitionLanguages: recognitionLanguages
        )
        let analysisSeconds = Date().timeIntervalSince(analysisStart)
        guard !analysis.regions.isEmpty else {
            throw VTranslatorError.operationFailed("Image translation benchmark found no readable text.")
        }

        let translationStart = Date()
        let translations = try await pipeline.translateTexts(
            analysis.regions.map(\.sourceText),
            source: source,
            target: target
        )
        let translationSeconds = Date().timeIntervalSince(translationStart)
        guard translations.count == analysis.regions.count else {
            throw VTranslatorError.operationFailed("Image translation benchmark returned an incomplete batch.")
        }

        let overlayStart = Date()
        let imageSize = CGSize(width: image.width, height: image.height)
        let displaySize = ImageTranslationOverlayMapper.displaySize(
            fittingWidth: 390,
            imageSize: imageSize
        )
        let overlays = zip(analysis.regions, translations).map { region, result in
            let appearance = ImageTranslationOverlayStyler.appearance(
                for: region.containerBoundingBox ?? region.boundingBox,
                in: image
            )
            _ = ImageTranslationOverlayMapper.replacementRect(
                for: region.boundingBox,
                translatedText: result.translatedText,
                imageSize: imageSize,
                containerSize: displaySize,
                clippingBoundingBox: region.containerBoundingBox
            )
            return ImageTranslationBenchmarkOverlay(
                sourceText: region.sourceText,
                translatedCharacterCount: result.translatedText.count,
                provider: result.provider.title,
                appearance: appearance
            )
        }
        let overlaySeconds = Date().timeIntervalSince(overlayStart)

        let report = ImageTranslationBenchmarkReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            imageWidth: image.width,
            imageHeight: image.height,
            sourceLanguage: source.code,
            targetLanguage: target.code,
            recognitionLanguages: recognitionLanguages,
            totalSeconds: Date().timeIntervalSince(totalStart),
            imageLoadSeconds: imageSeconds,
            recognitionLanguageSeconds: languageSeconds,
            analysisWallSeconds: analysisSeconds,
            bubbleDetectionSeconds: analysis.metrics.bubbleDetectionSeconds,
            bubbleOCRSeconds: analysis.metrics.bubbleOCRSeconds,
            fallbackOCRSeconds: analysis.metrics.fallbackOCRSeconds,
            groupingSeconds: analysis.metrics.groupingSeconds,
            translationSeconds: translationSeconds,
            overlaySeconds: overlaySeconds,
            usedChatPath: analysis.metrics.usedChatPath,
            bubbleCount: analysis.metrics.bubbleCount,
            recognizedLineCount: analysis.metrics.recognizedLineCount,
            regionCount: analysis.metrics.regionCount,
            overlays: overlays
        )
        let outputDirectory = try imageTranslationBenchmarkOutputDirectory()
        let output = try writeImageTranslationBenchmarkReports(report, outputDirectory: outputDirectory)

        print("IMAGE_TRANSLATION_BENCHMARK_PASS total=\(format(report.totalSeconds)) regions=\(report.regionCount) bubbles=\(report.bubbleCount) lines=\(report.recognizedLineCount)")
        print("IMAGE_TRANSLATION_STAGE image=\(format(report.imageLoadSeconds)) languages=\(format(report.recognitionLanguageSeconds)) bubble_detection=\(format(report.bubbleDetectionSeconds)) bubble_ocr=\(format(report.bubbleOCRSeconds)) fallback_ocr=\(format(report.fallbackOCRSeconds)) grouping=\(format(report.groupingSeconds)) translation=\(format(report.translationSeconds)) overlay=\(format(report.overlaySeconds))")
        print("IMAGE_TRANSLATION_BENCHMARK_JSON path=\(output.json.path)")
        print("IMAGE_TRANSLATION_BENCHMARK_MARKDOWN path=\(output.markdown.path)")
    }

    private static func runTTSGenerationBenchmark(modelManager: ModelManager, settings: AppSettings) async throws {
        print("TTS_GENERATION_BENCHMARK_START")
        let environment = ProcessInfo.processInfo.environment
        let iterations = Int(environment["TTS_GENERATION_BENCHMARK_ITERATIONS"] ?? "")
            ?? Int(environment["VTRANSLATOR_TTS_GENERATION_BENCHMARK_ITERATIONS"] ?? "")
            ?? 3
        let languageCodes = (environment["TTS_GENERATION_BENCHMARK_LANGUAGES"]
            ?? environment["VTRANSLATOR_TTS_GENERATION_BENCHMARK_LANGUAGES"])?
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let textOverride = environment["TTS_GENERATION_BENCHMARK_TEXT"]
            ?? environment["VTRANSLATOR_TTS_GENERATION_BENCHMARK_TEXT"]

        let report = await TTSGenerationBenchmarkRunner.run(
            modelManager: modelManager,
            settings: settings,
            iterations: iterations,
            languageCodes: languageCodes,
            textOverride: textOverride
        )
        let outputDirectory = try ttsGenerationBenchmarkOutputDirectory()
        let output = try TTSGenerationBenchmarkRunner.writeReports(report, outputDirectory: outputDirectory)
        let successCount = report.results.filter(\.success).count
        print("TTS_GENERATION_BENCHMARK_PASS results=\(report.results.count) success=\(successCount)")
        print("TTS_GENERATION_BENCHMARK_JSON path=\(output.json.path)")
        print("TTS_GENERATION_BENCHMARK_MARKDOWN path=\(output.markdown.path)")
    }

    private static func runTTSStageBenchmark(modelManager: ModelManager, settings: AppSettings) async throws {
        print("TTS_STAGE_BENCHMARK_START")
        await modelManager.refreshCacheState()
        let tester = ModelEndToEndTester(modelManager: modelManager, settings: settings)
        await tester.runTTSStageBenchmarks()
        let successCount = tester.stepReports.filter(\.isSuccess).count
        let failureCount = tester.stepReports.count - successCount
        print("TTS_STAGE_BENCHMARK_DONE results=\(tester.stepReports.count) success=\(successCount) failure=\(failureCount)")
        for report in tester.stepReports {
            let status = report.isSuccess ? "PASS" : "FAIL"
            print("TTS_STAGE_RESULT \(status) title=\(report.candidate.title) model=\(report.candidate.modelName) error=\(report.errorMessage ?? "")")
        }
    }

    private static func makeImageTranslationBenchmarkImage() throws -> CGImage {
        #if canImport(UIKit)
        let size = CGSize(width: 946, height: 2048)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            UIColor.black.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))

            drawBubble(
                rect: CGRect(x: 122, y: 314, width: 282, height: 92),
                color: UIColor(white: 0.25, alpha: 1),
                textColor: .white,
                text: "Yess honey"
            )
            drawBubble(
                rect: CGRect(x: 272, y: 430, width: 655, height: 146),
                color: UIColor(red: 0.10, green: 0.42, blue: 1.0, alpha: 1),
                textColor: .white,
                text: "Khi nao can phai di kham lai o benh vien?"
            )
            drawBubble(
                rect: CGRect(x: 122, y: 620, width: 285, height: 90),
                color: UIColor(white: 0.25, alpha: 1),
                textColor: .white,
                text: "4 ngay sau"
            )
            drawBubble(
                rect: CGRect(x: 354, y: 742, width: 570, height: 130),
                color: UIColor(red: 0.10, green: 0.42, blue: 1.0, alpha: 1),
                textColor: .white,
                text: "Duoc thoi, luc do toi se di cung ban"
            )
            drawBubble(
                rect: CGRect(x: 122, y: 960, width: 610, height: 250),
                color: UIColor(white: 0.25, alpha: 1),
                textColor: .white,
                text: "Ban da chuan bi gi cho chuyen di chua? Ban phai di nhieu chang bay nhu vay rat met, em cung lo cho anh qua"
            )
            drawBubble(
                rect: CGRect(x: 264, y: 1450, width: 650, height: 356),
                color: UIColor(red: 0.10, green: 0.42, blue: 1.0, alpha: 1),
                textColor: .white,
                text: "Toi se thu don hanh ly cua minh, quan ao, giay va may tinh. Toi thuong xuyen phai ngoi may bay lau nhu vay, khong sao dau, em yeu cu yen tam nhe."
            )
        }
        guard let cgImage = image.cgImage else {
            throw VTranslatorError.operationFailed("Image translation benchmark could not render an image.")
        }
        return cgImage
        #else
        throw VTranslatorError.operationFailed("Image translation benchmark requires UIKit image rendering.")
        #endif
    }

    #if canImport(UIKit)
    private static func drawBubble(
        rect: CGRect,
        color: UIColor,
        textColor: UIColor,
        text: String
    ) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: 32)
        color.setFill()
        path.fill()

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .left
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 38, weight: .regular),
            .foregroundColor: textColor,
            .paragraphStyle: paragraph
        ]
        (text as NSString).draw(
            with: rect.insetBy(dx: 28, dy: 22),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes,
            context: nil
        )
    }
    #endif

    private static func imageTranslationBenchmarkOutputDirectory() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["VTRANSLATOR_IMAGE_TRANSLATION_BENCHMARK_OUTPUT_DIR"], !path.isEmpty {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func writeImageTranslationBenchmarkReports(
        _ report: ImageTranslationBenchmarkReport,
        outputDirectory: URL
    ) throws -> (json: URL, markdown: URL) {
        let jsonURL = outputDirectory.appendingPathComponent("image-translation-benchmark.json")
        let markdownURL = outputDirectory.appendingPathComponent("image-translation-benchmark.md")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: jsonURL, options: .atomic)
        try imageTranslationBenchmarkMarkdown(report).write(to: markdownURL, atomically: true, encoding: .utf8)
        return (jsonURL, markdownURL)
    }

    private static func imageTranslationBenchmarkMarkdown(_ report: ImageTranslationBenchmarkReport) -> String {
        """
        # Image Translation Benchmark

        - generated_at: \(report.generatedAt)
        - image: \(report.imageWidth)x\(report.imageHeight)
        - languages: \(report.sourceLanguage) -> \(report.targetLanguage)
        - recognition_languages: \(report.recognitionLanguages.joined(separator: ", "))
        - chat_path: \(report.usedChatPath)
        - bubbles: \(report.bubbleCount)
        - lines: \(report.recognizedLineCount)
        - regions: \(report.regionCount)

        | Stage | Seconds |
        | --- | ---: |
        | image_load | \(String(format: "%.4f", report.imageLoadSeconds)) |
        | recognition_language_setup | \(String(format: "%.4f", report.recognitionLanguageSeconds)) |
        | bubble_detection | \(String(format: "%.4f", report.bubbleDetectionSeconds)) |
        | bubble_ocr | \(String(format: "%.4f", report.bubbleOCRSeconds)) |
        | fallback_ocr | \(String(format: "%.4f", report.fallbackOCRSeconds)) |
        | grouping | \(String(format: "%.4f", report.groupingSeconds)) |
        | translation | \(String(format: "%.4f", report.translationSeconds)) |
        | overlay | \(String(format: "%.4f", report.overlaySeconds)) |
        | total | \(String(format: "%.4f", report.totalSeconds)) |

        """
    }

    private static func faceToFaceLatencyOutputDirectory() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["VTRANSLATOR_FACE_TO_FACE_LATENCY_OUTPUT_DIR"], !path.isEmpty {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func ttsGenerationBenchmarkOutputDirectory() throws -> URL {
        if let path = ProcessInfo.processInfo.environment["VTRANSLATOR_TTS_GENERATION_BENCHMARK_OUTPUT_DIR"], !path.isEmpty {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func format(_ value: Double?) -> String {
        guard let value else { return "n/a" }
        return String(format: "%.3fs", value)
    }

    private static func engineBenchmarkOutputURL() throws -> URL {
        let fileName = ProcessInfo.processInfo.environment["VTRANSLATOR_ENGINE_BENCHMARK_OUTPUT"]
            ?? "vtranslator-engine-benchmark.json"
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(fileName)
    }

    private struct EngineBenchmarkOutput: Codable {
        let generatedAt: String
        let elapsedSeconds: Double
        let sourceLanguage: String
        let targetLanguage: String
        let totalSteps: Int
        let successCount: Int
        let failureCount: Int
        let recommendation: EngineBenchmarkRecommendation?
        let results: [EngineBenchmarkResult]
    }

    private struct EngineBenchmarkRecommendation: Codable {
        let asr: String
        let asrLanguages: [String: String]
        let lm: String
        let tts: String
        let reason: String

        init(_ recommendation: ModelEndToEndStepRecommendation) {
            asrLanguages = Dictionary(
                uniqueKeysWithValues: recommendation.asrLanguageRecommendations.map {
                    ($0.id, $0.candidate.title)
                }
            )
            asr = recommendation.asr?.candidate.title
                ?? recommendation.asrLanguageRecommendations
                    .map { "\($0.id)=\($0.candidate.title)" }
                    .joined(separator: ",")
            lm = recommendation.lm?.candidate.title ?? ""
            tts = recommendation.tts?.candidate.title ?? ""
            reason = recommendation.summary
        }
    }

    private struct EngineBenchmarkResult: Codable {
        let asrEngine: String
        let asrModel: String
        let lmEngine: String
        let lmModel: String
        let ttsEngine: String
        let ttsModel: String
        let step: String
        let success: Bool
        let totalSeconds: Double?
        let stageSeconds: [EngineBenchmarkStage]
        let providers: [String]
        let outputPreview: String?
        let audioFrameCount: Int?
        let error: String?

        init(_ result: ModelEndToEndStepReport) {
            step = result.candidate.kind.rawValue
            asrEngine = result.candidate.kind == .asr ? result.candidate.engine : ""
            asrModel = result.candidate.kind == .asr ? result.candidate.modelName : ""
            lmEngine = result.candidate.kind == .lm ? result.candidate.engine : ""
            lmModel = result.candidate.kind == .lm ? result.candidate.modelName : ""
            ttsEngine = result.candidate.kind == .tts ? result.candidate.engine : ""
            ttsModel = result.candidate.kind == .tts ? result.candidate.modelName : ""
            success = result.isSuccess
            totalSeconds = result.totalSeconds
            stageSeconds = result.timings.map(EngineBenchmarkStage.init)
            providers = [result.provider?.title].compactMap { $0 }
            outputPreview = result.outputPreview
            audioFrameCount = result.audioFrameCount
            error = result.errorMessage
        }
    }

    private struct EngineBenchmarkStage: Codable {
        let name: String
        let seconds: Double

        init(_ timing: ModelEndToEndStageTiming) {
            name = timing.name
            seconds = timing.seconds
        }
    }

    private struct ImageTranslationBenchmarkReport: Codable {
        let generatedAt: String
        let imageWidth: Int
        let imageHeight: Int
        let sourceLanguage: String
        let targetLanguage: String
        let recognitionLanguages: [String]
        let totalSeconds: Double
        let imageLoadSeconds: Double
        let recognitionLanguageSeconds: Double
        let analysisWallSeconds: Double
        let bubbleDetectionSeconds: Double
        let bubbleOCRSeconds: Double
        let fallbackOCRSeconds: Double
        let groupingSeconds: Double
        let translationSeconds: Double
        let overlaySeconds: Double
        let usedChatPath: Bool
        let bubbleCount: Int
        let recognizedLineCount: Int
        let regionCount: Int
        let overlays: [ImageTranslationBenchmarkOverlay]
    }

    private struct ImageTranslationBenchmarkOverlay: Codable {
        let sourceText: String
        let translatedCharacterCount: Int
        let provider: String
        let backgroundRed: Double
        let backgroundGreen: Double
        let backgroundBlue: Double
        let foregroundRed: Double
        let foregroundGreen: Double
        let foregroundBlue: Double

        init(
            sourceText: String,
            translatedCharacterCount: Int,
            provider: String,
            appearance: ImageTranslationOverlayAppearance
        ) {
            self.sourceText = sourceText
            self.translatedCharacterCount = translatedCharacterCount
            self.provider = provider
            backgroundRed = appearance.backgroundRed
            backgroundGreen = appearance.backgroundGreen
            backgroundBlue = appearance.backgroundBlue
            foregroundRed = appearance.foregroundRed
            foregroundGreen = appearance.foregroundGreen
            foregroundBlue = appearance.foregroundBlue
        }
    }
}
#endif
