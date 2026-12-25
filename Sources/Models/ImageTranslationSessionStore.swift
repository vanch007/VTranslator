import Foundation
import UIKit
import Combine

public final class ImageTranslationSessionStore: ObservableObject {
    public static let shared = ImageTranslationSessionStore()

    @Published public var selectedImage: UIImage?
    @Published public var selectedImageSize: CGSize = .zero
    @Published public var overlays: [ImageTranslationOverlay] = []
    @Published public var recognizedCount: Int = 0
    @Published public var sourceCode: String?
    @Published public var targetCode: String?
    @Published public var isReadingMode: Bool = false
    @Published public var lastSavedAt: Date?

    public init() {}

    public func save(
        image: UIImage?,
        size: CGSize,
        overlays: [ImageTranslationOverlay],
        recognizedCount: Int,
        source: String,
        target: String,
        isReadingMode: Bool
    ) {
        self.selectedImage = image
        self.selectedImageSize = size
        self.overlays = overlays
        self.recognizedCount = recognizedCount
        self.sourceCode = source
        self.targetCode = target
        self.isReadingMode = isReadingMode
        self.lastSavedAt = Date()
    }

    public func clear() {
        self.selectedImage = nil
        self.selectedImageSize = .zero
        self.overlays = []
        self.recognizedCount = 0
        self.sourceCode = nil
        self.targetCode = nil
        self.isReadingMode = false
        self.lastSavedAt = nil
    }
}
