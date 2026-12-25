import SwiftUI

public struct LiveTranslateView: View {
    @ObservedObject private var settings: AppSettings
    @StateObject private var controller: LiveTranslateController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    #if DEBUG
    private let debugAutoStartReplay: Bool
    private let debugAutoStartAudit: Bool
    private let debugLiveAuditDuration: Double?
    private let debugSourceLanguageCode: String?
    private let debugTargetLanguageCode: String?
    private let debugASRModelRepo: String?
    private let debugTranslationBackend: String?
    private let debugReplayPlaybackSpeed: Double
    private let debugDownloadModelsBeforeReplay: Bool
    private let debugAllowsAssistedTranslation: Bool
    private let debugForceSpeakerTTS: Bool
    @State private var didStartDebugReplay = false
    @State private var didStartDebugAudit = false
    @State private var didApplyDebugLanguages = false
    #endif
    @ObservedObject private var modelManager: ModelManager
    @State private var hasManualLiveASRSelection = false

    private var ui: AppUIText {
        settings.uiText
    }

    public init(
        modelManager: ModelManager,
        settings: AppSettings,
        debugAutoStartReplay: Bool = false,
        debugAutoStartAudit: Bool = false,
        debugLiveAuditDuration: Double? = nil,
        debugSourceLanguageCode: String? = nil,
        debugTargetLanguageCode: String? = nil,
        debugASRModelRepo: String? = nil,
        debugTranslationBackend: String? = nil,
        debugReplayPlaybackSpeed: Double = 1,
        debugDownloadModelsBeforeReplay: Bool = false,
        debugAllowsAssistedTranslation: Bool = true,
        debugForceSpeakerTTS: Bool = false
    ) {
        self.modelManager = modelManager
        self.settings = settings
        #if DEBUG
        self.debugAutoStartReplay = debugAutoStartReplay
        self.debugAutoStartAudit = debugAutoStartAudit
        self.debugLiveAuditDuration = debugLiveAuditDuration
        self.debugSourceLanguageCode = debugSourceLanguageCode
        self.debugTargetLanguageCode = debugTargetLanguageCode
        self.debugASRModelRepo = debugASRModelRepo
        self.debugTranslationBackend = debugTranslationBackend
        self.debugReplayPlaybackSpeed = debugReplayPlaybackSpeed
        self.debugDownloadModelsBeforeReplay = debugDownloadModelsBeforeReplay
        self.debugAllowsAssistedTranslation = debugAllowsAssistedTranslation
        self.debugForceSpeakerTTS = debugForceSpeakerTTS
        #endif
        _controller = StateObject(wrappedValue: LiveTranslateController(modelManager: modelManager, settings: settings))
    }

