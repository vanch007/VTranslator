import Foundation

#if os(iOS)
import UIKit

final class VTranslatorAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        AudioRouteManager.configureDefaultAmbientSession()
        MediaBackgroundProcessingCoordinator.register()
        if let shortcutItem = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
            Task { @MainActor in
                VTranslatorLaunchRouter.shared.activeRoute = shortcutItem.makeLaunchRoute()
            }
        }
        return true
    }

    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(VTranslatorShortcutItemsController.handle(shortcutItem))
    }
}

private extension UIApplicationShortcutItem {
    func makeLaunchRoute() -> VTranslatorLaunchRoute? {
        guard let kind = VTranslatorShortcutItemKind(rawValue: type.removingShortcutPrefix()) else {
            return nil
        }
        switch kind {
        case .pasteTranslateTarget, .pasteTranslateBridge:
            let target = userInfo?["target"] as? String
            let bridge = userInfo?["bridge"] as? String
            return VTranslatorLaunchRoute(kind: .textTranslation(
                TextTranslationLaunchContext(
                    targetCode: target,
                    bridgeCode: bridge,
                    shouldSeedFromClipboard: true,
                    shouldAutoTranslate: true
                )
            ))
        case .textTranslation:
            return VTranslatorLaunchRoute(kind: .textTranslation(
                TextTranslationLaunchContext(shouldSeedFromClipboard: true, shouldAutoTranslate: true)
            ))
        case .imageTranslation:
            return VTranslatorLaunchRoute(kind: .imageTranslation)
        }
    }
}
#endif
