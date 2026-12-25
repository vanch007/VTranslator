import SwiftUI

public struct VoiceReplySheet: View {
    @ObservedObject private var controller: VoiceReplyController
    @ObservedObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var isEditingSource = false

    public init(controller: VoiceReplyController, settings: AppSettings) {
        self.controller = controller
        self.settings = settings
    }

    private var ui: AppUIText {
        settings.uiText
    }

    public var body: some View {
        VStack(spacing: 0) {
            header

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    statusCard
                    holdControl
                    resultCard
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 22)
            }
        }
        .background(RTTheme.background.ignoresSafeArea())
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .onDisappear {
            if controller.state.isRecording {
                controller.cancelRecording()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
                Image(systemName: "mic.badge.plus")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(RTTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(ui.voiceReply)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .lineLimit(1)

                Text(directionText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RTTheme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Spacer(minLength: 8)

            Button {
                if controller.state.isRecording {
                    controller.cancelRecording()
                }
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(RTIconButtonStyle(tint: RTTheme.secondaryText))
            .accessibilityLabel(ui.close)
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .background(.ultraThinMaterial)
    }

    private var directionText: String {
        "\(ui.languageName(controller.sourceLanguage)) -> \(ui.languageName(controller.targetLanguage))"
    }

    private var statusCard: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 12) {
                RTStageRail([
                    RTProcessStage(id: "speak", title: ui.speak, systemImage: "mic.fill", state: speakStageState),
                    RTProcessStage(id: "recognize", title: ui.recognition, systemImage: "ear.fill", state: recognitionStageState),
                    RTProcessStage(id: "copy", title: ui.copied, systemImage: "doc.on.doc.fill", state: copyStageState)
                ])

                Label(statusText, systemImage: statusIcon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var holdControl: some View {
        VStack(spacing: 10) {
            RTVoiceHoldButton(
                ui.holdToReply,
                releaseTitle: ui.releaseToTranslate,
                slideToCancelTitle: ui.slideUpToCancel,
                releaseToCancelTitle: ui.releaseToCancel,
                processingTitle: processingTitle,
                isRecording: controller.state.isRecording,
                isProcessing: controller.state.isProcessing,
                tint: holdColor,
                onStart: controller.startHoldRecording,
                onCommit: controller.finishHoldRecording,
                onCancel: controller.cancelRecording
            )

            Text(ui.voiceReplySubtitle)
                .font(.caption)
                .foregroundStyle(RTTheme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var resultCard: some View {
        if let result = controller.result {
            RTCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 8) {
                        RTSectionTitle(ui.result, subtitle: result.didCopy ? ui.copiedToClipboard : directionText)

                        Button {
                            isEditingSource.toggle()
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(ui.editSourceText)
                    }

                    voiceReplyTextSection(
                        title: ui.input,
                        systemImage: "text.quote",
                        text: result.sourceText,
                        isPrimary: false
                    )

                    if isEditingSource {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(ui.editSourceText)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(RTTheme.secondaryText)

                            TextEditor(text: $controller.editableSourceText)
                                .frame(minHeight: 92)
                                .padding(8)
                                .scrollContentBackground(.hidden)
                                .background(RTTheme.subtleBackground)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(RTTheme.separator.opacity(0.55), lineWidth: 0.5)
                                )

                            RTActionIconButton(
                                ui.retranslate,
                                systemImage: "arrow.triangle.2.circlepath",
                                isProminent: true,
                                isLoading: controller.state == .translating
                            ) {
                                isEditingSource = false
                                controller.retryWithEditedSourceText()
                            }
                            .disabled(controller.state.isProcessing)
                            .opacity(controller.state.isProcessing ? 0.55 : 1)
                        }
                    }

                    voiceReplyTextSection(
                        title: ui.translation,
                        systemImage: "translate",
                        text: result.translatedText,
                        isPrimary: true
                    )

                    if let provider = result.translationProvider {
                        RTStatusBadge("\(ui.used) \(provider.title)", systemImage: "cpu", tone: .success)
                    }

                    HStack(spacing: 10) {
                        RTActionIconButton(ui.copyAgain, systemImage: "doc.on.doc") {
                            controller.copyTranslation()
                        }

                        RTActionIconButton(ui.playTranslation, systemImage: "speaker.wave.2.fill") {
                            controller.speakTranslation()
                        }
                    }
                }
            }
        } else {
            RTCard {
                RTEmptyState(
                    systemImage: "mic.fill",
                    title: ui.voiceReply,
                    message: ui.releaseToTranslate
                )
            }
        }
    }

    private func voiceReplyTextSection(
        title: String,
        systemImage: String,
        text: String,
        isPrimary: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.bold))
                .foregroundStyle(isPrimary ? RTTheme.accent : RTTheme.secondaryText)
                .lineLimit(1)

            Text(text.isEmpty ? " " : text)
                .font(isPrimary ? .body.weight(.semibold) : .body)
                .foregroundStyle(RTTheme.primaryText)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(isPrimary ? RTTheme.accent.opacity(0.10) : RTTheme.subtleBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(isPrimary ? RTTheme.accent.opacity(0.22) : RTTheme.separator.opacity(0.45), lineWidth: 0.5)
                )
        }
    }

    private var speakStageState: RTVisualState {
        switch controller.state {
        case .ready:
            return .idle
        case .listening:
            return .active
        case .recognizing, .translating, .copied:
            return .ready
        case .failed:
            return .warning
        }
    }

    private var recognitionStageState: RTVisualState {
        switch controller.state {
        case .ready, .listening:
            return .idle
        case .recognizing:
            return .loading
        case .translating, .copied:
            return .ready
        case .failed:
            return .warning
        }
    }

    private var copyStageState: RTVisualState {
        switch controller.state {
        case .ready, .listening, .recognizing, .translating:
            return .idle
        case .copied:
            return .ready
        case .failed:
            return .warning
        }
    }

    private var statusText: String {
        switch controller.state {
        case .ready:
            return ui.releaseToTranslate
        case .listening:
            return ui.liveListeningStatus
        case .recognizing:
            return ui.recognizingSpeech
        case .translating:
            return ui.translatingReply
        case .copied:
            return ui.copiedToClipboard
        case .failed(let message):
            return message
        }
    }

    private var statusIcon: String {
        switch controller.state {
        case .ready:
            return "mic"
        case .listening:
            return "waveform"
        case .recognizing:
            return "ear"
        case .translating:
            return "arrow.triangle.2.circlepath"
        case .copied:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch controller.state {
        case .ready:
            return RTTheme.secondaryText
        case .listening, .recognizing, .translating:
            return RTTheme.accent
        case .copied:
            return RTTheme.success
        case .failed:
            return RTTheme.warning
        }
    }

    private var holdColor: Color {
        switch controller.state {
        case .failed:
            return RTTheme.warning
        case .copied:
            return RTTheme.success
        default:
            return RTTheme.accent
        }
    }

    private var processingTitle: String {
        switch controller.state {
        case .translating:
            return ui.translatingReply
        default:
            return ui.recognizingSpeech
        }
    }
}

public struct VoiceReplyHoldButton: View {
    @ObservedObject private var controller: VoiceReplyController
    @ObservedObject private var settings: AppSettings
    private let showsSubtitle: Bool

    public init(
        controller: VoiceReplyController,
        settings: AppSettings,
        showsSubtitle: Bool = false
    ) {
        self.controller = controller
        self.settings = settings
        self.showsSubtitle = showsSubtitle
    }

    private var ui: AppUIText {
        settings.uiText
    }

    public var body: some View {
        VStack(spacing: showsSubtitle ? 5 : 0) {
            RTVoiceHoldButton(
                ui.holdToReply,
                releaseTitle: ui.releaseToTranslate,
                slideToCancelTitle: ui.slideUpToCancel,
                releaseToCancelTitle: ui.releaseToCancel,
                processingTitle: title,
                isRecording: controller.state.isRecording,
                isProcessing: controller.state.isProcessing,
                tint: tint,
                onStart: controller.startHoldRecording,
                onCommit: controller.finishHoldRecording,
                onCancel: controller.cancelRecording
            )

            if showsSubtitle {
                Text(subtitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(subtitleColor)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.82)
            }
        }
        .onDisappear {
            if controller.state.isRecording {
                controller.cancelRecording()
            }
        }
    }

    private var title: String {
        switch controller.state {
        case .ready:
            return ui.holdToReply
        case .listening:
            return ui.releaseToTranslate
        case .recognizing:
            return ui.recognizingSpeech
        case .translating:
            return ui.translatingReply
        case .copied:
            return ui.copiedToClipboard
        case .failed:
            return ui.holdToReply
        }
    }

    private var subtitle: String {
        switch controller.state {
        case .failed(let message):
            return message
        case .copied:
            return "\(ui.languageName(controller.sourceLanguage)) -> \(ui.languageName(controller.targetLanguage))"
        default:
            return ui.voiceReplySubtitle
        }
    }

    private var tint: Color {
        switch controller.state {
        case .failed:
            return RTTheme.warning
        case .copied:
            return RTTheme.success
        default:
            return RTTheme.accent
        }
    }

    private var subtitleColor: Color {
        switch controller.state {
        case .failed:
            return RTTheme.warning
        case .copied:
            return RTTheme.success
        default:
            return RTTheme.secondaryText
        }
    }
}

public struct VoiceReplyInlinePanel: View {
    @ObservedObject private var controller: VoiceReplyController
    @ObservedObject private var settings: AppSettings

    public init(controller: VoiceReplyController, settings: AppSettings) {
        self.controller = controller
        self.settings = settings
    }

    private var ui: AppUIText {
        settings.uiText
    }

    public var body: some View {
        if shouldShowPanel {
            VStack(alignment: .leading, spacing: 10) {
                Label(statusText, systemImage: statusIcon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(statusColor)
                    .fixedSize(horizontal: false, vertical: true)

                if controller.result != nil || !controller.editableSourceText.isEmpty {
                    editableRecognitionBox
                }

                if let result = controller.result {
                    translationBox(result)
                    resultActions(result)
                }
            }
            .padding(12)
            .rtGlassSurface(cornerRadius: 16)
        }
    }

    private var editableRecognitionBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(ui.recognition, systemImage: "ear.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(RTTheme.secondaryText)
                .lineLimit(1)

            TextEditor(text: $controller.editableSourceText)
                .font(.subheadline)
                .foregroundStyle(RTTheme.primaryText)
                .frame(minHeight: 68, maxHeight: 96)
                .padding(8)
                .scrollContentBackground(.hidden)
                .background(RTTheme.background.opacity(0.72))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(RTTheme.separator.opacity(0.45), lineWidth: 0.5)
                )
                .disabled(controller.state.isRecording || controller.state.isProcessing)
        }
    }

    private func translationBox(_ result: VoiceReplyResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(ui.translation, systemImage: "translate")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(RTTheme.accent)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if result.didCopy {
                    Label(ui.copied, systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(RTTheme.success)
                        .lineLimit(1)
                }
            }

            Text(result.translatedText.isEmpty ? " " : result.translatedText)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RTTheme.primaryText)
                .lineSpacing(3)
                .lineLimit(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(RTTheme.accent.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(RTTheme.accent.opacity(0.22), lineWidth: 0.5)
                )
        }
    }

    private func resultActions(_ result: VoiceReplyResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RTActionIconButton(
                    ui.retranslate,
                    systemImage: "arrow.triangle.2.circlepath",
                    isLoading: controller.state == .translating
                ) {
                    controller.retryWithEditedSourceText()
                }
                .disabled(controller.state.isProcessing || controller.editableSourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(controller.state.isProcessing ? 0.55 : 1)

                RTActionIconButton(ui.copyAgain, systemImage: "doc.on.doc") {
                    controller.copyTranslation()
                }
                .disabled(controller.state.isProcessing)
                .opacity(controller.state.isProcessing ? 0.55 : 1)
            }
        }
    }

    private var shouldShowPanel: Bool {
        switch controller.state {
        case .ready:
            return controller.result != nil || !controller.editableSourceText.isEmpty
        case .listening, .recognizing, .translating, .copied, .failed:
            return true
        }
    }

    private var statusText: String {
        switch controller.state {
        case .ready:
            return ui.releaseToTranslate
        case .listening:
            return ui.liveListeningStatus
        case .recognizing:
            return ui.recognizingSpeech
        case .translating:
            return ui.translatingReply
        case .copied:
            return ui.copiedToClipboard
        case .failed(let message):
            return message
        }
    }

    private var statusIcon: String {
        switch controller.state {
        case .ready:
            return "mic"
        case .listening:
            return "waveform"
        case .recognizing:
            return "ear"
        case .translating:
            return "arrow.triangle.2.circlepath"
        case .copied:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch controller.state {
        case .ready:
            return RTTheme.secondaryText
        case .listening, .recognizing, .translating:
            return RTTheme.accent
        case .copied:
            return RTTheme.success
        case .failed:
            return RTTheme.warning
        }
    }
}
