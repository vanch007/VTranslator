import Foundation

@MainActor
public final class ScreenTranslatorController: ObservableObject {
    @Published public private(set) var isPiPActive = false
    @Published public private(set) var isProcessing = false
    @Published public private(set) var isBroadcastRunning = false
    @Published public private(set) var recognizedCount = 0
    @Published public private(set) var lastProvider: AIBackendProvider?
    @Published public private(set) var lastError: String?
    @Published public private(set) var launcherStatus = "Ready"
    @Published public private(set) var latestFrameTimestamp: Date?
    @Published public private(set) var captions: [ScreenTranslationCaption] = []

    public let renderer: ScreenTranslatorPiPRenderer

    private let frameStore: ScreenFrameStore?
    private let ocrService: ScreenOCRService
    private let translationService: ScreenTranslationService
    private let settings: AppSettings?
    private var processingTask: Task<Void, Never>?
    private var lastProcessedFrameID: UUID?
    private var lastProcessedOCRFrameID: UUID?
    private var lastProcessedAt: Date?
    private let processingInterval: TimeInterval

    public var latestFrameAgeText: String {
        guard let latestFrameTimestamp else { return launcherStatus }
        let age = max(0, Int(Date().timeIntervalSince(latestFrameTimestamp)))
        return "\(age)s ago"
    }

    public init(
        modelManager: ModelManager,
        settings: AppSettings,
        frameStore: ScreenFrameStore? = ScreenFrameStore(),
        ocrService: ScreenOCRService = ScreenOCRService(),
        renderer: ScreenTranslatorPiPRenderer? = nil,
        processingInterval: TimeInterval = 1.5
    ) {
        self.frameStore = frameStore
        self.ocrService = ocrService
        self.settings = settings
        self.renderer = renderer ?? ScreenTranslatorPiPRenderer()
        self.processingInterval = processingInterval
        self.translationService = ScreenTranslationService(modelManager: modelManager, settings: settings)
        self.renderer.render(captions: [], status: "Ready")
    }

    deinit {
        processingTask?.cancel()
    }

    public func startPiP() {
        renderer.startPictureInPicture()
        isPiPActive = renderer.isPictureInPictureActive
        if let error = renderer.lastPictureInPictureError {
            lastError = error
            launcherStatus = error
        }
    }

    public func prepareForBroadcastLaunch() {
        lastError = nil
        launcherStatus = "Opening screen broadcast"
        startPiP()
        startProcessing()
        renderer.render(captions: captions, status: "Opening screen broadcast")
    }

    public func noteBroadcastLauncherStatus(_ message: String) {
        launcherStatus = message
        if message.lowercased().contains("error") || message.lowercased().contains("failed") {
            lastError = message
        }
        renderer.render(captions: captions, status: message)
    }

    public func stopPiP() {
        renderer.stopPictureInPicture()
        isPiPActive = false
    }

