import CoreGraphics
import Foundation

public struct ImageTranslationOverlay: Identifiable, Equatable {
    public let id: UUID
    public let sourceText: String
    public let translatedText: String
    public let sourceLanguageCode: String
    public let targetLanguageCode: String
    public let provider: AIBackendProvider
    public let boundingBox: CGRect
    public let containerBoundingBox: CGRect?
    public let lineBoundingBoxes: [CGRect]
    public let appearance: ImageTranslationOverlayAppearance
    public let usesPhotoLayout: Bool

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        sourceLanguageCode: String,
        targetLanguageCode: String,
        provider: AIBackendProvider,
        boundingBox: CGRect,
        containerBoundingBox: CGRect? = nil,
        lineBoundingBoxes: [CGRect] = [],
        appearance: ImageTranslationOverlayAppearance = .dark,
        usesPhotoLayout: Bool = false
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.provider = provider
        self.boundingBox = boundingBox
        self.containerBoundingBox = containerBoundingBox
        self.lineBoundingBoxes = lineBoundingBoxes
        self.appearance = appearance
        self.usesPhotoLayout = usesPhotoLayout
    }
}

public struct ImageTranslationTextRegion: Identifiable, Equatable {
    public let id: UUID
    public let sourceText: String
    public let boundingBox: CGRect
    public let confidence: Float
    public let conversationSide: ScreenConversationSide
    public let textBlockCount: Int
    public let containerBoundingBox: CGRect?
    public let lineBoundingBoxes: [CGRect]

    public init(
        id: UUID = UUID(),
        sourceText: String,
        boundingBox: CGRect,
        confidence: Float,
        conversationSide: ScreenConversationSide,
        textBlockCount: Int,
        containerBoundingBox: CGRect? = nil,
        lineBoundingBoxes: [CGRect] = []
    ) {
        self.id = id
        self.sourceText = sourceText
        self.boundingBox = boundingBox
        self.confidence = confidence
        self.conversationSide = conversationSide
        self.textBlockCount = textBlockCount
        self.containerBoundingBox = containerBoundingBox
        self.lineBoundingBoxes = lineBoundingBoxes
    }
}

public struct ImageTranslationRecognizedLine: Identifiable, Equatable {
    public let id: UUID
    public let text: String
    public let boundingBox: CGRect
    public let confidence: Float
    public let conversationSide: ScreenConversationSide
    public let containerID: UUID?
    public let containerBoundingBox: CGRect?

    public init(
        id: UUID = UUID(),
        text: String,
        boundingBox: CGRect,
        confidence: Float,
        conversationSide: ScreenConversationSide,
        containerID: UUID? = nil,
        containerBoundingBox: CGRect? = nil
    ) {
        self.id = id
        self.text = text
        self.boundingBox = boundingBox.standardized
        self.confidence = confidence
        self.conversationSide = conversationSide
        self.containerID = containerID
        self.containerBoundingBox = containerBoundingBox?.standardized
    }
}

public enum ImageTranslationTextFilter {
    public static func shouldTranslate(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let scalars = trimmed.unicodeScalars
        let digitCount = scalars.filter { CharacterSet.decimalDigits.contains($0) }.count
        let letterScalars = scalars.filter { CharacterSet.letters.contains($0) }

        if digitCount > 0, letterScalars.isEmpty {
            return false
        }

        if letterScalars.count == 1,
           digitCount == 0,
           letterScalars.first?.isASCII == true {
            return false
        }

        let compact = trimmed.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let lowercased = compact.lowercased()

        if lowercased.range(
            of: #"^[+-]?[\p{N}]+(?:[.,:/-][\p{N}]+)*(?:x|g|gr|kg|ml|l|đ|₫|vnd|usd|eur)?$"#,
            options: .regularExpression
        ) != nil {
            return false
        }

        if lowercased.range(
            of: #"^(?:[$€£¥₫]|vnd|usd|eur)[+-]?[\p{N}]+(?:[.,][\p{N}]+)*$"#,
            options: .regularExpression
        ) != nil {
            return false
        }

        if compact.range(
            of: #"^(?=.*[A-Za-z])(?=.*\d)[A-Za-z0-9._/#-]{4,}$"#,
            options: .regularExpression
        ) != nil {
            return false
        }

        if lowercased.range(
            of: #"^(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/\S*)?$"#,
            options: .regularExpression
        ) != nil {
            return false
        }

        return true
    }
}

public struct ImageTranslationLayoutMetrics: Codable, Equatable {
    public let totalSeconds: TimeInterval
    public let bubbleDetectionSeconds: TimeInterval
    public let bubbleOCRSeconds: TimeInterval
    public let fallbackOCRSeconds: TimeInterval
    public let groupingSeconds: TimeInterval
    public let usedChatPath: Bool
    public let bubbleCount: Int
    public let recognizedLineCount: Int
    public let regionCount: Int

    public init(
        totalSeconds: TimeInterval,
        bubbleDetectionSeconds: TimeInterval,
        bubbleOCRSeconds: TimeInterval,
        fallbackOCRSeconds: TimeInterval,
        groupingSeconds: TimeInterval,
        usedChatPath: Bool,
        bubbleCount: Int,
        recognizedLineCount: Int,
        regionCount: Int
    ) {
        self.totalSeconds = totalSeconds
        self.bubbleDetectionSeconds = bubbleDetectionSeconds
        self.bubbleOCRSeconds = bubbleOCRSeconds
        self.fallbackOCRSeconds = fallbackOCRSeconds
        self.groupingSeconds = groupingSeconds
        self.usedChatPath = usedChatPath
        self.bubbleCount = bubbleCount
        self.recognizedLineCount = recognizedLineCount
        self.regionCount = regionCount
    }
}

public struct ImageTranslationLayoutAnalysisResult: Equatable {
    public let regions: [ImageTranslationTextRegion]
    public let metrics: ImageTranslationLayoutMetrics

    public init(
        regions: [ImageTranslationTextRegion],
        metrics: ImageTranslationLayoutMetrics
    ) {
        self.regions = regions
        self.metrics = metrics
    }
}

public enum ImageTranslationRegionBuilder {
    public static func regions(
        from texts: [RecognizedScreenText],
        image: CGImage? = nil,
        filtersLikelyPhoneChrome: Bool = false
    ) -> [ImageTranslationTextRegion] {
        var regions: [ImageTranslationTextRegion] = []

        for item in texts.sorted(by: readingOrder) {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let normalizedItem = RecognizedScreenText(
                id: item.id,
                text: trimmed,
                boundingBox: item.boundingBox.standardized,
                confidence: item.confidence,
                conversationSide: item.conversationSide
            )
            guard !filtersLikelyPhoneChrome || !isLikelyPhoneChrome(normalizedItem) else {
                continue
            }

            guard let last = regions.last, shouldMerge(last, with: normalizedItem, image: image) else {
                regions.append(
                    ImageTranslationTextRegion(
                        id: normalizedItem.id,
                        sourceText: trimmed,
                        boundingBox: normalizedItem.boundingBox,
                        confidence: normalizedItem.confidence,
                        conversationSide: normalizedItem.conversationSide,
                        textBlockCount: 1,
                        lineBoundingBoxes: [normalizedItem.boundingBox]
                    )
                )
                continue
            }

            regions[regions.count - 1] = merge(last, with: normalizedItem)
        }

        return regions
    }

