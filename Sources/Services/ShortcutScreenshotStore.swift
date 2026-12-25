import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct PendingShortcutScreenshot: Codable, Equatable {
    public let id: UUID
    public let imageFilename: String
    public let createdAt: Date
    public let trace: ShortcutScreenshotTrace?

    public init(
        id: UUID,
        imageFilename: String,
        createdAt: Date,
        trace: ShortcutScreenshotTrace? = nil
    ) {
        self.id = id
        self.imageFilename = imageFilename
        self.createdAt = createdAt
        self.trace = trace
    }
}

public struct PendingShortcutScreenshotRequest: Equatable {
    public let id: UUID
    public let imageURL: URL
    public let createdAt: Date
    public let trace: ShortcutScreenshotTrace?

    public init(
        id: UUID,
        imageURL: URL,
        createdAt: Date,
        trace: ShortcutScreenshotTrace? = nil
    ) {
        self.id = id
        self.imageURL = imageURL
        self.createdAt = createdAt
        self.trace = trace
    }
}

public struct ShortcutScreenshotTrace: Codable, Equatable {
    public var intentStartedAt: Date?
    public var saveStartedAt: Date?
    public var savedAt: Date?
    public var appRouteStartedAt: Date?
    public var imageLoadStartedAt: Date?
    public var imageLoadedAt: Date?
    public var imageNormalizationStartedAt: Date?
    public var imageNormalizedAt: Date?
    public var translationStartedAt: Date?
    public var ocrStartedAt: Date?
    public var ocrFinishedAt: Date?
    public var translationBackendStartedAt: Date?
    public var translationBackendFinishedAt: Date?
    public var translationFinishedAt: Date?
    public var imageBytes: Int?
    public var ocrTotalSeconds: TimeInterval?
    public var ocrBubbleDetectionSeconds: TimeInterval?
    public var ocrBubbleSeconds: TimeInterval?
    public var ocrFallbackSeconds: TimeInterval?
    public var ocrGroupingSeconds: TimeInterval?
    public var ocrUsedChatPath: Bool?
    public var recognizedLineCount: Int?
    public var regionCount: Int?
    public var translationProvider: String?
    public var translationModelRepo: String?
    public var translationModelLoadSeconds: TimeInterval?
    public var translationGenerationSeconds: TimeInterval?
    public var translationBatchCount: Int?
    public var status: String?
    public var errorMessage: String?

    public init(
        intentStartedAt: Date? = nil,
        saveStartedAt: Date? = nil,
        savedAt: Date? = nil,
        appRouteStartedAt: Date? = nil,
        imageLoadStartedAt: Date? = nil,
        imageLoadedAt: Date? = nil,
        imageNormalizationStartedAt: Date? = nil,
        imageNormalizedAt: Date? = nil,
        translationStartedAt: Date? = nil,
        ocrStartedAt: Date? = nil,
        ocrFinishedAt: Date? = nil,
        translationBackendStartedAt: Date? = nil,
        translationBackendFinishedAt: Date? = nil,
        translationFinishedAt: Date? = nil,
        imageBytes: Int? = nil,
        ocrTotalSeconds: TimeInterval? = nil,
        ocrBubbleDetectionSeconds: TimeInterval? = nil,
        ocrBubbleSeconds: TimeInterval? = nil,
        ocrFallbackSeconds: TimeInterval? = nil,
        ocrGroupingSeconds: TimeInterval? = nil,
        ocrUsedChatPath: Bool? = nil,
        recognizedLineCount: Int? = nil,
        regionCount: Int? = nil,
        translationProvider: String? = nil,
        translationModelRepo: String? = nil,
        translationModelLoadSeconds: TimeInterval? = nil,
        translationGenerationSeconds: TimeInterval? = nil,
        translationBatchCount: Int? = nil,
        status: String? = nil,
        errorMessage: String? = nil
    ) {
        self.intentStartedAt = intentStartedAt
        self.saveStartedAt = saveStartedAt
        self.savedAt = savedAt
        self.appRouteStartedAt = appRouteStartedAt
        self.imageLoadStartedAt = imageLoadStartedAt
        self.imageLoadedAt = imageLoadedAt
        self.imageNormalizationStartedAt = imageNormalizationStartedAt
        self.imageNormalizedAt = imageNormalizedAt
        self.translationStartedAt = translationStartedAt
        self.ocrStartedAt = ocrStartedAt
        self.ocrFinishedAt = ocrFinishedAt
        self.translationBackendStartedAt = translationBackendStartedAt
        self.translationBackendFinishedAt = translationBackendFinishedAt
        self.translationFinishedAt = translationFinishedAt
        self.imageBytes = imageBytes
        self.ocrTotalSeconds = ocrTotalSeconds
        self.ocrBubbleDetectionSeconds = ocrBubbleDetectionSeconds
        self.ocrBubbleSeconds = ocrBubbleSeconds
        self.ocrFallbackSeconds = ocrFallbackSeconds
        self.ocrGroupingSeconds = ocrGroupingSeconds
        self.ocrUsedChatPath = ocrUsedChatPath
        self.recognizedLineCount = recognizedLineCount
        self.regionCount = regionCount
        self.translationProvider = translationProvider
        self.translationModelRepo = translationModelRepo
        self.translationModelLoadSeconds = translationModelLoadSeconds
        self.translationGenerationSeconds = translationGenerationSeconds
        self.translationBatchCount = translationBatchCount
        self.status = status
        self.errorMessage = errorMessage
    }
}

