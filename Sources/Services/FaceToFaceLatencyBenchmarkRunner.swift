import Foundation

public struct FaceToFaceLatencyBenchmarkReport: Codable, Equatable {
    public let generatedAt: String
    public let sourceLanguage: String
    public let targetLanguage: String
    public let runCount: Int
    public let releaseToTranslationP50: Double?
    public let releaseToSpeechStartP50: Double?
    public let traces: [FaceToFaceLatencyTrace]
}

@MainActor
public enum FaceToFaceLatencyBenchmarkRunner {
    public static func run(
        modelManager: ModelManager,
        settings: AppSettings,
        iterations: Int = 5
    ) async throws -> FaceToFaceLatencyBenchmarkReport {
        await modelManager.refreshCacheState()
        let audio = try BundledEndToEndAudio.load16kMonoPCM()
        let sourceLanguage = ModelEndToEndTester.testSourceLanguage()
        let targetLanguage = ModelEndToEndTester.testTargetLanguage(
            primary: settings.primaryLanguage,
            partner: settings.partnerLanguage
        )
        var traces: [FaceToFaceLatencyTrace] = []
        let pipeline = TranslationPipeline(
            modelManager: modelManager,
            settings: settings,
            modelPolicy: .skipMissingLocalModels,
            routePolicy: .fastOfflineFaceToFace
        )
        await pipeline.prewarmFaceToFace(source: sourceLanguage, target: targetLanguage)

        for _ in 0..<max(1, iterations) {
            let box = TraceBox(
                trace: FaceToFaceLatencyTrace(
                    sourceLanguageCode: sourceLanguage.code,
                    targetLanguageCode: targetLanguage.code,
                    audioSampleCount: audio.count
                )
            )
            pipeline.tts.onSpeakingStarted = {
                box.update { trace in
                    trace.mark(.ttsStart)
                    trace.recordTTSProvider(pipeline.tts.lastProvider)
                }
            }

            do {
                let (_, translation) = try await pipeline.processSpeechSegment(
                    audio,
                    source: sourceLanguage,
                    target: targetLanguage,
                    detectLanguage: false,
                    onStage: { event in
                        box.record(event)
                    }
                )
                box.update { trace in
                    trace.mark(.ttsRequest)
                }
                pipeline.speak(translation.translatedText, language: targetLanguage)
                await waitForTTSStart(box)
                pipeline.tts.stop()
                box.update { trace in
                    trace.mark(.complete)
                }
            } catch {
                box.update { trace in
                    trace.recordFailure(error)
                }
            }

            traces.append(box.trace)
        }

        return FaceToFaceLatencyBenchmarkReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            sourceLanguage: sourceLanguage.code,
            targetLanguage: targetLanguage.code,
            runCount: traces.count,
            releaseToTranslationP50: percentile(
                traces.compactMap(\.releaseToTranslationSeconds),
                percentile: 0.5
            ),
            releaseToSpeechStartP50: percentile(
                traces.compactMap(\.releaseToSpeechStartSeconds),
                percentile: 0.5
            ),
            traces: traces
        )
    }

    public static func writeReports(
        _ report: FaceToFaceLatencyBenchmarkReport,
        outputDirectory: URL? = nil
    ) throws -> (json: URL, markdown: URL) {
        let directory = outputDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = Self.fileStamp()
        let jsonURL = directory.appendingPathComponent("face-to-face-latency-\(stamp).json")
        let markdownURL = directory.appendingPathComponent("face-to-face-latency-\(stamp).md")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(report).write(to: jsonURL, options: .atomic)
        try markdown(for: report).write(to: markdownURL, atomically: true, encoding: .utf8)
        return (jsonURL, markdownURL)
    }

    private static func waitForTTSStart(_ box: TraceBox) async {
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if box.trace.seconds(for: .ttsStart) != nil {
                return
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private static func percentile(_ values: [Double], percentile: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let index = min(
            sorted.count - 1,
            max(0, Int((Double(sorted.count - 1) * percentile).rounded()))
        )
        return sorted[index]
    }

    private static func fileStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: Date())
    }

    private static func markdown(for report: FaceToFaceLatencyBenchmarkReport) -> String {
        var lines: [String] = [
            "# Face-to-Face Latency Benchmark",
            "",
            "- Generated: \(report.generatedAt)",
            "- Source -> target: \(report.sourceLanguage) -> \(report.targetLanguage)",
            "- Runs: \(report.runCount)",
            "- p50 release -> translation: \(format(report.releaseToTranslationP50))",
            "- p50 release -> speech start: \(format(report.releaseToSpeechStartP50))",
            "",
            "| Run | ASR start | ASR end | Translation end | TTS request | TTS start | Error |",
            "|---:|---:|---:|---:|---:|---:|---|"
        ]
        for (index, trace) in report.traces.enumerated() {
            lines.append(
                "| \(index + 1) | \(format(trace.seconds(for: .asrStart))) | \(format(trace.seconds(for: .asrEnd))) | \(format(trace.seconds(for: .translationEnd))) | \(format(trace.seconds(for: .ttsRequest))) | \(format(trace.seconds(for: .ttsStart))) | \(trace.errorMessage ?? "") |"
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func format(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: "%.3fs", value)
    }

    private final class TraceBox {
        var trace: FaceToFaceLatencyTrace

        init(trace: FaceToFaceLatencyTrace) {
            self.trace = trace
        }

        func update(_ body: (inout FaceToFaceLatencyTrace) -> Void) {
            body(&trace)
        }

        func record(_ event: TranslationPipelineStageEvent) {
            update { trace in
                switch event {
                case .asrStarted:
                    trace.mark(.asrStart)
                case .asrFinished(let speech):
                    trace.mark(.asrEnd)
                    trace.recordSpeech(speech)
                case .translationStarted:
                    trace.mark(.translationStart)
                case .translationFinished(let translation):
                    trace.mark(.translationEnd)
                    trace.recordTranslation(translation)
                }
            }
        }
    }
}
