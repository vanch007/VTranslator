import Foundation

public struct TextTranslationLaunchContext: Identifiable, Equatable, Hashable {
    public let id: UUID
    public var sourceCode: String?
    public var targetCode: String?
    public var bridgeCode: String?
    public var shouldSeedFromClipboard: Bool
    public var shouldAutoTranslate: Bool

    public init(
        id: UUID = UUID(),
        sourceCode: String? = nil,
        targetCode: String? = nil,
        bridgeCode: String? = nil,
        shouldSeedFromClipboard: Bool = false,
        shouldAutoTranslate: Bool = false
    ) {
        self.id = id
        self.sourceCode = sourceCode
        self.targetCode = targetCode
        self.bridgeCode = bridgeCode
        self.shouldSeedFromClipboard = shouldSeedFromClipboard
        self.shouldAutoTranslate = shouldAutoTranslate
    }
}

public enum VTranslatorLaunchRouteKind: Equatable, Hashable {
    case textTranslation(TextTranslationLaunchContext)
    case imageTranslation
    case liveTranslate
    case faceToFace
    case mediaTranscription
    case conversation
}

public struct VTranslatorLaunchRoute: Identifiable, Equatable {
    public let id: UUID
    public let kind: VTranslatorLaunchRouteKind

    public init(id: UUID = UUID(), kind: VTranslatorLaunchRouteKind) {
        self.id = id
        self.kind = kind
    }
}

@MainActor
public final class VTranslatorLaunchRouter: ObservableObject {
    public static let shared = VTranslatorLaunchRouter()

    @Published public var activeRoute: VTranslatorLaunchRoute?

    public func presentTextTranslation(_ context: TextTranslationLaunchContext) {
        activeRoute = VTranslatorLaunchRoute(kind: .textTranslation(context))
    }

    public func presentImageTranslation() {
        activeRoute = VTranslatorLaunchRoute(kind: .imageTranslation)
    }

    public func presentLiveTranslate() {
        activeRoute = VTranslatorLaunchRoute(kind: .liveTranslate)
    }

    public func presentFaceToFace() {
        activeRoute = VTranslatorLaunchRoute(kind: .faceToFace)
    }

    public func presentMediaTranscription() {
        activeRoute = VTranslatorLaunchRoute(kind: .mediaTranscription)
    }

    public func presentConversation() {
        activeRoute = VTranslatorLaunchRoute(kind: .conversation)
    }

    public func clear() {
        activeRoute = nil
    }

    public func handle(url: URL) -> Bool {
        guard let link = VTranslatorRouteLink.parse(url) else { return false }
        switch link {
        case let .textTranslation(targetCode, bridgeCode):
            presentTextTranslation(
                TextTranslationLaunchContext(
                    targetCode: targetCode,
                    bridgeCode: bridgeCode,
                    shouldSeedFromClipboard: false,
                    shouldAutoTranslate: false
                )
            )
        case let .pasteTranslation(targetCode, bridgeCode):
            presentTextTranslation(
                TextTranslationLaunchContext(
                    targetCode: targetCode,
                    bridgeCode: bridgeCode,
                    shouldSeedFromClipboard: true,
                    shouldAutoTranslate: true
                )
            )
        case .imageTranslation:
            presentImageTranslation()
        case .liveTranslate:
            presentLiveTranslate()
        case .faceToFace:
            presentFaceToFace()
        case .mediaTranscription:
            presentMediaTranscription()
        }
        return true
    }
}
