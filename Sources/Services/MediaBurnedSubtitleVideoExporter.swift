import AVFoundation
import CoreGraphics
import QuartzCore
import UIKit

struct MediaBurnedSubtitleRenderConfiguration: Equatable {
    let transform: CGAffineTransform
    let renderSize: CGSize
    let frameRate: Int32
    let exportPresetName: String
}

struct MediaBurnedSubtitleLayout: Equatable {
    let containerFrame: CGRect
    let textFrame: CGRect
    let primaryFontSize: CGFloat
    let secondaryFontSize: CGFloat
    let cornerRadius: CGFloat
}

public enum MediaBurnedSubtitleVideoExporter {
    static let maximumRenderDimension: CGFloat = 1_920
    static let maximumFrameRate: Int32 = 30

    public static func export(
        sourceURL: URL,
        destinationURL: URL,
        cues: [MediaSubtitleCue],
        progress: @escaping @MainActor (Double) -> Void
    ) async throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }

        let asset = AVURLAsset(url: sourceURL)
        guard let sourceVideoTrack = (try await asset.loadTracks(withMediaType: .video)).first else {
            throw VTranslatorError.operationFailed("The original media does not contain a video track.")
        }
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration.seconds > 0 else {
            throw VTranslatorError.operationFailed("The original video duration is unavailable.")
        }

        let composition = AVMutableComposition()
        guard let compositionVideoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw VTranslatorError.operationFailed("Unable to create a video export track.")
        }
        try compositionVideoTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration),
            of: sourceVideoTrack,
            at: .zero
        )

        if let sourceAudioTrack = (try await asset.loadTracks(withMediaType: .audio)).first,
           let compositionAudioTrack = composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            try compositionAudioTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: duration),
                of: sourceAudioTrack,
                at: .zero
            )
        }

        let render = renderConfiguration(
            naturalSize: try await sourceVideoTrack.load(.naturalSize),
            preferredTransform: try await sourceVideoTrack.load(.preferredTransform),
            nominalFrameRate: try await sourceVideoTrack.load(.nominalFrameRate)
        )
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionVideoTrack)
        layerInstruction.setTransform(render.transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = render.renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: render.frameRate)
        videoComposition.instructions = [instruction]
        videoComposition.animationTool = makeAnimationTool(renderSize: render.renderSize, cues: cues)

        guard let export = AVAssetExportSession(
            asset: composition,
            presetName: render.exportPresetName
        ) else {
            throw VTranslatorError.operationFailed("Unable to create the subtitle video exporter.")
        }
        export.videoComposition = videoComposition
        export.outputURL = destinationURL
        export.outputFileType = .mov
        await progress(0)
        let progressTask = Task { @MainActor in
            while !Task.isCancelled {
                progress(Double(export.progress))
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        defer {
            progressTask.cancel()
        }
        await withCheckedContinuation { continuation in
            export.exportAsynchronously {
                continuation.resume()
            }
        }
        guard export.status == .completed else {
            throw export.error ?? VTranslatorError.operationFailed("Hard subtitle video export failed.")
        }
        await progress(1)
    }

    static func renderConfiguration(
        naturalSize: CGSize,
        preferredTransform: CGAffineTransform,
        nominalFrameRate: Float
    ) -> MediaBurnedSubtitleRenderConfiguration {
        let transformed = naturalSize.applying(preferredTransform)
        let orientedSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        var transform = preferredTransform
        let bounds = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        if bounds.origin.x < 0 {
            transform.tx -= bounds.origin.x
        }
        if bounds.origin.y < 0 {
            transform.ty -= bounds.origin.y
        }

        let longestEdge = max(orientedSize.width, orientedSize.height)
        let scale = longestEdge > maximumRenderDimension
            ? maximumRenderDimension / longestEdge
            : 1
        let renderSize = CGSize(
            width: evenDimension(orientedSize.width * scale),
            height: evenDimension(orientedSize.height * scale)
        )
        if renderSize != orientedSize {
            transform = transform.concatenating(
                CGAffineTransform(
                    scaleX: renderSize.width / orientedSize.width,
                    y: renderSize.height / orientedSize.height
                )
            )
        }

        let sourceFrameRate = nominalFrameRate.isFinite && nominalFrameRate > 0
            ? Int32(nominalFrameRate.rounded())
            : maximumFrameRate
        let frameRate = max(1, min(maximumFrameRate, sourceFrameRate))
        let presetName = max(renderSize.width, renderSize.height) > 1_280
            ? AVAssetExportPreset1920x1080
            : AVAssetExportPreset1280x720
        return MediaBurnedSubtitleRenderConfiguration(
            transform: transform,
            renderSize: renderSize,
            frameRate: frameRate,
            exportPresetName: presetName
        )
    }

    private static func evenDimension(_ value: CGFloat) -> CGFloat {
        max(2, floor(value / 2) * 2)
    }

    private static func makeAnimationTool(
        renderSize: CGSize,
        cues: [MediaSubtitleCue]
    ) -> AVVideoCompositionCoreAnimationTool {
        let parentLayer = CALayer()
        parentLayer.frame = CGRect(origin: .zero, size: renderSize)
        let videoLayer = CALayer()
        videoLayer.frame = parentLayer.bounds
        parentLayer.addSublayer(videoLayer)

        let subtitleLayer = CALayer()
        subtitleLayer.frame = parentLayer.bounds
        parentLayer.addSublayer(subtitleLayer)

        for cue in cues {
            let layout = subtitleLayout(renderSize: renderSize, text: cue.text)
            let attributedText = attributedSubtitle(
                cue.text,
                primaryFontSize: layout.primaryFontSize,
                secondaryFontSize: layout.secondaryFontSize
            )

            let cueLayer = CALayer()
            cueLayer.frame = layout.containerFrame
            cueLayer.backgroundColor = UIColor.black.withAlphaComponent(0.64).cgColor
            cueLayer.cornerRadius = layout.cornerRadius
            cueLayer.shadowColor = UIColor.black.cgColor
            cueLayer.shadowOpacity = 0.28
            cueLayer.shadowRadius = max(4, layout.cornerRadius * 0.45)
            cueLayer.shadowOffset = CGSize(width: 0, height: -2)
            cueLayer.opacity = 0

            let textLayer = CATextLayer()
            textLayer.frame = layout.textFrame
            textLayer.string = attributedText
            textLayer.alignmentMode = .center
            textLayer.contentsScale = 2
            textLayer.isWrapped = true
            textLayer.truncationMode = .end
            cueLayer.addSublayer(textLayer)

            let visibility = CAKeyframeAnimation(keyPath: "opacity")
            visibility.values = [0, 1, 1, 0]
            visibility.keyTimes = [0, 0.04, 0.94, 1]
            visibility.duration = max(0.15, cue.endTime - cue.startTime)
            visibility.beginTime = AVCoreAnimationBeginTimeAtZero + cue.startTime
            visibility.fillMode = .both
            visibility.isRemovedOnCompletion = false
            cueLayer.add(visibility, forKey: "subtitle-\(cue.id.uuidString)")
            subtitleLayer.addSublayer(cueLayer)
        }
        return AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer,
            in: parentLayer
        )
    }

    static func subtitleLayout(
        renderSize: CGSize,
        text: String
    ) -> MediaBurnedSubtitleLayout {
        let shortestEdge = min(renderSize.width, renderSize.height)
        let primaryFontSize = max(24, min(48, shortestEdge * 0.044))
        let secondaryFontSize = max(21, primaryFontSize * 0.84)
        let horizontalInset = max(28, renderSize.width * 0.055)
        let horizontalPadding = max(18, shortestEdge * 0.022)
        let verticalPadding = max(12, shortestEdge * 0.014)
        let containerWidth = renderSize.width - (horizontalInset * 2)
        let textWidth = containerWidth - (horizontalPadding * 2)
        let attributedText = attributedSubtitle(
            text,
            primaryFontSize: primaryFontSize,
            secondaryFontSize: secondaryFontSize
        )
        let measuredHeight = ceil(
            attributedText.boundingRect(
                with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).height
        )
        let maximumHeight = renderSize.height * 0.20
        let containerHeight = min(maximumHeight, measuredHeight + (verticalPadding * 2))
        let bottomInset = max(32, renderSize.height * 0.07)
        let containerFrame = CGRect(
            x: horizontalInset,
            y: bottomInset,
            width: containerWidth,
            height: containerHeight
        )
        return MediaBurnedSubtitleLayout(
            containerFrame: containerFrame,
            textFrame: CGRect(
                x: horizontalPadding,
                y: verticalPadding,
                width: textWidth,
                height: max(1, containerHeight - (verticalPadding * 2))
            ),
            primaryFontSize: primaryFontSize,
            secondaryFontSize: secondaryFontSize,
            cornerRadius: max(10, shortestEdge * 0.012)
        )
    }

    private static func attributedSubtitle(
        _ text: String,
        primaryFontSize: CGFloat,
        secondaryFontSize: CGFloat
    ) -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        paragraphStyle.lineBreakMode = .byWordWrapping
        paragraphStyle.lineSpacing = max(2, primaryFontSize * 0.10)

        let sharedAttributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: UIColor.white,
            .strokeColor: UIColor.black.withAlphaComponent(0.34),
            .strokeWidth: -1.2,
            .paragraphStyle: paragraphStyle
        ]
        let lines = text.split(
            separator: "\n",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )
        let result = NSMutableAttributedString()
        if let primaryLine = lines.first {
            var attributes = sharedAttributes
            attributes[.font] = UIFont.systemFont(ofSize: primaryFontSize, weight: .semibold)
            result.append(NSAttributedString(string: String(primaryLine), attributes: attributes))
        }
        if lines.count > 1, !lines[1].isEmpty {
            var attributes = sharedAttributes
            attributes[.font] = UIFont.systemFont(ofSize: secondaryFontSize, weight: .medium)
            result.append(NSAttributedString(string: "\n" + String(lines[1]), attributes: attributes))
        }
        return result
    }
}
