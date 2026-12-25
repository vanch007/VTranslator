import AVFoundation
import ReplayKit
import SwiftUI

public struct ScreenTranslatorView: View {
    @ObservedObject private var modelManager: ModelManager
    @ObservedObject private var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var controller: ScreenTranslatorController

    public init(modelManager: ModelManager, settings: AppSettings) {
        self.modelManager = modelManager
        self.settings = settings
        _controller = StateObject(
            wrappedValue: ScreenTranslatorController(modelManager: modelManager, settings: settings)
        )
    }

    public var body: some View {
        RTAppBackground {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    previewCard
                    controlsCard
                    captionsCard
                }
                .padding(RTTheme.pagePadding)
            }
        }
        .navigationTitle("Screen Translator")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                if controller.isProcessing {
                    controller.noteBroadcastLauncherStatus("Screen Translator active")
                }
            case .background:
                if controller.isProcessing {
                    controller.noteBroadcastLauncherStatus("Running in PiP background")
                }
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }

    private var header: some View {
        RTCard {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "rectangle.on.rectangle.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Color.cyan)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    Text("Screen subtitles")
                        .font(.headline)
                        .foregroundStyle(RTTheme.primaryText)

                    Text("\(settings.partnerLanguage.name) -> \(settings.primaryLanguage.name)")
                        .font(.subheadline)
                        .foregroundStyle(RTTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var previewCard: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 12) {
                RTSectionTitle("Floating window", subtitle: "Start once, then switch apps.")

                ScreenTranslatorPiPPreview(renderer: controller.renderer)
                    .frame(height: 210)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(RTTheme.separator.opacity(0.5), lineWidth: 0.5)
                    )

                RTStageRail(screenStages)
            }
        }
    }

    private var controlsCard: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 14) {
                RTSectionTitle("Controls", subtitle: "Pick VTranslator Screen Broadcast in the iOS sheet.")

                ScreenBroadcastLaunchButton(
                    onPrepare: {
                        controller.prepareForBroadcastLaunch()
                    },
                    onStatus: { message in
                        controller.noteBroadcastLauncherStatus(message)
                    }
                )
                .frame(height: 54)

                HStack(spacing: 10) {
                    RTActionIconButton("Stop PiP", systemImage: "pip.exit") {
                        controller.stopPiP()
                    }

                    RTActionIconButton(
                        controller.isProcessing ? "Pause OCR" : "Resume OCR",
                        systemImage: controller.isProcessing ? "pause.fill" : "play.fill"
                    ) {
                        controller.isProcessing ? controller.pauseProcessing() : controller.startProcessing()
                    }
                }

                statusGrid

                if let error = controller.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(RTTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var statusGrid: some View {
        HStack(spacing: 10) {
            metric("OCR", "\(controller.recognizedCount)")
            metric("Engine", screenTranslationProviderTitle(controller.lastProvider))
            metric("Frame", controller.latestFrameAgeText)
        }
    }

    private var screenStages: [RTProcessStage] {
        [
            RTProcessStage(id: "pip", title: "PiP", systemImage: controller.isPiPActive ? "pip.fill" : "pip", state: controller.isPiPActive ? .ready : .idle),
            RTProcessStage(id: "broadcast", title: "Broadcast", systemImage: controller.isBroadcastRunning ? "record.circle.fill" : "record.circle", state: controller.isBroadcastRunning ? .active : .idle),
            RTProcessStage(id: "ocr", title: "OCR", systemImage: "text.viewfinder", state: controller.recognizedCount > 0 ? .ready : (controller.isProcessing ? .loading : .idle)),
            RTProcessStage(id: "engine", title: "Engine", systemImage: "brain.head.profile", state: controller.lastProvider == nil ? .idle : .ready)
        ]
    }

    private func metric(_ title: String, _ value: String) -> some View {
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
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var captionsCard: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 12) {
                RTSectionTitle("Recent captions")

                if controller.captions.isEmpty {
                    RTEmptyState(
                        systemImage: "text.viewfinder",
                        title: "No screen text yet",
                        message: "Start PiP, start broadcast, then open another app with readable text."
                    )
                } else {
                    VStack(spacing: 10) {
                        ForEach(controller.captions) { caption in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(caption.sourceText)
                                    .font(.footnote)
                                    .foregroundStyle(RTTheme.secondaryText)
                                    .lineLimit(2)

                                Text(caption.translatedText)
                                    .font(.headline)
                                    .foregroundStyle(RTTheme.primaryText)
                                    .fixedSize(horizontal: false, vertical: true)

                                Text("\(caption.sourceLanguageCode) -> \(caption.targetLanguageCode) · \(screenTranslationProviderTitle(caption.provider))")
                                    .font(.caption)
                                    .foregroundStyle(RTTheme.tertiaryText)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RTTheme.subtleBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    private func screenTranslationProviderTitle(_ provider: AIBackendProvider?) -> String {
        guard let provider else { return "Auto" }
        if provider == .mlxLLM {
            return modelManager.selectedTranslationModel.name
        }
        return provider.title
    }
}

private struct ScreenTranslatorPiPPreview: UIViewRepresentable {
    let renderer: ScreenTranslatorPiPRenderer

    func makeUIView(context: Context) -> ScreenTranslatorPreviewUIView {
        ScreenTranslatorPreviewUIView(sampleLayer: renderer.sampleBufferDisplayLayer)
    }

    func updateUIView(_ uiView: ScreenTranslatorPreviewUIView, context: Context) {}
}

private final class ScreenTranslatorPreviewUIView: UIView {
    private let sampleLayer: AVSampleBufferDisplayLayer

    init(sampleLayer: AVSampleBufferDisplayLayer) {
        self.sampleLayer = sampleLayer
        super.init(frame: .zero)
        backgroundColor = .black
        layer.addSublayer(sampleLayer)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        sampleLayer.frame = bounds
    }
}

private struct ScreenBroadcastLaunchButton: UIViewRepresentable {
    let onPrepare: () -> Void
    let onStatus: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPrepare: onPrepare, onStatus: onStatus)
    }

    func makeUIView(context: Context) -> ScreenBroadcastPickerContainerView {
        let view = ScreenBroadcastPickerContainerView()
        view.configure(coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: ScreenBroadcastPickerContainerView, context: Context) {
        context.coordinator.onPrepare = onPrepare
        context.coordinator.onStatus = onStatus
        uiView.configure(coordinator: context.coordinator)
    }

    final class Coordinator: NSObject {
        var onPrepare: () -> Void
        var onStatus: (String) -> Void

        init(onPrepare: @escaping () -> Void, onStatus: @escaping (String) -> Void) {
            self.onPrepare = onPrepare
            self.onStatus = onStatus
        }

        @objc func systemPickerTapped() {
            onPrepare()
            onStatus("Open iOS broadcast sheet")
        }
    }
}

private final class ScreenBroadcastPickerContainerView: UIView {
    private let picker = RPSystemBroadcastPickerView(frame: .zero)
    private let launchButton = UIButton(type: .system)
    private let label = UILabel()
    private let icon = UIImageView(image: UIImage(systemName: "record.circle.fill"))
    private weak var coordinator: ScreenBroadcastLaunchButton.Coordinator?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemBlue
        layer.cornerRadius = 8
        clipsToBounds = true

        picker.preferredExtension = ScreenTranslatorShared.broadcastExtensionBundleID
        picker.showsMicrophoneButton = false
        picker.alpha = 0.01
        picker.isHidden = true
        picker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(picker)

        launchButton.backgroundColor = .clear
        launchButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(launchButton)

        label.text = "  Start Screen Translator"
        label.textAlignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        icon.tintColor = .white
        icon.contentMode = .scaleAspectFit
        icon.isUserInteractionEnabled = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)

        NSLayoutConstraint.activate([
            picker.leadingAnchor.constraint(equalTo: leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: trailingAnchor),
            picker.topAnchor.constraint(equalTo: topAnchor),
            picker.bottomAnchor.constraint(equalTo: bottomAnchor),

            launchButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            launchButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            launchButton.topAnchor.constraint(equalTo: topAnchor),
            launchButton.bottomAnchor.constraint(equalTo: bottomAnchor),

            label.centerXAnchor.constraint(equalTo: centerXAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 44),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),

            icon.trailingAnchor.constraint(equalTo: label.leadingAnchor, constant: -4),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 23),
            icon.heightAnchor.constraint(equalToConstant: 23)
        ])
    }

    required init?(coder: NSCoder) {
        nil
    }

    func configure(coordinator: ScreenBroadcastLaunchButton.Coordinator) {
        self.coordinator = coordinator
        picker.preferredExtension = ScreenTranslatorShared.broadcastExtensionBundleID
        launchButton.removeTarget(self, action: #selector(launchTapped), for: .touchUpInside)
        launchButton.addTarget(self, action: #selector(launchTapped), for: .touchUpInside)
        DispatchQueue.main.async {
            self.configurePickerButton()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        configurePickerButton()
    }

    private func configurePickerButton() {
        for case let button as UIButton in picker.subviews {
            button.frame = bounds
            button.backgroundColor = .clear
            button.tintColor = .clear
            button.setTitle("", for: .normal)
            button.setImage(nil, for: .normal)
        }
    }

    @objc private func launchTapped() {
        coordinator?.systemPickerTapped()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.configurePickerButton()
            if let button = self.picker.subviews.compactMap({ $0 as? UIButton }).first {
                button.sendActions(for: .touchUpInside)
            } else {
                self.coordinator?.onStatus("Broadcast picker failed: system button unavailable.")
            }
        }
    }
}
