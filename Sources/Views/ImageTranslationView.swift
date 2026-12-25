import SwiftUI

#if os(iOS)
import AVFoundation
import PhotosUI
import UIKit

public struct ImageTranslationView: View {
    @ObservedObject private var modelManager: ModelManager
    @ObservedObject private var settings: AppSettings
    @StateObject private var pipeline: TranslationPipeline
    @StateObject private var voiceReplyController: VoiceReplyController
    @StateObject private var cameraController = ImageTranslationCameraController()

    private let initialImageURL: URL?
    private let initialShortcutTrace: ShortcutScreenshotTrace?

    @State private var sourceCode: String
    @State private var targetCode: String
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var selectedImage: UIImage?
    @State private var selectedImageSize: CGSize = .zero
    @State private var overlays: [ImageTranslationOverlay] = []
    @State private var cameraPreviewSize: CGSize = .zero
    @State private var recognizedCount = 0
    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var provider: AIBackendProvider?
    @State private var showsImageChrome = true
    @State private var displayMode: ImageDisplayMode = .overlay
    @State private var editingOverlay: ImageTranslationOverlay?
    @State private var prewarmTask: Task<Void, Never>?
    @State private var photoLoadTask: Task<Void, Never>?
    @State private var imageTranslationTask: Task<Void, Never>?
    @State private var languageChangeTask: Task<Void, Never>?
    @State private var didLoadInitialImage = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    private var ui: AppUIText {
        settings.uiText
    }

