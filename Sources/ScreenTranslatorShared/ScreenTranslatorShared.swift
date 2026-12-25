import Foundation

public enum ScreenTranslatorShared {
    public static let defaultAppGroupID = "group.com.vanch.VTranslator"
    public static var appGroupID: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "VTAppGroupIdentifier") as? String,
           !configured.isEmpty,
           !configured.contains("$(") {
            return configured
        }
        return defaultAppGroupID
    }
    public static var broadcastExtensionBundleID: String {
        "\(hostBundleIDPrefix).ScreenBroadcast"
    }
    public static var broadcastSetupExtensionBundleID: String {
        "\(hostBundleIDPrefix).ScreenBroadcastSetup"
    }
    private static var hostBundleIDPrefix: String {
        guard let id = Bundle.main.bundleIdentifier, !id.isEmpty else {
            return "com.vanch.V-Translator"
        }
        for suffix in [".ScreenBroadcastSetup", ".ScreenBroadcast", ".LiveActivityExtension", ".MediaShare", ".TranslationProvider"] {
            if id.hasSuffix(suffix) {
                return String(id.dropLast(suffix.count))
            }
        }
        return id
    }
    public static let latestFrameFilename = "screen-translator-latest-frame.jpg"
    public static let latestFrameMetadataFilename = "screen-translator-latest-frame.json"
    public static let latestOCRFilename = "screen-translator-latest-ocr.json"
    public static let broadcastStatusFilename = "screen-translator-broadcast-status.json"

    public static func sharedContainerURL(fileManager: FileManager = .default) -> URL? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }
}

public struct ScreenRecognizedTextPayload: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let text: String
    public let boundingBox: CodableRect
    public let confidence: Float
    public let conversationSide: ScreenConversationSide

    public init(
        id: UUID = UUID(),
        text: String,
        boundingBox: CodableRect,
        confidence: Float,
        conversationSide: ScreenConversationSide = .unknown
    ) {
        self.id = id
        self.text = text
        self.boundingBox = boundingBox
        self.confidence = confidence
        self.conversationSide = conversationSide
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case text
        case boundingBox
        case confidence
        case conversationSide
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        boundingBox = try container.decode(CodableRect.self, forKey: .boundingBox)
        confidence = try container.decode(Float.self, forKey: .confidence)
        conversationSide = try container.decodeIfPresent(ScreenConversationSide.self, forKey: .conversationSide) ?? .unknown
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(text, forKey: .text)
        try container.encode(boundingBox, forKey: .boundingBox)
        try container.encode(confidence, forKey: .confidence)
        try container.encode(conversationSide, forKey: .conversationSide)
    }
}

public enum ScreenConversationSide: String, Codable, Equatable, Sendable {
    case left
    case right
    case unknown

    public static func fromBoundingBox(_ boundingBox: CodableRect) -> ScreenConversationSide {
        let centerX = boundingBox.x + boundingBox.width / 2
        if boundingBox.x <= 0.22 {
            return .left
        }
        if boundingBox.maxX >= 0.78, boundingBox.x >= 0.24 {
            return .right
        }
        if centerX < 0.44 { return .left }
        if centerX > 0.56 { return .right }
        return .unknown
    }
}

public struct ScreenOCRPayload: Codable, Equatable, Sendable {
    public let frameID: UUID
    public let timestamp: Date
    public let texts: [ScreenRecognizedTextPayload]

    public init(frameID: UUID, timestamp: Date = Date(), texts: [ScreenRecognizedTextPayload]) {
        self.frameID = frameID
        self.timestamp = timestamp
        self.texts = texts
    }
}

public struct CodableRect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
}

public struct ScreenOCRPostProcessingConfiguration: Equatable, Sendable {
    public var minimumTextLength: Int
    public var minimumConfidence: Float
    public var maximumTextBlocks: Int
    public var filtersScreenTranslatorChrome: Bool

