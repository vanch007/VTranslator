import AVFoundation
import SwiftUI

public struct SettingsView: View {
    @ObservedObject var modelManager: ModelManager
    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @StateObject private var ttsPreview = TTSService()
    @StateObject private var liveReplayController: LiveTranslateController
    @StateObject private var historyStore = TranslationHistoryStore.shared
    @State private var showPurgeAlert = false
    @State private var pendingModelPurge: ModelPurgeRequest?
    @State private var appleAvailability: AppleAIAvailability?
    @State private var isDownloadingAllModels = false

    private var ui: AppUIText {
        settings.uiText
    }

    public init(modelManager: ModelManager, settings: AppSettings) {
        self.modelManager = modelManager
        self.settings = settings
        _liveReplayController = StateObject(wrappedValue: LiveTranslateController(modelManager: modelManager, settings: settings))
    }

    public var body: some View {
        NavigationStack {
            RTAppBackground {
                settingsScroll(spacing: 18) {
                        setupWizardSection
                        behaviorSection
                        ttsSection
                        storageSection
                        advancedSection
                }
            }
            .navigationTitle(ui.settings)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem {
                    Button(ui.done) {
                        dismiss()
                    }
                }
            }
            .alert(ui.purgeCachedModelsTitle, isPresented: $showPurgeAlert) {
                Button(ui.cancel, role: .cancel) {}
                Button(ui.purge, role: .destructive) {
                    modelManager.purgeCachedModels()
                }
            } message: {
                Text(ui.purgeCachedModelsMessage)
            }
            .alert(item: $pendingModelPurge) { request in
                Alert(
                    title: Text(ui.clearModelCacheTitle),
                    message: Text(ui.clearModelCacheMessage(request.model.name)),
                    primaryButton: .destructive(Text(ui.clear)) {
                        purgeModelCache(request)
                    },
                    secondaryButton: .cancel()
                )
            }
            .task(id: "\(settings.snapshot.primaryLanguageCode)-\(settings.snapshot.partnerLanguageCode)") {
                let appleAI = AppleNativeAIService()
                appleAvailability = await appleAI.availability(source: settings.primaryLanguage, target: settings.partnerLanguage)
            }
        }
    }

    private var setupWizardSection: some View {
        RTSectionSurface(tint: RTTheme.accent.opacity(0.035)) {
            VStack(alignment: .leading, spacing: 14) {
                RTSectionTitle(ui.quickSetup, subtitle: ui.quickSetupSubtitle)

                commonLanguagePickerRow
                appLanguagePickerRow
                smartModelSummaryRows
            }
        }
    }

    private var appLanguagePickerRow: some View {
        HStack {
            Label(ui.appLanguage, systemImage: "character.book.closed.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RTTheme.primaryText)

            Spacer()

            Picker(ui.appLanguage, selection: Binding(
                get: { settings.snapshot.appLanguageCode },
                set: { settings.snapshot.appLanguageCode = $0 }
            )) {
                ForEach(["zh", "en"], id: \.self) { code in
                    Text(code == "zh" ? "中文" : "English").tag(code)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private var actionButtonScreenshotSetupRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.cyan)
                    .frame(width: 38, height: 38)
                    .background(Color.cyan.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(ui.actionButtonScreenshot)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)

                    Text(ui.actionButtonScreenshotSubtitle)
                        .font(.caption)
                        .foregroundStyle(RTTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                shortcutSetupStep(icon: "1.circle.fill", text: ui.actionButtonSetupStepTakeScreenshot)
                shortcutSetupStep(icon: "2.circle.fill", text: ui.actionButtonSetupStepTranslateScreenshot)
                shortcutSetupStep(icon: "3.circle.fill", text: ui.actionButtonSetupStepAssign)
            }

            Button {
                openURL(actionButtonShortcutURL)
            } label: {
                Label(actionButtonShortcutButtonTitle, systemImage: actionButtonShortcutIcon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RTTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)

            if ShortcutScreenshotStore.sharedShortcutTemplateURL == nil {
                Text(ui.actionButtonTemplatePending)
                    .font(.caption2)
                    .foregroundStyle(RTTheme.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 2)
    }

    private func shortcutSetupStep(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption.weight(.bold))
                .foregroundStyle(RTTheme.accent)
                .frame(width: 18)
                .accessibilityHidden(true)

            Text(text)
                .font(.caption)
                .foregroundStyle(RTTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionButtonShortcutURL: URL {
        ShortcutScreenshotStore.sharedShortcutTemplateURL ?? ShortcutScreenshotStore.manualShortcutCreationURL
    }

    private var actionButtonShortcutButtonTitle: String {
        ShortcutScreenshotStore.sharedShortcutTemplateURL == nil
            ? ui.createActionButtonShortcut
            : ui.installActionButtonShortcut
    }

    private var actionButtonShortcutIcon: String {
        ShortcutScreenshotStore.sharedShortcutTemplateURL == nil ? "plus.app.fill" : "square.and.arrow.down.fill"
    }

    private var advancedSection: some View {
        NavigationLink {
            advancedSettingsPage
        } label: {
            RTSectionSurface(tint: RTTheme.accent.opacity(0.025)) {
                HStack(spacing: 12) {
                    Image(systemName: "internaldrive.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(RTTheme.accent)
                        .frame(width: 42, height: 42)
                        .background(RTTheme.accent.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(ui.manageModels)
                            .font(.headline)
                            .foregroundStyle(RTTheme.primaryText)

                        Text(ui.manageModelsSubtitle)
                            .font(.caption)
                            .foregroundStyle(RTTheme.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(RTTheme.tertiaryText)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ui.manageModelsAccessibility)
    }

    private var advancedSettingsPage: some View {
        RTAppBackground {
            settingsScroll(spacing: 16) {
                advancedOverviewSection
                modelDownloadsSection
                advancedEngineSection
                profileSection
                #if DEBUG
                liveReplayDiagnosticsSection
                #endif
                hardwareSection
                audioSection
                storageSection
            }
        }
        .navigationTitle(ui.advanced)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func settingsScroll<Content: View>(
        spacing: CGFloat,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        GeometryReader { proxy in
            let horizontalPadding = RTTheme.pagePadding
            let contentWidth = max(0, proxy.size.width - horizontalPadding * 2)

            ScrollView {
                VStack(alignment: .leading, spacing: spacing) {
                    content()
                }
                .frame(width: contentWidth, alignment: .leading)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 16)
            }
        }
    }

    private var advancedOverviewSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTSectionTitle(ui.expertTools, subtitle: ui.expertToolsSubtitle)

                RTStageRail([
                    RTProcessStage(id: "engine", title: ui.tune, systemImage: "slider.horizontal.3", state: .ready),
                    RTProcessStage(id: "models", title: ui.models, systemImage: "internaldrive.fill", state: modelSetupState)
                ])
                .frame(maxWidth: .infinity)

                RTActionIconButton(
                    allLocalModelsReady
                        ? ui.allLocalModelsReady
                        : (isDownloadingAllModels ? ui.downloadingLocalModels : ui.downloadAllLocalModels),
                    systemImage: allLocalModelsReady ? "checkmark.circle.fill" : "arrow.down.circle.fill",
                    isProminent: !allLocalModelsReady,
                    isLoading: isDownloadingAllModels
                ) {
                    Task {
                        isDownloadingAllModels = true
                        await modelManager.downloadAllModels()
                        isDownloadingAllModels = false
                    }
                }
                .disabled(allLocalModelsReady || isDownloadingAllModels)
            }
        }
    }

    private var allLocalModelsReady: Bool {
        let required = ModelManager.whisperModels + ModelManager.translationModels + ModelManager.ttsModels
        return required.allSatisfy { modelManager.downloadedModels.contains($0.repo) }
    }

    private var advancedEngineSection: some View {
        RTCard {
            enginePickerRows
        }
    }

    private var hardwareSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTSectionTitle(ui.hardware, subtitle: ui.hardwareSubtitle)

                settingToggle(
                    title: ui.neuralEngine,
                    subtitle: ui.useAppleAcceleration,
                    systemImage: "cpu.fill",
                    tint: RTTheme.accent,
                    isOn: Binding(
                        get: { modelManager.aneAccelerationEnabled },
                        set: { modelManager.setANEAcceleration(enabled: $0) }
                    )
                )
            }
        }
    }

    private var profileSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTVisualStatus(title: ui.name, subtitle: ui.shownOnNearbyPhones, systemImage: "person.crop.circle.fill", state: .ready)

                TextField(ui.nickname, text: Binding(
                    get: { settings.nickname },
                    set: { settings.nickname = $0 }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    private var behaviorSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTSectionTitle(ui.dailyControls, subtitle: ui.dailyControlsSubtitle)

                settingToggle(
                    title: ui.autoVoice,
                    subtitle: ui.playTranslations,
                    systemImage: "speaker.wave.2.fill",
                    tint: RTTheme.success,
                    isOn: Binding(
                        get: { settings.snapshot.autoSpeakTranslations },
                        set: { settings.snapshot.autoSpeakTranslations = $0 }
                    )
                )

                settingToggle(
                    title: ui.originalText,
                    subtitle: ui.showSourceLines,
                    systemImage: "text.quote",
                    tint: RTTheme.accent,
                    isOn: Binding(
                        get: { settings.snapshot.showOriginalText },
                        set: { settings.snapshot.showOriginalText = $0 }
                    )
                )

                settingToggle(
                    title: ui.copyIsland,
                    subtitle: ui.clipboardShortcut,
                    systemImage: "doc.on.clipboard.fill",
                    tint: .purple,
                    isOn: Binding(
                        get: { settings.snapshot.copyIslandEnabled },
                        set: { settings.snapshot.copyIslandEnabled = $0 }
                    )
                )

                settingToggle(
                    title: ui.moreLanguages,
                    subtitle: ui.includeTextOnlyOptions,
                    systemImage: "globe.asia.australia.fill",
                    tint: RTTheme.warning,
                    isOn: Binding(
                        get: { settings.snapshot.enableLowQualityLanguages },
                        set: { settings.snapshot.enableLowQualityLanguages = $0 }
                    )
                )

                Divider()

                NavigationLink {
                    actionButtonScreenshotPage
                } label: {
                    HStack {
                        Label(ui.actionButtonScreenshot, systemImage: "camera.viewfinder")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RTTheme.primaryText)

                        Spacer()

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RTTheme.tertiaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var actionButtonScreenshotPage: some View {
        RTAppBackground {
            settingsScroll(spacing: 16) {
                RTCard {
                    actionButtonScreenshotSetupRow
                }
            }
        }
        .navigationTitle(ui.actionButtonScreenshot)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var appLanguageSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTVisualStatus(title: ui.appLanguage, subtitle: ui.interfacePreference, systemImage: "character.book.closed.fill", state: .ready)

                languageRow(title: ui.interfaceLanguage, code: Binding(
                    get: { settings.snapshot.appLanguageCode },
                    set: { settings.snapshot.appLanguageCode = $0 }
                ))
            }
        }
    }

    private var smartModelSummaryRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            RTSectionTitle(ui.smartModelStatus, subtitle: ui.smartModelStatusSubtitle)

            smartModelSummaryRow(
                title: ui.hear,
                detail: speechSummaryDetail,
                systemImage: "ear.fill",
                isSmart: settings.snapshot.speechBackendPreference == .hybrid
            )

            smartModelSummaryRow(
                title: ui.translate,
                detail: translationSummaryDetail,
                systemImage: "brain.head.profile",
                isSmart: settings.snapshot.backendPreference == .hybrid
            )

            smartModelSummaryRow(
                title: ui.speak,
                detail: voiceSummaryDetail,
                systemImage: "speaker.wave.2.fill",
                isSmart: settings.snapshot.ttsBackendPreference == .hybrid
            )
        }
    }

    private var speechSummaryDetail: String {
        settings.snapshot.speechBackendPreference == .hybrid ? ui.smartSpeechSummary : ui.manualModelDetail
    }

    private var translationSummaryDetail: String {
        settings.snapshot.backendPreference == .hybrid ? ui.smartTranslationSummary : ui.manualModelDetail
    }

    private var voiceSummaryDetail: String {
        settings.snapshot.ttsBackendPreference == .hybrid ? ui.smartVoiceSummary : ui.manualModelDetail
    }

    private var enginePickerRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            RTSectionTitle(ui.quickEnginePath, subtitle: ui.quickEngineSubtitle)

            modelPickerRow(
                title: ui.hear,
                selectedTitle: selectedASRTitle,
                selectedDetail: selectedASRDetail,
                systemImage: "ear.fill"
            ) {
                Button(ui.autoSpeechRecognition) {
                    settings.snapshot.speechBackendPreference = .hybrid
                }
                ForEach(ModelManager.whisperModels) { model in
                    Button(model.name) {
                        settings.snapshot.speechBackendPreference = .mlxAudio
                        Task { await modelManager.changeWhisperModel(to: model) }
                    }
                }
                Button(ui.appleSpeech) {
                    settings.snapshot.speechBackendPreference = .appleSpeech
                }
            }

            modelPickerRow(
                title: ui.translate,
                selectedTitle: selectedLLMTitle,
                selectedDetail: selectedLLMDetail,
                systemImage: "brain.head.profile"
            ) {
                Button(ui.smartModel) {
                    settings.snapshot.backendPreference = .hybrid
                }
                Button(ui.appleTranslation) {
                    settings.snapshot.backendPreference = .appleTranslation
                }
                ForEach(ModelManager.translationModels) { model in
                    Button(model.name) {
                        settings.snapshot.backendPreference = .mlxLocal
                        Task { await modelManager.changeTranslationModel(to: model) }
                    }
                }
                ForEach(ModelManager.unsupportedTranslationModels) { model in
                    Button("\(model.name) (\(ui.iosUnsupported))") {}
                        .disabled(true)
                }
            }

            modelPickerRow(
                title: ui.speak,
                selectedTitle: selectedTTSTitle,
                selectedDetail: selectedTTSDetail,
                systemImage: "speaker.wave.2.fill"
            ) {
                Button(ui.smartModel) {
                    settings.snapshot.ttsBackendPreference = .hybrid
                }
                Button(ui.piperTTS) {
                    settings.snapshot.ttsBackendPreference = .piper
                    Task {
                        if let model = ModelManager.ttsModels.first(where: { EngineCapabilityMatrix.isPiperTTS(repo: $0.repo) }) {
                            await modelManager.changeTTSModel(to: model)
                        }
                    }
                }
                Button(ui.metaMMSTTS) {
                    settings.snapshot.ttsBackendPreference = .metaMMS
                    Task { await modelManager.changeTTSModel(to: ModelManager.metaMMSTTSModel) }
                }
                Button(ui.appleSystemTTS) {
                    settings.snapshot.ttsBackendPreference = .system
                }
            }
        }
    }

    private var modelDownloadsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            modelSection(
                title: ui.hearModels,
                subtitle: ui.hearModelsSubtitle,
                models: ModelManager.whisperModels,
                selectedModel: modelManager.selectedWhisperModel,
                state: modelManager.whisperState,
                purgeAction: { model in
                    pendingModelPurge = .init(kind: .speech, model: model)
                },
                action: { model in
                    settings.snapshot.speechBackendPreference = speechBackend(for: model)
                    Task { await modelManager.changeWhisperModel(to: model) }
                }
            )

            modelSection(
                title: ui.translateModels,
                subtitle: ui.translateModelsSubtitle,
                models: ModelManager.translationModels,
                selectedModel: modelManager.selectedTranslationModel,
                state: modelManager.translationState,
                purgeAction: { model in
                    pendingModelPurge = .init(kind: .translation, model: model)
                },
                action: { model in
                    settings.snapshot.backendPreference = .mlxLocal
                    Task { await modelManager.changeTranslationModel(to: model) }
                }
            )

            modelSection(
                title: ui.voiceModels,
                subtitle: ui.voiceModelsSubtitle,
                models: ModelManager.ttsModels,
                selectedModel: modelManager.selectedTTSModel,
                state: modelManager.ttsState,
                purgeAction: { model in
                    pendingModelPurge = .init(kind: .tts, model: model)
                },
                action: { model in
                    if settings.snapshot.ttsBackendPreference != .hybrid {
                        settings.snapshot.ttsBackendPreference = ttsBackend(for: model)
                    }
                    Task { await modelManager.changeTTSModel(to: model) }
                }
            )
        }
    }

    private var audioSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTSectionTitle(ui.audio, subtitle: ui.audioSubtitle)

                valueSlider(
                    title: ui.micSensitivity,
                    value: Binding(
                        get: { settings.snapshot.micSensitivity },
                        set: { settings.snapshot.micSensitivity = $0 }
                    ),
                    range: 0.1...1.0,
                    format: "%.2f"
                )

                valueSlider(
                    title: ui.speechTimeout,
                    value: Binding(
                        get: { settings.snapshot.speechTimeoutSeconds },
                        set: { settings.snapshot.speechTimeoutSeconds = $0 }
                    ),
                    range: 0.5...5.0,
                    format: "%.1fs"
                )

                valueSlider(
                    title: ui.preSpeechCache,
                    value: Binding(
                        get: { settings.snapshot.preSpeechBufferSeconds },
                        set: { settings.snapshot.preSpeechBufferSeconds = $0 }
                    ),
                    range: 0.0...2.0,
                    format: "%.1fs"
                )

                settingToggle(
                    title: ui.deepFilterNetEnhancement,
                    subtitle: ui.deepFilterNetEnhancementSubtitle,
                    systemImage: "waveform.badge.magnifyingglass",
                    tint: .teal,
                    isOn: Binding(
                        get: { settings.snapshot.liveDeepFilterNetEnabled },
                        set: { settings.snapshot.liveDeepFilterNetEnabled = $0 }
                    )
                )

                Stepper(value: Binding(
                    get: { settings.snapshot.beamSize },
                    set: { settings.snapshot.beamSize = $0 }
                ), in: 1...8) {
                    HStack {
                        Text(ui.beamSize)
                        Spacer()
                        Text("\(settings.snapshot.beamSize)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(RTTheme.secondaryText)
                    }
                }

                settingToggle(
                    title: ui.holdToTalk,
                    subtitle: ui.pressAndReleaseManually,
                    systemImage: "hand.tap.fill",
                    tint: RTTheme.accent,
                    isOn: Binding(
                        get: { settings.snapshot.manualWalkieMode },
                        set: { settings.snapshot.manualWalkieMode = $0 }
                    )
                )
            }
        }
    }

    private var ttsSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTVisualStatus(
                    title: ui.voiceOutput,
                    subtitle: ttsPreviewStatus,
                    systemImage: ttsPreviewStatusIcon,
                    state: ttsPreviewState
                )

                RTActionIconButton(
                    ttsPreview.isGenerating ? ui.generating : (ttsPreview.isSpeaking ? ui.stop : ui.testVoice),
                    systemImage: ttsPreview.isSpeaking ? "stop.fill" : "speaker.wave.2.fill",
                    isProminent: !ttsPreview.isSpeaking,
                    isLoading: ttsPreview.isGenerating
                ) {
                    playTTSTest()
                }

                if let error = ttsPreview.lastError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(RTTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    #if DEBUG
    private var liveReplayDiagnosticsSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader(
                    title: ui.debugReplay,
                    subtitle: ui.liveReplayHiddenSubtitle,
                    badge: liveReplayFileExists ? ui.ready : ui.liveNeedsSetup,
                    badgeIcon: liveReplayFileExists ? "checkmark.circle" : "exclamationmark.triangle",
                    badgeTone: liveReplayFileExists ? .success : .warning
                )

                if liveReplayController.isRunning {
                    RTActionIconButton(ui.stop, systemImage: "stop.fill", tint: RTTheme.danger) {
                        liveReplayController.stop()
                    }
                } else {
                    RTActionIconButton(ui.replayLocalAudio, systemImage: "play.circle.fill") {
                        liveReplayController.startReplay()
                    }
                    .disabled(!liveReplayFileExists)
                }

                Text(liveReplayFileExists ? ui.replayAudioReady : ui.replayFileMissing)
                    .font(.caption)
                    .foregroundStyle(liveReplayFileExists ? RTTheme.secondaryText : RTTheme.warning)

                if let issue = liveReplayController.blockingIssue {
                    Text(issue.message)
                        .font(.caption)
                        .foregroundStyle(RTTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !liveReplayParagraphs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(ui.transcript)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RTTheme.secondaryText)

                        ForEach(liveReplayParagraphs.suffix(3)) { paragraph in
                            liveReplayParagraphRow(paragraph)
                        }
                    }
                }
            }
        }
    }

    private var liveReplayFileExists: Bool {
        LiveAudioReplayRecorder.defaultReplayFileExists
    }

    private var liveReplayParagraphs: [LiveTranscriptParagraph] {
        LiveTranscriptParagraph.paragraphs(from: liveReplayController.utterances)
    }

    private func liveReplayParagraphRow(_ paragraph: LiveTranscriptParagraph) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(liveReplayParagraphTitle(paragraph))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(RTTheme.secondaryText)

            if !paragraph.translatedText.isEmpty {
                Text(paragraph.translatedText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if settings.snapshot.showOriginalText, !paragraph.sourceText.isEmpty {
                Text(paragraph.sourceText)
                    .font(.caption2)
                    .foregroundStyle(RTTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
    }

    private func liveReplayParagraphTitle(_ paragraph: LiveTranscriptParagraph) -> String {
        "\(ui.languageName(paragraph.sourceLanguage)) \(ui.to) \(ui.languageName(paragraph.targetLanguage))"
    }
    #endif

    private var storageSection: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTSectionTitle(ui.storage, subtitle: ui.storageSubtitle)

                HStack {
                    Label(ui.modelCache, systemImage: "internaldrive")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)

                    Spacer()

                    Text(ByteCountFormatter.string(fromByteCount: modelManager.cacheSizeBytes(), countStyle: .file))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(RTTheme.secondaryText)
                }

                NavigationLink {
                    TranslationHistoryView(settings: settings)
                } label: {
                    HStack {
                        Label(ui.translationHistory, systemImage: "clock.arrow.circlepath")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RTTheme.primaryText)

                        Spacer()

                        Text(ui.itemCount(historyStore.records.count))
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(RTTheme.secondaryText)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RTTheme.tertiaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                RTActionIconButton(ui.purgeModels, systemImage: "trash", tint: RTTheme.danger) {
                    showPurgeAlert = true
                }
            }
        }
    }

    private func languageMenuTile(title: String, systemImage: String, tint: Color, code: Binding<String>) -> some View {
        Menu {
            ForEach(settings.languages) { language in
                Button(ui.languageMenuTitle(language)) {
                    code.wrappedValue = language.code
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(tint)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RTTheme.secondaryText)
                }

                HStack(spacing: 6) {
                    Text(ui.languageName(LanguageCatalog.language(for: code.wrappedValue, includeLowQuality: settings.snapshot.enableLowQualityLanguages)))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)

                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(RTTheme.secondaryText)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(tint.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
        }
        .accessibilityLabel("\(title) language")
    }

    private var commonLanguagePickerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "globe.asia.australia.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RTTheme.accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(ui.commonLanguages)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(ui.commonLanguagesSubtitle)
                    .font(.caption)
                    .foregroundStyle(RTTheme.secondaryText)
                    .lineLimit(2)
            }

            Spacer(minLength: 12)

            Menu {
                ForEach(settings.languages) { language in
                    let isSelected = settings.isCommonLanguage(language)
                    Button {
                        settings.setCommonLanguage(language, isEnabled: !isSelected)
                    } label: {
                        Label(
                            ui.languageMenuTitle(language),
                            systemImage: isSelected ? "checkmark.circle.fill" : "circle"
                        )
                    }
                    .disabled(isSelected && settings.snapshot.commonLanguageCodes.count <= 2)
                }
            } label: {
                HStack(spacing: 4) {
                    Text("\(settings.commonLanguages.count)")
                        .font(.subheadline.weight(.bold))
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(RTTheme.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RTTheme.accent.opacity(0.12))
                .clipShape(Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
            .accessibilityLabel(ui.commonLanguageSelection)
        }
        .padding(12)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
    }

    private var commonLanguageSummary: String {
        settings.commonLanguages
            .map { ui.languageName($0) }
            .joined(separator: ", ")
    }

    private func settingToggle(title: String, subtitle: String, systemImage: String, tint: Color, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(tint.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(RTTheme.secondaryText)
                        .lineLimit(1)
                }
            }
        }
        .toggleStyle(SwitchToggleStyle(tint: tint))
        .padding(10)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
    }

    private func languageRow(title: String, code: Binding<String>) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RTTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            Spacer(minLength: 8)

            Menu {
                ForEach(settings.interfaceLanguages) { language in
                    Button(ui.languageMenuTitle(language)) {
                        code.wrappedValue = language.code
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(ui.languageName(settings.interfaceLanguage(for: code.wrappedValue)))
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .font(.subheadline)
                .frame(maxWidth: 170, alignment: .trailing)
            }
        }
    }

    private func modelPickerRow<MenuContent: View>(
        title: String,
        selectedTitle: String,
        selectedDetail: String,
        systemImage: String,
        @ViewBuilder menuContent: @escaping () -> MenuContent
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RTTheme.accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .lineLimit(1)

                Text(selectedDetail)
                    .font(.caption)
                    .foregroundStyle(RTTheme.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            Menu(content: menuContent) {
                HStack(spacing: 6) {
                    Text(selectedTitle)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: 150, alignment: .trailing)
            }
        }
        .padding(12)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
    }

    private func smartModelSummaryRow(
        title: String,
        detail: String,
        systemImage: String,
        isSmart: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RTTheme.accent)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .lineLimit(1)

                Text(detail)
                    .font(.caption)
                    .foregroundStyle(RTTheme.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            RTStatusBadge(
                isSmart ? ui.autoStatus : ui.manualStatus,
                systemImage: isSmart ? "checkmark.circle.fill" : "slider.horizontal.3",
                tone: isSmart ? .progress : .neutral
            )
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(12)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var selectedASRTitle: String {
        switch settings.snapshot.speechBackendPreference {
        case .hybrid:
            return ui.smartModel
        case .appleSpeech:
            return ui.appleSpeech
        case .moonshine:
            return modelManager.selectedWhisperModel.name
        case .mlxAudio:
            return modelManager.selectedWhisperModel.name
        }
    }

    private var selectedASRDetail: String {
        switch settings.snapshot.speechBackendPreference {
        case .hybrid:
            return ui.autoSpeechRecognitionDetail
        case .appleSpeech:
            return appleAvailability?.speechDetail ?? ui.systemSpeechRecognition
        case .moonshine:
            return "\(modelManager.selectedWhisperModel.size), \(modelManager.selectedWhisperModel.ram) \(ui.memory)"
        case .mlxAudio:
            return "\(modelManager.selectedWhisperModel.size), \(modelManager.selectedWhisperModel.ram) \(ui.memory)"
        }
    }

    private func speechBackend(for model: AIModelInfo) -> SpeechBackendPreference {
        .mlxAudio
    }

    private func ttsBackend(for model: AIModelInfo) -> TTSBackendPreference {
        if EngineCapabilityMatrix.isPiperTTS(repo: model.repo) {
            return .piper
        }
        if EngineCapabilityMatrix.isMMSTTS(repo: model.repo) {
            return .metaMMS
        }
        return .mlxAudio
    }

    private var selectedLLMTitle: String {
        switch settings.snapshot.backendPreference {
        case .hybrid:
            return ui.smartModel
        case .appleFoundationModels, .appleNative, .appleTranslation:
            return ui.appleTranslation
        case .mlxLocal:
            return modelManager.selectedTranslationModel.name
        }
    }

    private var selectedLLMDetail: String {
        switch settings.snapshot.backendPreference {
        case .hybrid:
            return ui.smartTranslationDetail
        case .appleFoundationModels, .appleTranslation, .appleNative:
            return "\(ui.systemTranslationModel): \(appleAvailability?.translationStatus ?? ui.checking)."
        case .mlxLocal:
            return "\(modelManager.selectedTranslationModel.size), \(modelManager.selectedTranslationModel.ram) \(ui.memory)"
        }
    }

    private var selectedTTSTitle: String {
        switch settings.snapshot.ttsBackendPreference {
        case .hybrid:
            return ui.smartModel
        case .system:
            return ui.appleSystemTTS
        case .piper, .metaMMS, .moonshine, .mlxAudio:
            return modelManager.selectedTTSModel.name
        }
    }

    private var selectedTTSDetail: String {
        if settings.snapshot.ttsBackendPreference == .hybrid {
            return ui.smartTTSDetail
        }
        if settings.snapshot.ttsBackendPreference == .system {
            return appleAvailability?.systemTTSDetail ?? ui.installedSystemVoice
        }
        if TTSService.shouldUseSystemTTS(repo: modelManager.selectedTTSModel.repo, languageCode: settings.primaryLanguage.ttsCode) {
            return "\(ui.languageUsesAppleTTS) \(modelManager.selectedTTSModel.name) \(ui.modelDoesNotSupportIt)"
        }
        if EngineCapabilityMatrix.isPiperTTS(repo: modelManager.selectedTTSModel.repo) {
            return ui.piperTTSDetail
        }
        if EngineCapabilityMatrix.isMMSTTS(repo: modelManager.selectedTTSModel.repo) {
            return ui.metaMMSTTSDetail
        }
        return "\(modelManager.selectedTTSModel.size), \(modelManager.selectedTTSModel.ram) \(ui.memory)"
    }

    private func valueSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(RTTheme.secondaryText)
            }

            Slider(value: value, in: range)
                .tint(RTTheme.accent)
        }
    }

    private var ttsPreviewStatus: String {
        if ttsPreview.isGenerating { return ui.generating }
        if ttsPreview.isSpeaking { return ui.speaking }
        if let provider = ttsPreview.lastProvider { return provider.title }
        return modelManager.ttsState == .ready ? ui.ready : ui.systemReady
    }

    private var ttsPreviewStatusIcon: String {
        if ttsPreview.isGenerating { return "waveform" }
        if ttsPreview.isSpeaking { return "speaker.wave.2.fill" }
        if ttsPreview.lastProvider == .mlxAudioTTS
            || ttsPreview.lastProvider == .piperTTS
            || ttsPreview.lastProvider == .metaMMSTTS { return "cpu" }
        return "speaker.wave.2"
    }

    private var ttsPreviewStatusTone: RTStatusBadge.Tone {
        if ttsPreview.isGenerating || ttsPreview.isSpeaking { return .progress }
        if ttsPreview.lastError != nil { return .warning }
        return .success
    }

    private var ttsPreviewState: RTVisualState {
        if ttsPreview.isGenerating { return .loading }
        if ttsPreview.isSpeaking { return .active }
        if ttsPreview.lastError != nil { return .warning }
        return .ready
    }

    private var modelSetupState: RTVisualState {
        let states = [modelManager.whisperState, modelManager.translationState, modelManager.ttsState]
        if states.contains(where: isError) { return .warning }
        if states.contains(where: {
            if case .downloading = $0 { return true }
            return $0 == .loading
        }) { return .loading }
        if modelManager.whisperState == .ready && modelManager.translationState == .ready {
            return .ready
        }
        return .idle
    }

    private var voiceSetupState: RTVisualState {
        if ttsPreview.lastError != nil { return .warning }
        if ttsPreview.isGenerating { return .loading }
        if ttsPreview.isSpeaking { return .active }
        return isError(modelManager.ttsState) ? .warning : .ready
    }

    private func visualState(for state: ModelState) -> RTVisualState {
        switch state {
        case .ready:
            return .ready
        case .downloading, .loading:
            return .loading
        case .error:
            return .error
        case .unloaded:
            return .idle
        }
    }

    private func isError(_ state: ModelState) -> Bool {
        if case .error = state { return true }
        return false
    }

    private func playTTSTest() {
        if ttsPreview.isGenerating || ttsPreview.isSpeaking {
            ttsPreview.stop()
            return
        }

        let language = settings.primaryLanguage
        let backend = TranslationPipeline.resolvedTTSBackend(
            snapshot: settings.snapshot,
            languageCode: language.code,
            routePolicy: .standard
        )
        let previewModel: AIModelInfo
        switch backend {
        case .metaMMS:
            previewModel = ModelManager.metaMMSTTSModel
        case .piper:
            previewModel = ModelManager.piperTTSModel
        default:
            previewModel = modelManager.selectedTTSModel
        }
        let sampleText = language.code == "zh" ? "你好，语音测试。" : "Hello."
        ttsPreview.speak(
            text: sampleText,
            languageCode: language.ttsCode,
            backend: backend,
            mlxModelRepo: previewModel.repo,
            mlxModelDirectory: modelManager.ttsModelDirectory(for: previewModel),
            mlxModelReady: modelManager.isTTSModelReady(previewModel),
            voiceName: settings.snapshot.ttsVoiceName,
            systemRate: settings.snapshot.systemTTSRate,
            systemPitch: settings.snapshot.systemTTSPitch,
            mlxTemperature: settings.snapshot.mlxTTSTemperature
        )
    }

    private func sectionHeader(
        title: String,
        subtitle: String,
        badge: String,
        badgeIcon: String,
        badgeTone: RTStatusBadge.Tone
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RTSectionTitle(title, subtitle: subtitle)
                .layoutPriority(1)

            RTStatusBadge(badge, systemImage: badgeIcon, tone: badgeTone)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func modelSection(
        title: String,
        subtitle: String,
        models: [AIModelInfo],
        selectedModel: AIModelInfo,
        state: ModelState,
        purgeAction: @escaping (AIModelInfo) -> Void,
        action: @escaping (AIModelInfo) -> Void
    ) -> some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                sectionHeader(
                    title: title,
                    subtitle: subtitle,
                    badge: ui.modelStateLabel(state),
                    badgeIcon: state.badgeIcon,
                    badgeTone: state.badgeTone
                )

                if let progress = state.progress {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                            .tint(RTTheme.accent)

                        Text(ui.modelStateDetail(state))
                            .font(.caption)
                            .foregroundStyle(RTTheme.secondaryText)
                    }
                }

                VStack(spacing: 8) {
                    ForEach(models) { model in
                        modelRow(
                            model: model,
                            isSelected: selectedModel == model,
                            isDownloaded: modelManager.downloadedModels.contains(model.repo),
                            purgeAction: {
                                purgeAction(model)
                            },
                            action: {
                                action(model)
                            }
                        )
                    }
                }
            }
        }
    }

    private func modelRow(
        model: AIModelInfo,
        isSelected: Bool,
        isDownloaded: Bool,
        purgeAction: @escaping () -> Void,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: action) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(isSelected ? RTTheme.accent : RTTheme.tertiaryText)
                        .frame(width: 42, height: 42)
                        .background((isSelected ? RTTheme.accent : RTTheme.secondaryText).opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))

                    VStack(alignment: .leading, spacing: 7) {
                        Text(model.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RTTheme.primaryText)
                            .lineLimit(2)
                            .minimumScaleFactor(0.82)

                        modelMetaBadges(model: model, isDownloaded: isDownloaded)
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .layoutPriority(1)

            if isDownloaded {
                Button(role: .destructive, action: purgeAction) {
                    Image(systemName: "trash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RTTheme.danger)
                        .frame(width: 34, height: 34)
                        .background(RTTheme.danger.opacity(0.10))
                        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(ui.clear): \(model.name)")
            }
        }
        .padding(12)
        .background(isSelected ? RTTheme.accent.opacity(0.10) : RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous)
                .stroke(isSelected ? RTTheme.accent.opacity(0.32) : RTTheme.separator.opacity(0.55), lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func modelMetaBadges(model: AIModelInfo, isDownloaded: Bool) -> some View {
        let cacheText = isDownloaded ? ui.cached : ui.cloud
        let cacheIcon = isDownloaded ? "checkmark" : "icloud.and.arrow.down"
        let cacheTone: RTStatusBadge.Tone = isDownloaded ? .success : .neutral

        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                RTStatusBadge(cacheText, systemImage: cacheIcon, tone: cacheTone)
                RTStatusBadge(model.size, systemImage: "arrow.down.circle", tone: .neutral)
                RTStatusBadge(model.ram, systemImage: "memorychip", tone: .neutral)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    RTStatusBadge(cacheText, systemImage: cacheIcon, tone: cacheTone)
                    RTStatusBadge(model.size, systemImage: "arrow.down.circle", tone: .neutral)
                }
                RTStatusBadge(model.ram, systemImage: "memorychip", tone: .neutral)
            }

            VStack(alignment: .leading, spacing: 6) {
                RTStatusBadge(cacheText, systemImage: cacheIcon, tone: cacheTone)
                RTStatusBadge(model.size, systemImage: "arrow.down.circle", tone: .neutral)
                RTStatusBadge(model.ram, systemImage: "memorychip", tone: .neutral)
            }
        }
    }

    private func purgeModelCache(_ request: ModelPurgeRequest) {
        switch request.kind {
        case .speech:
            modelManager.purgeWhisperModel(request.model)
        case .translation:
            modelManager.purgeTranslationModel(request.model)
        case .tts:
            modelManager.purgeTTSModel(request.model)
        }
    }

}

private struct ModelPurgeRequest: Identifiable {
    enum Kind {
        case speech
        case translation
        case tts
    }

    let kind: Kind
    let model: AIModelInfo

    var id: String {
        "\(kind)-\(model.repo)"
    }
}