    private static func isLikelyPhoneChrome(_ item: RecognizedScreenText) -> Bool {
        let box = item.boundingBox.standardized
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = text.lowercased()
        if box.minY > 0.88 {
            if normalized == "tap" || normalized.contains("•") || normalized.contains("...") {
                return true
            }
            if normalized.range(of: #"^\d{1,2}:\d{2}(\s+\d+)?$"#, options: .regularExpression) != nil {
                return true
            }
            let wordCount = normalized.split(whereSeparator: { $0.isWhitespace }).count
            if wordCount <= 3, box.height < 0.035, box.width < 0.34 {
                return true
            }
        }
        if box.maxY < 0.09, box.height < 0.04, text.count <= 16 {
            return true
        }
        return false
    }

    private static func shouldMerge(
        _ upperRegion: ImageTranslationTextRegion,
        with lowerItem: RecognizedScreenText,
        image: CGImage?
    ) -> Bool {
        let upper = upperRegion.boundingBox
        let lower = lowerItem.boundingBox.standardized
        let verticalGap = upper.minY - lower.maxY

        let upperHeight = max(upper.height, 0.001)
        let lowerHeight = max(lower.height, 0.001)
        let gapLimit = max(0.026, min(0.052, min(upperHeight, lowerHeight) * 1.5))
        let verticalOverlap = min(upper.maxY, lower.maxY) - max(upper.minY, lower.minY)
        let isContainedInRegion = verticalOverlap >= min(upperHeight, lowerHeight) * 0.45
            && lower.maxY <= upper.maxY + 0.008
            && lower.minY >= upper.minY - 0.008
        let isAdjacentLine = verticalGap >= -0.014 && verticalGap <= gapLimit
        guard isAdjacentLine || isContainedInRegion else { return false }

        if isAdjacentLine,
           !isContainedInRegion,
           verticalGap > 0.002 {
            if let image {
                guard bridgeLooksConnected(upper: upper, lower: lower, image: image) else {
                    return false
                }
            } else if upperRegion.textBlockCount <= 1,
                      verticalGap > max(0.022, min(upperHeight, lowerHeight) * 0.75) {
                return false
            }
        }

        let horizontalOverlap = min(upper.maxX, lower.maxX) - max(upper.minX, lower.minX)
        let minWidth = max(0.001, min(upper.width, lower.width))
        let xDistance = abs(upper.minX - lower.minX)
        let trailingDistance = abs(upper.maxX - lower.maxX)
        guard xDistance <= 0.16
            || trailingDistance <= 0.16
            || horizontalOverlap / minWidth >= 0.35 else {
            return false
        }

        if upperRegion.conversationSide != .unknown,
           lowerItem.conversationSide != .unknown,
           upperRegion.conversationSide != lowerItem.conversationSide {
            return false
        }

        let mergedHeight = max(upper.maxY, lower.maxY) - min(upper.minY, lower.minY)
        return mergedHeight <= 0.22
    }

    private static func bridgeLooksConnected(upper: CGRect, lower: CGRect, image: CGImage) -> Bool {
        let gap = upper.minY - lower.maxY
        guard gap > 0.002 else { return true }

        let overlapMinX = max(upper.minX, lower.minX)
        let overlapMaxX = min(upper.maxX, lower.maxX)
        let overlapWidth = overlapMaxX - overlapMinX
        let sampleX: CGFloat
        let sampleWidth: CGFloat
        if overlapWidth > 0.018 {
            sampleX = overlapMinX
            sampleWidth = overlapWidth
        } else {
            sampleX = min(upper.minX, lower.minX)
            sampleWidth = min(max(upper.width, lower.width), max(upper.maxX, lower.maxX) - sampleX)
        }

        let sampleHeight = min(max(0.0035, gap * 0.32), gap)
        let bridge = CGRect(
            x: sampleX,
            y: lower.maxY + (gap - sampleHeight) / 2,
            width: sampleWidth,
            height: sampleHeight
        ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard bridge.width > 0, bridge.height > 0,
              let average = averageRGB(inNormalizedRect: bridge, image: image) else {
            return false
        }

        let luminance = 0.2126 * average.red + 0.7152 * average.green + 0.0722 * average.blue
        let greenBubble = average.green > average.red * 1.12 && average.green > average.blue * 1.18 && average.green > 0.24
        let blueBubble = average.blue > average.red * 1.28 && average.blue > average.green * 1.06 && average.blue > 0.26
        return luminance > 0.095 || greenBubble || blueBubble
    }

    private static func merge(
        _ upperRegion: ImageTranslationTextRegion,
        with lowerItem: RecognizedScreenText
    ) -> ImageTranslationTextRegion {
        let lower = lowerItem.boundingBox.standardized
        let minX = min(upperRegion.boundingBox.minX, lower.minX)
        let minY = min(upperRegion.boundingBox.minY, lower.minY)
        let maxX = max(upperRegion.boundingBox.maxX, lower.maxX)
        let maxY = max(upperRegion.boundingBox.maxY, lower.maxY)
        let separator = needsTightJoin(upperRegion.sourceText, lowerItem.text) ? "" : " "

        return ImageTranslationTextRegion(
            id: upperRegion.id,
            sourceText: upperRegion.sourceText + separator + lowerItem.text.trimmingCharacters(in: .whitespacesAndNewlines),
            boundingBox: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
            confidence: min(upperRegion.confidence, lowerItem.confidence),
            conversationSide: upperRegion.conversationSide == .unknown ? lowerItem.conversationSide : upperRegion.conversationSide,
            textBlockCount: upperRegion.textBlockCount + 1,
            containerBoundingBox: upperRegion.containerBoundingBox,
            lineBoundingBoxes: upperRegion.lineBoundingBoxes + [lower]
        )
    }

    private static func readingOrder(_ lhs: RecognizedScreenText, _ rhs: RecognizedScreenText) -> Bool {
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

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }

    private static func averageRGB(inNormalizedRect normalizedRect: CGRect, image: CGImage) -> (red: Double, green: Double, blue: Double)? {
        let pixelRect = CGRect(
            x: normalizedRect.minX * CGFloat(image.width),
            y: (1 - normalizedRect.maxY) * CGFloat(image.height),
            width: normalizedRect.width * CGFloat(image.width),
            height: normalizedRect.height * CGFloat(image.height)
        ).integral.intersection(
            CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
        )
        guard pixelRect.width > 0,
              pixelRect.height > 0,
              let cropped = image.cropping(to: pixelRect) else {
            return nil
        }

        let sampleWidth = min(16, max(1, cropped.width))
        let sampleHeight = min(16, max(1, cropped.height))
        let bytesPerPixel = 4
        let bytesPerRow = sampleWidth * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: sampleHeight * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &pixels,
                width: sampleWidth,
                height: sampleHeight,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .low
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: CGFloat(sampleWidth), height: CGFloat(sampleHeight)))

        var redTotal = 0.0
        var greenTotal = 0.0
        var blueTotal = 0.0
        let count = Double(sampleWidth * sampleHeight)
        for index in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            redTotal += Double(pixels[index]) / 255.0
            greenTotal += Double(pixels[index + 1]) / 255.0
            blueTotal += Double(pixels[index + 2]) / 255.0
        }
        return (redTotal / count, greenTotal / count, blueTotal / count)
    }
}

