import Darwin
import Foundation
import MLXAudioCore
import PiperNativeRuntime

public struct TTSGenerationBenchmarkReport: Codable, Equatable {
    public let generatedAt: String
    public let iterations: Int
    public let languageCodes: [String]
    public let results: [TTSGenerationBenchmarkResult]
}

public struct TTSGenerationBenchmarkResult: Codable, Equatable, Identifiable {
    public var id: String {
        "\(backend)|\(languageCode)|\(voiceID ?? "default")|\(iteration)"
    }

    public let backend: String
    public let provider: AIBackendProvider?
    public let modelName: String
    public let modelRepo: String
    public let languageCode: String
    public let voiceID: String?
    public let iteration: Int
    public let runType: String
    public let textCharacters: Int
    public let success: Bool
    public let frames: Int?
    public let sampleRate: Int?
    public let audioDurationSeconds: Double?
    public let firstChunkSeconds: Double?
    public let nativeGenerationSeconds: Double?
    public let wavPackagingSeconds: Double?
    public let totalSeconds: Double?
    public let realTimeFactor: Double?
    public let residentMemoryBeforeBytes: UInt64?
    public let residentMemoryAfterBytes: UInt64?
    public let residentMemoryDeltaBytes: Int64?
    public let physicalMemoryBeforeBytes: UInt64?
    public let physicalMemoryAfterBytes: UInt64?
    public let physicalMemoryDeltaBytes: Int64?
    public let error: String?
}