    public init(
        modelManager: ModelManager,
        settings: AppSettings,
        initialImageURL: URL? = nil,
        initialShortcutTrace: ShortcutScreenshotTrace? = nil
    ) {
        self.modelManager = modelManager
        self.settings = settings
        self.initialImageURL = initialImageURL
        self.initialShortcutTrace = initialShortcutTrace
        _pipeline = StateObject(wrappedValue: TranslationPipeline(modelManager: modelManager, settings: settings))
        _voiceReplyController = StateObject(wrappedValue: VoiceReplyController(modelManager: modelManager, settings: settings))
        let session = ImageTranslationSessionStore.shared
        _sourceCode = State(initialValue: session.sourceCode ?? settings.snapshot.partnerLanguageCode)
        _targetCode = State(initialValue: session.targetCode ?? settings.snapshot.primaryLanguageCode)
        _selectedImage = State(initialValue: session.selectedImage)
        _selectedImageSize = State(initialValue: session.selectedImageSize)
        _overlays = State(initialValue: session.overlays)
        _recognizedCount = State(initialValue: session.recognizedCount)
        _displayMode = State(initialValue: session.isReadingMode && initialImageURL == nil ? .reader : .overlay)
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let selectedImage {
                if displayMode == .reader {
                    ImageReaderView(
                        overlays: overlays,
                        sourceLanguage: sourceLanguage,
                        targetLanguage: targetLanguage,
                        onCopy: { text in
                            UIPasteboard.general.string = text
                        },
                        onSpeak: { text, lang in
                            pipeline.speak(text, language: lang)
                        },
                        onEdit: { overlay in
                            editingOverlay = overlay
                        }
                    )
                } else {
                    imageViewer(selectedImage, showOverlays: displayMode == .overlay)
                        .ignoresSafeArea()
                }
            } else {
                cameraViewer
            }

            if selectedImage != nil, showsImageChrome {
                VStack(spacing: 0) {
                    topChrome
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .transition(.opacity)

                if displayMode != .reader {
                    VStack(spacing: 0) {
                        Spacer()
                        imageVoiceReplyBar
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .sheet(item: $editingOverlay) { overlay in
            ImageOverlayEditSheet(overlay: overlay) { newSourceText in
                retranslateOverlay(overlay, newSourceText: newSourceText)
            }
        }
        .onChange(of: scenePhase) {
            if scenePhase == .background {
                persistSession()
                voiceReplyController.cancelRecording()
                cameraController.stop()
                AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
            } else if scenePhase == .active {
                if selectedImage == nil {
                    cameraController.start(
                        permissionRequiredMessage: ui.cameraPermissionRequired,
                        unavailableMessage: ui.cameraUnavailable
                    )
                }
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onChange(of: selectedPhotoItem) { _, item in
            photoLoadTask?.cancel()
            guard let item else { return }
            photoLoadTask = Task { await loadPhotoItem(item) }
        }
        .onAppear {
            if initialImageURL == nil {
                prewarmCurrentLanguages()
            }
            configureVoiceReplyDirection()
            loadInitialImageIfNeeded()
        }
        .onChange(of: sourceCode) { _, _ in
            handleLanguageChange()
            configureVoiceReplyDirection()
        }
        .onChange(of: targetCode) { _, _ in
            handleLanguageChange()
            configureVoiceReplyDirection()
        }
        .onDisappear {
            prewarmTask?.cancel()
            prewarmTask = nil
            languageChangeTask?.cancel()
            languageChangeTask = nil
            photoLoadTask?.cancel()
            photoLoadTask = nil
            imageTranslationTask?.cancel()
            imageTranslationTask = nil
            isProcessing = false
            if selectedImage != nil { persistSession() }
            AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
        }
    }

    private var sourceLanguage: AppLanguage {
        LanguageCatalog.language(for: sourceCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private var targetLanguage: AppLanguage {
        LanguageCatalog.language(for: targetCode, includeLowQuality: settings.snapshot.enableLowQualityLanguages)
    }

    private var topChrome: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Button(action: { dismiss() }) {
                    Image(systemName: "chevron.left")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .buttonStyle(RTPressableButtonStyle())
                .accessibilityLabel(ui.back)

                VStack(alignment: .leading, spacing: 2) {
                    Text(ui.imageTranslation)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)

                    Text(statusText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }

                Spacer()

                if selectedImage != nil {
                    Button(action: clearSelectedImage) {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(RTPressableButtonStyle())
                    .accessibilityLabel(ui.clear)
                }
            }

            languageStrip

            if selectedImage != nil && !overlays.isEmpty {
                Picker("Display Mode", selection: $displayMode) {
                    ForEach(ImageDisplayMode.allCases) { mode in
                        Text(mode.title(zh: settings.snapshot.appLanguageCode == "zh")).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 4)
            }
        }
    }

    private var imageVoiceReplyBar: some View {
        VStack(spacing: 6) {
            VoiceReplyHoldButton(
                controller: voiceReplyController,
                settings: settings,
                showsSubtitle: true
            )

            VoiceReplyInlinePanel(controller: voiceReplyController, settings: settings)
        }
        .padding(14)
        .rtGlassSurface(tint: RTTheme.accent.opacity(0.05), cornerRadius: 22)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
    }

    private var languageStrip: some View {
        HStack(spacing: 10) {
            languageChip(selection: $sourceCode)

            Button(action: swapLanguages) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(RTPressableButtonStyle())
            .accessibilityLabel(ui.swapLanguages)

            languageChip(selection: $targetCode)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.24), radius: 14, x: 0, y: 8)
    }

    private func languageChip(selection: Binding<String>) -> some View {
        Menu {
            ForEach(settings.commonLanguages) { language in
                Button(ui.languageMenuTitle(language)) {
                    selection.wrappedValue = language.code
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(ui.languageName(LanguageCatalog.language(for: selection.wrappedValue, includeLowQuality: settings.snapshot.enableLowQualityLanguages)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)

                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.62))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(0.10))
            .clipShape(Capsule())
        }
    }

    private var cameraViewer: some View {
        ZStack {
            ImageTranslationCameraPreview(session: cameraController.session) { size in
                if abs(cameraPreviewSize.width - size.width) > 0.5
                    || abs(cameraPreviewSize.height - size.height) > 0.5 {
                    cameraPreviewSize = size
                }
            }
                .ignoresSafeArea()

            LinearGradient(
                colors: [
                    .black.opacity(0.70),
                    .black.opacity(0.18),
                    .clear,
                    .black.opacity(0.28),
                    .black.opacity(0.72)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topChrome
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                Spacer()

                if let cameraMessage = cameraStatusMessage {
                    Text(cameraMessage)
                        .font(.footnote.weight(.medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(.black.opacity(0.34))
                        .clipShape(Capsule())
                        .padding(.horizontal, 28)
                        .padding(.bottom, 26)
                }

                cameraControls
                    .padding(.horizontal, 32)
                    .padding(.bottom, 34)
            }
        }
        .onAppear {
            startCameraIfPossible()
        }
        .onDisappear {
            cameraController.stop()
        }
        .onChange(of: cameraController.errorMessage) { _, message in
            if selectedImage == nil {
                errorMessage = message
            }
        }
    }

    private var cameraStatusMessage: String? {
        if let errorMessage, !errorMessage.isEmpty {
            return errorMessage
        }
        return nil
    }

    private var cameraControls: some View {
        HStack(alignment: .bottom) {
            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                VStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(.black.opacity(0.38))
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .stroke(.white.opacity(0.72), lineWidth: 1.2)
                        )

                    Text(ui.photo)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
                .frame(width: 76)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ui.choosePhoto)

            Spacer()

            Button(action: captureCameraImage) {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.24))
                        .frame(width: 82, height: 82)

                    Circle()
                        .fill(.white)
                        .frame(width: 66, height: 66)

                    if cameraController.isCapturing {
                        ProgressView()
                            .tint(.black.opacity(0.68))
                    } else {
                        Image(systemName: "character.textbox")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.black.opacity(0.76))
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(cameraController.isCapturing)
            .accessibilityLabel(ui.translateImage)

            Spacer()

            Color.clear
                .frame(width: 76, height: 1)
                .accessibilityHidden(true)
        }
    }

    private func startCameraIfPossible() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            errorMessage = ui.cameraUnavailable
            return
        }
        errorMessage = nil
        cameraController.start(
            permissionRequiredMessage: ui.cameraPermissionRequired,
            unavailableMessage: ui.cameraUnavailable
        )
    }

    private func captureCameraImage() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            errorMessage = ui.cameraUnavailable
            return
        }
        let previewSize = cameraPreviewSize
        cameraController.capturePhoto(unavailableMessage: ui.cameraUnavailable) { image in
            guard let image else { return }
            let normalized = image.normalizedForOCR()
            handlePickedImage(normalized.croppedToMatchAspectFillPreview(previewSize: previewSize))
        }
    }

    private func imageViewer(_ image: UIImage, showOverlays: Bool) -> some View {
        GeometryReader { proxy in
            let sourceSize = selectedImageSize == .zero ? image.size : selectedImageSize
            let displaySize = ImageTranslationOverlayMapper.displaySize(
                fittingWidth: proxy.size.width,
                imageSize: sourceSize
            )
            ImageTranslationZoomableCanvas(
                image: image,
                imageSize: sourceSize,
                displaySize: displaySize,
                viewportSize: proxy.size,
                overlays: showOverlays ? overlays : [],
                onSingleTap: toggleImageChrome
            )
            .ignoresSafeArea()
        }
    }

    private func toggleImageChrome() {
        withAnimation(.easeInOut(duration: 0.18)) {
            showsImageChrome.toggle()
        }
    }

    private var statusText: String {
        if let errorMessage { return errorMessage }
        if isProcessing { return ui.imageTranslating }
        if !overlays.isEmpty { return ui.imageTranslationReady(overlays.count) }
        if selectedImage != nil { return "\(ui.languageName(sourceLanguage)) -> \(ui.languageName(targetLanguage))" }
        return ui.ready
    }

    private func loadPhotoItem(_ item: PhotosPickerItem) async {
        do {
            let data = try await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, selectedPhotoItem == item else { return }
            guard let data, let image = UIImage(data: data) else {
                errorMessage = ui.imageLoadFailed
                return
            }
            handlePickedImage(image, shortcutTrace: nil)
        } catch {
            guard !Task.isCancelled, selectedPhotoItem == item else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func handlePickedImage(_ image: UIImage, shortcutTrace: ShortcutScreenshotTrace? = nil) {
        var trace = shortcutTrace
        trace?.imageNormalizationStartedAt = Date()
        let normalized = image.normalizedForOCR()
        trace?.imageNormalizedAt = Date()
        selectedImage = normalized
        showsImageChrome = true
        if let cgImage = normalized.cgImage {
            selectedImageSize = CGSize(width: cgImage.width, height: cgImage.height)
        } else {
            selectedImageSize = normalized.size
        }
        clearTranslationResults()
        translateCurrentImage(shortcutTrace: trace)
    }

    private func loadInitialImageIfNeeded() {
        guard !didLoadInitialImage, let initialImageURL else { return }
        didLoadInitialImage = true
        var trace = initialShortcutTrace
        trace?.imageLoadStartedAt = Date()
        do {
            let data = try Data(contentsOf: initialImageURL)
            guard let image = UIImage(data: data) else {
                errorMessage = ui.imageLoadFailed
                writeShortcutTrace(trace, status: "failed", errorMessage: ui.imageLoadFailed)
                return
            }
            trace?.imageLoadedAt = Date()
            try? ShortcutScreenshotStore().deleteImage(at: initialImageURL)
            handlePickedImage(image, shortcutTrace: trace)
        } catch {
            errorMessage = ui.imageLoadFailed
            writeShortcutTrace(trace, status: "failed", errorMessage: ui.imageLoadFailed)
        }
    }

    private func translateCurrentImage(shortcutTrace: ShortcutScreenshotTrace? = nil) {
        imageTranslationTask?.cancel()
        guard let image = selectedImage else { return }
        imageTranslationTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await translate(image, shortcutTrace: shortcutTrace)
        }
    }

    private func translate(_ image: UIImage, shortcutTrace: ShortcutScreenshotTrace? = nil) async {
        var trace = shortcutTrace
        trace?.translationStartedAt = Date()
        guard let cgImage = image.cgImage else {
            errorMessage = ui.imageLoadFailed
            writeShortcutTrace(trace, status: "failed", errorMessage: ui.imageLoadFailed)
            return
        }

        isProcessing = true
        errorMessage = nil
        provider = nil
        overlays = []
        recognizedCount = 0
        defer { if !Task.isCancelled { isProcessing = false } }

        do {
            let recognitionLanguages = ImageTranslationOCRLanguageBuilder.recognitionLanguages(
                source: sourceLanguage,
                target: targetLanguage
            )
            let analyzer = ImageTranslationLayoutAnalyzer()
            trace?.ocrStartedAt = Date()
            let analysis = try await analyzer.analyzeWithMetrics(
                in: cgImage,
                recognitionLanguages: recognitionLanguages
            )
            try Task.checkCancellation()
            trace?.ocrFinishedAt = Date()
            let recognizedRegions = analysis.regions
            trace?.ocrTotalSeconds = analysis.metrics.totalSeconds
            trace?.ocrBubbleDetectionSeconds = analysis.metrics.bubbleDetectionSeconds
            trace?.ocrBubbleSeconds = analysis.metrics.bubbleOCRSeconds
            trace?.ocrFallbackSeconds = analysis.metrics.fallbackOCRSeconds
            trace?.ocrGroupingSeconds = analysis.metrics.groupingSeconds
            trace?.ocrUsedChatPath = analysis.metrics.usedChatPath
            trace?.recognizedLineCount = analysis.metrics.recognizedLineCount
            trace?.regionCount = analysis.metrics.regionCount
            guard !recognizedRegions.isEmpty else {
                errorMessage = ui.imageNoReadableText
                writeShortcutTrace(trace, status: "failed", errorMessage: ui.imageNoReadableText)
                return
            }
            let textRegions = recognizedRegions.filter {
                ImageTranslationTextFilter.shouldTranslate($0.sourceText)
            }
            recognizedCount = textRegions.count
            guard !textRegions.isEmpty else {
                writeShortcutTrace(trace, status: "passed", errorMessage: nil)
                return
            }

            trace?.translationBackendStartedAt = Date()
            let results = try await pipeline.translateTexts(
                textRegions.map(\.sourceText),
                source: sourceLanguage,
                target: targetLanguage
            )
            try Task.checkCancellation()
            trace?.translationBackendFinishedAt = Date()
            if let metrics = pipeline.lastBatchMetrics {
                trace?.translationProvider = metrics.provider.rawValue
                trace?.translationModelRepo = metrics.modelRepo
                trace?.translationModelLoadSeconds = metrics.modelLoadSeconds
                trace?.translationGenerationSeconds = metrics.generationSeconds
                trace?.translationBatchCount = metrics.batchCount
            } else {
                trace?.translationProvider = results.first?.provider.rawValue
            }
            guard results.count == textRegions.count else {
                throw VTranslatorError.operationFailed("Image translation returned an incomplete batch.")
            }
            let translatedOverlays = zip(textRegions, results).map { region, result in
                ImageTranslationOverlay(
                    sourceText: region.sourceText,
                    translatedText: result.translatedText,
                    sourceLanguageCode: result.sourceLanguage.code,
                    targetLanguageCode: result.targetLanguage.code,
                    provider: result.provider,
                    boundingBox: region.boundingBox,
                    containerBoundingBox: region.containerBoundingBox,
                    lineBoundingBoxes: region.lineBoundingBoxes,
                    appearance: ImageTranslationOverlayStyler.appearance(
                        for: region.containerBoundingBox ?? region.boundingBox,
                        in: cgImage
                    ),
                    usesPhotoLayout: region.conversationSide == .unknown
                )
            }
            overlays = translatedOverlays
            provider = translatedOverlays.first?.provider
            writeShortcutTrace(trace, status: "passed", errorMessage: nil)
            persistSession()
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
            writeShortcutTrace(trace, status: "failed", errorMessage: error.localizedDescription)
        }
    }

    private func clearTranslationResults() {
        overlays = []
        recognizedCount = 0
        provider = nil
        errorMessage = nil
    }

    private func clearSelectedImage() {
        imageTranslationTask?.cancel()
        imageTranslationTask = nil
        isProcessing = false
        selectedImage = nil
        selectedImageSize = .zero
        selectedPhotoItem = nil
        showsImageChrome = true
        displayMode = .overlay
        editingOverlay = nil
        clearTranslationResults()
        ImageTranslationSessionStore.shared.clear()
    }

    private func retranslateOverlay(_ overlay: ImageTranslationOverlay, newSourceText: String) {
        Task {
            do {
                let result = try await pipeline.translateText(newSourceText, source: sourceLanguage, target: targetLanguage)
                if let idx = overlays.firstIndex(where: { $0.id == overlay.id }) {
                    overlays[idx] = ImageTranslationOverlay(
                        id: overlay.id,
                        sourceText: newSourceText,
                        translatedText: result.translatedText,
                        sourceLanguageCode: sourceLanguage.code,
                        targetLanguageCode: targetLanguage.code,
                        provider: result.provider,
                        boundingBox: overlay.boundingBox,
                        containerBoundingBox: overlay.containerBoundingBox,
                        lineBoundingBoxes: overlay.lineBoundingBoxes,
                        appearance: overlay.appearance,
                        usesPhotoLayout: overlay.usesPhotoLayout
                    )
                    persistSession()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func persistSession() {
        guard selectedImage != nil else { return }
        ImageTranslationSessionStore.shared.save(
            image: selectedImage,
            size: selectedImageSize,
            overlays: overlays,
            recognizedCount: recognizedCount,
            source: sourceCode,
            target: targetCode,
            isReadingMode: displayMode == .reader
        )
    }

    private func handleLanguageChange() {
        imageTranslationTask?.cancel()
        isProcessing = false
        languageChangeTask?.cancel()
        languageChangeTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            clearTranslationResults()
            prewarmCurrentLanguages()
            translateCurrentImage()
        }
    }

    private func swapLanguages() {
        let oldSource = sourceCode
        sourceCode = targetCode
        targetCode = oldSource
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

    private func configureVoiceReplyDirection() {
        voiceReplyController.setLanguageDirection(source: targetLanguage, target: sourceLanguage)
    }

    private func writeShortcutTrace(
        _ trace: ShortcutScreenshotTrace?,
        status: String,
        errorMessage: String?
    ) {
        guard var trace else { return }
        trace.translationFinishedAt = trace.translationFinishedAt ?? Date()
        trace.status = status
        trace.errorMessage = errorMessage
        try? ShortcutScreenshotStore().writeTraceReport(trace)
    }
}

private struct ImageTranslationOverlayCanvas: View {
    let image: UIImage
    let imageSize: CGSize
    let displaySize: CGSize
    let overlays: [ImageTranslationOverlay]

    var body: some View {
        let resolvedPhotoRects = resolvedPhotoReplacementRects(containerSize: displaySize)
        ZStack(alignment: .topLeading) {
            Image(uiImage: image)
                .resizable()
                .frame(width: displaySize.width, height: displaySize.height)
                .clipped()

            ForEach(overlays.filter(\.usesPhotoLayout)) { overlay in
                photoSourceMask(overlay, containerSize: displaySize)
            }

            ForEach(overlays) { overlay in
                overlayLabel(
                    overlay,
                    containerSize: displaySize,
                    resolvedPhotoRect: resolvedPhotoRects[overlay.id]
                )
            }
        }
        .frame(width: displaySize.width, height: displaySize.height)
    }

    private func photoSourceMask(
        _ overlay: ImageTranslationOverlay,
        containerSize: CGSize
    ) -> some View {
        let sourceRect = ImageTranslationOverlayMapper.rect(
            for: overlay.boundingBox,
            imageSize: imageSize == .zero ? image.size : imageSize,
            containerSize: containerSize
        ).insetBy(dx: -2, dy: -1)

        return RoundedRectangle(cornerRadius: min(4, max(1, sourceRect.height * 0.12)), style: .continuous)
            .fill(overlay.appearance.opaqueBackgroundColor)
            .frame(width: sourceRect.width, height: sourceRect.height)
            .position(x: sourceRect.midX, y: sourceRect.midY)
            .zIndex(0.5)
            .allowsHitTesting(false)
    }

    private func overlayLabel(
        _ overlay: ImageTranslationOverlay,
        containerSize: CGSize,
        resolvedPhotoRect: CGRect?
    ) -> some View {
        let textRect = ImageTranslationOverlayMapper.rect(
            for: overlay.boundingBox,
            imageSize: imageSize == .zero ? image.size : imageSize,
            containerSize: containerSize
        )
        let mappedLineRects = overlay.lineBoundingBoxes.map { lineBox in
            ImageTranslationOverlayMapper.rect(
                for: lineBox,
                imageSize: imageSize == .zero ? image.size : imageSize,
                containerSize: containerSize
            )
        }
        let fontSize = ImageTranslationOverlayMapper.replacementFontSize(
            for: textRect,
            mappedLineRects: mappedLineRects,
            translatedText: overlay.translatedText
        )
        let replacementRect = resolvedPhotoRect ?? (overlay.usesPhotoLayout
            ? ImageTranslationOverlayMapper.photoReplacementRect(
                for: textRect,
                translatedText: overlay.translatedText,
                sourceText: overlay.sourceText,
                fontSize: fontSize,
                containerSize: containerSize
            )
            : ImageTranslationOverlayMapper.replacementRect(
                for: overlay.boundingBox,
                translatedText: overlay.translatedText,
                imageSize: imageSize == .zero ? image.size : imageSize,
                containerSize: containerSize,
                clippingBoundingBox: overlay.containerBoundingBox
            ))
        let textInsets = ImageTranslationOverlayMapper.replacementTextInsets(
            for: replacementRect,
            fontSize: fontSize
        )
        let textContentRect = ImageTranslationOverlayMapper.replacementTextRect(
            in: replacementRect,
            fontSize: fontSize
        )
        let lineLimit = overlay.usesPhotoLayout
            ? max(1, min(2, Int(textContentRect.height / max(fontSize * 0.98, 1))))
            : max(1, min(6, Int(textContentRect.height / max(fontSize * 1.08, 1))))
        let cornerRadius = overlay.usesPhotoLayout
            ? min(8, max(3, replacementRect.height * 0.18))
            : min(12, max(4, replacementRect.height * 0.16))
        let textAlignment: Alignment = overlay.usesPhotoLayout
            ? .center
            : (lineLimit <= 1 ? .leading : .topLeading)

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(overlay.usesPhotoLayout
                    ? overlay.appearance.opaqueBackgroundColor
                    : overlay.appearance.backgroundColor)

            Text(overlay.translatedText)
                .font(.system(size: fontSize, weight: overlay.usesPhotoLayout ? .semibold : .regular, design: .default))
                .lineLimit(lineLimit)
                .minimumScaleFactor(overlay.usesPhotoLayout ? 0.72 : 0.95)
                .allowsTightening(true)
                .multilineTextAlignment(overlay.usesPhotoLayout ? .center : .leading)
                .foregroundStyle(overlay.appearance.foregroundColor)
                .frame(width: textContentRect.width, height: textContentRect.height, alignment: textAlignment)
                .clipped()
                .offset(x: textInsets.width, y: textInsets.height)
        }
            .frame(width: replacementRect.width, height: replacementRect.height, alignment: .leading)
            .clipped()
            .position(x: replacementRect.midX, y: replacementRect.midY)
            .zIndex(1)
            .allowsHitTesting(false)
            .accessibilityLabel(overlay.translatedText)
    }

    private func resolvedPhotoReplacementRects(containerSize: CGSize) -> [UUID: CGRect] {
        let photoOverlays = overlays.filter(\.usesPhotoLayout)
        guard !photoOverlays.isEmpty else { return [:] }

        let sourceRects = photoOverlays.map { overlay in
            ImageTranslationOverlayMapper.rect(
                for: overlay.boundingBox,
                imageSize: imageSize == .zero ? image.size : imageSize,
                containerSize: containerSize
            )
        }
        let desiredRects = zip(photoOverlays, sourceRects).map { overlay, sourceRect in
            let mappedLineRects = overlay.lineBoundingBoxes.map { lineBox in
                ImageTranslationOverlayMapper.rect(
                    for: lineBox,
                    imageSize: imageSize == .zero ? image.size : imageSize,
                    containerSize: containerSize
                )
            }
            let fontSize = ImageTranslationOverlayMapper.replacementFontSize(
                for: sourceRect,
                mappedLineRects: mappedLineRects,
                translatedText: overlay.translatedText
            )
            return ImageTranslationOverlayMapper.photoReplacementRect(
                for: sourceRect,
                translatedText: overlay.translatedText,
                sourceText: overlay.sourceText,
                fontSize: fontSize,
                containerSize: containerSize
            )
        }
        let resolved = ImageTranslationOverlayMapper.resolvePhotoReplacementRectCollisions(
            desiredRects: desiredRects,
            sourceRects: sourceRects,
            containerSize: containerSize
        )
        return Dictionary(uniqueKeysWithValues: zip(photoOverlays.map(\.id), resolved))
    }
}

private struct ImageTranslationZoomableCanvas: UIViewRepresentable {
    let image: UIImage
    let imageSize: CGSize
    let displaySize: CGSize
    let viewportSize: CGSize
    let overlays: [ImageTranslationOverlay]
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = CenteringScrollView()
        let coordinator = context.coordinator
        scrollView.delegate = context.coordinator
        scrollView.backgroundColor = .black
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = true
        scrollView.alwaysBounceVertical = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        scrollView.onLayout = { [weak coordinator, weak scrollView] in
            guard let scrollView else { return }
            coordinator?.centerContent(in: scrollView)
        }

        let hostedView = context.coordinator.hostingController.view!
        hostedView.backgroundColor = .clear
        hostedView.frame = CGRect(origin: .zero, size: displaySize)
        scrollView.addSubview(hostedView)

        let singleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSingleTap)
        )
        singleTap.numberOfTapsRequired = 1

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
        scrollView.addGestureRecognizer(doubleTap)

        context.coordinator.scrollView = scrollView
        updateUIView(scrollView, context: context)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.hostingController.rootView = ImageTranslationOverlayCanvas(
            image: image,
            imageSize: imageSize,
            displaySize: displaySize,
            overlays: overlays
        )

        let hostedView = context.coordinator.hostingController.view!
        hostedView.frame = CGRect(origin: .zero, size: displaySize)
        scrollView.contentSize = displaySize
        scrollView.maximumZoomScale = max(5, min(8, max(viewportSize.width, viewportSize.height) / max(1, min(displaySize.width, displaySize.height)) * 2))
        if context.coordinator.displayedImageSize != displaySize {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: false)
            scrollView.contentOffset = .zero
            context.coordinator.displayedImageSize = displaySize
        }
        context.coordinator.centerContent(in: scrollView)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let hostingController: UIHostingController<ImageTranslationOverlayCanvas>
        weak var scrollView: UIScrollView?
        var onSingleTap: () -> Void
        var displayedImageSize: CGSize = .zero

        init(onSingleTap: @escaping () -> Void) {
            self.onSingleTap = onSingleTap
            self.hostingController = UIHostingController(
                rootView: ImageTranslationOverlayCanvas(
                    image: UIImage(),
                    imageSize: .zero,
                    displaySize: .zero,
                    overlays: []
                )
            )
            super.init()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            hostingController.view
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerContent(in: scrollView)
        }

        func centerContent(in scrollView: UIScrollView) {
            let horizontalInset = max(0, (scrollView.bounds.width - scrollView.contentSize.width) / 2)
            let verticalInset = max(0, (scrollView.bounds.height - scrollView.contentSize.height) / 2)
            scrollView.contentInset = UIEdgeInsets(
                top: verticalInset,
                left: horizontalInset,
                bottom: verticalInset,
                right: horizontalInset
            )
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
                scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
                return
            }

            let point = recognizer.location(in: hostingController.view)
            let targetScale = min(scrollView.maximumZoomScale, max(2.4, scrollView.minimumZoomScale * 2.4))
            let width = scrollView.bounds.width / targetScale
            let height = scrollView.bounds.height / targetScale
            let zoomRect = CGRect(
                x: point.x - width / 2,
                y: point.y - height / 2,
                width: width,
                height: height
            )
            scrollView.zoom(to: zoomRect, animated: true)
        }
    }

    final class CenteringScrollView: UIScrollView {
        var onLayout: (() -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()
        }
    }
}

private extension ImageTranslationOverlayAppearance {
    var backgroundColor: Color {
        Color(
            .sRGB,
            red: backgroundRed,
            green: backgroundGreen,
            blue: backgroundBlue,
            opacity: backgroundAlpha
        )
    }

    var foregroundColor: Color {
        Color(
            .sRGB,
            red: foregroundRed,
            green: foregroundGreen,
            blue: foregroundBlue,
            opacity: 1
        )
    }

    var opaqueBackgroundColor: Color {
        Color(
            .sRGB,
            red: backgroundRed,
            green: backgroundGreen,
            blue: backgroundBlue,
            opacity: 1
        )
    }
}

private final class ImageTranslationCameraController: NSObject, ObservableObject {
    let session = AVCaptureSession()

    @Published var isCapturing = false
    @Published var errorMessage: String?

    private let sessionQueue = DispatchQueue(label: "com.vanch.VTranslator.image-translation.camera")
    private let photoOutput = AVCapturePhotoOutput()
    private var isConfigured = false
    private var captureCompletion: ((UIImage?) -> Void)?

    func start(
        permissionRequiredMessage: String,
        unavailableMessage: String
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                self.configureAndStart(unavailableMessage: unavailableMessage)
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    self.sessionQueue.async {
                        granted ? self.configureAndStart(unavailableMessage: unavailableMessage) : self.publishError(permissionRequiredMessage)
                    }
                }
            case .denied, .restricted:
                publishError(permissionRequiredMessage)
            @unknown default:
                publishError(unavailableMessage)
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    func capturePhoto(
        unavailableMessage: String,
        completion: @escaping (UIImage?) -> Void
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.session.isRunning else {
                DispatchQueue.main.async {
                    completion(nil)
                }
                self.publishError(unavailableMessage)
                return
            }

            let settings = AVCapturePhotoSettings()
            settings.flashMode = .off
            DispatchQueue.main.async {
                self.isCapturing = true
            }
            self.captureCompletion = completion
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func configureAndStart(unavailableMessage: String) {
        if !isConfigured {
            do {
                try configureSession(unavailableMessage: unavailableMessage)
            } catch {
                publishError(error.localizedDescription)
                return
            }
        }

        guard !session.isRunning else { return }
        session.startRunning()
        publishError(nil)
    }

    private func configureSession(unavailableMessage: String) throws {
        session.beginConfiguration()
        session.sessionPreset = .photo
        defer { session.commitConfiguration() }

        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            throw VTranslatorError.operationFailed(unavailableMessage)
        }

        let input = try AVCaptureDeviceInput(device: camera)
        guard session.canAddInput(input),
              session.canAddOutput(photoOutput) else {
            throw VTranslatorError.operationFailed(unavailableMessage)
        }

        session.addInput(input)
        session.addOutput(photoOutput)
        isConfigured = true
    }

    private func publishError(_ message: String?) {
        DispatchQueue.main.async {
            self.errorMessage = message
        }
    }
}

extension ImageTranslationCameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let completion = captureCompletion
        captureCompletion = nil

        if let error {
            publishError(error.localizedDescription)
            DispatchQueue.main.async {
                self.isCapturing = false
                completion?(nil)
            }
            return
        }

        let image = photo.fileDataRepresentation().flatMap(UIImage.init(data:))
        DispatchQueue.main.async {
            self.isCapturing = false
            completion?(image)
        }
    }
}

