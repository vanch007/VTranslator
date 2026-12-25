import Foundation

#if canImport(AppIntents) && os(iOS)
import AppIntents

@available(iOS 17.0, *)
public struct TranslateScreenshotIntent: AppIntent {
    public static var title: LocalizedStringResource = "Translate Screenshot in VTranslator"
    public static var description = IntentDescription(
        "Translate a screenshot with VTranslator and show translations on top of the image."
    )
    public static var openAppWhenRun: Bool { true }

    @available(iOS 26.0, *)
    public static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(
        title: "Screenshot",
        description: "The screenshot image from Shortcuts.",
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    public var screenshot: IntentFile

    public init() {}

    public func perform() async throws -> some IntentResult {
        _ = try Self.save(screenshot, intentStartedAt: Date())
        return .result(dialog: "Opening VTranslator")
    }

    @discardableResult
    public static func save(
        _ screenshot: IntentFile,
        intentStartedAt: Date? = nil,
        store: ShortcutScreenshotStore = ShortcutScreenshotStore()
    ) throws -> PendingShortcutScreenshot {
        try store.savePendingImage(
            data: screenshot.data,
            suggestedFilename: screenshot.filename,
            contentType: screenshot.type,
            trace: ShortcutScreenshotTrace(intentStartedAt: intentStartedAt)
        )
    }
}

@available(iOS 17.0, *)
public struct VTranslatorAppShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: TranslateScreenshotIntent(),
            phrases: [
                "Translate screenshot with \(.applicationName)",
                "Translate this screenshot in \(.applicationName)",
                "\(.applicationName) screenshot translate"
            ],
            shortTitle: "Translate Screenshot",
            systemImageName: "camera.viewfinder"
        )

        AppShortcut(
            intent: TranslateClipboardIntent(),
            phrases: [
                "Translate clipboard with \(.applicationName)",
                "Translate copied text with \(.applicationName)",
                "Start Copy Island in \(.applicationName)"
            ],
            shortTitle: "Translate Clipboard",
            systemImageName: "doc.on.clipboard"
        )
    }

    public static var shortcutTileColor: ShortcutTileColor { .lightBlue }
}
#endif
