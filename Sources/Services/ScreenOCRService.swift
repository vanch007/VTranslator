import CoreGraphics
import CoreImage
import Foundation
import Vision

public struct ScreenOCRConfiguration: Equatable {
    public var minimumTextLength: Int
    public var minimumConfidence: Float
    public var maximumTextBlocks: Int
    public var recognitionLanguages: [String]
    public var filtersScreenTranslatorChrome: Bool

    public init(
        minimumTextLength: Int = 2,
        minimumConfidence: Float = 0.18,
        maximumTextBlocks: Int = 8,
        recognitionLanguages: [String] = EngineCapabilityMatrix.defaultScreenOCRRecognitionLanguages,
        filtersScreenTranslatorChrome: Bool = true
    ) {
        self.minimumTextLength = minimumTextLength
        self.minimumConfidence = minimumConfidence
        self.maximumTextBlocks = maximumTextBlocks
        self.recognitionLanguages = recognitionLanguages
        self.filtersScreenTranslatorChrome = filtersScreenTranslatorChrome
    }
}

public final class ImageTranslationLayoutAnalyzer {
    private static let bubbleOCRContext = CIContext()
    private static let maximumConcurrentBubbleOCR = 3

    private let minimumTextLength: Int
    private let minimumConfidence: Float
    private let bubbleConfiguration: ImageTranslationChatBubbleDetector.Configuration

    public init(
        minimumTextLength: Int = 2,
        minimumConfidence: Float = 0.18,
        bubbleConfiguration: ImageTranslationChatBubbleDetector.Configuration = ImageTranslationChatBubbleDetector.Configuration()
    ) {
        self.minimumTextLength = minimumTextLength
        self.minimumConfidence = minimumConfidence
        self.bubbleConfiguration = bubbleConfiguration
    }

    public func analyze(
        in image: CGImage,
        recognitionLanguages: [String]
    ) async throws -> [ImageTranslationTextRegion] {
        try await analyzeWithMetrics(in: image, recognitionLanguages: recognitionLanguages).regions
    }

    public func analyzeWithMetrics(
        in image: CGImage,
        recognitionLanguages: [String]
    ) async throws -> ImageTranslationLayoutAnalysisResult {
        try await Task.detached(priority: .userInitiated) { [minimumTextLength, minimumConfidence, bubbleConfiguration] in
            let totalStart = Self.timestamp()
            let detectionStart = Self.timestamp()
            let bubbles = ImageTranslationChatBubbleDetector.detect(in: image, configuration: bubbleConfiguration)
            let bubbleDetectionSeconds = Self.elapsed(since: detectionStart)
            let usedChatPath = Self.looksLikeChatScreenshot(bubbles, image: image)

            if usedChatPath {
                async let bubbleOCRResult = Self.recognizeBubbleLinesWithTiming(
                    in: image,
                    bubbles: bubbles,
                    recognitionLanguages: recognitionLanguages,
                    minimumTextLength: minimumTextLength,
                    minimumConfidence: minimumConfidence
                )
                async let fallbackOCRResult = Self.recognizeRawLinesWithTiming(
                    in: image,
                    recognitionLanguages: recognitionLanguages,
                    minimumTextLength: minimumTextLength,
                    minimumConfidence: minimumConfidence
                )
                let (bubbleResult, fallbackResult) = try await (bubbleOCRResult, fallbackOCRResult)
                let bubbleLines = bubbleResult.lines
                let bubbleOCRSeconds = bubbleResult.seconds
                let fallbackLines = fallbackResult.lines
                let fallbackOCRSeconds = fallbackResult.seconds

                let groupingStart = Self.timestamp()
                let bubbleRegions = ImageTranslationRegionGrouper.regions(from: bubbleLines)
                let fallbackRegions = ImageTranslationRegionGrouper.regions(from: fallbackLines)
                let regions = Self.mergeChatRegions(primary: bubbleRegions, supplemental: fallbackRegions)
                let groupingSeconds = Self.elapsed(since: groupingStart)
                if !regions.isEmpty {
                    return ImageTranslationLayoutAnalysisResult(
                        regions: regions,
                        metrics: ImageTranslationLayoutMetrics(
                            totalSeconds: Self.elapsed(since: totalStart),
                            bubbleDetectionSeconds: bubbleDetectionSeconds,
                            bubbleOCRSeconds: bubbleOCRSeconds,
                            fallbackOCRSeconds: fallbackOCRSeconds,
                            groupingSeconds: groupingSeconds,
                            usedChatPath: true,
                            bubbleCount: bubbles.count,
                            recognizedLineCount: bubbleLines.count + fallbackLines.count,
                            regionCount: regions.count
                        )
                    )
                }
            }

            let fallbackOCRStart = Self.timestamp()
            let fallbackLines = try Self.recognizePhotoLines(
                in: image,
                recognitionLanguages: recognitionLanguages,
                minimumTextLength: minimumTextLength,
                minimumConfidence: minimumConfidence
            )
            let fallbackOCRSeconds = Self.elapsed(since: fallbackOCRStart)

            let groupingStart = Self.timestamp()
            let regions = ImageTranslationGenericRegionGrouper.regions(from: fallbackLines)
            let groupingSeconds = Self.elapsed(since: groupingStart)
            return ImageTranslationLayoutAnalysisResult(
                regions: regions,
                metrics: ImageTranslationLayoutMetrics(
                    totalSeconds: Self.elapsed(since: totalStart),
                    bubbleDetectionSeconds: bubbleDetectionSeconds,
                    bubbleOCRSeconds: 0,
                    fallbackOCRSeconds: fallbackOCRSeconds,
                    groupingSeconds: groupingSeconds,
                    usedChatPath: false,
                    bubbleCount: bubbles.count,
                    recognizedLineCount: fallbackLines.count,
                    regionCount: regions.count
                )
            )
        }.value
    }

