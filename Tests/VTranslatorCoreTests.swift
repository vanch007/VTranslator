import XCTest
import AVFoundation
import AppIntents
import Combine
import PiperNativeRuntime
@testable import MLXAudioCore
import UIKit
import UniformTypeIdentifiers
@testable import VTranslator

final class VTranslatorCoreTests: XCTestCase {
    private static let onePixelPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII="
    )!

    func testMediaSubtitleTimelineCreatesOrderedBilingualSRT() {
        let later = MediaTranscriptionParagraph(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            speakerID: "S02",
            startTime: 62.2,
            endTime: 64.4,
            recognizedText: "Xin chao",
            translatedText: "你好",
            stage: .translated
        )
        let earlier = MediaTranscriptionParagraph(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            speakerID: "S01",
            startTime: 1.5,
            endTime: 3,
            recognizedText: "Hello",
            translatedText: "你好",
            stage: .translated
        )

        let srt = MediaSubtitleTimeline.srt(
            from: [later, earlier],
            mode: .bilingual
        )

        XCTAssertEqual(
            srt,
            """
            1
            00:00:01,500 --> 00:00:03,000
            你好
            Hello

            2
            00:01:02,200 --> 00:01:04,400
            你好
            Xin chao
            """
        )
    }

    func testMediaSubtitleTimelineUsesTheRequestedSubtitleMode() {
        let paragraph = MediaTranscriptionParagraph(
            startTime: 0,
            endTime: 1,
            recognizedText: "Hello",
            translatedText: "你好",
            stage: .translated
        )

        XCTAssertEqual(
            MediaSubtitleTimeline.cues(from: [paragraph], mode: .source).first?.text,
            "Hello"
        )
        XCTAssertEqual(
            MediaSubtitleTimeline.cues(from: [paragraph], mode: .translation).first?.text,
            "你好"
        )
        XCTAssertEqual(
            MediaSubtitleTimeline.cues(from: [paragraph], mode: .bilingual).first?.text,
            "你好\nHello"
        )
    }

    func testMediaBurnedSubtitleExportCaps4K60To1080p30() {
        let configuration = MediaBurnedSubtitleVideoExporter.renderConfiguration(
            naturalSize: CGSize(width: 3_840, height: 2_160),
            preferredTransform: .identity,
            nominalFrameRate: 60
        )

        XCTAssertEqual(configuration.renderSize, CGSize(width: 1_920, height: 1_080))
        XCTAssertEqual(configuration.frameRate, 30)
        XCTAssertEqual(configuration.exportPresetName, AVAssetExportPreset1920x1080)
    }

    func testMediaBurnedSubtitleExportPreservesPortraitOrientationWithoutUpscaling() {
        let portraitTransform = CGAffineTransform(
            a: 0,
            b: 1,
            c: -1,
            d: 0,
            tx: 1_080,
            ty: 0
        )
        let configuration = MediaBurnedSubtitleVideoExporter.renderConfiguration(
            naturalSize: CGSize(width: 1_920, height: 1_080),
            preferredTransform: portraitTransform,
            nominalFrameRate: 30
        )

        XCTAssertEqual(configuration.renderSize, CGSize(width: 1_080, height: 1_920))
        XCTAssertEqual(configuration.frameRate, 30)
        XCTAssertEqual(configuration.transform, portraitTransform)
    }

    func testMediaBurnedSubtitleLayoutUsesCompactLowerSafeArea() {
        let renderSize = CGSize(width: 1_080, height: 1_920)
        let layout = MediaBurnedSubtitleVideoExporter.subtitleLayout(
            renderSize: renderSize,
            text: "你是被家人选中的人吗？\nNgười được hâm cả nhà mình hả?"
        )

        XCTAssertGreaterThan(layout.containerFrame.minY, 0)
        XCTAssertLessThan(layout.containerFrame.maxY, renderSize.height * 0.35)
        XCTAssertLessThanOrEqual(layout.containerFrame.height, renderSize.height * 0.20)
        XCTAssertEqual(layout.containerFrame.midX, renderSize.width / 2, accuracy: 0.001)
        XCTAssertLessThan(layout.secondaryFontSize, layout.primaryFontSize)
    }

    func testMediaJobReadyStageRecordsCompletion() {
        var job = MediaTranscriptionJob(
            displayName: "meeting.m4a",
            mediaType: .audio,
            importSource: .files,
            targetLanguageCode: "zh"
        )
        let completedAt = Date(timeIntervalSince1970: 1_800_000_000)

        job.setStage(.ready, progress: 0.4, at: completedAt)

        XCTAssertEqual(job.progress, 1)
        XCTAssertEqual(job.completedAt, completedAt)
        XCTAssertEqual(job.stage, .ready)
    }

    func testMediaAudioPreparationNormalizesBundledAudio() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorMediaPreparation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let sourceURL = try bundledAudioURL()
        let destinationURL = root.appendingPathComponent("prepared-16k.wav")
        let duration = try await MediaAudioPreparation.prepare(
            sourceURL: sourceURL,
            mediaType: .audio,
            destinationURL: destinationURL
        )
        let audioFile = try AVAudioFile(forReading: destinationURL)
        let samples = try MediaAudioPreparation.load16kMonoPCM(from: destinationURL)

        XCTAssertGreaterThan(duration, 0)
        XCTAssertEqual(audioFile.processingFormat.sampleRate, 16_000, accuracy: 0.01)
        XCTAssertEqual(audioFile.processingFormat.channelCount, 1)
        XCTAssertFalse(samples.isEmpty)
    }

    @MainActor
    func testMediaCoordinatorImportsBundledAudioIntoTaskStorage() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorMediaImport-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sourceURL = try bundledAudioURL()
        let store = MediaTranscriptionJobStore(rootDirectory: root)
        let coordinator = MediaTranscriptionCoordinator(
            modelManager: ModelManager(),
            settings: AppSettings(),
            store: store
        )
        let job = try await coordinator.importMedia(
            from: sourceURL,
            source: .files,
            targetLanguage: LanguageCatalog.language(for: "zh")
        )

        let copiedURL = try XCTUnwrap(store.originalMediaURL(for: job))
        XCTAssertEqual(job.mediaType, .audio)
        XCTAssertEqual(job.importSource, .files)
        XCTAssertEqual(job.stage, .preparingMedia)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedURL.path))
        XCTAssertEqual(try Data(contentsOf: copiedURL), try Data(contentsOf: sourceURL))
    }

    @MainActor
    func testMediaCoordinatorChecksMissingModelsBeforePreparingAndReusesTranscript() async throws {
        let suite = "MediaPreflight.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = MediaTranscriptionJobStore(rootDirectory: root.appendingPathComponent("jobs"))
        let manager = ModelManager(defaults: defaults, modelRootDirectory: root.appendingPathComponent("models"))
        let coordinator = MediaTranscriptionCoordinator(modelManager: manager, settings: AppSettings(defaults: defaults), store: store)
        var job = MediaTranscriptionJob(displayName: "vi", mediaType: .audio, importSource: .files,
                                        sourceLanguageCode: "vi", targetLanguageCode: "zh",
                                        stage: .preparingMedia, subtitleMode: .source)
        try store.create(job)
        await coordinator.processForBackground(job.id)
        coordinator.completeAsTranscriptOnly(jobID: job.id)
        XCTAssertEqual(store.jobs.first?.stage, .needsMossModel)
        XCTAssertNil(store.jobs.first?.preparedAudioFilename)
        job.paragraphs = [.init(startTime: 0, endTime: 2, recognizedText: "Xin chào")]
        job.transcriptionCompleted = true
        job.subtitleMode = .bilingual
        _ = try store.update(job)
        await coordinator.processForBackground(job.id)
        XCTAssertEqual(store.jobs.first?.stage, .needsHyMTModel)
        XCTAssertEqual(store.jobs.first?.paragraphs, job.paragraphs)
        coordinator.completeAsTranscriptOnly(jobID: job.id)
        XCTAssertEqual(store.jobs.first?.stage, .ready)
        let id = job.paragraphs[0].id
        try coordinator.updateSourceParagraph(jobID: job.id, paragraphID: id, sourceText: "Xin chào!")
        coordinator.retranslateParagraph(jobID: job.id, paragraphID: id)
        await Task.yield()
        XCTAssertEqual(store.jobs.first?.paragraphs.first?.sourceText, "Xin chào!")
        XCTAssertEqual(store.jobs.first?.stage, .ready)
    }

    @MainActor
    func testMediaCoordinatorPublishesStoreJobChanges() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorMediaObservation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MediaTranscriptionJobStore(rootDirectory: root)
        let coordinator = MediaTranscriptionCoordinator(
            modelManager: ModelManager(),
            settings: AppSettings(),
            store: store
        )
        let changePublished = expectation(description: "Coordinator publishes nested store changes")
        var observation: AnyCancellable? = coordinator.objectWillChange.sink {
            changePublished.fulfill()
        }

        try store.create(
            MediaTranscriptionJob(
                displayName: "meeting.mov",
                mediaType: .video,
                importSource: .files,
                targetLanguageCode: "zh"
            )
        )

        wait(for: [changePublished], timeout: 1)
        observation?.cancel()
        observation = nil
    }

    @MainActor
    func testMediaTranscriptionJobStorePersistsJobAndParagraphEdit() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorMediaStore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MediaTranscriptionJobStore(rootDirectory: root)
        var job = MediaTranscriptionJob(
            id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
            displayName: "meeting.m4a",
            mediaType: .audio,
            importSource: .files,
            shareInboxItemID: UUID(uuidString: "10000000-0000-0000-0000-000000000003")!,
            transcriptionNextWindowIndex: 2,
            targetLanguageCode: "zh",
            stage: .transcribing
        )
        job.paragraphs = [
            MediaTranscriptionParagraph(
                id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
                startTime: 0,
                endTime: 2,
                recognizedText: "Hello"
            )
        ]
        try store.create(job)

        let updated = try store.update(jobID: job.id) {
            $0.paragraphs[0].applySourceEdit("Hello there")
            $0.setStage(.translating, progress: 0.5)
        }
        XCTAssertEqual(updated.paragraphs[0].sourceText, "Hello there")
        XCTAssertNil(updated.paragraphs[0].translatedText)
        XCTAssertEqual(updated.stage, .translating)
        XCTAssertEqual(updated.transcriptionNextWindowIndex, 2)

        let reloaded = MediaTranscriptionJobStore(rootDirectory: root)
        XCTAssertEqual(reloaded.jobs, [updated])
    }

    @MainActor
    func testMediaCoordinatorRemovesOriginalWithoutDeletingTranscript() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorMediaRemoval-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MediaTranscriptionJobStore(rootDirectory: root)
        var job = MediaTranscriptionJob(
            displayName: "meeting.m4a",
            mediaType: .audio,
            importSource: .files,
            originalMediaFilename: "original.m4a",
            targetLanguageCode: "zh",
            stage: .ready,
            paragraphs: [
                MediaTranscriptionParagraph(
                    startTime: 0,
                    endTime: 1,
                    recognizedText: "Hello",
                    translatedText: "你好",
                    stage: .translated
                )
            ]
        )
        job.setStage(.ready)
        try store.create(job)
        let originalURL = try XCTUnwrap(store.originalMediaURL(for: job))
        try Data("audio".utf8).write(to: originalURL)

        let coordinator = MediaTranscriptionCoordinator(
            modelManager: ModelManager(),
            settings: AppSettings(),
            store: store
        )
        try coordinator.removeOriginalMedia(jobID: job.id)

        let updated = try XCTUnwrap(store.jobs.first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertNil(updated.originalMediaFilename)
        XCTAssertFalse(updated.retainOriginalMedia)
        XCTAssertEqual(updated.paragraphs, job.paragraphs)
    }

    @MainActor
    func testMediaCoordinatorRemovesOnlyExportedVideo() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorMediaExportRemoval-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = MediaTranscriptionJobStore(rootDirectory: root)
        let paragraph = MediaTranscriptionParagraph(
            startTime: 0,
            endTime: 1,
            recognizedText: "Hello",
            translatedText: "你好",
            stage: .translated
        )
        let job = MediaTranscriptionJob(
            displayName: "meeting.mov",
            mediaType: .video,
            importSource: .files,
            originalMediaFilename: "original.mov",
            targetLanguageCode: "zh",
            stage: .ready,
            paragraphs: [paragraph],
            exportedVideoFilename: "meeting-subtitled.mov"
        )
        try store.create(job)
        let originalURL = try XCTUnwrap(store.originalMediaURL(for: job))
        let exportedURL = store.jobDirectory(for: job)
            .appendingPathComponent("meeting-subtitled.mov")
        try Data("original".utf8).write(to: originalURL)
        try Data("rendered".utf8).write(to: exportedURL)

        let coordinator = MediaTranscriptionCoordinator(
            modelManager: ModelManager(),
            settings: AppSettings(),
            store: store
        )
        try coordinator.removeExportedVideo(jobID: job.id)

        let updated = try XCTUnwrap(store.jobs.first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: exportedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: originalURL.path))
        XCTAssertNil(updated.exportedVideoFilename)
        XCTAssertEqual(updated.paragraphs, [paragraph])
        XCTAssertEqual(updated.stage, .ready)
    }

    func testPeerTranslationMessageRoundTrip() throws {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let message = PeerTranslationMessage(
            id: id,
            mode: .conversation,
            senderName: "Tester",
            sourceLanguage: "en",
            targetLanguage: "vi",
            originalText: "Hello",
            translatedText: "Xin chao",
            isFinal: true,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000)
        )

        let data = try JSONEncoder().encode(message)
        let decoded = try JSONDecoder().decode(PeerTranslationMessage.self, from: data)

        XCTAssertEqual(decoded, message)
    }

    private func bundledAudioURL() throws -> URL {
        try XCTUnwrap(
            Bundle.main.url(
                forResource: "vtranslator-e2e-en",
                withExtension: "wav"
            )
        )
    }

    func testNearbyConversationEnvelopeRoundTrip() throws {
        let utterance = NearbyConversationUtterance(
            originalText: "Hello",
            translatedText: "Xin chào",
            sourceLanguage: "en",
            targetLanguage: "vi"
        )
        let envelope = NearbyConversationEnvelope(
            sessionID: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            id: UUID(uuidString: "22222222-3333-4444-5555-666666666666")!,
            senderID: UUID(uuidString: "33333333-4444-5555-6666-777777777777")!,
            sequence: 7,
            type: .utterance,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000),
            utterance: utterance
        )

        let data = try JSONEncoder().encode(envelope)
        let decoded = try JSONDecoder().decode(NearbyConversationEnvelope.self, from: data)

        XCTAssertEqual(decoded, envelope)
        XCTAssertEqual(decoded.protocolVersion, 3)
        XCTAssertEqual(decoded.utterance, utterance)
    }

    func testNearbyConversationHelloCarriesOnlyLocalLanguage() throws {
        let hello = NearbyConversationHello(
            appVersion: "3.0",
            displayName: "Test iPhone",
            localLanguage: "vi"
        )
        let envelope = NearbyConversationEnvelope(
            sessionID: UUID(),
            senderID: UUID(),
            sequence: 1,
            type: .hello,
            hello: hello
        )

        let data = try JSONEncoder().encode(envelope)
        let decoded = try JSONDecoder().decode(NearbyConversationEnvelope.self, from: data)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let helloJSON = try XCTUnwrap(json["hello"] as? [String: Any])

        XCTAssertEqual(decoded.hello, hello)
        XCTAssertEqual(decoded.hello?.localLanguage, "vi")
        XCTAssertNil(helloJSON["sourceLanguage"])
        XCTAssertNil(helloJSON["targetLanguage"])
    }

    func testNearbyConversationDeviceNameUsesSystemNameInsteadOfDefaultAppName() {
        let senderID = UUID(uuidString: "33333333-4444-5555-6666-777777777777")!

        XCTAssertEqual(
            NearbyConversationDeviceNameResolver.resolve(
                nickname: "VTranslator",
                systemName: "Vanch's iPhone",
                modelName: "iPhone",
                senderID: senderID
            ),
            "Vanch's iPhone"
        )
        XCTAssertEqual(
            NearbyConversationDeviceNameResolver.resolve(
                nickname: "VTranslator",
                systemName: "iPhone",
                modelName: "iPhone",
                senderID: senderID
            ),
            "iPhone · 3333"
        )
        XCTAssertEqual(
            NearbyConversationDeviceNameResolver.resolve(
                nickname: "Meeting Phone",
                systemName: "iPhone",
                modelName: "iPhone",
                senderID: senderID
            ),
            "Meeting Phone"
        )
    }

    func testNearbyConversationAcknowledgementRoundTrip() throws {
        let messageID = UUID(uuidString: "44444444-5555-6666-7777-888888888888")!
        let acknowledgement = NearbyConversationAcknowledgement(messageID: messageID, accepted: true)
        let envelope = NearbyConversationEnvelope(
            sessionID: UUID(),
            senderID: UUID(),
            sequence: 2,
            type: .acknowledgement,
            acknowledgement: acknowledgement
        )

        let decoded = try JSONDecoder().decode(
            NearbyConversationEnvelope.self,
            from: JSONEncoder().encode(envelope)
        )

        XCTAssertEqual(decoded.acknowledgement, acknowledgement)
    }

    func testNearbyConversationDeduplicatorEvictsOldestID() {
        var deduplicator = NearbyConversationDeduplicator(capacity: 2)
        let first = UUID()
        let second = UUID()
        let third = UUID()

        XCTAssertTrue(deduplicator.insert(first))
        XCTAssertFalse(deduplicator.insert(first))
        XCTAssertTrue(deduplicator.insert(second))
        XCTAssertTrue(deduplicator.insert(third))
        XCTAssertTrue(deduplicator.insert(first))
    }

    func testHomeModeUsageStoreReturnsDefaultRecommendationsWithoutHistory() throws {
        let suiteName = "VTranslatorTests.HomeModeDefaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HomeModeUsageStore(defaults: defaults, storageKey: "usage")

        XCTAssertEqual(store.recommendedTiles(), [.image, .copyIsland])
    }

    func testHomeModeUsageStorePrioritizesRecentUsage() throws {
        let suiteName = "VTranslatorTests.HomeModeRecent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HomeModeUsageStore(defaults: defaults, storageKey: "usage")
        let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

        store.record(.liveTranslate, at: baseDate)
        store.record(.text, at: baseDate.addingTimeInterval(10))
        store.record(.copyIsland, at: baseDate.addingTimeInterval(20))

        XCTAssertEqual(store.recommendedTiles(), [.copyIsland, .text])
    }

    func testHomeModeUsageStorePersistsCountsAndUsesDefaultTieBreak() throws {
        let suiteName = "VTranslatorTests.HomeModePersist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let key = "usage"
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let store = HomeModeUsageStore(defaults: defaults, storageKey: key)

        store.record(.text, at: date)
        store.record(.text, at: date)

        let restored = HomeModeUsageStore(defaults: defaults, storageKey: key)

        XCTAssertEqual(restored.usageByMode[HomeModeTile.text.rawValue]?.useCount, 2)
        XCTAssertEqual(restored.recommendedTiles(from: [.image, .text], limit: 2), [.text, .image])
    }

    func testLanguageCatalogLowQualityGate() {
        let primary = LanguageCatalog.languages(includeLowQuality: false)
        XCTAssertTrue(primary.contains { $0.code == "en" })
        XCTAssertTrue(primary.contains { $0.code == "zh" })
        XCTAssertTrue(primary.contains { $0.code == "vi" })
        XCTAssertTrue(primary.contains { $0.code == "id" })
        XCTAssertTrue(primary.contains { $0.code == "ms" })
        XCTAssertTrue(primary.contains { $0.code == "th" })
        XCTAssertEqual(LanguageCatalog.language(for: "id", includeLowQuality: false).ttsCode, "id-ID")
        XCTAssertEqual(LanguageCatalog.language(for: "ms", includeLowQuality: false).ttsCode, "ms-MY")
        XCTAssertEqual(LanguageCatalog.language(for: "th", includeLowQuality: false).ttsCode, "th-TH")
        XCTAssertFalse(primary.contains { $0.code == "hi" })

        let expanded = LanguageCatalog.languages(includeLowQuality: true)
        XCTAssertTrue(expanded.contains { $0.code == "hi" })
        XCTAssertGreaterThan(expanded.count, primary.count)
    }

    @MainActor
    func testCommonLanguagesDriveVisibleLanguageList() {
        let suiteName = "VTranslatorTests.CommonLanguages.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.commonLanguages.map(\.code), ["zh", "en", "vi", "id", "ms", "th"])

        settings.setCommonLanguage(LanguageCatalog.language(for: "ja"), isEnabled: true)
        XCTAssertEqual(settings.commonLanguages.map(\.code), ["zh", "en", "vi", "id", "ms", "th", "ja"])

        settings.setCommonLanguage(LanguageCatalog.language(for: "vi"), isEnabled: false)
        XCTAssertEqual(settings.commonLanguages.map(\.code), ["zh", "en", "id", "ms", "th", "ja"])

        settings.setCommonLanguage(LanguageCatalog.language(for: "zh"), isEnabled: false)
        settings.setCommonLanguage(LanguageCatalog.language(for: "en"), isEnabled: false)
        settings.setCommonLanguage(LanguageCatalog.language(for: "id"), isEnabled: false)
        settings.setCommonLanguage(LanguageCatalog.language(for: "ms"), isEnabled: false)
        settings.setCommonLanguage(LanguageCatalog.language(for: "th"), isEnabled: false)
        XCTAssertEqual(settings.commonLanguages.count, 2)
    }

    @MainActor
    func testLegacyCommonLanguagesAddSoutheastAsiaDefaultsOnce() throws {
        let suiteName = "VTranslatorTests.CommonLanguagesMigration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var legacy = AppSettingsSnapshot.defaultValue
        legacy.commonLanguageCodes = ["en", "zh", "vi"]
        defaults.set(try JSONEncoder().encode(legacy), forKey: "VTranslator.AppSettings.v1")

        let settings = AppSettings(defaults: defaults)

        XCTAssertEqual(settings.commonLanguages.map(\.code), ["zh", "en", "vi", "id", "ms", "th"])
    }

    @MainActor
    func testAppSettingsPersistenceAndLanguageSwap() {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.nickname = "Tester"
        settings.snapshot.enableLowQualityLanguages = true
        settings.setPrimaryLanguage(LanguageCatalog.language(for: "vi"))
        settings.setPartnerLanguage(LanguageCatalog.language(for: "zh"))
        settings.swapPrimaryAndPartnerLanguages()
        settings.snapshot.backendPreference = .mlxLocal
        settings.snapshot.beamSize = 5
        settings.snapshot.ttsBackendPreference = .mlxAudio
        settings.snapshot.mlxTTSTemperature = 0.8

        let reloaded = AppSettings(defaults: defaults)

        XCTAssertEqual(reloaded.snapshot.nickname, "Tester")
        XCTAssertEqual(reloaded.snapshot.primaryLanguageCode, "zh")
        XCTAssertEqual(reloaded.snapshot.partnerLanguageCode, "vi")
        XCTAssertEqual(reloaded.snapshot.backendPreference, .mlxLocal)
        XCTAssertEqual(reloaded.snapshot.beamSize, 5)
        XCTAssertEqual(reloaded.snapshot.ttsBackendPreference, .mlxAudio)
        XCTAssertEqual(reloaded.snapshot.mlxTTSTemperature, 0.8)
    }

    @MainActor
    func testAppInterfaceLanguageIsLimitedAndDrivesVisibleText() {
        let suiteName = "VTranslatorTests.InterfaceLanguage.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.interfaceLanguages.map(\.code), ["en", "zh"])

        settings.setAppLanguage(LanguageCatalog.language(for: "zh"))
        XCTAssertEqual(settings.appLocaleIdentifier, "zh-Hans")
        XCTAssertEqual(settings.uiText.settings, "设置")
        XCTAssertEqual(settings.uiText.quickSetup, "快速设置")

        settings.setAppLanguage(LanguageCatalog.language(for: "vi"))
        XCTAssertEqual(settings.snapshot.appLanguageCode, "en")
        XCTAssertEqual(settings.uiText.settings, "Settings")
    }

    func testLegacySettingsDecodeKeepsNewTTSDefaults() throws {
        let legacyJSON = """
        {
          "nickname": "Legacy",
          "avatarPath": "",
          "appLanguageCode": "en",
          "primaryLanguageCode": "en",
          "partnerLanguageCode": "zh",
          "enableLowQualityLanguages": false,
          "showOriginalText": true,
          "backendPreference": "hybrid",
          "micSensitivity": 0.45,
          "speechTimeoutSeconds": 2.0,
          "preSpeechBufferSeconds": 0.5,
          "beamSize": 3,
          "autoSpeakTranslations": true,
          "manualWalkieMode": true
        }
        """

        let decoded = try JSONDecoder().decode(AppSettingsSnapshot.self, from: Data(legacyJSON.utf8))

        XCTAssertEqual(decoded.nickname, "Legacy")
        XCTAssertTrue(decoded.copyIslandEnabled)
        XCTAssertEqual(decoded.speechBackendPreference, .hybrid)
        XCTAssertEqual(decoded.backendPreference, .hybrid)
        XCTAssertEqual(decoded.ttsBackendPreference, .hybrid)
        XCTAssertEqual(decoded.systemTTSRate, AppSettingsSnapshot.defaultValue.systemTTSRate)
        XCTAssertEqual(decoded.mlxTTSTemperature, AppSettingsSnapshot.defaultValue.mlxTTSTemperature)
    }

    func testLegacySettingsDecodeDefaultsBridgeLanguageToEnglish() throws {
        let legacyJSON = """
        {
          "nickname": "Legacy",
          "avatarPath": "",
          "appLanguageCode": "en",
          "primaryLanguageCode": "en",
          "partnerLanguageCode": "zh",
          "enableLowQualityLanguages": false,
          "showOriginalText": true,
          "backendPreference": "hybrid",
          "micSensitivity": 0.45,
          "speechTimeoutSeconds": 2.0,
          "preSpeechBufferSeconds": 0.5,
          "beamSize": 3,
          "autoSpeakTranslations": true,
          "manualWalkieMode": true
        }
        """

        let decoded = try JSONDecoder().decode(AppSettingsSnapshot.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.textTranslationBridgeLanguageCode, "en")
    }

    func testTextTranslationPlannerOmitsDuplicateBridgeLanguage() {
        let source = LanguageCatalog.language(for: "zh", includeLowQuality: false)
        let target = LanguageCatalog.language(for: "vi", includeLowQuality: false)
        let bridge = LanguageCatalog.language(for: "en", includeLowQuality: false)
        let sameAsTarget = LanguageCatalog.language(for: "vi", includeLowQuality: false)

        XCTAssertEqual(
            TextTranslationOutputPlanner.resultLanguages(source: source, primaryTarget: target, bridgeTarget: bridge).map(\.code),
            ["vi", "en"]
        )
        XCTAssertEqual(
            TextTranslationOutputPlanner.resultLanguages(source: sameAsTarget, primaryTarget: target, bridgeTarget: sameAsTarget).map(\.code),
            ["vi"]
        )
    }

    @MainActor
    func testStoredSmartEnginesRemainSmartModelChoices() throws {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var snapshot = AppSettingsSnapshot.defaultValue
        snapshot.speechBackendPreference = .hybrid
        snapshot.backendPreference = .hybrid
        snapshot.ttsBackendPreference = .hybrid
        defaults.set(try JSONEncoder().encode(snapshot), forKey: "VTranslator.AppSettings.v1")

        let settings = AppSettings(defaults: defaults)

        XCTAssertEqual(settings.snapshot.speechBackendPreference, .hybrid)
        XCTAssertEqual(settings.snapshot.backendPreference, .hybrid)
        XCTAssertEqual(settings.snapshot.ttsBackendPreference, .hybrid)
    }

    @MainActor
    func testFaceToFaceSpeedDefaultsResetLocalTTSChoiceToSmartOnce() throws {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var snapshot = AppSettingsSnapshot.defaultValue
        snapshot.ttsBackendPreference = .piper
        snapshot.setTTSLanguagePreference(
            TTSLanguagePreference(
                backend: .piper,
                modelRepo: ModelManager.piperTTSPackRepo,
                voiceID: "zh_CN-huayan-x_low"
            ),
            for: "zh"
        )
        defaults.set(try JSONEncoder().encode(snapshot), forKey: "VTranslator.AppSettings.v1")
        defaults.set(true, forKey: "VTranslator.EngineSelectionV2.v1")
        defaults.set(true, forKey: "VTranslator.RecommendedDefaults.AppleSpeechHyMT2SystemTTS.v1")

        let migrated = AppSettings(defaults: defaults)
        XCTAssertEqual(migrated.snapshot.ttsBackendPreference, .hybrid)
        XCTAssertTrue(migrated.snapshot.ttsLanguagePreferences.isEmpty)

        migrated.snapshot.ttsBackendPreference = .piper
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertEqual(reloaded.snapshot.ttsBackendPreference, .piper)
    }

    func testAppleVoiceSelectorPrefersExactLanguageBeforeQualityFallback() {
        let candidates = [
            AppleVoiceCandidate(name: "CN Enhanced", identifier: "cn-enhanced", language: "zh-CN", quality: .enhanced),
            AppleVoiceCandidate(name: "TW Premium", identifier: "tw-premium", language: "zh-TW", quality: .premium),
            AppleVoiceCandidate(name: "CN Default", identifier: "cn-default", language: "zh-CN", quality: .default)
        ]

        let selected = AppleVoiceSelector.selectedCandidate(languageCode: "zh-CN", candidates: candidates)

        XCTAssertEqual(selected?.identifier, "cn-enhanced")
    }

    func testAppleVoiceSelectorRanksQualityWithinSameLanguageScope() {
        let candidates = [
            AppleVoiceCandidate(name: "Vietnamese Default", identifier: "vi-default", language: "vi-VN", quality: .default),
            AppleVoiceCandidate(name: "Vietnamese Premium", identifier: "vi-premium", language: "vi-VN", quality: .premium),
            AppleVoiceCandidate(name: "Vietnamese Enhanced", identifier: "vi-enhanced", language: "vi-VN", quality: .enhanced)
        ]

        let selected = AppleVoiceSelector.selectedCandidate(languageCode: "vi-VN", candidates: candidates)

        XCTAssertEqual(selected?.identifier, "vi-premium")
    }

    func testAppleVoiceSelectorFallsBackToBaseLanguageByQuality() {
        let candidates = [
            AppleVoiceCandidate(name: "English US Default", identifier: "en-us-default", language: "en-US", quality: .default),
            AppleVoiceCandidate(name: "English GB Premium", identifier: "en-gb-premium", language: "en-GB", quality: .premium),
            AppleVoiceCandidate(name: "French Premium", identifier: "fr-premium", language: "fr-FR", quality: .premium)
        ]

        let selected = AppleVoiceSelector.selectedCandidate(languageCode: "en-AU", candidates: candidates)

        XCTAssertEqual(selected?.identifier, "en-gb-premium")
    }

    func testAppleVoiceSelectorAvoidsNoveltyEnglishVoices() {
        let candidates = [
            AppleVoiceCandidate(name: "Albert", identifier: "novelty", language: "en-US", quality: .default, isNoveltyVoice: true),
            AppleVoiceCandidate(name: "Samantha", identifier: "samantha", language: "en-US", quality: .default)
        ]

        let selected = AppleVoiceSelector.selectedCandidate(languageCode: "en-US", candidates: candidates)

        XCTAssertEqual(selected?.identifier, "samantha")
    }

    func testPiperLanguageBoundaryFallsBackForUnsupportedLanguages() {
        let repo = ModelManager.piperTTSPackRepo
        XCTAssertFalse(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "zh-CN"))
        XCTAssertFalse(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "vi-VN"))
        XCTAssertTrue(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "ms-MY"))
        XCTAssertTrue(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "th-TH"))
    }

    func testMMSTTSCoversAvailableCommonLanguages() {
        let repo = ModelManager.metaMMSTTSRepo

        XCTAssertEqual(EngineCapabilityMatrix.mmsTTSAssetSubdirectory(for: "en-US"), "eng")
        XCTAssertEqual(EngineCapabilityMatrix.mmsTTSAssetSubdirectory(for: "vi-VN"), "vie")
        XCTAssertEqual(EngineCapabilityMatrix.mmsTTSAssetSubdirectory(for: "id-ID"), "ind")
        XCTAssertEqual(EngineCapabilityMatrix.mmsTTSAssetSubdirectory(for: "ms-MY"), "zlm")
        XCTAssertEqual(EngineCapabilityMatrix.mmsTTSAssetSubdirectory(for: "th-TH"), "tha")
        XCTAssertNil(EngineCapabilityMatrix.mmsTTSAssetSubdirectory(for: "zh-CN"))
        XCTAssertFalse(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "en-US"))
        XCTAssertFalse(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "vi-VN"))
        XCTAssertFalse(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "id-ID"))
        XCTAssertFalse(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "ms-MY"))
        XCTAssertFalse(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "th-TH"))
        XCTAssertTrue(TTSService.shouldUseSystemTTS(repo: repo, languageCode: "zh-CN"))
    }

    func testEngineCapabilityMatrixCentralizesLanguageBoundaries() {
        XCTAssertEqual(EngineCapabilityMatrix.qwen3ASRLanguageName(for: "vi-VN"), "Vietnamese")
        XCTAssertEqual(EngineCapabilityMatrix.qwen3ASRLanguageName(for: "id-ID"), "Indonesian")
        XCTAssertEqual(EngineCapabilityMatrix.qwen3ASRLanguageName(for: "ms-MY"), "Malay")
        XCTAssertEqual(EngineCapabilityMatrix.qwen3ASRLanguageName(for: "th-TH"), "Thai")

        XCTAssertTrue(
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "vi", targetCode: "zh")
        )
        XCTAssertTrue(
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "id", targetCode: "zh")
        )
        XCTAssertTrue(
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "ms", targetCode: "zh")
        )
        XCTAssertTrue(
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "th", targetCode: "zh")
        )
        XCTAssertTrue(
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "zh-Hant", targetCode: "en")
        )
        XCTAssertTrue(
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "en", targetCode: "vi")
        )
        XCTAssertTrue(
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "bg", targetCode: "zh")
        )
        XCTAssertFalse(
            EngineCapabilityMatrix.supportsMLXTranslation(modelRepo: ModelManager.hyMT3Repo, sourceCode: "zh", targetCode: "zh")
        )

        XCTAssertEqual(EngineCapabilityMatrix.piperTTSLanguage(for: "vi-VN"), "vi")
        XCTAssertEqual(EngineCapabilityMatrix.piperTTSLanguage(for: "zh-CN"), "zh")
        XCTAssertEqual(EngineCapabilityMatrix.piperTTSLanguage(for: "en-US"), "en")
        XCTAssertEqual(EngineCapabilityMatrix.piperTTSLanguage(for: "id-ID"), "id")
        XCTAssertEqual(EngineCapabilityMatrix.piperTTSLanguage(for: "tr-TR"), "tr")
        XCTAssertEqual(EngineCapabilityMatrix.piperTTSLanguage(for: "uk-UA"), "uk")
        XCTAssertNil(EngineCapabilityMatrix.piperTTSLanguage(for: "ms-MY"))
        XCTAssertNil(EngineCapabilityMatrix.piperTTSLanguage(for: "th-TH"))
    }

    func testLiveASRCapabilityTiersSeparateNativeStreamingFromChunkAdapters() {
        let qwen = EngineCapabilityMatrix.liveASRCapability(
            modelRepo: ModelManager.qwen3ASRGGUFRepo,
            languageCode: "vi-VN"
        )
        XCTAssertEqual(qwen.tier, .chunkAdapter)
        XCTAssertFalse(qwen.acceptsLiveFrames)
        XCTAssertTrue(qwen.emitsPartialText)
        XCTAssertTrue(qwen.emitsFinalSegments)
        XCTAssertTrue(qwen.usesStateCache)

        let unsupported = EngineCapabilityMatrix.liveASRCapability(
            modelRepo: ModelManager.qwen3ASRGGUFRepo,
            languageCode: "uk-UA"
        )
        XCTAssertEqual(unsupported.tier, .unsupported)

        let apple = EngineCapabilityMatrix.appleSpeechLiveASRCapability(isSupported: true)
        XCTAssertEqual(apple.tier, .nativeStreaming)
        XCTAssertTrue(apple.acceptsLiveFrames)
        XCTAssertTrue(apple.emitsPartialText)
        XCTAssertFalse(apple.usesStateCache)
    }

    func testLiveTTSCapabilityTiersSeparateStreamingFromClauseAdapters() {
        let piper = EngineCapabilityMatrix.liveTTSCapability(
            modelRepo: ModelManager.piperTTSPackRepo,
            languageCode: "vi-VN"
        )
        XCTAssertEqual(piper.tier, .nativeStreaming)
        XCTAssertTrue(piper.emitsAudioBeforeCompletion)
        XCTAssertTrue(piper.reportsFirstAudioChunk)
        XCTAssertFalse(piper.requiresFullUtterance)
        XCTAssertEqual(piper.preferredTextUnit, .clause)

        let mms = EngineCapabilityMatrix.liveTTSCapability(
            modelRepo: ModelManager.metaMMSTTSRepo,
            languageCode: "vi-VN"
        )
        XCTAssertEqual(mms.tier, .clauseAdapter)
        XCTAssertFalse(mms.emitsAudioBeforeCompletion)
        XCTAssertFalse(mms.reportsFirstAudioChunk)
        XCTAssertTrue(mms.requiresFullUtterance)

        let unsupportedPiper = EngineCapabilityMatrix.liveTTSCapability(
            modelRepo: ModelManager.piperTTSPackRepo,
            languageCode: "ms-MY"
        )
        XCTAssertEqual(unsupportedPiper.tier, .unsupported)

        let appleBuffer = EngineCapabilityMatrix.appleSystemTTSLiveCapability()
        XCTAssertEqual(appleBuffer.tier, .nativeStreaming)
        XCTAssertTrue(appleBuffer.emitsAudioBeforeCompletion)
        XCTAssertTrue(appleBuffer.reportsFirstAudioChunk)
        XCTAssertFalse(appleBuffer.requiresFullUtterance)
    }

    func testLiveASRRouterPrefersReadyNativeStreamingModel() {
        let decision = LiveEngineCapabilityRouter.selectASR(
            languageCode: "vi-VN",
            preference: nil,
            selectedModel: ModelManager.qwen3ASRGGUFModel,
            candidates: [
                .init(model: ModelManager.qwen3ASRGGUFModel, isReady: true)
            ]
        )

        XCTAssertEqual(decision.model?.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(decision.capability.tier, .chunkAdapter)
        XCTAssertEqual(decision.reason, .selectedModel)
    }

    func testLiveASRRouterHonorsExplicitSupportedPreference() {
        let decision = LiveEngineCapabilityRouter.selectASR(
            languageCode: "zh-CN",
            preference: ASRLanguagePreference(
                backend: .mlxAudio,
                modelRepo: ModelManager.qwen3ASRGGUFRepo
            ),
            selectedModel: ModelManager.qwen3ASRGGUFModel,
            candidates: [
                .init(model: ModelManager.qwen3ASRGGUFModel, isReady: true)
            ]
        )

        XCTAssertEqual(decision.model?.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(decision.capability.tier, .chunkAdapter)
        XCTAssertEqual(decision.reason, .explicitPreference)
    }

    func testLiveASRRouterUsesAppleLiveFallbackWhenLocalModelsAreMissing() {
        let decision = LiveEngineCapabilityRouter.selectASR(
            languageCode: "en-US",
            preference: nil,
            selectedModel: ModelManager.qwen3ASRGGUFModel,
            candidates: [
                .init(model: ModelManager.qwen3ASRGGUFModel, isReady: false)
            ],
            appleSpeechOfflineSupported: true
        )

        XCTAssertNil(decision.model)
        XCTAssertEqual(decision.capability.tier, .nativeStreaming)
        XCTAssertEqual(decision.reason, .systemFallback)
        XCTAssertTrue(decision.capability.emitsPartialText)
    }

    func testLiveTTSRouterPrefersReadyNativeStreamingVoice() {
        let decision = LiveEngineCapabilityRouter.selectTTS(
            languageCode: "vi-VN",
            preference: nil,
            selectedModel: ModelManager.metaMMSTTSModel,
            candidates: [
                .init(model: ModelManager.metaMMSTTSModel, isReady: true),
                .init(model: ModelManager.piperTTSModel, isReady: true)
            ]
        )

        XCTAssertEqual(decision.model?.repo, ModelManager.piperTTSPackRepo)
        XCTAssertEqual(decision.capability.tier, .nativeStreaming)
        XCTAssertEqual(decision.reason, .nativeStreamingPreferred)
    }

    func testLiveTTSRouterUsesAppleBufferFallbackWhenNoLocalVoiceMatches() {
        let decision = LiveEngineCapabilityRouter.selectTTS(
            languageCode: "ms-MY",
            preference: nil,
            selectedModel: ModelManager.piperTTSModel,
            candidates: [
                .init(model: ModelManager.piperTTSModel, isReady: false)
            ]
        )

        XCTAssertNil(decision.model)
        XCTAssertEqual(decision.capability.tier, .nativeStreaming)
        XCTAssertEqual(decision.reason, .systemFallback)
        XCTAssertTrue(decision.capability.reportsFirstAudioChunk)
    }

    func testLiveTTSRouterHonorsExplicitClauseAdapterPreference() {
        let decision = LiveEngineCapabilityRouter.selectTTS(
            languageCode: "vi-VN",
            preference: TTSLanguagePreference(
                backend: .metaMMS,
                modelRepo: ModelManager.metaMMSTTSRepo
            ),
            selectedModel: ModelManager.piperTTSModel,
            candidates: [
                .init(model: ModelManager.piperTTSModel, isReady: true),
                .init(model: ModelManager.metaMMSTTSModel, isReady: true)
            ]
        )

        XCTAssertEqual(decision.model?.repo, ModelManager.metaMMSTTSRepo)
        XCTAssertEqual(decision.capability.tier, .clauseAdapter)
        XCTAssertEqual(decision.reason, .explicitPreference)
    }

    @MainActor
    func testStreamingASRRouterUsesNativeExecutorWhenAvailable() async throws {
        let source = LanguageCatalog.language(for: "vi", includeLowQuality: true)
        let decision = LiveEngineCapabilityRouter.ASRDecision(
            model: ModelManager.qwen3ASRGGUFModel,
            capability: EngineCapabilityMatrix.LiveASRCapability(
                tier: .nativeStreaming,
                acceptsLiveFrames: true,
                emitsPartialText: true,
                emitsFinalSegments: true,
                usesStateCache: true,
                recommendedFrameMs: 160,
                maxWindowMs: 2_400,
                supportsCancellation: true,
                memoryClass: "medium"
            ),
            reason: .nativeStreamingPreferred
        )
        var nativeCount = 0
        var chunkCount = 0
        let router = StreamingASRRouter(
            nativeStreamingExecutor: { _, source, _ in
                nativeCount += 1
                return AsyncThrowingStream { continuation in
                    continuation.yield(
                        .partial(
                            SpeechRecognitionResult(
                                text: "xin",
                                languageCode: source.code,
                                provider: .mlxSpeech,
                                confidence: 0.6
                            )
                        )
                    )
                    continuation.yield(
                        .final(
                            SpeechRecognitionResult(
                                text: "xin chào",
                                languageCode: source.code,
                                provider: .mlxSpeech,
                                confidence: 0.9
                            )
                        )
                    )
                    continuation.finish()
                }
            },
            chunkAdapterExecutor: { _, _, _ in
                chunkCount += 1
                return AsyncThrowingStream { continuation in
                    continuation.finish()
                }
            }
        )

        var events: [LiveASRStreamEvent] = []
        for try await event in router.stream(audio: [0.1, 0.2], source: source, decision: decision) {
            events.append(event)
        }

        XCTAssertEqual(nativeCount, 1)
        XCTAssertEqual(chunkCount, 0)
        XCTAssertEqual(events.count, 2)
        XCTAssertFalse(events[0].isFinal)
        XCTAssertTrue(events[1].isFinal)
    }

    @MainActor
    func testStreamingASRRouterFallsBackWhenNativeExecutorIsMissing() async throws {
        let source = LanguageCatalog.language(for: "vi", includeLowQuality: true)
        let decision = LiveEngineCapabilityRouter.ASRDecision(
            model: ModelManager.qwen3ASRGGUFModel,
            capability: EngineCapabilityMatrix.liveASRCapability(
                modelRepo: ModelManager.qwen3ASRGGUFRepo,
                languageCode: source.code
            ),
            reason: .selectedModel
        )
        var chunkCount = 0
        let router = StreamingASRRouter(
            chunkAdapterExecutor: { _, source, _ in
                chunkCount += 1
                return AsyncThrowingStream { continuation in
                    continuation.yield(
                        .final(
                            SpeechRecognitionResult(
                                text: "xin chào",
                                languageCode: source.code,
                                provider: .mlxSpeech,
                                confidence: 0.9
                            )
                        )
                    )
                    continuation.finish()
                }
            }
        )

        var events: [LiveASRStreamEvent] = []
        for try await event in router.stream(audio: [0.1, 0.2], source: source, decision: decision) {
            events.append(event)
        }

        XCTAssertEqual(chunkCount, 1)
        XCTAssertEqual(events.count, 1)
        XCTAssertTrue(events[0].isFinal)
    }

    @MainActor
    func testStreamingTTSRouterSelectsExecutorByCapabilityTier() {
        let language = LanguageCatalog.language(for: "vi", includeLowQuality: true)
        var modes: [String] = []
        let router = StreamingTTSRouter(
            nativeStreamingExecutor: { _, _, _, _ in modes.append("native") },
            clauseAdapterExecutor: { _, _, _, _ in modes.append("clause") },
            utteranceOnlyExecutor: { _, _, _, _ in modes.append("utterance") }
        )

        router.speak(
            text: "xin chào",
            language: language,
            outputDestination: .headphonesPreferred,
            decision: LiveEngineCapabilityRouter.TTSDecision(
                model: ModelManager.piperTTSModel,
                capability: EngineCapabilityMatrix.liveTTSCapability(
                    modelRepo: ModelManager.piperTTSPackRepo,
                    languageCode: language.ttsCode
                ),
                reason: .nativeStreamingPreferred
            )
        )
        router.speak(
            text: "xin chào",
            language: language,
            outputDestination: .headphonesPreferred,
            decision: LiveEngineCapabilityRouter.TTSDecision(
                model: ModelManager.metaMMSTTSModel,
                capability: EngineCapabilityMatrix.liveTTSCapability(
                    modelRepo: ModelManager.metaMMSTTSRepo,
                    languageCode: language.ttsCode
                ),
                reason: .explicitPreference
            )
        )

        XCTAssertEqual(modes, ["native", "clause"])
    }

    func testEndToEndDiagnosticSkipsLocalTTSWhenAppleOrFallbackIsSelected() {
        let piperRepo = ModelManager.piperTTSPackRepo

        XCTAssertFalse(ModelEndToEndTester.requiresLocalTTS(backend: .system, modelRepo: piperRepo, languageCode: "zh-CN"))
        XCTAssertTrue(ModelEndToEndTester.requiresLocalTTS(backend: .piper, modelRepo: piperRepo, languageCode: "vi-VN"))
        XCTAssertTrue(ModelEndToEndTester.requiresLocalTTS(backend: .piper, modelRepo: piperRepo, languageCode: "id-ID"))
        XCTAssertFalse(ModelEndToEndTester.requiresLocalTTS(backend: .piper, modelRepo: piperRepo, languageCode: "ms-MY"))
        XCTAssertFalse(ModelEndToEndTester.requiresLocalTTS(backend: .piper, modelRepo: piperRepo, languageCode: "th-TH"))
        XCTAssertFalse(ModelEndToEndTester.requiresLocalTTS(backend: .mlxAudio, modelRepo: piperRepo, languageCode: "zh-CN"))
    }

    func testPiperNativeVoicePackUsesOnnxConfigs() throws {
        XCTAssertEqual(PiperVoiceCatalog.english.configPath, "vits-piper-en_US-lessac-medium-int8/en_US-lessac-medium.onnx.json")
        XCTAssertEqual(PiperVoiceCatalog.vietnamese.configPath, "vits-piper-vi_VN-vais1000-medium-int8/vi_VN-vais1000-medium.onnx.json")
        XCTAssertEqual(PiperVoiceCatalog.chinese.configPath, "vits-piper-zh_CN-xiao_ya-medium-int8/zh_CN-xiao_ya-medium.onnx.json")
        XCTAssertNil(PiperVoiceCatalog.chinese.espeakDataPath)
        XCTAssertEqual(PiperVoiceCatalog.chinese.phonemeMode, .pinyin)
        XCTAssertGreaterThan(PiperVoiceCatalog.voices.count, 40)
        XCTAssertEqual(PiperVoiceCatalog.voice(for: "tr-TR")?.sourceRepo, PiperVoiceCatalog.officialRepo)
        XCTAssertEqual(PiperVoiceCatalog.voice(for: "id-ID")?.id, "id_ID-news_tts-medium")
        XCTAssertNil(PiperVoiceCatalog.voice(for: "ms-MY"))
        XCTAssertNil(PiperVoiceCatalog.voice(for: "th-TH"))
        XCTAssertEqual(PiperVoiceCatalog.voice(for: "en-US")?.sourceRepo, PiperVoiceCatalog.vtranslatorRepo)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorPiperNativePack-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for voice in PiperVoiceCatalog.voices {
            try writeMinimalPiperVoiceCache(voice, root: root)
        }

        XCTAssertTrue(PiperVoiceCatalog.isPackReady(root: root))
        XCTAssertTrue(PiperVoiceCatalog.hasReadyVoice(root: root))
    }

    func testPiperNonEnglishVoicesRemainSynthesizableWhenReady() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorPiperNonEnglishReady-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let voices = [
            PiperVoiceCatalog.vietnamese,
            try XCTUnwrap(PiperVoiceCatalog.voice(for: "id-ID"))
        ]
        for voice in voices {
            try writeMinimalPiperVoiceCache(voice, root: root)

            XCTAssertTrue(voice.isReady(root: root))
            XCTAssertTrue(voice.supportsNativeSynthesis)
            XCTAssertTrue(PiperVoiceCatalog.downloadedVoices(root: root).contains(voice))
            XCTAssertTrue(PiperVoiceCatalog.defaultVisibleVoices(root: root).contains(voice))
            XCTAssertEqual(PiperVoiceCatalog.readyVoice(for: voice.languageCode, root: root)?.id, voice.id)
            XCTAssertEqual(PiperVoiceCatalog.readyVoice(id: voice.id, languageCode: voice.languageCode, root: root)?.id, voice.id)
        }
        XCTAssertEqual(PiperVoiceCatalog.readyVoice(for: "vi-VN", root: root)?.id, PiperVoiceCatalog.vietnamese.id)
        XCTAssertTrue(EngineCapabilityMatrix.supportsMMSTTS(languageCode: "vi-VN"))
        XCTAssertTrue(EngineCapabilityMatrix.supportsMMSTTS(languageCode: "id-ID"))
    }

    func testPiperReadyVoiceFallsBackToDownloadedCompanionVoice() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorPiperCompanionVoice-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeMinimalPiperVoiceCache(PiperVoiceCatalog.englishMale, root: root)

        XCTAssertNil(
            PiperVoiceCatalog.readyVoice(
                id: PiperVoiceCatalog.english.id,
                languageCode: "en-US",
                root: root
            )
        )
        XCTAssertEqual(
            PiperVoiceCatalog.readyVoice(for: "en-US", root: root)?.id,
            PiperVoiceCatalog.englishMale.id
        )
        XCTAssertEqual(
            PiperVoiceCatalog.readyVoice(
                preferredID: PiperVoiceCatalog.english.id,
                languageCode: "en-US",
                root: root
            )?.id,
            PiperVoiceCatalog.englishMale.id
        )
    }

    func testPiperReadyVoiceSelectsHighestQualityAndValidatesSupplementaryPack() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorPiperQuality-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try writeMinimalPiperVoiceCache(PiperVoiceCatalog.vietnamese, root: root)
        try writeMinimalPiperVoiceCache(PiperVoiceCatalog.vaisRetrained, root: root)
        XCTAssertEqual(PiperVoiceCatalog.readyVoice(for: "vi-VN", root: root)?.id, PiperVoiceCatalog.vaisRetrained.id)

        try writeMinimalPiperVoiceCache(PiperVoiceCatalog.chinese, root: root)
        try writeMinimalPiperVoiceCache(PiperVoiceCatalog.chaowenRetrained, root: root)
        XCTAssertEqual(PiperVoiceCatalog.readyVoice(for: "zh-CN", root: root)?.id, PiperVoiceCatalog.chaowenRetrained.id)

        let ukTetiana = try XCTUnwrap(PiperVoiceCatalog.voice(id: "uk_UA-tetiana-high"))
        let ukMykyta = try XCTUnwrap(PiperVoiceCatalog.voice(id: "uk_UA-mykyta-high"))
        try writeMinimalPiperVoiceCache(ukTetiana, root: root)
        try writeMinimalPiperVoiceCache(ukMykyta, root: root)
        XCTAssertEqual(PiperVoiceCatalog.readyVoice(for: "uk-UA", root: root)?.id, ukMykyta.id)

        let ruIrina = try XCTUnwrap(PiperVoiceCatalog.voice(id: "ru_RU-irina-medium"))
        let ruDenis = try XCTUnwrap(PiperVoiceCatalog.voice(id: "ru_RU-denis-medium"))
        try writeMinimalPiperVoiceCache(ruIrina, root: root)
        try writeMinimalPiperVoiceCache(ruDenis, root: root)
        XCTAssertEqual(PiperVoiceCatalog.readyVoice(for: "ru-RU", root: root)?.id, ruDenis.id)

        XCTAssertFalse(PiperVoiceCatalog.hasAllSupplementaryVoices(root: root))
        for voice in PiperVoiceCatalog.supplementaryDefaultVoices {
            try writeMinimalPiperVoiceCache(voice, root: root)
        }
        XCTAssertTrue(PiperVoiceCatalog.hasAllSupplementaryVoices(root: root))
    }

    func testPiperDefaultVisibleVoicesIncludeDownloadedAdditionalVoices() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorPiperDownloadedVisible-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let indonesian = try XCTUnwrap(PiperVoiceCatalog.voice(for: "id-ID"))
        XCTAssertFalse(PiperVoiceCatalog.commonVoices.contains(indonesian))

        try writeMinimalPiperVoiceCache(indonesian, root: root)

        let visible = PiperVoiceCatalog.defaultVisibleVoices(root: root)
        let collapsed = PiperVoiceCatalog.collapsedVoices(root: root)

        XCTAssertEqual(visible.first?.id, indonesian.id)
        XCTAssertTrue(visible.contains(indonesian))
        XCTAssertTrue(visible.contains(PiperVoiceCatalog.english))
        XCTAssertFalse(collapsed.contains(indonesian))
    }

    func testPiperVoiceReadyRejectsPlaceholderFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorPiperInvalidPack-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let voice = PiperVoiceCatalog.english
        try FileManager.default.createDirectory(at: root.appendingPathComponent(voice.folderPath), withIntermediateDirectories: true)
        try Data("VT".utf8).write(to: voice.modelURL(root: root))
        try Data("VT".utf8).write(to: voice.configURL(root: root))
        if let espeakDataURL = voice.espeakDataURL(root: root) {
            try FileManager.default.createDirectory(at: espeakDataURL, withIntermediateDirectories: true)
        }

        XCTAssertFalse(voice.isReady(root: root))
        XCTAssertFalse(PiperVoiceCatalog.hasReadyVoice(root: root))
    }

    func testPiperVoiceReadyRejectsIncompleteEspeakData() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorPiperIncompleteEspeak-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let voice = PiperVoiceCatalog.english
        try FileManager.default.createDirectory(at: voice.modelURL(root: root).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x08, count: 1_024).write(to: voice.modelURL(root: root))
        let config = """
        {
          "audio": { "sample_rate": \(voice.sampleRate) },
          "phoneme_type": "\(voice.phonemeMode.rawValue)",
          "phoneme_id_map": { "_": [0], "a": [1] }
        }
        """
        try config.write(to: voice.configURL(root: root), atomically: true, encoding: .utf8)
        if let espeakDataURL = voice.espeakDataURL(root: root) {
            try FileManager.default.createDirectory(at: espeakDataURL.appendingPathComponent("lang", isDirectory: true), withIntermediateDirectories: true)
            try Data([1]).write(to: espeakDataURL.appendingPathComponent("phontab"))
            try Data([1]).write(to: espeakDataURL.appendingPathComponent("phondata"))
            try Data([1]).write(to: espeakDataURL.appendingPathComponent("phonindex"))
        }

        XCTAssertFalse(voice.isReady(root: root))
    }

    func testPiperEspeakAliasIsStableForRepeatedGeneration() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorPiperStableEspeak-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let voice = PiperVoiceCatalog.english
        try writeMinimalPiperVoiceCache(voice, root: root)
        let source = try XCTUnwrap(voice.espeakDataURL(root: root))

        let first = try PiperTTSService.espeakDataAliasForTesting(source: source, voiceID: voice.id)
        let second = try PiperTTSService.espeakDataAliasForTesting(source: source, voiceID: voice.id)

        XCTAssertEqual(first, second)
        XCTAssertTrue(PiperVoiceDefinition.hasUsableEspeakData(at: first))
    }

    func testPiperChineseInputNormalizesToToneNumberPinyin() {
        let normalized = PiperNativeRuntime.normalizeInput("你好，这是中文语音测试。", phonemeMode: "pinyin")
        XCTAssertTrue(normalized.contains("ni3"), normalized)
        XCTAssertTrue(normalized.contains("hao3"), normalized)
        XCTAssertTrue(normalized.contains("zhong1"), normalized)
    }

    func testPiperChineseInputSpellsEmbeddedEnglishAsPinyin() {
        let normalized = PiperNativeRuntime.normalizeInput("你好 VTranslator 2.0。", phonemeMode: "pinyin")
        XCTAssertTrue(normalized.contains("ni3"), normalized)
        XCTAssertTrue(normalized.contains("wei1"), normalized)
        XCTAssertTrue(normalized.contains("ti4"), normalized)
        XCTAssertTrue(normalized.contains("er4"), normalized)
        XCTAssertTrue(normalized.contains("ling2"), normalized)
        XCTAssertFalse(normalized.lowercased().contains("vtranslator"), normalized)
    }

    func testMixedTTSSegmenterSplitsChineseAndEnglish() {
        let segments = MixedTTSTextSegmenter.segments(
            for: "你好 VTranslator 2.0，这是 iPhone 16 Pro 测试。",
            baseLanguageCode: "zh-CN"
        )

        XCTAssertEqual(
            segments,
            [
                .init(text: "你好", languageCode: "zh-CN"),
                .init(text: "VTranslator 2.0", languageCode: "en-US"),
                .init(text: "，这是", languageCode: "zh-CN"),
                .init(text: "iPhone 16 Pro", languageCode: "en-US"),
                .init(text: "测试。", languageCode: "zh-CN")
            ]
        )
    }

    func testMixedTTSSegmenterKeepsVietnameseSingleSegment() {
        let text = "Xin chào, đây là VTranslator 2.0."
        let segments = MixedTTSTextSegmenter.segments(for: text, baseLanguageCode: "vi-VN")
        XCTAssertEqual(segments, [.init(text: text, languageCode: "vi-VN")])
    }

    func testStepBenchmarkCatalogCoversASRLMAndTTSIndependently() {
        let targetLanguage = LanguageCatalog.language(for: "zh")
        let candidates = ModelEndToEndTester.stepCandidates(targetLanguage: targetLanguage)
        let sourceLanguage = LanguageCatalog.language(for: "en")
        let expectedAppleASRCount = ModelEndToEndTester.supportsOfflineAppleSpeech(language: sourceLanguage) ? 1 : 0
        let expectedASRCount = expectedAppleASRCount + ModelManager.whisperModels.filter {
            EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: sourceLanguage.code, modelRepo: $0.repo)
        }.count
        let expectedTTSCount = 1
            + PiperVoiceCatalog.voices(for: targetLanguage.ttsCode).count
            + (EngineCapabilityMatrix.supportsMMSTTS(languageCode: targetLanguage.ttsCode) ? 1 : 0)

        XCTAssertEqual(candidates.filter { $0.kind == .asr }.count, expectedASRCount)
        XCTAssertEqual(candidates.filter { $0.kind == .lm }.count, ModelManager.translationModels.count + 1)
        XCTAssertEqual(candidates.filter { $0.kind == .tts }.count, expectedTTSCount)
        XCTAssertEqual(
            candidates.contains { $0.kind == .asr && $0.asr?.backend == .appleSpeech },
            expectedAppleASRCount == 1
        )
        XCTAssertTrue(candidates.contains { $0.kind == .lm && $0.translation?.route == .appleTranslation })
        XCTAssertTrue(candidates.contains { $0.kind == .tts && $0.voice?.backend == .system })
        XCTAssertTrue(candidates.contains { $0.kind == .tts && $0.voice?.piperVoice?.id == "zh_CN-xiao_ya-medium-int8" })
        XCTAssertTrue(candidates.contains { $0.kind == .tts && $0.voice?.piperVoice?.id == "zh_CN-chaowen-medium-int8" })
        XCTAssertFalse(candidates.contains { $0.kind == .tts && $0.voice?.model?.repo == ModelManager.metaMMSTTSRepo })
    }

    func testStepBenchmarkOmitsUnsupportedLocalModelsForTargetLanguage() {
        let candidates = ModelEndToEndTester.stepCandidates(targetLanguage: LanguageCatalog.language(for: "vi"))

        XCTAssertTrue(candidates.contains { $0.kind == .asr && $0.asr?.model?.repo == ModelManager.qwen3ASRGGUFRepo })
        XCTAssertTrue(candidates.contains { $0.kind == .lm && $0.translation?.model?.repo == ModelManager.hyMT3Repo })
        XCTAssertTrue(candidates.contains { $0.kind == .tts && $0.voice?.model?.repo == ModelManager.piperTTSPackRepo })
        XCTAssertTrue(candidates.contains { $0.kind == .tts && $0.voice?.model?.repo == ModelManager.metaMMSTTSRepo })
        XCTAssertFalse(candidates.contains { $0.kind == .tts && $0.voice?.model?.repo == "mlboydaisuke/Audio8-TTS-Preview-0.6b-CoreAI" })
        XCTAssertFalse(candidates.contains { $0.kind == .tts && $0.voice?.model?.repo == "mlx-community/MOSS-TTS-Nano-100M" })
    }

    func testStageBenchmarkSamplesCoverMultipleLanguages() {
        let asrSamples = ModelEndToEndTester.asrBenchmarkSamples()
        let sampleLanguageCodes = asrSamples.map(\.sourceLanguage.code)

        XCTAssertEqual(asrSamples.count, Set(sampleLanguageCodes).count)
        XCTAssertTrue(asrSamples.allSatisfy { $0.remoteASRAudioURL != nil })
        XCTAssertTrue(asrSamples.allSatisfy { $0.piperDemoVoice == nil })
        XCTAssertTrue(asrSamples.allSatisfy(\.scoresAgainstReference))
        XCTAssertTrue(asrSamples.allSatisfy { !$0.referenceText.isEmpty })
        XCTAssertEqual(Set(sampleLanguageCodes), ["ar", "en", "es", "id", "ja", "ko", "ms", "th", "uk", "vi", "zh"])
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "zh" }?.remoteASRAudioURL?.absoluteString,
            "https://zhu-han.github.io/omnivoice/audios/seedtts/prompt/seedtts_ref_zh_2.wav"
        )
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "zh" }?.referenceText,
            "事情怎么这么多啊！明天又要开会了，做不完啊！说了你又不听，听又不懂，懂又不做，做又做错，错又不认，认又不改，改又不服，不服又不说，你说叫我怎么办？"
        )
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "en" }?.remoteASRAudioURL?.absoluteString,
            "https://zhu-han.github.io/omnivoice/audios/seedtts/prompt/seedtts_ref_en_3.wav"
        )
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "id" }?.remoteASRAudioURL?.absoluteString,
            "https://zhu-han.github.io/omnivoice/audios/fleurs/prompt/id_fleurs_id_id_10030207972417551421.wav"
        )
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "id" }?.referenceText,
            "Semua nomina, di samping kata Sie untuk Anda, selalu dimulai dengan huruf kapital, bahkan di tengah kalimat."
        )
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "ms" }?.remoteASRAudioURL?.absoluteString,
            "https://zhu-han.github.io/omnivoice/audios/fleurs/prompt/ms_fleurs_ms_my_11905645566001229462.wav"
        )
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "ms" }?.referenceText,
            "Atom tertentu mempunyai nukleus yang tidak stabil yang bermaksud ia boleh terpisah dengan sedikit atau tanpa sentuhan."
        )
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "th" }?.remoteASRAudioURL?.absoluteString,
            "https://zhu-han.github.io/omnivoice/audios/fleurs/prompt/th_fleurs_th_th_12454841202875400668.wav"
        )
        XCTAssertEqual(
            asrSamples.first { $0.sourceLanguage.code == "th" }?.referenceText,
            "เขาไม่ได้กำหนดตัวเลขสำหรับการตัดงบประมาณ โดยกล่าวว่าการกำหนดจะขึ้นอยู่กับผลผลิตทางเศรษฐกิจของจีน"
        )
        let translationSamples = ModelEndToEndTester.translationBenchmarkSamples()
        XCTAssertEqual(translationSamples.count, (sampleLanguageCodes.count - 1) * 2)
        XCTAssertTrue(translationSamples.allSatisfy { $0.targetLanguage != nil })
        XCTAssertTrue(translationSamples.allSatisfy { !$0.referenceText.isEmpty })
        XCTAssertEqual(
            translationSamples.first {
                $0.sourceLanguage.code == "en" && $0.targetLanguage?.code == "zh"
            }?.inputText,
            asrSamples.first { $0.sourceLanguage.code == "en" }?.referenceText
        )
        XCTAssertEqual(
            translationSamples.first {
                $0.sourceLanguage.code == "zh" && $0.targetLanguage?.code == "en"
            }?.inputText,
            asrSamples.first { $0.sourceLanguage.code == "zh" }?.referenceText
        )
        XCTAssertNotNil(
            translationSamples.first {
                $0.sourceLanguage.code == "zh" && $0.targetLanguage?.code == "th"
            }
        )

        let ttsSamples = ModelEndToEndTester.ttsBenchmarkSamples()
        XCTAssertEqual(Set(ttsSamples.map(\.sourceLanguage.code)), Set(sampleLanguageCodes))
        XCTAssertEqual(ttsSamples.first { $0.sourceLanguage.code == "zh" }?.inputText, asrSamples.first { $0.sourceLanguage.code == "zh" }?.referenceText)
        XCTAssertEqual(ttsSamples.first { $0.sourceLanguage.code == "en" }?.inputText, asrSamples.first { $0.sourceLanguage.code == "en" }?.referenceText)
    }

    @MainActor
    func testStageBenchmarksOnlyUseCommonLanguages() {
        let suiteName = "VTranslatorTests.StageCommonLanguages.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.commonLanguageCodes = ["en", "zh"]
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests.Models.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let tester = ModelEndToEndTester(
            modelManager: ModelManager(defaults: defaults, modelRootDirectory: modelRoot),
            settings: settings
        )

        let sampleCodes = tester.stageBenchmarkSamplesByKind(for: [.lm, .tts])
            .flatMap(\.1)
            .map(\.sourceLanguage.code)

        XCTAssertEqual(Set(sampleCodes), ["en", "zh"])
    }

    func testStageBenchmarkCandidatesUseSampleLanguages() {
        let vietnamese = LanguageCatalog.language(for: "vi")
        let vietnameseASR = ModelEndToEndTester.stepCandidates(
            sourceLanguage: vietnamese,
            targetLanguage: vietnamese
        )
        .filter { $0.kind == .asr }

        XCTAssertTrue(vietnameseASR.contains { $0.asr?.model?.repo == ModelManager.qwen3ASRGGUFRepo })
        XCTAssertEqual(
            vietnameseASR.contains { $0.asr?.backend == .appleSpeech },
            ModelEndToEndTester.supportsOfflineAppleSpeech(language: vietnamese)
        )
        XCTAssertFalse(vietnameseASR.contains { $0.asr?.model?.repo == "vanch007/SenseVoiceSmall-4bit" })

        let chinese = LanguageCatalog.language(for: "zh")
        let chineseASR = ModelEndToEndTester.stepCandidates(
            sourceLanguage: chinese,
            targetLanguage: chinese
        )
        .filter { $0.kind == .asr }

        XCTAssertFalse(chineseASR.contains { $0.asr?.model?.repo == "vanch007/SenseVoiceSmall-4bit" })
        XCTAssertEqual(
            chineseASR.contains { $0.asr?.backend == .appleSpeech },
            ModelEndToEndTester.supportsOfflineAppleSpeech(language: chinese)
        )
        XCTAssertTrue(chineseASR.contains { $0.asr?.model?.repo == ModelManager.qwen3ASRGGUFRepo })

        let english = LanguageCatalog.language(for: "en")
        let englishASR = ModelEndToEndTester.stepCandidates(
            sourceLanguage: english,
            targetLanguage: english
        )
        .filter { $0.kind == .asr }

        XCTAssertFalse(englishASR.contains { $0.asr?.model?.repo == "vanch007/SenseVoiceSmall-4bit" })
        XCTAssertTrue(englishASR.contains { $0.asr?.model?.repo == ModelManager.qwen3ASRGGUFRepo })
        XCTAssertEqual(
            englishASR.contains { $0.asr?.backend == .appleSpeech },
            ModelEndToEndTester.supportsOfflineAppleSpeech(language: english)
        )
    }

    @MainActor
    func testASRStageBenchmarksSkipLanguagesWithoutDownloadedASRModels() throws {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests.Models.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let manager = ModelManager(defaults: defaults, modelRootDirectory: modelRoot)
        try? FileManager.default.removeItem(at: manager.modelRootDirectory)
        let tester = ModelEndToEndTester(modelManager: manager, settings: AppSettings(defaults: defaults))

        let samples = ModelEndToEndTester.asrBenchmarkSamples()
        let vietnameseSample = try XCTUnwrap(samples.first { $0.sourceLanguage.code == "vi" })
        let englishSample = try XCTUnwrap(samples.first { $0.sourceLanguage.code == "en" })

        XCTAssertTrue(tester.stageBenchmarkSamplesByKind(for: [.asr]).first?.1.isEmpty ?? false)
        XCTAssertTrue(tester.stageBenchmarkCandidates(kind: .asr, sample: vietnameseSample).isEmpty)

        try writeMinimalQwen3ASRCache(for: manager)

        let vietnameseCandidates = tester.stageBenchmarkCandidates(kind: .asr, sample: vietnameseSample)
        XCTAssertTrue(vietnameseCandidates.contains { $0.asr?.model?.repo == ModelManager.qwen3ASRGGUFRepo })
        XCTAssertEqual(
            vietnameseCandidates.contains { $0.asr?.backend == .appleSpeech },
            ModelEndToEndTester.supportsOfflineAppleSpeech(language: vietnameseSample.sourceLanguage)
        )
        XCTAssertTrue(
            tester.stageBenchmarkCandidates(kind: .asr, sample: englishSample)
                .contains { $0.asr?.model?.repo == ModelManager.qwen3ASRGGUFRepo }
        )
        XCTAssertEqual(
            Set(tester.stageBenchmarkSamplesByKind(for: [.asr]).first?.1.map(\.sourceLanguage.code) ?? []),
            ["zh", "en", "id", "ms", "vi", "th"]
        )
    }

    func testKeywordQualityScoreIsDiacriticInsensitive() {
        let score = ModelEndToEndTester.keywordQualityScore(
            "Toi muon thue phong nay trong mot thang.",
            keywords: ["muốn", "thuê", "phòng", "tháng"]
        )

        XCTAssertEqual(score ?? 0, 1.0, accuracy: 0.001)
    }

    func testTranslationBenchmarkSamplesUseKeywordQualityAnchors() {
        let english = LanguageCatalog.language(for: "en")
        let chinese = LanguageCatalog.language(for: "zh")
        let samples = ModelEndToEndTester.translationBenchmarkSamples(commonLanguages: [english, chinese])
        let enToZh = samples.first { $0.sourceLanguage.code == "en" && $0.targetLanguage?.code == "zh" }
        let zhToEn = samples.first { $0.sourceLanguage.code == "zh" && $0.targetLanguage?.code == "en" }

        XCTAssertEqual(enToZh?.qualityKeywords, ["麻烦", "举报", "格兰特", "人类领地", "驱逐"])
        XCTAssertTrue(zhToEn?.qualityKeywords.contains("meeting") ?? false)
    }

    func testTranslationQualityScoreUsesKeywordsBeforeStrictReferenceMatch() {
        let english = LanguageCatalog.language(for: "en")
        let chinese = LanguageCatalog.language(for: "zh")
        let sample = ModelEndToEndTester.translationBenchmarkSamples(commonLanguages: [english, chinese])
            .first { $0.sourceLanguage.code == "en" && $0.targetLanguage?.code == "zh" }!
        let acceptableParaphrase = "这段话说他惹了麻烦，别人会举报，格兰特也在找他，人类领地会导致驱逐。"

        let keywordScore = ModelEndToEndTester.translationQualityScore(
            acceptableParaphrase,
            reference: sample.referenceText,
            keywords: sample.qualityKeywords
        )

        XCTAssertEqual(keywordScore ?? 0, 1.0, accuracy: 0.001)
        XCTAssertLessThan(
            ModelEndToEndTester.transcriptAccuracy(acceptableParaphrase, reference: sample.referenceText),
            0.8
        )
    }

    func testTranscriptAccuracyScoresChineseByCharacter() {
        let reference = "彩虹，又稱天弓、天虹、絳等，簡稱虹，是氣象中的一種光學現象。"
        let recognized = "彩虹又称天弓天虹降等简称虹是气象中的一种光学现象"

        XCTAssertGreaterThan(ModelEndToEndTester.transcriptAccuracy(recognized, reference: reference), 0.5)
    }

    func testTranscriptAccuracyUsesCharacterFallbackForThai() {
        let reference = "เขาไม่ได้กำหนดตัวเลขสำหรับการตัดงบประมาณ โดยกล่าวว่าการกำหนดจะขึ้นอยู่กับผลผลิตทางเศรษฐกิจของจีน"
        let recognized = "เขาไม่ได้กำหนดตัวเลขสำหรับการตัดงบประมาณ กล่าวว่าการกำหนดจะขึ้นอยู่กับผลผลิตทางเศรษฐกิจของจีน"

        XCTAssertGreaterThan(ModelEndToEndTester.transcriptAccuracy(recognized, reference: reference), 0.85)
    }

    func testTranscriptAccuracyScoresVietnameseWithContentRetention() {
        let reference = "Họ thường cung cấp những thức ăn, đồ uống và giải trí đặc biệt để giữ khách hàng thoải mái, và giữ họ ở lại."
        let partialRecognition = "ho thường cung cấp những thức và giải trí d để giữ khách hàng thoải mái và giữ họ lại"
        let strongRecognition = "Ho thuong cung cap nhung thuc an do uong va giai tri dac biet de giu khach hang thoai mai va giu ho lai"

        let partialScore = ModelEndToEndTester.transcriptAccuracy(partialRecognition, reference: reference)
        let strongScore = ModelEndToEndTester.transcriptAccuracy(strongRecognition, reference: reference)

        XCTAssertGreaterThan(strongScore, 0.94)
        XCTAssertLessThan(partialScore, 0.86)
        XCTAssertGreaterThan(strongScore - partialScore, 0.10)
    }

    func testStepRecommendationChoosesFastestSuccessPerStage() {
        let candidates = ModelEndToEndTester.stepCandidates(targetLanguage: LanguageCatalog.language(for: "zh"))
        let appleASR = appleSpeechStepCandidate()
        let mlxASR = candidates.first { $0.kind == .asr && $0.asr?.backend == .mlxAudio }!
        let appleTranslation = candidates.first { $0.kind == .lm && $0.translation?.route == .appleTranslation }!
        let hyMT3 = candidates.first { $0.kind == .lm && $0.translation?.model?.repo == ModelManager.hyMT3Repo }!
        let appleTTS = candidates.first { $0.kind == .tts && $0.voice?.backend == .system }!
        let piper = candidates.first { $0.kind == .tts && $0.voice?.model?.repo == ModelManager.piperTTSPackRepo }!

        let recommendation = ModelEndToEndTester.stepRecommendation(from: [
            sampleStepReport(candidate: mlxASR, totalSeconds: 2.0),
            sampleStepReport(candidate: appleASR, totalSeconds: 1.0),
            sampleStepReport(candidate: hyMT3, totalSeconds: 3.0),
            sampleStepReport(candidate: appleTranslation, totalSeconds: 0.5),
            sampleStepReport(candidate: piper, totalSeconds: 4.0),
            sampleStepReport(candidate: appleTTS, totalSeconds: 0.2)
        ])

        XCTAssertEqual(recommendation?.asr?.candidate, appleASR)
        XCTAssertEqual(recommendation?.lm?.candidate, appleTranslation)
        XCTAssertEqual(recommendation?.tts?.candidate, appleTTS)
    }

    func testASRStepRecommendationChoosesFastestWhenQualityIsClose() {
        let english = LanguageCatalog.language(for: "en")
        let candidates = ModelEndToEndTester.stepCandidates(sourceLanguage: english, targetLanguage: english)
        let appleASR = appleSpeechStepCandidate()
        let mlxASR = candidates.first { $0.kind == .asr && $0.asr?.backend == .mlxAudio }!
        let sample = ModelEndToEndTester.asrBenchmarkSamples().first { $0.sourceLanguage.code == "en" }!

        let recommendation = ModelEndToEndTester.stepRecommendation(from: [
            sampleStepReport(
                candidate: mlxASR,
                sample: sample,
                totalSeconds: 3.0,
                qualityScore: 0.96,
                timings: [.init(name: "ASR", seconds: 3.0)]
            ),
            sampleStepReport(
                candidate: appleASR,
                sample: sample,
                totalSeconds: 1.0,
                qualityScore: 0.90,
                timings: [.init(name: "ASR Apple Speech", seconds: 1.0)]
            )
        ])

        XCTAssertNil(recommendation?.asr)
        XCTAssertEqual(recommendation?.asrLanguageRecommendations.first?.candidate, appleASR)
        XCTAssertEqual(recommendation?.asrLanguagePreferences["en"]?.backend, .appleSpeech)
    }

    func testASRStepRecommendationChoosesQualityWhenGapIsLarge() {
        let english = LanguageCatalog.language(for: "en")
        let candidates = ModelEndToEndTester.stepCandidates(sourceLanguage: english, targetLanguage: english)
        let appleASR = appleSpeechStepCandidate()
        let mlxASR = candidates.first { $0.kind == .asr && $0.asr?.backend == .mlxAudio }!
        let sample = ModelEndToEndTester.asrBenchmarkSamples().first { $0.sourceLanguage.code == "en" }!

        let recommendation = ModelEndToEndTester.stepRecommendation(from: [
            sampleStepReport(
                candidate: mlxASR,
                sample: sample,
                totalSeconds: 3.0,
                qualityScore: 0.96,
                timings: [.init(name: "ASR", seconds: 3.0)]
            ),
            sampleStepReport(
                candidate: appleASR,
                sample: sample,
                totalSeconds: 1.0,
                qualityScore: 0.84,
                timings: [.init(name: "ASR Apple Speech", seconds: 1.0)]
            )
        ])

        XCTAssertEqual(recommendation?.asrLanguageRecommendations.first?.candidate, mlxASR)
        XCTAssertEqual(recommendation?.asrLanguagePreferences["en"]?.backend, .mlxAudio)
        XCTAssertEqual(recommendation?.asrLanguagePreferences["en"]?.modelRepo, ModelManager.qwen3ASRGGUFRepo)
    }

    func testTranslationStepRecommendationChoosesFastestWhenQualityIsClose() {
        let english = LanguageCatalog.language(for: "en")
        let chinese = LanguageCatalog.language(for: "zh")
        let candidates = ModelEndToEndTester.stepCandidates(sourceLanguage: english, targetLanguage: chinese)
        let appleTranslation = candidates.first { $0.kind == .lm && $0.translation?.route == .appleTranslation }!
        let hyMT2 = candidates.first { $0.kind == .lm && $0.translation?.model?.repo == ModelManager.translationModels[0].repo }!
        let samples = ModelEndToEndTester.translationBenchmarkSamples(commonLanguages: [english, chinese])
        let enToZh = samples.first { $0.sourceLanguage.code == "en" && $0.targetLanguage?.code == "zh" }!
        let zhToEn = samples.first { $0.sourceLanguage.code == "zh" && $0.targetLanguage?.code == "en" }!

        let recommendation = ModelEndToEndTester.stepRecommendation(from: [
            sampleStepReport(
                candidate: hyMT2,
                sample: enToZh,
                totalSeconds: 3.0,
                qualityScore: 0.96,
                timings: [.init(name: "Translate", seconds: 3.0)]
            ),
            sampleStepReport(
                candidate: hyMT2,
                sample: zhToEn,
                totalSeconds: 3.0,
                qualityScore: 0.93,
                timings: [.init(name: "Translate", seconds: 3.0)]
            ),
            sampleStepReport(
                candidate: appleTranslation,
                sample: enToZh,
                totalSeconds: 1.0,
                qualityScore: 0.90,
                timings: [.init(name: "Translate Apple Translation", seconds: 1.0)]
            ),
            sampleStepReport(
                candidate: appleTranslation,
                sample: zhToEn,
                totalSeconds: 1.0,
                qualityScore: 0.89,
                timings: [.init(name: "Translate Apple Translation", seconds: 1.0)]
            )
        ])

        XCTAssertNil(recommendation?.lm)
        XCTAssertEqual(recommendation?.lmLanguageRecommendations.first?.candidate, appleTranslation)
        XCTAssertEqual(recommendation?.translationLanguagePreferences["en->zh"]?.backend, .appleTranslation)
        XCTAssertEqual(recommendation?.translationLanguagePreferences["zh->en"]?.backend, .appleTranslation)
    }

    func testTranslationStepRecommendationChoosesQualityWhenGapIsLarge() {
        let english = LanguageCatalog.language(for: "en")
        let chinese = LanguageCatalog.language(for: "zh")
        let candidates = ModelEndToEndTester.stepCandidates(sourceLanguage: english, targetLanguage: chinese)
        let appleTranslation = candidates.first { $0.kind == .lm && $0.translation?.route == .appleTranslation }!
        let hyMT2 = candidates.first { $0.kind == .lm && $0.translation?.model?.repo == ModelManager.translationModels[0].repo }!
        let samples = ModelEndToEndTester.translationBenchmarkSamples(commonLanguages: [english, chinese])
        let enToZh = samples.first { $0.sourceLanguage.code == "en" && $0.targetLanguage?.code == "zh" }!
        let zhToEn = samples.first { $0.sourceLanguage.code == "zh" && $0.targetLanguage?.code == "en" }!

        let recommendation = ModelEndToEndTester.stepRecommendation(from: [
            sampleStepReport(
                candidate: hyMT2,
                sample: enToZh,
                totalSeconds: 3.0,
                qualityScore: 0.96,
                timings: [.init(name: "Translate", seconds: 3.0)]
            ),
            sampleStepReport(
                candidate: hyMT2,
                sample: zhToEn,
                totalSeconds: 3.0,
                qualityScore: 0.95,
                timings: [.init(name: "Translate", seconds: 3.0)]
            ),
            sampleStepReport(
                candidate: appleTranslation,
                sample: enToZh,
                totalSeconds: 1.0,
                qualityScore: 0.84,
                timings: [.init(name: "Translate Apple Translation", seconds: 1.0)]
            ),
            sampleStepReport(
                candidate: appleTranslation,
                sample: zhToEn,
                totalSeconds: 1.0,
                qualityScore: 0.83,
                timings: [.init(name: "Translate Apple Translation", seconds: 1.0)]
            )
        ])

        XCTAssertEqual(recommendation?.lmLanguageRecommendations.first?.candidate, hyMT2)
        XCTAssertEqual(recommendation?.translationLanguagePreferences["en->zh"]?.backend, .mlxLocal)
        XCTAssertEqual(recommendation?.translationLanguagePreferences["en->zh"]?.modelRepo, ModelManager.translationModels[0].repo)
        XCTAssertEqual(recommendation?.translationLanguagePreferences["zh->en"]?.backend, .mlxLocal)
        XCTAssertEqual(recommendation?.translationLanguagePreferences["zh->en"]?.modelRepo, ModelManager.translationModels[0].repo)
    }

    func testRetiredASRPreferenceMigratesAcrossLiveAndPerLanguageRoutes() throws {
        var prefs = AppSettingsSnapshot.defaultValue
        prefs.liveASRModelRepo = "mlx-community/Confucius4-R2T2-8bit"
        prefs.setASRLanguagePreference(.init(backend: .mlxAudio, modelRepo: "mlx-community/Confucius4-R2T2-8bit"), for: "zh")
        prefs.ttsBackendPreference = .mlxAudio
        let decoded = try JSONDecoder().decode(AppSettingsSnapshot.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(decoded.liveASRModelRepo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(decoded.asrLanguagePreference(for: "zh")?.modelRepo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(decoded.ttsBackendPreference, .mlxAudio)
        XCTAssertFalse(AppSettingsSnapshot.isSelectableLiveASRModelRepo("whispernotes/cohere-transcribe-2-nano-coreml"))
    }

    func testASRLanguagePreferencePersistsAndUsesExactRoute() throws {
        var snapshot = AppSettingsSnapshot.defaultValue
        snapshot.setASRLanguagePreference(
            ASRLanguagePreference(backend: .mlxAudio, modelRepo: ModelManager.qwen3ASRGGUFRepo),
            for: "zh-CN"
        )

        XCTAssertEqual(snapshot.asrLanguagePreference(for: "zh")?.backend, .mlxAudio)
        XCTAssertEqual(
            AIBackendRouter.speechRoute(for: snapshot.asrLanguagePreference(for: "zh-Hans")!),
            [.mlxLocal, .appleSpeech]
        )

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(AppSettingsSnapshot.self, from: data)

        XCTAssertEqual(decoded.asrLanguagePreference(for: "zh")?.modelRepo, ModelManager.qwen3ASRGGUFRepo)
    }

    func testTranslationLanguagePreferencePersistsSelectedModel() throws {
        var snapshot = AppSettingsSnapshot.defaultValue
        snapshot.setTranslationLanguagePreference(
            TranslationLanguagePreference(
                backend: .mlxLocal,
                modelRepo: ModelManager.translationModels[0].repo
            ),
            source: "en-US",
            target: "zh-CN"
        )

        XCTAssertEqual(snapshot.translationLanguagePreference(source: "en", target: "zh")?.backend, .mlxLocal)
        XCTAssertEqual(
            AIBackendRouter.translationRoute(for: snapshot.translationLanguagePreference(source: "en", target: "zh")!),
            [.mlxLocal, .appleTranslation]
        )

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(AppSettingsSnapshot.self, from: data)

        XCTAssertEqual(decoded.translationLanguagePreference(source: "en", target: "zh")?.modelRepo, ModelManager.translationModels[0].repo)
    }

    func testTTSLanguagePreferencePersistsSelectedPiperVoice() throws {
        var snapshot = AppSettingsSnapshot.defaultValue
        snapshot.setTTSLanguagePreference(
            TTSLanguagePreference(
                backend: .piper,
                modelRepo: ModelManager.piperTTSPackRepo,
                voiceID: "zh_CN-chaowen-medium-int8"
            ),
            for: "zh-CN"
        )

        XCTAssertEqual(snapshot.ttsLanguagePreference(for: "zh")?.backend, .piper)
        XCTAssertEqual(snapshot.ttsLanguagePreference(for: "zh-Hans")?.voiceID, "zh_CN-chaowen-medium-int8")

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(AppSettingsSnapshot.self, from: data)

        XCTAssertEqual(decoded.ttsLanguagePreference(for: "zh")?.modelRepo, ModelManager.piperTTSPackRepo)
        XCTAssertEqual(decoded.ttsLanguagePreference(for: "zh")?.voiceID, "zh_CN-chaowen-medium-int8")
    }

    func testTTSStageReportsDoNotCreateGlobalTTSRecommendation() {
        let chinese = LanguageCatalog.language(for: "zh")
        let candidates = ModelEndToEndTester.stepCandidates(sourceLanguage: chinese, targetLanguage: chinese)
        let piper = candidates.first { $0.kind == .tts && $0.voice?.piperVoice?.id == "zh_CN-xiao_ya-medium-int8" }!
        let system = candidates.first { $0.kind == .tts && $0.voice?.backend == .system }!
        let sample = ModelEndToEndTester.ttsBenchmarkSamples().first { $0.sourceLanguage.code == "zh" }!

        let recommendation = ModelEndToEndTester.stepRecommendation(from: [
            sampleStepReport(candidate: piper, sample: sample, totalSeconds: 4.0),
            sampleStepReport(candidate: system, sample: sample, totalSeconds: 1.0)
        ])

        XCTAssertNil(recommendation?.tts)
    }

    func testLiveTranslateOutputModesUseAppleStyleRouting() {
        XCTAssertEqual(
            LiveTranslateOutputMode.allCases.map(\.id),
            ["headphoneLive", "captionFallback"]
        )
        XCTAssertEqual(LiveTranslateOutputMode.resolved(hasHeadphones: true), .headphoneLive)
        XCTAssertEqual(LiveTranslateOutputMode.resolved(hasHeadphones: false), .captionFallback)
        XCTAssertEqual(LiveTranslateOutputMode.headphoneLive.outputDestination, .headphonesPreferred)
        XCTAssertEqual(LiveTranslateOutputMode.captionFallback.outputDestination, .systemDefault)
        XCTAssertTrue(LiveTranslateOutputMode.headphoneLive.speaksTranslation)
        XCTAssertFalse(LiveTranslateOutputMode.captionFallback.speaksTranslation)
    }

    func testLiveTranscriptParagraphsMergeContinuousUtterances() {
        let vietnamese = LanguageCatalog.language(for: "vi")
        let chinese = LanguageCatalog.language(for: "zh")
        let utterances = [
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "Nếu so với năm 2024",
                translatedText: "如果与2024年相比",
                phase: .translated
            ),
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "thì cần đợi mã chạy",
                translatedText: "等待循环中的代码",
                phase: .translated
            )
        ]

        let paragraphs = LiveTranscriptParagraph.paragraphs(from: utterances)

        XCTAssertEqual(paragraphs.count, 1)
        XCTAssertEqual(paragraphs.first?.translatedText, "如果与2024年相比等待循环中的代码")
        XCTAssertEqual(paragraphs.first?.sourceText, "Nếu so với năm 2024 thì cần đợi mã chạy")
    }

    func testLiveTranscriptParagraphsRespectFinalizedPauseBoundaries() {
        let vietnamese = LanguageCatalog.language(for: "vi")
        let chinese = LanguageCatalog.language(for: "zh")
        let utterances = [
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "Thì nó tăng bao nhiêu",
                translatedText: "那么它增加了多少",
                phase: .translated,
                endsParagraph: true
            ),
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "Và đây là vấn đề",
                translatedText: "这就是问题",
                phase: .translated
            )
        ]

        let paragraphs = LiveTranscriptParagraph.paragraphs(from: utterances)

        XCTAssertEqual(paragraphs.count, 2)
        XCTAssertEqual(paragraphs.map(\.sourceText), ["Thì nó tăng bao nhiêu", "Và đây là vấn đề"])
        XCTAssertEqual(paragraphs.map(\.translatedText), ["那么它增加了多少", "这就是问题"])
    }

    func testLiveTranscriptParagraphsSeparateConversationDirections() {
        let vietnamese = LanguageCatalog.language(for: "vi")
        let chinese = LanguageCatalog.language(for: "zh")
        let utterances = [
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "Xin chào",
                translatedText: "你好",
                phase: .translated
            ),
            LiveUtterance(
                speaker: .user,
                sourceLanguage: chinese,
                targetLanguage: vietnamese,
                sourceText: "你好",
                translatedText: "Xin chào",
                phase: .translated
            )
        ]

        let paragraphs = LiveTranscriptParagraph.paragraphs(from: utterances)

        XCTAssertEqual(paragraphs.count, 2)
        XCTAssertEqual(paragraphs.map(\.sourceLanguage.code), ["vi", "zh"])
        XCTAssertEqual(paragraphs.map(\.targetLanguage.code), ["zh", "vi"])
    }

    func testLiveTranscriptParagraphsIgnoreSpeakerLabels() {
        let vietnamese = LanguageCatalog.language(for: "vi")
        let chinese = LanguageCatalog.language(for: "zh")
        let utterances = [
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "Xin chào",
                translatedText: "你好",
                phase: .translated
            ),
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "Tôi bắt đầu",
                translatedText: "我开始",
                phase: .translated
            ),
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "ngay bây giờ",
                translatedText: "现在",
                phase: .translated
            )
        ]

        let paragraphs = LiveTranscriptParagraph.paragraphs(from: utterances)

        XCTAssertEqual(paragraphs.count, 1)
        XCTAssertEqual(paragraphs.first?.translatedText, "你好我开始现在")
    }

    func testLiveTranslateExcludesMossASRAndMigratesToNemotron() {
        XCTAssertFalse(
            AppSettingsSnapshot.isSelectableLiveASRModelRepo(
                "vanch007/mlx-MOSS-Transcribe-Diarize-4bit"
            )
        )

        var settings = AppSettingsSnapshot.defaultValue
        settings.liveASRModelRepo = "vanch007/mlx-MOSS-Transcribe-Diarize-4bit"
        settings.normalizeEngineSelections()

        XCTAssertEqual(
            settings.liveASRModelRepo,
            ModelManager.qwen3ASRGGUFRepo
        )
    }

    func testLiveParagraphCoordinatorDoesNotBreakOnSpeakerLabels() async {
        let coordinator = LiveParagraphCoordinator()
        let source = LanguageCatalog.language(for: "en")
        let target = LanguageCatalog.language(for: "zh")

        let first = await coordinator.appendSpeech(
            sourceText: "Hello from one",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(first.count, 1)
        XCTAssertFalse(first[0].isFinal)

        let second = await coordinator.appendSpeech(
            sourceText: "Hello from two",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second[0].currentText, "Hello from one Hello from two")
        XCTAssertFalse(second[0].isFinal)
    }

    @MainActor
    func testLiveTranslateASRDecisionUsesLiveModelSelectionInsteadOfGlobalSelection() {
        let suiteName = "VTranslatorTests.LiveASRSelection.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.setLiveASRModel(ModelManager.qwen3ASRGGUFModel)
        let modelManager = ModelManager(defaults: defaults)
        modelManager.selectedWhisperModel = ModelManager.qwen3ASRGGUFModel
        let pipeline = TranslationPipeline(
            modelManager: modelManager,
            settings: settings,
            modelPolicy: .skipMissingLocalModels
        )

        let decision = pipeline.liveASRDecision(source: LanguageCatalog.language(for: "vi"))

        XCTAssertEqual(decision.model?.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(decision.reason, .explicitPreference)
    }

    @MainActor
    func testLiveTranslateASRDecisionRejectsModelOutsideLanguageBoundary() {
        let suiteName = "VTranslatorTests.LiveASRBoundary.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.setLiveASRModel(ModelManager.qwen3ASRGGUFModel)
        let pipeline = TranslationPipeline(
            modelManager: ModelManager(defaults: defaults),
            settings: settings,
            modelPolicy: .skipMissingLocalModels
        )

        let decision = pipeline.liveASRDecision(source: LanguageCatalog.language(for: "uk"))

        XCTAssertEqual(decision.model?.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(decision.capability.tier, .unsupported)
        XCTAssertEqual(decision.reason, .unsupportedFallback)
    }

    @MainActor
    func testLiveTranslatePreflightBlocksUnsupportedLiveASRLanguageSelection() {
        let suiteName = "VTranslatorTests.LiveASRPreflightBoundary.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.setLiveASRModel(ModelManager.qwen3ASRGGUFModel)
        let checker = ModelBackedLiveTranslatePreflightChecker(
            modelManager: ModelManager(defaults: defaults)
        )

        let issue = checker.check(
            sourceLanguage: LanguageCatalog.language(for: "uk"),
            targetLanguage: LanguageCatalog.language(for: "zh"),
            outputMode: .captionFallback,
            settings: settings.snapshot,
            routeStatus: noHeadphonesRoute()
        )

        XCTAssertEqual(issue?.kind, .unsupportedLanguagePair)
        XCTAssertEqual(issue?.actionTitle, "Choose ASR model")
        XCTAssertTrue(issue?.message.contains(ModelManager.qwen3ASRGGUFModel.name) == true)
        XCTAssertTrue(issue?.message.contains("Ukrainian") == true)
    }

    func testLiveTranscriptParagraphsSkipFailedRows() {
        let vietnamese = LanguageCatalog.language(for: "vi")
        let chinese = LanguageCatalog.language(for: "zh")
        let utterances = [
            LiveUtterance(
                speaker: .partner,
                sourceLanguage: vietnamese,
                targetLanguage: chinese,
                sourceText: "",
                translatedText: "Retry",
                phase: .failed(.recoverable)
            )
        ]

        XCTAssertTrue(LiveTranscriptParagraph.paragraphs(from: utterances).isEmpty)
    }

    @MainActor
    func testLiveTranslateControllerUsesPartnerToPrimaryDirection() {
        let suiteName = "VTranslatorTests.LiveTranslateDirection.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.partnerLanguageCode = "vi"
        settings.snapshot.primaryLanguageCode = "zh"
        let controller = LiveTranslateController(
            pipeline: FakeLiveTranslationProcessor(),
            settings: settings,
            recorder: FakeLiveAudioRecorder(),
            segmenterFactory: testLiveSegmenterFactory
        )

        XCTAssertEqual(controller.sourceLanguage.code, "vi")
        XCTAssertEqual(controller.targetLanguage.code, "zh")

        settings.swapPrimaryAndPartnerLanguages()

        XCTAssertEqual(controller.sourceLanguage.code, "zh")
        XCTAssertEqual(controller.targetLanguage.code, "vi")
    }

    @MainActor
    func testLiveTranslateFallsBackToCaptionsWithoutHeadphones() {
        let suiteName = "VTranslatorTests.LiveTranslateCaptionFallback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = LiveTranslateController(
            pipeline: FakeLiveTranslationProcessor(),
            settings: AppSettings(defaults: defaults),
            recorder: FakeLiveAudioRecorder(),
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: noHeadphonesRoute
        )

        XCTAssertEqual(controller.outputMode, .captionFallback)
        XCTAssertFalse(controller.hasHeadphones)
    }

    func testInitialModelSetupStoreOnlyShowsUntilMarkedSeen() {
        let suiteName = "VTranslatorTests.InitialModelSetup.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = InitialModelSetupStore(defaults: defaults)

        XCTAssertFalse(store.hasSeenInitialModelSetup)

        store.markSeenInitialModelSetup()

        XCTAssertTrue(store.hasSeenInitialModelSetup)
        XCTAssertTrue(InitialModelSetupStore(defaults: defaults).hasSeenInitialModelSetup)
    }

    func testInitialModelSetupStoreDoesNotResetWhenModelCacheChanges() {
        let suiteName = "VTranslatorTests.InitialModelSetupCache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = InitialModelSetupStore(defaults: defaults)
        store.markSeenInitialModelSetup()

        defaults.set([ModelManager.qwen3ASRGGUFRepo], forKey: "VTranslator.DownloadedModels.v1")
        XCTAssertTrue(store.hasSeenInitialModelSetup)

        defaults.removeObject(forKey: "VTranslator.DownloadedModels.v1")
        XCTAssertTrue(store.hasSeenInitialModelSetup)
    }

    func testHomeModesExposeLiveTranslateAndHideScreenTranslator() {
        XCTAssertTrue(HomeModeTile.visible.contains(.liveTranslate))
        XCTAssertFalse(HomeModeTile.visible.map(\.rawValue).contains("screen"))
        XCTAssertEqual(
            HomeModeTile.visible,
            [.liveTranslate, .text, .image, .copyIsland, .mediaTranscription, .faceToFace, .conversation]
        )
        XCTAssertEqual(HomeModeTile.primary, [.liveTranslate])
        XCTAssertEqual(HomeModeTile.quick, [.text, .faceToFace, .image])
        XCTAssertEqual(HomeModeTile.specialized, [.mediaTranscription, .conversation, .copyIsland])
        XCTAssertEqual(HomeModeTile.liveTranslate.section, .primary)
        XCTAssertEqual(HomeModeTile.text.section, .quick)
        XCTAssertEqual(HomeModeTile.image.section, .quick)
        XCTAssertEqual(HomeModeTile.faceToFace.section, .quick)
        XCTAssertEqual(HomeModeTile.mediaTranscription.section, .specialized)
        XCTAssertEqual(HomeModeTile.conversation.section, .specialized)
        XCTAssertEqual(HomeModeTile.copyIsland.section, .specialized)
        XCTAssertEqual(HomeModeTile.liveTranslate.prominence, .hero)
        XCTAssertEqual(HomeModeTile.copyIsland.prominence, .regular)
    }

    func testHomeViewUsesOnePrimaryAndNonDuplicatedModeSections() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/MainView.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(source.contains("private var primaryExperience"))
        XCTAssertTrue(source.contains("private var quickActions"))
        XCTAssertTrue(source.contains("private var specializedModes"))
        XCTAssertTrue(source.contains("ForEach(HomeModeTile.specialized)"))
        XCTAssertFalse(source.contains("ForEach(HomeModeTile.visible)"))
        XCTAssertFalse(source.contains("private var recentShortcutGrid"))
        XCTAssertFalse(source.contains("private var allFeaturesGrid"))
    }

    func testThemeProvidesLiquidGlassFallbackAndAccessibilityAdaptation() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/Theme.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(source.contains("#available(iOS 26.0, *)"))
        XCTAssertTrue(source.contains("glassEffect"))
        XCTAssertTrue(source.contains(".background(.regularMaterial"))
        XCTAssertTrue(source.contains("accessibilityReduceTransparency"))
        XCTAssertTrue(source.contains("accessibilityReduceMotion"))
        XCTAssertTrue(source.contains("colorSchemeContrast"))
        XCTAssertTrue(source.contains("minimumHitSize"))
    }

    func testHoldToTalkCommitsVisualAndHapticFeedbackBeforeRecorderStartup() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/Theme.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(source.contains(".highPriorityGesture(holdGesture)"))
        XCTAssertTrue(source.contains("RTVoiceHoldHaptics.shared.impact()"))
        XCTAssertFalse(source.contains("Task.sleep(for: .milliseconds(50))"))
        XCTAssertFalse(source.contains("scheduleRecordingStart()"))
    }

    func testTurnBasedViewsDoNotPrearmRecorderOnAppear() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let conversation = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/ConversationView.swift"),
            encoding: .utf8
        )
        let faceToFace = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/WalkieTalkieView.swift"),
            encoding: .utf8
        )
        let voiceReply = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/VoiceReplySheet.swift"),
            encoding: .utf8
        )
        let textSpeech = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/TextSpeechInputHoldButton.swift"),
            encoding: .utf8
        )

        XCTAssertFalse(conversation.contains("prepareHoldToTalkRecorder()"))
        XCTAssertFalse(faceToFace.contains("prepareHoldToTalkRecorder()"))
        XCTAssertFalse(voiceReply.contains("controller.prepareForHoldToTalk()"))
        XCTAssertFalse(textSpeech.contains("controller.prepareForHoldToTalk()"))

        let pipeline = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Services/TranslationPipeline.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(pipeline.contains("while !Task.isCancelled"))
        XCTAssertFalse(pipeline.contains("Task.sleep(for: .milliseconds(50))"))
    }

    func testLiveSpeechSegmenterEmitsAfterSilenceTimeout() {
        var detector = LiveSpeechSegmenter(
            sampleRate: 10,
            sensitivity: 1.0,
            silenceTimeoutSeconds: 0.2,
            preSpeechBufferSeconds: 0,
            minimumSpeechSeconds: 0.2
        )

        XCTAssertNil(detector.consume([0.2, 0.2, 0.2]))
        let segment = detector.consume([0, 0, 0])

        XCTAssertNotNil(segment)
        XCTAssertEqual(segment?.endReason, .silence)
        XCTAssertGreaterThanOrEqual(segment?.audio.count ?? 0, 5)
    }

    func testLiveSpeechSegmenterEmitsLowVolumeSpeechAfterShortSilence() {
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )

        XCTAssertNil(segmenter.consume(Array(repeating: 0.002, count: 30)))
        XCTAssertNil(segmenter.consume(Array(repeating: 0.018, count: 30)))
        let segment = segmenter.consume(Array(repeating: 0.001, count: 30))

        XCTAssertEqual(segment?.endReason, .silence)
        XCTAssertGreaterThanOrEqual(segment?.voicedSamples ?? 0, 20)
        XCTAssertGreaterThanOrEqual(segment?.audio.count ?? 0, 50)
    }

    func testLiveSpeechSegmenterEmitsVeryQuietSpeechShapedAudioBelowRMSFloor() {
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )
        let quietRoom = Array(repeating: Float(0.002), count: 30)
        let quietSpeech = (0..<40).map { index in
            Float(index.isMultiple(of: 2) ? 0.006 : 0.0)
        }

        XCTAssertNil(segmenter.consume(quietRoom))
        XCTAssertNil(segmenter.consume(quietSpeech))
        let segment = segmenter.consume(Array(repeating: 0.001, count: 30))

        XCTAssertEqual(segment?.endReason, .silence)
        XCTAssertGreaterThanOrEqual(segment?.voicedSamples ?? 0, 20)
    }

    func testLiveSpeechSegmenterIgnoresStableEnvironmentNoise() {
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )

        for _ in 0..<24 {
            XCTAssertNil(segmenter.consume(Array(repeating: 0.005, count: 10)))
        }

        XCTAssertFalse(segmenter.latestLevel.isSpeech)
    }

    func testLiveSpeechSegmenterIgnoresStableLowHum() {
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )

        for _ in 0..<24 {
            XCTAssertNil(segmenter.consume(Array(repeating: 0.007, count: 10)))
        }

        XCTAssertFalse(segmenter.latestLevel.isSpeech)
    }

    func testLiveAudioEnhancerHelpsSegmenterCatchExternalMediaSpeech() {
        var enhancer = LiveAudioEnhancer(targetRMS: 0.045, maxGain: 14)
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )
        let quietRoom = Array(repeating: Float(0.0012), count: 30)
        let externalMediaSpeech = (0..<50).map { index -> Float in
            let phase = Double(index) * 0.44
            let carrier = Float(sin(phase) * 0.0016)
            let consonant = index.isMultiple(of: 7) ? Float(0.0024) : 0
            return carrier + consonant
        }

        XCTAssertNil(segmenter.consume(enhancer.process(quietRoom)))
        XCTAssertNil(segmenter.consume(enhancer.process(externalMediaSpeech)))
        let segment = segmenter.consume(enhancer.process(Array(repeating: 0.0004, count: 60)))

        XCTAssertEqual(segment?.endReason, .silence)
        XCTAssertGreaterThanOrEqual(segment?.voicedSamples ?? 0, 20)
    }

    func testLiveAudioEnhancerDoesNotTurnSteadyBackgroundIntoSpeech() {
        var enhancer = LiveAudioEnhancer(targetRMS: 0.045, maxGain: 14)
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )

        for _ in 0..<30 {
            XCTAssertNil(segmenter.consume(enhancer.process(Array(repeating: 0.003, count: 10))))
        }

        XCTAssertFalse(segmenter.latestLevel.isSpeech)
    }

    func testLiveSegmentStreamUsesRawLevelToRejectAmplifiedRoomNoise() {
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 2
        )
        let rawRoomNoise = Array(repeating: Float(0.006), count: 20)
        let amplifiedRoomNoise = Array(repeating: Float(0.040), count: 20)

        for _ in 0..<20 {
            XCTAssertNil(
                segmenter.consume(
                    amplifiedRoomNoise,
                    detectionBuffer: rawRoomNoise
                )
            )
        }

        XCTAssertFalse(segmenter.latestLevel.isSpeech)
    }

    func testLiveAudioEnhancerSuppressesStableInstrumentToneBeforeASR() {
        var enhancer = LiveAudioEnhancer(targetRMS: 0.045, maxGain: 14)
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )
        let instrumentTone = (0..<40).map { index -> Float in
            Float(sin(Double(index) * 0.34) * 0.008)
        }

        for _ in 0..<12 {
            XCTAssertNil(segmenter.consume(enhancer.process(instrumentTone)))
        }

        XCTAssertFalse(segmenter.latestLevel.isSpeech)
        XCTAssertLessThan(LiveAudioEnhancer.rms(enhancer.process(instrumentTone)), 0.006)
    }

    func testLiveAudioEnhancerKeepsSpeechEnvelopeForASR() {
        var enhancer = LiveAudioEnhancer(targetRMS: 0.045, maxGain: 14)
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )
        let quietSpeech = (0..<60).map { index -> Float in
            let syllableEnvelope = Float(index % 16 < 9 ? 1.0 : 0.28)
            let carrier = Float(sin(Double(index) * 0.71) * 0.0017)
            let consonant = (index % 11 == 0 || index % 17 == 0) ? Float(0.0026) : 0
            return (carrier * syllableEnvelope) + consonant
        }

        XCTAssertNil(segmenter.consume(enhancer.process(Array(repeating: 0.0012, count: 30))))
        XCTAssertNil(segmenter.consume(enhancer.process(quietSpeech)))
        let segment = segmenter.consume(enhancer.process(Array(repeating: 0.0004, count: 60)))

        XCTAssertEqual(segment?.endReason, .silence)
        XCTAssertGreaterThanOrEqual(segment?.voicedSamples ?? 0, 20)
    }

    func testLiveAudioEnhancerKeepsSungVoiceEnvelopeOverMusicBed() {
        var enhancer = LiveAudioEnhancer(targetRMS: 0.045, maxGain: 14)
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 0.45,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0.1,
            minimumSpeechSeconds: 0.2,
            maxSegmentSeconds: 5
        )
        let musicBed = (0..<80).map { index -> Float in
            let bass = Float(sin(Double(index) * 0.18) * 0.004)
            let pad = Float(sin(Double(index) * 0.31) * 0.002)
            return bass + pad
        }
        let sungVoice = (0..<80).map { index -> Float in
            let syllableEnvelope = Float(index % 22 < 14 ? 1.0 : 0.18)
            let vowel = Float(sin(Double(index) * 0.67) * 0.0032) * syllableEnvelope
            let consonant = (index % 13 == 0 || index % 19 == 0) ? Float(0.0025) : 0
            return musicBed[index] + vowel + consonant
        }

        XCTAssertNil(segmenter.consume(enhancer.process(Array(repeating: 0.0012, count: 30))))
        XCTAssertNil(segmenter.consume(enhancer.process(sungVoice)))
        let segment = segmenter.consume(enhancer.process(Array(repeating: 0.0004, count: 60)))

        XCTAssertEqual(segment?.endReason, .silence)
        XCTAssertGreaterThanOrEqual(segment?.voicedSamples ?? 0, 20)
    }

    func testLiveSegmentStreamRunsOptionalPreprocessorBeforeEnhancer() {
        var transformedBuffers = 0
        let preprocessor = TestLiveAudioPreprocessor { buffer in
            transformedBuffers += 1
            guard transformedBuffers <= 2 else { return buffer }
            return buffer.enumerated().map { index, _ in
                let envelope = Float(index % 16 < 10 ? 1.0 : 0.22)
                let carrier = Float(sin(Double(index) * 0.68) * 0.003)
                let consonant = index.isMultiple(of: 11) ? Float(0.0028) : 0
                return (carrier * envelope) + consonant
            }
        }
        var stream = LiveSegmentStream(
            segmenter: LiveSpeechSegmenter(
                sampleRate: 100,
                sensitivity: 0.45,
                silenceTimeoutSeconds: 0.3,
                preSpeechBufferSeconds: 0.1,
                minimumSpeechSeconds: 0.2,
                maxSegmentSeconds: 5
            ),
            enhancer: LiveAudioEnhancer(targetRMS: 0.045, maxGain: 14),
            preprocessor: preprocessor
        )

        XCTAssertNil(stream.consume(Array(repeating: 0.0, count: 60)).segment)
        XCTAssertNil(stream.consume(Array(repeating: 0.0, count: 60)).segment)
        let segment = stream.consume(Array(repeating: 0.0, count: 40)).segment

        XCTAssertGreaterThanOrEqual(preprocessor.processCallCount, 3)
        XCTAssertEqual(segment?.endReason, .silence)

        stream.reset()
        XCTAssertTrue(preprocessor.didReset)
    }

    func testLiveSegmentStreamBypassesEmptyPreprocessorOutput() {
        let preprocessor = EmptyLiveAudioPreprocessor()
        var stream = LiveSegmentStream(
            segmenter: LiveSpeechSegmenter(
                sampleRate: 100,
                sensitivity: 0.45,
                silenceTimeoutSeconds: 0.3,
                preSpeechBufferSeconds: 0.1,
                minimumSpeechSeconds: 0.2,
                maxSegmentSeconds: 5
            ),
            enhancer: LiveAudioEnhancer(targetRMS: 0.045, maxGain: 14),
            preprocessor: preprocessor
        )
        let speech = (0..<60).map { index -> Float in
            let envelope = Float(index % 16 < 10 ? 1.0 : 0.22)
            let carrier = Float(sin(Double(index) * 0.68) * 0.003)
            let consonant = index.isMultiple(of: 11) ? Float(0.0028) : 0
            return (carrier * envelope) + consonant
        }

        XCTAssertNil(stream.consume(speech).segment)
        let segment = stream.consume(Array(repeating: 0.0, count: 60)).segment

        XCTAssertEqual(segment?.endReason, .silence)
    }

    func testLiveDeepFilterNetOutputUsesDryMixWhenOversuppressed() {
        let raw = (0..<80).map { index -> Float in
            Float(sin(Double(index) * 0.55) * 0.006)
        }
        let suppressed = raw.map { $0 * 0.08 }

        let decision = LiveDeepFilterNetEnhancer.decideOutput(raw: raw, enhanced: suppressed)
        let output = LiveDeepFilterNetEnhancer.selectOutput(raw: raw, enhanced: suppressed)

        XCTAssertEqual(decision.reason, "overSuppressedDryMix")
        XCTAssertTrue(decision.oversuppressed)
        XCTAssertEqual(decision.audio.count, raw.count)
        XCTAssertEqual(output.count, raw.count)
        XCTAssertGreaterThan(
            LiveAudioEnhancer.rms(decision.audio),
            LiveAudioEnhancer.rms(suppressed)
        )
        XCTAssertGreaterThan(
            LiveAudioEnhancer.rms(decision.audio),
            LiveAudioEnhancer.rms(raw) * 0.75
        )
        XCTAssertLessThanOrEqual(
            LiveAudioEnhancer.rms(decision.audio),
            LiveAudioEnhancer.rms(raw) * 1.02
        )
    }

    func testLiveDeepFilterNetSevereCollapseKeepsRawSpeechLevel() {
        let raw = (0..<1_600).map { index -> Float in
            let envelope = Float(index % 320 < 210 ? 1.0 : 0.24)
            return Float(sin(Double(index) * 0.31) * 0.009) * envelope
        }
        let collapsed = raw.map { $0 * 0.001 }

        let decision = LiveDeepFilterNetEnhancer.decideOutput(
            raw: raw,
            enhanced: collapsed
        )

        XCTAssertTrue(decision.oversuppressed)
        XCTAssertGreaterThanOrEqual(
            LiveAudioEnhancer.rms(decision.audio),
            LiveAudioEnhancer.rms(raw) * 0.98
        )
    }

    func testLiveTranslateRecorderDisablesVoiceProcessingForExternalAudio() {
        let recorder = AudioRecorder(voiceProcessingEnabled: false)

        XCTAssertFalse(recorder.voiceProcessingEnabled)
    }

    func testHeadphoneTTSKeepsActiveRecordingAudioSession() {
        XCTAssertTrue(
            AudioRouteManager.shouldPreserveRecordingSession(
                category: .playAndRecord,
                destination: .headphonesPreferred,
                hasHeadphones: true
            )
        )
        XCTAssertFalse(
            AudioRouteManager.shouldPreserveRecordingSession(
                category: .playback,
                destination: .headphonesPreferred,
                hasHeadphones: true
            )
        )
    }

    func testLiveDeepFilterNetOutputKeepsStableLengthAndDrySignal() {
        let raw = (0..<80).map { index -> Float in
            Float(sin(Double(index) * 0.55) * 0.006)
        }
        let enhanced = raw.map { $0 * 1.4 }

        let decision = LiveDeepFilterNetEnhancer.decideOutput(raw: raw, enhanced: enhanced)
        let output = decision.audio

        XCTAssertEqual(decision.reason, "mixed")
        XCTAssertFalse(decision.oversuppressed)
        XCTAssertEqual(output.count, raw.count)
        XCTAssertGreaterThan(LiveAudioEnhancer.rms(output), LiveAudioEnhancer.rms(raw))
        XCTAssertLessThanOrEqual(LiveAudioEnhancer.peakAmplitude(output), 1.0)
    }

    func testLiveAudioEnhancerFailOpenRestoresCollapsedMusicVoiceInput() {
        let input = (0..<1_600).map { index -> Float in
            Float(sin(Double(index) * 0.14) * 0.006)
        }
        let collapsed = input.map { $0 * 0.02 }

        let output = LiveAudioEnhancer.selectFailOpenOutput(
            input: input,
            enhanced: collapsed
        )

        XCTAssertEqual(output.count, input.count)
        XCTAssertGreaterThan(LiveAudioEnhancer.rms(output), 0.0075)
        XCTAssertGreaterThan(
            LiveAudioEnhancer.rms(output),
            LiveAudioEnhancer.rms(collapsed) * 10
        )
    }

    func testQwenTranscriptSanitizerStripsForcedLanguageControlPrefix() {
        XCTAssertEqual(
            WhisperRecognizer.sanitizeQwenTranscript(
                "language Vietnamese<asr_text>xin chào",
                forcedLanguage: "Vietnamese"
            ),
            "xin chào"
        )
    }

    func testQwenTranscriptSanitizerRejectsBareForcedLanguageControlText() {
        XCTAssertEqual(
            WhisperRecognizer.sanitizeQwenTranscript(
                "language Vietnamese",
                forcedLanguage: "Vietnamese"
            ),
            ""
        )
        XCTAssertEqual(
            WhisperRecognizer.sanitizeQwenTranscript(
                "```language",
                forcedLanguage: "Vietnamese"
            ),
            ""
        )
    }

    func testLiveSpeechSegmenterSubmitsContinuousSpeechAtMaxDuration() {
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 10,
            sensitivity: 1.0,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0,
            minimumSpeechSeconds: 0.1,
            maxSegmentSeconds: 0.5
        )

        XCTAssertNil(segmenter.consume([0.2, 0.2, 0.2]))
        let segment = segmenter.consume([0.2, 0.2, 0.2])

        XCTAssertEqual(segment?.endReason, .maxDuration)
        XCTAssertGreaterThanOrEqual(segment?.audio.count ?? 0, 5)
    }

    func testLiveSpeechSegmenterCarriesOverlapIntoNextMaxDurationSegment() {
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 10,
            sensitivity: 1.0,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0,
            minimumSpeechSeconds: 0.1,
            maxSegmentSeconds: 1.0,
            maxDurationOverlapSeconds: 0.3
        )

        let first = segmenter.consume(Array(repeating: Float(0.2), count: 10))
        XCTAssertEqual(first?.audio.count, 10)

        let second = segmenter.consume(Array(repeating: Float(0.2), count: 7))
        XCTAssertEqual(second?.audio.count, 10)
        XCTAssertEqual(second?.voicedSamples, 10)
    }

    func testLiveSpeechTextDeduperRemovesAudioWindowOverlap() {
        XCTAssertEqual(
            LiveTranslateSession.novelSpeechText(
                "kiểm soát chất lượng nghiêm ngặt toàn bộ sản phẩm",
                comparedTo: "dưới quy trình kiểm soát chất lượng nghiêm ngặt"
            ),
            "toàn bộ sản phẩm"
        )
    }

    func testLiveSpeechTextDeduperDropsRepeatedShortHallucination() {
        XCTAssertEqual(
            LiveTranslateSession.novelSpeechText(
                "ở đâu?",
                comparedTo: "nội dung chính ở đâu"
            ),
            ""
        )
    }

    func testLiveParagraphCoordinatorTranslatesFirstValidShortDraft() async {
        let coordinator = LiveParagraphCoordinator(minimumFastDraftCharacters: 12)

        let requests = await coordinator.appendSpeech(
            sourceText: "xin chào",
            endReason: .maxDuration,
            sourceLanguage: LanguageCatalog.language(for: "vi"),
            targetLanguage: LanguageCatalog.language(for: "zh")
        )

        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.currentText, "xin chào")
        XCTAssertFalse(requests.first?.isFinal ?? true)
    }

    func testLiveTranslationRejectsLatinOnlyOutputForChineseTarget() {
        let result = TranslationResult(
            sourceText: "xin chào bạn",
            translatedText: "Hello, how are you?",
            sourceLanguage: LanguageCatalog.language(for: "vi"),
            targetLanguage: LanguageCatalog.language(for: "zh"),
            provider: .mlxLLM
        )

        XCTAssertFalse(TranslationPipeline.isPlausibleTargetLanguage(result))
    }

    func testLiveTranslationAllowsChineseWithEnglishBrandName() {
        let result = TranslationResult(
            sourceText: "sản phẩm Blue Stone",
            translatedText: "Blue Stone 产品",
            sourceLanguage: LanguageCatalog.language(for: "vi"),
            targetLanguage: LanguageCatalog.language(for: "zh"),
            provider: .mlxLLM
        )

        XCTAssertTrue(TranslationPipeline.isPlausibleTargetLanguage(result))
    }

    @MainActor
    func testLiveTranslateDefaultSegmenterKeepsEnoughContextForStreamingASR() {
        let suiteName = "VTranslatorTests.LiveTranslateSegmenter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let segmenter = LiveTranslateController.makeSegmenter(settings: settings.snapshot)

        XCTAssertGreaterThanOrEqual(segmenter.maxSegmentSamples, Int(4.0 * segmenter.sampleRate))
    }

    func testLiveSpeechSegmenterReportsSpeechLevel() {
        var segmenter = LiveSpeechSegmenter(
            sampleRate: 100,
            sensitivity: 1.0,
            silenceTimeoutSeconds: 0.3,
            preSpeechBufferSeconds: 0,
            minimumSpeechSeconds: 0.1,
            maxSegmentSeconds: 5
        )

        XCTAssertNil(segmenter.consume(Array(repeating: 0.02, count: 10)))

        XCTAssertTrue(segmenter.latestLevel.isSpeech)
        XCTAssertGreaterThan(segmenter.latestLevel.normalizedLevel, 0)
        XCTAssertGreaterThan(segmenter.latestLevel.threshold, segmenter.latestLevel.noiseFloor)
    }

    func testLiveSpeechAcceptanceDropsKoreanEnglishFillerHallucination() {
        let speech = SpeechRecognitionResult(
            text: "Thank. Okay. Okay. Yeah. Thank you. Yeah.",
            languageCode: "ko-KR",
            provider: .appleSpeech,
            confidence: 0.24
        )
        let segment = LiveSpeechSegment(
            audio: Array(repeating: 0.02, count: 32_000),
            voicedSamples: 24_000,
            totalSamples: 32_000,
            endReason: .silence
        )

        XCTAssertFalse(LiveTranslateSession.shouldAcceptSpeechResult(
            speech,
            segment: segment,
            sourceLanguage: LanguageCatalog.language(for: "ko")
        ))
    }

    func testLiveSpeechAcceptanceKeepsKoreanNativeScript() {
        let speech = SpeechRecognitionResult(
            text: "안녕하세요 지금 테스트하고 있어요",
            languageCode: "ko",
            provider: .mlxSpeech,
            confidence: 0.22
        )
        let segment = LiveSpeechSegment(
            audio: Array(repeating: 0.02, count: 32_000),
            voicedSamples: 24_000,
            totalSamples: 32_000,
            endReason: .silence
        )

        XCTAssertTrue(LiveTranslateSession.shouldAcceptSpeechResult(
            speech,
            segment: segment,
            sourceLanguage: LanguageCatalog.language(for: "ko")
        ))
    }

    func testLiveSpeechAcceptanceDropsRepeatedVietnameseTokenLoop() {
        let speech = SpeechRecognitionResult(
            text: "ở cái cái cái cái cái cái cái cái cái cái cái cái cái",
            languageCode: "vi",
            provider: .mlxSpeech,
            confidence: nil
        )
        let segment = LiveSpeechSegment(
            audio: Array(repeating: 0.02, count: 36_000),
            voicedSamples: 20_000,
            totalSamples: 36_000,
            endReason: .maxDuration
        )

        XCTAssertFalse(LiveTranslateSession.shouldAcceptSpeechResult(
            speech,
            segment: segment,
            sourceLanguage: LanguageCatalog.language(for: "vi")
        ))
    }

    func testLiveSpeechAcceptanceKeepsVietnameseLyricPhrase() {
        let speech = SpeechRecognitionResult(
            text: "sự chuyện nó diễn ra thế sau cùng ngày",
            languageCode: "vi",
            provider: .mlxSpeech,
            confidence: nil
        )
        let segment = LiveSpeechSegment(
            audio: Array(repeating: 0.02, count: 36_000),
            voicedSamples: 20_000,
            totalSamples: 36_000,
            endReason: .maxDuration
        )

        XCTAssertTrue(LiveTranslateSession.shouldAcceptSpeechResult(
            speech,
            segment: segment,
            sourceLanguage: LanguageCatalog.language(for: "vi")
        ))
    }

    func testLiveSpeechAcceptanceDropsVietnameseAsEnglishTranslation() {
        let speech = SpeechRecognitionResult(
            text: "The rental price this month is eighty million dong.",
            languageCode: "vi",
            provider: .mlxSpeech,
            confidence: nil
        )
        let segment = LiveSpeechSegment(
            audio: Array(repeating: 0.02, count: 48_000),
            voicedSamples: 36_000,
            totalSamples: 48_000,
            endReason: .maxDuration
        )

        XCTAssertFalse(LiveTranslateSession.shouldAcceptSpeechResult(
            speech,
            segment: segment,
            sourceLanguage: LanguageCatalog.language(for: "vi")
        ))
    }

    func testLiveSpeechAcceptanceKeepsVietnameseWithEnglishBorrowedWord() {
        let speech = SpeechRecognitionResult(
            text: "Em phải đưa ra đo play.",
            languageCode: "vi",
            provider: .mlxSpeech,
            confidence: nil
        )
        let segment = LiveSpeechSegment(
            audio: Array(repeating: 0.02, count: 36_000),
            voicedSamples: 20_000,
            totalSamples: 36_000,
            endReason: .maxDuration
        )

        XCTAssertTrue(LiveTranslateSession.shouldAcceptSpeechResult(
            speech,
            segment: segment,
            sourceLanguage: LanguageCatalog.language(for: "vi")
        ))
    }

    func testLiveSpeechAcceptanceDropsRepeatedVietnamesePhraseLoop() {
        let speech = SpeechRecognitionResult(
            text: "Đúng rồi. Tôi đã nói với bạn hôm nay, hôm nay tôi đã nói với bạn. Tôi đã nói với bạn hôm nay, tôi đã nói với bạn. Tôi đã nói với bạn hôm nay, tôi đã nói với bạn.",
            languageCode: "vi",
            provider: .mlxSpeech,
            confidence: nil
        )
        let segment = LiveSpeechSegment(
            audio: Array(repeating: 0.02, count: 96_000),
            voicedSamples: 76_000,
            totalSamples: 96_000,
            endReason: .maxDuration
        )

        XCTAssertFalse(LiveTranslateSession.shouldAcceptSpeechResult(
            speech,
            segment: segment,
            sourceLanguage: LanguageCatalog.language(for: "vi")
        ))
    }

    func testLiveSpeechAcceptanceKeepsNaturalVietnamesePhrase() {
        let speech = SpeechRecognitionResult(
            text: "Đúng rồi, hôm nay tôi đã nói với bạn về lịch họp và tiền thuê phòng.",
            languageCode: "vi",
            provider: .mlxSpeech,
            confidence: nil
        )
        let segment = LiveSpeechSegment(
            audio: Array(repeating: 0.02, count: 48_000),
            voicedSamples: 32_000,
            totalSamples: 48_000,
            endReason: .maxDuration
        )

        XCTAssertTrue(LiveTranslateSession.shouldAcceptSpeechResult(
            speech,
            segment: segment,
            sourceLanguage: LanguageCatalog.language(for: "vi")
        ))
    }

    func testLiveContextWindowKeepsLatestTwoPairsWithinBudgets() {
        var window = LiveContextWindow(pairLimit: 2, sourceCharacterLimit: 12, translationCharacterLimit: 12)

        window.append(sourceText: "first source", translatedText: "first trans")
        window.append(sourceText: "second", translatedText: "second")
        window.append(sourceText: "third", translatedText: "third")

        let snapshot = window.snapshot()

        XCTAssertEqual(snapshot.count, 2)
        XCTAssertEqual(snapshot.map(\.sourceText), ["second", "third"])
        XCTAssertEqual(snapshot.map(\.translatedText), ["second", "third"])
    }

    func testLiveParagraphAccumulatorMergesFragmentsAndFinalizesAtHardLimit() {
        var accumulator = LiveParagraphAccumulator(
            configuration: LiveParagraphAccumulatorConfiguration(
                normalHardLimit: 12,
                fastDraftHardLimit: 8,
                softFinalizeCharacterLimit: 72,
                contextPairLimit: 2,
                contextSourceCharacterLimit: 160,
                contextTranslationCharacterLimit: 160
            )
        )
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        let first = accumulator.append(
            sourceText: "xin chào",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .keepDraft
        )
        let second = accumulator.append(
            sourceText: "bạn nhé",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .keepDraft
        )

        guard case .updated(let firstRequest) = first.first else {
            XCTFail("Expected draft update")
            return
        }
        guard case .finalized(let finalRequest) = second.first else {
            XCTFail("Expected hard-limit finalization")
            return
        }
        XCTAssertEqual(firstRequest.currentText, "xin chào")
        XCTAssertEqual(finalRequest.currentText, "xin chào bạn nhé")
        XCTAssertEqual(finalRequest.version, 2)
    }

    func testLiveParagraphAccumulatorAddsFinalTranslationToLaterContext() {
        var accumulator = LiveParagraphAccumulator()
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        let finalEvents = accumulator.append(
            sourceText: "xin chào",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .force
        )
        guard case .finalized(let finalized) = finalEvents.first else {
            XCTFail("Expected final request")
            return
        }
        accumulator.updateTranslation(
            paragraphID: finalized.paragraphID,
            version: finalized.version,
            translatedText: "你好",
            isFinal: true
        )
        let nextEvents = accumulator.append(
            sourceText: "tôi khỏe",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .keepDraft
        )

        guard case .updated(let next) = nextEvents.first else {
            XCTFail("Expected next draft")
            return
        }
        XCTAssertEqual(next.context, [LiveTranslationContextPair(sourceText: "xin chào", translatedText: "你好")])
    }

    func testLiveParagraphAccumulatorFastDraftUsesOnlyLatestContextPair() {
        var accumulator = LiveParagraphAccumulator()
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        let firstEvents = accumulator.append(
            sourceText: "xin chào.",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .force
        )
        guard case .finalized(let first) = firstEvents.first else {
            XCTFail("Expected first final paragraph")
            return
        }
        accumulator.updateTranslation(
            paragraphID: first.paragraphID,
            version: first.version,
            translatedText: "你好",
            isFinal: true
        )

        let secondEvents = accumulator.append(
            sourceText: "tôi khỏe.",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .force
        )
        guard case .finalized(let second) = secondEvents.first else {
            XCTFail("Expected second final paragraph")
            return
        }
        accumulator.updateTranslation(
            paragraphID: second.paragraphID,
            version: second.version,
            translatedText: "我很好",
            isFinal: true
        )

        accumulator.setMode(.fastDraft)
        let nextEvents = accumulator.append(
            sourceText: "hôm nay",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .keepDraft
        )

        guard case .updated(let next) = nextEvents.first else {
            XCTFail("Expected next draft")
            return
        }
        XCTAssertEqual(next.mode, .fastDraft)
        XCTAssertEqual(next.context, [LiveTranslationContextPair(sourceText: "tôi khỏe.", translatedText: "我很好")])
    }

    func testLiveParagraphAccumulatorFastDraftUsesShortHardLimit() {
        var accumulator = LiveParagraphAccumulator()
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        accumulator.setMode(.fastDraft)
        let events = accumulator.append(
            sourceText: String(repeating: "a", count: 101),
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .keepDraft
        )

        guard case .finalized(let request) = events.first else {
            XCTFail("Expected fast draft hard limit to finalize the paragraph")
            return
        }
        XCTAssertEqual(request.currentText.count, 101)
        XCTAssertTrue(request.isFinal)
    }

    func testLiveTranslationQueueKeepsOnlyNewestParagraphVersion() async {
        let queue = LiveTranslationRequestQueue()
        let paragraphID = UUID()
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        await queue.enqueue(
            LiveContextualTranslationRequest(
                paragraphID: paragraphID,
                version: 1,
                currentText: "xin",
                context: [],
                sourceLanguage: source,
                targetLanguage: target,
                isFinal: false,
                mode: .normal
            )
        )
        await queue.enqueue(
            LiveContextualTranslationRequest(
                paragraphID: paragraphID,
                version: 2,
                currentText: "xin chào",
                context: [],
                sourceLanguage: source,
                targetLanguage: target,
                isFinal: false,
                mode: .normal
            )
        )
        await queue.enqueue(
            LiveContextualTranslationRequest(
                paragraphID: paragraphID,
                version: 3,
                currentText: "xin chào bạn",
                context: [],
                sourceLanguage: source,
                targetLanguage: target,
                isFinal: true,
                mode: .normal
            )
        )
        await queue.close()

        let next = await queue.next()
        XCTAssertEqual(next?.version, 3)
        XCTAssertEqual(next?.currentText, "xin chào bạn")
        let empty = await queue.next()
        XCTAssertNil(empty)
    }

    func testLiveParagraphCoordinatorRejectsStaleTranslationVersions() async {
        let coordinator = LiveParagraphCoordinator()
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        let first = await coordinator.appendSpeech(
            sourceText: "xin",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )[0]
        let second = await coordinator.appendSpeech(
            sourceText: "chào",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )[0]

        let acceptedFirst = await coordinator.acceptTranslation(
            request: first,
            translatedText: "你好",
            duration: 0.4
        )
        let acceptedSecond = await coordinator.acceptTranslation(
            request: second,
            translatedText: "你好",
            duration: 0.4
        )

        XCTAssertFalse(acceptedFirst)
        XCTAssertTrue(acceptedSecond)
    }

    func testLiveParagraphCoordinatorFinalizesSilenceWithoutPunctuation() async {
        let coordinator = LiveParagraphCoordinator()
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        let first = await coordinator.appendSpeech(
            sourceText: "Thì nó tăng bao nhiêu",
            endReason: .silence,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(first.count, 1)
        XCTAssertTrue(first[0].isFinal)
        let firstParagraphID = first[0].paragraphID

        let second = await coordinator.appendSpeech(
            sourceText: "Và đây là vấn đề",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(second.count, 1)
        XCTAssertFalse(second[0].isFinal)
        XCTAssertNotEqual(second[0].paragraphID, firstParagraphID)
        XCTAssertEqual(second[0].currentText, "Và đây là vấn đề")
    }

    func testLiveParagraphCoordinatorCanFinalizeCurrentParagraphAfterNoSpeechPause() async {
        let coordinator = LiveParagraphCoordinator()
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        let draft = await coordinator.appendSpeech(
            sourceText: "Thì nó tăng bao nhiêu",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(draft.count, 1)
        XCTAssertFalse(draft[0].isFinal)

        let boundary = await coordinator.finalizeCurrentParagraph(
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(boundary.count, 1)
        XCTAssertTrue(boundary[0].isFinal)
        XCTAssertEqual(boundary[0].paragraphID, draft[0].paragraphID)
        XCTAssertEqual(boundary[0].currentText, "Thì nó tăng bao nhiêu")

        let next = await coordinator.appendSpeech(
            sourceText: "Và đây là vấn đề",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(next.count, 1)
        XCTAssertNotEqual(next[0].paragraphID, draft[0].paragraphID)
        XCTAssertEqual(next[0].currentText, "Và đây là vấn đề")
    }

    func testLiveParagraphCoordinatorSkipsVeryShortFastDraftRequests() async {
        let coordinator = LiveParagraphCoordinator(
            slowThreshold: 1.0,
            recoveryThreshold: 0.5,
            minimumFastDraftCharacters: 8
        )
        let source = LanguageCatalog.language(for: "zh")
        let target = LanguageCatalog.language(for: "en")

        let first = await coordinator.appendSpeech(
            sourceText: "我们现在测试",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )[0]
        let _ = await coordinator.acceptTranslation(
            request: first,
            translatedText: "We are testing now",
            duration: 1.2
        )
        let second = await coordinator.appendSpeech(
            sourceText: "实时翻译",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )[0]
        let _ = await coordinator.acceptTranslation(
            request: second,
            translatedText: "live translation",
            duration: 1.3
        )
        let third = await coordinator.appendSpeech(
            sourceText: "性能",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )[0]
        let _ = await coordinator.acceptTranslation(
            request: third,
            translatedText: "performance",
            duration: 1.4
        )

        let oldParagraphFinal = await coordinator.appendSpeech(
            sourceText: "。",
            endReason: .silence,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(oldParagraphFinal.count, 1)
        XCTAssertTrue(oldParagraphFinal[0].isFinal)
        let _ = await coordinator.acceptTranslation(
            request: oldParagraphFinal[0],
            translatedText: "We are testing live translation performance.",
            duration: 1.2
        )

        let skippedDraft = await coordinator.appendSpeech(
            sourceText: "吗",
            endReason: .maxDuration,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertTrue(skippedDraft.isEmpty)

        let finalRequest = await coordinator.appendSpeech(
            sourceText: "？",
            endReason: .silence,
            sourceLanguage: source,
            targetLanguage: target
        )
        XCTAssertEqual(finalRequest.count, 1)
        XCTAssertTrue(finalRequest[0].isFinal)
    }

    func testLiveParagraphAccumulatorIgnoresSpeakerChanges() {
        var accumulator = LiveParagraphAccumulator()
        let source = LanguageCatalog.language(for: "vi")
        let target = LanguageCatalog.language(for: "zh")

        let firstEvents = accumulator.append(
            sourceText: "xin chào",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .keepDraft
        )
        guard case .updated(let first) = firstEvents.first else {
            XCTFail("Expected first speaker draft")
            return
        }
        accumulator.updateTranslation(
            paragraphID: first.paragraphID,
            version: first.version,
            translatedText: "你好",
            isFinal: false
        )

        let nextEvents = accumulator.append(
            sourceText: "tôi bắt đầu",
            sourceLanguage: source,
            targetLanguage: target,
            finalizePolicy: .keepDraft
        )

        XCTAssertEqual(nextEvents.count, 1)
        guard case .updated(let second) = nextEvents.first else {
            XCTFail("Expected speaker changes to stay in the same paragraph")
            return
        }
        XCTAssertEqual(second.paragraphID, first.paragraphID)
        XCTAssertEqual(second.currentText, "xin chào tôi bắt đầu")
        XCTAssertEqual(second.context, [])
    }

    func testLiveAudioReplayRecorderLoadsAndTrimsPCM() throws {
        let url = try writeReplayFixtureAudio(sampleRate: 16_000, seconds: 1.0)

        let samples = try LiveAudioReplayRecorder.load16kMonoPCM(from: url, maxDurationSeconds: 0.25)

        XCTAssertEqual(samples.count, 4_000)
        XCTAssertTrue(samples.contains { abs($0) > 0.001 })
    }

    @MainActor
    func testLiveAudioReplayRecorderEmitsBuffers() async throws {
        let url = try writeReplayFixtureAudio(sampleRate: 16_000, seconds: 0.1)
        let recorder = LiveAudioReplayRecorder(
            fileURL: url,
            playbackSpeed: 100,
            chunkSamples: 256,
            maxDurationSeconds: 0.1
        )
        let expectation = expectation(description: "Replay emits audio buffers")
        var emittedSamples = 0
        var didFulfill = false
        recorder.onAudioBufferAvailable = { buffer in
            emittedSamples += buffer.count
            if emittedSamples >= 512, !didFulfill {
                didFulfill = true
                expectation.fulfill()
            }
        }

        try recorder.startRecording()
        await fulfillment(of: [expectation], timeout: 1.0)
        recorder.stopRecording()

        XCTAssertGreaterThanOrEqual(emittedSamples, 512)
    }

    func testLiveTranslateAuditFinalizesQueuedAudioAndEvents() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorLiveAuditTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let audit = try LiveTranslateAuditSession(
            sourceLanguageCode: "vi",
            targetLanguageCode: "zh",
            rootDirectory: root
        )
        audit.appendAudio(Array(repeating: 0.125, count: 1_600))
        audit.recordEvent(
            type: "asr_final",
            paragraphID: UUID(),
            audioStartSeconds: 0,
            audioEndSeconds: 0.1,
            payload: ["text": "xin chao"]
        )
        audit.finalize()

        let audio = try AVAudioFile(
            forReading: audit.directoryURL.appendingPathComponent("raw-microphone.wav")
        )
        XCTAssertEqual(audio.length, 1_600)

        let eventLines = try String(
            contentsOf: audit.directoryURL.appendingPathComponent("phone-events.jsonl"),
            encoding: .utf8
        )
        .split(separator: "\n")
        XCTAssertEqual(eventLines.count, 2)

        let manifestData = try Data(
            contentsOf: audit.directoryURL.appendingPathComponent("session.json")
        )
        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
        )
        XCTAssertEqual(manifest["completionState"] as? String, "complete")
        let audioManifest = try XCTUnwrap(manifest["audio"] as? [String: Any])
        XCTAssertEqual((audioManifest["framesWritten"] as? NSNumber)?.intValue, 1_600)
        XCTAssertNotNil(audioManifest["captureSpanSeconds"])
        XCTAssertNotEqual(audioManifest["sha256"] as? String, "unknown")
        let eventManifest = try XCTUnwrap(manifest["events"] as? [String: Any])
        XCTAssertEqual((eventManifest["count"] as? NSNumber)?.intValue, 2)
        XCTAssertNotEqual(eventManifest["sha256"] as? String, "unknown")
    }

    @MainActor
    func testLiveTranslateStateTitlesCoverSessionFlow() {
        XCTAssertEqual(LiveTranslateState.preflight.title, "Checking setup")
        XCTAssertEqual(LiveTranslateState.drafting.title, "Listening")
        XCTAssertEqual(LiveTranslateState.translating.title, "Translating")
        XCTAssertEqual(LiveTranslateState.blocked.title, "Needs setup")
    }

    @MainActor
    func testLiveTranslateControllerStartMovesToListening() async {
        let suiteName = "VTranslatorTests.LiveTranslateStart.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()

        await waitUntil { controller.state == .listening }
        XCTAssertTrue(controller.isRunning)
        XCTAssertEqual(controller.state, .listening)
        XCTAssertEqual(recorder.startCount, 1)

        controller.stop()
    }

    @MainActor
    func testLiveTranslatePreflightBlockDoesNotAppendUtterance() {
        let suiteName = "VTranslatorTests.LiveTranslatePreflight.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let recorder = FakeLiveAudioRecorder()
        let issue = LiveTranslatePreflightIssue(
            kind: .missingTranslationModel,
            message: "Download Hy-MT3 before starting."
        )
        let controller = LiveTranslateController(
            pipeline: FakeLiveTranslationProcessor(),
            settings: AppSettings(defaults: defaults),
            recorder: recorder,
            preflightChecker: FakeLivePreflightChecker(issue: issue),
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()

        XCTAssertFalse(controller.isRunning)
        XCTAssertEqual(controller.state, .blocked)
        XCTAssertEqual(controller.blockingIssue, issue)
        XCTAssertTrue(controller.utterances.isEmpty)
        XCTAssertEqual(recorder.startCount, 0)
    }

    @MainActor
    func testLiveTranslateControllerProcessesSegmentAndReturnsToListening() async {
        let suiteName = "VTranslatorTests.LiveTranslateSegment.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.partnerLanguageCode = "en"
        settings.snapshot.primaryLanguageCode = "zh"
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        await waitUntil { controller.state == .drafting }
        XCTAssertEqual(controller.state, .drafting)
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.utterances.count == 1 }

        XCTAssertEqual(controller.utterances.first?.sourceText, "hello")
        XCTAssertEqual(controller.utterances.first?.translatedText, "hola")
        XCTAssertEqual(controller.utterances.first?.phase, .translated)
        XCTAssertEqual(controller.state, .listening)
        XCTAssertEqual(processor.processCount, 1)

        controller.stop()
    }

    @MainActor
    func testLiveTranslateClearHistoryKeepsSessionUpdating() async {
        let suiteName = "VTranslatorTests.LiveTranslateClear.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.partnerLanguageCode = "en"
        settings.snapshot.primaryLanguageCode = "zh"
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.recognizedTexts = ["first line", "second line"]
        processor.translatedTexts = ["第一行", "第二行"]
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.utterances.first?.translatedText == "第一行" }

        controller.clearHistory()
        XCTAssertTrue(controller.utterances.isEmpty)

        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.utterances.first?.translatedText == "第二行" }

        XCTAssertEqual(controller.utterances.count, 1)
        XCTAssertEqual(controller.utterances.first?.sourceText, "second line")
        controller.stop()
    }

    @MainActor
    func testLiveTranslateControllerDisplaysASRPartialBeforeFinalTranslation() async {
        let suiteName = "VTranslatorTests.LiveTranslatePartialASR.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.partnerLanguageCode = "en"
        settings.snapshot.primaryLanguageCode = "zh"
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.streamEventDelayNanoseconds = 100_000_000
        processor.streamEvents = [
            .partial(
                SpeechRecognitionResult(
                    text: "hel",
                    languageCode: "en",
                    provider: .mlxSpeech,
                    confidence: 0.7
                )
            ),
            .final(
                SpeechRecognitionResult(
                    text: "hello",
                    languageCode: "en",
                    provider: .mlxSpeech,
                    confidence: 0.9
                )
            )
        ]
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.utterances.first?.sourceText == "hel" }

        XCTAssertEqual(controller.utterances.first?.sourceText, "hel")
        XCTAssertEqual(controller.utterances.first?.phase, .draft)

        await waitUntil { controller.utterances.first?.translatedText == "hola" }

        XCTAssertEqual(controller.utterances.first?.sourceText, "hello")
        XCTAssertEqual(controller.utterances.first?.translatedText, "hola")
        XCTAssertEqual(processor.transcribeCount, 0)
        XCTAssertEqual(processor.streamSpeechCount, 1)

        controller.stop()
    }

    @MainActor
    func testLiveTranslateCaptionFallbackProcessesThreeSegments() async {
        let suiteName = "VTranslatorTests.LiveTranslateCaptionThreeSegments.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = true
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: noHeadphonesRoute
        )

        controller.start()
        for _ in 0..<3 {
            recorder.emit(testLiveSpeechChunk())
            recorder.emit(testLiveSilenceChunk())
        }
        await waitUntil { processor.translateLiveCount == 3 }

        XCTAssertEqual(processor.speakCount, 0)
        XCTAssertEqual(controller.utterances.count, 1)
        XCTAssertTrue(controller.isRunning)

        controller.stop()
    }

    @MainActor
    func testLiveTranslatePassesSlidingContextAfterNaturalParagraphFinalization() async {
        let suiteName = "VTranslatorTests.LiveTranslateContext.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.partnerLanguageCode = "en"
        settings.snapshot.primaryLanguageCode = "zh"
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.recognizedTexts = ["xin chào.", "tôi khỏe"]
        processor.translatedTexts = ["你好", "我很好"]
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: noHeadphonesRoute
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.translateLiveCount == 1 }
        recorder.emit(testLiveSpeechChunk(phase: 0.7))
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.translateLiveCount == 2 }

        XCTAssertEqual(processor.liveTranslationRequests.count, 2)
        XCTAssertEqual(processor.liveTranslationRequests[0].currentText, "xin chào.")
        XCTAssertTrue(processor.liveTranslationRequests[0].isFinal)
        XCTAssertEqual(processor.liveTranslationRequests[0].context, [])
        XCTAssertEqual(processor.liveTranslationRequests[1].currentText, "tôi khỏe")
        XCTAssertEqual(
            processor.liveTranslationRequests[1].context,
            [LiveTranslationContextPair(sourceText: "xin chào.", translatedText: "你好")]
        )
        XCTAssertEqual(controller.utterances.map(\.translatedText), ["你好", "我很好"])

        controller.stop()
    }

    @MainActor
    func testLiveTranslateMaxDurationUpdatesCurrentParagraphInsteadOfSplittingRows() async {
        let suiteName = "VTranslatorTests.LiveTranslateRollingParagraph.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.recognizedTexts = ["xin chào", "bạn khỏe không", "hôm nay tôi muốn hỏi"]
        processor.translatedTexts = ["你好", "你好，你好吗", "你好，你好吗，今天我想问"]
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: noHeadphonesRoute
        )

        controller.start()
        for _ in 0..<21 {
            recorder.emit(testLiveSpeechChunk())
        }
        await waitUntil { processor.translateLiveCount == 3 }

        XCTAssertEqual(controller.utterances.count, 1)
        XCTAssertEqual(controller.utterances.first?.sourceText, "xin chào bạn khỏe không hôm nay tôi muốn hỏi")
        XCTAssertEqual(controller.utterances.first?.translatedText, "你好，你好吗，今天我想问")
        XCTAssertEqual(processor.liveTranslationRequests.map(\.isFinal), [false, false, false])

        controller.stop()
    }

    @MainActor
    func testLiveTranslateCaptionFallbackNeverCallsAutomaticTTS() async {
        let suiteName = "VTranslatorTests.LiveTranslateCaptionOnly.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = true
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: noHeadphonesRoute
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.utterances.count == 1 }

        XCTAssertEqual(processor.speakCount, 0)
        XCTAssertEqual(controller.utterances.first?.phase, .translated)

        controller.stop()
    }

    @MainActor
    func testLiveTranslateHeadphoneModeSpeaksToHeadphones() async {
        let suiteName = "VTranslatorTests.LiveTranslateHeadphones.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = true
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: headphonesRoute
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.speakCount == 1 }

        XCTAssertEqual(controller.outputMode, .headphoneLive)
        XCTAssertEqual(processor.outputDestinations, [.headphonesPreferred])

        controller.stop()
    }

    @MainActor
    func testLiveTranslateHeadphoneModeKeepsProcessingWhileSpeaking() async {
        let suiteName = "VTranslatorTests.LiveTranslateHeadphoneCapture.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = true
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.finishSpeechImmediately = false
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: headphonesRoute
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.speakCount == 1 }
        XCTAssertNotEqual(controller.state, .speaking)
        recorder.emit(testLiveSpeechChunk(phase: 0.7))
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.processCount == 2 }

        XCTAssertEqual(recorder.stopCount, 0)
        XCTAssertEqual(processor.processCount, 2)
        XCTAssertEqual(controller.utterances.count, 1)

        controller.stop()
    }

    @MainActor
    func testLiveTranslateHeadphoneModeProcessesThreeSegmentsWhileSpeechCallbackIsDelayed() async {
        let suiteName = "VTranslatorTests.LiveTranslateHeadphoneThreeSegments.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = true
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.finishSpeechImmediately = false
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: headphonesRoute
        )

        controller.start()
        for _ in 0..<3 {
            recorder.emit(testLiveSpeechChunk())
            recorder.emit(testLiveSilenceChunk())
        }
        await waitUntil(timeoutNanoseconds: 2_000_000_000) { processor.translateLiveCount == 3 }

        XCTAssertEqual(processor.speakCount, 1)
        XCTAssertEqual(controller.utterances.count, 1)
        XCTAssertEqual(recorder.stopCount, 0)
        XCTAssertTrue(controller.isRunning)

        controller.stop()
    }

    @MainActor
    func testLiveTranslateAsrContinuesWhileTranslationIsSlow() async {
        let suiteName = "VTranslatorTests.LiveTranslateASRTranslationSplit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.translateDelayNanoseconds = 600_000_000
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: noHeadphonesRoute
        )

        controller.start()
        for _ in 0..<3 {
            recorder.emit(testLiveSpeechChunk())
            recorder.emit(testLiveSilenceChunk())
        }
        await waitUntil(timeoutNanoseconds: 300_000_000) { processor.transcribeCount == 3 }

        XCTAssertEqual(processor.transcribeCount, 3)
        XCTAssertLessThan(processor.translateLiveCount, 3)
        XCTAssertTrue(controller.isRunning)

        await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            controller.utterances.first?.sourceText == "hello hello hello"
        }
        await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            controller.utterances.first?.translatedText == "hola"
        }
        XCTAssertLessThanOrEqual(processor.translateLiveCount, 2)
        controller.stop()
    }

    @MainActor
    func testLiveTranslateHeadphoneModeSpeaksRollingMaxDurationSegments() async {
        let suiteName = "VTranslatorTests.LiveTranslateRollingSpeech.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = true
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.recognizedTexts = ["xin chào", "bạn khỏe không", "hôm nay tôi muốn hỏi"]
        processor.translatedTexts = ["你好", "你好，你好吗", "你好，你好吗，今天我想问"]
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: headphonesRoute
        )

        controller.start()
        for _ in 0..<24 {
            recorder.emit(testLiveSpeechChunk())
        }
        await waitUntil(timeoutNanoseconds: 2_000_000_000) { processor.translateLiveCount == 3 }
        await waitUntil(timeoutNanoseconds: 2_000_000_000) {
            processor.spokenTexts.contains { $0.contains("今天我想问") }
        }

        XCTAssertEqual(processor.translateLiveCount, 3)
        XCTAssertGreaterThanOrEqual(processor.speakCount, 1)
        XCTAssertTrue(processor.spokenTexts.contains { $0.contains("今天我想问") })
        XCTAssertEqual(controller.utterances.count, 1)
        XCTAssertEqual(controller.utterances.first?.translatedText, "你好，你好吗，今天我想问")

        controller.stop()
    }

    @MainActor
    func testLiveTranslateControllerKeepsProcessingStatusWhileQueueBuilds() async {
        let suiteName = "VTranslatorTests.LiveTranslateQueue.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.delayNanoseconds = 250_000_000
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.state == .translating }
        recorder.emit(testLiveSpeechChunk(phase: 0.7))
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.debugSnapshot.pendingSegmentCount == 1 }

        XCTAssertEqual(controller.state, .translating)
        XCTAssertEqual(controller.debugSnapshot.pendingSegmentCount, 1)

        await waitUntil(timeoutNanoseconds: 1_000_000_000) { processor.translateLiveCount == 2 }
        XCTAssertEqual(controller.utterances.count, 1)
        controller.stop()
    }

    @MainActor
    func testLiveTranslateControllerRecoversAfterRecoverableSegmentFailureWithoutErrorCard() async {
        let suiteName = "VTranslatorTests.LiveTranslateRecovery.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.error = VTranslatorError.operationFailed("Temporary ASR failure.")
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.state == .listening && processor.processCount == 1 }

        XCTAssertTrue(controller.isRunning)
        XCTAssertEqual(processor.processCount, 1)
        XCTAssertTrue(controller.utterances.isEmpty)
        XCTAssertEqual(controller.recoverableNotice, "Temporary ASR failure.")
        XCTAssertEqual(controller.state, .listening)

        controller.stop()
    }

    @MainActor
    func testLiveTranslateKeepsListeningAfterAppleSpeechOfflineUnavailable() async {
        let suiteName = "VTranslatorTests.LiveTranslateAppleSpeechFallback.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.transcribeErrors = [
            VTranslatorError.backendUnavailable("Apple Speech offline recognition is not available for vi-VN.")
        ]
        processor.recognizedTexts = ["", "xin chào"]
        processor.translatedTexts = ["你好"]
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory,
            routeStatusProvider: noHeadphonesRoute
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.transcribeCount == 1 && controller.state == .listening }

        XCTAssertTrue(controller.isRunning)
        XCTAssertEqual(recorder.stopCount, 0)

        recorder.emit(testLiveSpeechChunk(phase: 0.7))
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.translateLiveCount == 1 }

        XCTAssertTrue(controller.isRunning)
        XCTAssertEqual(controller.utterances.first?.sourceText, "xin chào")
        XCTAssertEqual(controller.utterances.first?.translatedText, "你好")

        controller.stop()
    }

    @MainActor
    func testLiveTranslateControllerSkipsNoSpeechFailuresWithoutRetryCards() async {
        let suiteName = "VTranslatorTests.LiveTranslateNoSpeech.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.error = VTranslatorError.noSpeechDetected
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.state == .listening && processor.processCount == 1 }

        XCTAssertTrue(controller.isRunning)
        XCTAssertEqual(controller.utterances.count, 0)
        XCTAssertNil(controller.recoverableNotice)
        XCTAssertEqual(controller.state, .listening)

        controller.stop()
    }

    func testLiveTranslateDefaultSegmenterUsesRealtimeRollingChunks() {
        let segmenter = LiveTranslateController.makeSegmenter(settings: .defaultValue)

        XCTAssertEqual(segmenter.minimumSpeechSamples, 6_400)
        XCTAssertEqual(segmenter.firstMaxSegmentSamples, 25_600)
        XCTAssertEqual(segmenter.maxSegmentSamples, 64_000)
    }

    func testLiveTranslateDefaultSegmenterSubmitsWhileSpeechContinues() {
        var segmenter = LiveTranslateController.makeSegmenter(settings: .defaultValue)
        var emitted: LiveSpeechSegment?

        for _ in 0..<5 where emitted == nil {
            emitted = segmenter.consume(Array(repeating: Float(0.03), count: 8_000))
        }

        XCTAssertEqual(emitted?.endReason, .maxDuration)
        XCTAssertGreaterThanOrEqual(emitted?.voicedSamples ?? 0, 38_400)
    }

    func testLiveTranslateDefaultSegmenterKeepsLongerRollingChunksAfterFirstSegment() {
        var segmenter = LiveTranslateController.makeSegmenter(settings: .defaultValue)

        var first: LiveSpeechSegment?
        for _ in 0..<5 where first == nil {
            first = segmenter.consume(Array(repeating: Float(0.03), count: 8_000))
        }
        XCTAssertEqual(first?.endReason, .maxDuration)

        var second: LiveSpeechSegment?
        for _ in 0..<8 where second == nil {
            second = segmenter.consume(Array(repeating: Float(0.03), count: 8_000))
        }

        XCTAssertEqual(second?.endReason, .maxDuration)
        XCTAssertGreaterThanOrEqual(second?.voicedSamples ?? 0, 64_000)
    }

    @MainActor
    func testLiveTranslateNoSpeechDoesNotClearExistingTranslation() async {
        let suiteName = "VTranslatorTests.LiveTranslateNoSpeechKeepsTranslation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.recognizedTexts = ["xin chào"]
        processor.translatedTexts = ["你好"]
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.utterances.first?.translatedText == "你好" }

        processor.transcribeErrors = [VTranslatorError.noSpeechDetected]
        recorder.emit(testLiveSpeechChunk(phase: 0.7))
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.transcribeCount == 2 && controller.state == .listening }

        XCTAssertEqual(controller.utterances.count, 1)
        XCTAssertEqual(controller.utterances.first?.sourceText, "xin chào")
        XCTAssertEqual(controller.utterances.first?.translatedText, "你好")
        XCTAssertNil(controller.recoverableNotice)

        controller.stop()
    }

    @MainActor
    func testLiveTranslateControllerStopsAfterUnsupportedLanguagePair() async {
        let suiteName = "VTranslatorTests.LiveTranslateFatal.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        processor.error = VTranslatorError.unsupportedLanguagePair("Chinese", "Vietnamese")
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { !controller.isRunning }
        recorder.emit(testLiveSpeechChunk(phase: 0.7))
        recorder.emit(testLiveSilenceChunk())

        XCTAssertFalse(controller.isRunning)
        XCTAssertEqual(controller.state, .blocked)
        XCTAssertEqual(controller.debugSnapshot.pendingSegmentCount, 0)
        XCTAssertEqual(controller.utterances.count, 1)
        XCTAssertEqual(processor.processCount, 1)
        XCTAssertEqual(controller.utterances.first?.phase, .failed(.blocking))
        XCTAssertEqual(controller.blockingIssue?.message, "Chinese to Vietnamese is not supported by the selected backend.")
    }

    @MainActor
    func testLiveTranslateConsecutiveSegmentsStayPartnerToPrimary() async {
        let suiteName = "VTranslatorTests.LiveTranslateOneWay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.partnerLanguageCode = "vi"
        settings.snapshot.primaryLanguageCode = "zh"
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let processor = FakeLiveTranslationProcessor()
        let controller = LiveTranslateController(
            pipeline: processor,
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveSegmenterFactory
        )

        controller.start()
        recorder.emit(testLiveSpeechChunk())
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { controller.utterances.count == 1 }
        recorder.emit(testLiveSpeechChunk(phase: 0.7))
        recorder.emit(testLiveSilenceChunk())
        await waitUntil { processor.transcribeCount == 2 }

        XCTAssertEqual(processor.sourceCodes, ["vi", "vi"])
        XCTAssertEqual(processor.targetCodes, ["zh", "zh"])
        XCTAssertEqual(controller.utterances.count, 1)

        controller.stop()
    }

    @MainActor
    func testLiveTranslateControllerLeavesSpeakerIdentityUnset() async {
        let suiteName = "VTranslatorTests.LiveTranslateSpeakers.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.snapshot.partnerLanguageCode = "en"
        settings.snapshot.primaryLanguageCode = "zh"
        settings.snapshot.autoSpeakTranslations = false
        let recorder = FakeLiveAudioRecorder()
        let controller = LiveTranslateController(
            pipeline: FakeLiveTranslationProcessor(),
            settings: settings,
            recorder: recorder,
            segmenterFactory: testLiveDiarizerSegmenterFactory
        )

        controller.start()
        recorder.emit(syntheticSpeakerAudio(fundamental: 150, phase: 0, sampleRate: 16_000, duration: 0.45))
        recorder.emit(Array(repeating: Float(0), count: 1_600))
        await waitUntil { controller.utterances.count == 1 }
        recorder.emit(syntheticSpeakerAudio(fundamental: 320, phase: 0.2, sampleRate: 16_000, duration: 0.45))
        recorder.emit(Array(repeating: Float(0), count: 1_600))
        await waitUntil { controller.utterances.first?.sourceText.contains("hello hello") == true }

        XCTAssertEqual(controller.utterances.count, 1)

        controller.stop()
    }

    @MainActor
    func testSpeakerLimiterAndRouting() async throws {
        let session = AVAudioSession.sharedInstance()
        defer { AudioRouteManager.deactivateSession(force: true) }
        try session.setCategory(.playAndRecord, mode: .measurement)
        let route = AudioRouteManager.prepareForPlayback(destination: .speaker)
        XCTAssertNil(route.warning)
        XCTAssertEqual(session.mode, .default)
        XCTAssertTrue(session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker })

        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        let limiter = try XCTUnwrap(MLXAudioCore.AudioPlayer.speechLimiter(gainDB: 8))
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        engine.attach(node)
        engine.attach(limiter)
        engine.connect(node, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24_576))
        input.frameLength = input.frameCapacity
        let samples = try XCTUnwrap(input.floatChannelData?[0])
        for i in 0..<Int(input.frameLength) {
            let level: Float = i < 12_288 ? 0.1 : 0.95
            samples[i] = level * sin(Float(i) * 0.1)
        }
        try engine.start()
        defer { engine.stop() }
        node.scheduleBuffer(input, completionHandler: nil)
        node.play()
        let output = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        var peaks = [Float]()
        for _ in 0..<26 {
            let status = try engine.renderOffline(1024, to: output)
            XCTAssertEqual(status, .success)
            let channel = try XCTUnwrap(output.floatChannelData?[0])
            peaks.append(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)).map(abs).max() ?? 0)
        }
        XCTAssertEqual(peaks[6], 0.251, accuracy: 0.01)
        XCTAssertGreaterThan(peaks[20], 0.9)
        XCTAssertLessThanOrEqual(peaks.max() ?? 2, 1.0001)

        // Exercise the physical graph and its completion without emitting a test tone.
        engine.stop()
        let player = MLXAudioCore.AudioPlayer()
        player.builtInSpeakerGainDB = 8
        defer { player.stop() }
        var drained = false
        player.onDidFinishStreaming = { drained = true }
        player.play(samples: Array(repeating: 0, count: 4410), sampleRate: 22_050)
        for _ in 0..<40 where !drained { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(drained)

        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        silence.frameLength = silence.frameCapacity
        silence.floatChannelData?[0].update(repeating: 0, count: Int(silence.frameLength))
        drained = false
        player.play(stream: AsyncThrowingStream { continuation in
            continuation.yield(silence)
            continuation.finish()
        })
        for _ in 0..<40 where !drained { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(drained)
    }

    func testAudioRouteManagerRecognizesHeadphonePorts() {
        XCTAssertTrue(AudioRouteManager.hasHeadphoneOutput(portType: "Headphones"))
        XCTAssertTrue(AudioRouteManager.hasHeadphoneOutput(portType: "BluetoothA2DPOutput"))
        XCTAssertFalse(AudioRouteManager.hasHeadphoneOutput(portType: "Speaker"))
    }

    func testAudioRouteManagerKeepsCompatibleTurnBasedRecordingCategory() {
        XCTAssertFalse(
            AudioRouteManager.requiresRecordingCategoryChange(
                category: .playAndRecord,
                mode: .measurement
            )
        )
        XCTAssertFalse(
            AudioRouteManager.requiresRecordingCategoryChange(
                category: .playAndRecord,
                mode: .default
            )
        )
        XCTAssertTrue(
            AudioRouteManager.requiresRecordingCategoryChange(
                category: .playback,
                mode: .spokenAudio
            )
        )
    }

    func testBundledEndToEndAudioLoadsAs16kMonoPCM() throws {
        let samples = try BundledEndToEndAudio.load16kMonoPCM()

        XCTAssertGreaterThan(samples.count, 16_000)
        XCTAssertTrue(samples.contains { abs($0) > 0.001 })
    }

    func testBundledVietnameseASRAudioLoadsAs16kMonoPCM() throws {
        let samples = try BundledEndToEndAudio.loadVietnameseASR16kMonoPCM()

        XCTAssertGreaterThan(samples.count, 16_000)
        XCTAssertTrue(samples.contains { abs($0) > 0.001 })
        XCTAssertTrue(BundledEndToEndAudio.vietnameseASRReferenceText().contains("tiếng Việt"))
    }

    func testBundledChineseASRAudioLoadsAs16kMonoPCM() throws {
        let samples = try BundledEndToEndAudio.loadChineseASR16kMonoPCM()

        XCTAssertGreaterThan(samples.count, 16_000)
        XCTAssertTrue(samples.contains { abs($0) > 0.001 })
        XCTAssertTrue(BundledEndToEndAudio.chineseASRReferenceText().contains("中文"))
    }

    func testTranscriptAccuracyUsesWordDistance() {
        let reference = BundledEndToEndAudio.vietnameseASRReferenceText()

        XCTAssertEqual(ModelEndToEndTester.transcriptAccuracy(reference, reference: reference), 1.0, accuracy: 0.0001)
        XCTAssertLessThan(ModelEndToEndTester.transcriptAccuracy("xin chào", reference: reference), 0.5)
        XCTAssertEqual(
            ModelEndToEndTester.asrRecognitionSeconds(from: [
                .init(name: "Load ASR", seconds: 1.0),
                .init(name: "ASR", seconds: 0.3)
            ]),
            0.3
        )
    }

    func testEndToEndTestUsesEnglishAudioAndCurrentCounterpartTarget() {
        let english = LanguageCatalog.language(for: "en")
        let vietnamese = LanguageCatalog.language(for: "vi")
        let chinese = LanguageCatalog.language(for: "zh")

        XCTAssertEqual(ModelEndToEndTester.testSourceLanguage().code, "en")
        XCTAssertEqual(ModelEndToEndTester.testTargetLanguage(primary: english, partner: vietnamese).code, "vi")
        XCTAssertEqual(ModelEndToEndTester.testTargetLanguage(primary: chinese, partner: english).code, "zh")
    }

    private func sampleStepReport(
        candidate: ModelEndToEndStepCandidate,
        sample: ModelEndToEndStepSample? = nil,
        totalSeconds: Double,
        qualityScore: Double? = nil,
        timings: [ModelEndToEndStageTiming] = []
    ) -> ModelEndToEndStepReport {
        ModelEndToEndStepReport(
            candidate: candidate,
            sample: sample,
            provider: nil,
            outputPreview: nil,
            referenceText: sample?.referenceText,
            qualityScore: qualityScore,
            qualitySummary: nil,
            audioFrameCount: nil,
            audioDurationSeconds: nil,
            audioPreviewURL: nil,
            totalSeconds: totalSeconds,
            timings: timings,
            errorMessage: nil
        )
    }

    private func appleSpeechStepCandidate() -> ModelEndToEndStepCandidate {
        let asr = ModelEndToEndASRCandidate(backend: .appleSpeech, model: nil)
        return ModelEndToEndStepCandidate(
            kind: .asr,
            id: "asr.\(asr.id)",
            title: asr.title,
            engine: asr.backend.title,
            modelName: asr.modelName,
            asr: asr,
            translation: nil,
            voice: nil
        )
    }

    @MainActor
    func testRemovedTTSModelsAreNotVisible() {
        XCTAssertFalse(ModelManager.ttsModels.contains { $0.repo == "mlx-community/MOSS-TTS-Nano-100M" })
        XCTAssertFalse(ModelManager.ttsModels.contains { $0.repo == "moonshine-ai/tts" })
        XCTAssertFalse(ModelManager.ttsModels.contains { $0.repo == "mlboydaisuke/Audio8-TTS-Preview-0.6b-CoreAI" })
        XCTAssertEqual(
            ModelManager.ttsModels.map(\.repo),
            [
                ModelManager.piperTTSPackRepo,
                ModelManager.metaMMSTTSRepo
            ]
        )
    }

    @MainActor
    func testPiperTTSSmokeWhenEnabled() async throws {
        let packPath = ProcessInfo.processInfo.environment["PIPER_TTS_PACK_PATH"] ?? "/tmp/VTranslator-Piper-TTS-Int8"
        let packURL = URL(fileURLWithPath: packPath, isDirectory: true)
        let shouldRunSmoke = ProcessInfo.processInfo.environment["RUN_PIPER_TTS_SMOKE"] == "1"
            || FileManager.default.fileExists(atPath: packURL.appendingPathComponent("vtranslator-manifest.json").path)
        guard shouldRunSmoke else {
            throw XCTSkip("Set RUN_PIPER_TTS_SMOKE=1 and PIPER_TTS_PACK_PATH to generate with Piper in the simulator.")
        }

        XCTAssertTrue(PiperVoiceCatalog.hasReadyVoice(root: packURL))

        let service = TTSService()
        let samples = [
            ("Hello.", "en-US"),
            ("Xin chào.", "vi-VN"),
            ("你好 VTranslator，这是中文语音测试。", "zh-CN")
        ]
        for (text, languageCode) in samples {
            do {
                let frames = try await service.generatePiperAudioFramesForValidation(
                    text: text,
                    languageCode: languageCode,
                    modelDirectory: packURL
                )

                XCTAssertGreaterThan(frames, 0, languageCode)
            } catch {
                XCTFail("\(languageCode): \(error)")
            }
        }
    }

    @MainActor
    func testTTSModelComparisonBenchmarkWhenEnabled() async throws {
        let markerPath = "/tmp/VTranslatorRunTTSBenchmark"
        let shouldRun = ProcessInfo.processInfo.environment["RUN_TTS_MODEL_BENCHMARK"] == "1"
            || FileManager.default.fileExists(atPath: markerPath)
        guard shouldRun else {
            throw XCTSkip("Set RUN_TTS_MODEL_BENCHMARK=1 to compare Piper and Apple TTS generation.")
        }

        let suiteName = "VTranslatorTests.TTSBenchmark.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ModelManager(defaults: defaults)
        await manager.refreshCacheState()

        let piperModel = try XCTUnwrap(ModelManager.ttsModels.first { EngineCapabilityMatrix.isPiperTTS(repo: $0.repo) })
        let piperPackPath = ProcessInfo.processInfo.environment["PIPER_TTS_PACK_PATH"] ?? "/tmp/VTranslator-Piper-TTS-Int8"
        let piperPackURL = URL(fileURLWithPath: piperPackPath, isDirectory: true)
        let piperDirectory: URL
        if PiperVoiceCatalog.hasReadyVoice(root: piperPackURL) {
            piperDirectory = piperPackURL
        } else {
            await manager.changeTTSModel(to: piperModel)
            try Self.requireReady(manager.ttsState, name: piperModel.name)
            piperDirectory = manager.ttsModelDirectory(for: piperModel)
        }

        let service = TTSService()
        let cases: [TTSBenchmarkCase] = [
            .init(languageCode: "en-US", text: "Hello, this is a speech generation benchmark."),
            .init(languageCode: "zh-CN", text: "你好，这是中文语音生成测试。"),
            .init(languageCode: "vi-VN", text: "Xin chào, đây là bài kiểm tra giọng nói tiếng Việt."),
            .init(languageCode: "ja-JP", text: "こんにちは、これは音声生成のテストです。"),
            .init(languageCode: "es-ES", text: "Hola, esta es una prueba de generación de voz."),
            .init(languageCode: "fr-FR", text: "Bonjour, ceci est un test de génération vocale."),
            .init(languageCode: "de-DE", text: "Guten Tag, dies ist ein Test der Spracherzeugung."),
            .init(languageCode: "ar-SA", text: "مرحبا، هذا اختبار لتوليد الصوت."),
            .init(languageCode: "ru-RU", text: "Здравствуйте, это тест генерации речи."),
            .init(languageCode: "tr-TR", text: "Merhaba, bu bir konuşma üretimi testidir.")
        ]

        var results: [TTSBenchmarkResult] = []
        var warmupSeconds: [String: Double] = [:]
        if let piperWarmup = cases.first(where: { EngineCapabilityMatrix.supportsPiperTTS(languageCode: $0.languageCode) }) {
            warmupSeconds[piperModel.name] = await Self.warmup {
                try await service.generatePiperAudioFramesForValidation(
                    text: piperWarmup.text,
                    languageCode: piperWarmup.languageCode,
                    modelDirectory: piperDirectory
                )
            }
        }
        if let appleWarmup = cases.first {
            warmupSeconds["Apple TTS"] = await Self.warmup {
                try await TTSService.generateSystemAudioFramesForValidation(
                    text: appleWarmup.text,
                    languageCode: appleWarmup.languageCode,
                    rate: 0.50,
                    pitch: 1.0
                )
            }
        }

        for benchmarkCase in cases {
            results.append(
                await Self.measureTTSCase(
                    modelName: piperModel.name,
                    repo: piperModel.repo,
                    languageCode: benchmarkCase.languageCode,
                    text: benchmarkCase.text,
                    supported: EngineCapabilityMatrix.supportsPiperTTS(languageCode: benchmarkCase.languageCode)
                ) {
                    try await service.generatePiperAudioFramesForValidation(
                        text: benchmarkCase.text,
                        languageCode: benchmarkCase.languageCode,
                        modelDirectory: piperDirectory
                    )
                }
            )

            results.append(
                await Self.measureTTSCase(
                    modelName: "Apple TTS",
                    repo: "apple/system-tts",
                    languageCode: benchmarkCase.languageCode,
                    text: benchmarkCase.text,
                    supported: true
                ) {
                    try await TTSService.generateSystemAudioFramesForValidation(
                        text: benchmarkCase.text,
                        languageCode: benchmarkCase.languageCode,
                        rate: 0.50,
                        pitch: 1.0
                    )
                }
            )
        }

        let output = TTSBenchmarkOutput(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            note: "Automatic score is generation validity only: language supported, non-empty audio, and enough frames. It does not replace human listening quality.",
            piperDirectoryPath: piperDirectory.path,
            warmupSeconds: warmupSeconds,
            results: results
        )
        let outputPath = ProcessInfo.processInfo.environment["TTS_MODEL_BENCHMARK_OUTPUT"]
            ?? "/tmp/vtranslator-tts-model-comparison.json"
        let outputURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let reportData = try encoder.encode(output)
        try reportData.write(to: outputURL, options: .atomic)

        if let report = String(data: reportData, encoding: .utf8) {
            let attachment = XCTAttachment(string: report)
            attachment.name = "vtranslator-tts-model-comparison.json"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        print("TTS_MODEL_BENCHMARK_REPORT path=\(outputURL.path)")
        XCTAssertTrue(results.contains { $0.modelName == piperModel.name && $0.success })
    }

    @MainActor
    func testTTSGenerationBenchmarkReportEncodesTimingBreakdown() throws {
        let result = TTSGenerationBenchmarkResult(
            backend: "piper",
            provider: .piperTTS,
            modelName: "Piper TTS Pack",
            modelRepo: ModelManager.piperTTSPackRepo,
            languageCode: "zh",
            voiceID: "zh_CN-xiao_ya-medium-int8",
            iteration: 1,
            runType: "warm",
            textCharacters: 8,
            success: true,
            frames: 22_050,
            sampleRate: 22_050,
            audioDurationSeconds: 1.0,
            firstChunkSeconds: 0.05,
            nativeGenerationSeconds: 0.2,
            wavPackagingSeconds: 0,
            totalSeconds: 0.21,
            realTimeFactor: 0.2,
            residentMemoryBeforeBytes: 100_000_000,
            residentMemoryAfterBytes: 125_000_000,
            residentMemoryDeltaBytes: 25_000_000,
            physicalMemoryBeforeBytes: 90_000_000,
            physicalMemoryAfterBytes: 120_000_000,
            physicalMemoryDeltaBytes: 30_000_000,
            error: nil
        )
        let report = TTSGenerationBenchmarkReport(
            generatedAt: "2026-05-29T00:00:00Z",
            iterations: 2,
            languageCodes: ["zh"],
            results: [result]
        )

        let data = try JSONEncoder().encode(report)
        let decoded = try JSONDecoder().decode(TTSGenerationBenchmarkReport.self, from: data)

        XCTAssertEqual(decoded.results.first?.nativeGenerationSeconds, 0.2)
        XCTAssertEqual(decoded.results.first?.wavPackagingSeconds, 0)
        XCTAssertEqual(decoded.results.first?.residentMemoryDeltaBytes, 25_000_000)
        XCTAssertEqual(decoded.results.first?.physicalMemoryDeltaBytes, 30_000_000)

        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tts-generation-benchmark-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: outputDirectory) }

        let output = try TTSGenerationBenchmarkRunner.writeReports(report, outputDirectory: outputDirectory)
        let markdown = try String(contentsOf: output.markdown, encoding: .utf8)
        XCTAssertTrue(markdown.contains("119.2 MB"))
        XCTAssertTrue(markdown.contains("+23.8 MB"))
        XCTAssertTrue(markdown.contains("114.4 MB"))
        XCTAssertTrue(markdown.contains("+28.6 MB"))
    }

    func testScreenCaptionHistoryDeduplicatesCachedIdentitiesAndKeepsNewestFirst() {
        let rows = (0..<14).map {
            ScreenTranslationCaption(sourceText: String($0), translatedText: "译文",
                                     sourceLanguageCode: "en", targetLanguageCode: "zh", provider: .mlxLLM)
        }
        let captions = ScreenTranslationCaption.latest([rows[2], rows[2], rows[0]], keeping: rows)
        XCTAssertEqual(captions.count, 12)
        XCTAssertEqual(captions.prefix(3).map(\.id), [rows[2].id, rows[0].id, rows[1].id])
        XCTAssertEqual(Set(captions.map(\.id)).count, 12)
    }

    func testTranslationBatchReordersOnlyCompleteResults() throws {
        XCTAssertEqual(try TranslationBatch.orderedTexts([("1", "乙"), ("0", "甲")], count: 2), ["甲", "乙"])
        XCTAssertThrowsError(try TranslationBatch.orderedTexts([("0", "甲"), ("0", "乙")], count: 2))
        XCTAssertThrowsError(try TranslationBatch.orderedTexts([("1", "乙")], count: 2))
        XCTAssertThrowsError(try TranslationBatch.orderedTexts([(nil, "乙")], count: 1))
        XCTAssertThrowsError(try TranslationBatch.orderedTexts([("2", "乙")], count: 1))
        XCTAssertThrowsError(try TranslationBatch.orderedTexts([("0", " \n")], count: 1))
    }

    func testModelCacheRejectsNonRelativeFileNames() throws {
        let base = FileManager.default.temporaryDirectory
        for path in ["", "/absolute", "../outside", "folder/../file", ".", "dir//file", "dir\\file", "bad\0name"] {
            XCTAssertThrowsError(try ModelManager.cacheFileURL(for: path, in: base), path)
        }
        XCTAssertEqual(try ModelManager.cacheFileURL(for: "voice/model 1.onnx", in: base).path,
                       base.appendingPathComponent("voice/model 1.onnx").path)
    }

    @MainActor
    func testModelCacheRejectsTruncatedWeightOnRepeatedRefresh() async throws {
        let suite = "Truncated.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let manager = ModelManager(defaults: defaults, modelRootDirectory: root)
        try writeMinimalQwen3ASRCache(for: manager)
        let model = ModelManager.qwen3ASRGGUFModel
        let selected = manager.selectedWhisperModel
        manager.whisperState = .downloading(progress: 0.25, speedMBs: 1)
        await manager.ensureSpeechModel(model)
        XCTAssertEqual(manager.selectedWhisperModel, selected)
        XCTAssertEqual(manager.whisperState, .ready)
        XCTAssertEqual(manager.downloadStates[model.repo], .ready)
        XCTAssertTrue(manager.downloadedModels.contains(model.repo))
        manager.whisperState = .unloaded
        let weight = manager.speechModelDirectory(for: model).appendingPathComponent("qwen3-asr-0.6b-q4_k.gguf")
        try Data([1]).write(to: weight)
        for _ in 0..<2 {
            await manager.refreshCacheState()
            XCTAssertFalse(manager.isSpeechModelReady(model))
            XCTAssertFalse(manager.downloadedModels.contains(model.repo))
            XCTAssertNil(manager.downloadStates[model.repo])
        }
    }

    @MainActor
    func testModelRefreshPreservesSharedDownloadUntilLastConsumerCancels() async {
        let pool = ModelDownloadPool()
        var starts = 0
        var cancellations = 0
        let (gate, finish) = AsyncStream<Void>.makeStream()
        defer { finish.finish() }
        func request() -> Task<Void, Never> {
            Task { @MainActor in
                await pool.run("speech", onLastCancellation: { cancellations += 1 }) {
                    starts += 1
                    for await _ in gate {}
                }
            }
        }
        let first = request()
        let second = request()
        for _ in 0..<1000 {
            if pool.waiterCount(for: "speech") == 2 && starts == 1 { break }
            await Task.yield()
        }
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(pool.waiterCount(for: "speech"), 2)
        first.cancel()
        await first.value
        XCTAssertEqual(cancellations, 0)
        XCTAssertEqual(pool.waiterCount(for: "speech"), 1)
        second.cancel()
        await second.value
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(pool.waiterCount(for: "speech"), 0)
        await pool.run("speech", onLastCancellation: { XCTFail() }) { starts += 1 }
        XCTAssertEqual(starts, 2)
    }

    @MainActor
    func testModelRefreshPreservesDownloadProgressAndSkipsUnchangedPublications() async throws {
        let suite = "Refresh.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let manager = ModelManager(defaults: defaults, modelRootDirectory: root)
        try writeMinimalQwen3ASRCache(for: manager)
        await manager.refreshCacheState()
        XCTAssertTrue(manager.downloadedModels.contains(ModelManager.qwen3ASRGGUFRepo))
        manager.translationState = .downloading(progress: 0.4, speedMBs: 2)
        var changes = 0
        let observation = manager.objectWillChange.sink { changes += 1 }
        await manager.refreshCacheState()
        XCTAssertEqual(manager.translationState, .downloading(progress: 0.4, speedMBs: 2))
        XCTAssertEqual(changes, 0)
        let file = manager.speechModelDirectory(for: ModelManager.qwen3ASRGGUFModel)
            .appendingPathComponent("qwen3-asr-0.6b-q4_k.gguf")
        try Data("VT".utf8).write(to: file)
        await manager.refreshCacheState()
        XCTAssertFalse(manager.downloadedModels.contains(ModelManager.qwen3ASRGGUFRepo))
        XCTAssertEqual(manager.whisperState, .unloaded)
        withExtendedLifetime(observation) {}
    }

    func testModelManifestRoundTrip() throws {
        let manifest = ModelCacheManifest(
            repo: "mlx-community/example",
            downloadedAt: Date(timeIntervalSince1970: 1_800_000_001),
            files: [
                .init(path: "config.json", bytes: 512),
                .init(path: "model.safetensors", bytes: 1_024)
            ]
        )

        let data = try JSONEncoder().encode(manifest)
        let decoded = try JSONDecoder().decode(ModelCacheManifest.self, from: data)

        XCTAssertEqual(decoded, manifest)
    }

    func testModelManifestDecodesISODateFromSideloadedCache() throws {
        let data = """
        {
          "repo": "mlx-community/Fun-ASR-MLT-Nano-2512-4bit",
          "downloadedAt": "2026-05-26T16:11:04.284Z",
          "files": [
            { "path": "config.json", "bytes": 977 },
            { "path": "model.safetensors", "bytes": 1319780726 }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ModelCacheManifest.self, from: data)

        XCTAssertEqual(decoded.repo, "mlx-community/Fun-ASR-MLT-Nano-2512-4bit")
        XCTAssertEqual(decoded.files.count, 2)
        XCTAssertEqual(decoded.files[1].path, "model.safetensors")
        XCTAssertEqual(decoded.files[1].bytes, 1_319_780_726)
    }

    @MainActor
    func testSenseVoicePlaceholderCacheIsNotReady() throws {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests.Models.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let manager = ModelManager(defaults: defaults, modelRootDirectory: modelRoot)
        try? FileManager.default.removeItem(at: manager.modelRootDirectory)

        let root = manager.speechModelDirectory(for: ModelManager.qwen3ASRGGUFModel)
        let paths = [
            "qwen3-asr-0.6b-q4_k.gguf"
        ]
        try writePlaceholderCache(root: root, repo: ModelManager.qwen3ASRGGUFRepo, paths: paths)

        XCTAssertFalse(manager.isSpeechModelReady(ModelManager.qwen3ASRGGUFModel))
    }

    @MainActor
    func testHyMT2PlaceholderCacheIsNotReadyAfterRefresh() async throws {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(ModelManager.hyMT3Repo, forKey: "VTranslator.SelectedTranslationModel.v1")
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests.Models.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let manager = ModelManager(defaults: defaults, modelRootDirectory: modelRoot)
        try? FileManager.default.removeItem(at: manager.modelRootDirectory)

        let paths = [
            "config.json",
            "model.safetensors",
            "model.safetensors.index.json",
            "tokenizer.json",
            "tokenizer_config.json"
        ]
        try writePlaceholderCache(root: manager.selectedTranslationModelDirectory, repo: ModelManager.hyMT3Repo, paths: paths)

        await manager.refreshCacheState()

        XCTAssertEqual(manager.translationState, .unloaded)
        XCTAssertFalse(manager.downloadedModels.contains(ModelManager.hyMT3Repo))
    }

    @MainActor
    func testQwen3ASRCacheCanBeReady() throws {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests.Models.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let manager = ModelManager(defaults: defaults, modelRootDirectory: modelRoot)
        try? FileManager.default.removeItem(at: manager.modelRootDirectory)

        try writeMinimalQwen3ASRCache(for: manager)

        XCTAssertTrue(manager.isSpeechModelReady(ModelManager.qwen3ASRGGUFModel))
        XCTAssertTrue(
            EngineCapabilityMatrix.supportsMLXAudioASR(
                languageCode: "vi-VN",
                modelRepo: ModelManager.qwen3ASRGGUFRepo
            )
        )
    }

    func testLocalizedLanguageNamesFollowAppLanguageOnly() {
        let englishUI = AppUIText(languageCode: "en")
        let chineseUI = AppUIText(languageCode: "zh")

        XCTAssertEqual(englishUI.localizedLanguageName(code: "vi", fallback: "Vietnamese"), "Vietnamese")
        XCTAssertEqual(chineseUI.localizedLanguageName(code: "vi", fallback: "Vietnamese"), "越南语")
        XCTAssertEqual(englishUI.localizedLanguageName(code: "id", fallback: "Indonesian"), "Indonesian")
        XCTAssertEqual(chineseUI.localizedLanguageName(code: "id-ID", fallback: "Indonesian"), "印尼语")
        XCTAssertEqual(chineseUI.localizedLanguageName(code: "ms-MY", fallback: "Malay"), "马来语")
        XCTAssertEqual(chineseUI.localizedLanguageName(code: "th-TH", fallback: "Thai"), "泰语")
        XCTAssertEqual(chineseUI.localizedLanguageName(code: "en-GB", fallback: "English"), "英语")
        XCTAssertEqual(chineseUI.languageMenuTitle(LanguageCatalog.language(for: "ja")), "日语")
        XCTAssertFalse(chineseUI.languageMenuTitle(LanguageCatalog.language(for: "vi")).contains("Tiếng Việt"))
    }

    func testLiveTranslateUIStringsAreLocalized() {
        let englishUI = AppUIText(languageCode: "en")
        let chineseUI = AppUIText(languageCode: "zh")

        XCTAssertEqual(englishUI.liveTranslate, "Live Translate")
        XCTAssertEqual(englishUI.liveTranslateSubtitle, "Headphone live listening with captions fallback")
        XCTAssertEqual(englishUI.theirLanguage, "Their Language")
        XCTAssertEqual(englishUI.yourLanguage, "Your Language")
        XCTAssertEqual(englishUI.startTranslation, "Start Translation")
        XCTAssertEqual(englishUI.hideOriginal, "Hide Original")
        XCTAssertEqual(englishUI.captionsOnlyStatus, "Captions only")
        XCTAssertEqual(englishUI.startHere, "Start here")
        XCTAssertEqual(englishUI.quickActions, "Quick actions")
        XCTAssertEqual(englishUI.specializedModes, "Specialized modes")
        XCTAssertEqual(englishUI.twoPhoneConversation, "Two-phone conversation")
        XCTAssertEqual(englishUI.clipboardTranslation, "Clipboard Translation")
        XCTAssertEqual(englishUI.smartModelStatus, "Smart Model status")
        XCTAssertEqual(englishUI.manageModels, "Manage models")
        XCTAssertEqual(englishUI.autoStatus, "Auto")
        XCTAssertEqual(englishUI.manualStatus, "Manual")
        XCTAssertEqual(englishUI.smartSpeechSummary, "Automatic speech choice with fallback.")
        XCTAssertEqual(englishUI.smartTranslationSummary, "Automatic translation choice with fallback.")
        XCTAssertEqual(englishUI.smartVoiceSummary, "Automatic voice choice with fallback.")
        XCTAssertEqual(englishUI.manualModelDetail, "Manual selection; manage models in Advanced.")
        XCTAssertEqual(englishUI.liveNeedsSetup, "Needs setup")
        XCTAssertEqual(englishUI.replayLocalAudio, "Replay local audio")
        XCTAssertEqual(chineseUI.liveTranslate, "实时翻译")
        XCTAssertEqual(chineseUI.liveTranslateSubtitle, "耳机实时听译，无耳机显示字幕")
        XCTAssertEqual(chineseUI.theirLanguage, "对方语言")
        XCTAssertEqual(chineseUI.yourLanguage, "你的语言")
        XCTAssertEqual(chineseUI.startTranslation, "开始翻译")
        XCTAssertEqual(chineseUI.hideOriginal, "隐藏原文")
        XCTAssertEqual(chineseUI.captionsOnlyStatus, "仅显示字幕")
        XCTAssertEqual(chineseUI.startHere, "从这里开始")
        XCTAssertEqual(chineseUI.quickActions, "快速操作")
        XCTAssertEqual(chineseUI.specializedModes, "专用模式")
        XCTAssertEqual(chineseUI.twoPhoneConversation, "两台手机对话")
        XCTAssertEqual(chineseUI.clipboardTranslation, "剪贴板翻译")
        XCTAssertEqual(chineseUI.smartModelStatus, "智能模型状态")
        XCTAssertEqual(chineseUI.manageModels, "管理模型")
        XCTAssertEqual(chineseUI.autoStatus, "自动")
        XCTAssertEqual(chineseUI.manualStatus, "手动")
        XCTAssertEqual(chineseUI.smartSpeechSummary, "自动选择听写，必要时托底。")
        XCTAssertEqual(chineseUI.smartTranslationSummary, "自动选择翻译，必要时托底。")
        XCTAssertEqual(chineseUI.smartVoiceSummary, "自动选择语音，必要时托底。")
        XCTAssertEqual(chineseUI.manualModelDetail, "手动选择；到高级页管理模型。")
        XCTAssertEqual(chineseUI.liveNeedsSetup, "需要设置")
        XCTAssertEqual(chineseUI.replayLocalAudio, "回放本地录音")
    }

    func testLiveTranslateViewUsesAppleStyleSingleLiveFlow() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let viewSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/LiveTranslateView.swift"),
            encoding: .utf8
        )

        XCTAssertFalse(viewSource.contains("ui.pipeline"))
        XCTAssertFalse(viewSource.contains("segmentSubmitted"))
        XCTAssertFalse(viewSource.contains("pending"))
        XCTAssertFalse(viewSource.contains("ForEach(controller.utterances"))
        XCTAssertFalse(viewSource.contains("controller.activeDraftText"))
        XCTAssertFalse(viewSource.contains("draftRow("))
        XCTAssertFalse(viewSource.contains("LiveTranslateScene"))
        XCTAssertFalse(viewSource.contains("debugTools"))
        XCTAssertFalse(viewSource.contains("micLevel"))
        XCTAssertFalse(viewSource.contains("scenePicker"))
        XCTAssertTrue(viewSource.contains("settings.snapshot.showOriginalText.toggle()"))
        XCTAssertTrue(viewSource.contains("LiveTranscriptParagraph.paragraphs"))
        XCTAssertTrue(viewSource.contains("startTranslation"))
        XCTAssertTrue(viewSource.contains("activeBottomBar"))
        let readiness = try XCTUnwrap(viewSource.range(of: "private var readinessCard: some View"))
        let card = viewSource[readiness.upperBound...].components(separatedBy: "\n    private ")[0]
        XCTAssertTrue(card.contains("liveSpeechDownload"))
    }

    func testSettingsFrontPageKeepsModelControlsInAdvanced() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let viewSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/SettingsView.swift"),
            encoding: .utf8
        )
        let setupStart = try XCTUnwrap(viewSource.range(of: "private var setupWizardSection"))
        let setupEnd = try XCTUnwrap(viewSource.range(of: "private var advancedSection"))
        let setupSection = String(viewSource[setupStart.lowerBound..<setupEnd.lowerBound])

        XCTAssertTrue(setupSection.contains("commonLanguagePickerRow"))
        XCTAssertTrue(setupSection.contains("smartModelSummaryRows"))
        XCTAssertFalse(setupSection.contains("enginePickerRows"))
        XCTAssertFalse(setupSection.contains("selectedASRTitle"))
        XCTAssertFalse(setupSection.contains("selectedLLMTitle"))
        XCTAssertFalse(setupSection.contains("selectedTTSTitle"))
        XCTAssertFalse(setupSection.contains("RTStageRail"))
        XCTAssertTrue(viewSource.contains("private var advancedEngineSection"))
        XCTAssertTrue(viewSource.contains("enginePickerRows"))
    }

    func testHuggingFaceDownloadEndpointsIncludeFallback() {
        XCTAssertEqual(ModelManager.huggingFaceEndpoints.map(\.name), ["Hugging Face", "HF Mirror"])
    }

    func testHuggingFaceResolveURLUsesEndpointAndEscapesPath() throws {
        let endpoint = HuggingFaceEndpoint(name: "Test", baseURL: URL(string: "https://example.com/")!)

        let url = try ModelManager.huggingFaceResolveURL(
            endpoint: endpoint,
            repo: ModelManager.qwen3ASRGGUFRepo,
            file: "folder/model file.safetensors"
        )

        XCTAssertEqual(
            url.absoluteString,
            "https://example.com/cstr/qwen3-asr-0.6b-GGUF/resolve/main/folder/model%20file.safetensors"
        )
    }

    func testConfucius4R2T2TranscriptSanitizerCleansControlTokensAndNormalizesSpacing() {
        let rawWithDelimiter = "你好 ， 我 是 翻译 助理 | extra output"
        let cleaned = WhisperRecognizer.sanitizeQwenTranscript(rawWithDelimiter, forcedLanguage: "Chinese")
        XCTAssertEqual(cleaned, "你好，我是翻译助理")

        let rawWithTag = "language Chinese<asr_text>今天 天气 不错 。 |"
        let cleanedTag = WhisperRecognizer.sanitizeQwenTranscript(rawWithTag, forcedLanguage: "Chinese")
        XCTAssertEqual(cleanedTag, "今天天气不错。")

        let englishRaw = "Hello world from Confucius | done"
        let cleanedEn = WhisperRecognizer.sanitizeQwenTranscript(englishRaw, forcedLanguage: "English")
        XCTAssertEqual(cleanedEn, "Hello world from Confucius")
    }

    func testLiveParagraphNaturalBoundaryFinalizesOnPunctuationDuringContinuousSpeech() async {
        var accumulator = LiveParagraphAccumulator()
        let zh = LanguageCatalog.language(for: "zh")
        let en = LanguageCatalog.language(for: "en")

        let events1 = accumulator.append(
            sourceText: "你好世界。",
            sourceLanguage: zh,
            targetLanguage: en,
            finalizePolicy: LiveParagraphAccumulator.endsWithSentenceBoundary("你好世界。") ? .naturalBoundary : .keepDraft
        )
        XCTAssertEqual(events1.count, 1)
        if case .finalized(let req) = events1[0] {
            XCTAssertEqual(req.currentText, "你好世界。")
            XCTAssertTrue(req.isFinal)
        } else {
            XCTFail("Expected finalized request for complete sentence")
        }

        let events2 = accumulator.append(
            sourceText: "今天天气",
            sourceLanguage: zh,
            targetLanguage: en,
            finalizePolicy: LiveParagraphAccumulator.endsWithSentenceBoundary("今天天气") ? .naturalBoundary : .keepDraft
        )
        XCTAssertEqual(events2.count, 1)
        if case .updated(let req) = events2[0] {
            XCTAssertEqual(req.currentText, "今天天气")
            XCTAssertFalse(req.isFinal)
        } else {
            XCTFail("Expected updated draft request")
        }
    }

    @MainActor
    func testDefaultModelsFavorIPhone16ProProfile() {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ModelManager(defaults: defaults)

        XCTAssertEqual(manager.selectedWhisperModel.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(manager.selectedTranslationModel.repo, ModelManager.hyMT3Repo)
        XCTAssertEqual(manager.selectedTTSModel.repo, ModelManager.piperTTSPackRepo)
        XCTAssertEqual(
            ModelManager.whisperModels.map(\.repo),
            [
                ModelManager.qwen3ASRGGUFRepo
            ]
        )
        XCTAssertEqual(
            ModelManager.translationModels.map(\.repo),
            [
                ModelManager.hyMT3Repo
            ]
        )
        XCTAssertFalse(ModelManager.translationModels.contains { $0.repo == "mlx-community/Qwen3-0.6B-4bit" })
        XCTAssertEqual(ModelManager.unsupportedTranslationModels.map(\.repo), [])
        XCTAssertEqual(
            ModelManager.ttsModels.map(\.repo),
            [
                ModelManager.piperTTSPackRepo,
                ModelManager.metaMMSTTSRepo
            ]
        )
        XCTAssertFalse(ModelManager.whisperModels.contains { $0.repo.contains("SenseVoiceSmall-4bit") })
        XCTAssertTrue(ModelManager.whisperModels.contains { $0.repo == ModelManager.qwen3ASRGGUFRepo })
        XCTAssertFalse(ModelManager.whisperModels.contains { $0.repo.lowercased().hasPrefix("moonshine-ai/") })
        XCTAssertTrue(manager.selectedWhisperModelDirectory.path.contains("cstr__qwen3-asr-0.6b-GGUF"))
        XCTAssertTrue(manager.selectedTranslationModelDirectory.path.contains("illitan__Hy-MT3-1.8B-4bit"))
    }

    @MainActor
    func testLegacyNemotronBF16SelectionMigratesTo8Bit() {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyRepo = "mlx-community/nemotron-3.5-asr-streaming-0.6b"
        defaults.set(legacyRepo, forKey: "VTranslator.SelectedSpeechModel.v1")
        defaults.set([legacyRepo], forKey: "VTranslator.DownloadedModels.v1")
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests.Models.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }

        let manager = ModelManager(defaults: defaults, modelRootDirectory: modelRoot)

        XCTAssertEqual(manager.selectedWhisperModel.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(defaults.string(forKey: "VTranslator.SelectedSpeechModel.v1"), ModelManager.qwen3ASRGGUFRepo)
        XCTAssertFalse(defaults.stringArray(forKey: "VTranslator.DownloadedModels.v1")?.contains(legacyRepo) ?? true)
    }

    @MainActor
    func testRefreshRepairsSideloadedManifestAndStaleSelections() async throws {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("moonshine-ai/vtranslator-mobile-asr", forKey: "VTranslator.SelectedSpeechModel.v1")
        defaults.set("mlx-community/MOSS-TTS-Nano-100M", forKey: "VTranslator.SelectedTTSModel.v1")
        defaults.set(true, forKey: "VTranslator.TTSDefaultMigratedToMossNano.v1")
        defaults.set(true, forKey: "VTranslator.TTSDefaultMigratedToPiper.v1")

        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests.Models.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: modelRoot) }
        let manager = ModelManager(defaults: defaults, modelRootDirectory: modelRoot)
        try? FileManager.default.removeItem(at: manager.modelRootDirectory)
        try writeMinimalQwen3ASRCache(for: manager)
        try writeMinimalPiperCache(for: manager)

        await manager.refreshCacheState()

        XCTAssertEqual(manager.selectedWhisperModel.repo, ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(manager.selectedTTSModel.repo, ModelManager.piperTTSPackRepo)
        XCTAssertEqual(defaults.string(forKey: "VTranslator.SelectedSpeechModel.v1"), ModelManager.qwen3ASRGGUFRepo)
        XCTAssertEqual(defaults.string(forKey: "VTranslator.SelectedTTSModel.v1"), ModelManager.piperTTSPackRepo)
        XCTAssertTrue(manager.downloadedModels.contains(ModelManager.qwen3ASRGGUFRepo))
        XCTAssertTrue(manager.downloadedModels.contains(ModelManager.piperTTSPackRepo))
        XCTAssertEqual(manager.whisperState, .ready)
        XCTAssertEqual(manager.ttsState, .ready)
    }

    @MainActor
    func testLegacyTTSDefaultSelectionMigratesToPiperOnce() {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("mlx-community/Qwen3-TTS-12Hz-0.6B-Base-8bit", forKey: "VTranslator.SelectedTTSModel.v1")

        let manager = ModelManager(defaults: defaults)

        XCTAssertEqual(manager.selectedTTSModel.repo, ModelManager.piperTTSPackRepo)
        XCTAssertEqual(defaults.string(forKey: "VTranslator.SelectedTTSModel.v1"), ModelManager.piperTTSPackRepo)
    }

    @MainActor
    func testRemovedTTSSelectionMigratesToPiper() {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("mlx-community/Kokoro-82M-bf16", forKey: "VTranslator.SelectedTTSModel.v1")
        defaults.set(true, forKey: "VTranslator.TTSDefaultMigratedToMossNano.v1")

        let manager = ModelManager(defaults: defaults)

        XCTAssertEqual(manager.selectedTTSModel.repo, ModelManager.piperTTSPackRepo)

        defaults.set("mlboydaisuke/Audio8-TTS-Preview-0.6b-CoreAI", forKey: "VTranslator.SelectedTTSModel.v1")
        let migratedFromAudio8 = ModelManager(defaults: defaults)
        XCTAssertEqual(migratedFromAudio8.selectedTTSModel.repo, ModelManager.piperTTSPackRepo)
    }

    @MainActor
    func testLegacyTranslationDefaultsMigrateToHyMT2LLM() {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("mlx-community/Qwen2.5-1.5B-Instruct-4bit", forKey: "VTranslator.SelectedTranslationModel.v1")

        let manager = ModelManager(defaults: defaults)

        XCTAssertEqual(manager.selectedTranslationModel.repo, ModelManager.hyMT3Repo)
        XCTAssertEqual(defaults.string(forKey: "VTranslator.SelectedTranslationModel.v1"), ModelManager.hyMT3Repo)
    }

    @MainActor
    func testHyMT2SelectionPersistsWhenSupportedByLocalLLM() {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("illitan/Hy-MT2-1.8B-4bit", forKey: "VTranslator.SelectedTranslationModel.v1")

        let manager = ModelManager(defaults: defaults)

        XCTAssertEqual(manager.selectedTranslationModel.repo, ModelManager.hyMT3Repo)
        XCTAssertEqual(defaults.string(forKey: "VTranslator.SelectedTranslationModel.v1"), ModelManager.hyMT3Repo)
    }

    func testQwen3ASRLanguageBoundary() {
        XCTAssertEqual(LanguageCatalog.qwen3ASRLanguageName(for: "vi-VN"), "Vietnamese")
        XCTAssertEqual(LanguageCatalog.qwen3ASRLanguageName(for: "id-ID"), "Indonesian")
        XCTAssertEqual(LanguageCatalog.qwen3ASRLanguageName(for: "ms-MY"), "Malay")
        XCTAssertEqual(LanguageCatalog.qwen3ASRLanguageName(for: "th-TH"), "Thai")
        XCTAssertEqual(LanguageCatalog.qwen3ASRLanguageName(for: "zh"), "Chinese")
        XCTAssertEqual(LanguageCatalog.qwen3ASRLanguageName(for: "tl"), "Filipino")
        XCTAssertNil(LanguageCatalog.qwen3ASRLanguageName(for: "bg"))
        XCTAssertNil(LanguageCatalog.qwen3ASRLanguageName(for: "uk-UA"))
    }

    func testQwen3ASRCoversVisibleLocalASRLanguages() {
        let qwenLanguages = Set(EngineCapabilityMatrix.qwen3ASRLanguageNames.keys.map(EngineCapabilityMatrix.normalizedLanguageCode))
        XCTAssertTrue(qwenLanguages.contains("zh"))
        XCTAssertTrue(qwenLanguages.contains("en"))
        XCTAssertTrue(qwenLanguages.contains("ja"))
        XCTAssertTrue(qwenLanguages.contains("ko"))
        XCTAssertTrue(qwenLanguages.contains("vi"))
        XCTAssertTrue(qwenLanguages.contains("id"))
        XCTAssertTrue(qwenLanguages.contains("ms"))
        XCTAssertTrue(qwenLanguages.contains("th"))
    }

    func testFunASRLanguageBoundary() {
        for retired in ["mlx-community/Fun-ASR-MLT-Nano-2512-4bit", "mlx-community/Confucius4-R2T2-8bit"] {
            XCTAssertNil(ModelManager.whisperModel(repo: retired))
            XCTAssertFalse(EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: "zh", modelRepo: retired))
        }
    }

    func testLocalLLMModelTypeCompatibilityAcceptsHyMT2Architecture() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try #"{"model_type":"hunyuan_v1_dense"}"#.write(
            to: root.appendingPathComponent("config.json"),
            atomically: true,
            encoding: .utf8
        )

        XCTAssertEqual(try TranslationEngine.modelType(in: root), "hunyuan_v1_dense")
        XCTAssertTrue(TranslationEngine.isSupportedMLXLLMModelType("hunyuan_v1_dense"))
        XCTAssertTrue(TranslationEngine.isSupportedMLXLLMModelType("qwen3"))
    }

    @MainActor
    private func writeMinimalPiperCache(for manager: ModelManager) throws {
        let root = manager.modelRootDirectory
            .appendingPathComponent("TTS", isDirectory: true)
            .appendingPathComponent(ModelManager.piperTTSPackRepo.replacingOccurrences(of: "/", with: "__"), isDirectory: true)
        for voice in PiperVoiceCatalog.voices {
            try writeMinimalPiperVoiceCache(voice, root: root)
        }
    }

    private func writeMinimalPiperVoiceCache(_ voice: PiperVoiceDefinition, root: URL) throws {
        try FileManager.default.createDirectory(
            at: voice.modelURL(root: root).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 0x08, count: 1_024).write(to: voice.modelURL(root: root))

        let config = """
        {
          "audio": { "sample_rate": \(voice.sampleRate) },
          "num_speakers": 1,
          "phoneme_type": "\(voice.phonemeMode.rawValue)",
          "phoneme_id_map": {
            "_": [0],
            "^": [1],
            "$": [2],
            "a": [3],
            "1": [4],
            "5": [5]
          }
        }
        """
        try config.write(to: voice.configURL(root: root), atomically: true, encoding: .utf8)

        if let espeakDataURL = voice.espeakDataURL(root: root) {
            try FileManager.default.createDirectory(
                at: espeakDataURL.appendingPathComponent("lang/gmw", isDirectory: true),
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: espeakDataURL.appendingPathComponent("lang/aav", isDirectory: true),
                withIntermediateDirectories: true
            )
            for path in PiperVoiceCatalog.requiredEspeakDataFiles {
                let url = espeakDataURL.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([1]).write(to: url)
            }
        }
    }

    @MainActor
    private func writeMinimalQwen3ASRCache(for manager: ModelManager) throws {
        let root = manager.speechModelDirectory(for: ModelManager.qwen3ASRGGUFModel)
        let paths = [
            "qwen3-asr-0.6b-q4_k.gguf"
        ]
        try writeReadyModelCache(
            root: root,
            repo: ModelManager.qwen3ASRGGUFRepo,
            paths: paths
        )
    }

    private func writeReadyModelCache(root: URL, repo: String, paths: [String]) throws {
        var entries: [ModelCacheManifest.FileEntry] = []
        for path in paths {
            let url = root.appendingPathComponent(path)
            try writeNonEmptyFile(url)
            entries.append(.init(path: path, bytes: 2))
        }
        let manifest = ModelCacheManifest(repo: repo, downloadedAt: Date(), files: entries)
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: root.appendingPathComponent("vtranslator-manifest.json"), options: .atomic)
    }

    private func writeNonEmptyFile(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x01, 0x02]).write(to: url)
    }

    private func writePlaceholderCache(root: URL, repo: String, paths: [String]) throws {
        var entries: [ModelCacheManifest.FileEntry] = []
        for path in paths {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("VT".utf8).write(to: url)
            entries.append(.init(path: path, bytes: 2))
        }
        let manifest = ModelCacheManifest(repo: repo, downloadedAt: Date(), files: entries)
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: root.appendingPathComponent("vtranslator-manifest.json"), options: .atomic)
    }

    func testCopyIslandDeepLinkParsesTranslateRoute() throws {
        XCTAssertEqual(CopyIslandDeepLink.parse(CopyIslandDeepLink.translateURL), .translate)
        XCTAssertNil(CopyIslandDeepLink.parse(URL(string: "vtranslator://text/translate")!))
        XCTAssertNil(CopyIslandDeepLink.parse(URL(string: "https://copy-island/translate")!))
    }

    func testCopyIslandActivityUsesActionPanelVersion() {
        XCTAssertEqual(CopyIslandActivityAttributes.activityIDPrefix, "copy-island-v10")
        XCTAssertEqual(CopyIslandActionPanelActivityAttributes.activityIDPrefix, "copy-island-action-panel-v10")
    }

    func testCopyIslandControllerMigratesStaleActivitiesBeforeRequestingPanel() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let controllerSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Services/CopyIslandController.swift"),
            encoding: .utf8
        )

        let staleEndRange = try XCTUnwrap(controllerSource.range(of: "for activity in staleActivities"))
        let requestRange = try XCTUnwrap(controllerSource.range(of: "Activity.request"))
        XCTAssertLessThan(staleEndRange.lowerBound, requestRange.lowerBound)
        XCTAssertTrue(controllerSource.contains("try? await Task.sleep"))
        XCTAssertTrue(controllerSource.contains("migrationDefaultsKey"))
        XCTAssertTrue(controllerSource.contains("endAllActivities()"))
    }

    func testCopyIslandPanelRoutesCoverPersistentActions() throws {
        XCTAssertEqual(CopyIslandDeepLink.parse(CopyIslandDeepLink.translateURL), .translate)
        XCTAssertEqual(
            VTranslatorRouteLink.parse(VTranslatorRouteLink.textTranslationURL()),
            .textTranslation(targetCode: nil, bridgeCode: nil)
        )
        XCTAssertEqual(
            VTranslatorRouteLink.parse(VTranslatorRouteLink.imageTranslationURL),
            .imageTranslation
        )
        XCTAssertEqual(
            VTranslatorRouteLink.parse(VTranslatorRouteLink.liveTranslateURL),
            .liveTranslate
        )
        XCTAssertEqual(
            VTranslatorRouteLink.parse(VTranslatorRouteLink.faceToFaceURL),
            .faceToFace
        )
    }

    func testPendingDeepLinkStoreConsumesOnlyFreshURL() throws {
        let suiteName = "VTranslatorTests.PendingDeepLink.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date(timeIntervalSince1970: 1_800)
        VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.liveTranslateURL, defaults: defaults, now: now)

        XCTAssertEqual(
            VTranslatorPendingDeepLinkStore.consume(defaults: defaults, now: now.addingTimeInterval(1)),
            VTranslatorRouteLink.liveTranslateURL
        )
        XCTAssertNil(VTranslatorPendingDeepLinkStore.consume(defaults: defaults, now: now.addingTimeInterval(2)))

        VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.faceToFaceURL, defaults: defaults, now: now)
        XCTAssertNil(VTranslatorPendingDeepLinkStore.consume(defaults: defaults, now: now.addingTimeInterval(181)))
    }

    func testPendingDeepLinkStorePublishesSaveNotification() throws {
        let suiteName = "VTranslatorTests.PendingDeepLinkNotification.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let expectation = expectation(description: "pending deep link save notification")
        let observer = NotificationCenter.default.addObserver(
            forName: VTranslatorPendingDeepLinkStore.pendingDeepLinkDidChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            expectation.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        VTranslatorPendingDeepLinkStore.save(CopyIslandDeepLink.translateURL, defaults: defaults)
        wait(for: [expectation], timeout: 1)
    }

    @MainActor
    func testCopyIslandTranslateDeepLinkWaitsForActiveSceneBeforePasteboardRead() throws {
        let suiteName = "VTranslatorTests.CopyIslandDeferredPaste.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let modelRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorTests")
            .appendingPathComponent(UUID().uuidString)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: modelRoot)
        }

        let coordinator = CopyIslandTranslationCoordinator(
            modelManager: ModelManager(defaults: defaults, modelRootDirectory: modelRoot),
            settings: AppSettings(defaults: defaults)
        )

        coordinator.handleOpenURL(CopyIslandDeepLink.translateURL, appIsActive: false)

        XCTAssertTrue(coordinator.isPasteWindowPresented)
        XCTAssertTrue(coordinator.hasPendingExternalClipboardTranslation)
        XCTAssertFalse(coordinator.isProcessing)
        XCTAssertNil(coordinator.alert)

        coordinator.dismissPasteWindow()

        XCTAssertFalse(coordinator.hasPendingExternalClipboardTranslation)
        XCTAssertFalse(coordinator.isPasteWindowPresented)
    }

    func testCopyIslandDeepLinkUsesScenePhaseAwarePasteboardRead() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let viewSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/MainView.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(viewSource.contains("copyIsland.handleOpenURL(url, appIsActive: scenePhase == .active)"))
        XCTAssertTrue(viewSource.contains("copyIsland.resumePendingExternalClipboardTranslationIfNeeded()"))
        XCTAssertTrue(viewSource.contains("consumePendingDeepLinkIfNeeded()"))
        XCTAssertFalse(viewSource.contains("runCopyIslandForegroundFallbackIfNeeded()"))
        XCTAssertFalse(viewSource.contains("shouldFallbackToCopyIslandClipboardOnForeground"))
        XCTAssertTrue(viewSource.contains("VTranslatorPendingDeepLinkStore.consume()"))
        XCTAssertTrue(viewSource.contains("handleExternalURL(url)"))
    }

    func testCopyIslandEndDeepLinkCanBeHandledAtAppRoot() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/VTranslatorApp.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(appSource.contains("CopyIslandDeepLink.parse(url) == .end"))
        XCTAssertTrue(appSource.contains("await CopyIslandController.endAllActivities()"))
    }

    func testCopyIslandAppRootPreservesTranslateDeepLinkForMainView() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/VTranslatorApp.swift"),
            encoding: .utf8
        )
        let viewSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/Views/MainView.swift"),
            encoding: .utf8
        )
        let sharedStateSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/LiveActivityShared/VTranslatorSharedState.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(appSource.contains("handleIncomingURL(url)"))
        XCTAssertTrue(appSource.contains("if !launchRouter.handle(url: url), CopyIslandDeepLink.parse(url) != nil"))
        XCTAssertTrue(appSource.contains("VTranslatorPendingDeepLinkStore.save(url)"))
        XCTAssertTrue(viewSource.contains("VTranslatorPendingDeepLinkStore.pendingDeepLinkDidChangeNotification"))
        XCTAssertTrue(viewSource.contains("consumePendingDeepLinkIfNeeded()"))
        XCTAssertTrue(sharedStateSource.contains("pendingDeepLinkDidChangeNotification"))
        XCTAssertTrue(sharedStateSource.contains("NotificationCenter.default.post(name: pendingDeepLinkDidChangeNotification"))
    }

    func testCopyIslandLiveActivitySourceUsesPersistentActionPanel() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let widgetSource = try String(
            contentsOf: repoRoot.appendingPathComponent("LiveActivityExtension/CopyIslandLiveActivityWidget.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(widgetSource.contains("CopyIslandActionPanelLiveActivityWidget"))
        XCTAssertTrue(widgetSource.contains("CopyIslandActionPanelActivityAttributes"))
        XCTAssertTrue(widgetSource.contains("CopyIslandNotificationActionGrid()"))
        XCTAssertTrue(widgetSource.contains("CopyIslandClipboardIslandControl(size: 24"))
        XCTAssertTrue(widgetSource.contains("CopyIslandClipboardIslandControl(size: 20"))
        XCTAssertTrue(widgetSource.contains("CopyIslandClipboardIslandControl(size: 24"))
        XCTAssertTrue(widgetSource.contains("CopyIslandClipboardIslandControl(size: 20"))
        XCTAssertTrue(widgetSource.contains("Button(intent: OpenCopyIslandClipboardIntent())"))
        XCTAssertTrue(widgetSource.contains(".widgetURL(CopyIslandDeepLink.translateURL)"))
        XCTAssertTrue(widgetSource.contains("} compactTrailing: {\n                EmptyView()"))
        XCTAssertTrue(widgetSource.contains("}\n            .keylineTint(copyIslandTint(for: context.state.status))\n            .widgetURL(CopyIslandDeepLink.translateURL)"))
        XCTAssertTrue(widgetSource.contains("if #available(iOSApplicationExtension 18.0, *)"))
        XCTAssertFalse(widgetSource.contains("Text(context.state.compactText)"))
        XCTAssertFalse(widgetSource.contains("CopyIslandLiveActivityWidget()"))
        XCTAssertFalse(widgetSource.contains("ActivityConfiguration(for: CopyIslandActivityAttributes.self)"))

        if let start = widgetSource.range(of: "ActivityConfiguration(for: CopyIslandActionPanelActivityAttributes.self)"),
           let end = widgetSource.range(of: "} dynamicIsland:") {
            let lockScreenConfigurationSource = String(widgetSource[start.lowerBound..<end.lowerBound])
            XCTAssertFalse(lockScreenConfigurationSource.contains(".widgetURL(VTranslatorRouteLink.faceToFaceURL)"))
        } else {
            XCTFail("CopyIslandActionPanelActivity configuration should be present")
        }
    }

    func testCopyIslandDynamicIslandExpandedUsesVisibleActionPanel() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let widgetSource = try String(
            contentsOf: repoRoot.appendingPathComponent("LiveActivityExtension/CopyIslandLiveActivityWidget.swift"),
            encoding: .utf8
        )

        guard
            let start = widgetSource.range(of: "private struct CopyIslandDynamicIslandBody"),
            let end = widgetSource.range(of: "private struct CopyIslandQuickActions")
        else {
            XCTFail("CopyIslandDynamicIslandBody source should be present before shared quick actions")
            return
        }

        let dynamicIslandExpandedSource = String(widgetSource[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(dynamicIslandExpandedSource.contains("CopyIslandDynamicIslandAction.allCases"))
        XCTAssertTrue(dynamicIslandExpandedSource.contains("case .faceToFace:"))
        XCTAssertTrue(dynamicIslandExpandedSource.contains("return \"Face\""))
        XCTAssertTrue(dynamicIslandExpandedSource.contains("Button(intent: OpenFaceToFaceIntent())"))
        XCTAssertTrue(dynamicIslandExpandedSource.contains("Button(intent: OpenTextTranslationIntent())"))
        XCTAssertTrue(dynamicIslandExpandedSource.contains("Button(intent: OpenImageTranslationIntent())"))
        XCTAssertTrue(dynamicIslandExpandedSource.contains("Button(intent: OpenLiveTranslationIntent())"))
        XCTAssertTrue(dynamicIslandExpandedSource.contains("copyIslandDynamicIslandActionLabel"))
        XCTAssertTrue(dynamicIslandExpandedSource.contains("copyIslandDynamicIslandActionLabel(tint: .white.opacity(0.88))"))
        XCTAssertFalse(dynamicIslandExpandedSource.contains("return \"Paste\""))
        XCTAssertFalse(dynamicIslandExpandedSource.contains("action == .faceToFace ?"))
        XCTAssertFalse(dynamicIslandExpandedSource.contains("CopyIslandQuickActions(tint: tint, isCompact: true)"))
    }

    func testCopyIslandOpenRouteIntentsLaunchApp() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let intentSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/LiveActivityShared/CopyIslandTranslateIntent.swift"),
            encoding: .utf8
        )

        XCTAssertTrue(intentSource.contains("public struct OpenFaceToFaceIntent"))
        XCTAssertTrue(intentSource.contains("VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.faceToFaceURL)"))
        XCTAssertTrue(intentSource.contains("VTranslatorPendingDeepLinkStore.save(CopyIslandDeepLink.translateURL)"))
        XCTAssertTrue(intentSource.contains("VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.textTranslationURL())"))
        XCTAssertTrue(intentSource.contains("VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.imageTranslationURL)"))
        XCTAssertTrue(intentSource.contains("VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.liveTranslateURL)"))
        XCTAssertTrue(intentSource.contains("OpenURLIntent(VTranslatorRouteLink.faceToFaceURL)"))
        XCTAssertTrue(intentSource.contains("OpenURLIntent(CopyIslandDeepLink.translateURL)"))
        XCTAssertTrue(intentSource.contains("OpenURLIntent(VTranslatorRouteLink.textTranslationURL())"))
        XCTAssertTrue(intentSource.contains("OpenURLIntent(VTranslatorRouteLink.imageTranslationURL)"))
        XCTAssertTrue(intentSource.contains("OpenURLIntent(VTranslatorRouteLink.liveTranslateURL)"))
        XCTAssertGreaterThanOrEqual(
            intentSource.components(separatedBy: "public static var openAppWhenRun: Bool { true }").count - 1,
            5
        )
        XCTAssertGreaterThanOrEqual(
            intentSource.components(separatedBy: "public static var supportedModes: IntentModes { [.foreground(.immediate)] }").count - 1,
            5
        )
        XCTAssertFalse(intentSource.contains("public static var supportedModes: IntentModes { [.foreground(.dynamic)] }"))
    }

    func testCopyIslandNotificationPanelUsesVisibleLinkButtons() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let widgetSource = try String(
            contentsOf: repoRoot.appendingPathComponent("LiveActivityExtension/CopyIslandLiveActivityWidget.swift"),
            encoding: .utf8
        )

        guard
            let start = widgetSource.range(of: "private struct CopyIslandNotificationActionGrid"),
            let end = widgetSource.range(of: "private enum CopyIslandPanelAction")
        else {
            XCTFail("CopyIslandNotificationActionGrid source should be present before panel actions")
            return
        }

        let notificationPanelSource = String(widgetSource[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(notificationPanelSource.contains("Link(destination: action.destinationURL)"))
        XCTAssertTrue(notificationPanelSource.contains("notificationAction(.faceToFace)"))
        XCTAssertTrue(notificationPanelSource.contains("copyIslandNotificationActionLabel(tint: .white.opacity(0.88))"))
        XCTAssertFalse(notificationPanelSource.contains("notificationAction(.clipboard"))
        XCTAssertFalse(notificationPanelSource.contains("isProminent"))
        XCTAssertTrue(notificationPanelSource.contains("copyIslandNotificationActionLabel"))
        XCTAssertFalse(notificationPanelSource.contains("Button(intent:"))
        XCTAssertTrue(widgetSource.contains("case .faceToFace:\n            return VTranslatorRouteLink.faceToFaceURL"))
        XCTAssertTrue(widgetSource.contains("Link(destination: CopyIslandDeepLink.endURL)"))
    }

    func testQuickTranslationHomeWidgetUsesWidgetSafeActionSurfaces() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let widgetSource = try String(
            contentsOf: repoRoot.appendingPathComponent("LiveActivityExtension/CopyIslandLiveActivityWidget.swift"),
            encoding: .utf8
        )

        guard
            let start = widgetSource.range(of: "private struct QuickTranslationActionsWidgetView"),
            let end = widgetSource.range(of: "struct CopyIslandLockScreenView")
        else {
            XCTFail("QuickTranslationActionsWidgetView source should be present before the lock-screen view")
            return
        }

        let quickWidgetSource = String(widgetSource[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(quickWidgetSource.contains("quickActionWidgetSurface"))
        XCTAssertTrue(quickWidgetSource.contains("CopyIslandGlassGroup(spacing: 8)"))
        XCTAssertTrue(quickWidgetSource.contains("CopyIslandWidgetContainerBackground()"))
        XCTAssertTrue(quickWidgetSource.contains("Color.clear"))
        XCTAssertFalse(quickWidgetSource.contains("copyIslandGlassSurface"))
        XCTAssertFalse(quickWidgetSource.contains("Color(red: 0.10, green: 0.10, blue: 0.11)"))
        XCTAssertTrue(quickWidgetSource.contains("\"Face-to-face\""))
        XCTAssertTrue(quickWidgetSource.contains("VTranslatorRouteLink.faceToFaceURL"))
        XCTAssertFalse(quickWidgetSource.contains("\"Clipboard\""))
        XCTAssertFalse(quickWidgetSource.contains("pasteTranslationURL"))
        XCTAssertTrue(quickWidgetSource.contains("\"Text\""))
        XCTAssertTrue(quickWidgetSource.contains("\"Image\""))
        XCTAssertTrue(quickWidgetSource.contains("\"Live\""))

        guard
            let surfaceStart = widgetSource.range(of: "func quickActionWidgetSurface"),
            let surfaceEnd = widgetSource.range(of: "@ViewBuilder\n    func copyIslandActivityBackground")
        else {
            XCTFail("quickActionWidgetSurface source should be present before activity background helpers")
            return
        }

        let surfaceSource = String(widgetSource[surfaceStart.lowerBound..<surfaceEnd.lowerBound])
        XCTAssertTrue(surfaceSource.contains("QuickActionWidgetSurfaceModifier(cornerRadius: cornerRadius)"))
        XCTAssertFalse(surfaceSource.contains(".foregroundStyle(.white)"))
        XCTAssertTrue(widgetSource.contains("private struct QuickActionWidgetSurfaceModifier"))
        XCTAssertTrue(widgetSource.contains("@Environment(\\.colorScheme)"))
        XCTAssertTrue(widgetSource.contains("isDark ? .white"))
        XCTAssertTrue(widgetSource.contains("lightAccent.opacity(0.09)"))
        XCTAssertTrue(widgetSource.contains("Color.black.opacity(0.10)"))
        XCTAssertTrue(widgetSource.contains("CopyIslandGlassButtonBackground"))
        XCTAssertTrue(widgetSource.contains("interactive: true"))
        XCTAssertFalse(surfaceSource.contains("Color.white.opacity(0.11)"))
    }

    func testCopyIslandIdleStateUsesActionPanelEntryPoint() {
        XCTAssertFalse(TranslateClipboardIntent.openAppWhenRun)
        XCTAssertEqual(CopyIslandActivityAttributes.ContentState.idle.compactText, "")
        XCTAssertEqual(CopyIslandActivityAttributes.ContentState.idle.expandedText, "Action panel ready.")
    }

    func testCopyIslandExpandedTextUsesPrivacySafeActionPanelEntryPoint() {
        let idle = CopyIslandActivityAttributes.ContentState.idle

        XCTAssertTrue(idle.expandedText.contains("Action panel"))
        XCTAssertTrue(idle.secondaryExpandedText.contains("Face-to-face"))
        XCTAssertFalse(idle.secondaryExpandedText.contains("Paste"))
        XCTAssertTrue(idle.secondaryExpandedText.contains("Live"))
    }

    func testCopyIslandDoesNotExposeTranslationInLiveActivityText() {
        let state = CopyIslandActivityAttributes.ContentState(
            status: .done,
            sourcePreview: "private source text",
            translatedPreview: "private translated text",
            sourceLanguage: "en",
            targetLanguage: "zh"
        )

        XCTAssertEqual(state.compactText, "")
        XCTAssertFalse(state.expandedText.contains("private source text"))
        XCTAssertFalse(state.expandedText.contains("private translated text"))
        XCTAssertFalse(state.secondaryExpandedText.contains("private source text"))
        XCTAssertFalse(state.secondaryExpandedText.contains("private translated text"))
        XCTAssertEqual(state.expandedText, "Translation ready.")
        XCTAssertTrue(state.privacySafeStatusText.contains("VTranslator"))
        XCTAssertTrue(state.secondaryExpandedText.contains("Open the panel"))
    }

    func testCopyIslandLanguageSelectionTargetsPrimaryLanguage() {
        let primary = LanguageCatalog.language(for: "zh")
        let partner = LanguageCatalog.language(for: "en")

        let english = CopyIslandLanguageResolver.selectLanguages(
            for: "Hello, this is a clipboard translation.",
            primary: primary,
            partner: partner,
            includeLowQuality: false
        )
        XCTAssertEqual(english.source.code, "en")
        XCTAssertEqual(english.target.code, "zh")

        let chinese = CopyIslandLanguageResolver.selectLanguages(
            for: "你好，这是剪贴板翻译。",
            primary: primary,
            partner: partner,
            includeLowQuality: false
        )
        XCTAssertEqual(chinese.source.code, "zh")
        XCTAssertEqual(chinese.target.code, "en")
    }

    func testCopyIslandChineseTargetSelectionIgnoresPrimaryWhenNeeded() {
        let primary = LanguageCatalog.language(for: "en")
        let partner = LanguageCatalog.language(for: "vi")

        let chinese = CopyIslandLanguageResolver.selectChineseTargetLanguages(
            for: "你好，这是剪贴板翻译。",
            primary: primary,
            partner: partner,
            includeLowQuality: false
        )
        XCTAssertEqual(chinese.source.code, "zh")
        XCTAssertEqual(chinese.target.code, "vi")

        let vietnamese = CopyIslandLanguageResolver.selectChineseTargetLanguages(
            for: "Xin chào, đây là bản dịch clipboard.",
            primary: primary,
            partner: partner,
            includeLowQuality: false
        )
        XCTAssertEqual(vietnamese.source.code, "vi")
        XCTAssertEqual(vietnamese.target.code, "zh")
    }

    func testCopyIslandChineseTargetSelectionUsesPrimaryWhenPartnerIsChinese() {
        let primary = LanguageCatalog.language(for: "vi")
        let partner = LanguageCatalog.language(for: "zh")

        let chinese = CopyIslandLanguageResolver.selectChineseTargetLanguages(
            for: "你好，这是剪贴板翻译。",
            primary: primary,
            partner: partner,
            includeLowQuality: false
        )

        XCTAssertEqual(chinese.source.code, "zh")
        XCTAssertEqual(chinese.target.code, "vi")
    }

    func testVietnameseLanguageHeuristicHandlesShortChatAndOCRWithoutToneMarks() {
        XCTAssertTrue(ScreenVietnameseTextHints.isLikelyVietnamese("Tôi hỏi lại rồi, đồng tiền đó là của em gái tôi"))
        XCTAssertTrue(ScreenVietnameseTextHints.isLikelyVietnamese("Toi hoi lai roi dong tien do la cua em gai toi"))
        XCTAssertTrue(ScreenVietnameseTextHints.isLikelyVietnamese("Uoc gi ban o day"))
        XCTAssertFalse(ScreenVietnameseTextHints.isLikelyVietnamese("The same room has rental price this month"))

        XCTAssertEqual(
            CopyIslandLanguageResolver.detectLanguageCode(
                in: "Toi hoi lai roi dong tien do la cua em gai toi",
                includeLowQuality: false
            ),
            "vi"
        )
    }

    func testCopyIslandPreviewTruncatesLongPayloads() {
        let preview = CopyIslandPreview.truncate(String(repeating: "a", count: 160), limit: 24)

        XCTAssertEqual(preview.count, 24)
        XCTAssertTrue(preview.hasSuffix("..."))

        let state = CopyIslandActivityAttributes.ContentState(
            status: .done,
            sourcePreview: String(repeating: "b", count: 160),
            translatedPreview: String(repeating: "c", count: 160),
            sourceLanguage: "en",
            targetLanguage: "zh"
        )
        XCTAssertLessThanOrEqual(state.sourcePreview.count, CopyIslandPreview.maxPreviewCharacters)
        XCTAssertLessThanOrEqual(state.translatedPreview.count, CopyIslandPreview.maxPreviewCharacters)
    }

    func testScreenTranslatorSharedIdentifiers() {
        XCTAssertEqual(ScreenTranslatorShared.appGroupID, "group.com.vanch.VTranslator")
        XCTAssertEqual(ScreenTranslatorShared.broadcastExtensionBundleID, "com.vanch.VTranslator.ScreenBroadcast")
        XCTAssertEqual(ScreenTranslatorShared.broadcastSetupExtensionBundleID, "com.vanch.VTranslator.ScreenBroadcastSetup")
        XCTAssertTrue(ScreenTranslatorShared.latestFrameFilename.hasSuffix(".jpg"))
        XCTAssertTrue(ScreenTranslatorShared.latestFrameMetadataFilename.hasSuffix(".json"))
        XCTAssertTrue(ScreenTranslatorShared.latestOCRFilename.hasSuffix(".json"))
    }

    func testScreenOCRPayloadRoundTrip() throws {
        let payload = ScreenOCRPayload(
            frameID: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!,
            timestamp: Date(timeIntervalSince1970: 1_800_000_010),
            texts: [
                ScreenRecognizedTextPayload(
                    text: "Hello",
                    boundingBox: CodableRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4),
                    confidence: 0.9,
                    conversationSide: .left
                )
            ]
        )

        let data = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(ScreenOCRPayload.self, from: data)

        XCTAssertEqual(decoded, payload)
    }

    func testScreenOCRPayloadDecodesLegacyPayloadWithoutConversationSide() throws {
        let legacyJSON = """
        {
          "frameID": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
          "timestamp": 1800000010,
          "texts": [
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "text": "Hello",
              "boundingBox": { "x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4 },
              "confidence": 0.9
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(ScreenOCRPayload.self, from: Data(legacyJSON.utf8))

        XCTAssertEqual(decoded.texts.first?.conversationSide, .unknown)
    }

    func testScreenConversationSideUsesChatBubbleAnchors() {
        XCTAssertEqual(
            ScreenConversationSide.fromBoundingBox(CodableRect(x: 0.15, y: 0.4, width: 0.7, height: 0.08)),
            .left
        )
        XCTAssertEqual(
            ScreenConversationSide.fromBoundingBox(CodableRect(x: 0.34, y: 0.4, width: 0.56, height: 0.08)),
            .right
        )
        XCTAssertEqual(
            ScreenConversationSide.fromBoundingBox(CodableRect(x: 0.35, y: 0.4, width: 0.2, height: 0.08)),
            .unknown
        )
    }

    func testScreenTranslationSkipsCancellationCaptions() {
        XCTAssertTrue(ScreenTranslationService.isCancellationMessage("The operation couldn’t be completed. (Swift.CancellationError error 1.)"))
        XCTAssertTrue(ScreenTranslationService.isCancellationMessage("cancelled"))
        XCTAssertFalse(ScreenTranslationService.isCancellationMessage("Network unavailable"))
    }

    func testImageTranslationOCRLanguageBuilderUsesSelectedLanguagesAndFallback() {
        let vietnamese = LanguageCatalog.language(for: "vi")
        let chinese = LanguageCatalog.language(for: "zh")
        let languages = ImageTranslationOCRLanguageBuilder.recognitionLanguages(
            source: vietnamese,
            target: chinese
        )

        XCTAssertEqual(languages, ["vi-VN", "en-US"])

        let custom = AppLanguage(
            code: "custom",
            name: "Custom",
            nativeName: "Custom",
            ttsCode: "",
            isLowQuality: true,
            textOnly: true
        )
        XCTAssertEqual(
            ImageTranslationOCRLanguageBuilder.recognitionLanguages(source: custom, target: custom),
            EngineCapabilityMatrix.defaultScreenOCRRecognitionLanguages
        )
    }

    func testImageTranslationOCRLanguageBuilderDoesNotUseTargetLanguageForRecognition() {
        let chinese = LanguageCatalog.language(for: "zh")
        let vietnamese = LanguageCatalog.language(for: "vi")
        let languages = ImageTranslationOCRLanguageBuilder.recognitionLanguages(
            source: chinese,
            target: vietnamese
        )

        XCTAssertEqual(languages, ["zh-Hans", "zh-Hant", "en-US"])
    }

    func testImageTranslationOverlayMapperConvertsVisionRectToAspectFitImageSpace() {
        let rect = ImageTranslationOverlayMapper.rect(
            for: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.25),
            imageSize: CGSize(width: 200, height: 100),
            containerSize: CGSize(width: 300, height: 300)
        )

        XCTAssertEqual(rect.origin.x, 75, accuracy: 0.001)
        XCTAssertEqual(rect.origin.y, 150, accuracy: 0.001)
        XCTAssertEqual(rect.width, 150, accuracy: 0.001)
        XCTAssertEqual(rect.height, 37.5, accuracy: 0.001)
    }

    func testImageTranslationOverlayMapperClampsOverflowingVisionRect() {
        let rect = ImageTranslationOverlayMapper.rect(
            for: CGRect(x: -0.1, y: 0.85, width: 0.35, height: 0.3),
            imageSize: CGSize(width: 100, height: 200),
            containerSize: CGSize(width: 300, height: 300)
        )

        XCTAssertGreaterThanOrEqual(rect.minX, 0)
        XCTAssertGreaterThanOrEqual(rect.minY, 0)
        XCTAssertLessThanOrEqual(rect.maxX, 300)
        XCTAssertLessThanOrEqual(rect.maxY, 300)
    }

    func testImageTranslationDisplaySizeFillsWidthForPortraitScreenshot() {
        let size = ImageTranslationOverlayMapper.displaySize(
            fittingWidth: 360,
            imageSize: CGSize(width: 1170, height: 2532)
        )

        XCTAssertEqual(size.width, 360, accuracy: 0.001)
        XCTAssertEqual(size.height, 779.077, accuracy: 0.001)
    }

    func testImageTranslationCaptureMapperCropsPhotoToPreviewAspectFill() {
        let crop = ImageTranslationCaptureMapper.aspectFillCropRect(
            imageSize: CGSize(width: 3024, height: 4032),
            previewSize: CGSize(width: 393, height: 852)
        )

        XCTAssertEqual(crop.height, 4032, accuracy: 1)
        XCTAssertLessThan(crop.width, 3024)
        XCTAssertEqual(crop.width / crop.height, 393.0 / 852.0, accuracy: 0.002)
        XCTAssertEqual(crop.midX, 1512, accuracy: 1)
    }

    func testImageTranslationRegionBuilderMergesSameBubbleLines() {
        let inputs = [
            RecognizedScreenText(
                text: "Cảm ơn anh vì luôn nghĩ cho em",
                boundingBox: CGRect(x: 0.24, y: 0.58, width: 0.50, height: 0.032),
                confidence: 0.92
            ),
            RecognizedScreenText(
                text: "và sẵn sàng vì em mà làm tất cả",
                boundingBox: CGRect(x: 0.24, y: 0.535, width: 0.55, height: 0.032),
                confidence: 0.91
            ),
            RecognizedScreenText(
                text: "nha.",
                boundingBox: CGRect(x: 0.24, y: 0.492, width: 0.11, height: 0.032),
                confidence: 0.89
            ),
            RecognizedScreenText(
                text: "Chỉ là...nếu anh không quay lại",
                boundingBox: CGRect(x: 0.24, y: 0.39, width: 0.56, height: 0.034),
                confidence: 0.93
            )
        ]

        let regions = ImageTranslationRegionBuilder.regions(from: inputs)

        XCTAssertEqual(regions.count, 2)
        XCTAssertEqual(
            regions[0].sourceText,
            "Cảm ơn anh vì luôn nghĩ cho em và sẵn sàng vì em mà làm tất cả nha."
        )
        XCTAssertEqual(regions[0].textBlockCount, 3)
        XCTAssertLessThanOrEqual(regions[0].boundingBox.minY, 0.492)
        XCTAssertGreaterThanOrEqual(regions[0].boundingBox.maxY, 0.612)
    }

    func testImageTranslationRegionBuilderKeepsSeparateChatRows() {
        let inputs = [
            RecognizedScreenText(
                text: "Chỉ là...nếu anh không quay lại",
                boundingBox: CGRect(x: 0.24, y: 0.42, width: 0.56, height: 0.034),
                confidence: 0.93
            ),
            RecognizedScreenText(
                text: "Người đi sẽ là em",
                boundingBox: CGRect(x: 0.24, y: 0.355, width: 0.34, height: 0.034),
                confidence: 0.92
            )
        ]

        let regions = ImageTranslationRegionBuilder.regions(from: inputs)

        XCTAssertEqual(regions.count, 2)
    }

    func testImageTranslationRegionBuilderUsesImageBridgeToKeepSeparateMessengerBubbles() throws {
        let image = try XCTUnwrap(
            makeImageTranslationBridgeFixture(
                bubbleRects: [
                    CGRect(x: 0.13, y: 0.794, width: 0.30, height: 0.034),
                    CGRect(x: 0.13, y: 0.735, width: 0.50, height: 0.041)
                ],
                bubbleColor: UIColor(red: 0.20, green: 0.20, blue: 0.20, alpha: 1)
            )
        )
        let inputs = [
            RecognizedScreenText(
                text: "Em ốm rồi",
                boundingBox: CGRect(x: 0.16, y: 0.798, width: 0.214, height: 0.023),
                confidence: 1
            ),
            RecognizedScreenText(
                text: "Em có đặt đồ ăn rồi",
                boundingBox: CGRect(x: 0.159, y: 0.746, width: 0.417, height: 0.031),
                confidence: 1
            )
        ]

        let regions = ImageTranslationRegionBuilder.regions(from: inputs, image: image)

        XCTAssertEqual(regions.map(\.sourceText), ["Em ốm rồi", "Em có đặt đồ ăn rồi"])
    }

    func testImageTranslationRegionBuilderMergesMessengerLinesInsideSameBubble() throws {
        let image = try XCTUnwrap(
            makeImageTranslationBridgeFixture(
                bubbleRects: [
                    CGRect(x: 0.13, y: 0.600, width: 0.52, height: 0.092)
                ],
                bubbleColor: UIColor(red: 0.20, green: 0.20, blue: 0.20, alpha: 1)
            )
        )
        let inputs = [
            RecognizedScreenText(
                text: "Anh cũng phải giữ sức",
                boundingBox: CGRect(x: 0.16, y: 0.655, width: 0.469, height: 0.023),
                confidence: 1
            ),
            RecognizedScreenText(
                text: "khoẻ nhé",
                boundingBox: CGRect(x: 0.16, y: 0.614, width: 0.198, height: 0.023),
                confidence: 1
            )
        ]

        let regions = ImageTranslationRegionBuilder.regions(from: inputs, image: image)

        XCTAssertEqual(regions.count, 1)
        XCTAssertEqual(regions.first?.sourceText, "Anh cũng phải giữ sức khoẻ nhé")
    }

    func testImageTranslationFixtureKeepsDistinctVietnameseChatBubblesSeparate() async throws {
        let environmentFixturePath = ProcessInfo.processInfo.environment["VTRANSLATOR_IMAGE_TRANSLATION_FIXTURE"]
        guard let fixturePath = environmentFixturePath, !fixturePath.isEmpty,
              FileManager.default.fileExists(atPath: fixturePath) else {
            throw XCTSkip("Set VTRANSLATOR_IMAGE_TRANSLATION_FIXTURE to a local Vietnamese chat screenshot to run this test.")
        }
        let image = try XCTUnwrap(UIImage(contentsOfFile: fixturePath), "Fixture image must load.")
        let cgImage = try XCTUnwrap(image.cgImage, "Fixture image must expose a CGImage.")
        let ocrService = ScreenOCRService(
            configuration: ScreenOCRConfiguration(
                maximumTextBlocks: 24,
                recognitionLanguages: ["vi-VN", "zh-Hans", "zh-Hant"],
                filtersScreenTranslatorChrome: false
            )
        )

        let recognizedTexts = try await ocrService.recognizeText(in: cgImage)
        let regions = ImageTranslationRegionBuilder.regions(
            from: recognizedTexts,
            image: cgImage,
            filtersLikelyPhoneChrome: true
        )
        let regionTexts = regions.map(\.sourceText)
        print("IMAGE_TRANSLATION_FIXTURE_RECOGNIZED=\(recognizedTexts.map(\.text))")
        print("IMAGE_TRANSLATION_FIXTURE_RECOGNIZED_BOXES=\(recognizedTexts.map { "\($0.text)|x:\(String(format: "%.4f", $0.boundingBox.minX)) y:\(String(format: "%.4f", $0.boundingBox.minY)) w:\(String(format: "%.4f", $0.boundingBox.width)) h:\(String(format: "%.4f", $0.boundingBox.height)) side:\($0.conversationSide.rawValue)" })")
        print("IMAGE_TRANSLATION_FIXTURE_REGIONS=\(regionTexts)")

        XCTAssertFalse(regionTexts.contains { text in
            text.contains("Chỉ là") && text.contains("Người đi")
        })
        XCTAssertFalse(regionTexts.contains { text in
            text.contains("Người đi") && text.contains("Em đã")
        })
        XCTAssertFalse(regionTexts.contains { text in
            text.contains("Em sẽ đi") && text.contains("em hãy đợi")
        })
        XCTAssertFalse(regionTexts.contains { text in
            text.contains("Tap") || text.contains("Ngọc Anh")
        })
        XCTAssertTrue(regionTexts.contains { text in
            text.contains("Cảm ơn") && text.contains("anh nhé")
        })
        XCTAssertTrue(regionTexts.contains { text in
            text.contains("Chỉ là")
        })
        XCTAssertTrue(regionTexts.contains { text in
            text.contains("Người đi")
        })
    }

    func testImageTranslationReplacementRectCoversOriginalTextArea() {
        let textRect = ImageTranslationOverlayMapper.rect(
            for: CGRect(x: 0.34, y: 0.42, width: 0.34, height: 0.08),
            imageSize: CGSize(width: 300, height: 600),
            containerSize: CGSize(width: 300, height: 600)
        )
        let replacementRect = ImageTranslationOverlayMapper.replacementRect(
            for: CGRect(x: 0.34, y: 0.42, width: 0.34, height: 0.08),
            translatedText: "谢谢你一直为我着想，并准备为我做一切。",
            imageSize: CGSize(width: 300, height: 600),
            containerSize: CGSize(width: 300, height: 600)
        )

        XCTAssertLessThanOrEqual(replacementRect.minX, textRect.minX)
        XCTAssertLessThanOrEqual(replacementRect.minY, textRect.minY)
        XCTAssertGreaterThanOrEqual(replacementRect.width, textRect.width)
        XCTAssertGreaterThanOrEqual(replacementRect.height, textRect.height)
        XCTAssertGreaterThanOrEqual(replacementRect.minX, 0)
        XCTAssertLessThanOrEqual(replacementRect.maxX, 300)
        XCTAssertLessThanOrEqual(replacementRect.maxY, 600)
    }

    func testImageTranslationReplacementRectDoesNotGrowAcrossChatRows() {
        let textRect = ImageTranslationOverlayMapper.rect(
            for: CGRect(x: 0.20, y: 0.38, width: 0.62, height: 0.075),
            imageSize: CGSize(width: 1170, height: 2532),
            containerSize: CGSize(width: 360, height: 779.077)
        )
        let replacementRect = ImageTranslationOverlayMapper.replacementRect(
            for: CGRect(x: 0.20, y: 0.38, width: 0.62, height: 0.075),
            translatedText: "谢谢。我希望能尽早与Chi Minh在一起。",
            imageSize: CGSize(width: 1170, height: 2532),
            containerSize: CGSize(width: 360, height: 779.077)
        )

        XCTAssertLessThanOrEqual(replacementRect.width, textRect.width + 16.1)
        XCTAssertLessThanOrEqual(replacementRect.height, textRect.height + 12.1)
    }

    func testImageTranslationReplacementTextRectStaysInsideOpaqueBackground() {
        let replacementRect = CGRect(x: 48, y: 220, width: 228, height: 58)
        let fontSize = ImageTranslationOverlayMapper.replacementFontSize(
            for: replacementRect,
            translatedText: "谢谢。我希望能尽早与Chi Minh在一起。"
        )
        let textRect = ImageTranslationOverlayMapper.replacementTextRect(
            in: replacementRect,
            fontSize: fontSize
        )
        let green = ImageTranslationOverlayStyler.appearance(
            forAverageRed: 0.25,
            green: 0.72,
            blue: 0.36
        )

        XCTAssertGreaterThan(textRect.minX, replacementRect.minX)
        XCTAssertGreaterThan(textRect.minY, replacementRect.minY)
        XCTAssertLessThan(textRect.maxX, replacementRect.maxX)
        XCTAssertLessThan(textRect.maxY, replacementRect.maxY)
        XCTAssertEqual(green.backgroundAlpha, 1.0)
    }

    func testImageTranslationPhotoReplacementRectExpandsForLongMenuText() {
        let textRect = CGRect(x: 120, y: 260, width: 86, height: 18)
        let replacementRect = ImageTranslationOverlayMapper.photoReplacementRect(
            for: textRect,
            translatedText: "老妇人虾饼第三郡东安会坊",
            fontSize: 10,
            containerSize: CGSize(width: 390, height: 844)
        )

        XCTAssertGreaterThan(replacementRect.width, textRect.width + 45)
        XCTAssertLessThanOrEqual(replacementRect.width, textRect.width + 120)
        XCTAssertGreaterThanOrEqual(replacementRect.height, textRect.height)
        XCTAssertGreaterThanOrEqual(replacementRect.minX, 0)
        XCTAssertLessThanOrEqual(replacementRect.maxX, 390)
    }

    func testImageTranslationPhotoReplacementRectCoversWideSourceRows() {
        let textRect = CGRect(x: 42, y: 520, width: 300, height: 34)
        let replacementRect = ImageTranslationOverlayMapper.photoReplacementRect(
            for: textRect,
            translatedText: "0853 347 347",
            sourceText: "DƯỜNG DÂY NÓNG 0853 347 347",
            fontSize: 18,
            containerSize: CGSize(width: 390, height: 844)
        )

        XCTAssertLessThanOrEqual(replacementRect.minX, textRect.minX)
        XCTAssertGreaterThanOrEqual(replacementRect.maxX, textRect.maxX)
        XCTAssertGreaterThan(replacementRect.width, textRect.width)
        XCTAssertEqual(replacementRect.midX, textRect.midX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(replacementRect.minX, 0)
        XCTAssertLessThanOrEqual(replacementRect.maxX, 390)

        let hotlineRect = ImageTranslationOverlayMapper.photoReplacementRect(
            for: textRect,
            translatedText: "服务热线 0853 347 347",
            sourceText: "DƯỜNG DÂY NÓNG 0853 347 347",
            fontSize: 18,
            containerSize: CGSize(width: 390, height: 844)
        )

        XCTAssertLessThanOrEqual(hotlineRect.minX, textRect.minX)
        XCTAssertGreaterThanOrEqual(hotlineRect.maxX, textRect.maxX)
        XCTAssertGreaterThanOrEqual(hotlineRect.height, textRect.height)
    }

    func testImageTranslationPhotoReplacementRectCoversNearFullWidthParagraphLine() {
        let textRect = CGRect(x: 18, y: 280, width: 354, height: 28)
        let replacementRect = ImageTranslationOverlayMapper.photoReplacementRect(
            for: textRect,
            translatedText: "如果你想在这个领域取得成功，就应专注于真正了解的主题。",
            sourceText: "If you want to become rich on X, focus on a topic you understand.",
            fontSize: 15,
            containerSize: CGSize(width: 390, height: 844)
        )

        XCTAssertLessThanOrEqual(replacementRect.minX, textRect.minX)
        XCTAssertGreaterThanOrEqual(replacementRect.maxX, textRect.maxX)
        XCTAssertGreaterThanOrEqual(replacementRect.height, textRect.height)
        XCTAssertGreaterThanOrEqual(replacementRect.minX, 0)
        XCTAssertLessThanOrEqual(replacementRect.maxX, 390)
    }

    func testImageTranslationReplacementFontSizeStaysConsistentAcrossTallBubbles() {
        let shortTextFont = ImageTranslationOverlayMapper.replacementFontSize(
            for: CGRect(x: 0, y: 0, width: 220, height: 92),
            translatedText: "保持健康，一切顺利。"
        )
        let longTextFont = ImageTranslationOverlayMapper.replacementFontSize(
            for: CGRect(x: 0, y: 0, width: 220, height: 92),
            translatedText: "感谢你总是为我考虑，并为你而准备一切。好的，但也不要给自己太大压力。"
        )

        XCTAssertLessThanOrEqual(longTextFont, shortTextFont)
        XCTAssertLessThanOrEqual(shortTextFont, 22)
        XCTAssertGreaterThanOrEqual(shortTextFont, 13)
    }

    func testImageTranslationReplacementFontSizePreservesSmallTextScale() {
        let smallTextFont = ImageTranslationOverlayMapper.replacementFontSize(
            for: CGRect(x: 0, y: 0, width: 160, height: 14),
            translatedText: "10K"
        )
        let largeTextFont = ImageTranslationOverlayMapper.replacementFontSize(
            for: CGRect(x: 0, y: 0, width: 220, height: 72),
            translatedText: "COM TAM"
        )

        XCTAssertLessThan(smallTextFont, largeTextFont)
        XCTAssertLessThanOrEqual(smallTextFont, 9)
        XCTAssertGreaterThanOrEqual(smallTextFont, 7)
        XCTAssertGreaterThanOrEqual(largeTextFont, 16)
    }

    func testImageTranslationReplacementFontSizeUsesOriginalLineHeightForMultiLineRegions() {
        let fontSize = ImageTranslationOverlayMapper.replacementFontSize(
            for: CGRect(x: 0, y: 0, width: 220, height: 96),
            mappedLineRects: [
                CGRect(x: 0, y: 0, width: 220, height: 14),
                CGRect(x: 0, y: 20, width: 180, height: 14),
                CGRect(x: 0, y: 40, width: 200, height: 14)
            ],
            translatedText: "Small menu text"
        )

        XCTAssertLessThanOrEqual(fontSize, 9)
        XCTAssertGreaterThanOrEqual(fontSize, 7)
    }

    func testImageTranslationUnifiedReplacementFontSizeStaysReadableAcrossRegions() {
        let fontSize = ImageTranslationOverlayMapper.unifiedReplacementFontSize(
            for: [
                CGRect(x: 0, y: 0, width: 220, height: 24),
                CGRect(x: 0, y: 40, width: 220, height: 58),
                CGRect(x: 0, y: 120, width: 220, height: 92)
            ]
        )

        XCTAssertGreaterThanOrEqual(fontSize, 14)
        XCTAssertLessThanOrEqual(fontSize, 16)
    }

    func testImageTranslationOverlayStylerDetectsChatBubbleTone() {
        let green = ImageTranslationOverlayStyler.appearance(
            forAverageRed: 0.25,
            green: 0.72,
            blue: 0.36
        )
        XCTAssertLessThan(green.foregroundRed, 0.2)
        XCTAssertGreaterThan(green.backgroundGreen, green.backgroundRed)

        let dark = ImageTranslationOverlayStyler.appearance(
            forAverageRed: 0.12,
            green: 0.12,
            blue: 0.12
        )
        XCTAssertGreaterThan(dark.foregroundRed, 0.8)
        XCTAssertLessThan(dark.backgroundRed, 0.3)

        let blue = ImageTranslationOverlayStyler.appearance(
            forAverageRed: 0.08,
            green: 0.42,
            blue: 0.92
        )
        XCTAssertGreaterThan(blue.foregroundRed, 0.9)
        XCTAssertGreaterThan(blue.backgroundBlue, blue.backgroundGreen)
        XCTAssertGreaterThan(blue.backgroundGreen, blue.backgroundRed)
    }

    func testImageTranslationOverlayStylerUsesLightPatchForRedMenuPhotos() {
        let redMenu = ImageTranslationOverlayStyler.appearance(
            forAverageRed: 0.72,
            green: 0.05,
            blue: 0.04
        )

        XCTAssertGreaterThan(redMenu.backgroundRed, 0.9)
        XCTAssertGreaterThan(redMenu.backgroundGreen, 0.55)
        XCTAssertLessThan(redMenu.backgroundAlpha, 0.95)
        XCTAssertGreaterThan(redMenu.foregroundRed, redMenu.foregroundGreen)
    }

    func testImageTranslationRegionGrouperMergesOnlyInsideOwningBubble() {
        let leftBubbleID = UUID()
        let rightBubbleID = UUID()
        let leftBubble = CGRect(x: 0.12, y: 0.60, width: 0.42, height: 0.13)
        let rightBubble = CGRect(x: 0.46, y: 0.45, width: 0.42, height: 0.09)
        let lines = [
            ImageTranslationRecognizedLine(
                text: "Bạn đã chuẩn bị gì cho",
                boundingBox: CGRect(x: 0.15, y: 0.68, width: 0.35, height: 0.025),
                confidence: 0.92,
                conversationSide: .left,
                containerID: leftBubbleID,
                containerBoundingBox: leftBubble
            ),
            ImageTranslationRecognizedLine(
                text: "chuyến đi chưa",
                boundingBox: CGRect(x: 0.15, y: 0.63, width: 0.28, height: 0.025),
                confidence: 0.91,
                conversationSide: .left,
                containerID: leftBubbleID,
                containerBoundingBox: leftBubble
            ),
            ImageTranslationRecognizedLine(
                text: "Tôi sẽ đi cùng bạn",
                boundingBox: CGRect(x: 0.49, y: 0.49, width: 0.32, height: 0.025),
                confidence: 0.93,
                conversationSide: .right,
                containerID: rightBubbleID,
                containerBoundingBox: rightBubble
            )
        ]

        let regions = ImageTranslationRegionGrouper.regions(from: lines)

        XCTAssertEqual(regions.count, 2)
        XCTAssertEqual(regions[0].sourceText, "Bạn đã chuẩn bị gì cho chuyến đi chưa")
        XCTAssertEqual(regions[0].textBlockCount, 2)
        XCTAssertEqual(regions[0].lineBoundingBoxes.count, 2)
        XCTAssertEqual(regions[0].containerBoundingBox, leftBubble)
        XCTAssertTrue(leftBubble.containsLoosely(regions[0].containerBoundingBox))
        XCTAssertLessThanOrEqual(regions[0].containerBoundingBox?.height ?? 1, leftBubble.height)
        XCTAssertEqual(regions[1].sourceText, "Tôi sẽ đi cùng bạn")
        XCTAssertEqual(regions[1].containerBoundingBox, rightBubble)
        XCTAssertTrue(rightBubble.containsLoosely(regions[1].containerBoundingBox))
        XCTAssertLessThanOrEqual(regions[1].containerBoundingBox?.height ?? 1, rightBubble.height)
    }

    func testImageTranslationRegionGrouperKeepsAllLinesInNormalDetectedBubbleTogether() {
        let bubbleID = UUID()
        let bubble = CGRect(x: 0.27, y: 0.46, width: 0.66, height: 0.12)
        let lines = [
            ImageTranslationRecognizedLine(
                text: "Đã làm xét nghiệm máu chưa?",
                boundingBox: CGRect(x: 0.31, y: 0.54, width: 0.54, height: 0.018),
                confidence: 0.94,
                conversationSide: .right,
                containerID: bubbleID,
                containerBoundingBox: bubble
            ),
            ImageTranslationRecognizedLine(
                text: "Bé yêu có đau không?",
                boundingBox: CGRect(x: 0.31, y: 0.48, width: 0.45, height: 0.018),
                confidence: 0.93,
                conversationSide: .right,
                containerID: bubbleID,
                containerBoundingBox: bubble
            )
        ]

        let regions = ImageTranslationRegionGrouper.regions(from: lines)

        XCTAssertEqual(regions.count, 1)
        XCTAssertEqual(regions.first?.sourceText, "Đã làm xét nghiệm máu chưa? Bé yêu có đau không?")
        XCTAssertEqual(regions.first?.textBlockCount, 2)
        XCTAssertEqual(regions.first?.containerBoundingBox, bubble)
    }

    func testImageTranslationRegionGrouperMergesAdjacentStandaloneChatLines() {
        let lines = [
            ImageTranslationRecognizedLine(
                text: "Đã làm xét nghiệm máu chưa?",
                boundingBox: CGRect(x: 0.31, y: 0.54, width: 0.54, height: 0.020),
                confidence: 0.94,
                conversationSide: .right
            ),
            ImageTranslationRecognizedLine(
                text: "Bé yêu có đau không?",
                boundingBox: CGRect(x: 0.31, y: 0.508, width: 0.45, height: 0.020),
                confidence: 0.93,
                conversationSide: .right
            )
        ]

        let regions = ImageTranslationRegionGrouper.regions(from: lines)

        XCTAssertEqual(regions.count, 1)
        XCTAssertEqual(regions.first?.sourceText, "Đã làm xét nghiệm máu chưa? Bé yêu có đau không?")
        XCTAssertEqual(regions.first?.textBlockCount, 2)
        XCTAssertEqual(regions.first?.lineBoundingBoxes.count, 2)
        XCTAssertNotNil(regions.first?.containerBoundingBox)
    }

    func testImageTranslationRegionGrouperSplitsRowsInsideOversizedDetectedBubble() {
        let oversizedBubbleID = UUID()
        let oversizedBubble = CGRect(x: 0.12, y: 0.42, width: 0.62, height: 0.22)
        let lines = [
            ImageTranslationRecognizedLine(
                text: "Bạn đã chuẩn bị gì cho",
                boundingBox: CGRect(x: 0.16, y: 0.59, width: 0.42, height: 0.022),
                confidence: 0.92,
                conversationSide: .left,
                containerID: oversizedBubbleID,
                containerBoundingBox: oversizedBubble
            ),
            ImageTranslationRecognizedLine(
                text: "chuyến đi chưa",
                boundingBox: CGRect(x: 0.16, y: 0.55, width: 0.28, height: 0.022),
                confidence: 0.91,
                conversationSide: .left,
                containerID: oversizedBubbleID,
                containerBoundingBox: oversizedBubble
            ),
            ImageTranslationRecognizedLine(
                text: "Bạn phải đi nhiều chuyến bay",
                boundingBox: CGRect(x: 0.16, y: 0.49, width: 0.46, height: 0.022),
                confidence: 0.93,
                conversationSide: .left,
                containerID: oversizedBubbleID,
                containerBoundingBox: oversizedBubble
            ),
            ImageTranslationRecognizedLine(
                text: "như vậy rất mệt",
                boundingBox: CGRect(x: 0.16, y: 0.45, width: 0.30, height: 0.022),
                confidence: 0.9,
                conversationSide: .left,
                containerID: oversizedBubbleID,
                containerBoundingBox: oversizedBubble
            )
        ]

        let regions = ImageTranslationRegionGrouper.regions(from: lines)

        XCTAssertEqual(regions.count, 2)
        XCTAssertEqual(regions[0].sourceText, "Bạn đã chuẩn bị gì cho chuyến đi chưa")
        XCTAssertEqual(regions[1].sourceText, "Bạn phải đi nhiều chuyến bay như vậy rất mệt")
        XCTAssertLessThan(regions[0].containerBoundingBox?.height ?? 1, oversizedBubble.height)
        XCTAssertLessThan(regions[1].containerBoundingBox?.height ?? 1, oversizedBubble.height)
        XCTAssertFalse(regions[0].containerBoundingBox?.intersects(regions[1].containerBoundingBox ?? .zero) ?? true)
    }

    func testImageTranslationChatAnalysisKeepsSupplementalFullImageOCR() {
        let recognizedBubble = ImageTranslationTextRegion(
            sourceText: "Tôi đang chuẩn bị lên máy bay",
            boundingBox: CGRect(x: 0.38, y: 0.55, width: 0.48, height: 0.06),
            confidence: 0.92,
            conversationSide: .right,
            textBlockCount: 1,
            containerBoundingBox: CGRect(x: 0.34, y: 0.53, width: 0.56, height: 0.10),
            lineBoundingBoxes: [CGRect(x: 0.38, y: 0.55, width: 0.48, height: 0.06)]
        )
        let duplicatedFullImageText = ImageTranslationTextRegion(
            sourceText: "Tôi đang chuẩn bị lên máy bay",
            boundingBox: CGRect(x: 0.39, y: 0.552, width: 0.46, height: 0.055),
            confidence: 0.91,
            conversationSide: .right,
            textBlockCount: 1,
            lineBoundingBoxes: [CGRect(x: 0.39, y: 0.552, width: 0.46, height: 0.055)]
        )
        let missedPartnerBubble = ImageTranslationTextRegion(
            sourceText: "Nhưng cũng đỡ hơn ngày hôm qua",
            boundingBox: CGRect(x: 0.12, y: 0.25, width: 0.54, height: 0.06),
            confidence: 0.89,
            conversationSide: .left,
            textBlockCount: 1,
            lineBoundingBoxes: [CGRect(x: 0.12, y: 0.25, width: 0.54, height: 0.06)]
        )

        let merged = ImageTranslationLayoutAnalyzer.mergeChatRegions(
            primary: [recognizedBubble],
            supplemental: [duplicatedFullImageText, missedPartnerBubble]
        )

        XCTAssertEqual(merged.map(\.sourceText), [
            "Tôi đang chuẩn bị lên máy bay",
            "Nhưng cũng đỡ hơn ngày hôm qua"
        ])
    }

    func testImageTranslationGenericRegionGrouperKeepsStackedPhotoRowsSeparate() {
        let lines = [
            ImageTranslationRecognizedLine(
                text: "CƠM TẤM",
                boundingBox: CGRect(x: 0.12, y: 0.70, width: 0.28, height: 0.035),
                confidence: 0.92,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "TRÀ ĐÁ",
                boundingBox: CGRect(x: 0.62, y: 0.70, width: 0.20, height: 0.035),
                confidence: 0.92,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "SƯỜN BÌ",
                boundingBox: CGRect(x: 0.12, y: 0.655, width: 0.26, height: 0.035),
                confidence: 0.91,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "10K",
                boundingBox: CGRect(x: 0.62, y: 0.655, width: 0.12, height: 0.035),
                confidence: 0.89,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "50K",
                boundingBox: CGRect(x: 0.12, y: 0.61, width: 0.12, height: 0.035),
                confidence: 0.89,
                conversationSide: .unknown
            )
        ]

        let regions = ImageTranslationGenericRegionGrouper.regions(from: lines)

        XCTAssertEqual(regions.map(\.sourceText), [
            "CƠM TẤM",
            "TRÀ ĐÁ",
            "SƯỜN BÌ",
            "10K",
            "50K"
        ])
        XCTAssertEqual(regions.map(\.textBlockCount), [1, 1, 1, 1, 1])
        XCTAssertEqual(regions.flatMap(\.lineBoundingBoxes).count, lines.count)
    }

    func testImageTranslationGenericRegionGrouperMergesSameRowFragmentsOnly() {
        let lines = [
            ImageTranslationRecognizedLine(
                text: "NO",
                boundingBox: CGRect(x: 0.18, y: 0.70, width: 0.06, height: 0.030),
                confidence: 0.92,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "SMOKING",
                boundingBox: CGRect(x: 0.255, y: 0.7005, width: 0.16, height: 0.030),
                confidence: 0.92,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "Phí mất thẻ từ",
                boundingBox: CGRect(x: 0.18, y: 0.655, width: 0.22, height: 0.022),
                confidence: 0.90,
                conversationSide: .unknown
            )
        ]

        let regions = ImageTranslationGenericRegionGrouper.regions(from: lines)

        XCTAssertEqual(regions.map(\.sourceText), [
            "NO SMOKING",
            "Phí mất thẻ từ"
        ])
        XCTAssertEqual(regions.map(\.textBlockCount), [2, 1])
    }

    func testImageTranslationGenericRegionGrouperMergesWrappedListItemAroundPriceColumn() {
        let lines = [
            ImageTranslationRecognizedLine(
                text: "Cơm Thịt Rang Cháy Cạnh",
                boundingBox: CGRect(x: 0.186, y: 0.275, width: 0.543, height: 0.028),
                confidence: 0.94,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "56.000",
                boundingBox: CGRect(x: 0.823, y: 0.279, width: 0.139, height: 0.025),
                confidence: 0.93,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "Mắm Tỏi",
                boundingBox: CGRect(x: 0.185, y: 0.254, width: 0.185, height: 0.026),
                confidence: 0.92,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "Extra Rice/ Additional Rice",
                boundingBox: CGRect(x: 0.189, y: 0.232, width: 0.448, height: 0.021),
                confidence: 0.91,
                conversationSide: .unknown
            )
        ]

        let regions = ImageTranslationGenericRegionGrouper.regions(from: lines)

        XCTAssertEqual(regions.count, 2)
        XCTAssertEqual(
            regions.first?.sourceText,
            "Cơm Thịt Rang Cháy Cạnh Mắm Tỏi Extra Rice/ Additional Rice"
        )
        XCTAssertEqual(regions.first?.textBlockCount, 3)
        XCTAssertEqual(regions.last?.sourceText, "56.000")
    }

    func testImageTranslationGenericRegionGrouperMergesCenteredDocumentParagraphLines() {
        let lines = [
            ImageTranslationRecognizedLine(
                text: "Rất vui vì trong thời gian lưu trú bạn đã chọn",
                boundingBox: CGRect(x: 0.14, y: 0.56, width: 0.72, height: 0.026),
                confidence: 0.94,
                conversationSide: .unknown
            ),
            ImageTranslationRecognizedLine(
                text: "những đôi dép và túi giặt này",
                boundingBox: CGRect(x: 0.25, y: 0.535, width: 0.50, height: 0.026),
                confidence: 0.93,
                conversationSide: .unknown
            )
        ]

        let regions = ImageTranslationGenericRegionGrouper.regions(from: lines)

        XCTAssertEqual(regions.count, 1)
        XCTAssertEqual(regions.first?.textBlockCount, 2)
        XCTAssertEqual(
            regions.first?.sourceText,
            "Rất vui vì trong thời gian lưu trú bạn đã chọn những đôi dép và túi giặt này"
        )
    }

    func testImageTranslationGenericRegionGrouperUsesTightPhotoContainers() {
        let lines = [
            ImageTranslationRecognizedLine(
                text: "PASSWORD NET: Oria347347",
                boundingBox: CGRect(x: 0.29, y: 0.568, width: 0.406, height: 0.024),
                confidence: 0.95,
                conversationSide: .unknown
            )
        ]

        let region = ImageTranslationGenericRegionGrouper.regions(from: lines).first

        XCTAssertNotNil(region?.containerBoundingBox)
        XCTAssertLessThanOrEqual(region?.containerBoundingBox?.width ?? 1, 0.44)
        XCTAssertLessThanOrEqual(region?.containerBoundingBox?.height ?? 1, 0.040)
    }

    func testImageTranslationTextFilterSkipsStandaloneNonTranslatableValues() {
        let skipped = [
            "74",
            "56.000",
            "-5.000",
            "93.000đ",
            "$12.99",
            "1x",
            "100G",
            "A",
            "C",
            "A-9J8WFR7WW74MAV",
            "GF-138",
            "50Y1-779.12",
            "X.com"
        ]

        XCTAssertTrue(skipped.allSatisfy { !ImageTranslationTextFilter.shouldTranslate($0) })
    }

    func testImageTranslationTextFilterKeepsTextWithTranslatableMeaning() {
        let translated = [
            "Order Summary",
            "Booking ID",
            "Delivered",
            "Cơm Thịt Rang Cháy Cạnh 100G",
            "Room 138 is ready",
            "I have 2 orders",
            "NO"
        ]

        XCTAssertTrue(translated.allSatisfy(ImageTranslationTextFilter.shouldTranslate))
    }

    func testImageTranslationPhotoReplacementRectsResolveVerticalCollisions() {
        let sources = [
            CGRect(x: 40, y: 100, width: 240, height: 18),
            CGRect(x: 50, y: 124, width: 220, height: 18)
        ]
        let desired = [
            CGRect(x: 30, y: 94, width: 260, height: 34),
            CGRect(x: 35, y: 114, width: 250, height: 36)
        ]

        let resolved = ImageTranslationOverlayMapper.resolvePhotoReplacementRectCollisions(
            desiredRects: desired,
            sourceRects: sources,
            containerSize: CGSize(width: 320, height: 480)
        )

        XCTAssertEqual(resolved.count, 2)
        XCTAssertFalse(resolved[0].intersects(resolved[1]))
        XCTAssertTrue(resolved[0].contains(sources[0]))
        XCTAssertTrue(resolved[1].contains(sources[1]))
    }

    func testImageTranslationPhotoReplacementRectsResolveHorizontalCollisions() {
        let sources = [
            CGRect(x: 20, y: 80, width: 100, height: 22),
            CGRect(x: 132, y: 80, width: 90, height: 22)
        ]
        let desired = [
            CGRect(x: 10, y: 75, width: 135, height: 32),
            CGRect(x: 112, y: 75, width: 130, height: 32)
        ]

        let resolved = ImageTranslationOverlayMapper.resolvePhotoReplacementRectCollisions(
            desiredRects: desired,
            sourceRects: sources,
            containerSize: CGSize(width: 260, height: 320)
        )

        XCTAssertFalse(resolved[0].intersects(resolved[1]))
        XCTAssertTrue(resolved[0].contains(sources[0]))
        XCTAssertTrue(resolved[1].contains(sources[1]))
    }

    func testImageTranslationPhotoReplacementRectsSplitOverlappingSourceLines() {
        let sources = [
            CGRect(x: 30, y: 100, width: 240, height: 26),
            CGRect(x: 40, y: 121, width: 220, height: 26)
        ]
        let desired = [
            CGRect(x: 20, y: 94, width: 260, height: 40),
            CGRect(x: 25, y: 113, width: 250, height: 42)
        ]

        let resolved = ImageTranslationOverlayMapper.resolvePhotoReplacementRectCollisions(
            desiredRects: desired,
            sourceRects: sources,
            containerSize: CGSize(width: 320, height: 480)
        )

        XCTAssertFalse(resolved[0].intersects(resolved[1]))
        XCTAssertEqual(resolved[0].maxY, resolved[1].minY, accuracy: 0.001)
    }

    func testImageTranslationChromeFilterRejectsOwnResultUI() {
        XCTAssertTrue(
            ImageTranslationLayoutAnalyzer.isLikelyImageTranslationChrome(
                text: "Image Translation",
                boundingBox: CGRect(x: 0.17, y: 0.884, width: 0.45, height: 0.028)
            )
        )
        XCTAssertTrue(
            ImageTranslationLayoutAnalyzer.isLikelyImageTranslationChrome(
                text: "Speak a reply, translate, and copy.",
                boundingBox: CGRect(x: 0.20, y: 0.065, width: 0.59, height: 0.020)
            )
        )
        XCTAssertFalse(
            ImageTranslationLayoutAnalyzer.isLikelyImageTranslationChrome(
                text: "PASSWORD NET: Oria347347",
                boundingBox: CGRect(x: 0.29, y: 0.568, width: 0.406, height: 0.024)
            )
        )
    }

    func testImageTranslationChatClassifierRejectsLandscapePhotoColorBlocks() throws {
        let image = try XCTUnwrap(
            makeImageTranslationBridgeFixture(
                bubbleRects: [
                    CGRect(x: 0.12, y: 0.60, width: 0.30, height: 0.12),
                    CGRect(x: 0.54, y: 0.40, width: 0.34, height: 0.12)
                ],
                bubbleColor: UIColor(red: 0.24, green: 0.24, blue: 0.24, alpha: 1),
                size: CGSize(width: 320, height: 200)
            )
        )

        let detected = ImageTranslationChatBubbleDetector.detect(in: image)

        XCTAssertGreaterThanOrEqual(detected.count, 2)
        XCTAssertFalse(ImageTranslationLayoutAnalyzer.looksLikeChatScreenshot(detected, image: image))
    }

    func testImageTranslationChatClassifierRejectsCenteredPortraitSignBlocks() throws {
        let image = try XCTUnwrap(
            makeImageTranslationBridgeFixture(
                bubbleRects: [
                    CGRect(x: 0.28, y: 0.72, width: 0.44, height: 0.06),
                    CGRect(x: 0.26, y: 0.56, width: 0.48, height: 0.07),
                    CGRect(x: 0.30, y: 0.40, width: 0.40, height: 0.06)
                ],
                bubbleColor: UIColor(red: 0.24, green: 0.24, blue: 0.24, alpha: 1),
                size: CGSize(width: 200, height: 400)
            )
        )

        let detected = ImageTranslationChatBubbleDetector.detect(in: image)

        XCTAssertGreaterThanOrEqual(detected.count, 3)
        XCTAssertFalse(ImageTranslationLayoutAnalyzer.looksLikeChatScreenshot(detected, image: image))
    }

    func testImageTranslationChatClassifierAcceptsWideSideAnchoredBubbles() throws {
        let image = try XCTUnwrap(
            makeImageTranslationBridgeFixture(
                bubbleRects: [
                    CGRect(x: 0.10, y: 0.72, width: 0.70, height: 0.07),
                    CGRect(x: 0.27, y: 0.54, width: 0.63, height: 0.08),
                    CGRect(x: 0.11, y: 0.36, width: 0.66, height: 0.07)
                ],
                bubbleColor: UIColor(red: 0.24, green: 0.24, blue: 0.24, alpha: 1),
                size: CGSize(width: 200, height: 420)
            )
        )

        let detected = ImageTranslationChatBubbleDetector.detect(in: image)

        XCTAssertGreaterThanOrEqual(detected.count, 3)
        XCTAssertTrue(detected.contains { $0.conversationSide == .left })
        XCTAssertTrue(detected.contains { $0.conversationSide == .right })
        XCTAssertTrue(ImageTranslationLayoutAnalyzer.looksLikeChatScreenshot(detected, image: image))
    }

    func testImageTranslationChatClassifierRejectsOrderScreenWithFullWidthAction() throws {
        let image = try XCTUnwrap(
            makeImageTranslationBridgeFixture(
                bubbleRects: [
                    CGRect(x: 0.08, y: 0.74, width: 0.54, height: 0.06),
                    CGRect(x: 0.72, y: 0.74, width: 0.20, height: 0.06),
                    CGRect(x: 0.10, y: 0.52, width: 0.58, height: 0.07),
                    CGRect(x: 0.74, y: 0.52, width: 0.18, height: 0.07),
                    CGRect(x: 0.05, y: 0.22, width: 0.90, height: 0.08)
                ],
                bubbleColor: UIColor(red: 0.25, green: 0.68, blue: 0.38, alpha: 1),
                size: CGSize(width: 200, height: 420)
            )
        )

        let detected = ImageTranslationChatBubbleDetector.detect(in: image)

        XCTAssertGreaterThanOrEqual(detected.count, 5)
        XCTAssertFalse(ImageTranslationLayoutAnalyzer.looksLikeChatScreenshot(detected, image: image))
    }

    func testImageTranslationChatClassifierRejectsListRowsWithOpposingColumns() throws {
        let image = try XCTUnwrap(
            makeImageTranslationBridgeFixture(
                bubbleRects: [
                    CGRect(x: 0.08, y: 0.72, width: 0.52, height: 0.06),
                    CGRect(x: 0.73, y: 0.72, width: 0.19, height: 0.06),
                    CGRect(x: 0.09, y: 0.51, width: 0.55, height: 0.07),
                    CGRect(x: 0.74, y: 0.51, width: 0.18, height: 0.07),
                    CGRect(x: 0.10, y: 0.31, width: 0.50, height: 0.06)
                ],
                bubbleColor: UIColor(red: 0.24, green: 0.24, blue: 0.24, alpha: 1),
                size: CGSize(width: 200, height: 420)
            )
        )

        let detected = ImageTranslationChatBubbleDetector.detect(in: image)

        XCTAssertGreaterThanOrEqual(detected.count, 5)
        XCTAssertFalse(ImageTranslationLayoutAnalyzer.looksLikeChatScreenshot(detected, image: image))
    }

    func testImageTranslationReplacementRectStaysInsideOwningBubble() {
        let imageSize = CGSize(width: 300, height: 600)
        let displaySize = CGSize(width: 300, height: 600)
        let textBox = CGRect(x: 0.20, y: 0.50, width: 0.66, height: 0.08)
        let owningBubble = CGRect(x: 0.18, y: 0.46, width: 0.44, height: 0.16)
        let replacementRect = ImageTranslationOverlayMapper.replacementRect(
            for: textBox,
            translatedText: "这是一段很长的翻译文本，必须被限制在自己的气泡里。",
            imageSize: imageSize,
            containerSize: displaySize,
            clippingBoundingBox: owningBubble
        )
        let bubbleRect = ImageTranslationOverlayMapper.rect(
            for: owningBubble,
            imageSize: imageSize,
            containerSize: displaySize
        )

        XCTAssertGreaterThanOrEqual(replacementRect.minX, bubbleRect.minX - 0.001)
        XCTAssertGreaterThanOrEqual(replacementRect.minY, bubbleRect.minY - 0.001)
        XCTAssertLessThanOrEqual(replacementRect.maxX, bubbleRect.maxX + 0.001)
        XCTAssertLessThanOrEqual(replacementRect.maxY, bubbleRect.maxY + 0.001)
    }

    func testImageTranslationReplacementRectFillsOwningBubbleToHideSourceText() {
        let imageSize = CGSize(width: 300, height: 600)
        let displaySize = CGSize(width: 300, height: 600)
        let textBox = CGRect(x: 0.34, y: 0.52, width: 0.22, height: 0.04)
        let owningBubble = CGRect(x: 0.28, y: 0.49, width: 0.52, height: 0.10)
        let replacementRect = ImageTranslationOverlayMapper.replacementRect(
            for: textBox,
            translatedText: "已经做血液检查了吗？",
            imageSize: imageSize,
            containerSize: displaySize,
            clippingBoundingBox: owningBubble
        )
        let textRect = ImageTranslationOverlayMapper.rect(
            for: textBox,
            imageSize: imageSize,
            containerSize: displaySize
        )
        let bubbleRect = ImageTranslationOverlayMapper.rect(
            for: owningBubble,
            imageSize: imageSize,
            containerSize: displaySize
        )

        XCTAssertLessThan(replacementRect.minX, textRect.minX)
        XCTAssertGreaterThan(replacementRect.maxX, textRect.maxX)
        XCTAssertGreaterThan(replacementRect.width, textRect.width * 2)
        XCTAssertEqual(replacementRect.minX, bubbleRect.minX + 2, accuracy: 0.001)
        XCTAssertEqual(replacementRect.maxX, bubbleRect.maxX - 2, accuracy: 0.001)
    }

    func testImageTranslationChatBubbleDetectorFindsSyntheticMessengerBubbles() throws {
        let image = try XCTUnwrap(
            makeImageTranslationBridgeFixture(
                bubbleRects: [
                    CGRect(x: 0.12, y: 0.72, width: 0.34, height: 0.07),
                    CGRect(x: 0.45, y: 0.56, width: 0.43, height: 0.08),
                    CGRect(x: 0.12, y: 0.42, width: 0.50, height: 0.08)
                ],
                bubbleColor: UIColor(red: 0.22, green: 0.22, blue: 0.22, alpha: 1)
            )
        )

        let bubbles = ImageTranslationChatBubbleDetector.detect(in: image)

        XCTAssertGreaterThanOrEqual(bubbles.count, 3)
        XCTAssertTrue(bubbles.contains { $0.conversationSide == .left })
        XCTAssertTrue(bubbles.contains { $0.conversationSide == .right })
        XCTAssertFalse(bubbles.contains { $0.boundingBox.maxY > 0.90 })
        XCTAssertFalse(bubbles.contains { $0.boundingBox.minY < 0.08 })
    }

    func testImageTranslationChatBubbleDetectorFindsProvidedMessengerFixtureWhenAvailable() throws {
        let environmentFixturePath = ProcessInfo.processInfo.environment["VTRANSLATOR_IMAGE_TRANSLATION_FIXTURE"]
        guard let fixturePath = environmentFixturePath, !fixturePath.isEmpty,
              FileManager.default.fileExists(atPath: fixturePath) else {
            throw XCTSkip("Set VTRANSLATOR_IMAGE_TRANSLATION_FIXTURE to a local Messenger screenshot fixture to run this test.")
        }
        let image = try XCTUnwrap(UIImage(contentsOfFile: fixturePath)?.cgImage)

        let bubbles = ImageTranslationChatBubbleDetector.detect(in: image)
        print("IMAGE_TRANSLATION_BUBBLES=\(bubbles.map { "x:\(String(format: "%.4f", $0.boundingBox.minX)) y:\(String(format: "%.4f", $0.boundingBox.minY)) w:\(String(format: "%.4f", $0.boundingBox.width)) h:\(String(format: "%.4f", $0.boundingBox.height)) side:\($0.conversationSide.rawValue) confidence:\(String(format: "%.3f", $0.confidence))" })")

        XCTAssertGreaterThanOrEqual(bubbles.count, environmentFixturePath?.isEmpty == false ? 3 : 6)
        XCTAssertTrue(bubbles.contains { $0.conversationSide == .left })
        XCTAssertTrue(bubbles.contains { $0.conversationSide == .right })
        XCTAssertFalse(bubbles.contains { $0.boundingBox.maxY > 0.90 })
        XCTAssertFalse(bubbles.contains { $0.boundingBox.minY < 0.08 })
        XCTAssertTrue(ImageTranslationLayoutAnalyzer.looksLikeChatScreenshot(bubbles, image: image))
    }

    private func makeImageTranslationBridgeFixture(
        bubbleRects: [CGRect],
        bubbleColor: UIColor,
        size: CGSize = CGSize(width: 100, height: 200)
    ) -> CGImage? {
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            context.cgContext.setFillColor(UIColor.black.cgColor)
            context.cgContext.fill(CGRect(origin: .zero, size: size))

            context.cgContext.setFillColor(bubbleColor.cgColor)
            for bubbleRect in bubbleRects {
                let pixelRect = pixelRect(forVisionRect: bubbleRect, imageSize: size)
                let path = UIBezierPath(roundedRect: pixelRect, cornerRadius: 6)
                context.cgContext.addPath(path.cgPath)
                context.cgContext.fillPath()
            }
        }
        return image.cgImage
    }

    private func pixelRect(forVisionRect rect: CGRect, imageSize: CGSize) -> CGRect {
        let normalized = rect.standardized
        return CGRect(
            x: normalized.minX * imageSize.width,
            y: (1 - normalized.maxY) * imageSize.height,
            width: normalized.width * imageSize.width,
            height: normalized.height * imageSize.height
        )
    }

    func testScreenOCRTextFilterIgnoresOwnPiPAndStatusText() {
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("Screen Translator"))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("Translated 6 text blocks"))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("屏幕翻译器"))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("01:30"))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("01-37-"))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("74"))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("Translated by Weixin"))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("Screen Translator", boundingBox: CodableRect(x: 0.05, y: 0.85, width: 0.5, height: 0.1)))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("Any top overlay text", boundingBox: CodableRect(x: 0.05, y: 0.7, width: 0.5, height: 0.1)))
        XCTAssertTrue(ScreenOCRTextFilter.shouldIgnore("Message", boundingBox: CodableRect(x: 0.1, y: 0.02, width: 0.4, height: 0.04)))
        XCTAssertFalse(
            ScreenOCRTextFilter.shouldIgnore(
                "This message says how much the monthly rent for this room is?"
            )
        )
        XCTAssertFalse(
            ScreenOCRTextFilter.shouldIgnore(
                "Tôi hỏi lại rồi, đồng tiền đó là của em gái tôi",
                boundingBox: CodableRect(x: 0.15, y: 0.45, width: 0.7, height: 0.08)
            )
        )
        XCTAssertFalse(
            ScreenOCRTextFilter.shouldIgnore(
                "The same room has rental price is 13 millions per month."
            )
        )
    }

    func testScreenOCRDeduplicatesFiltersAndLimitsBlocks() {
        let configuration = ScreenOCRConfiguration(
            minimumTextLength: 3,
            minimumConfidence: 0.4,
            maximumTextBlocks: 2
        )
        let inputs = [
            RecognizedScreenText(text: "Hi", boundingBox: CGRect(x: 0, y: 0.9, width: 0.2, height: 0.1), confidence: 0.9),
            RecognizedScreenText(text: "Hello   World", boundingBox: CGRect(x: 0, y: 0.55, width: 0.5, height: 0.1), confidence: 0.9),
            RecognizedScreenText(text: "hello world", boundingBox: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.1), confidence: 0.9),
            RecognizedScreenText(text: "Too faint", boundingBox: CGRect(x: 0, y: 0.45, width: 0.5, height: 0.1), confidence: 0.1),
            RecognizedScreenText(text: "Translate this", boundingBox: CGRect(x: 0, y: 0.4, width: 0.5, height: 0.1), confidence: 0.9),
            RecognizedScreenText(text: "Ignored third", boundingBox: CGRect(x: 0, y: 0.35, width: 0.5, height: 0.1), confidence: 0.9)
        ]

        let result = ScreenOCRService.deduplicateAndLimit(inputs, configuration: configuration)

        XCTAssertEqual(result.map(\.text), ["Hello   World", "Translate this"])
    }

    func testImageTranslationOCRKeepsTopImageTextWithoutScreenChromeFilter() {
        let topImageText = RecognizedScreenText(
            text: "Cảm ơn anh vì luôn nghĩ cho em",
            boundingBox: CGRect(x: 0.24, y: 0.69, width: 0.54, height: 0.08),
            confidence: 0.92
        )
        let screenConfiguration = ScreenOCRConfiguration()
        let imageConfiguration = ScreenOCRConfiguration(filtersScreenTranslatorChrome: false)

        XCTAssertTrue(ScreenOCRService.deduplicateAndLimit([topImageText], configuration: screenConfiguration).isEmpty)
        XCTAssertEqual(
            ScreenOCRService.deduplicateAndLimit([topImageText], configuration: imageConfiguration).map(\.text),
            ["Cảm ơn anh vì luôn nghĩ cho em"]
        )
    }

    func testShortcutScreenshotStoreSavesAndConsumesPendingImageOnce() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ShortcutScreenshotStore(rootDirectory: root)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let pending = try store.savePendingImage(
            data: Self.onePixelPNG,
            suggestedFilename: "screen.png",
            contentType: .png,
            now: now
        )
        let imageURL = store.imageURL(for: pending)

        XCTAssertTrue(FileManager.default.fileExists(atPath: imageURL.path))

        let consumed = try XCTUnwrap(store.consumePendingScreenshot(now: now.addingTimeInterval(1)))
        XCTAssertEqual(consumed.id, pending.id)
        XCTAssertEqual(consumed.imageURL, imageURL)
        XCTAssertNil(try store.consumePendingScreenshot(now: now.addingTimeInterval(2)))
    }

    func testShortcutScreenshotTracePersistsPerformanceStages() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ShortcutScreenshotStore(rootDirectory: root)
        let startedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let trace = ShortcutScreenshotTrace(
            translationStartedAt: startedAt,
            ocrStartedAt: startedAt.addingTimeInterval(0.1),
            ocrFinishedAt: startedAt.addingTimeInterval(1.6),
            translationBackendStartedAt: startedAt.addingTimeInterval(1.7),
            translationBackendFinishedAt: startedAt.addingTimeInterval(5.2),
            translationFinishedAt: startedAt.addingTimeInterval(5.3),
            ocrTotalSeconds: 1.5,
            ocrBubbleDetectionSeconds: 0.02,
            ocrBubbleSeconds: 0.8,
            ocrFallbackSeconds: 0.7,
            ocrGroupingSeconds: 0.01,
            ocrUsedChatPath: true,
            recognizedLineCount: 8,
            regionCount: 4,
            translationProvider: AIBackendProvider.mlxLLM.rawValue,
            translationModelRepo: "illitan/Hy-MT2-1.8B-4bit",
            translationModelLoadSeconds: 2.2,
            translationGenerationSeconds: 1.3,
            translationBatchCount: 1,
            status: "passed"
        )

        try store.writeTraceReport(trace)
        let data = try Data(
            contentsOf: root.appendingPathComponent("last-shortcut-screenshot-trace.json")
        )
        let decoded = try JSONDecoder().decode(ShortcutScreenshotTrace.self, from: data)

        XCTAssertEqual(decoded, trace)
    }

    func testShortcutScreenshotStoreRemovesExpiredPendingImage() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ShortcutScreenshotStore(rootDirectory: root)
        let oldDate = Date(timeIntervalSince1970: 1_800_000_000)
        let pending = try store.savePendingImage(data: Self.onePixelPNG, contentType: .png, now: oldDate)
        let imageURL = store.imageURL(for: pending)
        let later = oldDate.addingTimeInterval(ShortcutScreenshotStore.staleScreenshotInterval + 1)

        XCTAssertNil(try store.consumePendingScreenshot(now: later))
        XCTAssertFalse(FileManager.default.fileExists(atPath: imageURL.path))
    }

    func testShortcutScreenshotStoreRejectsNonImageData() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ShortcutScreenshotStore(rootDirectory: root)

        XCTAssertThrowsError(
            try store.savePendingImage(data: Data("not an image".utf8), suggestedFilename: "note.txt", contentType: .plainText)
        ) { error in
            XCTAssertEqual(error as? ShortcutScreenshotStore.StoreError, .unsupportedImageData)
        }
    }

    @available(iOS 17.0, *)
    func testTranslateScreenshotIntentRejectsNonImageFile() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ShortcutScreenshotStore(rootDirectory: root)
        let file = IntentFile(data: Data("hello".utf8), filename: "note.txt", type: .plainText)

        XCTAssertThrowsError(try TranslateScreenshotIntent.save(file, store: store)) { error in
            XCTAssertEqual(error as? ShortcutScreenshotStore.StoreError, .unsupportedImageData)
        }
    }

    func testScreenOCRMergesAdjacentLinesWithoutMixingScripts() {
        let latinTop = RecognizedScreenText(
            text: "I was wondering how much the monthly",
            boundingBox: CGRect(x: 0.16, y: 0.46, width: 0.64, height: 0.035),
            confidence: 0.92
        )
        let latinBottom = RecognizedScreenText(
            text: "rent for this room is?",
            boundingBox: CGRect(x: 0.16, y: 0.42, width: 0.42, height: 0.035),
            confidence: 0.9
        )
        let chineseBottom = RecognizedScreenText(
            text: "这个房间租金是多少？",
            boundingBox: CGRect(x: 0.16, y: 0.38, width: 0.5, height: 0.035),
            confidence: 0.9
        )

        let merged = ScreenOCRService.mergeAdjacentLines([latinTop, latinBottom, chineseBottom])

        XCTAssertEqual(merged.map(\.text), [
            "I was wondering how much the monthly rent for this room is?",
            "这个房间租金是多少？"
        ])
    }

    func testScreenOCRDoesNotMergeDifferentConversationSides() {
        let leftLine = RecognizedScreenText(
            text: "Xin chào",
            boundingBox: CGRect(x: 0.12, y: 0.46, width: 0.32, height: 0.035),
            confidence: 0.92,
            conversationSide: .left
        )
        let rightLine = RecognizedScreenText(
            text: "Tôi ổn",
            boundingBox: CGRect(x: 0.56, y: 0.42, width: 0.32, height: 0.035),
            confidence: 0.9,
            conversationSide: .right
        )

        let merged = ScreenOCRService.mergeAdjacentLines([leftLine, rightLine])

        XCTAssertEqual(merged.map(\.conversationSide), [.left, .right])
        XCTAssertEqual(merged.map(\.text), ["Xin chào", "Tôi ổn"])
    }

    func testScreenOCRCropMapperConvertsCropCoordinatesToFullScreen() {
        let mapped = ScreenOCRCropMapper.map(
            localBoundingBox: CodableRect(x: 0.25, y: 0.5, width: 0.5, height: 0.2),
            in: CodableRect(x: 0.1, y: 0.2, width: 0.6, height: 0.3)
        )

        XCTAssertEqual(mapped.x, 0.25, accuracy: 0.0001)
        XCTAssertEqual(mapped.y, 0.35, accuracy: 0.0001)
        XCTAssertEqual(mapped.width, 0.3, accuracy: 0.0001)
        XCTAssertEqual(mapped.height, 0.06, accuracy: 0.0001)
    }

    func testScreenTranslatorFrameThrottleSkipsDuplicateAndFastFrames() {
        let frameID = UUID()
        let nextFrameID = UUID()
        let now = Date(timeIntervalSince1970: 100)

        XCTAssertTrue(
            ScreenTranslatorController.shouldProcessFrame(
                lastFrameID: nil,
                candidateFrameID: frameID,
                lastProcessedAt: nil,
                now: now,
                interval: 1.5
            )
        )
        XCTAssertFalse(
            ScreenTranslatorController.shouldProcessFrame(
                lastFrameID: frameID,
                candidateFrameID: frameID,
                lastProcessedAt: now.addingTimeInterval(-4),
                now: now,
                interval: 1.5
            )
        )
        XCTAssertFalse(
            ScreenTranslatorController.shouldProcessFrame(
                lastFrameID: frameID,
                candidateFrameID: nextFrameID,
                lastProcessedAt: now.addingTimeInterval(-0.7),
                now: now,
                interval: 1.5
            )
        )
        XCTAssertTrue(
            ScreenTranslatorController.shouldProcessFrame(
                lastFrameID: frameID,
                candidateFrameID: nextFrameID,
                lastProcessedAt: now.addingTimeInterval(-2),
                now: now,
                interval: 1.5
            )
        )
    }

    func testScreenTranslationRouteOnlyAttemptsReadySupportedModel() {
        let english = LanguageCatalog.language(for: "en")
        let vietnamese = LanguageCatalog.language(for: "vi")
        let chinese = LanguageCatalog.language(for: "zh")

        XCTAssertTrue(
            ScreenTranslationService.shouldAttemptLocalTranslation(
                selectedRepo: ModelManager.hyMT3Repo,
                translationState: .ready,
                sourceLanguage: vietnamese,
                targetLanguage: chinese
            )
        )
        XCTAssertFalse(
            ScreenTranslationService.shouldAttemptLocalTranslation(
                selectedRepo: ModelManager.hyMT3Repo,
                translationState: .unloaded,
                sourceLanguage: vietnamese,
                targetLanguage: chinese
            )
        )
        XCTAssertFalse(
            ScreenTranslationService.shouldAttemptLocalTranslation(
                selectedRepo: "mlx-community/Qwen3-0.6B-4bit",
                translationState: .ready,
                sourceLanguage: vietnamese,
                targetLanguage: chinese
            )
        )
        XCTAssertFalse(
            ScreenTranslationService.shouldAttemptLocalTranslation(
                selectedRepo: ModelManager.hyMT3Repo,
                translationState: .ready,
                sourceLanguage: english,
                targetLanguage: english
            )
        )
    }

    func testScreenTranslatorFrameRendererHandlesEmptyAndCaptionInput() {
        let empty = ScreenTranslatorFrameRenderer.renderImage(
            captions: [],
            status: "Ready",
            size: CGSize(width: 320, height: 180)
        )
        XCTAssertNotNil(empty)

        let caption = ScreenTranslationCaption(
            sourceText: "Hello",
            translatedText: "你好",
            sourceLanguageCode: "en",
            targetLanguageCode: "zh",
            provider: .appleTranslation,
            conversationSide: .right
        )
        XCTAssertEqual(caption.conversationSide, .right)

        let rendered = ScreenTranslatorFrameRenderer.renderImage(
            captions: [caption],
            status: "Translated",
            size: CGSize(width: 320, height: 180)
        )
        XCTAssertNotNil(rendered)
    }

    @MainActor
    func testTranslationHistoryStoreDeduplicatesCapsAndClears() {
        let suiteName = "VTranslatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TranslationHistoryStore(defaults: defaults)
        let duplicate = TranslationHistoryRecord(
            mode: .copyIsland,
            sourceText: "Hello",
            translatedText: "你好",
            sourceLanguageCode: "en",
            targetLanguageCode: "zh",
            provider: .mlxLLM,
            timestamp: Date(timeIntervalSince1970: 1)
        )
        store.append(duplicate)
        store.append(duplicate)
        XCTAssertEqual(store.records.count, 1)

        for index in 0..<120 {
            store.append(
                TranslationHistoryRecord(
                    mode: .textTranslation,
                    sourceText: "source \(index)",
                    translatedText: "target \(index)",
                    sourceLanguageCode: "en",
                    targetLanguageCode: "zh",
                    provider: .mlxLLM,
                    timestamp: Date(timeIntervalSince1970: TimeInterval(index + 2))
                )
            )
        }

        XCTAssertEqual(store.records.count, TranslationHistoryStore.maxRecordCount)
        XCTAssertEqual(store.records.first?.sourceText, "source 119")

        let storedID = try! XCTUnwrap(store.records.first?.id)
        store.remove(id: storedID)
        XCTAssertFalse(store.records.contains { $0.id == storedID })

        let reloadedStore = TranslationHistoryStore(defaults: defaults)
        XCTAssertEqual(reloadedStore.records.count, TranslationHistoryStore.maxRecordCount - 1)

        store.clear()
        XCTAssertTrue(store.records.isEmpty)
    }

    @MainActor
    func testVoiceReplyControllerUsesPrimaryToPartnerAndStoresCopiedResult() async throws {
        VoiceReplySessionCache.resetForTesting()
        let source = LanguageCatalog.language(for: "en")
        let target = LanguageCatalog.language(for: "vi")
        var didStartRecording = false
        var requestedPair: (source: String, target: String)?
        var copiedTexts: [String] = []
        var historyRecords: [TranslationHistoryRecord] = []

        let controller = VoiceReplyController(
            sourceLanguageProvider: { source },
            targetLanguageProvider: { target },
            startRecording: {
                didStartRecording = true
            },
            finishRecordingAndTranslate: { source, target, onStage in
                requestedPair = (source.code, target.code)
                onStage(.asrStarted)
                onStage(.translationStarted(sourceText: "hello", sourceLanguage: source, targetLanguage: target))
                return (
                    SpeechRecognitionResult(
                        text: "hello",
                        languageCode: source.code,
                        provider: .mlxSpeech,
                        confidence: 0.9
                    ),
                    TranslationResult(
                        sourceText: "hello",
                        translatedText: "xin chao",
                        sourceLanguage: source,
                        targetLanguage: target,
                        provider: .mlxLLM
                    )
                )
            },
            cancelRecording: {},
            translateEditedText: { _, _, _ in
                throw VTranslatorError.operationFailed("Edited retry should not run for this test.")
            },
            speakText: { _, _ in },
            copyText: { text in
                copiedTexts.append(text)
                return true
            },
            appendHistory: { record in
                historyRecords.append(record)
            }
        )

        controller.startHoldRecording()
        XCTAssertTrue(didStartRecording)
        XCTAssertEqual(controller.state, .listening)

        controller.finishHoldRecording()
        try await waitForVoiceReplyState(.copied, controller: controller)

        XCTAssertEqual(requestedPair?.source, "en")
        XCTAssertEqual(requestedPair?.target, "vi")
        XCTAssertEqual(copiedTexts, ["xin chao"])
        XCTAssertEqual(controller.result?.sourceText, "hello")
        XCTAssertEqual(controller.result?.translatedText, "xin chao")
        XCTAssertEqual(controller.result?.speechProvider, .mlxSpeech)
        XCTAssertEqual(controller.result?.translationProvider, .mlxLLM)
        XCTAssertEqual(controller.result?.didCopy, true)
        XCTAssertEqual(historyRecords.count, 1)
        XCTAssertEqual(historyRecords.first?.mode, .voiceReply)
        XCTAssertEqual(historyRecords.first?.sourceLanguageCode, "en")
        XCTAssertEqual(historyRecords.first?.targetLanguageCode, "vi")
        XCTAssertEqual(historyRecords.first?.provider, .mlxLLM)
    }

    @MainActor
    func testVoiceReplyControllerCanReverseCurrentTranslationDirection() async throws {
        VoiceReplySessionCache.resetForTesting()
        let defaultSource = LanguageCatalog.language(for: "vi")
        let defaultTarget = LanguageCatalog.language(for: "zh")
        let replySource = LanguageCatalog.language(for: "zh")
        let replyTarget = LanguageCatalog.language(for: "vi")
        var requestedPair: (source: String, target: String)?
        var copiedTexts: [String] = []

        let controller = VoiceReplyController(
            sourceLanguageProvider: { defaultSource },
            targetLanguageProvider: { defaultTarget },
            startRecording: {},
            finishRecordingAndTranslate: { source, target, _ in
                requestedPair = (source.code, target.code)
                return (
                    SpeechRecognitionResult(
                        text: "我等你",
                        languageCode: source.code,
                        provider: .mlxSpeech,
                        confidence: 0.9
                    ),
                    TranslationResult(
                        sourceText: "我等你",
                        translatedText: "Em doi anh",
                        sourceLanguage: source,
                        targetLanguage: target,
                        provider: .mlxLLM
                    )
                )
            },
            cancelRecording: {},
            translateEditedText: { text, source, target in
                requestedPair = (source.code, target.code)
                return TranslationResult(
                    sourceText: text,
                    translatedText: "Em doi anh",
                    sourceLanguage: source,
                    targetLanguage: target,
                    provider: .mlxLLM
                )
            },
            speakText: { _, _ in },
            copyText: { text in
                copiedTexts.append(text)
                return true
            },
            appendHistory: { _ in }
        )

        controller.setLanguageDirection(source: replySource, target: replyTarget)
        XCTAssertEqual(controller.sourceLanguage.code, "zh")
        XCTAssertEqual(controller.targetLanguage.code, "vi")

        controller.startHoldRecording()
        controller.finishHoldRecording()
        try await waitForVoiceReplyState(.copied, controller: controller)

        XCTAssertEqual(requestedPair?.source, "zh")
        XCTAssertEqual(requestedPair?.target, "vi")
        XCTAssertEqual(copiedTexts, ["Em doi anh"])
        XCTAssertEqual(controller.result?.sourceLanguageCode, "zh")
        XCTAssertEqual(controller.result?.targetLanguageCode, "vi")
    }

    @MainActor
    func testVoiceReplyControllerDoesNotCopyUnchangedCrossLanguageTranslation() async throws {
        VoiceReplySessionCache.resetForTesting()
        let source = LanguageCatalog.language(for: "zh")
        let target = LanguageCatalog.language(for: "vi")
        var copiedTexts: [String] = []
        var historyRecords: [TranslationHistoryRecord] = []

        let controller = VoiceReplyController(
            sourceLanguageProvider: { source },
            targetLanguageProvider: { target },
            startRecording: {},
            finishRecordingAndTranslate: { source, target, _ in
                (
                    SpeechRecognitionResult(
                        text: "宝贝加油哦。",
                        languageCode: source.code,
                        provider: .mlxSpeech,
                        confidence: 0.9
                    ),
                    TranslationResult(
                        sourceText: "宝贝加油哦。",
                        translatedText: "宝贝加油哦。",
                        sourceLanguage: source,
                        targetLanguage: target,
                        provider: .mlxLLM
                    )
                )
            },
            cancelRecording: {},
            translateEditedText: { _, _, _ in
                throw VTranslatorError.operationFailed("Edited retry should not run for this test.")
            },
            speakText: { _, _ in },
            copyText: { text in
                copiedTexts.append(text)
                return true
            },
            appendHistory: { record in
                historyRecords.append(record)
            }
        )

        controller.startHoldRecording()
        controller.finishHoldRecording()
        try await waitForVoiceReplyState(
            .failed("Translation output matched the recognized text. Edit the recognition text and retry."),
            controller: controller
        )

        XCTAssertEqual(controller.editableSourceText, "宝贝加油哦。")
        XCTAssertNil(controller.result)
        XCTAssertTrue(copiedTexts.isEmpty)
        XCTAssertTrue(historyRecords.isEmpty)
    }

    @MainActor
    func testVoiceReplyEditedRetryTranslatesEditedTextWithoutRecordingAgain() async throws {
        VoiceReplySessionCache.resetForTesting()
        let source = LanguageCatalog.language(for: "zh")
        let target = LanguageCatalog.language(for: "th")
        var finishRecordingCallCount = 0
        var translatedInputs: [String] = []
        var copiedTexts: [String] = []
        var historyRecords: [TranslationHistoryRecord] = []

        let controller = VoiceReplyController(
            sourceLanguageProvider: { source },
            targetLanguageProvider: { target },
            startRecording: {},
            finishRecordingAndTranslate: { _, _, _ in
                finishRecordingCallCount += 1
                throw VTranslatorError.operationFailed("Recording path should not run for edited retry.")
            },
            cancelRecording: {},
            translateEditedText: { text, source, target in
                translatedInputs.append("\(source.code)->\(target.code):\(text)")
                return TranslationResult(
                    sourceText: text,
                    translatedText: "sawasdee",
                    sourceLanguage: source,
                    targetLanguage: target,
                    provider: .appleTranslation
                )
            },
            speakText: { _, _ in },
            copyText: { text in
                copiedTexts.append(text)
                return true
            },
            appendHistory: { record in
                historyRecords.append(record)
            }
        )

        controller.retryWithEditedSourceText("你好")
        try await waitForVoiceReplyState(.copied, controller: controller)

        XCTAssertEqual(finishRecordingCallCount, 0)
        XCTAssertEqual(translatedInputs, ["zh->th:你好"])
        XCTAssertEqual(copiedTexts, ["sawasdee"])
        XCTAssertEqual(controller.result?.sourceText, "你好")
        XCTAssertEqual(controller.result?.translatedText, "sawasdee")
        XCTAssertEqual(controller.result?.speechProvider, nil)
        XCTAssertEqual(controller.result?.translationProvider, .appleTranslation)
        XCTAssertEqual(historyRecords.first?.mode, .voiceReply)
    }

    @MainActor
    func testHyMT2TranslationSmokeWhenEnabled() async throws {
#if !HYMT2_SMOKE
        throw XCTSkip("Build with OTHER_SWIFT_FLAGS='$(inherited) -DHYMT2_SMOKE' to download, load, and translate with Hy-MT2 in the simulator.")
#else
        let suiteName = "VTranslatorTests.HyMT2.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = ModelManager(defaults: defaults)
        await manager.refreshCacheState()

        let hyMT2 = try XCTUnwrap(
            ModelManager.translationModels.first { $0.repo == ModelManager.hyMT3Repo }
        )
        print("HYMT2_SMOKE_DOWNLOAD_START repo=\(hyMT2.repo)")
        await manager.changeTranslationModel(to: hyMT2)

        if case let .error(message) = manager.translationState {
            XCTFail("Hy-MT2 model download failed: \(message)")
            return
        }
        XCTAssertEqual(manager.translationState, .ready)
        print("HYMT2_SMOKE_DOWNLOAD_PASS directory=\(manager.selectedTranslationModelDirectory.path)")

        let engine = TranslationEngine()
        print("HYMT2_SMOKE_LOAD_START")
        try await engine.loadModel(repo: hyMT2.repo, directory: manager.selectedTranslationModelDirectory)
        print("HYMT2_SMOKE_LOAD_PASS")

        let result = try await engine.translate(
            TranslationRequest(
                text: "Hello.",
                sourceLanguage: LanguageCatalog.language(for: "en"),
                targetLanguage: LanguageCatalog.language(for: "zh")
            )
        )

        XCTAssertFalse(result.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        print("HYMT2_SMOKE_TRANSLATE_PASS text=\(result.translatedText)")
#endif
    }

    @MainActor
    private func waitForVoiceReplyState(
        _ expected: VoiceReplyState,
        controller: VoiceReplyController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        for _ in 0..<40 {
            if controller.state == expected {
                return
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Expected VoiceReplyState \(expected), got \(controller.state)", file: file, line: line)
    }

    func testBackendRoutingPolicy() {
        XCTAssertEqual(AIBackendRouter.speechRoute(for: .hybrid), [.mlxLocal, .appleSpeech])
        XCTAssertEqual(AIBackendRouter.speechRoute(for: .appleSpeech), [.appleSpeech, .mlxLocal])
        XCTAssertEqual(
            AIBackendRouter.speechRoute(for: ASRLanguagePreference(backend: .appleSpeech, modelRepo: nil)),
            [.appleSpeech, .mlxLocal]
        )
        XCTAssertEqual(AIBackendRouter.speechRoute(for: .moonshine), [.mlxLocal, .appleSpeech])
        XCTAssertEqual(AIBackendRouter.speechRoute(for: .mlxAudio), [.mlxLocal, .appleSpeech])
        XCTAssertEqual(AIBackendRouter.translationRoute(for: .hybrid), [.mlxLocal, .appleTranslation])
        XCTAssertEqual(AIBackendRouter.translationRoute(for: .appleFoundationModels), [.appleTranslation, .mlxLocal])
        XCTAssertEqual(AIBackendRouter.translationRoute(for: .appleNative), [.appleTranslation])
        XCTAssertEqual(AIBackendRouter.translationRoute(for: .appleTranslation), [.appleTranslation, .mlxLocal])
        XCTAssertEqual(AIBackendRouter.translationRoute(for: .mlxLocal), [.mlxLocal, .appleTranslation])
        XCTAssertEqual(SpeechBackendPreference.allCases, [.hybrid, .mlxAudio, .appleSpeech])
        XCTAssertEqual(AIBackendPreference.allCases, [.hybrid, .appleTranslation, .mlxLocal])
        XCTAssertEqual(TTSBackendPreference.allCases, [.hybrid, .piper, .metaMMS, .system])
    }

    func testTranslationEngineParsesNumberedBatchTranslations() {
        let parsed = TranslationEngine.parseBatchTranslationsForTesting(
            """
            1. 谢谢你一直为我着想。
            2. 只是……如果你不回来
            3. 我会去
            """,
            expectedCount: 3
        )

        XCTAssertEqual(
            parsed,
            [
                "谢谢你一直为我着想。",
                "只是……如果你不回来",
                "我会去"
            ]
        )
        XCTAssertNil(
            TranslationEngine.parseBatchTranslationsForTesting("1. 只有一行", expectedCount: 2)
        )
    }

    func testTranslationEngineCleansLiveTranslationEchoes() {
        let cleaned = TranslationEngine.cleanLiveTranslationForTesting(
            """
            PRIOR_CONTEXT:
            I will go back => 我会回去

            DIRECT_TRANSLATION:
            我现在就回去。

            Source: I will go back now.
            Note: This is a concise translation.
            """,
            sourceText: "I will go back now.",
            targetLanguageCode: "zh",
            context: [
                LiveTranslationContextPair(
                    sourceText: "I will go back",
                    translatedText: "我会回去"
                )
            ]
        )

        XCTAssertEqual(cleaned, "我现在就回去。")
    }

    func testTranslationEngineCapsVerboseLiveTranslation() {
        let source = "We need to leave now and meet them outside."
        let verbose = """
        我们现在得离开，到外面和他们会合。这里需要注意，结合上下文可以理解为说话者正在催促大家行动，语气应该保持自然，并且不要翻译成书面说明。
        """
        let cleaned = TranslationEngine.cleanLiveTranslationForTesting(
            verbose,
            sourceText: source,
            targetLanguageCode: "zh"
        )
        let limit = TranslationEngine.liveTranslationCharacterLimitForTesting(
            sourceText: source,
            targetLanguageCode: "zh"
        )

        XCTAssertLessThanOrEqual(cleaned.count, limit)
        XCTAssertFalse(cleaned.contains("这里需要注意"))
    }

    func testTranslationEngineCapsDraftEnglishLiveTranslation() {
        let source = "我们现在测试实时翻译的延迟，看看它会不会继续监听。"
        let verbose = """
        We are now testing the latency of live translation to see whether it will keep listening continuously, and in this situation the translation should stay concise instead of adding any explanatory wording about the test.
        """
        let cleaned = TranslationEngine.cleanLiveTranslationForTesting(
            verbose,
            sourceText: source,
            targetLanguageCode: "en",
            isFinal: false
        )
        let limit = TranslationEngine.liveTranslationCharacterLimitForTesting(
            sourceText: source,
            targetLanguageCode: "en",
            isFinal: false
        )

        XCTAssertLessThanOrEqual(cleaned.count, limit)
    }

    @MainActor
    func testFaceToFaceFastOfflineSpeechRoutePrioritizesAppleWhenOfflineReady() {
        XCTAssertEqual(
            TranslationPipeline.fastOfflineSpeechRoute(
                appleSpeechOfflineSupported: true,
                mlxSupported: true
            ),
            [.appleSpeech, .mlxLocal]
        )
        XCTAssertEqual(
            TranslationPipeline.fastOfflineSpeechRoute(
                appleSpeechOfflineSupported: false,
                mlxSupported: true
            ),
            [.mlxLocal]
        )
    }

    @MainActor
    func testFaceToFaceTranslationRouteSkipsCachedAppleFailure() {
        TranslationPipeline.resetFastOfflineTranslationFailureCacheForTesting()
        XCTAssertEqual(
            TranslationPipeline.fastOfflineTranslationRoute(
                sourceCode: "en",
                targetCode: "zh",
                localModelReady: true,
                localModelSupportsPair: true
            ),
            [.mlxLocal, .appleTranslation]
        )

        TranslationPipeline.recordFastOfflineAppleTranslationFailure(sourceCode: "en", targetCode: "zh")

        XCTAssertEqual(
            TranslationPipeline.fastOfflineTranslationRoute(
                sourceCode: "en",
                targetCode: "zh",
                localModelReady: true,
                localModelSupportsPair: true
            ),
            [.mlxLocal]
        )
        TranslationPipeline.resetFastOfflineTranslationFailureCacheForTesting()
    }

    @MainActor
    func testSmartTTSUsesLocalVoiceWithoutSystemFallback() {
        var snapshot = AppSettingsSnapshot.defaultValue
        snapshot.ttsBackendPreference = .hybrid

        XCTAssertEqual(
            TranslationPipeline.resolvedTTSBackend(
                snapshot: snapshot,
                languageCode: "zh",
                routePolicy: .fastOfflineFaceToFace
            ),
            .piper
        )

        XCTAssertEqual(
            TranslationPipeline.resolvedTTSBackend(
                snapshot: snapshot,
                languageCode: "vi",
                routePolicy: .fastOfflineFaceToFace
            ),
            .piper
        )

        XCTAssertEqual(
            TranslationPipeline.resolvedTTSBackend(
                snapshot: snapshot,
                languageCode: "ms",
                routePolicy: .fastOfflineFaceToFace
            ),
            .metaMMS
        )

        XCTAssertEqual(
            TranslationPipeline.resolvedTTSBackend(
                snapshot: snapshot,
                languageCode: "th",
                routePolicy: .fastOfflineFaceToFace
            ),
            .metaMMS
        )

        XCTAssertEqual(
            TranslationPipeline.resolvedTTSBackend(
                snapshot: snapshot,
                languageCode: "ja",
                routePolicy: .fastOfflineFaceToFace
            ),
            .system
        )

        snapshot.ttsBackendPreference = .piper
        XCTAssertEqual(
            TranslationPipeline.resolvedTTSBackend(
                snapshot: snapshot,
                languageCode: "zh",
                routePolicy: .fastOfflineFaceToFace
            ),
            .piper
        )

        snapshot.ttsBackendPreference = .hybrid
        snapshot.setTTSLanguagePreference(
            TTSLanguagePreference(
                backend: .piper,
                modelRepo: ModelManager.piperTTSPackRepo,
                voiceID: "zh_CN-huayan-x_low"
            ),
            for: "zh"
        )

        XCTAssertEqual(
            TranslationPipeline.resolvedTTSBackend(
                snapshot: snapshot,
                languageCode: "zh",
                routePolicy: .fastOfflineFaceToFace
            ),
            .piper
        )
    }

    func testFaceToFaceLatencyTraceRecordsStageOffsetsAndProviders() {
        var trace = FaceToFaceLatencyTrace(
            releasedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sourceLanguageCode: "en",
            targetLanguageCode: "zh",
            audioSampleCount: 16_000
        )
        trace.mark(.asrStart, at: Date(timeIntervalSince1970: 1_800_000_000.2))
        trace.recordSpeech(
            SpeechRecognitionResult(
                text: "hello",
                languageCode: "en",
                provider: .appleSpeech,
                confidence: nil
            )
        )
        trace.mark(.translationEnd, at: Date(timeIntervalSince1970: 1_800_000_001.1))
        trace.recordTranslation(
            TranslationResult(
                sourceText: "hello",
                translatedText: "你好",
                sourceLanguage: LanguageCatalog.language(for: "en"),
                targetLanguage: LanguageCatalog.language(for: "zh"),
                provider: .mlxLLM
            )
        )
        trace.mark(.ttsStart, at: Date(timeIntervalSince1970: 1_800_000_001.4))

        XCTAssertEqual(trace.seconds(for: .asrStart)!, 0.2, accuracy: 0.001)
        XCTAssertEqual(trace.releaseToTranslationSeconds!, 1.1, accuracy: 0.001)
        XCTAssertEqual(trace.releaseToSpeechStartSeconds!, 1.4, accuracy: 0.001)
        XCTAssertEqual(trace.speechProvider, .appleSpeech)
        XCTAssertEqual(trace.translationProvider, .mlxLLM)
        XCTAssertEqual(trace.translatedText, "你好")
    }

    private static func requireReady(_ state: ModelState, name: String) throws {
        guard state == .ready else {
            throw VTranslatorError.modelMissing(name)
        }
    }

    private static func warmup(_ block: () async throws -> Int) async -> Double {
        let startedAt = Date()
        _ = try? await block()
        return Date().timeIntervalSince(startedAt)
    }

    private static func measureTTSCase(
        modelName: String,
        repo: String,
        languageCode: String,
        text: String,
        supported: Bool,
        runtimeAvailable: Bool = true,
        unavailableReason: String? = nil,
        generation: () async throws -> Int
    ) async -> TTSBenchmarkResult {
        guard supported else {
            return TTSBenchmarkResult(
                modelName: modelName,
                repo: repo,
                languageCode: languageCode,
                text: text,
                supported: false,
                runtimeAvailable: false,
                success: false,
                elapsedSeconds: nil,
                frames: nil,
                framesPerSecond: nil,
                automaticAccuracyScore: 0,
                error: "unsupported"
            )
        }
        guard runtimeAvailable else {
            return TTSBenchmarkResult(
                modelName: modelName,
                repo: repo,
                languageCode: languageCode,
                text: text,
                supported: true,
                runtimeAvailable: false,
                success: false,
                elapsedSeconds: nil,
                frames: nil,
                framesPerSecond: nil,
                automaticAccuracyScore: 0,
                error: unavailableReason ?? "runtime_unavailable"
            )
        }

        let startedAt = Date()
        do {
            let frames = try await generation()
            let elapsed = Date().timeIntervalSince(startedAt)
            let minReasonableFrames = max(1_000, text.count * 120)
            let success = frames >= minReasonableFrames
            return TTSBenchmarkResult(
                modelName: modelName,
                repo: repo,
                languageCode: languageCode,
                text: text,
                supported: true,
                runtimeAvailable: true,
                success: success,
                elapsedSeconds: elapsed,
                frames: frames,
                framesPerSecond: elapsed > 0 ? Double(frames) / elapsed : nil,
                automaticAccuracyScore: success ? 1 : 0,
                error: success ? nil : "too_few_frames"
            )
        } catch {
            let elapsed = Date().timeIntervalSince(startedAt)
            return TTSBenchmarkResult(
                modelName: modelName,
                repo: repo,
                languageCode: languageCode,
                text: text,
                supported: true,
                runtimeAvailable: true,
                success: false,
                elapsedSeconds: elapsed,
                frames: nil,
                framesPerSecond: nil,
                automaticAccuracyScore: 0,
                error: error.localizedDescription
            )
        }
    }
}

private func testLiveSegmenterFactory(_ settings: AppSettingsSnapshot) -> LiveSpeechSegmenter {
    LiveSpeechSegmenter(
        sampleRate: 10,
        sensitivity: settings.micSensitivity,
        silenceTimeoutSeconds: 0.2,
        preSpeechBufferSeconds: 0,
        minimumSpeechSeconds: 0.1,
        maxSegmentSeconds: 2.0
    )
}

private func testLiveDiarizerSegmenterFactory(_ settings: AppSettingsSnapshot) -> LiveSpeechSegmenter {
    LiveSpeechSegmenter(
        sampleRate: 16_000,
        sensitivity: settings.micSensitivity,
        silenceTimeoutSeconds: 0.08,
        preSpeechBufferSeconds: 0,
        minimumSpeechSeconds: 0.18,
        maxSegmentSeconds: 2.0
    )
}

private func testLiveSpeechChunk(count: Int = 3, phase: Double = 0, amplitude: Double = 0.08) -> [Float] {
    (0..<count).map { index in
        let t = Double(index)
        let envelope = index % 16 < 10 ? 1.0 : 0.30
        let carrier = sin((t * 0.92) + phase) * amplitude
        let second = sin((t * 1.84) + (phase * 0.3)) * amplitude * 0.32
        let consonant = (index % 7 == 0 || index % 11 == 0) ? amplitude * 0.75 : 0
        return Float(((carrier + second) * envelope) + consonant)
    }
}

private func testLiveSilenceChunk(count: Int = 3) -> [Float] {
    Array(repeating: Float(0), count: count)
}

private func syntheticSpeakerAudio(
    fundamental: Double,
    phase: Double,
    sampleRate: Double = 1_000,
    duration: Double = 1.2
) -> [Float] {
    let count = Int(sampleRate * duration)
    var audio: [Float] = []
    audio.reserveCapacity(count)
    for index in 0..<count {
        let time = Double(index) / sampleRate
        let envelopePhase = (2 * Double.pi * 3.2 * time) + phase
        let first = sin((2 * Double.pi * fundamental * time) + phase) * 0.060
        let second = sin((2 * Double.pi * fundamental * 2.0 * time) + (phase * 0.3)) * 0.024
        let third = sin((2 * Double.pi * fundamental * 3.0 * time) + 0.15) * 0.010
        let envelope = 0.65 + (0.25 * sin(envelopePhase))
        audio.append(Float((first + second + third) * envelope))
    }
    return audio
}

private func writeReplayFixtureAudio(sampleRate: Double, seconds: Double) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("vtranslator-replay-fixture-\(UUID().uuidString)")
        .appendingPathExtension("caf")
    guard let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: sampleRate,
        channels: 1,
        interleaved: false
    ) else {
        throw VTranslatorError.operationFailed("Unable to create replay fixture format.")
    }
    let frameCount = AVAudioFrameCount(sampleRate * seconds)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
        throw VTranslatorError.operationFailed("Unable to allocate replay fixture buffer.")
    }
    buffer.frameLength = frameCount
    if let channel = buffer.floatChannelData?[0] {
        for index in 0..<Int(frameCount) {
            channel[index] = sin(Float(index) * 0.08) * 0.08
        }
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
    return url
}

private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("vtranslator-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor
private func waitUntil(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping () -> Bool
) async {
    let step: UInt64 = 20_000_000
    var elapsed: UInt64 = 0
    while elapsed < timeoutNanoseconds {
        if condition() {
            return
        }
        try? await Task.sleep(nanoseconds: step)
        elapsed += step
    }
}

private final class FakeLiveAudioRecorder: LiveAudioRecording {
    var onAudioBufferAvailable: (([Float]) -> Void)?
    var startCount = 0
    var stopCount = 0
    var startError: Error?

    func startRecording() throws {
        if let startError {
            throw startError
        }
        startCount += 1
    }

    func stopRecording() {
        stopCount += 1
    }

    func emit(_ buffer: [Float]) {
        onAudioBufferAvailable?(buffer)
    }
}

private func noHeadphonesRoute() -> AudioRouteManager.RouteStatus {
    AudioRouteManager.RouteStatus(
        hasHeadphones: false,
        inputName: "iPhone Microphone",
        outputName: "iPhone Speaker",
        warning: nil
    )
}

private func headphonesRoute() -> AudioRouteManager.RouteStatus {
    AudioRouteManager.RouteStatus(
        hasHeadphones: true,
        inputName: "iPhone Microphone",
        outputName: "AirPods",
        warning: nil
    )
}

private struct FakeLivePreflightChecker: LiveTranslatePreflightChecking {
    let issue: LiveTranslatePreflightIssue?

    func check(
        sourceLanguage: AppLanguage,
        targetLanguage: AppLanguage,
        outputMode: LiveTranslateOutputMode,
        settings: AppSettingsSnapshot,
        routeStatus: AudioRouteManager.RouteStatus
    ) -> LiveTranslatePreflightIssue? {
        issue
    }
}

@MainActor
private final class FakeLiveTranslationProcessor: LiveTranslationProcessing {
    let fakeSpeechOutput = FakeLiveSpeechOutput()
    var speechOutput: any LiveSpeechOutputControlling { fakeSpeechOutput }
    var error: Error?
    var transcribeError: Error?
    var transcribeErrors: [Error] = []
    var translateError: Error?
    var processCount = 0
    var transcribeCount = 0
    var streamSpeechCount = 0
    var translateLiveCount = 0
    var speakCount = 0
    var prewarmCount = 0
    var delayNanoseconds: UInt64 = 0
    var transcribeDelayNanoseconds: UInt64 = 0
    var translateDelayNanoseconds: UInt64 = 0
    var streamEventDelayNanoseconds: UInt64 = 0
    var sourceCodes: [String] = []
    var targetCodes: [String] = []
    var outputDestinations: [SpeechOutputDestination] = []
    var spokenTexts: [String] = []
    var finishSpeechImmediately = true
    var recognizedTexts: [String] = []
    var translatedTexts: [String] = []
    var streamEvents: [LiveASRStreamEvent]?
    var liveTranslationRequests: [LiveContextualTranslationRequest] = []

    func prewarm(
        source: AppLanguage,
        target: AppLanguage,
        includeSpeech: Bool,
        includeTranslation: Bool,
        includeTTS: Bool,
        bidirectional: Bool,
        refreshCache: Bool
    ) async {
        prewarmCount += 1
    }

    func processSpeechSegment(
        _ audio: [Float],
        source: AppLanguage,
        target: AppLanguage
    ) async throws -> (SpeechRecognitionResult, TranslationResult) {
        processCount += 1
        sourceCodes.append(source.code)
        targetCodes.append(target.code)
        let activeDelay = delayNanoseconds
        if activeDelay > 0 {
            try? await Task.sleep(nanoseconds: activeDelay)
        }
        if let error {
            throw error
        }
        return (
            SpeechRecognitionResult(
                text: "hello",
                languageCode: source.code,
                provider: .appleSpeech,
                confidence: 1
            ),
            TranslationResult(
                sourceText: "hello",
                translatedText: "hola",
                sourceLanguage: source,
                targetLanguage: target,
                provider: .appleTranslation
            )
        )
    }

    func transcribeSpeechSegment(_ audio: [Float], source: AppLanguage) async throws -> SpeechRecognitionResult {
        processCount += 1
        transcribeCount += 1
        sourceCodes.append(source.code)
        let activeDelay = transcribeDelayNanoseconds > 0 ? transcribeDelayNanoseconds : delayNanoseconds
        if activeDelay > 0 {
            try? await Task.sleep(nanoseconds: activeDelay)
        }
        if !transcribeErrors.isEmpty {
            throw transcribeErrors.removeFirst()
        }
        if let transcribeError {
            throw transcribeError
        }
        if let error {
            throw error
        }
        let text = recognizedTexts.indices.contains(transcribeCount - 1)
            ? recognizedTexts[transcribeCount - 1]
            : "hello"
        return SpeechRecognitionResult(
            text: text,
            languageCode: source.code,
            provider: .appleSpeech,
            confidence: 1
        )
    }

    func streamSpeechSegment(_ audio: [Float], source: AppLanguage) -> AsyncThrowingStream<LiveASRStreamEvent, Error> {
        guard let streamEvents else {
            return AsyncThrowingStream { continuation in
                Task {
                    do {
                        let speech = try await self.transcribeSpeechSegment(audio, source: source)
                        continuation.yield(.final(speech))
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
            }
        }

        streamSpeechCount += 1
        sourceCodes.append(source.code)
        return AsyncThrowingStream { continuation in
            Task {
                let activeDelay = self.transcribeDelayNanoseconds > 0 ? self.transcribeDelayNanoseconds : self.delayNanoseconds
                if activeDelay > 0 {
                    try? await Task.sleep(nanoseconds: activeDelay)
                }
                if !self.transcribeErrors.isEmpty {
                    continuation.finish(throwing: self.transcribeErrors.removeFirst())
                    return
                }
                if let transcribeError = self.transcribeError {
                    continuation.finish(throwing: transcribeError)
                    return
                }
                if let error = self.error {
                    continuation.finish(throwing: error)
                    return
                }
                for (index, event) in streamEvents.enumerated() {
                    continuation.yield(event)
                    if self.streamEventDelayNanoseconds > 0 && index < streamEvents.count - 1 {
                        try? await Task.sleep(nanoseconds: self.streamEventDelayNanoseconds)
                    }
                }
                continuation.finish()
            }
        }
    }

    func translateLiveParagraph(_ request: LiveContextualTranslationRequest) async throws -> TranslationResult {
        translateLiveCount += 1
        liveTranslationRequests.append(request)
        targetCodes.append(request.targetLanguage.code)
        let activeDelay = translateDelayNanoseconds > 0 ? translateDelayNanoseconds : delayNanoseconds
        if activeDelay > 0 {
            try? await Task.sleep(nanoseconds: activeDelay)
        }
        if let translateError {
            throw translateError
        }
        if let error {
            throw error
        }
        let text = translatedTexts.indices.contains(translateLiveCount - 1)
            ? translatedTexts[translateLiveCount - 1]
            : "hola"
        return TranslationResult(
            sourceText: request.currentText,
            translatedText: text,
            sourceLanguage: request.sourceLanguage,
            targetLanguage: request.targetLanguage,
            provider: .appleTranslation
        )
    }

    func speak(
        _ text: String,
        language: AppLanguage,
        outputDestination: SpeechOutputDestination
    ) {
        speakCount += 1
        spokenTexts.append(text)
        outputDestinations.append(outputDestination)
        fakeSpeechOutput.isSpeaking = true
        if finishSpeechImmediately {
            fakeSpeechOutput.isSpeaking = false
            fakeSpeechOutput.onSpeakingFinished?()
        }
    }
}

@MainActor
private final class FakeLiveSpeechOutput: LiveSpeechOutputControlling {
    var onSpeakingFinished: (() -> Void)?
    var isSpeaking = false
    var isGenerating = false
    var stopCount = 0

    func stop() {
        stopCount += 1
        isSpeaking = false
        isGenerating = false
    }
}

private struct TTSBenchmarkCase {
    let languageCode: String
    let text: String
}

private final class TestLiveAudioPreprocessor: LiveAudioPreprocessing {
    let diagnosticName = "test"
    var processCallCount = 0
    var didReset = false

    private let transform: ([Float]) -> [Float]

    init(transform: @escaping ([Float]) -> [Float]) {
        self.transform = transform
    }

    func process(_ buffer: [Float]) -> [Float] {
        processCallCount += 1
        return transform(buffer)
    }

    func reset() {
        didReset = true
    }
}

private final class EmptyLiveAudioPreprocessor: LiveAudioPreprocessing {
    let diagnosticName = "empty"
    var didReset = false

    func process(_ buffer: [Float]) -> [Float] {
        []
    }

    func reset() {
        didReset = true
    }
}

private extension CGRect {
    func containsLoosely(_ rect: CGRect?, tolerance: CGFloat = 0.001) -> Bool {
        guard let rect else { return false }
        return rect.minX >= minX - tolerance
            && rect.minY >= minY - tolerance
            && rect.maxX <= maxX + tolerance
            && rect.maxY <= maxY + tolerance
    }
}

private struct TTSBenchmarkOutput: Codable {
    let generatedAt: String
    let note: String
    let piperDirectoryPath: String
    let warmupSeconds: [String: Double]
    let results: [TTSBenchmarkResult]
}

private struct TTSBenchmarkResult: Codable {
    let modelName: String
    let repo: String
    let languageCode: String
    let text: String
    let supported: Bool
    let runtimeAvailable: Bool
    let success: Bool
    let elapsedSeconds: Double?
    let frames: Int?
    let framesPerSecond: Double?
    let automaticAccuracyScore: Double
    let error: String?
}