public enum ImageTranslationRegionGrouper {
    public static func regions(from lines: [ImageTranslationRecognizedLine]) -> [ImageTranslationTextRegion] {
        var grouped: [UUID: [ImageTranslationRecognizedLine]] = [:]
        var firstIndex: [UUID: Int] = [:]
        var lineIndex: [UUID: Int] = [:]
        var standaloneLines: [(index: Int, line: ImageTranslationRecognizedLine)] = []

        for (index, line) in lines.sorted(by: readingOrder).enumerated() {
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            lineIndex[line.id] = index

            guard let containerID = line.containerID,
                  line.containerBoundingBox != nil else {
                standaloneLines.append((index: index, line: line))
                continue
            }

            grouped[containerID, default: []].append(line)
            firstIndex[containerID] = min(firstIndex[containerID] ?? index, index)
        }

        var combined = standaloneRegions(from: standaloneLines)
        for (containerID, groupLines) in grouped {
            let sorted = groupLines.sorted(by: readingOrder)
            let chunks = splitIntoTextRegions(sorted)
            let preservesDetectedBubble = chunks.count == 1
            for chunk in chunks {
                guard let first = chunk.first else { continue }
                let sourceText = join(chunk.map(\.text))
                let union = chunk
                    .map(\.boundingBox)
                    .dropFirst()
                    .reduce(first.boundingBox) { $0.union($1) }
                let confidence = chunk.map(\.confidence).min() ?? first.confidence
                let side = dominantConversationSide(in: chunk)

                combined.append(
                    (
                        index: lineIndex[first.id] ?? firstIndex[containerID] ?? 0,
                        region: ImageTranslationTextRegion(
                            id: first.id,
                            sourceText: sourceText,
                            boundingBox: union,
                            confidence: confidence,
                            conversationSide: side,
                            textBlockCount: chunk.count,
                            containerBoundingBox: preservesDetectedBubble
                                ? first.containerBoundingBox
                                : refinedContainerBoundingBox(for: chunk, fallback: first.containerBoundingBox),
                            lineBoundingBoxes: chunk.map(\.boundingBox)
                        )
                    )
                )
            }
        }

        return combined
            .sorted { lhs, rhs in
                if lhs.index != rhs.index { return lhs.index < rhs.index }
                return readingOrder(lhs.region, rhs.region)
            }
            .map(\.region)
    }

    private static func splitIntoTextRegions(_ sortedLines: [ImageTranslationRecognizedLine]) -> [[ImageTranslationRecognizedLine]] {
        let detectedContainerHeight = sortedLines.compactMap(\.containerBoundingBox?.height).max() ?? 0
        if detectedContainerHeight > 0, detectedContainerHeight <= 0.16 {
            return sortedLines.isEmpty ? [] : [sortedLines]
        }

        var chunks: [[ImageTranslationRecognizedLine]] = []
        var current: [ImageTranslationRecognizedLine] = []

        for line in sortedLines {
            if let previous = current.last,
               shouldStartNewRegion(after: previous, before: line) {
                chunks.append(current)
                current = [line]
            } else {
                current.append(line)
            }
        }

        if !current.isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    private static func standaloneRegions(
        from indexedLines: [(index: Int, line: ImageTranslationRecognizedLine)]
    ) -> [(index: Int, region: ImageTranslationTextRegion)] {
        var groups: [[(index: Int, line: ImageTranslationRecognizedLine)]] = []

        for item in indexedLines {
            if let previous = groups.last?.last,
               shouldMergeStandalone(previous.line, with: item.line) {
                groups[groups.count - 1].append(item)
            } else {
                groups.append([item])
            }
        }

        return groups.compactMap { group in
            guard let first = group.first else { return nil }
            let lines = group.map(\.line)
            let union = lines.dropFirst().reduce(first.line.boundingBox) { $0.union($1.boundingBox) }
            return (
                index: first.index,
                region: ImageTranslationTextRegion(
                    id: first.line.id,
                    sourceText: join(lines.map(\.text)),
                    boundingBox: union,
                    confidence: lines.map(\.confidence).min() ?? first.line.confidence,
                    conversationSide: dominantConversationSide(in: lines),
                    textBlockCount: lines.count,
                    containerBoundingBox: lines.count > 1
                        ? refinedContainerBoundingBox(for: lines, fallback: nil)
                        : nil,
                    lineBoundingBoxes: lines.map(\.boundingBox)
                )
            )
        }
    }

    private static func shouldMergeStandalone(
        _ upper: ImageTranslationRecognizedLine,
        with lower: ImageTranslationRecognizedLine
    ) -> Bool {
        guard upper.conversationSide != .unknown,
              upper.conversationSide == lower.conversationSide else {
            return false
        }

        let upperBox = upper.boundingBox.standardized
        let lowerBox = lower.boundingBox.standardized
        let verticalGap = upperBox.minY - lowerBox.maxY
        let minHeight = max(0.001, min(upperBox.height, lowerBox.height))
        guard verticalGap >= -0.006,
              verticalGap <= min(0.022, max(0.012, minHeight * 0.80)) else {
            return false
        }

        let horizontalOverlap = min(upperBox.maxX, lowerBox.maxX) - max(upperBox.minX, lowerBox.minX)
        let minWidth = max(0.001, min(upperBox.width, lowerBox.width))
        return abs(upperBox.minX - lowerBox.minX) <= 0.075
            || abs(upperBox.maxX - lowerBox.maxX) <= 0.075
            || horizontalOverlap / minWidth >= 0.55
    }

    private static func shouldStartNewRegion(
        after upper: ImageTranslationRecognizedLine,
        before lower: ImageTranslationRecognizedLine
    ) -> Bool {
        if upper.conversationSide != .unknown,
           lower.conversationSide != .unknown,
           upper.conversationSide != lower.conversationSide {
            return true
        }

        let verticalGap = upper.boundingBox.minY - lower.boundingBox.maxY
        let upperHeight = max(upper.boundingBox.height, 0.001)
        let lowerHeight = max(lower.boundingBox.height, 0.001)
        let containerHeight = max(upper.containerBoundingBox?.height ?? 0, lower.containerBoundingBox?.height ?? 0)
        let gapLimit = containerHeight > 0.14
            ? max(0.016, min(upperHeight, lowerHeight) * 0.90)
            : max(0.026, min(upperHeight, lowerHeight) * 1.45)
        if verticalGap > gapLimit {
            return true
        }

        let horizontalOverlap = min(upper.boundingBox.maxX, lower.boundingBox.maxX) - max(upper.boundingBox.minX, lower.boundingBox.minX)
        let minWidth = max(0.001, min(upper.boundingBox.width, lower.boundingBox.width))
        let xDistance = abs(upper.boundingBox.minX - lower.boundingBox.minX)
        let trailingDistance = abs(upper.boundingBox.maxX - lower.boundingBox.maxX)
        return xDistance > 0.18
            && trailingDistance > 0.18
            && horizontalOverlap / minWidth < 0.25
    }

    private static func refinedContainerBoundingBox(
        for lines: [ImageTranslationRecognizedLine],
        fallback: CGRect?
    ) -> CGRect? {
        guard let first = lines.first else { return fallback }
        let lineUnion = lines
            .map(\.boundingBox)
            .dropFirst()
            .reduce(first.boundingBox) { $0.union($1) }
        let horizontalPadding = min(0.035, max(0.012, lineUnion.height * 0.30))
        let verticalPadding = min(0.024, max(0.008, lineUnion.height * 0.20))
        let refined = lineUnion
            .insetBy(dx: -horizontalPadding, dy: -verticalPadding)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))