private struct ImageTranslationCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onPreviewSizeChange: (CGSize) -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        view.onLayout = onPreviewSizeChange
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.videoPreviewLayer.session = session
        uiView.onLayout = onPreviewSizeChange
    }

    final class PreviewView: UIView {
        var onLayout: ((CGSize) -> Void)?

        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }

        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(bounds.size)
        }
    }
}

private extension UIImage {
    func normalizedForOCR() -> UIImage {
        guard imageOrientation != .up else { return self }
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }

    func croppedToMatchAspectFillPreview(previewSize: CGSize) -> UIImage {
        guard previewSize.width > 0,
              previewSize.height > 0,
              let cgImage else {
            return self
        }

        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        let cropRect = ImageTranslationCaptureMapper.aspectFillCropRect(
            imageSize: imageSize,
            previewSize: previewSize
        )
        guard cropRect.width > 1,
              cropRect.height > 1,
              cropRect.width < imageSize.width || cropRect.height < imageSize.height,
              let cropped = cgImage.cropping(to: cropRect) else {
            return self
        }

        return UIImage(cgImage: cropped, scale: scale, orientation: .up)
    }
}

public enum ImageDisplayMode: String, CaseIterable, Identifiable {
    case overlay
    case reader
    case original

    public var id: String { rawValue }

