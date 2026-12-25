import SwiftUI

public struct WalkieTalkieView: View {
    private enum Side {
        case upper
        case lower
    }

    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var modelManager: ModelManager
    @ObservedObject private var settings: AppSettings
    @StateObject private var pipeline: TranslationPipeline
    @StateObject private var historyStore = TranslationHistoryStore.shared
    @State private var upperCode: String
    @State private var lowerCode: String
    @State private var upperOriginal = ""
    @State private var upperTranslated = "Hold while they talk."
    @State private var lowerOriginal = ""
    @State private var lowerTranslated = "Hold while you talk."
    @State private var upperCanReplay = false
    @State private var lowerCanReplay = false
    @State private var activeSide: Side?
    @State private var autoResumeSide: Side?
    @State private var errorMessage: String?
    @State private var currentLatencyTrace: FaceToFaceLatencyTrace?
    @State private var prewarmTask: Task<Void, Never>?

    public init(modelManager: ModelManager, settings: AppSettings) {
        self.modelManager = modelManager
        self.settings = settings
        _pipeline = StateObject(
            wrappedValue: TranslationPipeline(
                modelManager: modelManager,
                settings: settings,
                modelPolicy: .skipMissingLocalModels,
                routePolicy: .fastOfflineFaceToFace
            )
        )
        _upperCode = State(initialValue: settings.snapshot.partnerLanguageCode)
        _lowerCode = State(initialValue: settings.snapshot.primaryLanguageCode)
    }