        guard let fallback else { return refined }
        let clipped = refined.intersection(fallback.standardized)
        return clipped.isEmpty ? fallback : clipped
    }

    private static func join(_ texts: [String]) -> String {
        var output = ""
        for text in texts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if output.isEmpty {
                output = trimmed
            } else {
                output += needsTightJoin(output, trimmed) ? trimmed : " " + trimmed
            }
        }
        return output
    }

    private static func dominantConversationSide(in lines: [ImageTranslationRecognizedLine]) -> ScreenConversationSide {
        let known = lines.map(\.conversationSide).filter { $0 != .unknown }
        guard !known.isEmpty else { return .unknown }
        let leftCount = known.filter { $0 == .left }.count
        let rightCount = known.filter { $0 == .right }.count
        if leftCount > rightCount { return .left }
        if rightCount > leftCount { return .right }
        return known.first ?? .unknown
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

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }
}

public struct ImageTranslationBubbleRegion: Identifiable, Equatable {
    public let id: UUID
    public let pixelRect: CGRect
    public let boundingBox: CGRect
    public let conversationSide: ScreenConversationSide
    public let averageRed: Double
    public let averageGreen: Double
    public let averageBlue: Double
    public let confidence: Double

    public init(
        id: UUID = UUID(),
        pixelRect: CGRect,
        boundingBox: CGRect,
        conversationSide: ScreenConversationSide,
        averageRed: Double,
        averageGreen: Double,
        averageBlue: Double,
        confidence: Double
    ) {
        self.id = id
        self.pixelRect = pixelRect
        self.boundingBox = boundingBox.standardized
        self.conversationSide = conversationSide
        self.averageRed = averageRed
        self.averageGreen = averageGreen
        self.averageBlue = averageBlue
        self.confidence = confidence
    }
}

public enum ImageTranslationChatBubbleDetector {
    public struct Configuration: Equatable {
        public var sampleWidth: Int
        public var maximumRegions: Int
        public var minimumWidthRatio: CGFloat
        public var minimumHeightRatio: CGFloat
        public var maximumHeightRatio: CGFloat
        public var minimumFillRatio: CGFloat
        public var topIgnoredRatio: CGFloat
        public var bottomIgnoredRatio: CGFloat
        public var paddingRatio: CGFloat

        public init(
            sampleWidth: Int = 220,
            maximumRegions: Int = 48,
            minimumWidthRatio: CGFloat = 0.14,
            minimumHeightRatio: CGFloat = 0.018,
            maximumHeightRatio: CGFloat = 0.23,
            minimumFillRatio: CGFloat = 0.12,
            topIgnoredRatio: CGFloat = 0.13,
            bottomIgnoredRatio: CGFloat = 0.11,
            paddingRatio: CGFloat = 0.008
        ) {
            self.sampleWidth = sampleWidth
            self.maximumRegions = maximumRegions
            self.minimumWidthRatio = minimumWidthRatio
            self.minimumHeightRatio = minimumHeightRatio
            self.maximumHeightRatio = maximumHeightRatio
            self.minimumFillRatio = minimumFillRatio
            self.topIgnoredRatio = topIgnoredRatio
            self.bottomIgnoredRatio = bottomIgnoredRatio
            self.paddingRatio = paddingRatio
        }
    }

    public static func detect(
        in image: CGImage,
        configuration: Configuration = Configuration()
    ) -> [ImageTranslationBubbleRegion] {
        guard let sample = SampledImage(image: image, targetWidth: configuration.sampleWidth) else {
            return []
        }

        let background = sample.edgeMedianLuminance()
        let mask = makeBubbleMask(sample: sample, background: background, configuration: configuration)
        let components = connectedComponents(mask: mask, width: sample.width, height: sample.height)
        let sampleBounds = CGRect(x: 0, y: 0, width: sample.width, height: sample.height)

        let candidates = components.compactMap { component -> Candidate? in
            guard let confidence = confidence(for: component, sampleSize: sampleBounds.size, configuration: configuration) else {
                return nil
            }
            return Candidate(
                rect: expand(component.rect, in: sampleBounds, configuration: configuration),
                confidence: confidence
            )
        }

        return merged(candidates)
            .prefix(configuration.maximumRegions)
            .map { candidate in
                makeRegion(from: candidate, sampleSize: sampleBounds.size, sample: sample, image: image)
            }
            .sorted(by: visualOrder)
    }

    private static func makeBubbleMask(
        sample: SampledImage,
        background: Double,
        configuration: Configuration
    ) -> [Bool] {
        var mask = [Bool](repeating: false, count: sample.width * sample.height)

        for y in 0..<sample.height {
            let topRatio = CGFloat(y) / CGFloat(sample.height)
            guard topRatio >= configuration.topIgnoredRatio,
                  topRatio <= 1 - configuration.bottomIgnoredRatio else {
                continue
            }

            for x in 0..<sample.width {
                let pixel = sample.pixel(x: x, y: y)
                let luminance = pixel.luminance
                let saturation = pixel.saturation
                let darkBubble = background < 120 && luminance > background + 16 && luminance < 242
                let lightBubble = background >= 120 && luminance < background - 18 && luminance > 20
                let coloredBubble = saturation > 34 && luminance > 20 && luminance < 242

                if darkBubble || lightBubble || coloredBubble {
                    mask[y * sample.width + x] = true
                }
            }
        }

        return mask
    }