    public init(
        minimumTextLength: Int = 2,
        minimumConfidence: Float = 0.18,
        maximumTextBlocks: Int = 8,
        filtersScreenTranslatorChrome: Bool = true
    ) {
        self.minimumTextLength = minimumTextLength
        self.minimumConfidence = minimumConfidence
        self.maximumTextBlocks = maximumTextBlocks
        self.filtersScreenTranslatorChrome = filtersScreenTranslatorChrome
    }
}

public enum ScreenOCRPostProcessor {
    public static func process(
        _ texts: [ScreenRecognizedTextPayload],
        configuration: ScreenOCRPostProcessingConfiguration = ScreenOCRPostProcessingConfiguration()
    ) -> [ScreenRecognizedTextPayload] {
        var seen = Set<String>()
        var candidates: [ScreenRecognizedTextPayload] = []

        for item in texts.sorted(by: readingOrder) {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = ScreenOCRTextFilter.normalize(trimmed)
            let shouldIgnore = configuration.filtersScreenTranslatorChrome
                ? ScreenOCRTextFilter.shouldIgnore(trimmed, boundingBox: item.boundingBox)
                : ScreenOCRTextFilter.shouldIgnore(trimmed)
            guard normalized.count >= configuration.minimumTextLength,
                  item.confidence >= configuration.minimumConfidence,
                  !shouldIgnore,
                  seen.insert(normalized).inserted else {
                continue
            }
            candidates.append(
                ScreenRecognizedTextPayload(
                    id: item.id,
                    text: trimmed,
                    boundingBox: item.boundingBox,
                    confidence: item.confidence,
                    conversationSide: item.conversationSide == .unknown
                        ? ScreenConversationSide.fromBoundingBox(item.boundingBox)
                        : item.conversationSide
                )
            )
        }

        return Array(mergeAdjacentLines(candidates).prefix(configuration.maximumTextBlocks))
    }

    public static func mergeAdjacentLines(_ texts: [ScreenRecognizedTextPayload]) -> [ScreenRecognizedTextPayload] {
        var merged: [ScreenRecognizedTextPayload] = []

        for item in texts.sorted(by: readingOrder) {
            guard let last = merged.last, shouldMerge(upper: last, lower: item) else {
                merged.append(item)
                continue
            }
            merged[merged.count - 1] = merge(upper: last, lower: item)
        }

        return merged
    }

    public static func shouldMerge(upper: ScreenRecognizedTextPayload, lower: ScreenRecognizedTextPayload) -> Bool {
        let verticalGap = upper.boundingBox.minY - lower.boundingBox.maxY
        guard verticalGap >= -0.012, verticalGap <= 0.032 else { return false }

        let xDistance = abs(upper.boundingBox.minX - lower.boundingBox.minX)
        let horizontalOverlap = min(upper.boundingBox.maxX, lower.boundingBox.maxX) - max(upper.boundingBox.minX, lower.boundingBox.minX)
        let minWidth = max(0.001, min(upper.boundingBox.width, lower.boundingBox.width))
        guard xDistance <= 0.08 || horizontalOverlap / minWidth >= 0.45 else { return false }

        let upperScript = dominantScript(in: upper.text)
        let lowerScript = dominantScript(in: lower.text)
        guard upperScript != .other, upperScript == lowerScript else { return false }
        if upper.conversationSide != .unknown,
           lower.conversationSide != .unknown,
           upper.conversationSide != lower.conversationSide {
            return false
        }

        return true
    }

