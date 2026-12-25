import CoreImage
import CoreMedia
import ReplayKit
import UIKit
import Vision

final class SampleHandler: RPBroadcastSampleHandler {
    private let context = CIContext(options: [.priorityRequestLow: true])
    private let encoder = JSONEncoder()
    private let bubbleDetector = ScreenChatBubbleDetector()
    private var lastFrameWrite = Date.distantPast
    private let minimumFrameInterval: TimeInterval = 1.5

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        writeStatus(.running)
    }

    override func broadcastPaused() {
        writeStatus(.paused)
    }

    override func broadcastResumed() {
        writeStatus(.running)
    }

    override func broadcastFinished() {
        writeStatus(.stopped)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }
        let now = Date()
        guard now.timeIntervalSince(lastFrameWrite) >= minimumFrameInterval else { return }
        lastFrameWrite = now

        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            writeStatus(.failed, message: "ReplayKit did not provide a video frame.")
            return
        }

        do {
            try writeFrame(from: imageBuffer, timestamp: now)
            writeStatus(.running)
        } catch {
            writeStatus(.failed, message: error.localizedDescription)
        }
    }

    private func writeFrame(from pixelBuffer: CVPixelBuffer, timestamp: Date) throws {
        guard let containerURL = ScreenTranslatorShared.sharedContainerURL() else {
            throw ScreenBroadcastError.appGroupUnavailable
        }
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else {
            throw ScreenBroadcastError.imageConversionFailed
        }

        let image = UIImage(cgImage: cgImage)
        guard let jpegData = image.jpegData(compressionQuality: 0.55) else {
            throw ScreenBroadcastError.jpegEncodingFailed
        }

        let frameURL = containerURL.appendingPathComponent(ScreenTranslatorShared.latestFrameFilename)
        try jpegData.write(to: frameURL, options: [.atomic])

        let frameID = UUID()
        let metadata = ScreenCaptureFrameMetadata(
            id: frameID,
            timestamp: timestamp,
            width: Int(ciImage.extent.width),
            height: Int(ciImage.extent.height)
        )
        let metadataURL = containerURL.appendingPathComponent(ScreenTranslatorShared.latestFrameMetadataFilename)
        try encoder.encode(metadata).write(to: metadataURL, options: [.atomic])

        let recognized = try recognizeText(in: cgImage, boostedFullImage: makeOCRImage(from: ciImage))
        let ocrPayload = ScreenOCRPayload(
            frameID: frameID,
            timestamp: timestamp,
            texts: recognized
        )
        let ocrURL = containerURL.appendingPathComponent(ScreenTranslatorShared.latestOCRFilename)
        try encoder.encode(ocrPayload).write(to: ocrURL, options: [.atomic])
    }

    private func recognizeText(in image: CGImage, boostedFullImage: CGImage?) throws -> [ScreenRecognizedTextPayload] {
        let regions = bubbleDetector.detect(in: image)
        let configuration = ScreenOCRPostProcessingConfiguration(
            minimumTextLength: 2,
            minimumConfidence: 0.16,
            maximumTextBlocks: 10
        )
        var raw: [ScreenRecognizedTextPayload] = []

        for region in regions {
            guard let cropped = makeBubbleOCRImage(from: image, pixelRect: region.pixelRect) else {
                continue
            }
            raw.append(
                contentsOf: try recognizeRawText(
                    in: cropped,
                    cropRect: region.normalizedLowerLeftRect,
                    conversationSide: region.conversationSide
                )
            )
        }

        let cropResults = ScreenOCRPostProcessor.process(raw, configuration: configuration)
        if !cropResults.isEmpty {
            return cropResults
        }

        raw.append(
            contentsOf: try recognizeRawText(
                in: boostedFullImage ?? image,
                cropRect: nil,
                conversationSide: nil
            )
        )
        return ScreenOCRPostProcessor.process(
            raw,
            configuration: configuration
        )
    }

    private func recognizeRawText(
        in image: CGImage,
        cropRect: CodableRect?,
        conversationSide: ScreenConversationSide?
    ) throws -> [ScreenRecognizedTextPayload] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["vi-VN", "en-US", "zh-Hans", "zh-Hant"]
        request.customWords = ScreenVietnameseTextHints.ocrCustomWords
        request.minimumTextHeight = cropRect == nil ? 0.012 : 0.018

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        return (request.results ?? []).compactMap { observation -> ScreenRecognizedTextPayload? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let localBoundingBox = CodableRect(
                x: observation.boundingBox.origin.x,
                y: observation.boundingBox.origin.y,
                width: observation.boundingBox.size.width,
                height: observation.boundingBox.size.height
            )
            let boundingBox = cropRect.map { ScreenOCRCropMapper.map(localBoundingBox: localBoundingBox, in: $0) } ?? localBoundingBox

            return ScreenRecognizedTextPayload(
                text: candidate.string,
                boundingBox: boundingBox,
                confidence: candidate.confidence,
                conversationSide: conversationSide ?? ScreenConversationSide.fromBoundingBox(boundingBox)
            )
        }
    }

    private func makeOCRImage(from image: CIImage) -> CGImage? {
        let boosted = image
            .applyingFilter(
                "CIColorControls",
                parameters: [
                    kCIInputSaturationKey: 0,
                    kCIInputContrastKey: 1.35,
                    kCIInputBrightnessKey: 0.03
                ]
            )
            .applyingFilter(
                "CISharpenLuminance",
                parameters: [
                    kCIInputSharpnessKey: 0.45
                ]
            )
        return context.createCGImage(boosted, from: boosted.extent)
    }

    private func makeBubbleOCRImage(from image: CGImage, pixelRect: CGRect) -> CGImage? {
        let imageBounds = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
        let cropRect = pixelRect.integral.intersection(imageBounds)
        guard cropRect.width > 1,
              cropRect.height > 1,
              let cropped = image.cropping(to: cropRect) else {
            return nil
        }

        let scale: CGFloat = 2.4
        let boosted = CIImage(cgImage: cropped)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .applyingFilter(
                "CIColorControls",
                parameters: [
                    kCIInputSaturationKey: 0,
                    kCIInputContrastKey: 1.42,
                    kCIInputBrightnessKey: 0.04
                ]
            )
            .applyingFilter(
                "CISharpenLuminance",
                parameters: [
                    kCIInputSharpnessKey: 0.6
                ]
            )

        return context.createCGImage(boosted, from: boosted.extent)
    }

    private func writeStatus(_ state: ScreenBroadcastStatusSnapshot.State, message: String? = nil) {
        guard let containerURL = ScreenTranslatorShared.sharedContainerURL() else { return }
        try? FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        let status = ScreenBroadcastStatusSnapshot(state: state, message: message)
        let url = containerURL.appendingPathComponent(ScreenTranslatorShared.broadcastStatusFilename)
        try? encoder.encode(status).write(to: url, options: [.atomic])
    }
}

private enum ScreenBroadcastError: LocalizedError {
    case appGroupUnavailable
    case imageConversionFailed
    case jpegEncodingFailed

    var errorDescription: String? {
        switch self {
        case .appGroupUnavailable:
            return "Screen Translator App Group is unavailable."
        case .imageConversionFailed:
            return "ReplayKit frame conversion failed."
        case .jpegEncodingFailed:
            return "ReplayKit frame JPEG encoding failed."
        }
    }
}
