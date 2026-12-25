import SwiftUI

public struct LoadingView: View {
    @ObservedObject var modelManager: ModelManager
    let snapshot: AppSettingsSnapshot
    private var ui: AppUIText { AppUIText(languageCode: snapshot.appLanguageCode) }
    private var zh: Bool { ui.languageCode == "zh" }
    var onFinishedLoading: () -> Void
    @State private var isDownloadingModels = false

    public init(modelManager: ModelManager, snapshot: AppSettingsSnapshot = .defaultValue,
                onFinishedLoading: @escaping () -> Void) {
        self.snapshot = snapshot
        self.modelManager = modelManager
        self.onFinishedLoading = onFinishedLoading
    }

    public var body: some View {
        RTAppBackground {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    statusCard
                    additionalModels
                    privacyCard
                }
                .padding(.horizontal, 20)
                .padding(.top, 28)
                .padding(.bottom, 112)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .safeAreaInset(edge: .bottom) {
                bottomAction
            }
        }
        .task {
            await modelManager.refreshCacheState()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(RTTheme.accent)
                        .frame(width: 56, height: 56)

                    Image(systemName: "captions.bubble.fill")
                        .font(.system(size: 27, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("VTranslator")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(RTTheme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)

                    Text(zh ? "离线同声传译" : "Offline simultaneous translation")
                        .font(.subheadline)
                        .foregroundStyle(RTTheme.secondaryText)
                        .lineLimit(2)
                }
            }

            HStack(spacing: 8) {
                RTStatusBadge(zh ? "本地" : "Local", systemImage: "lock.fill", tone: .success)
                RTStatusBadge(zh ? "设备端运行" : "On Device", systemImage: "iphone", tone: .neutral)
            }
        }
        .padding(.top, 8)
    }

    private var statusCard: some View {
        RTCard {
            VStack(alignment: .leading, spacing: 16) {
                RTSectionTitle(zh ? "基础模型" : "Setup path", subtitle: zh ? "识别、翻译和朗读。" : "Speech, translation, and voice.")

                RTModelStatusRow(
                    title: modelManager.selectedWhisperModel.name,
                    subtitle: (zh ? "语音识别" : "Hear speech") + " · \(modelManager.selectedWhisperModel.size)",
                    systemImage: "ear.fill",
                    state: modelManager.whisperState,
                    detail: ui.modelStateDetail(modelManager.whisperState)
                )

                Divider()

                RTModelStatusRow(
                    title: modelManager.selectedTranslationModel.name,
                    subtitle: (zh ? "文本翻译" : "Translate text") + " · \(modelManager.selectedTranslationModel.size)",
                    systemImage: "brain.head.profile",
                    state: modelManager.translationState,
                    detail: ui.modelStateDetail(modelManager.translationState)
                )

                Divider()

                RTModelStatusRow(
                    title: modelManager.selectedTTSModel.name,
                    subtitle: (zh ? "语音朗读" : "Speak result") + " · \(modelManager.selectedTTSModel.size)",
                    systemImage: "speaker.wave.2.fill",
                    state: modelManager.ttsState,
                    detail: ui.modelStateDetail(modelManager.ttsState)
                )
            }
        }
    }

    @ViewBuilder
    private var additionalModels: some View {
        let live = snapshot.liveASRModel
        let media = ModelManager.qwen3ASRGGUFModel
        let included = modelManager.downloadedModels.union([modelManager.selectedWhisperModel.repo])
        if !included.contains(live.repo) || !included.contains(media.repo) {
            RTCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(zh ? "按需下载" : "Separate downloads").font(.headline)
                    if !included.contains(live.repo) {
                        Text(zh ? "同声传译 · \(live.name) · \(live.size)" : "Live Translate · \(live.name) · \(live.size)")
                    }
                    if !included.contains(media.repo) {
                        Text(zh ? "媒体转写 · \(media.name) · \(media.size)" : "Media transcription · \(media.name) · \(media.size)")
                    }
                    Text(zh ? "进入对应功能后可单独下载。" : "Download these from the mode that needs them.")
                        .foregroundStyle(RTTheme.secondaryText)
                }
                .font(.footnote)
            }
        }
    }

    private var privacyCard: some View {
        RTCard {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "shield.checkered")
                    .font(.title3)
                    .foregroundStyle(RTTheme.success)
                    .frame(width: 28)

                VStack(alignment: .leading, spacing: 4) {
                    Text(zh ? "默认在本地处理" : "Local by default")
                        .font(.headline)
                        .foregroundStyle(RTTheme.primaryText)

                    Text(zh ? "可在设置中管理已下载的本地模型。" : "Audio and translations stay inside the app sandbox. Cached models can be managed later in Settings.")
                        .font(.footnote)
                        .foregroundStyle(RTTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var bottomAction: some View {
        RTBottomBar {
            VStack(spacing: 10) {
                if isDownloadingModels {
                    ProgressView(value: combinedProgress)
                        .progressViewStyle(.linear)
                        .tint(RTTheme.accent)

                    Text(zh ? "正在下载本地模型…" : "Downloading local models...")
                        .font(.footnote)
                        .foregroundStyle(RTTheme.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else if isReady {
                    Button(action: onFinishedLoading) {
                        Label(zh ? "开始使用" : "Get Started", systemImage: "arrow.right.circle.fill")
                    }
                    .buttonStyle(RTPrimaryButtonStyle())
                } else {
                    Button {
                        Task {
                            isDownloadingModels = true
                            await modelManager.startDownload()
                            isDownloadingModels = false
                        }
                    } label: {
                        Label(zh ? "下载基础模型" : "Download Local Models", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(RTPrimaryButtonStyle())

                    Button(action: onFinishedLoading) {
                        Label(zh ? "稍后下载" : "Continue", systemImage: "arrow.right")
                    }
                    .buttonStyle(RTSecondaryButtonStyle())
                }
            }
        }
    }

    private var isReady: Bool {
        modelManager.whisperState == .ready
            && modelManager.translationState == .ready
            && modelManager.ttsState == .ready
    }

    private var combinedProgress: Double {
        let whisper = modelManager.whisperState.progress ?? (modelManager.whisperState == .ready ? 1.0 : 0.0)
        let translation = modelManager.translationState.progress ?? (modelManager.translationState == .ready ? 1.0 : 0.0)
        let tts = modelManager.ttsState.progress ?? (modelManager.ttsState == .ready ? 1.0 : 0.0)
        return (whisper + translation + tts) / 3.0
    }

}
