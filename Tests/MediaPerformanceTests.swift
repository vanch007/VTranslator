import XCTest
import AVFoundation
import Combine
@testable import VTranslator

final class MediaPerformanceTests: XCTestCase {
    func testManualLanguageCannotSkipRecognitionOrFinishEmptyTranscript() throws {
        var job = MediaTranscriptionJob(displayName: "vi", mediaType: .audio, importSource: .files,
                                        sourceLanguageCode: "vi", targetLanguageCode: "zh", stage: .ready)
        XCTAssertTrue(job.requiresTranscription)
        job.transcriptionCompleted = true
        job.paragraphs = [.init(startTime: 0, endTime: 1, recognizedText: "  \n")]
        XCTAssertTrue(job.requiresTranscription)
        job.paragraphs[0].recognizedText = "Xin chào"
        job.transcriptionCompleted = false
        job.transcriptionNextWindowIndex = 1
        job.setStage(.paused, progress: 0.33)
        let recovered = try JSONDecoder().decode(MediaTranscriptionJob.self, from: JSONEncoder().encode(job))
        XCTAssertTrue(recovered.requiresTranscription)
        job.transcriptionCompleted = true
        XCTAssertFalse(job.requiresTranscription)
        job.sourceLanguageCode = nil
        XCTAssertFalse(job.requiresTranscription)
    }