    private static func timestamp() -> TimeInterval {
        CFAbsoluteTimeGetCurrent()
    }

    private static func elapsed(since start: TimeInterval) -> TimeInterval {
        CFAbsoluteTimeGetCurrent() - start
    }

    static func looksLikeChatScreenshot(
        _ bubbles: [ImageTranslationBubbleRegion],
        image: CGImage
    ) -> Bool {
        guard bubbles.count >= 2 else { return false }
        let confident = bubbles.filter { $0.confidence >= 0.20 }
        guard confident.count >= 2 else { return false }

        let imageAspect = CGFloat(image.height) / max(1, CGFloat(image.width))
        guard imageAspect >= 1.25 else { return false }

        let hasKnownSide = confident.contains { $0.conversationSide != .unknown }
        let hasRepeatedSide = [.left, .right].contains { side in
            confident.filter { $0.conversationSide == side }.count >= 2
        }
        let leftCount = confident.filter { $0.conversationSide == .left }.count
        let rightCount = confident.filter { $0.conversationSide == .right }.count
        let verticalSpread = (confident.map(\.boundingBox.maxY).max() ?? 0) - (confident.map(\.boundingBox.minY).min() ?? 0)
        let centerAlignedCount = confident.filter { region in
            guard region.conversationSide == .unknown else { return false }
            let midX = region.boundingBox.midX
            return midX > 0.34 && midX < 0.66
        }.count
        let sideAnchoredCount = confident.filter { $0.conversationSide != .unknown }.count
        let hasFullWidthUIBlock = confident.contains { $0.boundingBox.width >= 0.82 }
        let opposingSameRowCount = opposingSameRowPairCount(in: confident)

        return verticalSpread >= 0.18
            && sideAnchoredCount >= 2
            && centerAlignedCount < confident.count
            && leftCount >= 1
            && rightCount >= 1
            && !hasFullWidthUIBlock
            && opposingSameRowCount < 2
            && (hasRepeatedSide || hasKnownSide && confident.count >= 3)
    }

    private static func opposingSameRowPairCount(
        in regions: [ImageTranslationBubbleRegion]
    ) -> Int {
        let left = regions.filter { $0.conversationSide == .left }
        let right = regions.filter { $0.conversationSide == .right }
        var pairedLeftIDs = Set<UUID>()
        var pairedRightIDs = Set<UUID>()

        for leftRegion in left {
            for rightRegion in right {
                let lhs = leftRegion.boundingBox
                let rhs = rightRegion.boundingBox
                let verticalOverlap = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
                let minimumHeight = max(0.001, min(lhs.height, rhs.height))
                let centerDistance = abs(lhs.midY - rhs.midY)
                let sameRow = verticalOverlap / minimumHeight >= 0.35
                    || centerDistance <= max(lhs.height, rhs.height) * 0.55
                guard sameRow else { continue }
                pairedLeftIDs.insert(leftRegion.id)
                pairedRightIDs.insert(rightRegion.id)
            }
        }

        return min(pairedLeftIDs.count, pairedRightIDs.count)
    }

