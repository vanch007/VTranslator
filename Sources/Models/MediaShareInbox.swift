import Foundation

public struct MediaShareInboxItem: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let filename: String
    public let originalFilename: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        filename: String,
        originalFilename: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.filename = filename
        self.originalFilename = originalFilename
        self.createdAt = createdAt
    }
}

public enum MediaShareInbox {
    public static let defaultAppGroupID = "group.com.vanch.VTranslator"
    public static var appGroupID: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "VTAppGroupIdentifier") as? String,
           !configured.isEmpty,
           !configured.contains("$(") {
            return configured
        }
        return defaultAppGroupID
    }
    public static let directoryName = "MediaShareInbox"

    public static func directoryURL(fileManager: FileManager = .default) throws -> URL {
        guard let container = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        ) else {
            throw MediaShareInboxError.unavailable
        }
        let directory = container.appendingPathComponent(directoryName, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    public static func receive(
        fileURL: URL,
        fileManager: FileManager = .default
    ) throws -> MediaShareInboxItem {
        let directory = try directoryURL(fileManager: fileManager)
        let ext = fileURL.pathExtension.isEmpty ? "media" : fileURL.pathExtension
        let item = MediaShareInboxItem(
            filename: "\(UUID().uuidString).\(ext)",
            originalFilename: fileURL.lastPathComponent
        )
        let destination = directory.appendingPathComponent(item.filename)
        try fileManager.copyItem(at: fileURL, to: destination)
        let manifestURL = directory
            .appendingPathComponent(item.id.uuidString)
            .appendingPathExtension("json")
        let data = try JSONEncoder().encode(item)
        try data.write(to: manifestURL, options: .atomic)
        return item
    }

    public static func pendingItems(
        fileManager: FileManager = .default
    ) throws -> [MediaShareInboxItem] {
        let directory = try directoryURL(fileManager: fileManager)
        return try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter { $0.pathExtension == "json" }
        .compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(MediaShareInboxItem.self, from: data)
        }
        .sorted { $0.createdAt < $1.createdAt }
    }

    public static func mediaURL(
        for item: MediaShareInboxItem,
        fileManager: FileManager = .default
    ) throws -> URL {
        try directoryURL(fileManager: fileManager).appendingPathComponent(item.filename)
    }

    public static func remove(
        _ item: MediaShareInboxItem,
        fileManager: FileManager = .default
    ) throws {
        let directory = try directoryURL(fileManager: fileManager)
        let mediaURL = directory.appendingPathComponent(item.filename)
        let manifestURL = directory
            .appendingPathComponent(item.id.uuidString)
            .appendingPathExtension("json")
        if fileManager.fileExists(atPath: mediaURL.path) {
            try fileManager.removeItem(at: mediaURL)
        }
        if fileManager.fileExists(atPath: manifestURL.path) {
            try fileManager.removeItem(at: manifestURL)
        }
    }
}

public enum MediaShareInboxError: LocalizedError {
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            return "The shared media inbox is unavailable."
        }
    }
}
