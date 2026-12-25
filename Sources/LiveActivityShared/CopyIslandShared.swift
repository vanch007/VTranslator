import Foundation

#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

public enum CopyIslandStatus: String, Codable, Hashable {
    case received
    case translating
    case done
    case failed
    case ended

    public var title: String {
        switch self {
        case .received:
            return "Ready"
        case .translating:
            return "Translating"
        case .done:
            return "Translated"
        case .failed:
            return "Needs attention"
        case .ended:
            return "Ended"
        }
    }
}

public enum CopyIslandPreview {
    public static let maxPreviewCharacters = 90
    public static let maxExpandedCharacters = 220

    public static func truncate(_ text: String, limit: Int = maxPreviewCharacters) -> String {
        let normalized = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalized.count > limit else { return normalized }
        guard limit > 3 else { return String(normalized.prefix(max(0, limit))) }
        return String(normalized.prefix(limit - 3)) + "..."
    }
}

public enum CopyIslandDeepLink: Equatable {
    case translate
    case open
    case end

    public static let scheme = "vtranslator"
    public static let host = "copy-island"
    public static let translatePath = "/translate"
    public static let openPath = "/open"
    public static let endPath = "/end"

    public static var translateURL: URL {
        URL(string: "\(scheme)://\(host)\(translatePath)")!
    }

    public static var openURL: URL {
        URL(string: "\(scheme)://\(host)\(openPath)")!
    }

    public static var endURL: URL {
        URL(string: "\(scheme)://\(host)\(endPath)")!
    }

    public static func parse(_ url: URL) -> CopyIslandDeepLink? {
        guard url.scheme?.lowercased() == scheme,
              url.host?.lowercased() == host else {
            return nil
        }
        switch url.path {
        case translatePath:
            return .translate
        case openPath:
            return .open
        case endPath:
            return .end
        default:
            return nil
        }
    }
}

#if canImport(ActivityKit) && os(iOS)
public struct CopyIslandActivityAttributes: ActivityAttributes {
    public static let activityIDPrefix = "copy-island-v10"

    public struct ContentState: Codable, Hashable {
        public let status: CopyIslandStatus
        public let sourcePreview: String
        public let translatedPreview: String
        public let sourceLanguage: String
        public let targetLanguage: String
        public let errorMessage: String?

        public init(
            status: CopyIslandStatus,
            sourcePreview: String = "",
            translatedPreview: String = "",
            sourceLanguage: String = "",
            targetLanguage: String = "",
            errorMessage: String? = nil
        ) {
            self.status = status
            self.sourcePreview = CopyIslandPreview.truncate(sourcePreview)
            self.translatedPreview = CopyIslandPreview.truncate(translatedPreview)
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.errorMessage = errorMessage.map { CopyIslandPreview.truncate($0) }
        }

        public static var idle: Self {
            .init(
                status: .received,
                sourcePreview: "Face-to-face, Text, Image, and Live shortcuts are ready.",
                translatedPreview: "",
                sourceLanguage: "",
                targetLanguage: ""
            )
        }

        public var compactText: String {
            ""
        }

        public var languagePairText: String {
            guard !sourceLanguage.isEmpty, !targetLanguage.isEmpty else { return "" }
            return "\(sourceLanguage.uppercased())->\(targetLanguage.uppercased())"
        }

        public var expandedText: String {
            switch status {
            case .received:
                return "Action panel ready."
            case .translating:
                return "Translating clipboard..."
            case .done:
                return "Translation ready."
            case .failed:
                return errorMessage ?? "Open VTranslator to continue."
            case .ended:
                return "Copy Island ended."
            }
        }

        public var secondaryExpandedText: String {
            switch status {
            case .received:
                return "Use Face-to-face, Text, Image, or Live from this panel."
            case .translating:
                return "Open VTranslator to view the result when it is ready."
            case .done:
                return "Open the panel to view, copy, speak, or reply."
            case .failed:
                return "Open VTranslator to recover this translation."
            case .ended:
                return ""
            }
        }

        public var privacySafeStatusText: String {
            switch status {
            case .received:
                return "Face-to-face, Text, Image, and Live shortcuts are ready."
            case .translating:
                return "Working on the copied text."
            case .done:
                return "Result is ready in VTranslator."
            case .failed:
                return errorMessage ?? "Open VTranslator to continue."
            case .ended:
                return "Copy Island ended."
            }
        }
    }

    public let activityID: String

    public init(activityID: String) {
        self.activityID = activityID
    }
}

public struct CopyIslandActionPanelActivityAttributes: ActivityAttributes {
    public static let activityIDPrefix = "copy-island-action-panel-v10"
    public typealias ContentState = CopyIslandActivityAttributes.ContentState

    public let activityID: String

    public init(activityID: String) {
        self.activityID = activityID
    }
}
#else
public struct CopyIslandActivityAttributes {
    public static let activityIDPrefix = "copy-island-v10"

    public struct ContentState: Codable, Hashable {
        public let status: CopyIslandStatus
        public let sourcePreview: String
        public let translatedPreview: String
        public let sourceLanguage: String
        public let targetLanguage: String
        public let errorMessage: String?

        public init(
            status: CopyIslandStatus,
            sourcePreview: String = "",
            translatedPreview: String = "",
            sourceLanguage: String = "",
            targetLanguage: String = "",
            errorMessage: String? = nil
        ) {
            self.status = status
            self.sourcePreview = CopyIslandPreview.truncate(sourcePreview)
            self.translatedPreview = CopyIslandPreview.truncate(translatedPreview)
            self.sourceLanguage = sourceLanguage
            self.targetLanguage = targetLanguage
            self.errorMessage = errorMessage.map { CopyIslandPreview.truncate($0) }
        }

        public static var idle: Self {
            .init(status: .received, sourcePreview: "Face-to-face, Text, Image, and Live shortcuts are ready.")
        }

        public var compactText: String {
            ""
        }

        public var languagePairText: String {
            guard !sourceLanguage.isEmpty, !targetLanguage.isEmpty else { return "" }
            return "\(sourceLanguage.uppercased())->\(targetLanguage.uppercased())"
        }

        public var expandedText: String {
            switch status {
            case .received:
                return "Action panel ready."
            case .translating:
                return "Translating clipboard..."
            case .done:
                return "Translation ready."
            case .failed:
                return errorMessage ?? "Open VTranslator to continue."
            case .ended:
                return "Copy Island ended."
            default:
                return "Action panel ready."
            }
        }

        public var secondaryExpandedText: String {
            switch status {
            case .received:
                return "Use Face-to-face, Text, Image, or Live from this panel."
            case .translating:
                return "Open VTranslator to view the result when it is ready."
            case .done:
                return "Open the panel to view, copy, speak, or reply."
            case .failed:
                return "Open VTranslator to recover this translation."
            default:
                return ""
            }
        }

        public var privacySafeStatusText: String {
            switch status {
            case .received:
                return "Face-to-face, Text, Image, and Live shortcuts are ready."
            case .translating:
                return "Working on the copied text."
            case .done:
                return "Result is ready in VTranslator."
            case .failed:
                return errorMessage ?? "Open VTranslator to continue."
            case .ended:
                return "Copy Island ended."
            }
        }
    }

    public let activityID: String

    public init(activityID: String) {
        self.activityID = activityID
    }
}

public struct CopyIslandActionPanelActivityAttributes {
    public static let activityIDPrefix = "copy-island-action-panel-v10"
    public typealias ContentState = CopyIslandActivityAttributes.ContentState

    public let activityID: String

    public init(activityID: String) {
        self.activityID = activityID
    }
}
#endif
