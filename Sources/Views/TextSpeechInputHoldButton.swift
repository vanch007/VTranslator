import SwiftUI

public struct TextSpeechInputHoldButton: View {
    @ObservedObject private var controller: TextSpeechInputController
    @ObservedObject private var settings: AppSettings
    private let onFinish: () -> Void

    public init(
        controller: TextSpeechInputController,
        settings: AppSettings,
        onFinish: @escaping () -> Void
    ) {
        self.controller = controller
        self.settings = settings
        self.onFinish = onFinish
    }

    private var ui: AppUIText {
        settings.uiText
    }

    public var body: some View {
        RTVoiceHoldButton(
            ui.holdToTalk,
            releaseTitle: ui.releaseToTranslate,
            slideToCancelTitle: ui.slideUpToCancel,
            releaseToCancelTitle: ui.releaseToCancel,
            processingTitle: ui.recognizingSpeech,
            isRecording: controller.state.isRecording,
            isProcessing: controller.state.isProcessing,
            tint: tint,
            onStart: controller.startRecording,
            onCommit: {
                guard controller.state.isRecording else { return }
                onFinish()
            },
            onCancel: controller.cancelRecording
        )
        .onDisappear {
            if controller.state.isRecording {
                controller.cancelRecording()
            }
        }
    }

    private var tint: Color {
        switch controller.state {
        case .failed:
            return RTTheme.warning
        default:
            return RTTheme.accent
        }
    }
}
