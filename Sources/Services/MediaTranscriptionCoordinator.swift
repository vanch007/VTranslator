import AVFoundation
import Combine
import Foundation
import NaturalLanguage
import Photos
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

@MainActor
public final class MediaTranscriptionCoordinator: ObservableObject {
    public let store: MediaTranscriptionJobStore

    private let modelManager: ModelManager
    func speechModel(for job: MediaTranscriptionJob) -> AIModelInfo {
        ModelManager.resolvedMediaSpeechModel(
            preferredRepo: job.speechModelRepo,
            source: job.sourceLanguageCode,
            isReady: { modelManager.isSpeechModelReady($0) }
        )
    }

    var translationModel: AIModelInfo { modelManager.selectedTranslationModel }
    private let settings: AppSettings
    private let speechRecognizer: WhisperRecognizer
    private let translationEngine: TranslationEngine
    private let speechLifetime: MediaModelLifetime
    private let translationLifetime: MediaModelLifetime
    private var storeObservation: AnyCancellable?
    private var runningTasks: [UUID: Task<Void, Never>] = [:]
    private var pausedJobIDs = Set<UUID>()
    private var continuedProcessingJobIDs = Set<UUID>()
    #if os(iOS)
    private var lifecycleObservers: [NSObjectProtocol] = []
    #endif

