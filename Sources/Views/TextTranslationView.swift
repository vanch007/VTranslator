import SwiftUI

#if os(iOS)
import UIKit
#endif

public struct TextTranslationView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var modelManager: ModelManager
    @ObservedObject private var settings: AppSettings
    @StateObject private var pipeline: TranslationPipeline
    @StateObject private var speechInputController: TextSpeechInputController
    @StateObject private var historyStore = TranslationHistoryStore.shared

    @State private var inputText = ""
    @State private var primaryOutputText = ""
    @State private var bridgeOutputText = ""
    @State private var sourceCode: String
    @State private var targetCode: String
    @State private var bridgeCode: String
    @State private var isSecondTargetEnabled = false
    @State private var errorMessage: String?
    @State private var handledDraft: TextTranslationDraft?
    @State private var copiedText: String?
    @State private var prewarmTask: Task<Void, Never>?
    @State private var autoTranslateTask: Task<Void, Never>?
    @State private var isTranslationPending = false
    private let launchContext: TextTranslationLaunchContext?

    private var ui: AppUIText {
        settings.uiText
    }

    public init(
        modelManager: ModelManager,
        settings: AppSettings,
        launchContext: TextTranslationLaunchContext? = nil
    ) {
        self.modelManager = modelManager
        self.settings = settings
        self.launchContext = launchContext
        _pipeline = StateObject(wrappedValue: TranslationPipeline(modelManager: modelManager, settings: settings))
        _speechInputController = StateObject(wrappedValue: TextSpeechInputController(modelManager: modelManager, settings: settings))
        let session = TextTranslationSessionStore.shared
        _sourceCode = State(initialValue: session.sourceCode ?? settings.snapshot.primaryLanguageCode)
        _targetCode = State(initialValue: session.targetCode ?? settings.snapshot.partnerLanguageCode)
        _bridgeCode = State(initialValue: session.bridgeCode ?? settings.snapshot.textTranslationBridgeLanguageCode)
        _inputText = State(initialValue: session.inputText)
        _primaryOutputText = State(initialValue: session.primaryOutputText)
        _bridgeOutputText = State(initialValue: session.bridgeOutputText)
        _isSecondTargetEnabled = State(initialValue: !session.bridgeOutputText.isEmpty)
    }

    public var body: some View {
        RTAppBackground {
            ScrollView {
                VStack(alignment: .leading, spacing: RTTheme.contentSpacing) {
                    languageSelector
                    inputCard
                    if hasTranslationResult {
                        resultCard
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.horizontal, RTTheme.pagePadding)
                .padding(.vertical, 16)
                .padding(.bottom, 88)
            }
        }
        .animation(reduceMotion ? RTTheme.reducedMotionAnimation : RTTheme.responsiveSpring, value: hasTranslationResult)
        .safeAreaInset(edge: .bottom) {
            bottomActionBar
        }
        .navigationTitle(ui.textTranslation)
        .sensoryFeedback(.success, trigger: copiedText)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    clearSession()
                } label: {
                    Label(ui.newTranslation, systemImage: "square.and.pencil")
                }
                .disabled(inputText.isEmpty && primaryOutputText.isEmpty)
                .accessibilityLabel(ui.newTranslation)
            }
        }
        .onAppear {
            handledDraft = draft
            syncLaunchContextIfNeeded()
            prewarmCurrentLanguages()
        }
        .onChange(of: draft) { previous, current in
            if previous.source != current.source || previous.target != current.target {
                prewarmCurrentLanguages()
            }
            if previous.bridge != current.bridge {
                settings.setTextTranslationBridgeLanguage(bridgeLanguage)
            }
            // Speech and shortcut submissions can run before SwiftUI delivers this change.
            guard reconcileDraft(current), launchContext?.shouldAutoTranslate == true,
                  !current.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            scheduleTranslation(debounce: true)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                _ = reconcileDraft(draft)
                persistCurrentSession()
                speechInputController.cancelRecording()
                AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
            }
        }
        .onDisappear {
            _ = reconcileDraft(draft)
            prewarmTask?.cancel()
            prewarmTask = nil
            autoTranslateTask?.cancel()
            isTranslationPending = false
            speechInputController.cancelRecording()
        }
    }

    private var sourceLanguage: AppLanguage {
        LanguageCatalog.language(for: sourceCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private var targetLanguage: AppLanguage {
        LanguageCatalog.language(for: targetCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private var bridgeLanguage: AppLanguage {
        LanguageCatalog.language(for: bridgeCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private var visibleResultLanguages: [AppLanguage] {
        guard isSecondTargetEnabled,
              bridgeLanguage.code != targetLanguage.code,
              bridgeLanguage.code != sourceLanguage.code else {
            return [targetLanguage]
        }
        return TextTranslationOutputPlanner.resultLanguages(
            source: sourceLanguage,
            primaryTarget: targetLanguage,
            bridgeTarget: bridgeLanguage
        )
    }

    private var hasTranslationResult: Bool {
        !primaryOutputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var languageSelector: some View {
        RTSectionSurface(padding: 12, tint: RTTheme.accent.opacity(0.04)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .bottom, spacing: 10) {
                    languageMenu(title: ui.from, selection: $sourceCode)
                    swapButton
                        .padding(.bottom, 2)
                    languageMenu(title: ui.to, selection: $targetCode)
                }

                if isSecondTargetEnabled {
                    HStack(spacing: 8) {
                        Image(systemName: "plus.forwardslash.minus")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(RTTheme.secondaryText)
                        Text(settings.snapshot.appLanguageCode == "zh" ? "第二译文" : "Second Target")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(RTTheme.secondaryText)

                        Spacer()

                        bridgeMenuPill

                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isSecondTargetEnabled = false
                                bridgeOutputText = ""
                            }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(RTTheme.secondaryText)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove second language")
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                } else {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isSecondTargetEnabled = true
                            if bridgeCode == targetCode || bridgeCode == sourceCode {
                                if let alternate = settings.commonLanguages.first(where: { $0.code != targetCode && $0.code != sourceCode }) {
                                    bridgeCode = alternate.code
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle")
                                .font(.caption2.weight(.semibold))
                            Text(settings.snapshot.appLanguageCode == "zh" ? "添加第二译文" : "Add second language")
                                .font(.caption)
                        }
                        .foregroundStyle(RTTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            }
        }
    }

    private var inputCard: some View {
        RTSectionSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    RTSectionTitle(ui.input, subtitle: ui.languageName(sourceLanguage))

                    if !inputText.isEmpty {
                        Button(action: { clearSession() }) {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(RTTheme.secondaryText)
                        }
                        .buttonStyle(RTIconButtonStyle())
                        .accessibilityLabel(ui.clear)
                    }

                    Button(action: pasteFromClipboard) {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .buttonStyle(RTIconButtonStyle())
                    .accessibilityLabel(ui.pasteText)

                    Button(action: { pipeline.speak(inputText, language: sourceLanguage) }) {
                        Image(systemName: "speaker.wave.2")
                    }
                    .buttonStyle(RTIconButtonStyle())
                    .accessibilityLabel(ui.playSourceText)
                    .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                AdaptiveTextView(
                    text: $inputText,
                    placeholder: ui.typeOrPasteTextHere,
                    minHeight: 124,
                    maxHeight: 280
                )
                .frame(minHeight: 124, maxHeight: 280, alignment: .topLeading)
                .background(RTTheme.subtleBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(RTTheme.separator.opacity(0.65), lineWidth: 0.5)
                )
            }
        }
    }

    private var bottomActionBar: some View {
        RTBottomBar {
            VStack(spacing: 8) {
                statusLine

                HStack(spacing: 10) {
                    textSpeechInputButton

                    Button(action: triggerTranslation) {
                        if isTranslationPending {
                            Label(ui.translating, systemImage: "clock")
                        } else {
                            Label(ui.translate, systemImage: "arrow.right.circle.fill")
                        }
                    }
                    .buttonStyle(RTPrimaryButtonStyle())
                    .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTranslationPending || speechInputController.state.isProcessing)
                    .opacity(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isTranslationPending || speechInputController.state.isProcessing ? 0.55 : 1.0)
                }
            }
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        if let errorMessage {
            RTStatusBadge(errorMessage, systemImage: "exclamationmark.triangle.fill", tone: .danger)
        } else if case .failed(let message) = speechInputController.state {
            RTStatusBadge(message, systemImage: "exclamationmark.triangle.fill", tone: .danger)
        }
    }

    private var textSpeechInputButton: some View {
        TextSpeechInputHoldButton(controller: speechInputController, settings: settings) {
            speechInputController.finishRecording(sourceLanguage: sourceLanguage) { text, _ in
                inputText = text
                triggerTranslation()
            }
        }
    }

    @ViewBuilder
    private var resultCard: some View {
        if hasTranslationResult {
            RTSectionSurface(tint: RTTheme.accent.opacity(0.04)) {
                VStack(alignment: .leading, spacing: 12) {
                    RTSectionTitle(ui.result)

                    resultStack
                }
            }
        }
    }

    private var resultStack: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(visibleResultLanguages, id: \.code) { language in
                let text = language.code == targetLanguage.code ? primaryOutputText : bridgeOutputText
                if !text.isEmpty {
                    translationBlock(
                        title: ui.languageName(language),
                        text: text,
                        isPrimary: language.code == targetLanguage.code,
                        language: language
                    )
                }
            }
        }
    }

    private func translationBlock(
        title: String,
        text: String,
        isPrimary: Bool,
        language: AppLanguage
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label(title, systemImage: isPrimary ? "sparkles" : "link")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(isPrimary ? RTTheme.accent : RTTheme.secondaryText)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button(action: { copyText(text) }) {
                    Image(systemName: copiedText == text ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(RTIconButtonStyle(tint: copiedText == text ? RTTheme.success : RTTheme.accent))
                .accessibilityLabel(ui.copyTranslation)

                Button(action: { pipeline.speak(text, language: language) }) {
                    Image(systemName: "speaker.wave.2.fill")
                }
                .buttonStyle(RTIconButtonStyle())
                .accessibilityLabel(ui.playTranslation)
            }

            Text(text)
                .font(isPrimary ? .title3.weight(.semibold) : .body)
                .foregroundStyle(RTTheme.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(RTTheme.subtleBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .textSelection(.enabled)
        }
    }

    private func languageMenu(title: String, selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(RTTheme.secondaryText)

            Menu {
                ForEach(settings.commonLanguages) { language in
                    Button(ui.languageMenuTitle(language)) {
                        selection.wrappedValue = language.code
                    }
                }
            } label: {
                HStack {
                    Text(ui.languageName(LanguageCatalog.language(for: selection.wrappedValue, includeLowQuality: settings.snapshot.enableLowQualityLanguages)))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Spacer()

                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RTTheme.secondaryText)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(RTTheme.subtleBackground)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func languageMenuLabel(selection: Binding<String>) -> some View {
        Menu {
            ForEach(settings.commonLanguages) { language in
                Button(ui.languageMenuTitle(language)) {
                    selection.wrappedValue = language.code
                }
            }
        } label: {
            HStack {
                Text(ui.languageName(LanguageCatalog.language(for: selection.wrappedValue, includeLowQuality: settings.snapshot.enableLowQualityLanguages)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer()

                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RTTheme.secondaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RTTheme.subtleBackground)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var draft: TextTranslationDraft {
        TextTranslationDraft(text: inputText, source: sourceCode, target: targetCode,
                             bridge: bridgeCode, secondTargetEnabled: isSecondTargetEnabled)
    }

    private func reconcileDraft(_ current: TextTranslationDraft) -> Bool {
        guard current != handledDraft else { return false }
        autoTranslateTask?.cancel()
        isTranslationPending = false
        if handledDraft?.sharesPrimaryTranslation(with: current) != true {
            primaryOutputText = ""
        }
        bridgeOutputText = ""
        errorMessage = nil
        handledDraft = current
        persistCurrentSession()
        return true
    }

    private func triggerTranslation() {
        _ = reconcileDraft(draft)
        guard !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        scheduleTranslation(debounce: false)
    }

    private func scheduleTranslation(debounce: Bool) {
        autoTranslateTask?.cancel()
        let submitted = draft
        let source = sourceLanguage
        let target = targetLanguage
        let bridge = bridgeLanguage
        isTranslationPending = true
        autoTranslateTask = Task { @MainActor in
            do {
                try Task.checkCancellation()
                if debounce {
                    try await Task.sleep(for: .milliseconds(180))
                }
                try Task.checkCancellation()
                await performTranslation(submitted, source: source, target: target, bridge: bridge)
            } catch is CancellationError {
                // Input changes and navigation are expected cancellations.
            } catch {
                if !Task.isCancelled, draft == submitted { errorMessage = error.localizedDescription }
            }
            if !Task.isCancelled { isTranslationPending = false }
        }
    }

    private func swapLanguages() {
        let oldSource = sourceCode
        sourceCode = targetCode
        targetCode = oldSource
        if !primaryOutputText.isEmpty {
            inputText = primaryOutputText
        }
    }

    private func copyText(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        copiedText = text
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await MainActor.run {
                if copiedText == text {
                    copiedText = nil
                }
            }
        }
        #endif
    }

    private func pasteFromClipboard() {
        #if os(iOS)
        if let text = UIPasteboard.general.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inputText = text
            errorMessage = nil
        }
        #endif
    }

    private func syncLaunchContextIfNeeded() {
        guard let launchContext else {
            return
        }
        if let targetCode = launchContext.targetCode {
            self.targetCode = targetCode
        }
        if let bridgeCode = launchContext.bridgeCode {
            self.bridgeCode = bridgeCode
        }
        if launchContext.shouldSeedFromClipboard {
            pasteFromClipboard()
        }
        if launchContext.shouldAutoTranslate {
            triggerTranslation()
        }
    }

    private func clearSession() {
        autoTranslateTask?.cancel()
        inputText = ""
        primaryOutputText = ""
        bridgeOutputText = ""
        errorMessage = nil
        isTranslationPending = false
        handledDraft = draft
        TextTranslationSessionStore.shared.clear()
    }

    private func persistCurrentSession() {
        guard !inputText.isEmpty else {
            TextTranslationSessionStore.shared.clear()
            return
        }
        TextTranslationSessionStore.shared.save(
            input: inputText,
            primaryOutput: primaryOutputText,
            bridgeOutput: bridgeOutputText,
            source: sourceCode,
            target: targetCode,
            bridge: bridgeCode
        )
    }

    @MainActor
    private func performTranslation(
        _ submitted: TextTranslationDraft, source: AppLanguage, target: AppLanguage, bridge: AppLanguage
    ) async {
        guard draft == submitted else { return }
        let text = submitted.text
        do {
            errorMessage = nil
            copiedText = nil
            bridgeOutputText = ""

            let needsBridge = visibleResultLanguages.count > 1
            if needsBridge {
                async let primaryCall = pipeline.translateText(text, source: source, target: target)
                async let bridgeCall = pipeline.translateText(text, source: source, target: bridge)

                let primaryResult = try await primaryCall
                try Task.checkCancellation()
                guard draft == submitted else { return }
                primaryOutputText = primaryResult.translatedText
                historyStore.append(result: primaryResult, mode: .textTranslation)

                persistCurrentSession()
                let bridgeResult = try await bridgeCall
                try Task.checkCancellation()
                guard draft == submitted else { return }
                bridgeOutputText = bridgeResult.translatedText
            } else {
                let primaryResult = try await pipeline.translateText(text, source: source, target: target)
                try Task.checkCancellation()
                guard draft == submitted else { return }
                primaryOutputText = primaryResult.translatedText
                historyStore.append(result: primaryResult, mode: .textTranslation)
                bridgeOutputText = ""
            }
            persistCurrentSession()
        } catch is CancellationError {
            // Do not display an error or publish a stale result after input changes.
        } catch {
            if !Task.isCancelled, draft == submitted { errorMessage = error.localizedDescription }
        }
    }

    private func prewarmCurrentLanguages() {
        prewarmTask?.cancel()
        let source = sourceLanguage
        let target = targetLanguage
        prewarmTask = Task {
            await pipeline.prewarm(
                source: source,
                target: target,
                includeSpeech: false,
                includeTranslation: true,
                includeTTS: false
            )
        }
    }

    private var swapButton: some View {
        Button(action: swapLanguages) {
            Image(systemName: "arrow.left.arrow.right")
                .font(.subheadline.weight(.semibold))
        }
        .buttonStyle(RTIconButtonStyle(tint: RTTheme.secondaryText))
        .accessibilityLabel(ui.swapLanguages)
    }

    private var bridgeMenuPill: some View {
        Menu {
            ForEach(settings.commonLanguages) { language in
                Button(ui.languageMenuTitle(language)) {
                    bridgeCode = language.code
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(ui.languageName(bridgeLanguage))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)

                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(RTTheme.secondaryText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(RTTheme.subtleBackground)
            .clipShape(Capsule())
        }
    }
}