    public var body: some View {
        Group {
            if controller.isRunning {
                activeExperience
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985)))
            } else {
                setupExperience
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? RTTheme.reducedMotionAnimation : RTTheme.responsiveSpring, value: controller.isRunning)
        .sensoryFeedback(.impact(weight: .medium), trigger: controller.isRunning)
        .safeAreaInset(edge: .bottom) {
            bottomActionBar
        }
        .navigationTitle(ui.liveTranslate)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if controller.isRunning {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        controller.clearHistory()
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(controller.utterances.isEmpty)
                    .accessibilityLabel(ui.clearHistory)
                }
            }
        }
        .onAppear {
            #if DEBUG
            applyDebugLanguageOverridesIfNeeded()
            #endif
            ensureLiveASRModelSupportsSourceLanguage()
            controller.refreshRouteStatus()
            #if DEBUG
            if !shouldSkipDebugPrewarm {
                controller.prewarmLiveSession()
            }
            #else
            controller.prewarmLiveSession()
            #endif
            #if DEBUG
            startDebugReplayIfNeeded()
            startDebugAuditIfNeeded()
            #endif
        }
        .onChange(of: controller.blockingIssue) { _, issue in
            // Preflight reads the actual manifest, which can invalidate an older UI snapshot.
            if issue?.kind == .missingSpeechModel, liveSpeechReady {
                Task { await modelManager.refreshCacheState() }
            }
        }
        .onChange(of: settings.snapshot) { _, _ in
            ensureLiveASRModelSupportsSourceLanguage()
            controller.refreshRouteStatus()
            #if DEBUG
            if !shouldSkipDebugPrewarm {
                controller.prewarmLiveSession(refreshCache: false)
            }
            #else
            controller.prewarmLiveSession(refreshCache: false)
            #endif
        }
        .onDisappear {
            controller.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                if controller.isRunning {
                    controller.stop()
                }
                AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
            }
        }
    }

    #if DEBUG
    private func applyDebugLanguageOverridesIfNeeded() {
        guard !didApplyDebugLanguages else { return }
        didApplyDebugLanguages = true
        if let debugSourceLanguageCode {
            settings.snapshot.partnerLanguageCode = debugSourceLanguageCode
        }
        if let debugTargetLanguageCode {
            settings.snapshot.primaryLanguageCode = debugTargetLanguageCode
        }
        if let debugASRModelRepo,
           let model = ModelManager.whisperModel(repo: debugASRModelRepo) {
            settings.snapshot.setLiveASRModel(model)
        }
        applyDebugTranslationBackendIfNeeded()
        applyDebugTTSIfNeeded()
    }

    private func applyDebugTranslationBackendIfNeeded() {
        guard let debugTranslationBackend,
              let backend = AIBackendPreference(rawValue: debugTranslationBackend) else {
            return
        }
        let source = settings.snapshot.partnerLanguageCode
        let target = settings.snapshot.primaryLanguageCode
        let modelRepo = backend == .mlxLocal ? modelManager.selectedTranslationModel.repo : nil
        settings.snapshot.setTranslationLanguagePreference(
            TranslationLanguagePreference(
                backend: backend,
                modelRepo: modelRepo
            ),
            source: source,
            target: target
        )
    }

    private func applyDebugTTSIfNeeded() {
        guard debugForceSpeakerTTS else { return }
        settings.snapshot.autoSpeakTranslations = true
        settings.snapshot.setTTSLanguagePreference(
            TTSLanguagePreference(
                backend: .piper,
                modelRepo: ModelManager.piperTTSPackRepo
            ),
            for: settings.snapshot.primaryLanguageCode
        )
    }

    private func startDebugReplayIfNeeded() {
        guard debugAutoStartReplay,
              !didStartDebugReplay else {
            LiveDiagnostics.log("LIVE_TRANSLATE_DEBUG_REPLAY_SKIP autoStart=\(debugAutoStartReplay) didStart=\(didStartDebugReplay)")
            return
        }
        guard let replayURL = LiveAudioReplayRecorder.availableReplayURL else {
            LiveDiagnostics.log("LIVE_TRANSLATE_DEBUG_REPLAY_SKIP reason=missingReplayFile path=\(LiveAudioReplayRecorder.defaultReplayURL.path)")
            return
        }
        didStartDebugReplay = true
        LiveDiagnostics.log("LIVE_TRANSLATE_DEBUG_REPLAY_SCHEDULE path=\(replayURL.path) speed=\(String(format: "%.3f", debugReplayPlaybackSpeed)) assisted=\(debugAllowsAssistedTranslation)")
        Task { @MainActor in
            if debugDownloadModelsBeforeReplay {
                await modelManager.changeTranslationModel(to: modelManager.selectedTranslationModel)
            }
            if shouldSkipDebugPrewarm {
                LiveDiagnostics.log("LIVE_TRANSLATE_PREWARM_SKIP reason=mlxLocalSimulator")
            } else {
                await controller.prewarmLiveSessionNow(refreshCache: false)
            }
            LiveDiagnostics.log("LIVE_TRANSLATE_DEBUG_REPLAY_START_CALL running=\(controller.isRunning)")
            controller.startReplay(
                from: replayURL,
                playbackSpeed: debugReplayPlaybackSpeed,
                allowsAssistedTranslation: debugAllowsAssistedTranslation,
                forceSpeakerTTS: debugForceSpeakerTTS
            )
        }
    }

    private func startDebugAuditIfNeeded() {
        guard debugAutoStartAudit,
              !debugAutoStartReplay,
              !didStartDebugAudit else {
            return
        }
        didStartDebugAudit = true
        LiveDiagnostics.log("LIVE_AUDIT_AUTO_START_SCHEDULE")
        Task { @MainActor in
            await controller.prewarmLiveSessionNow(refreshCache: false)
            LiveDiagnostics.log("LIVE_AUDIT_AUTO_START_CALL running=\(controller.isRunning)")
            controller.start()
            if let duration = debugLiveAuditDuration, duration > 0 {
                LiveDiagnostics.log(
                    "LIVE_AUDIT_AUTO_STOP_SCHEDULE seconds=\(String(format: "%.3f", duration))"
                )
                try? await Task.sleep(
                    nanoseconds: UInt64(duration * 1_000_000_000)
                )
                guard controller.isRunning else { return }
                LiveDiagnostics.log("LIVE_AUDIT_AUTO_STOP_CALL")
                controller.stop()
            }
        }
    }

    private var shouldSkipDebugPrewarm: Bool {
        #if targetEnvironment(simulator)
        return debugTranslationBackend == AIBackendPreference.mlxLocal.rawValue
        #else
        return false
        #endif
    }
    #endif

    private var setupExperience: some View {
        RTAppBackground {
            ScrollView {
                VStack(alignment: .leading, spacing: RTTheme.contentSpacing) {
                    setupHero
                    languageSetupCard
                    readinessCard

                    if let issue = controller.blockingIssue, issue.kind != .missingSpeechModel {
                        setupIssueCard(issue)
                    }
                }
                .padding(.horizontal, RTTheme.pagePadding)
                .padding(.vertical, 18)
                .padding(.bottom, 110)
            }
        }
    }

    private var activeExperience: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 8) {
                activeHeader
                activeTranscriptWorkspace
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 8)
        }
    }

    private var setupHero: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: controller.outputMode == .headphoneLive ? "airpodspro" : "captions.bubble.fill")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(Color.teal)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(ui.liveTranslationTitle)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(RTTheme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("BETA")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.teal)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.teal.opacity(0.12))
                        .clipShape(Capsule())
                }

                Text(ui.liveHeadphonesHeroText)
                    .font(.subheadline)
                    .foregroundStyle(RTTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private var languageSetupCard: some View {
        RTCard(padding: 0) {
            VStack(spacing: 0) {
                languageMenuRow(title: ui.theirLanguage, code: partnerLanguageBinding)

                Divider()
                    .padding(.leading, 16)

                languageMenuRow(title: ui.yourLanguage, code: primaryLanguageBinding)
            }
        }
    }

    private func languageMenuRow(title: String, code: Binding<String>) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RTTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            Spacer(minLength: 8)

            Menu {
                ForEach(languageOptions) { language in
                    Button(ui.languageMenuTitle(language)) {
                        code.wrappedValue = language.code
                        controller.clearHistory()
                        controller.refreshRouteStatus()
                        controller.prewarmLiveSession(refreshCache: false)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(ui.languageName(language(for: code.wrappedValue)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)

                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
                .font(.subheadline)
                .foregroundStyle(RTTheme.secondaryText)
                .frame(maxWidth: 170, alignment: .trailing)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
    }

    private var audioOptionsCard: some View {
        RTSectionSurface(tint: Color.teal.opacity(0.05)) {
            VStack(spacing: 0) {
                setupToggleRow(
                    isOn: Binding(
                        get: { settings.snapshot.liveDeepFilterNetEnabled },
                        set: { settings.snapshot.liveDeepFilterNetEnabled = $0 }
                    ),
                    title: ui.deepFilterNetEnhancement,
                    subtitle: ui.deepFilterNetEnhancementSubtitle,
                    systemImage: "waveform.badge.magnifyingglass"
                )

                Divider()
                    .padding(.leading, 58)
                    .padding(.vertical, 4)

                liveASRModelRow
            }
        }
    }

    private var liveASRModelRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "waveform")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.teal)
                .frame(width: 34, height: 34)
                .background(Color.teal.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(ui.liveASRModel)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)

                Text(ui.liveASRModelSubtitle)
                    .font(.footnote)
                    .foregroundStyle(RTTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Menu {
                ForEach(supportedLiveASRModels) { model in
                    Button {
                        hasManualLiveASRSelection = true
                        settings.snapshot.setLiveASRModel(model)
                        controller.clearHistory()
                        controller.prewarmLiveSession(refreshCache: false)
                    } label: {
                        Label(
                            model.name,
                            systemImage: settings.snapshot.liveASRModelRepo == model.repo
                                ? "checkmark"
                                : "waveform"
                        )
                    }
                }
            } label: {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(selectedLiveASRModel.name)
                        .font(.subheadline)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .minimumScaleFactor(0.76)

                    Text(liveSpeechReady ? selectedLiveASRModel.size : ui.modelNotReady)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(liveSpeechReady ? RTTheme.secondaryText : RTTheme.warning)
                        .lineLimit(1)
                }
                .foregroundStyle(RTTheme.secondaryText)
                .frame(maxWidth: 178, alignment: .trailing)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(ui.liveASRModel)
        .accessibilityValue(selectedLiveASRModel.name)
    }

    private var liveSpeechReady: Bool {
        modelManager.downloadedModels.contains(selectedLiveASRModel.repo)
    }

    private var liveSpeechDownload: some View {
        let model = selectedLiveASRModel
        let state = modelManager.downloadStates[model.repo] ?? .unloaded
        let zh = ui.languageCode == "zh"
        return VStack(alignment: .leading, spacing: 8) {
            switch state {
            case .loading, .downloading:
                ProgressView(value: state.progress) {
                    Text(ui.modelStateLabel(state))
                }
            default:
                if case .error(let reason) = state {
                    Text(reason).font(.footnote).foregroundStyle(RTTheme.warning)
                }
                Button {
                    Task { await modelManager.ensureSpeechModel(model) }
                } label: {
                    Label(zh ? "下载识别模型 · \(model.size)" : "Download speech model · \(model.size)",
                          systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private var selectedLiveASRModel: AIModelInfo {
        settings.snapshot.liveASRModel
    }

    private var liveASRSourceLanguage: AppLanguage {
        language(for: settings.snapshot.partnerLanguageCode)
    }

    private var supportedLiveASRModels: [AIModelInfo] {
        ModelManager.whisperModels.filter { model in
            AppSettingsSnapshot.isSelectableLiveASRModelRepo(model.repo)
                && EngineCapabilityMatrix.supportsMLXAudioASR(
                languageCode: liveASRSourceLanguage.code,
                modelRepo: model.repo
            )
        }
    }

    private func ensureLiveASRModelSupportsSourceLanguage() {
        let selectedRepo = settings.snapshot.liveASRModelRepo
        let isUnsupported = !AppSettingsSnapshot.isSelectableLiveASRModelRepo(selectedRepo)
            || !EngineCapabilityMatrix.supportsMLXAudioASR(
                languageCode: liveASRSourceLanguage.code,
                modelRepo: selectedRepo
            )
        let isUnreadyDefault = !hasManualLiveASRSelection
            && selectedRepo == AppSettingsSnapshot.defaultValue.liveASRModelRepo
            && !modelManager.downloadedModels.contains(selectedRepo)
            && supportedLiveASRModels.contains(where: { modelManager.downloadedModels.contains($0.repo) })
        guard isUnsupported || isUnreadyDefault,
              let fallback = supportedLiveASRModels.first(where: { modelManager.downloadedModels.contains($0.repo) })
                ?? supportedLiveASRModels.first else {
            return
        }
        settings.snapshot.setLiveASRModel(fallback)
    }

    private func setupToggleRow(
        isOn: Binding<Bool>,
        title: String,
        subtitle: String,
        systemImage: String
    ) -> some View {
        Toggle(isOn: isOn) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: systemImage)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.teal)
                    .frame(width: 34, height: 34)
                    .background(Color.teal.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(RTTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .toggleStyle(.switch)
        .tint(.teal)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
        .accessibilityValue(isOn.wrappedValue ? ui.on : ui.off)
    }

    private var readinessCard: some View {
        RTSectionSurface(tint: Color.teal.opacity(0.05)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: controller.outputMode == .headphoneLive ? "headphones.circle.fill" : "text.bubble.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Color.teal)
                        .frame(width: 42, height: 42)
                        .background(Color.teal.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(readinessTitle)
                            .font(.headline)
                            .foregroundStyle(RTTheme.primaryText)

                        Text(readinessSubtitle)
                            .font(.caption)
                            .foregroundStyle(RTTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)
                }

                HStack(spacing: 10) {
                    routeMetric(title: ui.input, value: controller.inputName ?? "iPhone mic")
                    routeMetric(title: ui.voiceOutput, value: voiceOutputText)
                }

                if !liveSpeechReady {
                    Divider()
                    Text(selectedLiveASRModel.name)
                        .font(.subheadline.weight(.semibold))
                    liveSpeechDownload
                }

                if let warning = controller.routeWarning {
                    Text(localizedRouteWarning(warning))
                        .font(.caption)
                        .foregroundStyle(RTTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var activeHeader: some View {
        HStack(spacing: 8) {
            liveSessionPill

            Image(systemName: "arrow.left.arrow.right")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)

            Text(activeLanguagePair)
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            Spacer(minLength: 8)

            Image(systemName: controller.outputMode == .headphoneLive ? "headphones" : "text.bubble")
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)

            Text(activeStatusText)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(Color.white.opacity(0.72))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .rtGlassSurface(tint: Color.white.opacity(0.025), cornerRadius: 14)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(ui.liveSession), \(activeLanguagePair), \(activeStatusText)"
        )
    }

    private var liveSessionPill: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Color.red)
                .frame(width: 6, height: 6)
                .shadow(color: Color.red.opacity(0.55), radius: 4)
                .accessibilityHidden(true)

            Text("LIVE")
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.white.opacity(0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            liveActivityIndicator
        }
        .padding(.leading, 7)
        .padding(.trailing, 5)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.075))
        .clipShape(Capsule())
        .accessibilityLabel("\(activeStatusText), live")
    }

    private var liveActivityIndicator: some View {
        HStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(activeIndicatorColor.opacity(activeIndicatorOpacity(for: index)))
                    .frame(width: 4, height: activeIndicatorHeight(for: index))
            }
        }
        .frame(width: 20, height: 14)
        .animation(.snappy(duration: 0.18), value: controller.debugSnapshot.latestLevel.normalizedLevel)
        .animation(.snappy(duration: 0.18), value: controller.state)
        .accessibilityLabel(activeStatusText)
    }

    private var activeTranscriptWorkspace: some View {
        GeometryReader { geometry in
            let showSource = settings.snapshot.showOriginalText
            let spacing: CGFloat = showSource ? 10 : 0
            let availableHeight = max(geometry.size.height - spacing, 0)
            let translationHeight = showSource ? availableHeight * 0.64 : availableHeight
            let sourceHeight = showSource ? availableHeight * 0.36 : 0

            VStack(spacing: spacing) {
                transcriptTextRegion(
                    title: ui.liveTranslationText,
                    text: activeTranslatedText,
                    placeholder: activeEmptyTitle,
                    isPrimary: true
                )
                .frame(height: translationHeight)

                if showSource {
                    transcriptTextRegion(
                        title: ui.liveSourceText,
                        text: activeSourceText,
                        placeholder: activeEmptyMessage,
                        isPrimary: false
                    )
                    .frame(height: sourceHeight)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transcriptTextRegion(title: String, text: String, placeholder: String, isPrimary: Bool) -> some View {
        LiveTranscriptRegion(
            title: title, text: text, placeholder: placeholder, isPrimary: isPrimary,
            latestButtonTitle: settings.snapshot.appLanguageCode == "zh" ? "回到最新" : "Back to latest"
        )
    }

    private func setupIssueCard(_ issue: LiveTranslatePreflightIssue) -> some View {
        RTCard {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(RTTheme.warning)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 6) {
                    Text(ui.liveNeedsSetup)
                        .font(.headline)
                        .foregroundStyle(RTTheme.primaryText)

                    Text(issue.message)
                        .font(.subheadline)
                        .foregroundStyle(RTTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)

                    if let action = issue.actionTitle {
                        Text(action)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RTTheme.accent)
                    }
                }

                Spacer(minLength: 8)
            }
        }
    }

    private var bottomActionBar: some View {
        Group {
            if controller.isRunning {
                activeBottomBar
            } else {
                setupBottomBar
            }
        }
    }

    private var setupBottomBar: some View {
        RTBottomBar {
            Button {
                controller.start()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "play.fill")
                        .font(.subheadline.weight(.bold))
                    Text(ui.startTranslation)
                        .font(.headline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.teal)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(RTPressableButtonStyle())
            .accessibilityLabel(ui.startTranslation)
        }
    }

    private var activeBottomBar: some View {
        RTBottomBar(dark: true) {
            HStack(spacing: 12) {
                Button {
                    settings.snapshot.showOriginalText.toggle()
                } label: {
                    Label(
                        settings.snapshot.showOriginalText ? ui.hideOriginal : ui.showOriginal,
                        systemImage: settings.snapshot.showOriginalText ? "text.badge.minus" : "text.badge.plus"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.teal)
                    .padding(.horizontal, 14)
                    .frame(minHeight: RTTheme.minimumHitSize)
                    .background(Color.teal.opacity(0.10))
                    .clipShape(Capsule())
                }
                .buttonStyle(RTPressableButtonStyle())
                .accessibilityLabel(settings.snapshot.showOriginalText ? ui.hideOriginal : ui.showOriginal)
                .accessibilityHint(ui.liveSourceText)

                Spacer(minLength: 8)

                Button {
                    controller.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(Color.red.opacity(0.88))
                        .clipShape(Circle())
                }
                .buttonStyle(RTPressableButtonStyle())
                .accessibilityLabel(ui.stop)
                .accessibilityHint(ui.livePausedStatus)
            }
        }
    }

    private var transcriptParagraphs: [LiveTranscriptParagraph] {
        LiveTranscriptParagraph.paragraphs(from: controller.utterances)
    }

    private var activeTranslatedText: String {
        transcriptParagraphs
            .map(\.translatedText)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    private var activeSourceText: String {
        transcriptParagraphs
            .map(\.sourceText)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    private var languageOptions: [AppLanguage] {
        let common = settings.commonLanguages
        return common.count >= 2 ? common : settings.languages
    }

    private var primaryLanguageBinding: Binding<String> {
        Binding(
            get: { settings.snapshot.primaryLanguageCode },
            set: { settings.snapshot.primaryLanguageCode = $0 }
        )
    }

    private var partnerLanguageBinding: Binding<String> {
        Binding(
            get: { settings.snapshot.partnerLanguageCode },
            set: {
                settings.snapshot.partnerLanguageCode = $0
                ensureLiveASRModelSupportsSourceLanguage()
            }
        )
    }

    private func language(for code: String) -> AppLanguage {
        LanguageCatalog.language(for: code, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private var readinessTitle: String {
        controller.outputMode == .headphoneLive ? ui.liveHeadphonesReady : ui.liveCaptionsReady
    }

    private var readinessSubtitle: String {
        controller.outputMode == .headphoneLive ? ui.liveHeadphonesRoute : ui.liveCaptionsOnlyRoute
    }

    private var voiceOutputText: String {
        controller.outputMode == .headphoneLive ? (controller.outputName ?? ui.headphones) : ui.captions
    }

    private var activeLanguagePair: String {
        "\(ui.languageName(controller.sourceLanguage)) \(ui.to) \(ui.languageName(controller.targetLanguage))"
    }

    private var activeEmptyTitle: String {
        switch controller.state {
        case .drafting:
            return ui.hearingSpeech
        case .finalizing, .translating:
            return ui.liveTranslatingStatus
        case .recovering:
            return ui.waitingForSpeech
        default:
            return ui.waitingForSpeech
        }
    }

    private var activeEmptyMessage: String {
        switch controller.state {
        case .drafting:
            return ui.liveDraftListening
        case .finalizing, .translating:
            return ui.segmentProcessing
        default:
            return ui.liveTranslateEmptyMessage
        }
    }

    private var activeStatusText: String {
        switch controller.state {
        case .drafting:
            return ui.hearingSpeech
        case .finalizing, .translating:
            return ui.liveTranslatingStatus
        case .speaking:
            return ui.livePlayingStatus
        case .recovering:
            return ui.waitingForSpeech
        default:
            switch controller.outputMode {
            case .headphoneLive:
                return ui.automaticallyTranslating(ui.languageName(controller.sourceLanguage))
            case .captionFallback:
                return ui.captionsOnlyStatus
            }
        }
    }

    private var activeIndicatorColor: Color {
        switch controller.state {
        case .translating, .finalizing:
            return .teal
        case .speaking:
            return .green
        case .recovering:
            return .orange
        default:
            return controller.debugSnapshot.latestLevel.isSpeech ? .teal : .white
        }
    }

    private func activeIndicatorHeight(for index: Int) -> CGFloat {
        let base: CGFloat = controller.debugSnapshot.latestLevel.isSpeech ? 6 : 4
        let level = CGFloat(min(max(controller.debugSnapshot.latestLevel.normalizedLevel, 0), 1))
        let phase = CGFloat(index + 1) / 3
        let lift = controller.debugSnapshot.latestLevel.isSpeech ? (level * 10 * phase) : 0
        return min(14, base + lift)
    }

    private func activeIndicatorOpacity(for index: Int) -> Double {
        guard controller.debugSnapshot.latestLevel.isSpeech else {
            return index == 1 ? 0.46 : 0.24
        }
        return 0.48 + (Double(index) * 0.18)
    }

    private func localizedRouteWarning(_ warning: String) -> String {
        warning == "No headphones connected. Showing captions only." ? ui.headphonesDisconnectedStatus : warning
    }

    private func routeMetric(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(RTTheme.secondaryText)

            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RTTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
