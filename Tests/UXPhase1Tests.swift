import XCTest
@testable import VTranslator

final class UXPhase1Tests: XCTestCase {
    func testTextTranslationSessionStorePersistenceAndClear() throws {
        let suite = "TextSessionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store1 = TextTranslationSessionStore(defaults: defaults)
        XCTAssertEqual(store1.inputText, "")
        XCTAssertFalse(store1.hasTranslationResult)

        store1.save(
            input: "Hello, where is the airport bus?",
            primaryOutput: "你好，机场巴士在哪儿？",
            bridgeOutput: "",
            source: "en",
            target: "zh",
            bridge: "en"
        )
        XCTAssertTrue(store1.hasTranslationResult)
        XCTAssertEqual(store1.sourceCode, "en")
        XCTAssertEqual(store1.targetCode, "zh")

        // Recreate store with same defaults to verify persistence
        let store2 = TextTranslationSessionStore(defaults: defaults)
        XCTAssertEqual(store2.inputText, "Hello, where is the airport bus?")
        XCTAssertEqual(store2.primaryOutputText, "你好，机场巴士在哪儿？")
        XCTAssertEqual(store2.sourceCode, "en")
        XCTAssertEqual(store2.targetCode, "zh")
        XCTAssertTrue(store2.hasTranslationResult)

        // Explicit clear (New translation)
        store2.clear()
        XCTAssertEqual(store2.inputText, "")
        XCTAssertEqual(store2.primaryOutputText, "")
        XCTAssertFalse(store2.hasTranslationResult)
        XCTAssertNil(store2.sourceCode)
        XCTAssertNil(store2.targetCode)
        XCTAssertNil(store2.bridgeCode)

        let store3 = TextTranslationSessionStore(defaults: defaults)
        XCTAssertEqual(store3.inputText, "")
        XCTAssertEqual(store3.primaryOutputText, "")
        XCTAssertFalse(store3.hasTranslationResult)
    }

    func testTextTranslationDraftSeparatesPrimaryAndSecondTargetChanges() {
        let speech = TextTranslationDraft(text: "Hi", source: "en", target: "zh", bridge: "vi", secondTargetEnabled: false)
        var draft = speech
        XCTAssertEqual(draft, speech)
        draft = TextTranslationDraft(text: "Hi", source: "en", target: "zh", bridge: "id", secondTargetEnabled: true)
        XCTAssertNotEqual(draft, speech)
        XCTAssertTrue(speech.sharesPrimaryTranslation(with: draft))
        draft = TextTranslationDraft(text: "Bye", source: "en", target: "zh", bridge: "vi", secondTargetEnabled: false)
        XCTAssertFalse(speech.sharesPrimaryTranslation(with: draft))
        draft = TextTranslationDraft(text: "Hi", source: "en", target: "vi", bridge: "zh", secondTargetEnabled: false)
        XCTAssertFalse(speech.sharesPrimaryTranslation(with: draft))
    }

    func testImageTranslationSessionStore() {
        let store = ImageTranslationSessionStore()
        store.clear()
        XCTAssertNil(store.selectedImage)
        XCTAssertEqual(store.overlays.count, 0)

        store.save(
            image: nil,
            size: CGSize(width: 100, height: 100),
            overlays: [],
            recognizedCount: 5,
            source: "zh",
            target: "en",
            isReadingMode: false
        )
        XCTAssertEqual(store.recognizedCount, 5)
        XCTAssertEqual(store.sourceCode, "zh")
        XCTAssertEqual(store.targetCode, "en")

        store.clear()
        XCTAssertEqual(store.recognizedCount, 0)
        XCTAssertNil(store.sourceCode)
        XCTAssertNil(store.targetCode)
    }