    public func title(zh: Bool) -> String {
        switch self {
        case .overlay: return zh ? "覆盖" : "Overlay"
        case .reader: return zh ? "阅读" : "Reader"
        case .original: return zh ? "原图" : "Original"
        }
    }
}

private struct ImageReaderView: View {
    let overlays: [ImageTranslationOverlay]
    let sourceLanguage: AppLanguage
    let targetLanguage: AppLanguage
    let onCopy: (String) -> Void
    let onSpeak: (String, AppLanguage) -> Void
    let onEdit: (ImageTranslationOverlay) -> Void

    @State private var copiedAll = false

    var body: some View {
        RTAppBackground {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RTSectionSurface {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(overlays.count) Text Blocks")
                                    .font(.headline)
                                Text("\(sourceLanguage.name) → \(targetLanguage.name)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button {
                                let allText = overlays.map(\.translatedText).joined(separator: "\n\n")
                                onCopy(allText)
                                withAnimation { copiedAll = true }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                    withAnimation { copiedAll = false }
                                }
                            } label: {
                                Label(copiedAll ? "Copied All" : "Copy All", systemImage: copiedAll ? "checkmark" : "doc.on.doc")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }

                    ForEach(Array(overlays.enumerated()), id: \.element.id) { index, overlay in
                        RTSectionSurface(padding: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("#\(index + 1)")
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .foregroundStyle(RTTheme.accent)

                                    Spacer()

                                    Button {
                                        onCopy(overlay.translatedText)
                                    } label: {
                                        Image(systemName: "doc.on.clipboard")
                                    }
                                    .buttonStyle(RTIconButtonStyle(tint: RTTheme.secondaryText))
                                    .accessibilityLabel("Copy translation")

                                    Button {
                                        onSpeak(overlay.translatedText, targetLanguage)
                                    } label: {
                                        Image(systemName: "speaker.wave.2")
                                    }
                                    .buttonStyle(RTIconButtonStyle(tint: RTTheme.secondaryText))
                                    .accessibilityLabel("Speak translation")

                                    Button {
                                        onEdit(overlay)
                                    } label: {
                                        Image(systemName: "pencil")
                                    }
                                    .buttonStyle(RTIconButtonStyle(tint: RTTheme.secondaryText))
                                    .accessibilityLabel("Edit source text")
                                }

                                Text(overlay.translatedText)
                                    .font(.headline)
                                    .foregroundStyle(RTTheme.primaryText)
                                    .fixedSize(horizontal: false, vertical: true)

                                Divider()

                                HStack(alignment: .top) {
                                    Text(overlay.sourceText)
                                        .font(.subheadline)
                                        .foregroundStyle(RTTheme.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)

                                    Spacer(minLength: 8)

                                    Button {
                                        onSpeak(overlay.sourceText, sourceLanguage)
                                    } label: {
                                        Image(systemName: "speaker.wave.1")
                                            .font(.caption)
                                    }
                                    .buttonStyle(RTIconButtonStyle(tint: RTTheme.tertiaryText))
                                    .accessibilityLabel("Speak original")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, RTTheme.pagePadding)
                .padding(.top, 140)
                .padding(.bottom, 40)
            }
        }
    }
}

private struct ImageOverlayEditSheet: View {
    let overlay: ImageTranslationOverlay
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String

    init(overlay: ImageTranslationOverlay, onSave: @escaping (String) -> Void) {
        self.overlay = overlay
        self.onSave = onSave
        _text = State(initialValue: overlay.sourceText)
    }

    var body: some View {
        NavigationStack {
            RTAppBackground {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Edit recognized source text if OCR made a mistake:")
                        .font(.subheadline)
                        .foregroundStyle(RTTheme.secondaryText)

                    TextEditor(text: $text)
                        .frame(minHeight: 140)
                        .padding(10)
                        .background(RTTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(RTTheme.accent.opacity(0.3), lineWidth: 1))

                    Spacer()

                    Button {
                        onSave(text)
                        dismiss()
                    } label: {
                        Text("Retranslate")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(RTTheme.pagePadding)
            }
            .navigationTitle("Edit OCR Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
#else
public struct ImageTranslationView: View {
    public init(modelManager: ModelManager, settings: AppSettings) {}

    public var body: some View {
        RTAppBackground {
            RTEmptyState(
                systemImage: "photo.on.rectangle.angled",
                title: "Image Translation",
                message: "Image translation is available on iOS."
            )
            .padding(20)
        }
    }
}
#endif
