import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Foundation

#if os(iOS)
import UIKit
#endif

@MainActor
public final class ScreenTranslatorPiPRenderer: NSObject, ObservableObject {
    public let sampleBufferDisplayLayer = AVSampleBufferDisplayLayer()
    @Published public private(set) var isPictureInPictureActive = false
    @Published public private(set) var isPictureInPicturePossible = AVPictureInPictureController.isPictureInPictureSupported()
    @Published public private(set) var lastPictureInPictureError: String?

    private var pictureInPictureController: AVPictureInPictureController?
    private var isPaused = false
    private var frameIndex: Int64 = 0
    private let renderSize = CGSize(width: 720, height: 480)

    public override init() {
        super.init()
        sampleBufferDisplayLayer.videoGravity = .resizeAspect
        configurePictureInPicture()
    }

    public func startPictureInPicture() {
        configurePictureInPicture()
        configureAudioSession()
        render(captions: [], status: "Waiting for screen text")
        guard let controller = pictureInPictureController else {
            lastPictureInPictureError = "PiP controller is unavailable."
            return
        }
        isPictureInPicturePossible = controller.isPictureInPicturePossible
        guard controller.isPictureInPicturePossible else {
            lastPictureInPictureError = "PiP is not possible yet. Keep this page visible and try again."
            return
        }
        guard !controller.isPictureInPictureActive else {
            isPictureInPictureActive = true
            return
        }
        lastPictureInPictureError = nil
        controller.startPictureInPicture()
    }

    public func stopPictureInPicture() {
        guard let controller = pictureInPictureController,
              controller.isPictureInPictureActive else {
            isPictureInPictureActive = false
            return
        }
        controller.stopPictureInPicture()
    }

    public func render(captions: [ScreenTranslationCaption], status: String) {
        guard let image = ScreenTranslatorFrameRenderer.renderImage(
            captions: captions,
            status: status,
            size: renderSize
        ),
        let sampleBuffer = makeSampleBuffer(from: image) else {
            return
        }

        if sampleBufferDisplayLayer.status == .failed {
            sampleBufferDisplayLayer.flush()
        }
        sampleBufferDisplayLayer.enqueue(sampleBuffer)
        pictureInPictureController?.invalidatePlaybackState()
    }

    private func configurePictureInPicture() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            isPictureInPicturePossible = false
            return
        }
        guard pictureInPictureController == nil else { return }

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: sampleBufferDisplayLayer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.requiresLinearPlayback = true
        pictureInPictureController = controller
        isPictureInPicturePossible = controller.isPictureInPicturePossible
    }

    private func configureAudioSession() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            lastPictureInPictureError = "Audio session for PiP failed: \(error.localizedDescription)"
        }
        #endif
    }

    private func makeSampleBuffer(from image: CGImage) -> CMSampleBuffer? {
        guard let pixelBuffer = Self.makePixelBuffer(from: image, size: renderSize) else { return nil }

        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        ) == noErr,
        let formatDescription else {
            return nil
        }

        let presentationTime = CMTime(value: frameIndex, timescale: 2)
        frameIndex += 1

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 2),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr,
        let sampleBuffer else {
            return nil
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true) {
            let attachment = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                attachment,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }

        return sampleBuffer
    }

    private static func makePixelBuffer(from image: CGImage, size: CGSize) -> CVPixelBuffer? {
        let width = Int(size.width)
        let height = Int(size.height)
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &pixelBuffer
        ) == kCVReturnSuccess,
        let pixelBuffer else {
            return nil
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixelBuffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return pixelBuffer
    }
}

extension ScreenTranslatorPiPRenderer: AVPictureInPictureSampleBufferPlaybackDelegate {
    public nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        Task { @MainActor in
            isPaused = !playing
            pictureInPictureController.invalidatePlaybackState()
        }
    }

    public nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    public nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        false
    }

    public nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    public nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion: @escaping () -> Void
    ) {
        completion()
    }
}