public struct ShortcutScreenshotStore {
    public enum StoreError: LocalizedError, Equatable {
        case emptyImageData
        case unsupportedImageData
        case writeFailed(String)
        case readFailed(String)

        public var errorDescription: String? {
            switch self {
            case .emptyImageData:
                return "Shortcut did not pass a screenshot image."
            case .unsupportedImageData:
                return "Shortcut input is not a readable image."
            case .writeFailed(let message):
                return "Screenshot could not be saved: \(message)"
            case .readFailed(let message):
                return "Screenshot could not be opened: \(message)"
            }
        }
    }

    public static let pendingScreenshotDidChangeNotification = Notification.Name(
        "VTranslator.PendingShortcutScreenshotDidChange"
    )
    public static let shortcutTemplateName = "VTranslator Screenshot Translate"
    public static let manualShortcutCreationURL = URL(string: "shortcuts://create-shortcut")!
    public static let sharedShortcutTemplateURL: URL? = nil
    public static let staleScreenshotInterval: TimeInterval = 24 * 60 * 60

    private let fileManager: FileManager
    private let rootDirectory: URL
    private let metadataFilename = "pending-screenshot.json"

    public init(rootDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.rootDirectory = rootDirectory ?? Self.defaultRootDirectory(fileManager: fileManager)
    }

    public func savePendingImage(
        data: Data,
        suggestedFilename: String? = nil,
        contentType: UTType? = nil,
        trace: ShortcutScreenshotTrace? = nil,
        now: Date = Date()
    ) throws -> PendingShortcutScreenshot {
        var updatedTrace = trace
        updatedTrace?.saveStartedAt = now
        updatedTrace?.imageBytes = data.count
        try Self.validateImageData(data)
        try prepareRootDirectory()
        try cleanupExpired(now: now)

        let id = UUID()
        let imageFilename = Self.imageFilename(
            id: id,
            now: now,
            suggestedFilename: suggestedFilename,
            contentType: contentType,
            data: data
        )
        let imageURL = rootDirectory.appendingPathComponent(imageFilename, isDirectory: false)
        do {
            try data.write(to: imageURL, options: [.atomic])
            updatedTrace?.savedAt = Date()
            let pending = PendingShortcutScreenshot(
                id: id,
                imageFilename: imageFilename,
                createdAt: now,
                trace: updatedTrace
            )
            try writePendingScreenshot(pending)
            NotificationCenter.default.post(name: Self.pendingScreenshotDidChangeNotification, object: nil)
            return pending
        } catch {
            throw StoreError.writeFailed(error.localizedDescription)
        }
    }

    public func pendingScreenshot(now: Date = Date()) throws -> PendingShortcutScreenshotRequest? {
        guard let pending = try readPendingScreenshot() else { return nil }
        guard !isExpired(pending, now: now) else {
            try removePendingScreenshot(pending)
            return nil
        }

        let imageURL = imageURL(for: pending)
        guard fileManager.fileExists(atPath: imageURL.path) else {
            try removePendingMetadata()
            return nil
        }

        return PendingShortcutScreenshotRequest(
            id: pending.id,
            imageURL: imageURL,
            createdAt: pending.createdAt,
            trace: pending.trace
        )
    }