    func testEngineCapabilityMatrixHyMT2Boundaries() {
        // Hy-MT3 supports direct and cross-language pairs across its supported language matrix
        XCTAssertTrue(EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "vi", targetCode: "zh"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "zh", targetCode: "vi"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "en", targetCode: "zh"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "zh", targetCode: "en"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "vi", targetCode: "en"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "id", targetCode: "en"))
        XCTAssertFalse(EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "zh", targetCode: "zh"))
    }

    @MainActor
    func testMediaTranscriptionCoordinatorLifecycleAndRecovery() async throws {
        let suite = "MediaLifecycleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        let modelManager = ModelManager(defaults: defaults)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = MediaTranscriptionJobStore(rootDirectory: tempDir)
        let coordinator = MediaTranscriptionCoordinator(
            modelManager: modelManager,
            settings: settings,
            store: store
        )

        let job = MediaTranscriptionJob(
            displayName: "Test Video",
            mediaType: .video,
            importSource: .files,
            sourceLanguageCode: "vi",
            targetLanguageCode: "en",
            stage: .transcribing,
            paragraphs: [
                MediaTranscriptionParagraph(
                    id: UUID(),
                    speakerID: "S01",
                    startTime: 0,
                    endTime: 2.5,
                    recognizedText: "Xin chào các bạn",
                    translatedText: nil,
                    stage: .transcribed
                )
            ]
        )
        try store.create(job)

        // Test Pause
        coordinator.pause(job.id)
        XCTAssertTrue(coordinator.isPaused(job.id))
        let pausedJob = try XCTUnwrap(store.jobs.first(where: { $0.id == job.id }))
        XCTAssertEqual(pausedJob.stage, MediaTranscriptionJobStage.paused)

        // Test Resume
        coordinator.resume(job.id)
        XCTAssertFalse(coordinator.isPaused(job.id))

        // Test Complete as Transcript Only
        coordinator.completeAsTranscriptOnly(jobID: job.id)
        let completedJob = try XCTUnwrap(store.jobs.first(where: { $0.id == job.id }))
        XCTAssertEqual(completedJob.stage, MediaTranscriptionJobStage.ready)
        XCTAssertEqual(completedJob.subtitleMode, MediaSubtitleMode.source)
        XCTAssertEqual(completedJob.progress, 1.0)
        XCTAssertEqual(completedJob.paragraphs.first?.sourceText, "Xin chào các bạn")

        // Test Change Target Language
        let chinese = LanguageCatalog.language(for: "zh")
        coordinator.changeTargetLanguage(jobID: job.id, to: chinese)
        let updatedJob = try XCTUnwrap(store.jobs.first(where: { $0.id == job.id }))
        XCTAssertEqual(updatedJob.targetLanguageCode, "zh")
        XCTAssertEqual(updatedJob.paragraphs.first?.sourceText, "Xin chào các bạn")
        XCTAssertEqual(updatedJob.paragraphs.first?.stage, .transcribed)
    }

    func testTextTranslationOutputPlannerDedupAndFiltering() {
        let source = LanguageCatalog.language(for: "zh")
        let target = LanguageCatalog.language(for: "en")
        let sameAsTarget = LanguageCatalog.language(for: "en")
        let different = LanguageCatalog.language(for: "vi")

        // When bridge target is different from source and primary target
        let resultsWithDifferent = TextTranslationOutputPlanner.resultLanguages(
            source: source,
            primaryTarget: target,
            bridgeTarget: different
        )
        XCTAssertEqual(resultsWithDifferent.map(\.code), ["en", "vi"])

        // When bridge target is same as primary target -> deduped!
        let resultsWithSame = TextTranslationOutputPlanner.resultLanguages(
            source: source,
            primaryTarget: target,
            bridgeTarget: sameAsTarget
        )
        XCTAssertEqual(resultsWithSame.map(\.code), ["en"])

        // When bridge target is same as source -> omitted!
        let resultsWithSource = TextTranslationOutputPlanner.resultLanguages(
            source: source,
            primaryTarget: target,
            bridgeTarget: source
        )
        XCTAssertEqual(resultsWithSource.map(\.code), ["en"])
    }

    func testImageDisplayModeProperties() {
        XCTAssertEqual(ImageDisplayMode.allCases.count, 3)
        XCTAssertEqual(ImageDisplayMode.overlay.title(zh: true), "覆盖")
        XCTAssertEqual(ImageDisplayMode.overlay.title(zh: false), "Overlay")
        XCTAssertEqual(ImageDisplayMode.reader.title(zh: true), "阅读")
        XCTAssertEqual(ImageDisplayMode.reader.title(zh: false), "Reader")
        XCTAssertEqual(ImageDisplayMode.original.title(zh: true), "原图")
        XCTAssertEqual(ImageDisplayMode.original.title(zh: false), "Original")
    }

    func testAppUITextNewTranslationLabels() {
        let zhUI = AppUIText(languageCode: "zh")
        let enUI = AppUIText(languageCode: "en")

        XCTAssertEqual(zhUI.newTranslation, "新建翻译")
        XCTAssertEqual(enUI.newTranslation, "New Translation")
        XCTAssertEqual(zhUI.clear, "清除")
        XCTAssertEqual(enUI.clear, "Clear")
    }
}