extension ScreenTranslatorPiPRenderer: AVPictureInPictureControllerDelegate {
    public nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in
            isPictureInPictureActive = true
            lastPictureInPictureError = nil
        }
    }

    public nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        Task { @MainActor in isPictureInPictureActive = false }
    }

    public nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        Task { @MainActor in
            isPictureInPictureActive = false
            lastPictureInPictureError = error.localizedDescription
        }
    }
}

public enum ScreenTranslatorFrameRenderer {
    public static func renderImage(
        captions: [ScreenTranslationCaption],
        status: String,
        size: CGSize
    ) -> CGImage? {
        #if os(iOS)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            let rect = CGRect(origin: .zero, size: size)
            UIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1.0).setFill()
            context.fill(rect)

            let inset: CGFloat = 24
            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 26, weight: .bold),
                .foregroundColor: UIColor.white
            ]
            "Screen Translator".draw(
                in: CGRect(x: inset, y: 20, width: rect.width - inset * 2, height: 34),
                withAttributes: titleAttributes
            )

            let statusAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: UIColor(red: 0.57, green: 0.74, blue: 1.0, alpha: 1.0)
            ]
            status.draw(
                in: CGRect(x: inset, y: 58, width: rect.width - inset * 2, height: 24),
                withAttributes: statusAttributes
            )

            let rowTop: CGFloat = 104
            let rowHeight: CGFloat = 82
            let rowGap: CGFloat = 12
            let visible = Array(captions.prefix(4))

            if visible.isEmpty {
                let emptyAttributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 22, weight: .semibold),
                    .foregroundColor: UIColor(white: 0.82, alpha: 1.0)
                ]
                "Start broadcast, then switch to another app.".draw(
                    in: CGRect(x: inset, y: rowTop + 76, width: rect.width - inset * 2, height: 64),
                    withAttributes: emptyAttributes
                )
            } else {
                for (index, caption) in visible.enumerated() {
                    let rowY = rowTop + CGFloat(index) * (rowHeight + rowGap)
                    let maxRowWidth = rect.width - inset * 2
                    let bubbleWidth = caption.conversationSide == .unknown ? maxRowWidth : maxRowWidth * 0.76
                    let rowX: CGFloat
                    switch caption.conversationSide {
                    case .left:
                        rowX = inset
                    case .right:
                        rowX = rect.width - inset - bubbleWidth
                    case .unknown:
                        rowX = inset
                    }
                    let rowRect = CGRect(x: rowX, y: rowY, width: bubbleWidth, height: rowHeight)
                    let path = UIBezierPath(roundedRect: rowRect, cornerRadius: 12)
                    bubbleColor(for: caption.conversationSide).setFill()
                    path.fill()

                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = caption.conversationSide == .right ? .right : .left
                    paragraph.lineBreakMode = .byTruncatingTail

                    let sourceAttributes: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 15, weight: .regular),
                        .foregroundColor: UIColor(white: 0.78, alpha: 1.0),
                        .paragraphStyle: paragraph
                    ]
                    caption.sourceText.draw(
                        in: rowRect.insetBy(dx: 14, dy: 10).offsetBy(dx: 0, dy: -2),
                        withAttributes: sourceAttributes
                    )

                    let translatedAttributes: [NSAttributedString.Key: Any] = [
                        .font: UIFont.systemFont(ofSize: 20, weight: .bold),
                        .foregroundColor: UIColor.white,
                        .paragraphStyle: paragraph
                    ]
                    caption.translatedText.draw(
                        in: CGRect(
                            x: rowRect.minX + 14,
                            y: rowRect.minY + 38,
                            width: rowRect.width - 28,
                            height: 36
                        ),
                        withAttributes: translatedAttributes
                    )
                }
            }
        }
        return image.cgImage
        #else
        return nil
        #endif
    }

    #if os(iOS)
    private static func bubbleColor(for side: ScreenConversationSide) -> UIColor {
        switch side {
        case .left:
            return UIColor(white: 1.0, alpha: 0.10)
        case .right:
            return UIColor(red: 0.0, green: 0.48, blue: 0.33, alpha: 0.62)
        case .unknown:
            return UIColor(white: 1.0, alpha: 0.10)
        }
    }
    #endif
}
