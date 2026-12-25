import CoreGraphics
import Foundation

#if os(iOS)
import UIKit
#endif

public struct ScreenFrameStore {
    private let containerURL: URL
    private let fileManager: FileManager
    private let decoder: JSONDecoder

    public init?(
        containerURL: URL? = ScreenTranslatorShared.sharedContainerURL(),
        fileManager: FileManager = .default
    ) {
        guard let containerURL else { return nil }
        self.containerURL = containerURL
        self.fileManager = fileManager
        self.decoder = JSONDecoder()
    }

    public init(containerURL: URL, fileManager: FileManager = .default) {
        self.containerURL = containerURL
        self.fileManager = fileManager
        self.decoder = JSONDecoder()
    }

    public var sharedContainerURL: URL { containerURL }

    public func latestFrame() -> ScreenCaptureFrame? {
        let metadataURL = containerURL.appendingPathComponent(ScreenTranslatorShared.latestFrameMetadataFilename)
        guard let data = try? Data(contentsOf: metadataURL),
              let metadata = try? decoder.decode(ScreenCaptureFrameMetadata.self, from: data) else {
            return nil
        }

        let imageURL = containerURL.appendingPathComponent(metadata.jpegFilename)
        guard fileManager.fileExists(atPath: imageURL.path) else { return nil }

        return ScreenCaptureFrame(
            id: metadata.id,
            timestamp: metadata.timestamp,
            imageSize: CGSize(width: metadata.width, height: metadata.height),
            imageURL: imageURL
        )
    }

    public func loadImage(for frame: ScreenCaptureFrame) -> CGImage? {
        #if os(iOS)
        return UIImage(contentsOfFile: frame.imageURL.path)?.cgImage
        #else
        return nil
        #endif
    }

    public func broadcastStatus() -> ScreenBroadcastStatusSnapshot? {
        let statusURL = containerURL.appendingPathComponent(ScreenTranslatorShared.broadcastStatusFilename)
        guard let data = try? Data(contentsOf: statusURL) else { return nil }
        return try? decoder.decode(ScreenBroadcastStatusSnapshot.self, from: data)
    }

    public func latestOCRPayload() -> ScreenOCRPayload? {
        let ocrURL = containerURL.appendingPathComponent(ScreenTranslatorShared.latestOCRFilename)
        guard let data = try? Data(contentsOf: ocrURL) else { return nil }
        return try? decoder.decode(ScreenOCRPayload.self, from: data)
    }
}