    private static func connectedComponents(mask: [Bool], width: Int, height: Int) -> [Component] {
        var visited = [Bool](repeating: false, count: mask.count)
        var components: [Component] = []

        for index in mask.indices where mask[index] && !visited[index] {
            var stack = [index]
            visited[index] = true
            var count = 0
            var minX = width
            var maxX = 0
            var minY = height
            var maxY = 0

            while let current = stack.popLast() {
                count += 1
                let x = current % width
                let y = current / width
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)

                for neighbor in neighbors(x: x, y: y, width: width, height: height) where mask[neighbor] && !visited[neighbor] {
                    visited[neighbor] = true
                    stack.append(neighbor)
                }
            }

            components.append(
                Component(
                    rect: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1),
                    pixelCount: count
                )
            )
        }

        return components
    }

    private static func neighbors(x: Int, y: Int, width: Int, height: Int) -> [Int] {
        var result: [Int] = []
        if x > 0 { result.append(y * width + x - 1) }
        if x + 1 < width { result.append(y * width + x + 1) }
        if y > 0 { result.append((y - 1) * width + x) }
        if y + 1 < height { result.append((y + 1) * width + x) }
        return result
    }

    private static func confidence(
        for component: Component,
        sampleSize: CGSize,
        configuration: Configuration
    ) -> Double? {
        let widthRatio = component.rect.width / sampleSize.width
        let heightRatio = component.rect.height / sampleSize.height
        let fillRatio = CGFloat(component.pixelCount) / max(1, component.rect.width * component.rect.height)

        guard widthRatio >= configuration.minimumWidthRatio,
              heightRatio >= configuration.minimumHeightRatio,
              heightRatio <= configuration.maximumHeightRatio,
              fillRatio >= configuration.minimumFillRatio else {
            return nil
        }

        let aspect = component.rect.width / max(1, component.rect.height)
        guard aspect >= 1.25 else { return nil }

        let widthScore = min(1, Double(widthRatio / 0.34))
        let fillScore = min(1, Double(fillRatio / 0.55))
        return max(0, min(1, widthScore * 0.55 + fillScore * 0.45))
    }

    private static func expand(
        _ rect: CGRect,
        in bounds: CGRect,
        configuration: Configuration
    ) -> CGRect {
        let dx = bounds.width * configuration.paddingRatio
        let dy = bounds.height * configuration.paddingRatio
        return rect
            .insetBy(dx: -dx, dy: -dy)
            .intersection(bounds)
    }

    private static func merged(_ candidates: [Candidate]) -> [Candidate] {
        var output: [Candidate] = []

        for candidate in candidates.sorted(by: { $0.rect.minY < $1.rect.minY }) {
            if let index = output.firstIndex(where: { shouldMerge($0.rect, candidate.rect) }) {
                let existing = output[index]
                output[index] = Candidate(
                    rect: existing.rect.union(candidate.rect),
                    confidence: max(existing.confidence, candidate.confidence)
                )
            } else {
                output.append(candidate)
            }
        }

        return output.sorted { $0.rect.minY < $1.rect.minY }
    }

    private static func shouldMerge(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let verticalOverlap = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
        guard verticalOverlap > min(lhs.height, rhs.height) * 0.35 else {
            return false
        }

        let padded = lhs.insetBy(dx: -3, dy: -1)
        guard padded.intersects(rhs) else { return false }
        let overlap = padded.intersection(rhs)
        return overlap.width * overlap.height > 0
    }

    private static func makeRegion(
        from candidate: Candidate,
        sampleSize: CGSize,
        sample: SampledImage,
        image: CGImage
    ) -> ImageTranslationBubbleRegion {
        let scaleX = CGFloat(image.width) / sampleSize.width
        let scaleY = CGFloat(image.height) / sampleSize.height
        let pixelRect = CGRect(
            x: candidate.rect.minX * scaleX,
            y: candidate.rect.minY * scaleY,
            width: candidate.rect.width * scaleX,
            height: candidate.rect.height * scaleY
        )
        .integral
        .intersection(CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))

        let normalized = CGRect(
            x: pixelRect.minX / CGFloat(image.width),
            y: (CGFloat(image.height) - pixelRect.maxY) / CGFloat(image.height),
            width: pixelRect.width / CGFloat(image.width),
            height: pixelRect.height / CGFloat(image.height)
        )
        let side = ScreenConversationSide.fromBoundingBox(
            CodableRect(
                x: normalized.minX,
                y: normalized.minY,
                width: normalized.width,
                height: normalized.height
            )
        )
        let average = sample.averageRGB(in: candidate.rect) ?? (red: 0.18, green: 0.18, blue: 0.18)

        return ImageTranslationBubbleRegion(
            pixelRect: pixelRect,
            boundingBox: normalized,
            conversationSide: side,
            averageRed: average.red / 255,
            averageGreen: average.green / 255,
            averageBlue: average.blue / 255,
            confidence: candidate.confidence
        )
    }

    private static func visualOrder(_ lhs: ImageTranslationBubbleRegion, _ rhs: ImageTranslationBubbleRegion) -> Bool {
        let yDifference = abs(lhs.boundingBox.maxY - rhs.boundingBox.maxY)
        if yDifference > 0.010 {
            return lhs.boundingBox.maxY > rhs.boundingBox.maxY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }

    private struct Candidate {
        let rect: CGRect
        let confidence: Double
    }

    private struct Component {
        let rect: CGRect
        let pixelCount: Int
    }

    private struct SampledImage {
        let width: Int
        let height: Int
        private let pixels: [UInt8]

        init?(image: CGImage, targetWidth: Int) {
            guard targetWidth > 0 else { return nil }
            let targetHeight = max(1, Int((CGFloat(image.height) / CGFloat(image.width)) * CGFloat(targetWidth)))
            var pixels = [UInt8](repeating: 0, count: targetWidth * targetHeight * 4)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: &pixels,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: targetWidth * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else {
                return nil
            }

            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

            self.width = targetWidth
            self.height = targetHeight
            self.pixels = pixels
        }

        func pixel(x: Int, y: Int) -> Pixel {
            let offset = (y * width + x) * 4
            return Pixel(
                red: Double(pixels[offset]),
                green: Double(pixels[offset + 1]),
                blue: Double(pixels[offset + 2])
            )
        }

        func edgeMedianLuminance() -> Double {
            var values: [Double] = []
            let edgeWidth = max(2, width / 20)
            let top = height / 6
            let bottom = max(top + 1, height - height / 8)

            for y in top..<bottom {
                for x in 0..<edgeWidth {
                    values.append(pixel(x: x, y: y).luminance)
                    values.append(pixel(x: width - 1 - x, y: y).luminance)
                }
            }

            guard !values.isEmpty else { return 0 }
            values.sort()
            return values[values.count / 2]
        }

        func averageRGB(in rect: CGRect) -> (red: Double, green: Double, blue: Double)? {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let sampleRect = rect.integral.intersection(bounds)
            guard sampleRect.width > 0, sampleRect.height > 0 else { return nil }

            var red = 0.0
            var green = 0.0
            var blue = 0.0
            var count = 0.0
            let minX = Int(sampleRect.minX)
            let maxX = Int(sampleRect.maxX)
            let minY = Int(sampleRect.minY)
            let maxY = Int(sampleRect.maxY)

            for y in minY..<maxY {
                for x in minX..<maxX {
                    let pixel = pixel(x: x, y: y)
                    red += pixel.red
                    green += pixel.green
                    blue += pixel.blue
                    count += 1
                }
            }

            guard count > 0 else { return nil }
            return (red / count, green / count, blue / count)
        }
    }

    private struct Pixel {
        let red: Double
        let green: Double
        let blue: Double

        var luminance: Double {
            0.299 * red + 0.587 * green + 0.114 * blue
        }

        var saturation: Double {
            max(red, green, blue) - min(red, green, blue)
        }
    }
}

public struct ImageTranslationOverlayAppearance: Equatable {
    public let backgroundRed: Double
    public let backgroundGreen: Double
    public let backgroundBlue: Double
    public let backgroundAlpha: Double
    public let foregroundRed: Double
    public let foregroundGreen: Double
    public let foregroundBlue: Double

    public init(
        backgroundRed: Double,
        backgroundGreen: Double,
        backgroundBlue: Double,
        backgroundAlpha: Double = 1.0,
        foregroundRed: Double,
        foregroundGreen: Double,
        foregroundBlue: Double
    ) {
        self.backgroundRed = backgroundRed
        self.backgroundGreen = backgroundGreen
        self.backgroundBlue = backgroundBlue
        self.backgroundAlpha = backgroundAlpha
        self.foregroundRed = foregroundRed
        self.foregroundGreen = foregroundGreen
        self.foregroundBlue = foregroundBlue
    }