    static func mergeChatRegions(
        primary: [ImageTranslationTextRegion],
        supplemental: [ImageTranslationTextRegion]
    ) -> [ImageTranslationTextRegion] {
        var output = primary
        var seenText = Set(primary.map { ScreenOCRTextFilter.normalize($0.sourceText) })

        for region in supplemental where !isDuplicateSupplement(region, of: output, seenText: seenText) {
            output.append(region)
            seenText.insert(ScreenOCRTextFilter.normalize(region.sourceText))
        }

        return output.sorted(by: readingOrder)
    }

    private static func isDuplicateSupplement(
        _ candidate: ImageTranslationTextRegion,
        of existingRegions: [ImageTranslationTextRegion],
        seenText: Set<String>
    ) -> Bool {
        let normalized = ScreenOCRTextFilter.normalize(candidate.sourceText)
        if normalized.isEmpty || seenText.contains(normalized) {
            return true
        }

        return existingRegions.contains { existing in
            regionsOverlap(candidate.boundingBox, existing.boundingBox)
                || candidate.lineBoundingBoxes.contains { candidateLine in
                    existing.lineBoundingBoxes.contains { existingLine in
                        regionsOverlap(candidateLine, existingLine)
                    }
                }
        }
    }

    private static func regionsOverlap(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let lhs = lhs.standardized
        let rhs = rhs.standardized
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else {
            let lhsCenter = CGPoint(x: lhs.midX, y: lhs.midY)
            let rhsCenter = CGPoint(x: rhs.midX, y: rhs.midY)
            return rhs.insetBy(dx: -0.012, dy: -0.012).contains(lhsCenter)
                || lhs.insetBy(dx: -0.012, dy: -0.012).contains(rhsCenter)
        }

        let overlapArea = intersection.width * intersection.height
        let minArea = max(0.0001, min(lhs.width * lhs.height, rhs.width * rhs.height))
        return overlapArea / minArea > 0.34
    }

