import Foundation

#if os(iOS)
import UIKit
#endif

public struct CopyIslandAlert: Identifiable, Equatable {
    public let id = UUID()
    public let title: String
    public let message: String
}

@MainActor
public final class CopyIslandTranslationCoordinator: ObservableObject {
    @Published public var presentedRecord: TranslationHistoryRecord?
    @Published public var isPasteWindowPresented = false
    @Published public var alert: CopyIslandAlert?
    @Published public private(set) var isProcessing = false
    @Published public private(set) var hasPendingExternalClipboardTranslation = false

    public let activityController = CopyIslandController()
    private let settings: AppSettings
    private let pipeline: TranslationPipeline
    private let historyStore: TranslationHistoryStore
    private var deferredClipboardTask: Task<Void, Never>?

    public init(
        modelManager: ModelManager,
        settings: AppSettings,
        historyStore: TranslationHistoryStore? = nil
    ) {
        self.settings = settings
        self.pipeline = TranslationPipeline(modelManager: modelManager, settings: settings)
        self.historyStore = historyStore ?? TranslationHistoryStore.shared
    }

    public func ensureActivityIfEnabled() {
        if settings.snapshot.copyIslandEnabled {
            activityController.ensureActivityStarted()
        } else {
            activityController.endActivity()
        }
    }

    public func handleOpenURL(_ url: URL, appIsActive: Bool = true) {
        switch CopyIslandDeepLink.parse(url) {
        case .translate:
            showPasteWindowAndTranslateAfterActivation(appIsActive: appIsActive)
        case .open:
            cancelPendingExternalClipboardTranslation()
            isPasteWindowPresented = true
        case .end:
            cancelPendingExternalClipboardTranslation()
            endIsland()
        case .none:
            return
        }
    }

    public func translateClipboard() {
        guard !isProcessing else {
            isPasteWindowPresented = true
            return
        }

        #if os(iOS)
        let pasteboard = UIPasteboard.general
        guard let rawText = pasteboard.string else {
            fail("Clipboard is empty or VTranslator is not allowed to paste from other apps.")
            return
        }
        translateClipboardText(rawText)
        #else
        fail("Copy Island is only available on iPhone.")
        #endif
    }

    public func translateClipboardText(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            fail("Clipboard is empty.")
            return
        }

        isProcessing = true
        alert = nil
        activityController.updateTranslating(sourcePreview: text)

        Task {
            do {
                let languageSelection = CopyIslandLanguageResolver.selectChineseTargetLanguages(
                    for: text,
                    primary: settings.primaryLanguage,
                    partner: settings.partnerLanguage,
                    includeLowQuality: settings.snapshot.enableLowQualityLanguages
                )
                let result = try await pipeline.translateText(
                    text,
                    source: languageSelection.source,
                    target: languageSelection.target
                )
                let record = TranslationHistoryRecord(
                    mode: .copyIsland,
                    sourceText: result.sourceText,
                    translatedText: result.translatedText,
                    sourceLanguageCode: result.sourceLanguage.code,
                    targetLanguageCode: result.targetLanguage.code,
                    provider: result.provider
                )
                historyStore.append(record)
                activityController.updateCompleted(result: result)
                presentedRecord = record
                isPasteWindowPresented = true
            } catch {
                fail(error.localizedDescription)
            }
            isProcessing = false
        }
    }

    public func copyTranslation(_ record: TranslationHistoryRecord) {
        #if os(iOS)
        UIPasteboard.general.string = record.translatedText
        #endif
    }

    public func showPasteWindowAndTranslate() {
        presentedRecord = nil
        alert = nil
        cancelPendingExternalClipboardTranslation()
        isPasteWindowPresented = true
        translateClipboard()
    }

    public func showPasteWindowAndTranslateAfterActivation(appIsActive: Bool) {
        presentedRecord = nil
        alert = nil
        isPasteWindowPresented = true
        hasPendingExternalClipboardTranslation = true
        schedulePendingExternalClipboardTranslationIfPossible(appIsActive: appIsActive)
    }

    public func resumePendingExternalClipboardTranslationIfNeeded() {
        schedulePendingExternalClipboardTranslationIfPossible(appIsActive: true)
    }

    public func dismissPasteWindow() {
        cancelPendingExternalClipboardTranslation()
        isPasteWindowPresented = false
        pipeline.tts.stop()
        AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
    }

    public func speak(_ record: TranslationHistoryRecord) {
        let language = LanguageCatalog.language(
            for: record.targetLanguageCode,
            includeLowQuality: settings.snapshot.enableLowQualityLanguages
        )
        pipeline.speak(record.translatedText, language: language)
    }

    public func endIsland() {
        cancelPendingExternalClipboardTranslation()
        isPasteWindowPresented = false
        activityController.endActivity()
        pipeline.tts.stop()
        AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
    }

    private func schedulePendingExternalClipboardTranslationIfPossible(appIsActive: Bool) {
        guard hasPendingExternalClipboardTranslation, appIsActive else { return }
        hasPendingExternalClipboardTranslation = false
        deferredClipboardTask?.cancel()
        deferredClipboardTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.translateClipboard()
            }
        }
    }

    public func cancelPendingExternalClipboardTranslation() {
        hasPendingExternalClipboardTranslation = false
        deferredClipboardTask?.cancel()
        deferredClipboardTask = nil
    }

    private func fail(_ message: String) {
        isProcessing = false
        activityController.updateFailed(message: message)
        alert = CopyIslandAlert(title: "Copy Island", message: message)
    }
}