    public static let dark = ImageTranslationOverlayAppearance(
        backgroundRed: 0.12,
        backgroundGreen: 0.12,
        backgroundBlue: 0.12,
        foregroundRed: 0.94,
        foregroundGreen: 0.94,
        foregroundBlue: 0.94
    )

    public static let light = ImageTranslationOverlayAppearance(
        backgroundRed: 0.86,
        backgroundGreen: 0.86,
        backgroundBlue: 0.86,
        backgroundAlpha: 0.94,
        foregroundRed: 0.12,
        foregroundGreen: 0.12,
        foregroundBlue: 0.12
    )
}

public enum ImageTranslationOverlayStyler {
    public static func appearance(for visionBoundingBox: CGRect, in image: CGImage) -> ImageTranslationOverlayAppearance {
        let sampleRect = imagePixelRect(for: expanded(visionBoundingBox, horizontal: 0.022, vertical: 0.018), image: image)
        guard sampleRect.width > 0, sampleRect.height > 0,
              let average = averageRGB(in: sampleRect, image: image) else {
            return .dark
        }
        return appearance(forAverageRed: average.red, green: average.green, blue: average.blue)
    }

    public static func appearance(
        forAverageRed red: Double,
        green: Double,
        blue: Double
    ) -> ImageTranslationOverlayAppearance {
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let isChatGreen = green > red * 1.16 && green > blue * 1.28 && green > 0.28
        let isChatBlue = blue > red * 1.24 && blue > green * 1.06 && blue > 0.34
        let isWarmMenuBackground = red > max(green, blue) * 1.35
            && red > 0.34
            && green < 0.46
            && blue < 0.42

        if isChatGreen {
            return ImageTranslationOverlayAppearance(
                backgroundRed: min(0.82, max(0.28, red * 1.08)),
                backgroundGreen: min(0.90, max(0.50, green * 1.08)),
                backgroundBlue: min(0.72, max(0.28, blue * 1.08)),
                backgroundAlpha: 1.0,
                foregroundRed: 0.08,
                foregroundGreen: 0.16,
                foregroundBlue: 0.10
            )
        }

        if isChatBlue {
            return ImageTranslationOverlayAppearance(
                backgroundRed: min(0.34, max(0.04, red * 1.08)),
                backgroundGreen: min(0.58, max(0.22, green * 1.04)),
                backgroundBlue: min(0.98, max(0.74, blue * 1.02)),
                backgroundAlpha: 1.0,
                foregroundRed: 0.96,
                foregroundGreen: 0.97,
                foregroundBlue: 1.0
            )
        }

        if isWarmMenuBackground {
            return ImageTranslationOverlayAppearance(
                backgroundRed: 1.0,
                backgroundGreen: min(0.82, max(0.58, green * 1.45 + 0.36)),
                backgroundBlue: min(0.82, max(0.58, blue * 1.35 + 0.36)),
                backgroundAlpha: 0.88,
                foregroundRed: min(0.88, max(0.56, red * 0.92)),
                foregroundGreen: min(0.18, green * 0.55),
                foregroundBlue: min(0.18, blue * 0.55)
            )
        }

        if luminance < 0.36 {
            return ImageTranslationOverlayAppearance(
                backgroundRed: max(0.10, min(0.24, red * 1.18 + 0.05)),
                backgroundGreen: max(0.10, min(0.24, green * 1.18 + 0.05)),
                backgroundBlue: max(0.10, min(0.24, blue * 1.18 + 0.05)),
                backgroundAlpha: 1.0,
                foregroundRed: 0.94,
                foregroundGreen: 0.94,
                foregroundBlue: 0.94
            )
        }

        return ImageTranslationOverlayAppearance(
            backgroundRed: min(0.94, max(0.72, red * 0.98 + 0.10)),
            backgroundGreen: min(0.94, max(0.72, green * 0.98 + 0.10)),
            backgroundBlue: min(0.94, max(0.72, blue * 0.98 + 0.10)),
            backgroundAlpha: 1.0,
            foregroundRed: 0.10,
            foregroundGreen: 0.10,
            foregroundBlue: 0.10
        )
    }

    private static func expanded(_ rect: CGRect, horizontal: CGFloat, vertical: CGFloat) -> CGRect {
        rect.insetBy(dx: -horizontal, dy: -vertical).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    private static func imagePixelRect(for visionBoundingBox: CGRect, image: CGImage) -> CGRect {
        let normalized = visionBoundingBox.standardized
        return CGRect(
            x: normalized.minX * CGFloat(image.width),
            y: (1 - normalized.maxY) * CGFloat(image.height),
            width: normalized.width * CGFloat(image.width),
            height: normalized.height * CGFloat(image.height)
        ).integral.intersection(
            CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height))
        )
    }

    private static func averageRGB(in rect: CGRect, image: CGImage) -> (red: Double, green: Double, blue: Double)? {
        guard let cropped = image.cropping(to: rect) else {
            return nil
        }

        let sampleWidth = min(24, max(1, cropped.width))
        let sampleHeight = min(24, max(1, cropped.height))
        let bytesPerPixel = 4
        let bytesPerRow = sampleWidth * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: sampleHeight * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &pixels,
                width: sampleWidth,
                height: sampleHeight,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }
        context.interpolationQuality = .low
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: CGFloat(sampleWidth), height: CGFloat(sampleHeight)))

        var redTotal = 0.0
        var greenTotal = 0.0
        var blueTotal = 0.0
        let count = Double(sampleWidth * sampleHeight)

        for index in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            redTotal += Double(pixels[index]) / 255.0
            greenTotal += Double(pixels[index + 1]) / 255.0
            blueTotal += Double(pixels[index + 2]) / 255.0
        }

        return (redTotal / count, greenTotal / count, blueTotal / count)
    }
}

public enum ImageTranslationOCRLanguageBuilder {
    public static func recognitionLanguages(
        source: AppLanguage,
        target: AppLanguage,
        fallback: [String] = EngineCapabilityMatrix.defaultScreenOCRRecognitionLanguages
    ) -> [String] {
        _ = target
        var candidates = languageTags(for: source)
        if candidates.isEmpty {
            candidates = fallback
        } else if !candidates.contains("en-US") {
            candidates.append("en-US")
        }
        var seen = Set<String>()
        let unique = candidates.filter { tag in
            guard !seen.contains(tag) else { return false }
            seen.insert(tag)
            return true
        }
        return unique.isEmpty ? fallback : unique
    }

    private static func languageTags(for language: AppLanguage) -> [String] {
        let normalized = EngineCapabilityMatrix.normalizedLanguageCode(language.code)
        switch normalized {
        case "zh":
            return ["zh-Hans", "zh-Hant"]
        case "zh-hant", "yue":
            return ["zh-Hant"]
        case "en":
            return ["en-US"]
        case "vi":
            return ["vi-VN"]
        case "id":
            return ["id-ID"]
        case "ms":
            return ["ms-MY"]
        case "th":
            return ["th-TH"]
        default:
            return language.ttsCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [language.ttsCode]
        }
    }
}

public enum ImageTranslationOverlayMapper {
    public static func displaySize(
        fittingWidth width: CGFloat,
        imageSize: CGSize
    ) -> CGSize {
        guard width > 0, imageSize.width > 0, imageSize.height > 0 else {
            return .zero
        }

        let height = width * imageSize.height / imageSize.width
        return CGSize(width: width, height: height)
    }