    func testLegacyMediaCheckpointDistinguishesPartialAndCompletedAudio() throws {
        var job = MediaTranscriptionJob(displayName: "vi", mediaType: .video, importSource: .files,
                                        transcriptionNextWindowIndex: 1, sourceLanguageCode: "vi",
                                        targetLanguageCode: "zh", stage: .paused, progress: 0.32,
                                        paragraphs: [.init(startTime: 0, endTime: 1, recognizedText: "Xin chào")])
        let data = try JSONEncoder().encode(job)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("transcriptionCompleted"))
        job = try JSONDecoder().decode(MediaTranscriptionJob.self, from: data)
        XCTAssertTrue(job.requiresTranscription)
        job.setStage(.needsHyMTModel, progress: 0.56)
        XCTAssertFalse(job.requiresTranscription)
        job.setStage(.ready)
        XCTAssertNotNil(job.completedAt)
        job.setStage(.translating, progress: 0.56)
        XCTAssertNil(job.completedAt)
        XCTAssertFalse(job.requiresTranscription)
    }

    func testTranscriptOnlyNeverRequiresTranslationAfterSourceEdit() {
        var job = MediaTranscriptionJob(displayName: "vi", mediaType: .audio, importSource: .files,
                                        sourceLanguageCode: "vi", targetLanguageCode: "zh", stage: .ready,
                                        paragraphs: [.init(startTime: 0, endTime: 2, recognizedText: "Xin chào")],
                                        subtitleMode: .source)
        job.paragraphs[0].applySourceEdit("Xin chào!")
        XCTAssertFalse(job.requiresTranscription)
        XCTAssertFalse(job.needsTranslation)
        job.subtitleMode = .bilingual
        XCTAssertTrue(job.needsTranslation)
        job.targetLanguageCode = ""
        XCTAssertFalse(job.needsTranslation)
    }

    @MainActor
    func testNewInstallPrefersHyMT3AndKeepsExistingChoices() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "VTranslator.SelectedTranslationModel.v1"
        let fresh = ModelManager(defaults: defaults, modelRootDirectory: root)
        XCTAssertEqual(fresh.selectedTranslationModel.repo, ModelManager.hyMT3Repo)
        XCTAssertEqual(defaults.string(forKey: key), ModelManager.hyMT3Repo)
        XCTAssertEqual(ModelManager.translationModels.first, fresh.selectedTranslationModel)
        for repo in ["illitan/Hy-MT2-1.8B-4bit", "suzuvoice/LMT-60-0.6B-mlx-8bit", ModelManager.hyMT3Repo] {
            defaults.set(repo, forKey: key)
            XCTAssertEqual(ModelManager(defaults: defaults, modelRootDirectory: root).selectedTranslationModel.repo, ModelManager.hyMT3Repo)
        }
    }

    func testLocalTranslationRolloutAndDownloadRouting() throws {
        let repo = ModelManager.hyMT3Repo
        let model = try XCTUnwrap(ModelManager.translationModel(repo: repo))
        for pair in [("vi-VN", "zh-CN"), ("en", "zh"), ("zh", "vi"), ("zh", "en"), ("en", "vi"), ("zh", "th")] {
            XCTAssertTrue(EngineCapabilityMatrix.supportsMLXTranslation(
                modelRepo: repo, sourceCode: pair.0, targetCode: pair.1))
        }
        XCTAssertFalse(EngineCapabilityMatrix.supportsMLXTranslation(
            modelRepo: repo, sourceCode: "zh", targetCode: "zh"))
        let downloaded: Set<String> = [ModelManager.qwen3ASRGGUFRepo, "illitan/Hy-MT2-1.8B-4bit"]
        XCTAssertEqual(MediaSubtitleMode.bilingual.missingModels(downloaded: downloaded, translation: model), [model])
        XCTAssertEqual(MediaTranscriptionJobStage.needsHyMTModel.requiredDownload(translation: model), model)
        let url = try ModelManager.huggingFaceResolveURL(endpoint: ModelManager.huggingFaceEndpoints[0], repo: repo, file: "config.json")
        XCTAssertTrue(url.path.contains(try XCTUnwrap(ModelManager.pinnedRevisions[repo])))
        XCTAssertFalse(EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: "unknown", sourceCode: "en", targetCode: "zh"))
    }

    func testMediaDownloadPlanUsesOnlyMissingModeRequirements() {
        let speech = ModelManager.qwen3ASRGGUFModel
        let hyMT = ModelManager.translationModels[0]
        XCTAssertEqual(MediaSubtitleMode.source.missingModels(downloaded: []), [speech])
        XCTAssertEqual(MediaSubtitleMode.bilingual.missingModels(downloaded: []), [speech, hyMT])
        XCTAssertEqual(MediaSubtitleMode.translation.missingModels(downloaded: [speech.repo]), [hyMT])
        XCTAssertEqual(MediaSubtitleMode.bilingual.missingModels(downloaded: [speech.repo, hyMT.repo]), [])
        XCTAssertEqual(MediaTranscriptionJobStage.needsMossModel.requiredDownload, speech)
        XCTAssertEqual(MediaTranscriptionJobStage.needsHyMTModel.requiredDownload, hyMT)
        XCTAssertNil(MediaTranscriptionJobStage.paused.requiredDownload)
    }

    func testSilentMediaWindowSkipsOnlyNoSpeechAndForwardsHint() async throws {
        let window = MediaAudioWindowReader.Window(samples: [0, 0], startTime: 0, endTime: 1)
        let silent = try await window.recognize(languageCode: "vi") { samples, hint in
            XCTAssertEqual(hint, "vi")
            XCTAssertEqual(samples, [0, 0])
            throw VTranslatorError.noSpeechDetected
        }
        XCTAssertNil(silent)
        let next = try await window.recognize(languageCode: nil) { _, hint in
            XCTAssertNil(hint)
            return SpeechRecognitionResult(text: "Hello", languageCode: "en", provider: .mlxSpeech, confidence: nil)
        }
        XCTAssertEqual(next?.text, "Hello")
        do {
            _ = try await window.recognize(languageCode: nil) { _, _ in throw CancellationError() }
            XCTFail("Cancellation must propagate")
        } catch is CancellationError {}
    }

    @MainActor
    func testMediaLifetimeReleasesLastUseOnSuccessAndFailure() async throws {
        var unloads = 0
        let lifetime = MediaModelLifetime { unloads += 1 }
        await lifetime.withModel {
            await lifetime.withModel { XCTAssertEqual(unloads, 0) }
            XCTAssertEqual(unloads, 0)
        }
        XCTAssertEqual(unloads, 1)
        do {
            try await lifetime.withModel { throw CancellationError() }
            XCTFail("Cancellation must propagate")
        } catch is CancellationError {}
        XCTAssertEqual(unloads, 2)
    }

    @MainActor
    func testMediaLifetimeWaitsForPreviousUnloadBeforeReloading() async {
        let (teardown, signal) = AsyncStream<Void>.makeStream()
        let (gate, finish) = AsyncStream<Void>.makeStream()
        var events = [String]()
        let lifetime = MediaModelLifetime {
            events.append("unloading")
            signal.finish()
            for await _ in gate {}
            events.append("released")
        }
        let first = Task { await lifetime.withModel { events.append("first") } }
        for await _ in teardown {}
        let second = Task { await lifetime.withModel { events.append("second") } }
        await Task.yield()
        finish.finish()
        await first.value
        await second.value
        XCTAssertEqual(events, ["first", "unloading", "released", "second", "unloading", "released"])
    }

    @MainActor
    func testOldEmptyReadyJobOffersRetryWithoutRewritingManifest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MediaTranscriptionJobStore(rootDirectory: root)
        let job = MediaTranscriptionJob(displayName: "vi", mediaType: .audio, importSource: .files,
                                        preparedAudioFilename: "prepared-16k.wav", sourceLanguageCode: "vi",
                                        targetLanguageCode: "zh", stage: .ready, progress: 1)
        try store.create(job)
        let before = try Data(contentsOf: store.manifestURL(for: job))
        await store.reloadAsync()
        let recovered = try XCTUnwrap(store.jobs.first)
        XCTAssertEqual(recovered.stage, .failed)
        XCTAssertEqual(recovered.updatedAt, job.updatedAt)
        XCTAssertTrue(recovered.requiresTranscription)
        XCTAssertEqual(recovered.transcriptionNextWindowIndex, 0)
        XCTAssertEqual(try Data(contentsOf: store.manifestURL(for: job)), before)
    }

    func testAudioWindowCountMatchesLegacyBoundaries() {
        let rate = 16_000
        for (frames, count) in [(0, 0), (1, 1), (30 * rate, 1), (30 * rate + 1, 2),
                                (55 * rate, 2), (55 * rate + 1, 3), (3600 * rate, 144)] {
            XCTAssertEqual(MediaAudioWindowReader.count(for: frames), count)
        }
    }

    func testAudioWindowReaderSeeksToCheckpointAndPreservesOverlap() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let rate = 16_000
        let frames = 55 * rate + 1
        do {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            pcm.frameLength = AVAudioFrameCount(frames)
            let data = try XCTUnwrap(pcm.floatChannelData?[0])
            for i in 0..<frames { data[i] = Float(i) / Float(frames) }
            try file.write(from: pcm)
        }
        let reader = try await MediaAudioWindowReader(url: url)
        XCTAssertEqual(reader.windowCount, 3)
        let second = try await reader.read(1)
        let last = try await reader.read(2)
        let first = try await reader.read(0)
        XCTAssertEqual(second.startTime, 25)
        XCTAssertEqual(second.endTime, 55)
        let nanoFirst = try await reader.read(0, includeOverlap: false)
        let nanoSecond = try await reader.read(1, includeOverlap: false)
        let nanoLast = try await reader.read(2, includeOverlap: false)
        XCTAssertEqual(nanoFirst.endTime, nanoSecond.startTime)
        XCTAssertEqual(nanoSecond.endTime, nanoLast.startTime)
        XCTAssertEqual(nanoFirst.samples.count + nanoSecond.samples.count + nanoLast.samples.count, frames)
        XCTAssertEqual(first.samples.count, 30 * rate)
        XCTAssertEqual(last.samples.count, 5 * rate + 1)
        XCTAssertEqual(last.endTime, Double(frames) / Double(rate))
        XCTAssertEqual(first.samples.suffix(5 * rate), second.samples.prefix(5 * rate))
        XCTAssertEqual(second.samples.suffix(5 * rate), last.samples.prefix(5 * rate))
        XCTAssertEqual(last.samples.last, Float(frames - 1) / Float(frames))
    }

    @MainActor
    func testExportProgressDoesNotRewriteCheckpointsOrReorderTasks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MediaTranscriptionJobStore(rootDirectory: root)
        let job = MediaTranscriptionJob(
            displayName: "Video", mediaType: .video, importSource: .files,
            targetLanguageCode: "zh", stage: .exportingVideo
        )
        try store.create(job)
        let checkpoint = try Data(contentsOf: store.manifestURL(for: job))
        var updates = 0
        let subscription = store.$jobs.dropFirst().sink { _ in updates += 1 }
        for index in 0...1000 { store.updateExportProgress(jobID: job.id, progress: Double(index) / 1000) }
        XCTAssertLessThanOrEqual(updates, 99)
        XCTAssertEqual(store.jobs.first?.progress, 0.99)
        XCTAssertEqual(store.jobs.first?.updatedAt, job.updatedAt)
        XCTAssertEqual(try Data(contentsOf: store.manifestURL(for: job)), checkpoint)

        store.updateExportProgress(jobID: job.id, progress: .nan)
        store.updateExportProgress(jobID: job.id, progress: 0.2)
        XCTAssertEqual(store.jobs.first?.progress, 0.99)
        _ = try store.update(jobID: job.id) { $0.setStage(.ready, progress: 1) }
        store.updateExportProgress(jobID: job.id, progress: 0.6)
        XCTAssertEqual(store.jobs.first?.stage, .ready)
        XCTAssertEqual(store.jobs.first?.progress, 1)
        XCTAssertEqual(MediaTranscriptionJobStore(rootDirectory: root).jobs.first?.stage, .ready)
        withExtendedLifetime(subscription) {}
    }

    @MainActor
    func testAsyncReloadDoesNotPublishUnchangedJobs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MediaTranscriptionJobStore(rootDirectory: root)
        let job = MediaTranscriptionJob(
            displayName: "Audio", mediaType: .audio, importSource: .files, targetLanguageCode: "zh"
        )
        try store.create(job)
        var updates = 0
        let subscription = store.$jobs.dropFirst().sink { _ in updates += 1 }
        await store.reloadAsync()
        XCTAssertEqual(updates, 0)
        XCTAssertEqual(store.jobs.map(\.id), [job.id])
        withExtendedLifetime(subscription) {}
    }

    func testCachedSubtitleLookupPreservesBoundariesAndOverlapOrder() {
        let paragraphs = [
            MediaTranscriptionParagraph(startTime: 4, endTime: 8, recognizedText: "later"),
            MediaTranscriptionParagraph(startTime: 1, endTime: 5, recognizedText: "first"),
            MediaTranscriptionParagraph(startTime: 9, endTime: 9, recognizedText: "brief")
        ]
        let cues = MediaSubtitleTimeline.cues(from: paragraphs, mode: .source)
        for time in [0.0, 1, 4, 5, 5.1, 8, 8.1, 9, 9.04, 9.1] {
            XCTAssertEqual(
                MediaSubtitleTimeline.activeCue(at: time, in: cues),
                MediaSubtitleTimeline.activeCue(at: time, paragraphs: paragraphs, mode: .source)
            )
        }
        XCTAssertEqual(MediaSubtitleTimeline.activeCue(at: 4, in: cues)?.text, "first")
        XCTAssertNil(MediaSubtitleTimeline.activeCue(at: .nan, in: cues))
    }

    func testSubtitleLookupBenchmark() {
        let paragraphs = (0..<1000).map { index in
            MediaTranscriptionParagraph(
                startTime: Double(index * 3), endTime: Double(index * 3 + 2),
                recognizedText: "Original paragraph \(index)", translatedText: "译文 \(index)"
            )
        }
        let times = (0..<300).map { Double($0 * 9) }
        let started = Date()
        let baseline = times.map { MediaSubtitleTimeline.activeCue(at: $0, paragraphs: paragraphs, mode: .bilingual)?.text }
        let baselineSeconds = Date().timeIntervalSince(started)
        let cachedStart = Date()
        let cues = MediaSubtitleTimeline.cues(from: paragraphs, mode: .bilingual)
        let cached = times.map { MediaSubtitleTimeline.activeCue(at: $0, in: cues)?.text }
        let cachedSeconds = Date().timeIntervalSince(cachedStart)
        XCTAssertEqual(cached, baseline)
        print("SUBTITLE_LOOKUP_BENCHMARK paragraphs=1000 lookups=300 rebuild_seconds=\(baselineSeconds) cached_seconds=\(cachedSeconds)")
    }
}

