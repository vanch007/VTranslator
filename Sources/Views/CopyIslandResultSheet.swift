import SwiftUI

public struct CopyIslandPasteWindowView: View {
    public let isProcessing: Bool
    public let record: TranslationHistoryRecord?
    public let errorMessage: String?
    public let onDismiss: () -> Void
    public let onRetry: () -> Void
    public let onCopy: () -> Void
    public let onSpeak: () -> Void
    @ObservedObject private var voiceReplyController: VoiceReplyController
    @ObservedObject private var settings: AppSettings
    public let onEndIsland: () -> Void

    public init(
        isProcessing: Bool,
        record: TranslationHistoryRecord?,
        errorMessage: String?,
        onDismiss: @escaping () -> Void,
        onRetry: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onSpeak: @escaping () -> Void,
        voiceReplyController: VoiceReplyController,
        settings: AppSettings,
        onEndIsland: @escaping () -> Void
    ) {
        self.isProcessing = isProcessing
        self.record = record
        self.errorMessage = errorMessage
        self.onDismiss = onDismiss
        self.onRetry = onRetry
        self.onCopy = onCopy
        self.onSpeak = onSpeak
        self.voiceReplyController = voiceReplyController
        self.settings = settings
        self.onEndIsland = onEndIsland
    }

    public var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(RTTheme.tertiaryText.opacity(0.42))
                .frame(width: 38, height: 5)
                .padding(.top, 9)
                .padding(.bottom, 8)

            HStack(spacing: 10) {
                Image(systemName: headerIcon)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(headerTint)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Copy Island")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)
                        .lineLimit(1)

                    Text(headerSubtitle)
                        .font(.caption)
                        .foregroundStyle(RTTheme.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }

                Spacer(minLength: 8)

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                }
                .buttonStyle(RTIconButtonStyle(tint: RTTheme.secondaryText))
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            content
        }
        .frame(maxWidth: 620)
        .rtGlassSurface(tint: RTTheme.accent.opacity(0.035), cornerRadius: 24)
        .shadow(color: .black.opacity(0.18), radius: 22, x: 0, y: 12)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
    }

    private var headerIcon: String {
        if isProcessing { return "arrow.triangle.2.circlepath" }
        if record != nil { return "checkmark.circle.fill" }
        return "doc.on.clipboard.fill"
    }

    private var headerTint: Color {
        if isProcessing { return .cyan }
        if record != nil { return RTTheme.success }
        return RTTheme.accent
    }

    private var headerSubtitle: String {
        if isProcessing { return "Listening to the clipboard" }
        if let record { return "\(record.sourceLanguageCode) -> \(record.targetLanguageCode)" }
        return "Paste or copy text to translate"
    }

    @ViewBuilder
    private var content: some View {
        if isProcessing {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ProgressView()
                        .tint(headerTint)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Translating clipboard")
                            .font(.headline)
                            .foregroundStyle(RTTheme.primaryText)

                        Text("Keep VTranslator open for the paste permission prompt.")
                            .font(.subheadline)
                            .foregroundStyle(RTTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        } else if let record {
            CopyIslandResultLayout(
                record: record,
                onCopy: onCopy,
                onSpeak: onSpeak,
                voiceReplyController: voiceReplyController,
                settings: settings,
                onEndIsland: onEndIsland
            )
        } else {
            VStack(alignment: .leading, spacing: 14) {
                RTVisualStatus(
                    title: "Clipboard",
                    subtitle: "Copy text in another app",
                    systemImage: "doc.on.clipboard",
                    state: errorMessage == nil ? .ready : .warning
                )

                if let errorMessage {
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(RTTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                RTActionIconButton("Paste", systemImage: "doc.on.clipboard", isProminent: true) {
                    onRetry()
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        }
    }
}

private struct CopyIslandResultLayout: View {
    let record: TranslationHistoryRecord
    let onCopy: () -> Void
    let onSpeak: () -> Void
    @ObservedObject var voiceReplyController: VoiceReplyController
    @ObservedObject var settings: AppSettings
    let onEndIsland: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CopyIslandResultHeader(record: record)

                    CopyIslandTextSection(
                        title: "Translation",
                        systemImage: "translate",
                        text: record.translatedText,
                        tint: RTTheme.accent,
                        isPrimary: true
                    )

                    CopyIslandTextSection(
                        title: "Original",
                        systemImage: "text.quote",
                        text: record.sourceText,
                        tint: RTTheme.secondaryText,
                        isPrimary: false
                    )
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
                .padding(.bottom, 18)
            }
            .frame(maxHeight: 420)

            Divider()
                .overlay(RTTheme.separator.opacity(0.45))

            CopyIslandResultActions(
                onCopy: onCopy,
                onSpeak: onSpeak,
                voiceReplyController: voiceReplyController,
                settings: settings,
                onEndIsland: onEndIsland
            )
        }
        .onAppear(perform: configureVoiceReplyDirection)
        .onChange(of: record.id) { _, _ in
            configureVoiceReplyDirection()
        }
    }

    private func configureVoiceReplyDirection() {
        voiceReplyController.setLanguageDirection(
            source: language(for: record.targetLanguageCode),
            target: language(for: record.sourceLanguageCode)
        )
    }

    private func language(for code: String) -> AppLanguage {
        LanguageCatalog.language(
            for: code,
            includeLowQuality: settings.snapshot.enableLowQualityLanguages
        )
    }
}

private struct CopyIslandResultHeader: View {
    let record: TranslationHistoryRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(RTTheme.success)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Translation ready")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .lineLimit(1)

                Text("\(record.sourceLanguageCode) -> \(record.targetLanguageCode)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RTTheme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Image(systemName: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(RTTheme.success)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct CopyIslandTextSection: View {
    let title: String
    let systemImage: String
    let text: String
    let tint: Color
    let isPrimary: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(title, systemImage: systemImage)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text(characterCountText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(RTTheme.tertiaryText)
                    .lineLimit(1)
            }

            Text(text.isEmpty ? "No text" : text)
                .font(isPrimary ? .body.weight(.semibold) : .body)
                .lineSpacing(4)
                .foregroundStyle(RTTheme.primaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(isPrimary ? tint.opacity(0.10) : RTTheme.subtleBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(isPrimary ? tint.opacity(0.22) : RTTheme.separator.opacity(0.45), lineWidth: 0.5)
                )
                .accessibilityLabel("\(title): \(text)")
        }
    }

    private var characterCountText: String {
        let count = text.count
        return count == 1 ? "1 char" : "\(count) chars"
    }
}

private struct CopyIslandResultActions: View {
    let onCopy: () -> Void
    let onSpeak: () -> Void
    @ObservedObject var voiceReplyController: VoiceReplyController
    @ObservedObject var settings: AppSettings
    let onEndIsland: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                RTActionIconButton("Copy", systemImage: "doc.on.doc") {
                    onCopy()
                }

                RTActionIconButton("Speak", systemImage: "speaker.wave.2.fill") {
                    onSpeak()
                }
            }

            VoiceReplyHoldButton(
                controller: voiceReplyController,
                settings: settings,
                showsSubtitle: true
            )

            VoiceReplyInlinePanel(controller: voiceReplyController, settings: settings)

            RTActionIconButton("End Island", systemImage: "xmark.circle.fill", tint: RTTheme.danger) {
                onEndIsland()
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .rtGlassSurface(tint: RTTheme.accent.opacity(0.06), cornerRadius: 20)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}