    public var body: some View {
        RTAppBackground {
            GeometryReader { geometry in
                let horizontalPadding: CGFloat = geometry.size.width >= 700 ? 32 : 16
                let verticalPadding: CGFloat = geometry.size.height < 700 ? 8 : 12
                let spacing: CGFloat = geometry.size.height < 700 ? 6 : 8
                let dividerHeight: CGFloat = errorMessage == nil ? 44 : 68
                let contentWidth = min(geometry.size.width - horizontalPadding * 2, 760)
                let availableHeight = geometry.size.height - verticalPadding * 2 - dividerHeight - spacing * 2
                let panelHeight = max(0, availableHeight / 2)

                VStack(spacing: spacing) {
                    speakerPanel(
                        title: settings.uiText.partner,
                        languageCode: $upperCode,
                        originalText: upperOriginal,
                        translatedText: upperTranslated,
                        isListening: activeSide == .upper,
                        canReplay: upperCanReplay,
                        actionTitle: localizedActionPrompt(for: upperCode, isListening: activeSide == .upper),
                        side: .upper,
                        showsDualControls: false
                    )
                    .frame(height: panelHeight)
                    .rotationEffect(.degrees(180))

                    centerDivider
                        .frame(height: dividerHeight)

                    speakerPanel(
                        title: settings.uiText.you,
                        languageCode: $lowerCode,
                        originalText: lowerOriginal,
                        translatedText: lowerTranslated,
                        isListening: activeSide == .lower,
                        canReplay: lowerCanReplay,
                        actionTitle: localizedActionPrompt(for: lowerCode, isListening: activeSide == .lower),
                        side: .lower,
                        showsDualControls: true
                    )
                    .frame(height: panelHeight)
                }
                .frame(width: contentWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, verticalPadding)
            }
        }
        .navigationTitle(settings.uiText.faceToFace)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            configureSpeechCallbacks()
            prewarmCurrentLanguages()
            if upperOriginal.isEmpty {
                upperTranslated = localizedInitialPrompt(for: upperCode)
            }
            if lowerOriginal.isEmpty {
                lowerTranslated = localizedInitialPrompt(for: lowerCode)
            }
        }
        .onChange(of: upperCode) { _, code in
            prewarmCurrentLanguages()
            if upperOriginal.isEmpty {
                upperTranslated = localizedInitialPrompt(for: code)
            }
        }
        .onChange(of: lowerCode) { _, code in
            prewarmCurrentLanguages()
            if lowerOriginal.isEmpty {
                lowerTranslated = localizedInitialPrompt(for: code)
            }
        }
        .onDisappear {
            autoResumeSide = nil
            prewarmTask?.cancel()
            prewarmTask = nil
            if pipeline.isRecording {
                pipeline.cancelRecording()
            }
            AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                autoResumeSide = nil
                activeSide = nil
                if pipeline.isRecording {
                    pipeline.cancelRecording()
                }
                AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
            }
        }
    }

    private var upperLanguage: AppLanguage {
        LanguageCatalog.language(for: upperCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private var lowerLanguage: AppLanguage {
        LanguageCatalog.language(for: lowerCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private func localizedActionPrompt(for languageCode: String, isListening: Bool) -> String {
        if isListening {
            switch languageCode {
            case "zh": return "松手翻译"
            case "vi": return "Thả để dịch"
            case "id", "ms": return "Lepas untuk terjemahkan"
            case "th": return "ปล่อยเพื่อแปล"
            default: return "Release to translate"
            }
        } else {
            switch languageCode {
            case "zh": return "按住说话"
            case "vi": return "Giữ để nói"
            case "id", "ms": return "Tahan untuk bicara"
            case "th": return "กดค้างเพื่อพูด"
            default: return "Hold to talk"
            }
        }
    }

    private func localizedInitialPrompt(for languageCode: String) -> String {
        switch languageCode {
        case "zh": return "按住说话"
        case "vi": return "Giữ khi nói chuyện"
        case "id", "ms": return "Tahan saat berbicara"
        case "th": return "กดค้างขณะพูด"
        default: return "Hold while you talk"
        }
    }

    private var centerDivider: some View {
        VStack(spacing: 4) {
            HStack(spacing: 12) {
                Rectangle()
                    .fill(RTTheme.separator)
                    .frame(height: 0.5)

                Button(action: swapLanguages) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(RTIconButtonStyle(tint: RTTheme.secondaryText))
                .disabled(pipeline.isRecording || pipeline.isBusy)

                Rectangle()
                    .fill(RTTheme.separator)
                    .frame(height: 0.5)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(RTTheme.danger)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private func speakerPanel(
        title: String,
        languageCode: Binding<String>,
        originalText: String,
        translatedText: String,
        isListening: Bool,
        canReplay: Bool,
        actionTitle: String,
        side: Side,
        showsDualControls: Bool
    ) -> some View {
        let language = LanguageCatalog.language(for: languageCode.wrappedValue, includeLowQuality: settings.snapshot.enableLowQualityLanguages)

        return RTCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(RTTheme.primaryText)

                        languageMenu(selection: languageCode)
                    }

                    Spacer()

                    if isListening {
                        RTStatusBadge("Listening", systemImage: "waveform", tone: .progress)
                    } else {
                        Button {
                            replayTranslation(side)
                        } label: {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                        .buttonStyle(RTIconButtonStyle(tint: canReplay ? RTTheme.accent : RTTheme.tertiaryText))
                        .disabled(!canReplay || pipeline.isRecording || pipeline.isBusy)
                        .accessibilityLabel("Replay translated audio")
                    }
                }

                FaceToFaceTranscript(
                    translation: translatedText.isEmpty && !settings.snapshot.showOriginalText ? actionTitle : translatedText,
                    original: settings.snapshot.showOriginalText ? originalText : "",
                    isResult: canReplay
                )
                .background(RTTheme.subtleBackground)
                .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))

                if showsDualControls {
                    dualHoldButtons
                } else {
                    holdButton(
                        title: actionTitle,
                        side: side,
                        isListening: isListening,
                        disabled: pipeline.isBusy || language.textOnly
                    )
                }

                if language.textOnly {
                    Text("This language is text-only in low-quality mode.")
                        .font(.caption)
                        .foregroundStyle(RTTheme.warning)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    private var dualHoldButtons: some View {
        HStack(spacing: 10) {
            compactHoldButton(
                title: settings.uiText.you,
                side: .lower,
                isListening: activeSide == .lower,
                disabled: pipeline.isBusy || lowerLanguage.textOnly
            )
            compactHoldButton(
                title: settings.uiText.partner,
                side: .upper,
                isListening: activeSide == .upper,
                disabled: pipeline.isBusy || upperLanguage.textOnly
            )
        }
        .accessibilityElement(children: .contain)
    }

    private func compactHoldButton(
        title: String,
        side: Side,
        isListening: Bool,
        disabled: Bool
    ) -> some View {
        RTVoiceHoldButton(
            "\(title): \(settings.uiText.holdToTalk)",
            releaseTitle: settings.uiText.releaseToTranslate,
            slideToCancelTitle: settings.uiText.slideUpToCancel,
            releaseToCancelTitle: settings.uiText.releaseToCancel,
            processingTitle: settings.uiText.processingSpeech,
            isRecording: isListening,
            isProcessing: false,
            isEnabled: !disabled,
            showsGestureHint: false,
            onStart: { startHold(side) },
            onCommit: { endHold(side) },
            onCancel: { cancelHold(side) }
        )
    }

    private func holdButton(
        title: String,
        side: Side,
        isListening: Bool,
        disabled: Bool
    ) -> some View {
        RTVoiceHoldButton(
            title,
            releaseTitle: settings.uiText.releaseToTranslate,
            slideToCancelTitle: settings.uiText.slideUpToCancel,
            releaseToCancelTitle: settings.uiText.releaseToCancel,
            processingTitle: settings.uiText.processingSpeech,
            isRecording: isListening,
            isProcessing: false,
            isEnabled: !disabled,
            showsGestureHint: false,
            onStart: { startHold(side) },
            onCommit: { endHold(side) },
            onCancel: { cancelHold(side) }
        )
    }

    private func languageMenu(selection: Binding<String>) -> some View {
        Menu {
            ForEach(settings.commonLanguages) { language in
                Button(language.menuTitle) {
                    selection.wrappedValue = language.code
                }
            }
        } label: {
            RTStatusBadge(
                LanguageCatalog.language(for: selection.wrappedValue, includeLowQuality: settings.snapshot.enableLowQualityLanguages).name,
                systemImage: "character.bubble",
                tone: .neutral
            )
        }
    }

    private func startHold(_ side: Side) {
        guard activeSide != side, !pipeline.isBusy else { return }
        if pipeline.isRecording {
            pipeline.cancelRecording(preservePreparation: true)
        }
        autoResumeSide = nil
        activeSide = side
        errorMessage = nil

        do {
            try pipeline.startRecording()
            upperCanReplay = false
            lowerCanReplay = false
            if side == .upper {
                upperTranslated = "Listening for \(upperLanguage.name)..."
                upperOriginal = ""
            } else {
                lowerTranslated = "Listening for \(lowerLanguage.name)..."
                lowerOriginal = ""
            }
        } catch {
            errorMessage = error.localizedDescription
            activeSide = nil
        }
    }

    private func prepareHoldToTalkRecorder() {
        Task { @MainActor in
            await Task.yield()
            do {
                try pipeline.prepareForHoldToTalk()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func endHold(_ side: Side) {
        guard activeSide == side else { return }
        stopMic(side)
    }

    private func cancelHold(_ side: Side) {
        guard activeSide == side else { return }
        activeSide = nil
        pipeline.cancelRecording(preservePreparation: true)
        if side == .upper {
            upperTranslated = "Recording cancelled. Hold to try again."
        } else {
            lowerTranslated = "Recording cancelled. Hold to try again."
        }
    }

    private func stopMic(_ side: Side) {
        activeSide = nil
        let source = side == .upper ? upperLanguage : lowerLanguage
        let target = side == .upper ? lowerLanguage : upperLanguage
        currentLatencyTrace = FaceToFaceLatencyTrace(
            sourceLanguageCode: source.code,
            targetLanguageCode: target.code,
            audioSampleCount: 0
        )
        if side == .upper {
            lowerCanReplay = false
            lowerTranslated = "Transcribing and translating..."
        } else {
            upperCanReplay = false
            upperTranslated = "Transcribing and translating..."
        }

        Task {
            do {
                let (speech, translation) = try await pipeline.stopRecordingAndTranslate(
                    source: source,
                    target: target,
                    preserveAudioSession: true,
                    detectLanguage: false,
                    onStage: { event in
                        handlePipelineStage(event, side: side)
                    }
                )

                if side == .upper {
                    upperOriginal = speech.text
                    lowerTranslated = translation.translatedText
                    lowerOriginal = speech.text
                    lowerCanReplay = true
                    autoResumeSide = nil
                } else {
                    lowerOriginal = speech.text
                    upperTranslated = translation.translatedText
                    upperOriginal = speech.text
                    upperCanReplay = true
                    autoResumeSide = nil
                }
                historyStore.append(result: translation, mode: .walkieTalkie)
                markLatencyStage(.ttsRequest)
                pipeline.speak(
                    translation.translatedText,
                    language: target,
                    outputDestination: .speaker
                )
            } catch {
                recordLatencyFailure(error)
                errorMessage = error.localizedDescription
                activeSide = nil
                autoResumeSide = nil
                pipeline.cancelRecording(preservePreparation: true)
            }
        }
    }

    private func swapLanguages() {
        let old = upperCode
        upperCode = lowerCode
        lowerCode = old
        upperCanReplay = false
        lowerCanReplay = false
        prewarmCurrentLanguages()
    }

    private func replayTranslation(_ side: Side) {
        guard !pipeline.isRecording, !pipeline.isBusy else { return }
        switch side {
        case .upper:
            guard upperCanReplay, !upperTranslated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            pipeline.speak(upperTranslated, language: upperLanguage, outputDestination: .speaker)
        case .lower:
            guard lowerCanReplay, !lowerTranslated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            pipeline.speak(lowerTranslated, language: lowerLanguage, outputDestination: .speaker)
        }
    }

    private func configureSpeechCallbacks() {
        pipeline.tts.onSpeakingStarted = {
            markLatencyStage(.ttsStart)
            updateLatencyTrace { trace in
                trace.recordTTSProvider(pipeline.tts.lastProvider)
            }
        }
        pipeline.tts.onSpeakingFinished = {
            markLatencyStage(.complete)
        }
    }

    private func prewarmCurrentLanguages() {
        prewarmTask?.cancel()
        let upper = upperLanguage
        let lower = lowerLanguage
        let upperTTS = TranslationPipeline.resolvedTTSBackend(
            snapshot: settings.snapshot,
            languageCode: upper.code,
            routePolicy: .fastOfflineFaceToFace
        )
        let lowerTTS = TranslationPipeline.resolvedTTSBackend(
            snapshot: settings.snapshot,
            languageCode: lower.code,
            routePolicy: .fastOfflineFaceToFace
        )
        prewarmTask = Task {
            await pipeline.prewarm(
                source: upper,
                target: lower,
                includeSpeech: true,
                includeTranslation: true,
                includeTTS: upperTTS != .mlxAudio && lowerTTS != .mlxAudio,
                bidirectional: true
            )
        }
    }

    private func handlePipelineStage(_ event: TranslationPipelineStageEvent, side: Side) {
        switch event {
        case .asrStarted:
            markLatencyStage(.asrStart)
        case .asrFinished(let speech):
            markLatencyStage(.asrEnd)
            updateLatencyTrace { trace in
                trace.recordSpeech(speech)
            }
            if side == .upper {
                upperTranslated = ""
                upperOriginal = speech.text
                lowerOriginal = speech.text
                lowerTranslated = "Translating..."
            } else {
                lowerTranslated = ""
                lowerOriginal = speech.text
                upperOriginal = speech.text
                upperTranslated = "Translating..."
            }
        case .translationStarted:
            markLatencyStage(.translationStart)
        case .translationFinished(let translation):
            markLatencyStage(.translationEnd)
            updateLatencyTrace { trace in
                trace.recordTranslation(translation)
            }
        }
    }

    private func markLatencyStage(_ stage: FaceToFaceLatencyStageName) {
        updateLatencyTrace { trace in
            trace.mark(stage)
        }
    }

    private func recordLatencyFailure(_ error: Error) {
        updateLatencyTrace { trace in
            trace.recordFailure(error)
        }
    }

    private func updateLatencyTrace(_ update: (inout FaceToFaceLatencyTrace) -> Void) {
        guard var trace = currentLatencyTrace else { return }
        update(&trace)
        currentLatencyTrace = trace
    }
}

/// Keep the controls outside the scroll region, including when the upper card is rotated.
struct FaceToFaceTranscript: View {
    let translation: String
    let original: String
    let isResult: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if !translation.isEmpty {
                    Text(translation)
                        .font(isResult ? .largeTitle.bold() : .title2.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)
                }

                if !original.isEmpty {
                    Text(original)
                        .font(translation.isEmpty ? .title.bold() : .title2.weight(.medium))
                        .foregroundStyle(RTTheme.primaryText.opacity(0.85))
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .id(translation)
    }
}