@MainActor
public enum TTSGenerationBenchmarkRunner {
    public static func run(
        modelManager: ModelManager,
        settings: AppSettings,
        iterations: Int = 3,
        languageCodes: [String]? = nil,
        textOverride: String? = nil
    ) async -> TTSGenerationBenchmarkReport {
        await modelManager.refreshCacheState()
        let samples = samples(
            settings: settings,
            languageCodes: languageCodes,
            textOverride: textOverride
        )
        let runCount = max(1, iterations)
        var results: [TTSGenerationBenchmarkResult] = []

        for sample in samples {
            let language = sample.sourceLanguage
            let text = sample.inputText

            if EngineCapabilityMatrix.supportsPiperTTS(languageCode: language.ttsCode) {
                PiperTTSService.clearSessionCache()
                for iteration in 0..<runCount {
                    results.append(
                        await measurePiper(
                            text: text,
                            language: language,
                            modelManager: modelManager,
                            iteration: iteration
                        )
                    )
                }
            }

            if EngineCapabilityMatrix.supportsMMSTTS(languageCode: language.ttsCode) {
                MetaMMSTTSService.clearSessionCache()
                for iteration in 0..<runCount {
                    results.append(
                        await measureMMS(
                            text: text,
                            language: language,
                            modelManager: modelManager,
                            iteration: iteration
                        )
                    )
                }
            }
        }

        return TTSGenerationBenchmarkReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            iterations: runCount,
            languageCodes: samples.map { $0.sourceLanguage.code },
            results: results
        )
    }

    public static func writeReports(
        _ report: TTSGenerationBenchmarkReport,
        outputDirectory: URL? = nil
    ) throws -> (json: URL, markdown: URL) {
        let directory = outputDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let stamp = fileStamp()
        let jsonURL = directory.appendingPathComponent("tts-generation-benchmark-\(stamp).json")
        let markdownURL = directory.appendingPathComponent("tts-generation-benchmark-\(stamp).md")

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: jsonURL, options: .atomic)
        try markdown(for: report).write(to: markdownURL, atomically: true, encoding: .utf8)
        return (jsonURL, markdownURL)
    }

    private static func samples(
        settings: AppSettings,
        languageCodes: [String]?,
        textOverride: String?
    ) -> [ModelEndToEndStepSample] {
        let languages: [AppLanguage]
        if let languageCodes, !languageCodes.isEmpty {
            languages = languageCodes.map {
                LanguageCatalog.language(for: $0, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
            }
        } else {
            languages = settings.commonLanguages
        }

        let samples = ModelEndToEndTester.ttsBenchmarkSamples(commonLanguages: languages)
        guard let textOverride,
              !textOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return samples
        }
        return samples.map { sample in
            ModelEndToEndStepSample(
                id: sample.id,
                title: sample.title,
                sourceLanguage: sample.sourceLanguage,
                targetLanguage: sample.targetLanguage,
                inputText: textOverride,
                referenceText: textOverride,
                qualityKeywords: sample.qualityKeywords
            )
        }
    }

    private static func measurePiper(
        text: String,
        language: AppLanguage,
        modelManager: ModelManager,
        iteration: Int
    ) async -> TTSGenerationBenchmarkResult {
        let model = ModelManager.piperTTSModel
        let modelDirectory = modelManager.ttsModelDirectory(for: model)
        let runType = iteration == 0 ? "cold" : "warm"
        let voice = PiperVoiceCatalog.readyVoice(for: language.ttsCode, root: modelDirectory)

        guard modelManager.isTTSModelReady(model), let voice else {
            return failure(
                backend: "piper",
                provider: .piperTTS,
                model: model,
                language: language,
                voiceID: voice?.id,
                iteration: iteration,
                runType: runType,
                textCharacters: text.count,
                error: "Piper voice is not ready for \(language.name)."
            )
        }

        let rssBefore = captureCurrentRSSBytes()
        let footprintBefore = captureCurrentPhysicalFootprintBytes()
        let startedAt = Date()
        do {
            let metrics = try await PiperTTSService.generateMetricsForValidation(
                text: text,
                languageCode: language.ttsCode,
                modelDirectory: modelDirectory,
                voice: voice
            )
            let totalSeconds = Date().timeIntervalSince(startedAt)
            let rssAfter = captureCurrentRSSBytes()
            let footprintAfter = captureCurrentPhysicalFootprintBytes()
            let duration = Double(metrics.frames) / Double(metrics.sampleRate)
            return TTSGenerationBenchmarkResult(
                backend: "piper",
                provider: .piperTTS,
                modelName: model.name,
                modelRepo: model.repo,
                languageCode: language.code,
                voiceID: voice.id,
                iteration: iteration,
                runType: runType,
                textCharacters: text.count,
                success: true,
                frames: metrics.frames,
                sampleRate: metrics.sampleRate,
                audioDurationSeconds: duration,
                firstChunkSeconds: metrics.firstChunkSeconds,
                nativeGenerationSeconds: metrics.totalGenerationSeconds,
                wavPackagingSeconds: 0,
                totalSeconds: totalSeconds,
                realTimeFactor: realTimeFactor(seconds: metrics.totalGenerationSeconds, duration: duration),
                residentMemoryBeforeBytes: rssBefore,
                residentMemoryAfterBytes: rssAfter,
                residentMemoryDeltaBytes: memoryDelta(before: rssBefore, after: rssAfter),
                physicalMemoryBeforeBytes: footprintBefore,
                physicalMemoryAfterBytes: footprintAfter,
                physicalMemoryDeltaBytes: memoryDelta(before: footprintBefore, after: footprintAfter),
                error: nil
            )
        } catch {
            let rssAfter = captureCurrentRSSBytes()
            let footprintAfter = captureCurrentPhysicalFootprintBytes()
            return failure(
                backend: "piper",
                provider: .piperTTS,
                model: model,
                language: language,
                voiceID: voice.id,
                iteration: iteration,
                runType: runType,
                textCharacters: text.count,
                residentMemoryBeforeBytes: rssBefore,
                residentMemoryAfterBytes: rssAfter,
                physicalMemoryBeforeBytes: footprintBefore,
                physicalMemoryAfterBytes: footprintAfter,
                error: error.localizedDescription
            )
        }
    }

    private static func measureMMS(
        text: String,
        language: AppLanguage,
        modelManager: ModelManager,
        iteration: Int
    ) async -> TTSGenerationBenchmarkResult {
        let model = ModelManager.metaMMSTTSModel
        let modelDirectory = modelManager.ttsModelDirectory(for: model)
        let runType = iteration == 0 ? "cold" : "warm"

        guard modelManager.isTTSModelReady(model),
              MetaMMSTTSService.isReady(languageCode: language.ttsCode, modelDirectory: modelDirectory) else {
            return failure(
                backend: "metaMMS",
                provider: .metaMMSTTS,
                model: model,
                language: language,
                voiceID: nil,
                iteration: iteration,
                runType: runType,
                textCharacters: text.count,
                error: "Meta MMS-TTS assets are not ready for \(language.name)."
            )
        }

        let rssBefore = captureCurrentRSSBytes()
        let footprintBefore = captureCurrentPhysicalFootprintBytes()
        let startedAt = Date()
        do {
            let pcm = try await MetaMMSTTSService.generatePCM(
                text: text,
                languageCode: language.ttsCode,
                modelDirectory: modelDirectory
            )
            let packagingSeconds = try measureWAVPackaging(samples: pcm.samples, sampleRate: pcm.sampleRate)
            let totalSeconds = Date().timeIntervalSince(startedAt)
            let rssAfter = captureCurrentRSSBytes()
            let footprintAfter = captureCurrentPhysicalFootprintBytes()
            return TTSGenerationBenchmarkResult(
                backend: "metaMMS",
                provider: .metaMMSTTS,
                modelName: model.name,
                modelRepo: model.repo,
                languageCode: language.code,
                voiceID: nil,
                iteration: iteration,
                runType: runType,
                textCharacters: text.count,
                success: true,
                frames: pcm.frames,
                sampleRate: pcm.sampleRate,
                audioDurationSeconds: pcm.durationSeconds,
                firstChunkSeconds: nil,
                nativeGenerationSeconds: pcm.nativeGenerationSeconds,
                wavPackagingSeconds: packagingSeconds,
                totalSeconds: totalSeconds,
                realTimeFactor: realTimeFactor(seconds: pcm.nativeGenerationSeconds, duration: pcm.durationSeconds),
                residentMemoryBeforeBytes: rssBefore,
                residentMemoryAfterBytes: rssAfter,
                residentMemoryDeltaBytes: memoryDelta(before: rssBefore, after: rssAfter),
                physicalMemoryBeforeBytes: footprintBefore,
                physicalMemoryAfterBytes: footprintAfter,
                physicalMemoryDeltaBytes: memoryDelta(before: footprintBefore, after: footprintAfter),
                error: nil
            )
        } catch {
            let rssAfter = captureCurrentRSSBytes()
            let footprintAfter = captureCurrentPhysicalFootprintBytes()
            return failure(
                backend: "metaMMS",
                provider: .metaMMSTTS,
                model: model,
                language: language,
                voiceID: nil,
                iteration: iteration,
                runType: runType,
                textCharacters: text.count,
                residentMemoryBeforeBytes: rssBefore,
                residentMemoryAfterBytes: rssAfter,
                physicalMemoryBeforeBytes: footprintBefore,
                physicalMemoryAfterBytes: footprintAfter,
                error: error.localizedDescription
            )
        }
    }

    private static func failure(
        backend: String,
        provider: AIBackendProvider,
        model: AIModelInfo,
        language: AppLanguage,
        voiceID: String?,
        iteration: Int,
        runType: String,
        textCharacters: Int,
        residentMemoryBeforeBytes: UInt64? = nil,
        residentMemoryAfterBytes: UInt64? = nil,
        physicalMemoryBeforeBytes: UInt64? = nil,
        physicalMemoryAfterBytes: UInt64? = nil,
        error: String
    ) -> TTSGenerationBenchmarkResult {
        TTSGenerationBenchmarkResult(
            backend: backend,
            provider: provider,
            modelName: model.name,
            modelRepo: model.repo,
            languageCode: language.code,
            voiceID: voiceID,
            iteration: iteration,
            runType: runType,
            textCharacters: textCharacters,
            success: false,
            frames: nil,
            sampleRate: nil,
            audioDurationSeconds: nil,
            firstChunkSeconds: nil,
            nativeGenerationSeconds: nil,
            wavPackagingSeconds: nil,
            totalSeconds: nil,
            realTimeFactor: nil,
            residentMemoryBeforeBytes: residentMemoryBeforeBytes,
            residentMemoryAfterBytes: residentMemoryAfterBytes,
            residentMemoryDeltaBytes: memoryDelta(before: residentMemoryBeforeBytes, after: residentMemoryAfterBytes),
            physicalMemoryBeforeBytes: physicalMemoryBeforeBytes,
            physicalMemoryAfterBytes: physicalMemoryAfterBytes,
            physicalMemoryDeltaBytes: memoryDelta(before: physicalMemoryBeforeBytes, after: physicalMemoryAfterBytes),
            error: error
        )
    }

    private static func measureWAVPackaging(samples: [Float], sampleRate: Int) throws -> Double {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("vtranslator-tts-packaging-\(UUID().uuidString)")
            .appendingPathExtension("wav")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let startedAt = CFAbsoluteTimeGetCurrent()
        let writer = try StreamingWAVWriter(url: outputURL, sampleRate: Double(sampleRate))
        try writer.writeChunk(samples)
        _ = writer.finalize()
        return CFAbsoluteTimeGetCurrent() - startedAt
    }

    private static func markdown(for report: TTSGenerationBenchmarkReport) -> String {
        var lines: [String] = [
            "# TTS Generation Benchmark",
            "",
            "- Generated: \(report.generatedAt)",
            "- Iterations: \(report.iterations)",
            "- Languages: \(report.languageCodes.joined(separator: ", "))",
            "",
            "| Backend | Language | Run | Total | Native | First chunk | WAV | RTF | RSS after | RSS delta | Footprint after | Footprint delta | Frames | Error |",
            "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|"
        ]

        for result in report.results {
            lines.append(
                "| \(result.backend) | \(result.languageCode) | \(result.runType) #\(result.iteration + 1) | \(format(result.totalSeconds)) | \(format(result.nativeGenerationSeconds)) | \(format(result.firstChunkSeconds)) | \(format(result.wavPackagingSeconds)) | \(format(result.realTimeFactor)) | \(formatBytes(result.residentMemoryAfterBytes)) | \(formatSignedBytes(result.residentMemoryDeltaBytes)) | \(formatBytes(result.physicalMemoryAfterBytes)) | \(formatSignedBytes(result.physicalMemoryDeltaBytes)) | \(result.frames.map(String.init) ?? "") | \(result.error ?? "") |"
            )
        }

        lines += ["", "## Warm p50", "", "| Backend | Language | Native p50 | Total p50 | RTF p50 | RSS after p50 | RSS delta p50 | Footprint after p50 | Footprint delta p50 |", "|---|---|---:|---:|---:|---:|---:|---:|---:|"]
        for summary in warmSummaries(report.results) {
            lines.append(
                "| \(summary.backend) | \(summary.languageCode) | \(format(summary.nativeP50)) | \(format(summary.totalP50)) | \(format(summary.rtfP50)) | \(formatBytes(summary.residentMemoryAfterP50)) | \(formatSignedBytes(summary.residentMemoryDeltaP50)) | \(formatBytes(summary.physicalMemoryAfterP50)) | \(formatSignedBytes(summary.physicalMemoryDeltaP50)) |"
            )
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func warmSummaries(_ results: [TTSGenerationBenchmarkResult]) -> [WarmSummary] {
        let successfulWarm = results.filter { $0.success && $0.runType == "warm" }
        let grouped = Dictionary(grouping: successfulWarm) { "\($0.backend)|\($0.languageCode)" }
        return grouped.compactMap { key, values in
            let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            return WarmSummary(
                backend: parts[0],
                languageCode: parts[1],
                nativeP50: percentile(values.compactMap(\.nativeGenerationSeconds), percentile: 0.5),
                totalP50: percentile(values.compactMap(\.totalSeconds), percentile: 0.5),
                rtfP50: percentile(values.compactMap(\.realTimeFactor), percentile: 0.5),
                residentMemoryAfterP50: unsignedBytesPercentile(values.compactMap(\.residentMemoryAfterBytes), percentile: 0.5),
                residentMemoryDeltaP50: signedBytesPercentile(values.compactMap(\.residentMemoryDeltaBytes), percentile: 0.5),
                physicalMemoryAfterP50: unsignedBytesPercentile(values.compactMap(\.physicalMemoryAfterBytes), percentile: 0.5),
                physicalMemoryDeltaP50: signedBytesPercentile(values.compactMap(\.physicalMemoryDeltaBytes), percentile: 0.5)
            )
        }
        .sorted {
            if $0.backend != $1.backend { return $0.backend < $1.backend }
            return $0.languageCode < $1.languageCode
        }
    }

    private struct WarmSummary {
        let backend: String
        let languageCode: String
        let nativeP50: Double?
        let totalP50: Double?
        let rtfP50: Double?
        let residentMemoryAfterP50: UInt64?
        let residentMemoryDeltaP50: Int64?
        let physicalMemoryAfterP50: UInt64?
        let physicalMemoryDeltaP50: Int64?
    }

    private static func percentile(_ values: [Double], percentile: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * percentile).rounded())))
        return sorted[index]
    }

    private static func unsignedBytesPercentile(_ values: [UInt64], percentile: Double) -> UInt64? {
        Self.percentile(values.map { Double($0) }, percentile: percentile).map { UInt64(max(0, $0.rounded())) }
    }

    private static func signedBytesPercentile(_ values: [Int64], percentile: Double) -> Int64? {
        Self.percentile(values.map { Double($0) }, percentile: percentile).map { Int64($0.rounded()) }
    }

    private static func realTimeFactor(seconds: Double, duration: Double) -> Double? {
        guard duration > 0 else { return nil }
        return seconds / duration
    }

    private static func captureCurrentRSSBytes() -> UInt64? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4

        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return nil
        }
        return UInt64(info.resident_size)
    }

    private static func captureCurrentPhysicalFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4

        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }

        guard result == KERN_SUCCESS else {
            return nil
        }
        return UInt64(info.phys_footprint)
    }

    private static func memoryDelta(before: UInt64?, after: UInt64?) -> Int64? {
        guard let before, let after else { return nil }
        return Int64(after) - Int64(before)
    }

    private static func format(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: "%.3f", value)
    }

    private static func formatBytes(_ value: UInt64?) -> String {
        guard let value else { return "" }
        return String(format: "%.1f MB", Double(value) / 1_048_576)
    }

    private static func formatSignedBytes(_ value: Int64?) -> String {
        guard let value else { return "" }
        let megabytes = Double(abs(value)) / 1_048_576
        let prefix = value > 0 ? "+" : value < 0 ? "-" : ""
        return "\(prefix)\(String(format: "%.1f", megabytes)) MB"
    }

    private static func fileStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: Date())
    }
}