    public func consumePendingScreenshot(now: Date = Date()) throws -> PendingShortcutScreenshotRequest? {
        guard let request = try pendingScreenshot(now: now) else { return nil }
        try removePendingMetadata()
        return request
    }

    public func cleanupExpired(now: Date = Date()) throws {
        guard fileManager.fileExists(atPath: rootDirectory.path) else { return }
        if let pending = try readPendingScreenshot(), isExpired(pending, now: now) {
            try removePendingScreenshot(pending)
        }
    }

    public func deleteImage(at imageURL: URL) throws {
        let rootPath = rootDirectory.standardizedFileURL.path
        let imagePath = imageURL.standardizedFileURL.path
        guard imagePath.hasPrefix(rootPath + "/"), fileManager.fileExists(atPath: imagePath) else { return }
        try fileManager.removeItem(at: imageURL)
    }

    public func writeTraceReport(_ trace: ShortcutScreenshotTrace) throws {
        try prepareRootDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(trace)
        try data.write(to: rootDirectory.appendingPathComponent("last-shortcut-screenshot-trace.json"), options: [.atomic])
    }

    public func imageURL(for pending: PendingShortcutScreenshot) -> URL {
        rootDirectory.appendingPathComponent(pending.imageFilename, isDirectory: false)
    }

    public static func validateImageData(_ data: Data) throws {
        guard !data.isEmpty else {
            throw StoreError.emptyImageData
        }
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(imageSource) > 0 else {
            throw StoreError.unsupportedImageData
        }
    }

    private static func defaultRootDirectory(fileManager: FileManager) -> URL {
        let baseDirectory = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return baseDirectory
            .appendingPathComponent("VTranslator", isDirectory: true)
            .appendingPathComponent("ShortcutScreenshots", isDirectory: true)
    }

    private static func imageFilename(
        id: UUID,
        now: Date,
        suggestedFilename: String?,
        contentType: UTType?,
        data: Data
    ) -> String {
        let timestamp = Int(now.timeIntervalSince1970)
        let fileExtension = preferredFileExtension(
            suggestedFilename: suggestedFilename,
            contentType: contentType,
            data: data
        )
        return "shortcut-screenshot-\(timestamp)-\(id.uuidString).\(fileExtension)"
    }

    private static func preferredFileExtension(
        suggestedFilename: String?,
        contentType: UTType?,
        data: Data
    ) -> String {
        if let suggestedExtension = suggestedFilename.flatMap({ URL(fileURLWithPath: $0).pathExtension.nonEmpty }),
           suggestedExtension.count <= 8 {
            return suggestedExtension.lowercased()
        }
        if let contentType,
           contentType.conforms(to: .image),
           let fileExtension = contentType.preferredFilenameExtension {
            return fileExtension
        }
        if let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
           let typeID = CGImageSourceGetType(imageSource) as String?,
           let fileExtension = UTType(typeID)?.preferredFilenameExtension {
            return fileExtension
        }
        return "png"
    }

    private func prepareRootDirectory() throws {
        do {
            try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        } catch {
            throw StoreError.writeFailed(error.localizedDescription)
        }
    }

    private func writePendingScreenshot(_ pending: PendingShortcutScreenshot) throws {
        do {
            let data = try JSONEncoder().encode(pending)
            try data.write(to: metadataURL, options: [.atomic])
        } catch {
            throw StoreError.writeFailed(error.localizedDescription)
        }
    }

    private func readPendingScreenshot() throws -> PendingShortcutScreenshot? {
        guard fileManager.fileExists(atPath: metadataURL.path) else { return nil }
        do {
            let data = try Data(contentsOf: metadataURL)
            return try JSONDecoder().decode(PendingShortcutScreenshot.self, from: data)
        } catch {
            throw StoreError.readFailed(error.localizedDescription)
        }
    }

    private func removePendingScreenshot(_ pending: PendingShortcutScreenshot) throws {
        try? deleteImage(at: imageURL(for: pending))
        try removePendingMetadata()
    }

    private func removePendingMetadata() throws {
        guard fileManager.fileExists(atPath: metadataURL.path) else { return }
        try fileManager.removeItem(at: metadataURL)
    }

    private func isExpired(_ pending: PendingShortcutScreenshot, now: Date) -> Bool {
        now.timeIntervalSince(pending.createdAt) > Self.staleScreenshotInterval
    }

    private var metadataURL: URL {
        rootDirectory.appendingPathComponent(metadataFilename, isDirectory: false)
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