final class CompactModelRoutingTests: XCTestCase {
    func testStreamingPacksRequireMatchingLanguage() {
        XCTAssertEqual(ModelManager.whisperModels, [ModelManager.qwen3ASRGGUFModel])
        for input in ["zh", "vi", "en", "id", "ms", "th"] {
            XCTAssertTrue(EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: input, modelRepo: ModelManager.qwen3ASRGGUFRepo))
            XCTAssertTrue(EngineCapabilityMatrix.liveASRCapability(modelRepo: ModelManager.qwen3ASRGGUFRepo, languageCode: input).emitsPartialText)
        }
    }

    func testMediaJobPreservesRecognizerAndDownloadRequirements() {
        let speech = ModelManager.mediaSpeechModel(repo: nil, source: "vi")
        XCTAssertEqual(speech, ModelManager.qwen3ASRGGUFModel)
        XCTAssertEqual(ModelManager.mediaSpeechModel(repo: "vanch007/mlx-MOSS-Transcribe-Diarize-4bit", source: "id"), ModelManager.qwen3ASRGGUFModel)
        XCTAssertEqual(MediaSubtitleMode.source.missingModels(downloaded: [], speech: speech), [speech])
        XCTAssertEqual(MediaTranscriptionJobStage.needsMossModel.requiredDownload(translation: ModelManager.translationModels[0], speech: speech), speech)
    }

    func testResolvedMediaSpeechModelFallsBackToReadyCohereWhenMossMissing() {
        let resolved = ModelManager.resolvedMediaSpeechModel(
            preferredRepo: nil,
            source: "zh",
            isReady: { $0.repo == ModelManager.qwen3ASRGGUFRepo }
        )
        XCTAssertEqual(resolved, ModelManager.qwen3ASRGGUFModel)
    }

    func testCopyIslandShortEnglishDoesNotMisdetectAsDanish() {
        let primary = LanguageCatalog.language(for: "en")
        let partner = LanguageCatalog.language(for: "zh")
        let selection = CopyIslandLanguageResolver.selectLanguages(
            for: "Hi! Tomorrow's meeting starts at 10:30 AM.",
            primary: primary,
            partner: partner,
            includeLowQuality: false
        )
        XCTAssertEqual(selection.source.code, "en")
        XCTAssertEqual(selection.target.code, "zh")
    }

    func testPiperEspeakSubsegmentsSplitAtWordBoundariesForFastFirstChunk() {
        let chunks = PiperTTSService.synthesisSubsegmentsForTesting(
            text: "Hello, this is the translator Chinese speech recognition test.",
            languageCode: "en",
            phonemeMode: .espeak
        )
        XCTAssertGreaterThanOrEqual(chunks.count, 2)
        XCTAssertLessThanOrEqual(chunks[0].count, 28)
        XCTAssertEqual(chunks.joined(separator: " "), "Hello, this is the translator Chinese speech recognition test.")
    }

    func testRetrainedVoicesHaveIndependentPathsAndPinnedRevisions() async throws {
        let url = URL(fileURLWithPath: #filePath)
        for voice in [PiperVoiceCatalog.chaowenRetrained, PiperVoiceCatalog.vaisRetrained] {
            XCTAssertNotEqual(voice.folderPath, PiperVoiceCatalog.voice(for: voice.languageCode)?.folderPath)
            XCTAssertEqual(PiperVoiceCatalog.voice(id: voice.id), voice)
            let remote = try ModelManager.huggingFaceResolveURL(endpoint: ModelManager.huggingFaceEndpoints[0],
                repo: voice.sourceRepo, file: voice.sourceModelPath)
            XCTAssertTrue(remote.path.contains(ModelManager.piperRetrainRevision))
            let matches = try await ModelManager.matchesPinnedFile(url, repo: voice.sourceRepo, path: voice.sourceConfigPath)
            XCTAssertFalse(matches)
        }
        for repo in [ModelManager.hyMT3Repo] {
            let matches = try await ModelManager.matchesPinnedFile(url, repo: repo, path: "model.safetensors")
            XCTAssertFalse(matches)
        }
    }

    @MainActor
    func testRetiredCacheIsUnlistedButPreserved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let old = "mlx-community/Kokoro-82M-bf16"
        let stale = root.appendingPathComponent("TTS/mlx-community__Kokoro-82M-bf16")
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: true)
        defaults.set([old, "mlx-community/Confucius4-R2T2-8bit"], forKey: "VTranslator.DownloadedModels.v1")
        defaults.set("mlx-community/Confucius4-R2T2-8bit", forKey: "VTranslator.SelectedSpeechModel.v1")
        let manager = ModelManager(defaults: defaults, modelRootDirectory: root)
        await manager.refreshCacheState()
        XCTAssertEqual(manager.selectedWhisperModel.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertTrue(manager.downloadedModels.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stale.path))
        let obsolete = AIModelInfo(name: "Retired", repo: "mlx-community/Confucius4-R2T2-8bit", size: "", ram: "")
        await manager.changeWhisperModel(to: obsolete)
        await manager.ensureSpeechModel(obsolete)
        XCTAssertEqual(manager.selectedWhisperModel.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertNil(manager.downloadStates[obsolete.repo])
    }

    func testVoiceScopeAndRetirements() {
        XCTAssertEqual(EngineCapabilityMatrix.liveTTSCapability(modelRepo: ModelManager.piperTTSPackRepo, languageCode: "en-US").sampleRate, 22_050)
        XCTAssertTrue(EngineCapabilityMatrix.supportsPiperTTS(languageCode: "zh-CN"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsPiperTTS(languageCode: "vi"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMMSTTS(languageCode: "ms"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMMSTTS(languageCode: "th"))
        XCTAssertEqual(ModelManager.normalizedSpeechDefault(from: "mlx-community/Confucius4-R2T2-8bit"), ModelManager.qwen3ASRGGUFRepo)
        XCTAssertNil(ModelManager.whisperModel(repo: "mlx-community/Confucius4-R2T2-8bit"))
    }

    func testUpgradedFastEnginesCatalogAndCapabilities() {
        XCTAssertTrue(EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: "zh", modelRepo: ModelManager.qwen3ASRGGUFRepo))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: "vi", modelRepo: ModelManager.qwen3ASRGGUFRepo))
        XCTAssertEqual(EngineCapabilityMatrix.liveASRCapability(modelRepo: ModelManager.qwen3ASRGGUFRepo, languageCode: "vi").emitsPartialText, true)

        XCTAssertTrue(AppSettingsSnapshot.isSelectableLiveASRModelRepo(ModelManager.qwen3ASRGGUFRepo))
        XCTAssertFalse(AppSettingsSnapshot.isSelectableLiveASRModelRepo("vanch007/SenseVoiceSmall-4bit"))
        XCTAssertFalse(AppSettingsSnapshot.isSelectableLiveASRModelRepo("vanch007/mlx-MOSS-Transcribe-Diarize-4bit"))

        XCTAssertEqual(EngineCapabilityMatrix.liveTTSCapability(modelRepo: ModelManager.piperTTSPackRepo, languageCode: "en-US").sampleRate, 22_050)
        XCTAssertTrue(EngineCapabilityMatrix.supportsPiperTTS(languageCode: "en"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsPiperTTS(languageCode: "zh"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsPiperTTS(languageCode: "vi"))
        XCTAssertTrue(EngineCapabilityMatrix.shouldUseSystemTTS(modelRepo: ModelManager.piperTTSPackRepo, languageCode: "ms"))
        XCTAssertFalse(EngineCapabilityMatrix.shouldUseSystemTTS(modelRepo: ModelManager.metaMMSTTSRepo, languageCode: "ms"))

        let resolvedSpeech = ModelManager.resolvedMediaSpeechModel(
            preferredRepo: nil,
            source: "vi",
            isReady: { $0.repo == ModelManager.qwen3ASRGGUFRepo }
        )
        XCTAssertEqual(resolvedSpeech, ModelManager.qwen3ASRGGUFModel)
    }

    @MainActor
    func testPurgeRetiredModelCachesRemovesObsoleteDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let manager = ModelManager(defaults: defaults, modelRootDirectory: root)
        let retiredDirs = [
            manager.whisperDirectory.appendingPathComponent("vanch007__SenseVoiceSmall-4bit"),
            manager.whisperDirectory.appendingPathComponent("moonshine__tiny-streaming-zh"),
            manager.translationDirectory.appendingPathComponent("illitan__Hy-MT2-1.8B-4bit"),
            manager.ttsDirectory.appendingPathComponent("gradium__phonon-31m-en"),
            manager.ttsDirectory.appendingPathComponent("mlx-community__supertonic-3"),
            manager.ttsDirectory.appendingPathComponent("mlboydaisuke__Audio8-TTS-Preview-0.6b-CoreAI")
        ]
        let keepDirs = [
            manager.whisperDirectory.appendingPathComponent("cstr__qwen3-asr-0.6b-GGUF"),
            manager.translationDirectory.appendingPathComponent("illitan__Hy-MT3-1.8B-4bit"),
            manager.ttsDirectory.appendingPathComponent("vanch007__VTranslator-Piper-TTS-Int8"),
            manager.ttsDirectory.appendingPathComponent("willwade__mms-tts-multilingual-models-onnx")
        ]
        for dir in retiredDirs + keepDirs {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        manager.purgeRetiredModelCaches()

        for dir in retiredDirs {
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), dir.lastPathComponent)
        }
        for dir in keepDirs {
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path), dir.lastPathComponent)
        }
    }

    func testTranslationEnginePrefixMatchingLength() {
        let a = [101, 202, 303, 404, 505, 606]
        let b = [101, 202, 303, 999, 888]
        XCTAssertEqual(TranslationEngine.longestCommonPrefixLength(a, b), 3)
        XCTAssertEqual(TranslationEngine.longestCommonPrefixLength([], b), 0)
        XCTAssertEqual(TranslationEngine.longestCommonPrefixLength(a, a), a.count)
    }
}
