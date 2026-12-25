import SwiftUI
#if DEBUG
import Darwin
#endif
#if os(iOS)
import UIKit
#endif

@main
struct VTranslatorApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(VTranslatorAppDelegate.self) private var appDelegate
    #endif
    @StateObject private var modelManager = ModelManager()
    @StateObject private var settings = AppSettings()
    @StateObject private var launchRouter = VTranslatorLaunchRouter.shared
    private let initialModelSetupStore: InitialModelSetupStore
    @State private var hasFinishedLoading: Bool
    @State private var shortcutScreenshotRoute: ShortcutScreenshotRoute?
    @State private var shortcutScreenshotError: ShortcutScreenshotError?
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    @State private var didScheduleDebugSmoke = false
    private let debugLaunchLiveTranslate = ProcessInfo.processInfo.arguments.contains("--show-live-translate")
    private let debugAutoStartLiveReplay = ProcessInfo.processInfo.arguments.contains("--start-live-replay")
    private let debugAutoStartLiveAudit = ProcessInfo.processInfo.arguments.contains("--start-live-audit")
    private let debugLiveAuditDuration = Self.argumentDouble(after: "--live-audit-duration")
    private let debugLiveReplaySourceLanguage = Self.argumentValue(after: "--live-replay-source")
    private let debugLiveReplayTargetLanguage = Self.argumentValue(after: "--live-replay-target")
    private let debugLiveReplayASRModelRepo = Self.argumentValue(after: "--live-replay-asr-model")
    private let debugLiveReplayTranslationBackend = Self.argumentValue(after: "--live-replay-translation-backend")
    private let debugLiveReplayPlaybackSpeed = Self.argumentDouble(after: "--live-replay-playback-speed") ?? 1
    private let debugLiveReplayDownloadModels = ProcessInfo.processInfo.arguments.contains("--live-replay-download-models")
    private let debugLiveReplayAllowsAssistedTranslation = !ProcessInfo.processInfo.arguments.contains("--live-replay-disable-assisted-translation")
    private let debugLiveReplayForceSpeakerTTS = ProcessInfo.processInfo.arguments.contains("--live-replay-force-speaker-tts")
    private let debugMediaTranscriptionSmoke = ProcessInfo.processInfo.arguments.contains("--run-media-transcription-smoke")
    private let debugDownloadDefaultModels = ProcessInfo.processInfo.arguments.contains("--download-default-models")
    #endif

    init() {
        let initialModelSetupStore = InitialModelSetupStore()
        self.initialModelSetupStore = initialModelSetupStore
        _hasFinishedLoading = State(initialValue: initialModelSetupStore.hasSeenInitialModelSetup)
        MLXRuntime.configureForCurrentProcess()
        AudioRouteManager.configureDefaultAmbientSession()
    }
    
    var body: some Scene {
        WindowGroup {
            ZStack {
                RTTheme.background
                    .ignoresSafeArea()

                #if DEBUG
                if debugMediaTranscriptionSmoke || debugDownloadDefaultModels {
                    Color.clear
                } else if debugLaunchLiveTranslate {
                    NavigationStack {
                        LiveTranslateView(
                            modelManager: modelManager,
                            settings: settings,
                            debugAutoStartReplay: debugAutoStartLiveReplay,
                            debugAutoStartAudit: debugAutoStartLiveAudit,
                            debugLiveAuditDuration: debugLiveAuditDuration,
                            debugSourceLanguageCode: debugLiveReplaySourceLanguage,
                            debugTargetLanguageCode: debugLiveReplayTargetLanguage,
                            debugASRModelRepo: debugLiveReplayASRModelRepo,
                            debugTranslationBackend: debugLiveReplayTranslationBackend,
                            debugReplayPlaybackSpeed: debugLiveReplayPlaybackSpeed,
                            debugDownloadModelsBeforeReplay: debugLiveReplayDownloadModels,
                            debugAllowsAssistedTranslation: debugLiveReplayAllowsAssistedTranslation,
                            debugForceSpeakerTTS: debugLiveReplayForceSpeakerTTS
                        )
                    }
                    .transition(.opacity)
                } else if hasFinishedLoading {
                    MainView(modelManager: modelManager, settings: settings)
                        .transition(.opacity)
                } else {
                    LoadingView(modelManager: modelManager, snapshot: settings.snapshot, onFinishedLoading: finishInitialModelSetup)
                }
                #else
                if hasFinishedLoading {
                    MainView(modelManager: modelManager, settings: settings)
                        .transition(.opacity)
                } else {
                    LoadingView(modelManager: modelManager, snapshot: settings.snapshot, onFinishedLoading: finishInitialModelSetup)
                }
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RTTheme.background.ignoresSafeArea())
            .environment(\.locale, Locale(identifier: settings.appLocaleIdentifier))
            .environmentObject(launchRouter)
            .fullScreenCover(item: $shortcutScreenshotRoute) { route in
                NavigationStack {
                    ImageTranslationView(
                        modelManager: modelManager,
                        settings: settings,
                        initialImageURL: route.imageURL,
                        initialShortcutTrace: route.trace
                    )
                }
            }
            .alert(item: $shortcutScreenshotError) { error in
                Alert(
                    title: Text(settings.uiText.imageTranslation),
                    message: Text(error.message),
                    dismissButton: .default(Text(settings.uiText.ok))
                )
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    shortcutScreenshotRoute = nil
                    shortcutScreenshotError = nil
                    launchRouter.clear()
                    AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                shortcutScreenshotRoute = nil
                shortcutScreenshotError = nil
                launchRouter.clear()
                AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
            }
            .onAppear {
                VTranslatorShortcutItemsController.refresh(using: settings)
                updateWidgetState()
                presentPendingShortcutScreenshotIfNeeded()
            }
            .onChange(of: settings.snapshot.partnerLanguageCode) { _, _ in
                VTranslatorShortcutItemsController.refresh(using: settings)
                updateWidgetState()
            }
            .onChange(of: settings.snapshot.textTranslationBridgeLanguageCode) { _, _ in
                VTranslatorShortcutItemsController.refresh(using: settings)
                updateWidgetState()
            }
            .onChange(of: settings.snapshot.primaryLanguageCode) { _, _ in
                updateWidgetState()
            }
            .onChange(of: hasFinishedLoading) { _, finished in
                guard finished else { return }
                presentPendingShortcutScreenshotIfNeeded()
            }
            .onOpenURL { url in
                handleIncomingURL(url)
                presentPendingShortcutScreenshotIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(for: ShortcutScreenshotStore.pendingScreenshotDidChangeNotification)) { _ in
                presentPendingShortcutScreenshotIfNeeded()
            }
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
                Task { @MainActor in
                    await ModelMemoryCoordinator.shared.releaseLoadedModels()
                }
            }
            #endif
            #if DEBUG
            .task {
                guard !didScheduleDebugSmoke else { return }
                didScheduleDebugSmoke = true
                DebugQwenTTSSmokeRunner.runIfRequested(modelManager: modelManager, settings: settings)
                MediaTranscriptionDebugSmokeRunner.runIfRequested(modelManager: modelManager, settings: settings)
                guard debugDownloadDefaultModels else { return }
                await modelManager.startDownload()
                await modelManager.refreshCacheState()
                let succeeded = modelManager.whisperState == .ready
                    && modelManager.translationState == .ready
                    && modelManager.ttsState == .ready
                if succeeded {
                    initialModelSetupStore.markSeenInitialModelSetup()
                }
                print(
                    "DEFAULT_MODELS_\(succeeded ? "PASS" : "FAIL") "
                    + "speech=\(modelManager.selectedWhisperModel.name):\(modelManager.whisperState.detail) "
                    + "translation=\(modelManager.selectedTranslationModel.name):\(modelManager.translationState.detail) "
                    + "tts=\(modelManager.selectedTTSModel.name):\(modelManager.ttsState.detail)"
                )
                fflush(stdout)
                fflush(stderr)
                _exit(succeeded ? 0 : 7)
            }
            #endif
        }
    }

    private func finishInitialModelSetup() {
        initialModelSetupStore.markSeenInitialModelSetup()
        withAnimation(.easeInOut(duration: 0.5)) {
            hasFinishedLoading = true
        }
        VTranslatorShortcutItemsController.refresh(using: settings)
        updateWidgetState()
    }

    private func updateWidgetState() {
        VTranslatorWidgetSharedStore.save(
            VTranslatorWidgetState(
                primaryLanguageCode: settings.primaryLanguage.code,
                primaryLanguageName: settings.primaryLanguage.name,
                partnerLanguageCode: settings.partnerLanguage.code,
                partnerLanguageName: settings.partnerLanguage.name,
                bridgeLanguageCode: settings.textTranslationBridgeLanguage.code,
                bridgeLanguageName: settings.textTranslationBridgeLanguage.name
            )
        )
    }

    private func handleIncomingURL(_ url: URL) {
        if CopyIslandDeepLink.parse(url) == .end {
            Task {
                await CopyIslandController.endAllActivities()
            }
            return
        }

        if !launchRouter.handle(url: url), CopyIslandDeepLink.parse(url) != nil {
            VTranslatorPendingDeepLinkStore.save(url)
        }
    }

    private func presentPendingShortcutScreenshotIfNeeded() {
        guard hasFinishedLoading, shortcutScreenshotRoute == nil else { return }
        do {
            let store = ShortcutScreenshotStore()
            try store.cleanupExpired()
            guard let request = try store.consumePendingScreenshot() else { return }
            var trace = request.trace
            trace?.appRouteStartedAt = Date()
            shortcutScreenshotRoute = ShortcutScreenshotRoute(
                id: request.id,
                imageURL: request.imageURL,
                trace: trace
            )
        } catch {
            shortcutScreenshotError = ShortcutScreenshotError(message: error.localizedDescription)
        }
    }

    #if DEBUG
    private static func argumentValue(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag),
              arguments.indices.contains(arguments.index(after: index)) else {
            return nil
        }
        return arguments[arguments.index(after: index)]
    }

    private static func argumentDouble(after flag: String) -> Double? {
        argumentValue(after: flag).flatMap(Double.init)
    }
    #endif
}

private struct ShortcutScreenshotRoute: Identifiable, Equatable {
    let id: UUID
    let imageURL: URL
    let trace: ShortcutScreenshotTrace?
}

private struct ShortcutScreenshotError: Identifiable, Equatable {
    let id = UUID()
    let message: String
}