    public static func rect(
        for visionBoundingBox: CGRect,
        imageSize: CGSize,
        containerSize: CGSize
    ) -> CGRect {
        guard imageSize.width > 0,
              imageSize.height > 0,
              containerSize.width > 0,
              containerSize.height > 0 else {
            return .zero
        }

        let fitted = aspectFitSize(imageSize: imageSize, containerSize: containerSize)
        let origin = CGPoint(
            x: (containerSize.width - fitted.width) / 2,
            y: (containerSize.height - fitted.height) / 2
        )
        let normalized = visionBoundingBox.standardized
        let mapped = CGRect(
            x: origin.x + normalized.minX * fitted.width,
            y: origin.y + (1 - normalized.maxY) * fitted.height,
            width: normalized.width * fitted.width,
            height: normalized.height * fitted.height
        )

        return mapped.intersection(CGRect(origin: .zero, size: containerSize))
    }

    public static func replacementRect(
        for visionBoundingBox: CGRect,
        translatedText: String,
        imageSize: CGSize,
        containerSize: CGSize,
        clippingBoundingBox: CGRect? = nil
    ) -> CGRect {
        let textRect = rect(for: visionBoundingBox, imageSize: imageSize, containerSize: containerSize)
        guard !textRect.isEmpty else { return .zero }

        _ = translatedText
        let horizontalPadding = max(3, min(8, textRect.height * 0.12))
        let verticalPadding = max(2, min(6, textRect.height * 0.08))
        let padded = textRect.insetBy(dx: -horizontalPadding, dy: -verticalPadding)
        let displayBounds = CGRect(origin: .zero, size: containerSize)

        guard let clippingBoundingBox else {
            return clamp(padded, inside: displayBounds)
        }

        let clippingRect = rect(
            for: clippingBoundingBox,
            imageSize: imageSize,
            containerSize: containerSize
        )
        guard !clippingRect.isEmpty else {
            return clamp(padded, inside: displayBounds)
        }

        let innerLimit = clippingRect.insetBy(
            dx: min(2, max(0, clippingRect.width * 0.02)),
            dy: min(2, max(0, clippingRect.height * 0.02))
        )
        let allowed = innerLimit.isEmpty ? clippingRect : innerLimit
        // A chat container is the owning bubble, not merely a clipping hint.
        // Replacing the full inner bubble prevents OCR box underestimation from
        // leaving source glyphs visible beside a shorter translation.
        return allowed.intersection(displayBounds)
    }

    public static func photoReplacementRect(
        for mappedTextRect: CGRect,
        translatedText: String,
        sourceText: String = "",
        fontSize: CGFloat,
        containerSize: CGSize
    ) -> CGRect {
        guard !mappedTextRect.isEmpty,
              containerSize.width > 0,
              containerSize.height > 0 else {
            return .zero
        }

        let horizontalPadding = max(5, min(12, fontSize * 0.76))
        let estimatedTextWidth = estimatedSingleLineTextWidth(translatedText, fontSize: fontSize)
        _ = sourceText
        let sourceCoverageWidth = min(containerSize.width, mappedTextRect.width + horizontalPadding * 2)
        let maxWidth = min(
            containerSize.width,
            max(mappedTextRect.width * 1.7, mappedTextRect.width + 80)
        )
        let minimumReadableWidth = translatedText.count > 5
            ? max(sourceCoverageWidth, mappedTextRect.width * 1.18)
            : sourceCoverageWidth
        let desiredWidth = min(
            maxWidth,
            max(minimumReadableWidth, estimatedTextWidth + horizontalPadding * 2)
        )
        let verticalPadding = max(3, min(8, fontSize * 0.30))
        let lineCount: CGFloat = estimatedTextWidth + horizontalPadding * 2 > desiredWidth * 1.06 ? 2 : 1
        let desiredHeight = max(
            mappedTextRect.height + verticalPadding * 2,
            min(mappedTextRect.height * 2.2, fontSize * (lineCount == 1 ? 1.45 : 2.45) + verticalPadding * 2)
        )
        let rect = CGRect(
            x: mappedTextRect.midX - desiredWidth / 2,
            y: mappedTextRect.midY - desiredHeight / 2,
            width: desiredWidth,
            height: desiredHeight
        )
        return clamp(rect, inside: CGRect(origin: .zero, size: containerSize))
    }

    public static func resolvePhotoReplacementRectCollisions(
        desiredRects: [CGRect],
        sourceRects: [CGRect],
        containerSize: CGSize,
        spacing: CGFloat = 2
    ) -> [CGRect] {
        guard desiredRects.count == sourceRects.count,
              containerSize.width > 0,
              containerSize.height > 0 else {
            return desiredRects
        }

        let bounds = CGRect(origin: .zero, size: containerSize)
        let sources = sourceRects.map { clamp($0.standardized, inside: bounds) }
        var resolved = desiredRects.map { clamp($0.standardized, inside: bounds) }

        for _ in 0..<3 {
            var changed = false
            for firstIndex in resolved.indices {
                for secondIndex in resolved.indices where secondIndex > firstIndex {
                    guard resolved[firstIndex].intersects(resolved[secondIndex]) else { continue }
                    let firstSource = sources[firstIndex]
                    let secondSource = sources[secondIndex]

                    if firstSource.maxY <= secondSource.minY || secondSource.maxY <= firstSource.minY {
                        let upperIndex: Int
                        let lowerIndex: Int
                        if firstSource.maxY <= secondSource.minY {
                            upperIndex = firstIndex
                            lowerIndex = secondIndex
                        } else {
                            upperIndex = secondIndex
                            lowerIndex = firstIndex
                        }
                        let overlapWidth = min(resolved[upperIndex].maxX, resolved[lowerIndex].maxX)
                            - max(resolved[upperIndex].minX, resolved[lowerIndex].minX)
                        guard overlapWidth > 0 else { continue }

                        let gap = max(0, sources[lowerIndex].minY - sources[upperIndex].maxY)
                        let appliedSpacing = min(max(0, spacing), gap)
                        let boundary = (sources[upperIndex].maxY + sources[lowerIndex].minY) / 2
                        let upperLimit = boundary - appliedSpacing / 2
                        let lowerLimit = boundary + appliedSpacing / 2

                        let upper = resolved[upperIndex]
                        let lower = resolved[lowerIndex]
                        resolved[upperIndex] = CGRect(
                            x: upper.minX,
                            y: upper.minY,
                            width: upper.width,
                            height: max(sources[upperIndex].maxY, upperLimit) - upper.minY
                        ).intersection(bounds)
                        let lowerMaxY = lower.maxY
                        let lowerMinY = min(sources[lowerIndex].minY, lowerLimit)
                        resolved[lowerIndex] = CGRect(
                            x: lower.minX,
                            y: lowerMinY,
                            width: lower.width,
                            height: lowerMaxY - lowerMinY
                        ).intersection(bounds)
                        changed = true
                        continue
                    }

                    if firstSource.maxX <= secondSource.minX || secondSource.maxX <= firstSource.minX {
                        let leftIndex: Int
                        let rightIndex: Int
                        if firstSource.maxX <= secondSource.minX {
                            leftIndex = firstIndex
                            rightIndex = secondIndex
                        } else {
                            leftIndex = secondIndex
                            rightIndex = firstIndex
                        }
                        let overlapHeight = min(resolved[leftIndex].maxY, resolved[rightIndex].maxY)
                            - max(resolved[leftIndex].minY, resolved[rightIndex].minY)
                        guard overlapHeight > 0 else { continue }

                        let gap = max(0, sources[rightIndex].minX - sources[leftIndex].maxX)
                        let appliedSpacing = min(max(0, spacing), gap)
                        let boundary = (sources[leftIndex].maxX + sources[rightIndex].minX) / 2
                        let leftLimit = boundary - appliedSpacing / 2
                        let rightLimit = boundary + appliedSpacing / 2

                        let left = resolved[leftIndex]
                        let right = resolved[rightIndex]
                        resolved[leftIndex] = CGRect(
                            x: left.minX,
                            y: left.minY,
                            width: max(sources[leftIndex].maxX, leftLimit) - left.minX,
                            height: left.height
                        ).intersection(bounds)
                        let rightMaxX = right.maxX
                        let rightMinX = min(sources[rightIndex].minX, rightLimit)
                        resolved[rightIndex] = CGRect(
                            x: rightMinX,
                            y: right.minY,
                            width: rightMaxX - rightMinX,
                            height: right.height
                        ).intersection(bounds)
                        changed = true
                        continue
                    }

                    let firstCenterY = firstSource.midY
                    let secondCenterY = secondSource.midY
                    guard abs(firstCenterY - secondCenterY) > 0.5 else { continue }
                    let upperIndex = firstCenterY < secondCenterY ? firstIndex : secondIndex
                    let lowerIndex = firstCenterY < secondCenterY ? secondIndex : firstIndex
                    let boundary = (sources[upperIndex].midY + sources[lowerIndex].midY) / 2
                    let upper = resolved[upperIndex]
                    let lower = resolved[lowerIndex]
                    resolved[upperIndex] = CGRect(
                        x: upper.minX,
                        y: upper.minY,
                        width: upper.width,
                        height: max(0, min(upper.maxY, boundary) - upper.minY)
                    ).intersection(bounds)
                    resolved[lowerIndex] = CGRect(
                        x: lower.minX,
                        y: max(lower.minY, boundary),
                        width: lower.width,
                        height: max(0, lower.maxY - max(lower.minY, boundary))
                    ).intersection(bounds)
                    changed = true
                }
            }
            if !changed { break }
        }

        return resolved
    }