    public init(
        modelManager: ModelManager,
        settings: AppSettings,
        store: MediaTranscriptionJobStore? = nil,
        speechRecognizer: WhisperRecognizer? = nil,
        translationEngine: TranslationEngine? = nil
    ) {
        self.modelManager = modelManager
        self.settings = settings
        self.store = store ?? MediaTranscriptionJobStore()
        let recognizer = speechRecognizer ?? WhisperRecognizer()
        let translator = translationEngine ?? TranslationEngine()
        self.speechRecognizer = recognizer
        self.translationEngine = translator
        // Retain warmed models across consecutive media jobs; idle memory cleanup
        // is handled by ModelMemoryCoordinator and explicit pre-export teardown.
        speechLifetime = MediaModelLifetime(retainWarm: speechRecognizer == nil) {
            if speechRecognizer == nil { await recognizer.unloadModel() }
        }
        translationLifetime = MediaModelLifetime(retainWarm: translationEngine == nil) {
            if translationEngine == nil { await translator.unloadModel() }
        }
        storeObservation = self.store.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        #if os(iOS)
        lifecycleObservers = [
            NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.suspendForegroundOnlyJobs()
                }
            },
            NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    await self?.resumeAfterForegrounding()
                }
            }
        ]
        #endif
    }

    deinit {
        for task in runningTasks.values {
            task.cancel()
        }
        #if os(iOS)
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }

    public func importMedia(
        from sourceURL: URL,
        source: MediaTranscriptionImportSource,
        targetLanguage: AppLanguage,
        subtitleMode: MediaSubtitleMode = .bilingual,
        sourceLanguageCode: String? = nil,
        shareInboxItemID: UUID? = nil
    ) async throws -> MediaTranscriptionJob {
        let accessGranted = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessGranted {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let mediaType = try await Self.mediaType(for: sourceURL)
        let name = sourceURL.deletingPathExtension().lastPathComponent
        let ext = sourceURL.pathExtension.isEmpty
            ? (mediaType == .video ? "mov" : "m4a")
            : sourceURL.pathExtension
        var job = MediaTranscriptionJob(
            displayName: name.isEmpty ? "Untitled media" : name,
            mediaType: mediaType,
            importSource: source,
            shareInboxItemID: shareInboxItemID,
            targetLanguageCode: targetLanguage.code
        )
        job.subtitleMode = subtitleMode
        job.sourceLanguageCode = sourceLanguageCode?.isEmpty == false ? sourceLanguageCode : nil
        job.speechModelRepo = ModelManager.resolvedMediaSpeechModel(
            preferredRepo: modelManager.selectedWhisperModel.repo,
            source: job.sourceLanguageCode,
            isReady: { modelManager.isSpeechModelReady($0) }
        ).repo
        job.transcriptionCompleted = false
        try store.create(job)

        let filename = "original.\(ext)"
        let destination = store.jobDirectory(for: job).appendingPathComponent(filename)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            // Await completion before relinquishing the security-scoped source URL.
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.copyItem(at: sourceURL, to: destination)
            }.value
            job.originalMediaFilename = filename
            job.setStage(.preparingMedia, progress: 0.02)
            _ = try store.update(job)
        } catch {
            job.setStage(.failed, errorMessage: error.localizedDescription)
            _ = try? store.update(job)
            throw error
        }
        return job
    }

    public func consumeSharedInbox() async {
        do {
            let target = settings.primaryLanguage
            for item in try MediaShareInbox.pendingItems() {
                let sourceURL = try MediaShareInbox.mediaURL(for: item)
                guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                    try? MediaShareInbox.remove(item)
                    continue
                }
                if let existing = store.jobs.first(where: { $0.shareInboxItemID == item.id }) {
                    if let originalURL = store.originalMediaURL(for: existing),
                       FileManager.default.fileExists(atPath: originalURL.path) {
                        try MediaShareInbox.remove(item)
                        if !existing.stage.isTerminal {
                            start(existing.id)
                        }
                        continue
                    }
                    try? store.remove(existing)
                }
                let job = try await importMedia(
                    from: sourceURL,
                    source: .shareExtension,
                    targetLanguage: target,
                    shareInboxItemID: item.id
                )
                try MediaShareInbox.remove(item)
                start(job.id)
            }
        } catch {
            // The task list remains available even when an individual shared attachment is malformed.
        }
    }

    public func start(_ jobID: UUID, schedulesBackgroundWork: Bool = true) {
        guard runningTasks[jobID] == nil else { return }
        if schedulesBackgroundWork,
           MediaBackgroundProcessingCoordinator.schedule(jobID: jobID) {
            continuedProcessingJobIDs.insert(jobID)
            let task = Task { [weak self] in
                guard let self else { return }
                await self.observeContinuedProcessing(jobID)
            }
            runningTasks[jobID] = task
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.process(jobID)
        }
        runningTasks[jobID] = task
    }

    public func resumePendingJobs() {
        for job in store.jobs where [
            .preparingMedia,
            .transcribing,
            .translating,
            .waitingToResume
        ].contains(job.stage) {
            start(job.id)
        }
    }

    public func processForBackground(_ jobID: UUID) async {
        await process(jobID)
    }

    public func pause(_ jobID: UUID) {
        pausedJobIDs.insert(jobID)
        runningTasks[jobID]?.cancel()
        runningTasks[jobID] = nil
        continuedProcessingJobIDs.remove(jobID)
        _ = try? store.update(jobID: jobID) {
            $0.setStage(.paused, errorMessage: nil)
        }
    }

    public func cancel(_ jobID: UUID) {
        pausedJobIDs.remove(jobID)
        runningTasks[jobID]?.cancel()
        runningTasks[jobID] = nil
        continuedProcessingJobIDs.remove(jobID)
        _ = try? store.update(jobID: jobID) {
            $0.setStage(.cancelled, errorMessage: nil)
        }
    }

    @Published public private(set) var downloadingJobIDs = Set<UUID>()

    public func downloadAndRetry(_ jobID: UUID) async {
        guard let job = store.jobs.first(where: { $0.id == jobID }),
              let model = job.stage.requiredDownload(translation: translationModel, speech: speechModel(for: job)),
              downloadingJobIDs.insert(jobID).inserted else { return }
        defer { downloadingJobIDs.remove(jobID) }
        if job.stage == .needsMossModel {
            await modelManager.ensureSpeechModel(model)
        } else {
            await modelManager.ensureTranslationModel(model)
        }
        guard !Task.isCancelled, let current = store.jobs.first(where: { $0.id == jobID }),
              current.stage == job.stage, current.updatedAt == job.updatedAt else { return }
        guard modelManager.downloadedModels.contains(model.repo) else {
            let message: String
            if case let .error(reason) = modelManager.downloadStates[model.repo] {
                message = reason
            } else {
                message = "\(model.name) is unavailable. Please retry."
            }
            _ = try? store.update(jobID: jobID) { $0.setStage(job.stage, errorMessage: message) }
            return
        }
        // The background observer can still be sleeping when the cache is already ready.
        if continuedProcessingJobIDs.remove(jobID) != nil {
            runningTasks.removeValue(forKey: jobID)?.cancel()
        }
        retry(jobID)
    }

    public func retry(_ jobID: UUID) {
        pausedJobIDs.remove(jobID)
        _ = try? store.update(jobID: jobID) {
            $0.setStage(.waitingToResume, errorMessage: nil)
        }
        start(jobID)
    }

    public func resume(_ jobID: UUID) {
        retry(jobID)
    }

    public func changeTargetLanguage(jobID: UUID, to newTarget: AppLanguage) {
        guard let job = store.jobs.first(where: { $0.id == jobID }), !job.requiresTranscription else { return }
        runningTasks[jobID]?.cancel()
        runningTasks[jobID] = nil
        continuedProcessingJobIDs.remove(jobID)
        pausedJobIDs.remove(jobID)
        _ = try? store.update(jobID: jobID) {
            $0.targetLanguageCode = newTarget.code
            if $0.subtitleMode == .source { $0.subtitleMode = .bilingual }
            $0.errorMessage = nil
            for index in $0.paragraphs.indices {
                $0.paragraphs[index].translatedText = nil
                $0.paragraphs[index].stage = .transcribed
                $0.paragraphs[index].errorMessage = nil
            }
            $0.setStage(.translating, progress: 0.56, errorMessage: nil)
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.translate(jobID: jobID, paragraphIDs: nil)
            self.finishTask(jobID)
        }
        runningTasks[jobID] = task
    }

    public func completeAsTranscriptOnly(jobID: UUID) {
        guard store.jobs.first(where: { $0.id == jobID })?.hasTranscript == true else { return }
        continuedProcessingJobIDs.remove(jobID)
        runningTasks[jobID]?.cancel()
        runningTasks[jobID] = nil
        pausedJobIDs.remove(jobID)
        _ = try? store.update(jobID: jobID) {
            $0.errorMessage = nil
            $0.subtitleMode = .source
            $0.transcriptionCompleted = true
            $0.setStage(.ready, progress: 1.0, errorMessage: nil)
            $0.completedAt = Date()
        }
    }

    public func isPaused(_ jobID: UUID) -> Bool {
        pausedJobIDs.contains(jobID)
    }

    public func updateSourceParagraph(
        jobID: UUID,
        paragraphID: UUID,
        sourceText: String
    ) throws {
        _ = try store.update(jobID: jobID) { job in
            guard let index = job.paragraphs.firstIndex(where: { $0.id == paragraphID }) else {
                return
            }
            job.paragraphs[index].applySourceEdit(sourceText)
            if job.stage == .ready, job.needsTranslation {
                job.setStage(.translating, progress: translationProgress(for: job))
            }
        }
    }

    public func retranslateParagraph(jobID: UUID, paragraphID: UUID) {
        guard runningTasks[jobID] == nil,
              let job = store.jobs.first(where: { $0.id == jobID }),
              job.needsTranslation, !job.requiresTranscription,
              job.stage == .translating || job.stage == .failed || job.stage == .ready else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.translate(jobID: jobID, paragraphIDs: Set([paragraphID]))
            self.finishTask(jobID)
        }
        runningTasks[jobID] = task
    }

    public func delete(_ job: MediaTranscriptionJob) throws {
        runningTasks[job.id]?.cancel()
        runningTasks[job.id] = nil
        continuedProcessingJobIDs.remove(job.id)
        try store.remove(job)
    }

    public func removeOriginalMedia(jobID: UUID) throws {
        guard let job = store.jobs.first(where: { $0.id == jobID }) else {
            throw VTranslatorError.operationFailed("The media task no longer exists.")
        }
        guard job.stage.isTerminal else {
            throw VTranslatorError.operationFailed("Finish or cancel the task before removing its original media.")
        }
        guard let originalURL = store.originalMediaURL(for: job) else { return }
        try FileManager.default.removeItem(at: originalURL)
        _ = try store.update(jobID: jobID) {
            $0.originalMediaFilename = nil
            $0.retainOriginalMedia = false
        }
    }

    public func removeExportedVideo(jobID: UUID) throws {
        guard let job = store.jobs.first(where: { $0.id == jobID }) else {
            throw VTranslatorError.operationFailed("The media task no longer exists.")
        }
        guard let filename = job.exportedVideoFilename else { return }

        let jobDirectory = store.jobDirectory(for: job).standardizedFileURL
        let exportedURL = jobDirectory.appendingPathComponent(filename).standardizedFileURL
        guard exportedURL.deletingLastPathComponent() == jobDirectory else {
            throw VTranslatorError.operationFailed("The exported video path is invalid.")
        }
        if FileManager.default.fileExists(atPath: exportedURL.path) {
            try FileManager.default.removeItem(at: exportedURL)
        }
        _ = try store.update(jobID: jobID) {
            $0.exportedVideoFilename = nil
        }
    }

    public func exportText(
        jobID: UUID,
        format: MediaTranscriptionTextExportFormat,
        mode: MediaSubtitleMode
    ) throws -> URL {
        guard let job = store.jobs.first(where: { $0.id == jobID }) else {
            throw VTranslatorError.operationFailed("The media task no longer exists.")
        }
        let exportsDirectory = store.jobDirectory(for: job)
            .appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportsDirectory, withIntermediateDirectories: true)
        let stem = job.displayName
            .replacingOccurrences(of: "/", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let outputURL = exportsDirectory
            .appendingPathComponent("\(stem.isEmpty ? "transcription" : stem)-\(mode.rawValue)")
            .appendingPathExtension(format.fileExtension)
        let content = MediaSubtitleTimeline.exportedText(
            title: job.displayName,
            paragraphs: job.paragraphs,
            mode: mode,
            format: format
        )
        try content.write(to: outputURL, atomically: true, encoding: .utf8)
        return outputURL
    }

    public func exportBurnedSubtitles(jobID: UUID) {
        guard runningTasks[jobID] == nil else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.renderBurnedSubtitles(jobID: jobID)
            self.finishTask(jobID)
        }
        runningTasks[jobID] = task
    }

    public func saveExportedVideoToPhotoLibrary(jobID: UUID) async throws {
        guard let job = store.jobs.first(where: { $0.id == jobID }),
              let videoURL = store.exportedVideoURL(for: job) else {
            throw VTranslatorError.operationFailed("Generate the subtitled video before saving it to Photos.")
        }

        let authorization = await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
        guard authorization == .authorized || authorization == .limited else {
            throw VTranslatorError.operationFailed(
                "Photos access was not granted. Allow Add Photos access in Settings and try again."
            )
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: videoURL)
            } completionHandler: { saved, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if saved {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: VTranslatorError.operationFailed("Photos did not save the subtitled video.")
                    )
                }
            }
        }
    }

    // A cancelled task can resume after pause, language change or a replacement start.
    // A foreground suspension keeps its cancelled handle until it checkpoints.
    private func isSuperseded(_ jobID: UUID) -> Bool {
        Task.isCancelled && runningTasks[jobID]?.isCancelled != true
    }

    private func process(_ jobID: UUID) async {
        defer { finishTask(jobID) }
        do {
            try Task.checkCancellation()
            guard let job = store.jobs.first(where: { $0.id == jobID }) else { return }
            if job.requiresTranscription {
                let speech = speechModel(for: job)
                guard modelManager.isSpeechModelReady(speech) else {
                    _ = try store.update(jobID: jobID) {
                        $0.setStage(.needsMossModel, errorMessage: "\(speech.name) must be downloaded before transcription.")
                    }
                    return
                }
                if job.preparedAudioFilename == nil {
                    try await prepare(jobID: jobID)
                }
                try Task.checkCancellation()
                try await speechLifetime.withModel {
                    try Task.checkCancellation()
                    try await transcribe(jobID: jobID)
                }
            }
            try Task.checkCancellation()
            guard let postTranscription = store.jobs.first(where: { $0.id == jobID }) else { return }
            guard postTranscription.hasTranscript else { throw VTranslatorError.noSpeechDetected }
            if !postTranscription.needsTranslation {
                _ = try store.update(jobID: jobID) {
                    $0.setStage(.ready, progress: 1.0, errorMessage: nil)
                    $0.completedAt = Date()
                }
                return
            }
            await translate(jobID: jobID, paragraphIDs: nil)
        } catch is CancellationError {
            guard !isSuperseded(jobID) else { return }
            if pausedJobIDs.contains(jobID) {
                _ = try? store.update(jobID: jobID) {
                    $0.setStage(.paused, errorMessage: nil)
                }
            } else if let job = store.jobs.first(where: { $0.id == jobID }),
               !job.stage.isTerminal,
               job.stage != .paused {
                _ = try? store.update(jobID: jobID) {
                    $0.setStage(.waitingToResume, errorMessage: nil)
                }
            }
        } catch {
            guard !isSuperseded(jobID) else { return }
            _ = try? store.update(jobID: jobID) {
                $0.setStage(.failed, errorMessage: error.localizedDescription)
            }
        }
    }

    private func observeContinuedProcessing(_ jobID: UUID) async {
        defer { finishTask(jobID) }
        while !Task.isCancelled {
            await store.reloadAsync()
            guard let job = store.jobs.first(where: { $0.id == jobID }) else { return }
            if job.stage.isTerminal || job.stage == .needsMossModel || job.stage == .needsHyMTModel {
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private func suspendForegroundOnlyJobs() {
        for (jobID, task) in runningTasks where !continuedProcessingJobIDs.contains(jobID) {
            task.cancel()
        }
        if runningTasks.isEmpty {
            Task { @MainActor [weak self] in
                await self?.speechLifetime.evict()
                await self?.translationLifetime.evict()
            }
        }
    }

    private func resumeAfterForegrounding() async {
        await store.reloadAsync()
        resumePendingJobs()
    }

    private func prepare(jobID: UUID) async throws {
        guard let job = store.jobs.first(where: { $0.id == jobID }),
              let originalURL = store.originalMediaURL(for: job) else {
            throw VTranslatorError.operationFailed("The original media file is unavailable.")
        }
        _ = try store.update(jobID: jobID) {
            $0.setStage(.preparingMedia, progress: max($0.progress, 0.04), errorMessage: nil)
        }
        let preparedURL = store.jobDirectory(for: job).appendingPathComponent("prepared-16k.wav")
        let duration = try await MediaAudioPreparation.prepare(
            sourceURL: originalURL,
            mediaType: job.mediaType,
            destinationURL: preparedURL
        )
        try Task.checkCancellation()
        _ = try store.update(jobID: jobID) {
            $0.preparedAudioFilename = preparedURL.lastPathComponent
            $0.duration = duration
            $0.setStage(.transcribing, progress: 0.1, errorMessage: nil)
        }
    }

    private func transcribe(jobID: UUID) async throws {
        guard let job = store.jobs.first(where: { $0.id == jobID }),
              let preparedAudioURL = store.preparedAudioURL(for: job) else {
            throw VTranslatorError.operationFailed("Prepared audio is missing.")
        }
        let speech = speechModel(for: job)
        _ = try store.update(jobID: jobID) {
            $0.transcriptionCompleted = false
            $0.setStage(.transcribing, progress: max($0.progress, 0.12), errorMessage: nil)
        }
        try await speechRecognizer.loadModel(from: modelManager.speechModelDirectory(for: speech))

        try Task.checkCancellation()
        let reader = try await MediaAudioWindowReader(url: preparedAudioURL)
        let windowCount = reader.windowCount
        guard windowCount > 0 else { throw VTranslatorError.noSpeechDetected }
        let startIndex = min(max(job.transcriptionNextWindowIndex ?? 0, 0), windowCount)
        var paragraphs = job.paragraphs
        for index in startIndex..<windowCount {
            let window = try await reader.read(index, includeOverlap: true)
            try Task.checkCancellation()
            let result = try await window.recognize(languageCode: job.sourceLanguageCode) { samples, language in
                try await speechRecognizer.transcribe(audioBuffer: samples, languageCode: language)
            }
            try Task.checkCancellation()
            if let result {
                let windowParagraphs = Self.paragraphs(
                    from: result,
                    windowStart: window.startTime,
                    windowEnd: window.endTime
                )
                Self.merge(windowParagraphs, into: &paragraphs)
            }
            let progress = 0.12 + (0.43 * Double(index + 1) / Double(windowCount))
            _ = try store.update(jobID: jobID) {
                $0.paragraphs = paragraphs
                $0.transcriptionNextWindowIndex = index + 1
                $0.setStage(.transcribing, progress: progress, errorMessage: nil)
            }
        }

        try Task.checkCancellation()
        guard paragraphs.contains(where: { !$0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            _ = try store.update(jobID: jobID) { $0.transcriptionNextWindowIndex = 0 }
            throw VTranslatorError.noSpeechDetected
        }
        let detected = job.sourceLanguageCode ?? Self.detectLanguageCode(for: paragraphs.map(\.sourceText).joined(separator: "\n"))
        _ = try store.update(jobID: jobID) {
            $0.paragraphs = paragraphs
            $0.transcriptionNextWindowIndex = windowCount
            $0.transcriptionCompleted = true
            $0.sourceLanguageCode = detected
            $0.setStage(.translating, progress: 0.56, errorMessage: nil)
        }
    }

    private func translate(jobID: UUID, paragraphIDs: Set<UUID>?) async {
        do {
            try Task.checkCancellation()
            guard let initialJob = store.jobs.first(where: { $0.id == jobID }) else { return }
            guard !initialJob.requiresTranscription else { throw VTranslatorError.noSpeechDetected }
            guard let sourceCode = initialJob.sourceLanguageCode,
                  !sourceCode.isEmpty else {
                _ = try store.update(jobID: jobID) {
                    $0.setStage(.failed, errorMessage: "The source language could not be detected.")
                }
                return
            }
            let source = LanguageCatalog.language(for: sourceCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
            let target = LanguageCatalog.language(for: initialJob.targetLanguageCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
            let hyMT = translationModel
            guard EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: hyMT.repo,
                sourceCode: source.code,
                targetCode: target.code
            ) else {
                _ = try store.update(jobID: jobID) {
                    $0.setStage(
                        .failed,
                        errorMessage: EngineCapabilityMatrix.unsupportedTranslationReason(source: source, target: target)
                    )
                }
                return
            }
            guard modelManager.isTranslationModelReady(hyMT) else {
                _ = try store.update(jobID: jobID) {
                    $0.setStage(.needsHyMTModel, errorMessage: "\(hyMT.name) must be downloaded before translation.")
                }
                return
            }
            try await translationLifetime.withModel {
                try Task.checkCancellation()
                try await translateParagraphs(in: initialJob, paragraphIDs: paragraphIDs,
                                              source: source, target: target, model: hyMT)
            }
        } catch is CancellationError {
            guard !isSuperseded(jobID) else { return }
            if let job = store.jobs.first(where: { $0.id == jobID }),
               !job.stage.isTerminal,
               job.stage != .paused {
                _ = try? store.update(jobID: jobID) {
                    $0.setStage(.waitingToResume, errorMessage: nil)
                }
            }
        } catch {
            guard !isSuperseded(jobID) else { return }
            _ = try? store.update(jobID: jobID) {
                $0.setStage(.failed, errorMessage: error.localizedDescription)
            }
        }
    }

    private func translateParagraphs(
        in initialJob: MediaTranscriptionJob, paragraphIDs: Set<UUID>?,
        source: AppLanguage, target: AppLanguage, model hyMT: AIModelInfo
    ) async throws {
        let jobID = initialJob.id
        try await translationEngine.loadModel(
            repo: hyMT.repo,
            directory: modelManager.translationModelDirectory(for: hyMT)
        )
        try Task.checkCancellation()
        _ = try store.update(jobID: jobID) {
            $0.setStage(.translating, progress: max($0.progress, 0.57), errorMessage: nil)
        }

        let targetIDs = initialJob.paragraphs.filter { paragraph in
            paragraphIDs?.contains(paragraph.id)
                ?? (!paragraph.stage.isTranslated || paragraph.translatedText?.isEmpty != false)
        }.map(\.id)
        for paragraphID in targetIDs {
            try Task.checkCancellation()
            guard let job = store.jobs.first(where: { $0.id == jobID }),
                  let index = job.paragraphs.firstIndex(where: { $0.id == paragraphID }) else {
                continue
            }
            let sourceText = job.paragraphs[index].sourceText
            guard !sourceText.isEmpty else { continue }
            _ = try store.update(jobID: jobID) {
                guard let index = $0.paragraphs.firstIndex(where: { $0.id == paragraphID }) else { return }
                $0.paragraphs[index].stage = .translating
                $0.paragraphs[index].errorMessage = nil
            }
            do {
                let result = try await translationEngine.translate(
                    TranslationRequest(text: sourceText, sourceLanguage: source, targetLanguage: target)
                )
                try Task.checkCancellation()
                _ = try store.update(jobID: jobID) {
                    guard let index = $0.paragraphs.firstIndex(where: { $0.id == paragraphID }),
                          $0.paragraphs[index].sourceText == sourceText else { return }
                    $0.paragraphs[index].applyTranslation(result.translatedText)
                    $0.setStage(.translating, progress: self.translationProgress(for: $0), errorMessage: nil)
                }
            } catch {
                if error is CancellationError { throw error }
                try Task.checkCancellation()
                _ = try store.update(jobID: jobID) {
                    guard let index = $0.paragraphs.firstIndex(where: { $0.id == paragraphID }) else { return }
                    $0.paragraphs[index].stage = .failed
                    $0.paragraphs[index].errorMessage = error.localizedDescription
                }
            }
        }

        guard let finalJob = store.jobs.first(where: { $0.id == jobID }) else { return }
        let hasTranslationFailures = finalJob.paragraphs.contains { $0.stage == .failed }
        if hasTranslationFailures {
            _ = try store.update(jobID: jobID) {
                $0.setStage(.failed, errorMessage: "Some paragraphs could not be translated.")
            }
        } else if finalJob.paragraphs.allSatisfy(\.stage.isTranslated) {
            _ = try store.update(jobID: jobID) {
                $0.setStage(.ready, progress: 1, errorMessage: nil)
            }
        }
    }

    private func finishTask(_ jobID: UUID) {
        guard !isSuperseded(jobID) else { return }
        runningTasks[jobID] = nil
        continuedProcessingJobIDs.remove(jobID)
    }

    private func renderBurnedSubtitles(jobID: UUID) async {
        do {
            try Task.checkCancellation()
            guard let job = store.jobs.first(where: { $0.id == jobID }),
                  job.isVideo,
                  let originalURL = store.originalMediaURL(for: job) else {
                throw VTranslatorError.operationFailed("The original video is unavailable.")
            }
            guard job.stage == .ready else {
                throw VTranslatorError.operationFailed("Finish transcription and translation before exporting video.")
            }
            let filename = "\(job.displayName.replacingOccurrences(of: "/", with: "-"))-subtitled.mov"
            let destination = store.jobDirectory(for: job)
                .appendingPathComponent(filename)
            _ = try store.update(jobID: jobID) {
                $0.setStage(.exportingVideo, progress: 0, errorMessage: nil)
            }
            let cues = MediaSubtitleTimeline.cues(
                from: job.paragraphs,
                mode: job.subtitleMode
            )
            await speechLifetime.evict()
            await translationLifetime.evict()
            await ModelMemoryCoordinator.shared.releaseLoadedModels()
            try await MediaBurnedSubtitleVideoExporter.export(
                sourceURL: originalURL,
                destinationURL: destination,
                cues: cues
            ) { [weak self] exportProgress in
                guard let self else { return }
                self.store.updateExportProgress(jobID: jobID, progress: exportProgress)
            }
            try Task.checkCancellation()
            _ = try store.update(jobID: jobID) {
                $0.exportedVideoFilename = filename
                $0.setStage(.ready, progress: 1, errorMessage: nil)
            }
        } catch is CancellationError {
            guard !isSuperseded(jobID) else { return }
            _ = try? store.update(jobID: jobID) {
                $0.setStage(.ready, progress: 1, errorMessage: nil)
            }
        } catch {
            guard !isSuperseded(jobID) else { return }
            _ = try? store.update(jobID: jobID) {
                $0.setStage(.ready, progress: 1, errorMessage: "Video export failed: \(error.localizedDescription)")
            }
        }
    }

    private func translationProgress(for job: MediaTranscriptionJob) -> Double {
        guard !job.paragraphs.isEmpty else { return 0.57 }
        let translated = job.paragraphs.filter(\.stage.isTranslated).count
        return min(0.99, 0.56 + (0.43 * Double(translated) / Double(job.paragraphs.count)))
    }

    public static func mediaType(for url: URL) async throws -> MediaTranscriptionMediaType {
        if let type = UTType(filenameExtension: url.pathExtension.lowercased()) {
            if type.conforms(to: .movie) || type.conforms(to: .video) {
                return .video
            }
            if type.conforms(to: .audio) {
                return .audio
            }
        }
        let asset = AVURLAsset(url: url)
        if !(try await asset.loadTracks(withMediaType: .video)).isEmpty {
            return .video
        }
        if !(try await asset.loadTracks(withMediaType: .audio)).isEmpty {
            return .audio
        }
        throw VTranslatorError.operationFailed("This file does not contain a supported audio or video track.")
    }

    private static func paragraphs(
        from result: SpeechRecognitionResult,
        windowStart: TimeInterval,
        windowEnd: TimeInterval
    ) -> [MediaTranscriptionParagraph] {
        let segments = result.segments
        if segments.isEmpty {
            return [
                MediaTranscriptionParagraph(
                    startTime: windowStart,
                    endTime: windowEnd,
                    recognizedText: result.text
                )
            ]
        }
        return segments.compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return MediaTranscriptionParagraph(
                speakerID: segment.speakerLabel,
                startTime: windowStart + (segment.start ?? 0),
                endTime: windowStart + (segment.end ?? max(0.2, windowEnd - windowStart)),
                recognizedText: text
            )
        }
    }

    private static func merge(
        _ additions: [MediaTranscriptionParagraph],
        into paragraphs: inout [MediaTranscriptionParagraph]
    ) {
        for addition in additions {
            let normalized = normalizeTranscriptText(addition.recognizedText)
            let isDuplicate = paragraphs.suffix(6).contains { existing in
                let sameSpeaker = existing.speakerID == addition.speakerID
                let overlapping = addition.startTime <= existing.endTime + 0.35
                    && existing.startTime <= addition.endTime + 0.35
                return sameSpeaker
                    && overlapping
                    && normalizeTranscriptText(existing.recognizedText) == normalized
            }
            if !isDuplicate {
                paragraphs.append(addition)
            }
        }
        paragraphs.sort {
            if $0.startTime == $1.startTime {
                return $0.id.uuidString < $1.id.uuidString
            }
            return $0.startTime < $1.startTime
        }
    }

    private static func normalizeTranscriptText(_ text: String) -> String {
        text
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func detectLanguageCode(for text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else { return nil }
        let code = EngineCapabilityMatrix.normalizedLanguageCode(language.rawValue)
        guard LanguageCatalog.languages(includeLowQuality: true).contains(where: { $0.code == code }) else {
            return nil
        }
        return code
    }
}

/// Keeps the checkpoint index compatible with the original 30 s / 5 s overlap layout.
/// File access and PCM copies stay off the main actor, including after a seek on resume.
actor MediaAudioWindowReader {
    struct Window: Sendable {
        let samples: [Float]
        let startTime: TimeInterval
        let endTime: TimeInterval

        func recognize(
            languageCode: String?,
            using recognize: ([Float], String?) async throws -> SpeechRecognitionResult
        ) async throws -> SpeechRecognitionResult? {
            do {
                return try await recognize(samples, languageCode)
            } catch VTranslatorError.noSpeechDetected {
                // Silence is valid in a single window. The whole job must still contain speech.
                return nil
            }
        }
    }

    private static let sampleRate = 16_000
    private static let windowFrames = 30 * sampleRate
    private static let strideFrames = 25 * sampleRate
    private let file: AVAudioFile
    private let buffer: AVAudioPCMBuffer
    private let frameCount: Int
    nonisolated let windowCount: Int

    init(url: URL) async throws {
        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard format.channelCount == 1, format.sampleRate == Double(Self.sampleRate),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192)
        else { throw VTranslatorError.operationFailed("Expected 16 kHz mono media audio.") }
        self.file = file
        self.buffer = buffer
        frameCount = Int(file.length)
        windowCount = Self.count(for: frameCount)
    }

    nonisolated static func count(for frames: Int) -> Int {
        guard frames > 0 else { return 0 }
        guard frames > windowFrames else { return 1 }
        return 2 + (frames - windowFrames - 1) / strideFrames
    }

    func read(_ index: Int, includeOverlap: Bool = true) throws -> Window {
        try Task.checkCancellation()
        guard (0..<windowCount).contains(index) else {
            throw VTranslatorError.operationFailed("Media audio window out of range.")
        }
        let start = index * Self.strideFrames
        // Nano returns a single utterance per window. Consume its overlap only once,
        // retaining the same window indices and the full final tail on resume.
        let limit = includeOverlap || index == windowCount - 1 ? Self.windowFrames : Self.strideFrames
        let length = min(limit, frameCount - start)
        file.framePosition = AVAudioFramePosition(start)
        // AVAudioFile may return a short read before EOF, even for PCM WAV.
        var samples: [Float] = []
        samples.reserveCapacity(length)
        while samples.count < length {
            try Task.checkCancellation()
            let requested = min(buffer.frameCapacity, AVAudioFrameCount(length - samples.count))
            try file.read(into: buffer, frameCount: requested)
            guard buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else {
                throw VTranslatorError.operationFailed("Prepared media audio ended unexpectedly.")
            }
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        return Window(
            samples: samples,
            startTime: Double(start) / Double(Self.sampleRate),
            endTime: Double(start + length) / Double(Self.sampleRate)
        )
    }
}

/// Keep a shared engine loaded while any media job needs it. A new user arriving
/// during teardown must wait until unloading finishes before calling loadModel.
@MainActor
final class MediaModelLifetime {
    private var users = 0
    private var cleanup: Task<Void, Never>?
    private let retainWarm: Bool
    private let unload: () async -> Void

    init(retainWarm: Bool = false, unload: @escaping () async -> Void) {
        self.retainWarm = retainWarm
        self.unload = unload
    }

    func withModel(_ operation: () async throws -> Void) async rethrows {
        users += 1
        await cleanup?.value
        do {
            try await operation()
        } catch {
            await release()
            throw error
        }
        await release()
    }

    private func release() async {
        users -= 1
        guard users == 0, !retainWarm else { return }
        let task = Task { await unload() }
        cleanup = task
        await task.value
        if cleanup == task { cleanup = nil }
    }

    func evict() async {
        guard users == 0 else { return }
        await cleanup?.value
        let task = Task { await unload() }
        cleanup = task
        await task.value
        if cleanup == task { cleanup = nil }
    }
}

public enum MediaAudioPreparation {
    public static func prepare(
        sourceURL: URL,
        mediaType: MediaTranscriptionMediaType,
        destinationURL: URL
    ) async throws -> TimeInterval {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        let sourceAudioURL: URL
        let temporaryURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent("extracted-audio.m4a")
        if mediaType == .video {
            if fileManager.fileExists(atPath: temporaryURL.path) {
                try fileManager.removeItem(at: temporaryURL)
            }
            try await extractAudio(from: sourceURL, to: temporaryURL)
            sourceAudioURL = temporaryURL
        } else {
            sourceAudioURL = sourceURL
        }
        defer {
            if mediaType == .video {
                try? fileManager.removeItem(at: temporaryURL)
            }
        }

        let sourceFile = try AVAudioFile(forReading: sourceAudioURL)
        let duration = Double(sourceFile.length) / sourceFile.processingFormat.sampleRate
        try convertTo16kMonoWAV(from: sourceFile, destinationURL: destinationURL)
        return duration
    }

    public static func load16kMonoPCM(from url: URL) throws -> [Float] {
        let audioFile = try AVAudioFile(
            forReading: url,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: audioFile.processingFormat,
            frameCapacity: AVAudioFrameCount(audioFile.length)
        ) else {
            throw VTranslatorError.operationFailed("Unable to allocate media audio buffer.")
        }
        try audioFile.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    private static func extractAudio(from sourceURL: URL, to destinationURL: URL) async throws {
        let asset = AVURLAsset(url: sourceURL)
        guard let export = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw VTranslatorError.operationFailed("This video cannot be prepared for transcription.")
        }
        export.outputURL = destinationURL
        export.outputFileType = .m4a
        await withCheckedContinuation { continuation in
            export.exportAsynchronously {
                continuation.resume()
            }
        }
        guard export.status == .completed else {
            throw export.error ?? VTranslatorError.operationFailed("Audio extraction from video failed.")
        }
    }

    private static func convertTo16kMonoWAV(
        from sourceFile: AVAudioFile,
        destinationURL: URL
    ) throws {
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            throw VTranslatorError.operationFailed("Unable to configure 16 kHz media audio.")
        }
        guard let converter = AVAudioConverter(
            from: sourceFile.processingFormat,
            to: outputFormat
        ) else {
            throw VTranslatorError.operationFailed("Unable to convert the media audio.")
        }
        let outputFile = try AVAudioFile(
            forWriting: destinationURL,
            settings: outputFormat.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let inputCapacity: AVAudioFrameCount = 8_192
        while sourceFile.framePosition < sourceFile.length {
            try Task.checkCancellation()
            guard let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: sourceFile.processingFormat,
                frameCapacity: inputCapacity
            ) else {
                throw VTranslatorError.operationFailed("Unable to allocate media conversion buffer.")
            }
            let remainingFrames = sourceFile.length - sourceFile.framePosition
            let requestedFrames = AVAudioFrameCount(min(Int64(inputCapacity), remainingFrames))
            try sourceFile.read(into: inputBuffer, frameCount: requestedFrames)
            guard inputBuffer.frameLength > 0 else { break }
            let outputCapacity = AVAudioFrameCount(
                ceil(Double(inputBuffer.frameLength) * outputFormat.sampleRate / sourceFile.processingFormat.sampleRate)
            ) + 1
            guard let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: outputFormat,
                frameCapacity: outputCapacity
            ) else {
                throw VTranslatorError.operationFailed("Unable to allocate converted media buffer.")
            }
            var supplied = false
            let inputBlock: AVAudioConverterInputBlock = { _, status in
                guard !supplied else {
                    status.pointee = .noDataNow
                    return nil
                }
                supplied = true
                status.pointee = .haveData
                return inputBuffer
            }
            var conversionError: NSError?
            let status = converter.convert(
                to: outputBuffer,
                error: &conversionError,
                withInputFrom: inputBlock
            )
            if let conversionError {
                throw conversionError
            }
            guard status != .error else {
                throw VTranslatorError.operationFailed("Media audio conversion failed.")
            }
            if outputBuffer.frameLength > 0 {
                try outputFile.write(from: outputBuffer)
            }
        }
    }
}
