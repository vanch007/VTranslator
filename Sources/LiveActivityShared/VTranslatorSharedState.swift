import Foundation

#if canImport(WidgetKit) && os(iOS)
import WidgetKit
#endif

public struct VTranslatorWidgetState: Codable, Equatable {
    public var primaryLanguageCode: String
    public var primaryLanguageName: String
    public var partnerLanguageCode: String
    public var partnerLanguageName: String
    public var bridgeLanguageCode: String
    public var bridgeLanguageName: String
    public var updatedAt: Date

    public init(
        primaryLanguageCode: String,
        primaryLanguageName: String,
        partnerLanguageCode: String,
        partnerLanguageName: String,
        bridgeLanguageCode: String,
        bridgeLanguageName: String,
        updatedAt: Date = Date()
    ) {
        self.primaryLanguageCode = primaryLanguageCode
        self.primaryLanguageName = primaryLanguageName
        self.partnerLanguageCode = partnerLanguageCode
        self.partnerLanguageName = partnerLanguageName
        self.bridgeLanguageCode = bridgeLanguageCode
        self.bridgeLanguageName = bridgeLanguageName
        self.updatedAt = updatedAt
    }

    public static let placeholder = VTranslatorWidgetState(
        primaryLanguageCode: "en",
        primaryLanguageName: "English",
        partnerLanguageCode: "zh",
        partnerLanguageName: "Chinese",
        bridgeLanguageCode: "en",
        bridgeLanguageName: "English"
    )
}

public enum VTranslatorWidgetSharedStore {
    public static let defaultAppGroupID = "group.com.vanch.VTranslator"
    public static var appGroupID: String {
        if let configured = Bundle.main.object(forInfoDictionaryKey: "VTAppGroupIdentifier") as? String,
           !configured.isEmpty,
           !configured.contains("$(") {
            return configured
        }
        return defaultAppGroupID
    }

    private static let stateKey = "VTranslator.WidgetState.v1"

    public static func load(defaults: UserDefaults? = nil) -> VTranslatorWidgetState? {
        let defaults = defaults ?? UserDefaults(suiteName: appGroupID)
        guard let defaults,
              let data = defaults.data(forKey: stateKey),
              let state = try? JSONDecoder().decode(VTranslatorWidgetState.self, from: data) else {
            return nil
        }
        return state
    }

    public static func save(_ state: VTranslatorWidgetState, defaults: UserDefaults? = nil) {
        let defaults = defaults ?? UserDefaults(suiteName: appGroupID)
        guard let defaults, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: stateKey)

        #if canImport(WidgetKit) && os(iOS)
        if Thread.isMainThread {
            WidgetCenter.shared.reloadAllTimelines()
        } else {
            DispatchQueue.main.async {
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        #endif
    }
}

public struct VTranslatorPendingDeepLink: Codable, Equatable {
    public let id: UUID
    public let urlString: String
    public let createdAt: Date

    public init(id: UUID = UUID(), url: URL, createdAt: Date = Date()) {
        self.id = id
        self.urlString = url.absoluteString
        self.createdAt = createdAt
    }

    public var url: URL? {
        URL(string: urlString)
    }
}

public enum VTranslatorPendingDeepLinkStore {
    public static let pendingDeepLinkDidChangeNotification = Notification.Name(
        "VTranslator.PendingDeepLinkDidChange"
    )

    private static let pendingURLKey = "VTranslator.PendingDeepLink.v1"
    private static let maxPendingAge: TimeInterval = 180

    public static func save(_ url: URL, defaults: UserDefaults? = nil, now: Date = Date()) {
        let defaults = defaults ?? UserDefaults(suiteName: VTranslatorWidgetSharedStore.appGroupID)
        guard let defaults,
              let data = try? JSONEncoder().encode(VTranslatorPendingDeepLink(url: url, createdAt: now)) else {
            return
        }
        defaults.set(data, forKey: pendingURLKey)
        NotificationCenter.default.post(name: pendingDeepLinkDidChangeNotification, object: nil)
    }

    public static func consume(defaults: UserDefaults? = nil, now: Date = Date()) -> URL? {
        let defaults = defaults ?? UserDefaults(suiteName: VTranslatorWidgetSharedStore.appGroupID)
        guard let defaults else { return nil }
        defer { defaults.removeObject(forKey: pendingURLKey) }
        guard let data = defaults.data(forKey: pendingURLKey),
              let pending = try? JSONDecoder().decode(VTranslatorPendingDeepLink.self, from: data),
              now.timeIntervalSince(pending.createdAt) <= maxPendingAge else {
            return nil
        }
        return pending.url
    }
}

public enum VTranslatorRouteLink: Equatable {
    case textTranslation(targetCode: String?, bridgeCode: String?)
    case pasteTranslation(targetCode: String?, bridgeCode: String?)
    case imageTranslation
    case liveTranslate
    case faceToFace
    case mediaTranscription

    public static let scheme = "vtranslator"

    private static let textTranslateHost = "text-translate"
    private static let pasteTranslateHost = "paste-translate"
    private static let imageHost = "image"
    private static let liveHost = "live"
    private static let faceToFaceHost = "face-to-face"
    private static let mediaTranscriptionHost = "media"

    public static func textTranslationURL(targetCode: String? = nil, bridgeCode: String? = nil) -> URL {
        makeURL(host: textTranslateHost, targetCode: targetCode, bridgeCode: bridgeCode)
    }

    public static func pasteTranslationURL(targetCode: String? = nil, bridgeCode: String? = nil) -> URL {
        makeURL(host: pasteTranslateHost, targetCode: targetCode, bridgeCode: bridgeCode)
    }

    public static var imageTranslationURL: URL {
        URL(string: "\(scheme)://\(imageHost)")!
    }

    public static var liveTranslateURL: URL {
        URL(string: "\(scheme)://\(liveHost)")!
    }

    public static var faceToFaceURL: URL {
        URL(string: "\(scheme)://\(faceToFaceHost)")!
    }

    public static var mediaTranscriptionURL: URL {
        URL(string: "\(scheme)://\(mediaTranscriptionHost)")!
    }

    public static func parse(_ url: URL) -> VTranslatorRouteLink? {
        guard url.scheme?.lowercased() == scheme,
              let host = url.host?.lowercased() else {
            return nil
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let targetCode = queryValue("target", in: components)
        let bridgeCode = queryValue("bridge", in: components)

        switch host {
        case textTranslateHost:
            return .textTranslation(targetCode: targetCode, bridgeCode: bridgeCode)
        case pasteTranslateHost:
            return .pasteTranslation(targetCode: targetCode, bridgeCode: bridgeCode)
        case imageHost:
            return .imageTranslation
        case liveHost:
            return .liveTranslate
        case faceToFaceHost:
            return .faceToFace
        case mediaTranscriptionHost:
            return .mediaTranscription
        default:
            return nil
        }
    }

    private static func makeURL(host: String, targetCode: String?, bridgeCode: String?) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        var queryItems: [URLQueryItem] = []
        if let targetCode, !targetCode.isEmpty {
            queryItems.append(URLQueryItem(name: "target", value: targetCode))
        }
        if let bridgeCode, !bridgeCode.isEmpty {
            queryItems.append(URLQueryItem(name: "bridge", value: bridgeCode))
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url!
    }

    private static func queryValue(_ name: String, in components: URLComponents?) -> String? {
        components?.queryItems?.first(where: { $0.name == name })?.value
    }
}
