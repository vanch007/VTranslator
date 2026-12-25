import Foundation

#if os(iOS)
import UIKit
#endif

public enum VTranslatorShortcutItemKind: String {
    case pasteTranslateTarget = "paste_translate_target"
    case pasteTranslateBridge = "paste_translate_bridge"
    case textTranslation = "text_translation"
    case imageTranslation = "image_translation"
}

public enum VTranslatorShortcutItemsController {
    private static let itemTypePrefix = "com.vanch.V-Translator.shortcut"

    #if os(iOS)
    @MainActor
    public static func refresh(using settings: AppSettings) {
        let target = settings.partnerLanguage
        let bridge = settings.textTranslationBridgeLanguage
        let primaryItems = [
            shortcutItem(
                kind: .pasteTranslateTarget,
                title: "Paste and Translate",
                subtitle: target.menuTitle,
                systemImageName: "doc.on.clipboard",
                userInfo: [
                    "target": target.code as NSString,
                    "bridge": bridge.code as NSString
                ]
            ),
            shortcutItem(
                kind: .pasteTranslateBridge,
                title: "Paste and Translate",
                subtitle: bridge.menuTitle,
                systemImageName: "doc.on.clipboard.fill",
                userInfo: [
                    "target": target.code as NSString,
                    "bridge": bridge.code as NSString
                ]
            ),
            shortcutItem(
                kind: .textTranslation,
                title: "Text Translation",
                subtitle: nil,
                systemImageName: "text.bubble",
                userInfo: nil
            ),
            shortcutItem(
                kind: .imageTranslation,
                title: "Image Translation",
                subtitle: nil,
                systemImageName: "camera.viewfinder",
                userInfo: nil
            )
        ]

        UIApplication.shared.shortcutItems = deduplicated(primaryItems)
    }

    @MainActor
    public static func handle(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        guard let kind = VTranslatorShortcutItemKind(rawValue: shortcutItem.type.removingShortcutPrefix()) else {
            return false
        }

        switch kind {
        case .pasteTranslateTarget, .pasteTranslateBridge:
            let target = shortcutItem.userInfo?["target"] as? NSString as String?
            let bridge = shortcutItem.userInfo?["bridge"] as? NSString as String?
            VTranslatorLaunchRouter.shared.presentTextTranslation(
                TextTranslationLaunchContext(
                    targetCode: target,
                    bridgeCode: bridge,
                    shouldSeedFromClipboard: true,
                    shouldAutoTranslate: true
                )
            )
        case .textTranslation:
            VTranslatorLaunchRouter.shared.presentTextTranslation(
                TextTranslationLaunchContext(shouldSeedFromClipboard: true)
            )
        case .imageTranslation:
            VTranslatorLaunchRouter.shared.presentImageTranslation()
        }

        return true
    }

    private static func shortcutItem(
        kind: VTranslatorShortcutItemKind,
        title: String,
        subtitle: String?,
        systemImageName: String,
        userInfo: [String: NSSecureCoding]?
    ) -> UIApplicationShortcutItem {
        UIApplicationShortcutItem(
            type: itemTypePrefix + "." + kind.rawValue,
            localizedTitle: title,
            localizedSubtitle: subtitle,
            icon: UIApplicationShortcutIcon(systemImageName: systemImageName),
            userInfo: userInfo
        )
    }

    private static func deduplicated(_ items: [UIApplicationShortcutItem]) -> [UIApplicationShortcutItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.type).inserted }
    }
    #endif
}

extension String {
    func removingShortcutPrefix() -> String {
        guard let range = range(of: ".shortcut.") else { return self }
        return String(self[range.upperBound...])
    }
}