    public func startProcessing() {
        guard !isProcessing else { return }
        isProcessing = true
        lastError = nil
        renderer.render(captions: captions, status: "Watching screen")

        processingTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollLatestFrame()
                try? await Task.sleep(nanoseconds: 750_000_000)
            }
        }
    }

    public func pauseProcessing() {
        isProcessing = false
        processingTask?.cancel()
        processingTask = nil
        renderer.render(captions: captions, status: "Paused")
    }

    public func handleFrame(_ frame: ScreenCaptureFrame) async {
        guard Self.shouldProcessFrame(
            lastFrameID: lastProcessedFrameID,
            candidateFrameID: frame.id,
            lastProcessedAt: lastProcessedAt,
            now: Date(),
            interval: processingInterval
        ) else {
            return
        }
        lastProcessedFrameID = frame.id
        lastProcessedAt = Date()

        guard let image = frameStore?.loadImage(for: frame) else {
            lastError = "Screen broadcast frame could not be read."
            renderer.render(captions: captions, status: "Frame read failed")
            return
        }

        do {
            let recognitionLanguages = settings.map {
                ImageTranslationOCRLanguageBuilder.recognitionLanguages(
                    source: $0.partnerLanguage,
                    target: $0.primaryLanguage
                )
            } ?? EngineCapabilityMatrix.defaultScreenOCRRecognitionLanguages
            let recognized = try await ocrService.recognizeText(in: image, recognitionLanguages: recognitionLanguages)
            recognizedCount = recognized.count
            guard !recognized.isEmpty else {
                renderer.render(captions: captions, status: "No readable text")
                return
            }

            let newCaptions = await translationService.translate(recognized)
            guard !Task.isCancelled, lastProcessedFrameID == frame.id else { return }
            if let provider = newCaptions.first?.provider {
                lastProvider = provider
            }
            captions = ScreenTranslationCaption.latest(newCaptions, keeping: captions)
            renderer.render(captions: captions, status: "Translated \(recognized.count) text blocks")
        } catch {
            lastError = error.localizedDescription
            renderer.render(captions: captions, status: "OCR failed")
        }
    }

    nonisolated public static func shouldProcessFrame(
        lastFrameID: UUID?,
        candidateFrameID: UUID,
        lastProcessedAt: Date?,
        now: Date,
        interval: TimeInterval
    ) -> Bool {
        guard lastFrameID != candidateFrameID else { return false }
        guard let lastProcessedAt else { return true }
        return now.timeIntervalSince(lastProcessedAt) >= interval
    }

    private func pollLatestFrame() async {
        guard let frameStore else {
            lastError = "App Group is unavailable. Enable the Screen Broadcast extension signing profile."
            renderer.render(captions: captions, status: "App Group unavailable")
            return
        }

        if let status = frameStore.broadcastStatus() {
            isBroadcastRunning = status.state == .running
            if status.state == .failed {
                lastError = status.message
            }
            if status.state == .running {
                launcherStatus = "Broadcast running"
            }
        }

        if let ocrPayload = frameStore.latestOCRPayload(),
           ocrPayload.frameID != lastProcessedOCRFrameID {
            lastProcessedOCRFrameID = ocrPayload.frameID
            latestFrameTimestamp = ocrPayload.timestamp
            let recognized = ocrPayload.texts.map(RecognizedScreenText.init(payload:))
            await handleRecognizedText(recognized, frameID: ocrPayload.frameID)
            return
        }

        guard let frame = frameStore.latestFrame() else {
            renderer.render(captions: captions, status: isBroadcastRunning ? "Waiting for first frame" : "Start screen broadcast")
            return
        }

        latestFrameTimestamp = frame.timestamp
        await handleFrame(frame)
    }

    private func handleRecognizedText(_ recognized: [RecognizedScreenText], frameID: UUID) async {
        guard Self.shouldProcessFrame(
            lastFrameID: lastProcessedFrameID,
            candidateFrameID: frameID,
            lastProcessedAt: lastProcessedAt,
            now: Date(),
            interval: processingInterval
        ) else {
            return
        }
        lastProcessedFrameID = frameID
        lastProcessedAt = Date()

        recognizedCount = recognized.count
        guard !recognized.isEmpty else {
            renderer.render(captions: captions, status: "No readable text")
            return
        }

        let newCaptions = await translationService.translate(recognized)
        guard !Task.isCancelled, lastProcessedFrameID == frameID else { return }
        let displayable = newCaptions.filter { !ScreenTranslationService.isCancellationMessage($0.translatedText) }
        guard !displayable.isEmpty else {
            renderer.render(captions: captions, status: "Translation waiting")
            return
        }
        if let provider = displayable.first?.provider {
            lastProvider = provider
        }
        captions = ScreenTranslationCaption.latest(displayable, keeping: captions)
        renderer.render(captions: captions, status: "Translated \(recognized.count) text blocks")
    }
}
