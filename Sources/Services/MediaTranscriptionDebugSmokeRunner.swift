#if DEBUG
import Darwin
import Foundation

@MainActor
enum MediaTranscriptionDebugSmokeRunner {
    private static let argument = "--run-media-transcription-smoke"
    private static let directoryName = "MediaTranscriptionSmoke"
    private static let inputFilename = "input.wav"
    private static let resultFilename = "result.json"

    private struct Result: Codable {
        struct Paragraph: Codable {
            let speakerID: String?
            let startTime: TimeInterval
            let endTime: TimeInterval
            let source: String
            let translation: String?
            let stage: String
        }

        let status: String
        let stage: String
        let sourceLanguageCode: String?
        let targetLanguageCode: String
        let errorMessage: String?
        let paragraphCount: Int
        let paragraphs: [Paragraph]
        let bilingualSRT: String
    }

    static func runIfRequested(modelManager: ModelManager, settings: AppSettings) {
        guard ProcessInfo.processInfo.arguments.contains(argument) else { return }
        Task { @MainActor in
            let code = await run(modelManager: modelManager, settings: settings)
            fflush(stdout)
            fflush(stderr)
            _exit(code)
        }
    }

    private static func run(modelManager: ModelManager, settings: AppSettings) async -> Int32 {
        do {
            let directory = try smokeDirectory()
            let inputURL = directory.appendingPathComponent(inputFilename)
            guard FileManager.default.fileExists(atPath: inputURL.path) else {
                try writeFailure(
                    directory: directory,
                    stage: "missingInput",
                    error: "Copy a 16 kHz WAV file to Documents/\(directoryName)/\(inputFilename)."
                )
                return 2
            }

            await ModelMemoryCoordinator.shared.releaseLoadedModels()
            await modelManager.refreshCacheState()
            let speechModel = ModelManager.qwen3ASRGGUFModel
            let hyMT = modelManager.selectedTranslationModel
            guard modelManager.isSpeechModelReady(speechModel) else {
                try writeFailure(directory: directory, stage: "needsMossModel", error: "\(speechModel.name) is unavailable.")
                return 3
            }
            guard modelManager.isTranslationModelReady(hyMT) else {
                try writeFailure(directory: directory, stage: "needsHyMTModel", error: "\(hyMT.name) is unavailable.")
                return 4
            }

            let jobStore = MediaTranscriptionJobStore(
                rootDirectory: directory
                    .appendingPathComponent("Jobs", isDirectory: true)
            )
            for existingJob in jobStore.jobs {
                MediaBackgroundProcessingCoordinator.cancel(jobID: existingJob.id)
            }
            let coordinator = MediaTranscriptionCoordinator(
                modelManager: modelManager,
                settings: settings,
                store: jobStore
            )
            let target = LanguageCatalog.language(
                for: ProcessInfo.processInfo.environment["MEDIA_SMOKE_TARGET_LANGUAGE"] ?? "zh",
                includeLowQuality: settings.snapshot.enableLowQualityLanguages
            )
            let job = try await coordinator.importMedia(
                from: inputURL,
                source: .files,
                targetLanguage: target
            )
            print("MEDIA_SMOKE_START job=\(job.id.uuidString) target=\(target.code)")
            coordinator.start(job.id, schedulesBackgroundWork: false)

            let deadline = Date().addingTimeInterval(20 * 60)
            var finalJob = job
            while Date() < deadline {
                guard let current = jobStore.jobs.first(where: { $0.id == job.id }) else { break }
                finalJob = current
                if current.stage.isTerminal || current.stage == .needsMossModel || current.stage == .needsHyMTModel {
                    break
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }

            let succeeded = finalJob.stage == .ready
            try write(
                Result(
                    status: succeeded ? "pass" : "fail",
                    stage: finalJob.stage.rawValue,
                    sourceLanguageCode: finalJob.sourceLanguageCode,
                    targetLanguageCode: finalJob.targetLanguageCode,
                    errorMessage: finalJob.errorMessage,
                    paragraphCount: finalJob.paragraphs.count,
                    paragraphs: finalJob.paragraphs.map {
                        Result.Paragraph(
                            speakerID: $0.speakerID,
                            startTime: $0.startTime,
                            endTime: $0.endTime,
                            source: $0.sourceText,
                            translation: $0.translatedText,
                            stage: $0.stage.rawValue
                        )
                    },
                    bilingualSRT: MediaSubtitleTimeline.srt(
                        from: finalJob.paragraphs,
                        mode: .bilingual
                    )
                ),
                directory: directory
            )
            print("MEDIA_SMOKE_\(succeeded ? "PASS" : "FAIL") stage=\(finalJob.stage.rawValue) paragraphs=\(finalJob.paragraphs.count)")
            return succeeded ? 0 : 5
        } catch {
            guard let directory = try? smokeDirectory() else { return 1 }
            try? writeFailure(directory: directory, stage: "error", error: error.localizedDescription)
            print("MEDIA_SMOKE_FAIL error=\(error.localizedDescription)")
            return 1
        }
    }

    private static func smokeDirectory() throws -> URL {
        guard let documentsDirectory = FileManager.default.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else {
            throw VTranslatorError.operationFailed("The Documents directory is unavailable.")
        }
        let directory = documentsDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func writeFailure(directory: URL, stage: String, error: String) throws {
        try write(
            Result(
                status: "fail",
                stage: stage,
                sourceLanguageCode: nil,
                targetLanguageCode: ProcessInfo.processInfo.environment["MEDIA_SMOKE_TARGET_LANGUAGE"] ?? "zh",
                errorMessage: error,
                paragraphCount: 0,
                paragraphs: [],
                bilingualSRT: ""
            ),
            directory: directory
        )
    }

    private static func write(_ result: Result, directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(result)
        try data.write(
            to: directory.appendingPathComponent(resultFilename),
            options: .atomic
        )
    }
}
#endif