    private static func merge(
        upper: ScreenRecognizedTextPayload,
        lower: ScreenRecognizedTextPayload
    ) -> ScreenRecognizedTextPayload {
        let script = dominantScript(in: upper.text)
        let separator = script == .cjk ? "" : " "
        let minX = min(upper.boundingBox.minX, lower.boundingBox.minX)
        let minY = min(upper.boundingBox.minY, lower.boundingBox.minY)
        let maxX = max(upper.boundingBox.maxX, lower.boundingBox.maxX)
        let maxY = max(upper.boundingBox.maxY, lower.boundingBox.maxY)

        return ScreenRecognizedTextPayload(
            id: upper.id,
            text: upper.text + separator + lower.text,
            boundingBox: CodableRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY),
            confidence: min(upper.confidence, lower.confidence),
            conversationSide: upper.conversationSide == .unknown ? lower.conversationSide : upper.conversationSide
        )
    }

    private static func readingOrder(_ lhs: ScreenRecognizedTextPayload, _ rhs: ScreenRecognizedTextPayload) -> Bool {
        let yDifference = abs(lhs.boundingBox.minY - rhs.boundingBox.minY)
        if yDifference > 0.035 {
            return lhs.boundingBox.minY > rhs.boundingBox.minY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }

    private static func dominantScript(in text: String) -> OCRScript {
        var latinCount = 0
        var cjkCount = 0

        for scalar in text.unicodeScalars {
            if isCJK(scalar) {
                cjkCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                latinCount += 1
            }
        }

        if cjkCount > latinCount { return .cjk }
        if latinCount > 0 { return .latin }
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
        case latin
        case cjk
        case other
    }
}

public enum ScreenOCRCropMapper {
    public static func map(localBoundingBox: CodableRect, in cropRect: CodableRect) -> CodableRect {
        let x = cropRect.x + localBoundingBox.x * cropRect.width
        let y = cropRect.y + localBoundingBox.y * cropRect.height
        let width = localBoundingBox.width * cropRect.width
        let height = localBoundingBox.height * cropRect.height

        return CodableRect(
            x: clamp(x),
            y: clamp(y),
            width: min(width, 1 - clamp(x)),
            height: min(height, 1 - clamp(y))
        )
    }

    private static func clamp(_ value: Double) -> Double {
        min(1, max(0, value))
    }
}

public enum ScreenVietnameseTextHints {
    public static let ocrCustomWords: [String] = [
        "Tôi", "tôi", "hỏi", "lại", "rồi", "đồng", "tiền", "đó", "là", "của",
        "em", "gái", "bạn", "ở", "đây", "ước", "gì", "muộn", "ngủ", "vậy",
        "không", "chưa", "được", "đừng", "đang", "này", "kia", "với", "cho",
        "mình", "anh", "chị", "phòng", "thuê", "giá", "bao", "nhiêu", "triệu",
        "tháng", "ngày", "hôm", "nay", "ngày mai", "xin lỗi", "cảm ơn",
        "toi", "hoi", "lai", "roi", "dong", "tien", "do", "la", "cua",
        "em gai", "ban", "o day", "uoc gi", "muon", "ngu", "vay",
        "khong", "chua", "duoc", "dung", "dang", "nay", "kia", "voi",
        "minh", "anh", "chi", "phong", "thue", "gia", "bao nhieu", "trieu",
        "thang", "hom nay", "ngay mai", "xin loi", "cam on"
    ]

