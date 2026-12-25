import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct VTranslatorLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        CopyIslandActionPanelLiveActivityWidget()
        QuickTranslationActionsWidget()
    }
}

struct CopyIslandActionPanelLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CopyIslandActionPanelActivityAttributes.self) { context in
            CopyIslandLockScreenView(state: context.state)
                .copyIslandActivityBackground()
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    CopyIslandTranslateGlyph(size: 30, tint: copyIslandTint(for: context.state.status))
                }

                DynamicIslandExpandedRegion(.trailing) {
                    CopyIslandDynamicIslandEndControl()
                }

                DynamicIslandExpandedRegion(.bottom) {
                    CopyIslandDynamicIslandBody(state: context.state)
                }
            } compactLeading: {
                CopyIslandClipboardIslandControl(size: 24, tint: copyIslandTint(for: context.state.status))
            } compactTrailing: {
                EmptyView()
            } minimal: {
                CopyIslandClipboardIslandControl(size: 20, tint: copyIslandTint(for: context.state.status))
            }
            .keylineTint(copyIslandTint(for: context.state.status))
            .widgetURL(CopyIslandDeepLink.translateURL)
        }
    }
}

private struct CopyIslandClipboardIslandControl: View {
    let size: CGFloat
    let tint: Color

    var body: some View {
        if #available(iOSApplicationExtension 18.0, *) {
            Button(intent: OpenCopyIslandClipboardIntent()) {
                glyph
            }
            .buttonStyle(.plain)
            .tint(.white)
        } else {
            glyph
                .widgetURL(CopyIslandDeepLink.translateURL)
        }
    }

    private var glyph: some View {
        CopyIslandTranslateGlyph(size: size, tint: tint)
    }
}

private struct CopyIslandTranslateGlyph: View {
    let size: CGFloat
    let tint: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(.white.opacity(0.10))
                .frame(width: size, height: size)

            RoundedRectangle(cornerRadius: size * 0.20, style: .continuous)
                .fill(Color(red: 0.06, green: 0.48, blue: 0.96))
                .frame(width: size * 0.58, height: size * 0.42)
                .overlay(alignment: .bottomLeading) {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: size * 0.13, weight: .bold))
                        .rotationEffect(.degrees(35))
                        .offset(x: size * 0.12, y: size * 0.08)
                        .foregroundStyle(Color(red: 0.06, green: 0.48, blue: 0.96))
                }
                .overlay {
                    Text("A")
                        .font(.system(size: size * 0.29, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                }
                .offset(x: -size * 0.12, y: -size * 0.08)

            RoundedRectangle(cornerRadius: size * 0.20, style: .continuous)
                .fill(Color(red: 0.10, green: 0.70, blue: 0.88))
                .frame(width: size * 0.58, height: size * 0.42)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: size * 0.13, weight: .bold))
                        .rotationEffect(.degrees(-35))
                        .offset(x: -size * 0.12, y: size * 0.08)
                        .foregroundStyle(Color(red: 0.10, green: 0.70, blue: 0.88))
                }
                .overlay {
                    Text("文")
                        .font(.system(size: size * 0.26, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                }
                .offset(x: size * 0.12, y: size * 0.08)
        }
        .frame(width: size, height: size)
        .shadow(color: tint.opacity(0.30), radius: 3, y: 1)
        .accessibilityLabel(Text("VTranslator"))
    }
}

private func copyIslandIconName(for status: CopyIslandStatus) -> String {
    switch status {
    case .received:
        return "person.2.fill"
    case .translating:
        return "arrow.triangle.2.circlepath"
    case .done:
        return "checkmark.circle.fill"
    case .failed:
        return "exclamationmark.triangle.fill"
    case .ended:
        return "xmark.circle"
    }
}

private func copyIslandTint(for status: CopyIslandStatus) -> Color {
    switch status {
    case .received:
        return .blue
    case .translating:
        return .cyan
    case .done:
        return .green
    case .failed:
        return .orange
    case .ended:
        return .secondary
    }
}