    private static func readingOrder(_ lhs: ImageTranslationTextRegion, _ rhs: ImageTranslationTextRegion) -> Bool {
        let yDifference = abs(lhs.boundingBox.maxY - rhs.boundingBox.maxY)
        if yDifference > 0.010 {
            return lhs.boundingBox.maxY > rhs.boundingBox.maxY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }

    private static func readingOrder(_ lhs: ImageTranslationRecognizedLine, _ rhs: ImageTranslationRecognizedLine) -> Bool {
        let yDifference = abs(lhs.boundingBox.maxY - rhs.boundingBox.maxY)
        if yDifference > 0.010 {
            return lhs.boundingBox.maxY > rhs.boundingBox.maxY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }

    private static func recognizeRawLines(
        in image: CGImage,
        recognitionLanguages: [String],
        cropRect: CGRect?,
        conversationSide: ScreenConversationSide?,
        containerID: UUID?,
        containerBoundingBox: CGRect?,
        minimumTextLength: Int,
        minimumConfidence: Float,
        filtersLikelyPhoneChrome: Bool,
        minimumTextHeightOverride: Float? = nil
    ) throws -> [ImageTranslationRecognizedLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = recognitionLanguages
        request.customWords = ScreenVietnameseTextHints.ocrCustomWords
        if let minimumTextHeightOverride {
            request.minimumTextHeight = minimumTextHeightOverride
        } else if cropRect != nil {
            request.minimumTextHeight = 0.018
        } else if filtersLikelyPhoneChrome {
            request.minimumTextHeight = 0.010
        } else {
            request.minimumTextHeight = 0.006
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        var seen = Set<String>()
        return (request.results ?? []).compactMap { observation -> ImageTranslationRecognizedLine? in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = ScreenOCRTextFilter.normalize(trimmed)
            guard normalized.count >= minimumTextLength,
                  candidate.confidence >= minimumConfidence,
                  seen.insert(normalized).inserted else {
                return nil
            }

            let localBox = observation.boundingBox.standardized
            let fullBox = cropRect.map { map(localBoundingBox: localBox, in: $0) } ?? localBox
            guard !filtersLikelyPhoneChrome || !isLikelyPhoneChrome(text: trimmed, boundingBox: fullBox) else {
                return nil
            }

            let side = conversationSide ?? ScreenConversationSide.fromBoundingBox(
                CodableRect(
                    x: fullBox.minX,
                    y: fullBox.minY,
                    width: fullBox.width,
                    height: fullBox.height
                )
            )

            return ImageTranslationRecognizedLine(
                text: trimmed,
                boundingBox: fullBox,
                confidence: candidate.confidence,
                conversationSide: side,
                containerID: containerID,
                containerBoundingBox: containerBoundingBox
            )
        }
    }

    private static func recognizeBubbleLines(
        in image: CGImage,
        bubbles: [ImageTranslationBubbleRegion],
        recognitionLanguages: [String],
        minimumTextLength: Int,
        minimumConfidence: Float
    ) async throws -> [ImageTranslationRecognizedLine] {
        let candidates = bubbles
            .enumerated()
            .filter { $0.element.confidence >= 0.20 }
        guard !candidates.isEmpty else { return [] }

        var indexedLines: [(index: Int, lines: [ImageTranslationRecognizedLine])] = []
        indexedLines.reserveCapacity(candidates.count)

        return try await withThrowingTaskGroup(of: (Int, [ImageTranslationRecognizedLine]).self) { group in
            func addTask(for candidate: EnumeratedSequence<[ImageTranslationBubbleRegion]>.Element) {
                group.addTask(priority: .userInitiated) {
                    let (index, bubble) = candidate
                    guard let ocrImage = makeBubbleOCRImage(from: image, pixelRect: bubble.pixelRect) else {
                        return (index, [])
                    }
                    let lines = try recognizeRawLines(
                        in: ocrImage,
                        recognitionLanguages: recognitionLanguages,
                        cropRect: bubble.boundingBox,
                        conversationSide: bubble.conversationSide,
                        containerID: bubble.id,
                        containerBoundingBox: bubble.boundingBox,
                        minimumTextLength: minimumTextLength,
                        minimumConfidence: minimumConfidence,
                        filtersLikelyPhoneChrome: false
                    )
                    return (index, lines)
                }
            }

            let initialCount = min(maximumConcurrentBubbleOCR, candidates.count)
            for candidate in candidates.prefix(initialCount) {
                addTask(for: candidate)
            }

            var scheduledCount = initialCount
            while let result = try await group.next() {
                indexedLines.append((index: result.0, lines: result.1))
                if scheduledCount < candidates.count {
                    addTask(for: candidates[scheduledCount])
                    scheduledCount += 1
                }
            }

            return indexedLines
                .sorted { $0.index < $1.index }
                .flatMap(\.lines)
        }
    }

    private static func recognizeBubbleLinesWithTiming(
        in image: CGImage,
        bubbles: [ImageTranslationBubbleRegion],
        recognitionLanguages: [String],
        minimumTextLength: Int,
        minimumConfidence: Float
    ) async throws -> (lines: [ImageTranslationRecognizedLine], seconds: TimeInterval) {
        let start = timestamp()
        let lines = try await recognizeBubbleLines(
            in: image,
            bubbles: bubbles,
            recognitionLanguages: recognitionLanguages,
            minimumTextLength: minimumTextLength,
            minimumConfidence: minimumConfidence
        )
        return (lines, elapsed(since: start))
    }

    private static func recognizeRawLinesWithTiming(
        in image: CGImage,
        recognitionLanguages: [String],
        minimumTextLength: Int,
        minimumConfidence: Float
    ) async throws -> (lines: [ImageTranslationRecognizedLine], seconds: TimeInterval) {
        let start = timestamp()
        let lines = try recognizeRawLines(
            in: image,
            recognitionLanguages: recognitionLanguages,
            cropRect: nil,
            conversationSide: nil,
            containerID: nil,
            containerBoundingBox: nil,
            minimumTextLength: minimumTextLength,
            minimumConfidence: minimumConfidence,
            filtersLikelyPhoneChrome: true
        )
        return (lines, elapsed(since: start))
    }

    private static func makeBubbleOCRImage(from image: CGImage, pixelRect: CGRect) -> CGImage? {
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
        return bubbleOCRContext.createCGImage(boosted, from: boosted.extent)
    }

    private static func map(localBoundingBox: CGRect, in cropRect: CGRect) -> CGRect {
        let x = cropRect.minX + localBoundingBox.minX * cropRect.width
        let y = cropRect.minY + localBoundingBox.minY * cropRect.height
        let width = localBoundingBox.width * cropRect.width
        let height = localBoundingBox.height * cropRect.height
        return CGRect(
            x: min(1, max(0, x)),
            y: min(1, max(0, y)),
            width: min(width, 1 - min(1, max(0, x))),
            height: min(height, 1 - min(1, max(0, y)))
        )
        .standardized
    }

    private static func recognizePhotoLines(
        in image: CGImage,
        recognitionLanguages: [String],
        minimumTextLength: Int,
        minimumConfidence: Float
    ) throws -> [ImageTranslationRecognizedLine] {
        let fullImageLines = try recognizeRawLines(
            in: image,
            recognitionLanguages: recognitionLanguages,
            cropRect: nil,
            conversationSide: nil,
            containerID: nil,
            containerBoundingBox: nil,
            minimumTextLength: minimumTextLength,
            minimumConfidence: minimumConfidence,
            filtersLikelyPhoneChrome: false
        )
        var output = filterImageTranslationChrome(from: fullImageLines)

        let denseRect = densePhotoTextRect(from: output)
        if let denseRect,
           denseRect.width > 0.08,
           denseRect.height > 0.08,
           let enhancedImage = makePhotoOCRImage(from: image, cropRect: denseRect) {
            let enhancedLines = try recognizeRawLines(
                in: enhancedImage,
                recognitionLanguages: recognitionLanguages,
                cropRect: denseRect,
                conversationSide: nil,
                containerID: nil,
                containerBoundingBox: nil,
                minimumTextLength: minimumTextLength,
                minimumConfidence: minimumConfidence,
                filtersLikelyPhoneChrome: false,
                minimumTextHeightOverride: 0.010
            )
            output = mergePhotoLines(primary: output, supplemental: filterImageTranslationChrome(from: enhancedLines))
        }

        return output
    }

    private static func filterImageTranslationChrome(
        from lines: [ImageTranslationRecognizedLine]
    ) -> [ImageTranslationRecognizedLine] {
        lines.filter { line in
            !isLikelyImageTranslationChrome(text: line.text, boundingBox: line.boundingBox)
                && !isLikelyOCRNoise(text: line.text, boundingBox: line.boundingBox, confidence: line.confidence)
        }
    }

    static func isLikelyImageTranslationChrome(text: String, boundingBox: CGRect) -> Bool {
        let box = boundingBox.standardized
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = ScreenOCRTextFilter.normalize(trimmed).lowercased()
        guard !normalized.isEmpty else { return true }

        if box.minY > 0.78 {
            if normalized.range(of: #"^\d{1,2}:\d{2}"#, options: .regularExpression) != nil {
                return true
            }
            if normalized == "image translation"
                || normalized.hasPrefix("translated ")
                || normalized == "translating image"
                || normalized == "vietnamese v"
                || normalized == "chinese v"
                || normalized == "english v"
                || normalized == "photo"
                || normalized == "ready"
                || normalized == "→"
                || normalized == "->" {
                return true
            }
            if box.height < 0.035,
               box.width < 0.34,
               normalized.range(of: #"^[\W_]*\d{1,3}[\W_]*$"#, options: .regularExpression) != nil {
                return true
            }
        }

        if box.maxY < 0.16 {
            if normalized.contains("hold to reply")
                || normalized.contains("speak a reply")
                || normalized.contains("translate, and copy")
                || normalized == "hold to reply" {
                return true
            }
        }

        return false
    }

    private static func isLikelyOCRNoise(
        text: String,
        boundingBox: CGRect,
        confidence: Float
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let box = boundingBox.standardized
        let letters = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        let digits = trimmed.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
        let meaningful = letters + digits
        if confidence < 0.45,
           meaningful <= 1,
           box.width < 0.08,
           box.height < 0.018 {
            return true
        }
        if meaningful == 0,
           trimmed.count <= 4,
           box.width < 0.08 {
            return true
        }
        return false
    }

    private static func densePhotoTextRect(from lines: [ImageTranslationRecognizedLine]) -> CGRect? {
        let candidates = lines.filter { line in
            let box = line.boundingBox.standardized
            return box.minY > 0.12
                && box.maxY < 0.82
                && box.width < 0.78
                && box.height < 0.080
        }
        guard candidates.count >= 2 else { return nil }

        let union = candidates
            .map(\.boundingBox)
            .dropFirst()
            .reduce(candidates[0].boundingBox) { $0.union($1) }
        return union
            .insetBy(dx: -0.06, dy: -0.05)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            .standardized
    }

    private static func makePhotoOCRImage(from image: CGImage, cropRect: CGRect) -> CGImage? {
        let normalized = cropRect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixelRect = CGRect(
            x: normalized.minX * CGFloat(image.width),
            y: (1 - normalized.maxY) * CGFloat(image.height),
            width: normalized.width * CGFloat(image.width),
            height: normalized.height * CGFloat(image.height)
        )
        let imageBounds = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
        let clipped = pixelRect.integral.intersection(imageBounds)
        guard clipped.width > 2,
              clipped.height > 2,
              let cropped = image.cropping(to: clipped) else {
            return nil
        }

        let scale: CGFloat = 2.8
        let boosted = CIImage(cgImage: cropped)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .applyingFilter(
                "CIColorControls",
                parameters: [
                    kCIInputSaturationKey: 0,
                    kCIInputContrastKey: 1.58,
                    kCIInputBrightnessKey: 0.05
                ]
            )
            .applyingFilter(
                "CISharpenLuminance",
                parameters: [
                    kCIInputSharpnessKey: 0.72
                ]
            )
        return bubbleOCRContext.createCGImage(boosted, from: boosted.extent)
    }

    private static func mergePhotoLines(
        primary: [ImageTranslationRecognizedLine],
        supplemental: [ImageTranslationRecognizedLine]
    ) -> [ImageTranslationRecognizedLine] {
        var output = primary
        var seen = Set(primary.map { ScreenOCRTextFilter.normalize($0.text) })

        for line in supplemental.sorted(by: readingOrder) {
            let normalized = ScreenOCRTextFilter.normalize(line.text)
            guard !normalized.isEmpty else { continue }
            if seen.contains(normalized) || output.contains(where: { isDuplicatePhotoLine(line, existing: $0) }) {
                continue
            }
            output.append(line)
            seen.insert(normalized)
        }

        return output.sorted(by: readingOrder)
    }

    private static func isDuplicatePhotoLine(
        _ candidate: ImageTranslationRecognizedLine,
        existing: ImageTranslationRecognizedLine
    ) -> Bool {
        let lhs = candidate.boundingBox.standardized
        let rhs = existing.boundingBox.standardized
        let intersection = lhs.intersection(rhs)
        if !intersection.isNull, !intersection.isEmpty {
            let minArea = max(0.0001, min(lhs.width * lhs.height, rhs.width * rhs.height))
            if intersection.width * intersection.height / minArea > 0.42 {
                return true
            }
        }

        let verticalOverlap = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
        let minHeight = max(0.001, min(lhs.height, rhs.height))
        return verticalOverlap / minHeight > 0.62
            && abs(lhs.midX - rhs.midX) < max(0.030, max(lhs.width, rhs.width) * 0.18)
    }

    private static func isLikelyPhoneChrome(text: String, boundingBox: CGRect) -> Bool {
        let box = boundingBox.standardized
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.lowercased()
        if ScreenOCRTextFilter.shouldIgnore(trimmed) {
            return true
        }
        if box.minY > 0.88 {
            if normalized.range(of: #"^\d{1,2}:\d{2}(\s+\d+)?$"#, options: .regularExpression) != nil {
                return true
            }
            let wordCount = normalized.split(whereSeparator: { $0.isWhitespace }).count
            if wordCount <= 3, box.height < 0.045, box.width < 0.36 {
                return true
            }
        }
        if box.maxY < 0.11, box.height < 0.06 {
            return true
        }
        return false
    }
}

enum ImageTranslationGenericRegionGrouper {
    static func regions(from lines: [ImageTranslationRecognizedLine]) -> [ImageTranslationTextRegion] {
        var regions: [ImageTranslationTextRegion] = []
        var seen = Set<String>()

        for line in lines.sorted(by: readingOrder) {
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = ScreenOCRTextFilter.normalize(trimmed)
            guard !normalized.isEmpty,
                  seen.insert(normalized).inserted else {
                continue
            }

            let standalone = ImageTranslationTextRegion(
                id: line.id,
                sourceText: trimmed,
                boundingBox: line.boundingBox,
                confidence: line.confidence,
                conversationSide: .unknown,
                textBlockCount: 1,
                containerBoundingBox: textContainer(for: line.boundingBox),
                lineBoundingBoxes: [line.boundingBox]
            )

            guard let index = regions.indices.last,
                  shouldMergeInlineFragments(regions[index], with: standalone) else {
                regions.append(standalone)
                continue
            }
            regions[index] = merge(regions[index], with: standalone)
        }

        return mergeVerticalContinuations(in: regions.sorted(by: readingOrder))
    }

    private static func mergeVerticalContinuations(
        in regions: [ImageTranslationTextRegion]
    ) -> [ImageTranslationTextRegion] {
        var merged: [ImageTranslationTextRegion] = []

        for region in regions {
            if let index = merged.indices.reversed().first(where: {
                shouldMergeVerticalContinuation(merged[$0], with: region)
            }) {
                merged[index] = merge(merged[index], with: region)
            } else {
                merged.append(region)
            }
        }

        return merged.sorted(by: readingOrder)
    }

    private static func shouldMergeVerticalContinuation(
        _ upperRegion: ImageTranslationTextRegion,
        with lowerRegion: ImageTranslationTextRegion
    ) -> Bool {
        let upper = upperRegion.boundingBox.standardized
        let lower = lowerRegion.boundingBox.standardized
        guard upper.midY > lower.midY else { return false }

        let verticalGap = upper.minY - lower.maxY
        guard verticalGap >= -0.008, verticalGap <= 0.006 else { return false }

        let minWidth = max(0.001, min(upper.width, lower.width))
        let horizontalOverlap = min(upper.maxX, lower.maxX) - max(upper.minX, lower.minX)
        let isLeadingAligned = abs(upper.minX - lower.minX) <= max(0.022, minWidth * 0.12)
        let isCenterAligned = abs(upper.midX - lower.midX) <= max(0.028, minWidth * 0.16)
        guard horizontalOverlap / minWidth >= 0.68,
              isLeadingAligned || isCenterAligned else {
            return false
        }

        let minHeight = max(0.001, min(upper.height, lower.height))
        let maxHeight = max(upper.height, lower.height)
        guard maxHeight / minHeight <= 2.0,
              upper.union(lower).height <= 0.12 else {
            return false
        }

        let upperScript = dominantScript(in: upperRegion.sourceText)
        let lowerScript = dominantScript(in: lowerRegion.sourceText)
        return upperScript == .other || lowerScript == .other || upperScript == lowerScript
    }

    private static func shouldMergeInlineFragments(
        _ leftRegion: ImageTranslationTextRegion,
        with rightRegion: ImageTranslationTextRegion
    ) -> Bool {
        let left = leftRegion.boundingBox.standardized
        let right = rightRegion.boundingBox.standardized
        let leftHeight = max(left.height, 0.001)
        let rightHeight = max(right.height, 0.001)
        let minHeight = min(leftHeight, rightHeight)
        let maxHeight = max(leftHeight, rightHeight)
        let verticalOverlap = min(left.maxY, right.maxY) - max(left.minY, right.minY)
        let isSameTextRow = verticalOverlap / minHeight >= 0.55
            || abs(left.midY - right.midY) <= max(0.006, maxHeight * 0.42)
        guard isSameTextRow else {
            return false
        }

        let horizontalGap = right.minX - left.maxX
        guard horizontalGap >= -max(0.012, minHeight * 0.55),
              horizontalGap <= max(0.030, minHeight * 2.1) else {
            return false
        }

        let combined = left.union(right)
        guard combined.height <= maxHeight * 1.45,
              combined.width <= 0.94 else {
            return false
        }

        let leftScript = dominantScript(in: leftRegion.sourceText)
        let rightScript = dominantScript(in: rightRegion.sourceText)
        return leftScript == .other || rightScript == .other || leftScript == rightScript
    }

    private static func merge(
        _ upperRegion: ImageTranslationTextRegion,
        with lowerRegion: ImageTranslationTextRegion
    ) -> ImageTranslationTextRegion {
        let union = upperRegion.boundingBox.union(lowerRegion.boundingBox)
        let separator = needsTightJoin(upperRegion.sourceText, lowerRegion.sourceText) ? "" : " "
        let container = (upperRegion.containerBoundingBox ?? upperRegion.boundingBox)
            .union(lowerRegion.containerBoundingBox ?? lowerRegion.boundingBox)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return ImageTranslationTextRegion(
            id: upperRegion.id,
            sourceText: upperRegion.sourceText + separator + lowerRegion.sourceText,
            boundingBox: union,
            confidence: min(upperRegion.confidence, lowerRegion.confidence),
            conversationSide: .unknown,
            textBlockCount: upperRegion.textBlockCount + lowerRegion.textBlockCount,
            containerBoundingBox: container,
            lineBoundingBoxes: upperRegion.lineBoundingBoxes + lowerRegion.lineBoundingBoxes
        )
    }

    private static func textContainer(for rect: CGRect) -> CGRect {
        let normalized = rect.standardized
        let horizontalPadding = min(0.016, max(0.006, normalized.height * 0.42))
        let verticalPadding = min(0.010, max(0.003, normalized.height * 0.24))
        return normalized
            .insetBy(dx: -horizontalPadding, dy: -verticalPadding)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            .standardized
    }

    private static func readingOrder(_ lhs: ImageTranslationRecognizedLine, _ rhs: ImageTranslationRecognizedLine) -> Bool {
        let yDifference = abs(lhs.boundingBox.maxY - rhs.boundingBox.maxY)
        if yDifference > 0.010 {
            return lhs.boundingBox.maxY > rhs.boundingBox.maxY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }

    private static func readingOrder(_ lhs: ImageTranslationTextRegion, _ rhs: ImageTranslationTextRegion) -> Bool {
        let yDifference = abs(lhs.boundingBox.maxY - rhs.boundingBox.maxY)
        if yDifference > 0.010 {
            return lhs.boundingBox.maxY > rhs.boundingBox.maxY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }

    private static func needsTightJoin(_ lhs: String, _ rhs: String) -> Bool {
        guard let last = lhs.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.last,
              let first = rhs.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.first else {
            return false
        }
        return isCJK(last) || isCJK(first)
    }

    private static func dominantScript(in text: String) -> OCRScript {
        var cjkCount = 0
        var letterCount = 0

        for scalar in text.unicodeScalars {
            if isCJK(scalar) {
                cjkCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                letterCount += 1
            }
        }

        if cjkCount > letterCount { return .cjk }
        if letterCount > 0 { return .letters }
        return .other
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }

    private enum OCRScript {
        case letters
        case cjk
        case other
    }
}

public final class ScreenOCRService {
    private let configuration: ScreenOCRConfiguration

    public init(configuration: ScreenOCRConfiguration = ScreenOCRConfiguration()) {
        self.configuration = configuration
    }

    public func recognizeText(in image: CGImage) async throws -> [RecognizedScreenText] {
        try await recognizeText(in: image, recognitionLanguages: configuration.recognitionLanguages)
    }

    public func recognizeText(in image: CGImage, recognitionLanguages: [String]) async throws -> [RecognizedScreenText] {
        try await Task.detached(priority: .userInitiated) { [configuration, recognitionLanguages] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = recognitionLanguages
            request.customWords = ScreenVietnameseTextHints.ocrCustomWords
            request.minimumTextHeight = 0.012

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try handler.perform([request])

            let candidates = (request.results ?? []).compactMap { observation -> RecognizedScreenText? in
                guard let best = observation.topCandidates(1).first else { return nil }
                return RecognizedScreenText(
                    text: best.string,
                    boundingBox: observation.boundingBox,
                    confidence: best.confidence
                )
            }

            return Self.deduplicateAndLimit(candidates, configuration: configuration)
        }.value
    }

    public static func deduplicateAndLimit(
        _ texts: [RecognizedScreenText],
        configuration: ScreenOCRConfiguration = ScreenOCRConfiguration()
    ) -> [RecognizedScreenText] {
        let payloads = texts.map(\.payload)
        let processed = ScreenOCRPostProcessor.process(
            payloads,
            configuration: ScreenOCRPostProcessingConfiguration(
                minimumTextLength: configuration.minimumTextLength,
                minimumConfidence: configuration.minimumConfidence,
                maximumTextBlocks: configuration.maximumTextBlocks,
                filtersScreenTranslatorChrome: configuration.filtersScreenTranslatorChrome
            )
        )

        return processed.map(RecognizedScreenText.init(payload:))
    }

    public static func mergeAdjacentLines(_ texts: [RecognizedScreenText]) -> [RecognizedScreenText] {
        ScreenOCRPostProcessor.mergeAdjacentLines(texts.map(\.payload)).map(RecognizedScreenText.init(payload:))
    }

    public static func shouldMergeLines(_ upper: RecognizedScreenText, _ lower: RecognizedScreenText) -> Bool {
        ScreenOCRPostProcessor.shouldMerge(upper: upper.payload, lower: lower.payload)
    }

    public static func normalize(_ text: String) -> String {
        ScreenOCRTextFilter.normalize(text)
    }

    private static func readingOrder(_ lhs: RecognizedScreenText, _ rhs: RecognizedScreenText) -> Bool {
        let yDifference = abs(lhs.boundingBox.minY - rhs.boundingBox.minY)
        if yDifference > 0.035 {
            return lhs.boundingBox.minY > rhs.boundingBox.minY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }
}

public extension RecognizedScreenText {
    init(payload: ScreenRecognizedTextPayload) {
        self.init(
            id: payload.id,
            text: payload.text,
            boundingBox: CGRect(
                x: payload.boundingBox.x,
                y: payload.boundingBox.y,
                width: payload.boundingBox.width,
                height: payload.boundingBox.height
            ),
            confidence: payload.confidence,
            conversationSide: payload.conversationSide
        )
    }

    var payload: ScreenRecognizedTextPayload {
        ScreenRecognizedTextPayload(
            id: id,
            text: text,
            boundingBox: CodableRect(
                x: boundingBox.origin.x,
                y: boundingBox.origin.y,
                width: boundingBox.size.width,
                height: boundingBox.size.height
            ),
            confidence: confidence,
            conversationSide: conversationSide == .unknown
                ? ScreenConversationSide.fromBoundingBox(
                    CodableRect(
                        x: boundingBox.origin.x,
                        y: boundingBox.origin.y,
                        width: boundingBox.size.width,
                        height: boundingBox.size.height
                    )
                )
                : conversationSide
        )
    }
}