    public static func isLikelyVietnamese(_ text: String) -> Bool {
        let normalized = ScreenOCRTextFilter.normalize(text)
        guard normalized.count >= 2 else { return false }
        if normalized.range(of: #"[àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ]"#, options: .regularExpression) != nil {
            return true
        }

        let tokens = normalized
            .replacingOccurrences(of: #"[^a-z0-9\s]"#, with: " ", options: .regularExpression)
            .split(separator: " ")
            .map(String.init)
        guard !tokens.isEmpty else { return false }

        var score = 0
        for token in tokens {
            if asciiVietnameseWords.contains(token) {
                score += 1
            }
        }

        let phraseHits = asciiVietnamesePhrases.filter { normalized.contains($0) }.count
        score += phraseHits * 2

        let unambiguousHits = tokens.filter { unambiguousAsciiVietnameseWords.contains($0) }.count
        return score >= 2 || (unambiguousHits >= 1 && tokens.count <= 4)
    }

    private static let unambiguousAsciiVietnameseWords: Set<String> = [
        "toi", "khong", "duoc", "cua", "roi", "nay", "kia", "voi", "cho", "minh",
        "hoi", "lai", "dong", "tien", "uoc", "muon", "ngu", "vay", "chua", "dang",
        "dung", "phong", "thue", "gia", "bao", "nhieu", "trieu", "thang", "ngay",
        "hom", "xin", "loi", "cam"
    ]

    private static let asciiVietnameseWords: Set<String> = [
        "toi", "ban", "khong", "ko", "k", "duoc", "dc", "cua", "em", "anh",
        "chi", "la", "roi", "nay", "kia", "voi", "cho", "minh", "hoi", "lai",
        "dong", "tien", "do", "o", "day", "uoc", "gi", "muon", "ngu", "vay",
        "chua", "dang", "dung", "phong", "thue", "gia", "bao", "nhieu",
        "trieu", "thang", "ngay", "hom", "xin", "loi", "cam", "on"
    ]

    private static let asciiVietnamesePhrases: [String] = [
        "khong ", "toi ", "cua em", "em gai", "o day", "uoc gi", "bao nhieu",
        "hom nay", "ngay mai", "xin loi", "cam on"
    ]
}

public enum ScreenOCRTextFilter {
    public static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .lowercased()
    }

    public static func shouldIgnore(_ text: String) -> Bool {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return true }
        if isStatusBarFragment(normalized) {
            return true
        }
        return ignoredFragments.contains { normalized.contains($0) }
    }

    public static func shouldIgnore(_ text: String, boundingBox: CodableRect) -> Bool {
        if shouldIgnore(text) {
            return true
        }
        return isLikelyPiPOverlay(boundingBox) || isLikelyBottomControl(boundingBox)
    }

    public static func isLikelyPiPOverlay(_ boundingBox: CodableRect) -> Bool {
        // Vision rectangles are normalized with the origin at the lower-left.
        // The PiP window sits near the top of the captured screen and otherwise
        // feeds its own captions back into OCR. The covered app content is not
        // visible anyway, so ignore this band and focus on readable text below.
        boundingBox.y > 0.62
    }

    public static func isLikelyBottomControl(_ boundingBox: CodableRect) -> Bool {
        boundingBox.maxY < 0.11
    }

    public static func isStatusBarFragment(_ normalizedText: String) -> Bool {
        let compact = normalizedText.replacingOccurrences(of: " ", with: "")
        if compact.range(of: #"^\d{1,2}[:\-]\d{2}\-?$"#, options: .regularExpression) != nil {
            return true
        }
        if compact.range(of: #"^\d{1,3}%?$"#, options: .regularExpression) != nil {
            return true
        }
        if compact.count <= 2,
           compact.range(of: #"^\d+$"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private static let ignoredFragments: [String] = [
        "screen translator",
        "pip screen subtitles",
        "floating window",
        "translated ",
        " text blocks",
        "waiting for screen text",
        "start broadcast",
        "start screen translator",
        "broadcast running",
        "broadcast idle",
        "pip ready",
        "pip running",
        "apple translation",
        "translated by weixin",
        "translated by wechat",
        "mlx llm",
        "ocr",
        "frame",
        "live",
        "translator",
        "vi ->",
        "en ->",
        "zh ->",
        "屏幕翻译器",
        "翻译了",
        "文本块"
    ]
}

public struct ScreenCaptureFrameMetadata: Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let width: Int
    public let height: Int
    public let jpegFilename: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        width: Int,
        height: Int,
        jpegFilename: String = ScreenTranslatorShared.latestFrameFilename
    ) {
        self.id = id
        self.timestamp = timestamp
        self.width = width
        self.height = height
        self.jpegFilename = jpegFilename
    }
}

public struct ScreenBroadcastStatusSnapshot: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case idle
        case running
        case paused
        case stopped
        case failed
    }

    public let state: State
    public let updatedAt: Date
    public let message: String?

    public init(state: State, updatedAt: Date = Date(), message: String? = nil) {
        self.state = state
        self.updatedAt = updatedAt
        self.message = message
    }
}