struct QuickTranslationActionsWidget: Widget {
    private let family = WidgetFamily.systemMedium

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuickTranslationActionsWidget", provider: Provider()) { entry in
            QuickTranslationActionsWidgetView(entry: entry)
        }
        .configurationDisplayName("VTranslator")
        .description("Quick translation actions and language shortcuts.")
        .supportedFamilies([family])
    }

    private struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> QuickTranslationEntry {
            QuickTranslationEntry(state: VTranslatorWidgetSharedStore.load() ?? .placeholder)
        }

        func getSnapshot(in context: Context, completion: @escaping (QuickTranslationEntry) -> Void) {
            completion(QuickTranslationEntry(state: VTranslatorWidgetSharedStore.load() ?? .placeholder))
        }

        func getTimeline(in context: Context, completion: @escaping (Timeline<QuickTranslationEntry>) -> Void) {
            let state = VTranslatorWidgetSharedStore.load() ?? .placeholder
            completion(Timeline(entries: [QuickTranslationEntry(state: state)], policy: .after(Date().addingTimeInterval(900))))
        }
    }
}

private struct QuickTranslationEntry: TimelineEntry {
    let date: Date = Date()
    let state: VTranslatorWidgetState

    static let placeholder = QuickTranslationEntry(
        state: VTranslatorWidgetState(
            primaryLanguageCode: "en",
            primaryLanguageName: "English",
            partnerLanguageCode: "zh",
            partnerLanguageName: "Chinese",
            bridgeLanguageCode: "en",
            bridgeLanguageName: "English"
        )
    )
}

private struct QuickTranslationActionsWidgetView: View {
    let entry: QuickTranslationEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text("VTranslator")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)

                Text("\(entry.state.primaryLanguageName) → \(entry.state.partnerLanguageName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            CopyIslandGlassGroup(spacing: 8) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    quickAction(
                        "Face-to-face",
                        systemImage: "mic.and.signal.meter.fill",
                        destination: VTranslatorRouteLink.faceToFaceURL
                    )
                    quickAction(
                        "Text",
                        systemImage: "text.bubble",
                        destination: VTranslatorRouteLink.textTranslationURL(
                            targetCode: entry.state.partnerLanguageCode,
                            bridgeCode: entry.state.bridgeLanguageCode
                        )
                    )
                    quickAction("Image", systemImage: "camera.viewfinder", destination: VTranslatorRouteLink.imageTranslationURL)
                    quickAction("Live", systemImage: "waveform.and.person.filled", destination: VTranslatorRouteLink.liveTranslateURL)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background {
            CopyIslandWidgetContainerBackground()
        }
        .containerBackground(for: .widget) {
            Color.clear
        }
        .widgetURL(
            VTranslatorRouteLink.faceToFaceURL
        )
    }

    private func quickAction(_ title: String, systemImage: String, destination: URL) -> some View {
        Link(destination: destination) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 18, alignment: .center)
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .quickActionWidgetSurface(cornerRadius: 10)
        }
        .accessibilityLabel(Text(title))
    }
}

private struct CopyIslandWidgetContainerBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            fallbackBackground
        } else if #available(iOSApplicationExtension 26.0, *) {
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.001))
                    .glassEffect(.regular.tint(Color.white.opacity(0.12)), in: .rect(cornerRadius: 24))

                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.035))

                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(.white.opacity(0.18), lineWidth: 0.8)
            }
        } else {
            fallbackBackground
        }
    }

    private var fallbackBackground: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous)
            .fill(Color.white.opacity(0.12))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(.white.opacity(0.18), lineWidth: 0.8)
            )
    }
}

struct CopyIslandLockScreenView: View {
    let state: CopyIslandActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: iconName)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.92), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Copy Island")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(headerDetail)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }

                Spacer(minLength: 8)

                CopyIslandEndControl()
            }

            CopyIslandNotificationActionGrid()

            if state.status != .received {
                Text(primaryText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .copyIslandActivityContainer(tint: tint)
        .padding(4)
    }

    private var primaryText: String {
        switch state.status {
        case .received:
            return "Face-to-face / Text / Image / Live ready."
        default:
            return state.privacySafeStatusText
        }
    }

    private var headerDetail: String {
        let statusText = state.status.title
        guard !state.languagePairText.isEmpty else { return statusText }
        return "\(statusText) · \(state.languagePairText)"
    }

    private var iconName: String {
        switch state.status {
        case .received:
            return "person.2.fill"
        case .translating:
            return "arrow.triangle.2.circlepath"
        case .done:
            return "checkmark.circle.fill"
        case .failed:
            return "exclamationmark.triangle.fill"
        case .ended:
            return "xmark.circle"
        }
    }

    private var tint: Color {
        switch state.status {
        case .received:
            return .blue
        case .translating:
            return .cyan
        case .done:
            return .green
        case .failed:
            return .orange
        case .ended:
            return .secondary
        }
    }
}

