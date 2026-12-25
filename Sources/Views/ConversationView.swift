import SwiftUI

struct MessageBubble: Identifiable, Equatable {
    let id: UUID
    let sender: String
    let originalText: String
    let translatedText: String
    let sourceLanguage: String
    let isMe: Bool
    var deliveryState: NearbyConversationDeliveryState?
    var deliveryError: String?
}

public struct ConversationView: View {
    @ObservedObject private var modelManager: ModelManager
    @ObservedObject private var settings: AppSettings
    @ObservedObject private var service: NearbyConversationService
    @StateObject private var pipeline: TranslationPipeline
    @StateObject private var historyStore = TranslationHistoryStore.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var messages: [MessageBubble] = []
    @State private var errorMessage: String?
    @State private var prewarmTask: Task<Void, Never>?
    @State private var isMuted = false

    public init(modelManager: ModelManager, settings: AppSettings, service: NearbyConversationService) {
        self.modelManager = modelManager
        self.settings = settings
        self.service = service
        _pipeline = StateObject(wrappedValue: TranslationPipeline(modelManager: modelManager, settings: settings))
    }

    public var body: some View {
        RTAppBackground {
            VStack(spacing: 0) {
                connectionHeader
                Divider()
                messageFeed
            }
            .safeAreaInset(edge: .bottom) { recorderBar }
        }
        .navigationTitle("Nearby Conversation")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem {
                Button {
                    isMuted.toggle()
                } label: {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                }
                .accessibilityLabel(isMuted ? "Unmute received translations" : "Mute received translations")
            }
        }
        .onAppear {
            setupCallbacks()
            service.start(settings: settings.snapshot)
            prewarmCurrentLanguages()
        }
        .onDisappear {
            service.onUtteranceReceived = nil
            service.onDeliveryChanged = nil
            service.stop()
            if pipeline.isRecording {
                pipeline.cancelRecording()
            }
            AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
            prewarmTask?.cancel()
        }
        .onChange(of: settings.snapshot) { _, snapshot in
            service.updateProfile(settings: snapshot)
            prewarmCurrentLanguages()
        }
        .onChange(of: service.state) { _, _ in
            prewarmCurrentLanguages()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                service.start(settings: settings.snapshot)
            } else {
                pipeline.cancelRecording()
                service.disconnect()
            }
        }
    }

    private var connectionHeader: some View {
        VStack(spacing: 12) {
            NearbyConversationPairingView(service: service, settings: settings)

            RTStageRail([
                RTProcessStage(id: "connect", title: "Connect", systemImage: isConnected ? "iphone.radiowaves.left.and.right" : "iphone.slash", state: isConnected ? .ready : .idle),
                RTProcessStage(id: "talk", title: "Talk", systemImage: pipeline.isRecording ? "waveform.circle.fill" : "mic.circle.fill", state: pipeline.isRecording ? .active : .idle),
                RTProcessStage(id: "send", title: "Send", systemImage: "arrow.up.message.fill", state: pipeline.isBusy ? .loading : .idle)
            ])
        }
        .padding(.horizontal, RTTheme.pagePadding)
        .padding(.vertical, 12)
        .background(RTTheme.cardBackground)
    }

    private var messageFeed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if messages.isEmpty {
                        RTEmptyState(
                            systemImage: "bubble.left.and.bubble.right",
                            title: isConnected ? "Ready to talk" : "Connect two devices",
                            message: isConnected ? "Speak one thought at a time. Translation stays on your devices." : "Use the two pairing actions above, one on each device."
                        )
                        .padding(.top, 64)
                    } else {
                        ForEach(messages) { message in
                            messageRow(message).id(message.id)
                        }
                    }
                }
                .padding(.horizontal, RTTheme.pagePadding)
                .padding(.vertical, 16)
                .padding(.bottom, 128)
            }
            .onChange(of: messages.count) {
                guard let lastMessage = messages.last else { return }
                withAnimation(.snappy(duration: 0.25)) {
                    proxy.scrollTo(lastMessage.id, anchor: .bottom)
                }
            }
        }
    }

    private var recorderBar: some View {
        RTBottomBar {
            VStack(spacing: 8) {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(RTTheme.danger)
                        .multilineTextAlignment(.center)
                }

                RTVoiceHoldButton(
                    settings.uiText.holdToTalk,
                    releaseTitle: settings.uiText.releaseToSend,
                    slideToCancelTitle: settings.uiText.slideUpToCancel,
                    releaseToCancelTitle: settings.uiText.releaseToCancel,
                    processingTitle: settings.uiText.processingSpeech,
                    isRecording: pipeline.isRecording,
                    isProcessing: pipeline.isBusy,
                    isEnabled: isConnected && !pipeline.isBusy,
                    onStart: startMic,
                    onCommit: stopMic,
                    onCancel: cancelMic
                )

                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(RTTheme.secondaryText)
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var isConnected: Bool {
        if case .connected = service.state { return true }
        return false
    }

    private var peerLanguage: AppLanguage? {
        guard case .connected(let peer) = service.state else { return nil }
        return LanguageCatalog.language(for: peer.localLanguage, includeLowQuality: true)
    }

    private var statusText: String {
        if !isConnected { return "Connect the other device before speaking." }
        if pipeline.isBusy { return "Transcribing and translating on device…" }
        if pipeline.isRecording { return "Recording \(settings.primaryLanguage.name). Release to send or slide up to cancel." }
        guard let peerLanguage else { return "Connect the other device before speaking." }
        return "Speak in \(settings.primaryLanguage.name); the other device receives \(peerLanguage.name)."
    }

    private func messageRow(_ message: MessageBubble) -> some View {
        HStack {
            if message.isMe { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(message.sender)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(message.isMe ? RTTheme.accent : RTTheme.secondaryText)
                    Spacer()
                    RTStatusBadge(message.sourceLanguage, systemImage: "character.bubble", tone: .neutral)
                }
                Text(message.translatedText)
                    .font(.body)
                    .foregroundStyle(RTTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if settings.snapshot.showOriginalText {
                    Text(message.originalText)
                        .font(.caption)
                        .foregroundStyle(RTTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if message.isMe, let state = message.deliveryState {
                    HStack(spacing: 4) {
                        Image(systemName: deliverySymbol(state))
                        Text(deliveryText(state))
                        if state == .failed {
                            Button("Retry") { retry(message) }
                                .fontWeight(.semibold)
                                .padding(.leading, 4)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(state == .failed ? RTTheme.danger : RTTheme.secondaryText)
                    if let deliveryError = message.deliveryError {
                        Text(deliveryError).font(.caption2).foregroundStyle(RTTheme.danger)
                    }
                }
            }
            .padding(12)
            .background(message.isMe ? RTTheme.accent.opacity(0.12) : RTTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(message.isMe ? RTTheme.accent.opacity(0.25) : RTTheme.separator.opacity(0.55), lineWidth: 0.5))
            if !message.isMe { Spacer(minLength: 40) }
        }
    }

    private func deliverySymbol(_ state: NearbyConversationDeliveryState) -> String {
        switch state {
        case .processing: return "ellipsis"
        case .sending: return "arrow.up.circle"
        case .delivered: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        }
    }

    private func deliveryText(_ state: NearbyConversationDeliveryState) -> String {
        switch state {
        case .processing: return "Processing"
        case .sending: return "Sending"
        case .delivered: return "Delivered"
        case .failed: return "Not delivered"
        }
    }

    private func setupCallbacks() {
        service.onUtteranceReceived = { envelope, utterance in
            Task { @MainActor in
                let source = LanguageCatalog.language(for: utterance.sourceLanguage, includeLowQuality: true)
                let peerName: String
                if case .connected(let peer) = service.state { peerName = peer.displayName } else { peerName = "Other device" }
                messages.append(MessageBubble(id: envelope.id, sender: peerName, originalText: utterance.originalText, translatedText: utterance.translatedText, sourceLanguage: source.name, isMe: false))
                if settings.snapshot.autoSpeakTranslations && !isMuted {
                    pipeline.speak(
                        utterance.translatedText,
                        language: settings.primaryLanguage,
                        outputDestination: .speaker
                    )
                }
            }
        }
        service.onDeliveryChanged = { id, state, failure in
            Task { @MainActor in
                guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
                messages[index].deliveryState = state
                messages[index].deliveryError = failure
            }
        }
    }

    private func startMic() {
        guard isConnected else { errorMessage = "Connect another device first."; return }
        do {
            errorMessage = nil
            try pipeline.startRecording()
        } catch { errorMessage = error.localizedDescription }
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

    private func stopMic() {
        guard pipeline.isRecording, let peerLanguage else {
            pipeline.cancelRecording(preservePreparation: true)
            errorMessage = "The other device language is unavailable. Reconnect and try again."
            return
        }
        Task {
            do {
                let (speech, translation) = try await pipeline.stopRecordingAndTranslate(
                    source: settings.primaryLanguage,
                    target: peerLanguage,
                    preserveAudioSession: true
                )
                let id = UUID()
                historyStore.append(result: translation, mode: .conversation)
                messages.append(MessageBubble(id: id, sender: "Me", originalText: speech.text, translatedText: translation.translatedText, sourceLanguage: settings.primaryLanguage.name, isMe: true, deliveryState: .sending))
                try await service.sendUtterance(id: id, originalText: speech.text, translatedText: translation.translatedText, sourceLanguage: settings.primaryLanguage.code, targetLanguage: peerLanguage.code)
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func cancelMic() {
        guard pipeline.isRecording else { return }
        pipeline.cancelRecording(preservePreparation: true)
        errorMessage = nil
    }

    private func retry(_ message: MessageBubble) {
        guard isConnected, let peerLanguage else {
            errorMessage = "Reconnect the other device before retrying."
            return
        }
        errorMessage = nil
        Task {
            do {
                try await service.sendUtterance(
                    id: message.id,
                    originalText: message.originalText,
                    translatedText: message.translatedText,
                    sourceLanguage: settings.primaryLanguage.code,
                    targetLanguage: peerLanguage.code
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func prewarmCurrentLanguages() {
        prewarmTask?.cancel()
        guard let target = peerLanguage else {
            prewarmTask = nil
            return
        }
        let source = settings.primaryLanguage
        prewarmTask = Task {
            await pipeline.prewarm(source: source, target: target, includeSpeech: false, includeTranslation: true, includeTTS: false, bidirectional: true)
        }
    }
}