    public static func replacementFontSize(for mappedTextRect: CGRect, translatedText: String = "") -> CGFloat {
        let height = mappedTextRect.height
        guard height > 0 else { return 12 }

        let lengthScale: CGFloat
        switch translatedText.count {
        case 0...18:
            lengthScale = 1
        case 19...36:
            lengthScale = 0.94
        default:
            lengthScale = 0.88
        }
        let proportional = height * 0.58 * lengthScale
        if height >= 72 {
            return min(22, max(16, proportional))
        }
        if height >= 42 {
            return min(18, max(13, proportional))
        }
        return min(13, max(7, proportional))
    }

    public static func replacementFontSize(
        for mappedTextRect: CGRect,
        mappedLineRects: [CGRect],
        translatedText: String = ""
    ) -> CGFloat {
        let lineHeights = mappedLineRects
            .filter { !$0.isEmpty && $0.height > 0 }
            .map(\.height)
            .sorted()
        guard !lineHeights.isEmpty else {
            return replacementFontSize(for: mappedTextRect, translatedText: translatedText)
        }

        let medianLineHeight = lineHeights[lineHeights.count / 2]
        let baselineRect = CGRect(
            x: mappedTextRect.minX,
            y: mappedTextRect.minY,
            width: mappedTextRect.width,
            height: min(max(medianLineHeight, 1), max(mappedTextRect.height, 1))
        )
        return replacementFontSize(for: baselineRect, translatedText: translatedText)
    }

    public static func unifiedReplacementFontSize(for mappedTextRects: [CGRect]) -> CGFloat {
        let sizes = mappedTextRects
            .filter { !$0.isEmpty }
            .map { replacementFontSize(for: $0) }
            .sorted()
        guard !sizes.isEmpty else { return 15 }

        let median = sizes[sizes.count / 2]
        return min(16, max(14, median))
    }

    public static func replacementTextInsets(for replacementRect: CGRect, fontSize: CGFloat) -> CGSize {
        guard replacementRect.width > 0, replacementRect.height > 0, fontSize > 0 else {
            return .zero
        }
        let horizontal = min(max(3, fontSize * 0.28), max(3, replacementRect.width * 0.045))
        let vertical = min(max(2, fontSize * 0.14), max(2, replacementRect.height * 0.055))
        return CGSize(width: horizontal, height: vertical)
    }

    public static func replacementTextRect(in replacementRect: CGRect, fontSize: CGFloat) -> CGRect {
        let insets = replacementTextInsets(for: replacementRect, fontSize: fontSize)
        return replacementRect.insetBy(dx: insets.width, dy: insets.height)
    }

    private static func estimatedSingleLineTextWidth(_ text: String, fontSize: CGFloat) -> CGFloat {
        guard fontSize > 0 else { return 0 }
        var width: CGFloat = 0
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                width += fontSize * 0.34
            } else if isCJK(scalar) {
                width += fontSize * 0.95
            } else if CharacterSet.decimalDigits.contains(scalar) {
                width += fontSize * 0.58
            } else {
                width += fontSize * 0.55
            }
        }
        return width
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF:
            return true
        default:
            return false
        }
    }

    private static func aspectFitSize(imageSize: CGSize, containerSize: CGSize) -> CGSize {
        let imageAspect = imageSize.width / imageSize.height
        let containerAspect = containerSize.width / containerSize.height
        if imageAspect > containerAspect {
            return CGSize(width: containerSize.width, height: containerSize.width / imageAspect)
        }
        return CGSize(width: containerSize.height * imageAspect, height: containerSize.height)
    }

    private static func clamp(_ rect: CGRect, inside bounds: CGRect) -> CGRect {
        guard !rect.isEmpty, bounds.width > 0, bounds.height > 0 else { return .zero }
        let width = min(rect.width, bounds.width)
        let height = min(rect.height, bounds.height)
        let x = min(max(rect.minX, bounds.minX), bounds.maxX - width)
        let y = min(max(rect.minY, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

public enum ImageTranslationCaptureMapper {
    public static func aspectFillCropRect(
        imageSize: CGSize,
        previewSize: CGSize
    ) -> CGRect {
        guard imageSize.width > 0,
              imageSize.height > 0,
              previewSize.width > 0,
              previewSize.height > 0 else {
            return CGRect(origin: .zero, size: imageSize)
        }

        let imageAspect = imageSize.width / imageSize.height
        let previewAspect = previewSize.width / previewSize.height
        if abs(imageAspect - previewAspect) < 0.001 {
            return CGRect(origin: .zero, size: imageSize)
        }

        if imageAspect > previewAspect {
            let width = imageSize.height * previewAspect
            return CGRect(
                x: (imageSize.width - width) / 2,
                y: 0,
                width: width,
                height: imageSize.height
            ).integral
        }

        let height = imageSize.width / previewAspect
        return CGRect(
            x: 0,
            y: (imageSize.height - height) / 2,
            width: imageSize.width,
            height: height
        ).integral
    }
}
