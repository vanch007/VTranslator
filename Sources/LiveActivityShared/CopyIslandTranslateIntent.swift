import Foundation

#if canImport(ActivityKit) && canImport(AppIntents) && os(iOS)
import ActivityKit
import AppIntents

#if !VTRANSLATOR_WIDGET_EXTENSION
import UIKit
#endif

@available(iOS 17.0, *)
public struct TranslateClipboardIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Translate Clipboard"
    public static var description = IntentDescription("Translate copied text and show the result in Copy Island.")
    public static var openAppWhenRun: Bool { false }

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.foreground(.dynamic), .background] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        #if VTRANSLATOR_WIDGET_EXTENSION
        return .result()
        #else
        await CopyIslandIntentRunner.translateClipboard()
        return .result()
        #endif
    }
}

@available(iOS 17.0, *)
public struct EndCopyIslandIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "End Copy Island"
    public static var description = IntentDescription("End the active Copy Island live activity.")
    public static var openAppWhenRun: Bool { false }

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.background] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        for activity in Activity<CopyIslandActionPanelActivityAttributes>.activities {
            await activity.end(
                ActivityContent(state: .init(status: .ended), staleDate: nil),
                dismissalPolicy: .immediate
            )
        }
        for activity in Activity<CopyIslandActivityAttributes>.activities {
            await activity.end(
                ActivityContent(state: .init(status: .ended), staleDate: nil),
                dismissalPolicy: .immediate
            )
        }
        return .result()
    }
}

@available(iOS 18.0, *)
public struct OpenFaceToFaceIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Face-to-Face"
    public static var description = IntentDescription("Open VTranslator face-to-face translation.")
    public static var openAppWhenRun: Bool { true }

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.foreground(.immediate)] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.faceToFaceURL)
        return .result(opensIntent: OpenURLIntent(VTranslatorRouteLink.faceToFaceURL))
    }
}

@available(iOS 18.0, *)
public struct OpenCopyIslandClipboardIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Translate Clipboard"
    public static var description = IntentDescription("Open VTranslator and translate copied text.")
    public static var openAppWhenRun: Bool { true }

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.foreground(.immediate)] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        VTranslatorPendingDeepLinkStore.save(CopyIslandDeepLink.translateURL)
        return .result(opensIntent: OpenURLIntent(CopyIslandDeepLink.translateURL))
    }
}

@available(iOS 18.0, *)
public struct OpenTextTranslationIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Text Translation"
    public static var description = IntentDescription("Open VTranslator text translation.")
    public static var openAppWhenRun: Bool { true }

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.foreground(.immediate)] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.textTranslationURL())
        return .result(opensIntent: OpenURLIntent(VTranslatorRouteLink.textTranslationURL()))
    }
}

@available(iOS 18.0, *)
public struct OpenImageTranslationIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Image Translation"
    public static var description = IntentDescription("Open VTranslator image translation.")
    public static var openAppWhenRun: Bool { true }

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.foreground(.immediate)] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.imageTranslationURL)
        return .result(opensIntent: OpenURLIntent(VTranslatorRouteLink.imageTranslationURL))
    }
}

@available(iOS 18.0, *)
public struct OpenLiveTranslationIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Live Translation"
    public static var description = IntentDescription("Open VTranslator live translation.")
    public static var openAppWhenRun: Bool { true }

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { [.foreground(.immediate)] }

    public init() {}

    public func perform() async throws -> some IntentResult {
        VTranslatorPendingDeepLinkStore.save(VTranslatorRouteLink.liveTranslateURL)
        return .result(opensIntent: OpenURLIntent(VTranslatorRouteLink.liveTranslateURL))
    }
}

#if !VTRANSLATOR_WIDGET_EXTENSION
@MainActor
private enum CopyIslandIntentRunner {
    static func translateClipboard() async {
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            await updateActivity(
                .init(
                    status: .failed,
                    errorMessage: "Clipboard is empty or paste permission was denied."
                )
            )
            return
        }

        await updateActivity(
            .init(
                status: .translating
            )
        )

        let settings = AppSettings()
        let modelManager = ModelManager()
        let pipeline = TranslationPipeline(modelManager: modelManager, settings: settings)
        let languageSelection = CopyIslandLanguageResolver.selectChineseTargetLanguages(
            for: text,
            primary: settings.primaryLanguage,
            partner: settings.partnerLanguage,
            includeLowQuality: settings.snapshot.enableLowQualityLanguages
        )

        do {
            let result = try await pipeline.translateText(
                text,
                source: languageSelection.source,
                target: languageSelection.target
            )
            TranslationHistoryStore.shared.append(result: result, mode: .copyIsland)
            await updateActivity(
                .init(
                    status: .done,
                    sourceLanguage: result.sourceLanguage.code,
                    targetLanguage: result.targetLanguage.code
                )
            )
        } catch {
            await updateActivity(
                .init(
                    status: .failed,
                    errorMessage: error.localizedDescription
                )
            )
        }
    }

    private static func updateActivity(_ state: CopyIslandActivityAttributes.ContentState) async {
        for activity in Activity<CopyIslandActionPanelActivityAttributes>.activities {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
        for activity in Activity<CopyIslandActivityAttributes>.activities {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }
}
#endif
#endif