private struct CopyIslandDynamicIslandBody: View {
    let state: CopyIslandActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 7) {
            ForEach(CopyIslandDynamicIslandAction.allCases, id: \.self) { action in
                CopyIslandDynamicIslandActionControl(action: action, tint: tint)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 54)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 0.7)
        )
    }

    private var tint: Color {
        switch state.status {
        case .received:
            return .blue
        case .translating:
            return .cyan
        case .done:
            return .green
        case .failed:
            return .orange
        case .ended:
            return .secondary
        }
    }
}

private enum CopyIslandDynamicIslandAction: CaseIterable {
    case faceToFace
    case text
    case image
    case live

    var shortTitle: String {
        switch self {
        case .faceToFace:
            return "Face"
        case .text:
            return "Text"
        case .image:
            return "Image"
        case .live:
            return "Live"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .faceToFace:
            return "Open face-to-face translation"
        case .text:
            return "Open text translation"
        case .image:
            return "Open image translation"
        case .live:
            return "Open live translation"
        }
    }

    var systemImage: String {
        switch self {
        case .faceToFace:
            return "mic.and.signal.meter.fill"
        case .text:
            return "text.bubble.fill"
        case .image:
            return "camera.viewfinder"
        case .live:
            return "waveform.and.person.filled"
        }
    }

    var destinationURL: URL {
        switch self {
        case .faceToFace:
            return VTranslatorRouteLink.faceToFaceURL
        case .text:
            return VTranslatorRouteLink.textTranslationURL()
        case .image:
            return VTranslatorRouteLink.imageTranslationURL
        case .live:
            return VTranslatorRouteLink.liveTranslateURL
        }
    }
}

private struct CopyIslandDynamicIslandActionControl: View {
    let action: CopyIslandDynamicIslandAction
    let tint: Color

    var body: some View {
        if #available(iOSApplicationExtension 18.0, *) {
            intentButton
        } else {
            Link(destination: action.destinationURL) {
                label
            }
            .buttonStyle(.plain)
        }
    }

    @available(iOSApplicationExtension 18.0, *)
    @ViewBuilder
    private var intentButton: some View {
        switch action {
        case .faceToFace:
            Button(intent: OpenFaceToFaceIntent()) {
                label
            }
            .buttonStyle(.plain)
            .tint(.white)
        case .text:
            Button(intent: OpenTextTranslationIntent()) {
                label
            }
            .buttonStyle(.plain)
            .tint(.white)
        case .image:
            Button(intent: OpenImageTranslationIntent()) {
                label
            }
            .buttonStyle(.plain)
            .tint(.white)
        case .live:
            Button(intent: OpenLiveTranslationIntent()) {
                label
            }
            .buttonStyle(.plain)
            .tint(.white)
        }
    }

    private var label: some View {
        VStack(spacing: 3) {
            Image(systemName: action.systemImage)
                .font(.system(size: 13, weight: .semibold))
                .frame(height: 14)

            Text(action.shortTitle)
                .font(.caption2.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .copyIslandDynamicIslandActionLabel(tint: .white.opacity(0.88))
        .accessibilityLabel(Text(action.accessibilityTitle))
    }
}

private struct CopyIslandQuickActions: View {
    let tint: Color
    var isCompact = false

    var body: some View {
        HStack(spacing: isCompact ? 6 : 8) {
            CopyIslandActionControl(
                action: .faceToFace,
                tint: tint,
                isProminent: true,
                isCompact: isCompact
            )

            CopyIslandActionControl(
                action: .text,
                tint: .white.opacity(0.82),
                isProminent: false,
                isCompact: isCompact
            )

            CopyIslandActionControl(
                action: .image,
                tint: .white.opacity(0.82),
                isProminent: false,
                isCompact: isCompact
            )

            CopyIslandActionControl(
                action: .live,
                tint: .white.opacity(0.82),
                isProminent: false,
                isCompact: isCompact
            )
        }
        .frame(maxWidth: .infinity)
    }
}

private struct CopyIslandNotificationActionGrid: View {
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                notificationAction(.faceToFace)
                notificationAction(.text)
            }

            HStack(spacing: 8) {
                notificationAction(.image)
                notificationAction(.live)
            }
        }
    }

    private func notificationAction(_ action: CopyIslandPanelAction) -> some View {
        Link(destination: action.destinationURL) {
            HStack(spacing: 8) {
                Image(systemName: action.systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 18, alignment: .center)

                Text(action.shortTitle)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .copyIslandNotificationActionLabel(tint: .white.opacity(0.88))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(action.accessibilityTitle))
    }
}

private enum CopyIslandPanelAction: CaseIterable {
    case faceToFace
    case text
    case image
    case live

    var shortTitle: String {
        switch self {
        case .faceToFace:
            return "Face"
        case .text:
            return "Text"
        case .image:
            return "Image"
        case .live:
            return "Live"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .faceToFace:
            return "Open face-to-face translation"
        case .text:
            return "Open text translation"
        case .image:
            return "Open image translation"
        case .live:
            return "Open live translation"
        }
    }

    var systemImage: String {
        switch self {
        case .faceToFace:
            return "mic.and.signal.meter.fill"
        case .text:
            return "text.bubble.fill"
        case .image:
            return "camera.viewfinder"
        case .live:
            return "waveform.and.person.filled"
        }
    }

    var destinationURL: URL {
        switch self {
        case .faceToFace:
            return VTranslatorRouteLink.faceToFaceURL
        case .text:
            return VTranslatorRouteLink.textTranslationURL()
        case .image:
            return VTranslatorRouteLink.imageTranslationURL
        case .live:
            return VTranslatorRouteLink.liveTranslateURL
        }
    }
}

private struct CopyIslandActionControl: View {
    let action: CopyIslandPanelAction
    let tint: Color
    let isProminent: Bool
    let isCompact: Bool

    var body: some View {
        Link(destination: action.destinationURL) {
            label
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(action.accessibilityTitle))
    }

    private var label: some View {
        VStack(spacing: isCompact ? 3 : 4) {
            Image(systemName: action.systemImage)
                .font(.system(size: isCompact ? 12 : 15, weight: .semibold))
                .frame(height: isCompact ? 12 : 15)

            Text(action.shortTitle)
                .font((isCompact ? Font.caption2 : Font.caption).weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.66)
        }
        .copyIslandActionLabel(tint: tint, isProminent: isProminent, isCompact: isCompact)
    }
}

private struct CopyIslandDynamicIslandEndControl: View {
    var body: some View {
        if #available(iOSApplicationExtension 17.0, *) {
            Button(intent: EndCopyIslandIntent()) {
                label
            }
            .buttonStyle(.plain)
        } else {
            Link(destination: CopyIslandDeepLink.endURL) {
                label
            }
            .buttonStyle(.plain)
        }
    }

    private var label: some View {
        Image(systemName: "xmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(.white.opacity(0.82))
            .frame(width: 30, height: 30)
            .background(.white.opacity(0.10), in: Circle())
            .accessibilityLabel(Text("End Copy Island"))
    }
}

private struct CopyIslandEndControl: View {
    var body: some View {
        Link(destination: CopyIslandDeepLink.endURL) {
            label
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("End Copy Island"))
    }

    private var label: some View {
        Image(systemName: "xmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(.white.opacity(0.82))
            .frame(width: 30, height: 30)
            .background {
                CopyIslandGlassButtonBackground(
                    tint: .red.opacity(0.18),
                    interactive: true,
                    cornerRadius: 15
                )
            }
    }
}

private struct CopyIslandGlassButtonBackground: View {
    let tint: Color
    let interactive: Bool
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            fallbackBackground
        } else if #available(iOSApplicationExtension 26.0, *) {
            ZStack {
                if interactive {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(tint.opacity(0.001))
                        .glassEffect(.regular.tint(tint).interactive(), in: .rect(cornerRadius: cornerRadius))
                } else {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(tint.opacity(0.001))
                        .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
                }

                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(.white.opacity(0.18), lineWidth: 0.6)
            }
        } else {
            fallbackBackground
        }
    }

    private var fallbackBackground: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(tint.opacity(interactive ? 0.22 : 0.14))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(.white.opacity(0.18), lineWidth: 0.6)
            )
    }
}

private struct CopyIslandGlassGroup<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    init(spacing: CGFloat, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(iOSApplicationExtension 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

private struct CopyIslandActivityContainerModifier: ViewModifier {
    let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOSApplicationExtension 26.0, *), !reduceTransparency {
            content
        } else {
            content
                .background(
                    tint.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                )
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(.white.opacity(0.24), lineWidth: 0.8)
                )
        }
    }
}

private struct CopyIslandGlassSurfaceModifier: ViewModifier {
    let tint: Color
    let interactive: Bool
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Color(red: 0.10, green: 0.10, blue: 0.11).opacity(0.96),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(tint.opacity(0.55), lineWidth: 0.8)
                )
        } else if #available(iOSApplicationExtension 26.0, *) {
            if interactive {
                content
                    .glassEffect(.regular.tint(tint).interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                content
                    .glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            content
                .background(
                    tint.opacity(interactive ? 0.22 : 0.14),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(.white.opacity(0.16), lineWidth: 0.5)
                )
        }
    }
}

private struct QuickActionWidgetSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool {
        colorScheme == .dark
    }

    private var foreground: Color {
        isDark ? .white : Color(red: 0.08, green: 0.10, blue: 0.15)
    }

    private var lightAccent: Color {
        Color(red: 0.08, green: 0.36, blue: 0.96)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        content
            .foregroundStyle(foreground)
            .background {
                background
            }
    }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if isDark {
            CopyIslandGlassButtonBackground(
                tint: .white.opacity(0.14),
                interactive: true,
                cornerRadius: cornerRadius
            )
        } else if reduceTransparency {
            shape
                .fill(lightAccent.opacity(0.12))
                .overlay(
                    shape.stroke(Color.black.opacity(0.10), lineWidth: 0.7)
                )
        } else if #available(iOSApplicationExtension 26.0, *) {
            ZStack {
                shape
                    .fill(lightAccent.opacity(0.001))
                    .glassEffect(.regular.tint(lightAccent.opacity(0.18)).interactive(), in: .rect(cornerRadius: cornerRadius))

                shape
                    .fill(lightAccent.opacity(0.09))

                shape
                    .stroke(Color.black.opacity(0.10), lineWidth: 0.7)
            }
        } else {
            shape
                .fill(lightAccent.opacity(0.12))
                .background(.ultraThinMaterial, in: shape)
                .overlay(
                    shape.stroke(Color.black.opacity(0.10), lineWidth: 0.7)
                )
        }
    }
}

private extension View {
    func quickActionWidgetSurface(cornerRadius: CGFloat) -> some View {
        modifier(QuickActionWidgetSurfaceModifier(cornerRadius: cornerRadius))
    }

    @ViewBuilder
    func copyIslandActivityBackground() -> some View {
        if #available(iOSApplicationExtension 26.0, *) {
            self.activityBackgroundTint(Color.clear)
        } else {
            self.activityBackgroundTint(Color.white.opacity(0.06))
        }
    }

    func copyIslandActivityContainer(tint: Color) -> some View {
        modifier(CopyIslandActivityContainerModifier(tint: tint))
    }

    func copyIslandGlassSurface(
        tint: Color,
        interactive: Bool,
        cornerRadius: CGFloat
    ) -> some View {
        modifier(
            CopyIslandGlassSurfaceModifier(
                tint: tint,
                interactive: interactive,
                cornerRadius: cornerRadius
            )
        )
    }

    func copyIslandGlassCapsule(tint: Color) -> some View {
        self
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .copyIslandGlassSurface(tint: tint, interactive: false, cornerRadius: 999)
    }

    func copyIslandCompactGlass(tint: Color) -> some View {
        self
            .frame(width: 22, height: 22)
            .copyIslandGlassSurface(tint: tint, interactive: false, cornerRadius: 11)
    }

    func copyIslandActionLabel(tint: Color, isProminent: Bool, isCompact: Bool) -> some View {
        self
            .foregroundStyle(isProminent ? .white : tint)
            .frame(maxWidth: .infinity, minHeight: isCompact ? 30 : 44)
            .padding(.horizontal, isCompact ? 5 : 7)
            .background {
                CopyIslandGlassButtonBackground(
                    tint: isProminent ? tint.opacity(0.34) : tint.opacity(0.12),
                    interactive: true,
                    cornerRadius: isCompact ? 10 : 13
                )
            }
    }

    func copyIslandDynamicIslandActionLabel(tint: Color) -> some View {
        self
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 42)
            .padding(.horizontal, 4)
            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(.white.opacity(0.14), lineWidth: 0.6)
            )
    }

    func copyIslandNotificationActionLabel(tint: Color) -> some View {
        self
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                CopyIslandGlassButtonBackground(
                    tint: .white.opacity(0.14),
                    interactive: true,
                    cornerRadius: 12
                )
            }
    }
}
