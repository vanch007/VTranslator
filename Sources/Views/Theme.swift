import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

public enum RTTheme {
    #if os(iOS)
    public static let background = Color(uiColor: .systemGroupedBackground)
    public static let groupedBackground = Color(uiColor: .secondarySystemGroupedBackground)
    public static let cardBackground = Color(uiColor: .systemBackground)
    public static let subtleBackground = Color(uiColor: .tertiarySystemGroupedBackground)
    public static let separator = Color(uiColor: .separator)
    public static let primaryText = Color(uiColor: .label)
    public static let secondaryText = Color(uiColor: .secondaryLabel)
    public static let tertiaryText = Color(uiColor: .tertiaryLabel)
    #elseif os(macOS)
    public static let background = Color(nsColor: .windowBackgroundColor)
    public static let groupedBackground = Color(nsColor: .controlBackgroundColor)
    public static let cardBackground = Color(nsColor: .textBackgroundColor)
    public static let subtleBackground = Color(nsColor: .controlBackgroundColor)
    public static let separator = Color(nsColor: .separatorColor)
    public static let primaryText = Color(nsColor: .labelColor)
    public static let secondaryText = Color(nsColor: .secondaryLabelColor)
    public static let tertiaryText = Color(nsColor: .tertiaryLabelColor)
    #endif
    public static let accent = Color.blue
    public static let success = Color.green
    public static let warning = Color.orange
    public static let danger = Color.red
    public static let glassCornerRadius: CGFloat = 18
    public static let compactCornerRadius: CGFloat = 12
    public static let controlCornerRadius: CGFloat = 14
    public static let minimumHitSize: CGFloat = 44
    public static let pagePadding: CGFloat = 20
    public static let sectionSpacing: CGFloat = 24
    public static let contentSpacing: CGFloat = 16
    public static let compactSpacing: CGFloat = 10

    public static let responsiveSpring = Animation.spring(response: 0.32, dampingFraction: 0.9)
    public static let momentumSpring = Animation.spring(response: 0.38, dampingFraction: 0.82)
    public static let reducedMotionAnimation = Animation.easeOut(duration: 0.18)
}

public struct RTAppBackground<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ZStack {
            RTTheme.background
                .ignoresSafeArea()

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RTTheme.background.ignoresSafeArea())
    }
}

public struct RTCard<Content: View>: View {
    private let content: Content
    private let padding: CGFloat

    public init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rtGlassSurface(cornerRadius: RTTheme.glassCornerRadius)
    }
}

public struct RTSectionSurface<Content: View>: View {
    private let content: Content
    private let padding: CGFloat
    private let tint: Color

    public init(
        padding: CGFloat = 16,
        tint: Color = .clear,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.tint = tint
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rtGlassSurface(tint: tint, cornerRadius: RTTheme.glassCornerRadius)
    }
}

public struct RTGlassToolbar<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rtGlassSurface(cornerRadius: RTTheme.glassCornerRadius)
    }
}

public struct RTGlassBottomBar<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rtGlassSurface(tint: RTTheme.accent.opacity(0.08), cornerRadius: 22)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
    }
}

public struct RTBottomBar<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private let content: Content
    private let dark: Bool

    public init(dark: Bool = false, @ViewBuilder content: () -> Content) {
        self.dark = dark
        self.content = content()
    }

    public var body: some View {
        content
            .padding(.horizontal, RTTheme.pagePadding)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .background {
                if reduceTransparency || contrast == .increased {
                    (dark ? Color.black : RTTheme.cardBackground)
                        .opacity(0.98)
                        .ignoresSafeArea(edges: .bottom)
                } else if dark {
                    Color.black.opacity(0.9)
                        .background(.ultraThinMaterial)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .ignoresSafeArea(edges: .bottom)
                }
            }
            .overlay(alignment: .top) {
                Rectangle()
                    .fill((dark ? Color.white : RTTheme.separator).opacity(0.12))
                    .frame(height: 0.5)
            }
    }
}

public struct RTStatusBadge: View {
    public enum Tone {
        case neutral
        case success
        case warning
        case danger
        case progress
    }

    let title: String
    let systemImage: String
    let tone: Tone

    public init(_ title: String, systemImage: String, tone: Tone = .neutral) {
        self.title = title
        self.systemImage = systemImage
        self.tone = tone
    }

    public var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.78)
            .truncationMode(.tail)
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }

    private var color: Color {
        switch tone {
        case .neutral:
            return RTTheme.secondaryText
        case .success:
            return RTTheme.success
        case .warning:
            return RTTheme.warning
        case .danger:
            return RTTheme.danger
        case .progress:
            return RTTheme.accent
        }
    }
}

public enum RTVisualState: Equatable {
    case idle
    case ready
    case active
    case loading
    case warning
    case error

    public var tone: RTStatusBadge.Tone {
        switch self {
        case .idle:
            return .neutral
        case .ready:
            return .success
        case .active, .loading:
            return .progress
        case .warning:
            return .warning
        case .error:
            return .danger
        }
    }

    public var color: Color {
        switch self {
        case .idle:
            return RTTheme.secondaryText
        case .ready:
            return RTTheme.success
        case .active, .loading:
            return RTTheme.accent
        case .warning:
            return RTTheme.warning
        case .error:
            return RTTheme.danger
        }
    }

    public var systemImage: String {
        switch self {
        case .idle:
            return "circle"
        case .ready:
            return "checkmark.circle.fill"
        case .active:
            return "waveform.circle.fill"
        case .loading:
            return "clock.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .error:
            return "xmark.circle.fill"
        }
    }
}

public struct RTProcessStage: Identifiable, Equatable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let state: RTVisualState

    public init(id: String, title: String, systemImage: String, state: RTVisualState) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.state = state
    }
}

public struct RTIconTile: View {
    private let title: String
    private let subtitle: String?
    private let kicker: String?
    private let systemImage: String
    private let tint: Color
    private let status: String?

    public init(
        title: String,
        subtitle: String? = nil,
        kicker: String? = nil,
        systemImage: String,
        tint: Color = RTTheme.accent,
        status: String? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.kicker = kicker
        self.systemImage = systemImage
        self.tint = tint
        self.status = status
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Image(systemName: systemImage)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(tint)
                    .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
                    .accessibilityHidden(true)

                Spacer(minLength: 8)

                if let status {
                    Text(status)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(tint.opacity(0.12))
                        .clipShape(Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                if let kicker {
                    Text(kicker)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                }

                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)

                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(RTTheme.secondaryText)
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
        .rtGlassSurface(tint: tint.opacity(0.08), interactive: true, cornerRadius: RTTheme.glassCornerRadius)
        .contentShape(RoundedRectangle(cornerRadius: RTTheme.glassCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

public struct RTVisualStatus: View {
    private let title: String
    private let subtitle: String?
    private let systemImage: String
    private let state: RTVisualState

    public init(title: String, subtitle: String? = nil, systemImage: String, state: RTVisualState) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.state = state
    }

    public var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(state.color)
                .frame(width: 34, height: 34)
                .background(state.color.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                    .lineLimit(1)

                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(RTTheme.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }
            }

            Spacer(minLength: 6)

            Image(systemName: state.systemImage)
                .font(.caption.weight(.bold))
                .foregroundStyle(state.color)
                .accessibilityHidden(true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background(RTTheme.subtleBackground)
        .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

public struct RTStageRail: View {
    private let stages: [RTProcessStage]

    public init(_ stages: [RTProcessStage]) {
        self.stages = stages
    }

    public var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                stageView(stage)

                if index < stages.count - 1 {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(RTTheme.tertiaryText)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func stageView(_ stage: RTProcessStage) -> some View {
        VStack(spacing: 7) {
            Image(systemName: stage.systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(stage.state.color)
                .frame(width: 38, height: 38)
                .background(stage.state.color.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
                .accessibilityHidden(true)

            Text(stage.title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(RTTheme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity)
    }
}

public struct RTActionIconButton: View {
    private let title: String
    private let systemImage: String
    private let tint: Color
    private let isProminent: Bool
    private let isLoading: Bool
    private let action: () -> Void

    public init(
        _ title: String,
        systemImage: String,
        tint: Color = RTTheme.accent,
        isProminent: Bool = false,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.isProminent = isProminent
        self.isLoading = isLoading
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                        .tint(isProminent ? .white : tint)
                } else {
                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.bold))
                }

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .foregroundStyle(isProminent ? .white : tint)
            .frame(maxWidth: .infinity, minHeight: RTTheme.minimumHitSize)
            .padding(.horizontal, 12)
            .rtGlassSurface(
                tint: isProminent ? tint.opacity(0.32) : tint.opacity(0.10),
                interactive: true,
                cornerRadius: 12
            )
        }
        .buttonStyle(RTPressableButtonStyle())
        .accessibilityLabel(title)
    }
}

public struct RTModelStatusRow: View {
    private let title: String
    private let subtitle: String
    private let systemImage: String
    private let state: ModelState
    private let detail: String?
    private let stateLabel: String?

    public init(title: String, subtitle: String, systemImage: String, state: ModelState, detail: String? = nil, stateLabel: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.state = state
        self.detail = detail
        self.stateLabel = stateLabel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: systemImage)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(stateColor)
                    .frame(width: 42, height: 42)
                    .background(stateColor.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: RTTheme.compactCornerRadius, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)

                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(RTTheme.secondaryText)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                RTStatusBadge(stateLabel ?? state.label, systemImage: state.badgeIcon, tone: state.badgeTone)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if let progress = state.progress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(RTTheme.accent)
            }

            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(RTTheme.tertiaryText)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var stateColor: Color {
        switch state {
        case .error:
            return RTTheme.danger
        default:
            return RTTheme.accent
        }
    }
}

public struct RTSectionTitle: View {
    let title: String
    let subtitle: String?

    public init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .foregroundStyle(RTTheme.primaryText)

            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(RTTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

public struct RTVoiceHoldButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressing = false
    @State private var isCancelling = false
    @State private var cancelFeedback = 0

    private let title: String
    private let releaseTitle: String
    private let slideToCancelTitle: String
    private let releaseToCancelTitle: String
    private let processingTitle: String
    private let isRecording: Bool
    private let isProcessing: Bool
    private let isEnabled: Bool
    private let showsGestureHint: Bool
    private let tint: Color
    private let onStart: () -> Void
    private let onCommit: () -> Void
    private let onCancel: () -> Void

    public init(
        _ title: String,
        releaseTitle: String,
        slideToCancelTitle: String,
        releaseToCancelTitle: String,
        processingTitle: String,
        isRecording: Bool,
        isProcessing: Bool,
        isEnabled: Bool = true,
        showsGestureHint: Bool = true,
        tint: Color = RTTheme.accent,
        onStart: @escaping () -> Void,
        onCommit: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.releaseTitle = releaseTitle
        self.slideToCancelTitle = slideToCancelTitle
        self.releaseToCancelTitle = releaseToCancelTitle
        self.processingTitle = processingTitle
        self.isRecording = isRecording
        self.isProcessing = isProcessing
        self.isEnabled = isEnabled
        self.showsGestureHint = showsGestureHint
        self.tint = tint
        self.onStart = onStart
        self.onCommit = onCommit
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(spacing: 8) {
            if showsGestureHint {
                Label(
                    isCancelling ? releaseToCancelTitle : slideToCancelTitle,
                    systemImage: isCancelling ? "xmark.circle.fill" : "arrow.up"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(isCancelling ? RTTheme.danger : RTTheme.secondaryText)
                .frame(height: 20)
                .opacity(isActive ? 1 : 0)
                .accessibilityHidden(true)
            }

            HStack(spacing: 10) {
                if isProcessing {
                    ProgressView()
                        .tint(foregroundColor)
                } else {
                    RTVoiceWaveform(isActive: isActive && !isCancelling)
                        .frame(width: 26, height: 22)
                }

                Text(buttonTitle)
                    .font(.headline.weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.72)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(foregroundColor)
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, 14)
            .background(surfaceColor)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.8)
            }
            .compositingGroup()
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: activeColor.opacity(isActive ? 0.24 : 0.08), radius: isActive ? 14 : 6, x: 0, y: 6)
            .scaleEffect(isActive ? 0.975 : 1)
        }
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.52)
        .animation(reduceMotion ? nil : RTTheme.responsiveSpring, value: isActive)
        .animation(reduceMotion ? nil : RTTheme.responsiveSpring, value: isCancelling)
        .highPriorityGesture(holdGesture)
        .allowsHitTesting(isEnabled && !isProcessing)
        .disabled(!isEnabled || isProcessing)
        .sensoryFeedback(.warning, trigger: cancelFeedback)
        #if os(iOS)
        .onAppear {
            RTVoiceHoldHaptics.shared.prepare()
        }
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(isRecording ? releaseTitle : slideToCancelTitle)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard isEnabled, !isProcessing else { return }
            if isRecording {
                onCommit()
            } else {
                onStart()
            }
        }
        .accessibilityAction(named: Text(releaseToCancelTitle)) {
            guard isRecording else { return }
            onCancel()
        }
    }

    private var isActive: Bool {
        isPressing || isRecording
    }

    private var activeColor: Color {
        isCancelling ? RTTheme.danger : tint
    }

    private var surfaceColor: Color {
        if isActive { return activeColor }
        return RTTheme.subtleBackground
    }

    private var borderColor: Color {
        isActive ? activeColor.opacity(0.75) : RTTheme.separator.opacity(0.65)
    }

    private var foregroundColor: Color {
        isActive ? .white : RTTheme.primaryText
    }

    private var buttonTitle: String {
        if isProcessing { return processingTitle }
        if isCancelling { return releaseToCancelTitle }
        if isActive { return releaseTitle }
        return title
    }

    private var accessibilityValue: String {
        if isProcessing { return processingTitle }
        if isCancelling { return releaseToCancelTitle }
        return isActive ? releaseTitle : title
    }

    private var holdGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard isEnabled, !isProcessing else { return }
                if !isPressing {
                    isPressing = true
                    #if os(iOS)
                    RTVoiceHoldHaptics.shared.impact()
                    #endif
                    onStart()
                }

                let shouldCancel = value.translation.height < -64
                guard shouldCancel != isCancelling else { return }
                isCancelling = shouldCancel
                if shouldCancel { cancelFeedback += 1 }
            }
            .onEnded { _ in
                guard isPressing else { return }
                let shouldCancel = isCancelling
                isPressing = false
                isCancelling = false
                if shouldCancel {
                    onCancel()
                } else {
                    onCommit()
                }
            }
    }
}

#if os(iOS)
@MainActor
private final class RTVoiceHoldHaptics {
    static let shared = RTVoiceHoldHaptics()

    private let generator = UIImpactFeedbackGenerator(style: .medium)

    func prepare() {
        generator.prepare()
    }

    func impact() {
        generator.impactOccurred(intensity: 0.9)
        generator.prepare()
    }
}
#endif

private struct RTVoiceWaveform: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isActive: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isActive || reduceMotion)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate * 7
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0..<5, id: \.self) { index in
                    Capsule()
                        .frame(width: 3, height: barHeight(index: index, phase: phase))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }

    private func barHeight(index: Int, phase: Double) -> CGFloat {
        guard isActive, !reduceMotion else { return index.isMultiple(of: 2) ? 10 : 16 }
        let wave = (sin(phase + Double(index) * 0.9) + 1) / 2
        return 7 + CGFloat(wave) * 15
    }
}

public struct RTPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .rtGlassSurface(
                tint: RTTheme.accent.opacity(configuration.isPressed ? 0.24 : 0.34),
                interactive: true,
                cornerRadius: 14
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(reduceMotion ? nil : RTTheme.responsiveSpring, value: configuration.isPressed)
    }
}

public struct RTSecondaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(RTTheme.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .rtGlassSurface(
                tint: RTTheme.accent.opacity(configuration.isPressed ? 0.16 : 0.08),
                interactive: true,
                cornerRadius: 12
            )
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(reduceMotion ? nil : RTTheme.responsiveSpring, value: configuration.isPressed)
    }
}

public struct RTPressableButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(reduceMotion ? nil : RTTheme.responsiveSpring, value: configuration.isPressed)
    }
}

public struct RTIconButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let tint: Color
    private let isProminent: Bool

    public init(tint: Color = RTTheme.accent, isProminent: Bool = false) {
        self.tint = tint
        self.isProminent = isProminent
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isProminent ? .white : tint)
            .frame(width: RTTheme.minimumHitSize, height: RTTheme.minimumHitSize)
            .rtGlassSurface(
                tint: tint.opacity(isProminent ? 0.3 : 0.08),
                interactive: true,
                cornerRadius: RTTheme.compactCornerRadius
            )
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(reduceMotion ? nil : RTTheme.responsiveSpring, value: configuration.isPressed)
    }
}

public struct RTEmptyState: View {
    let systemImage: String
    let title: String
    let message: String

    public init(systemImage: String, title: String, message: String) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
    }

    public var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(RTTheme.secondaryText)

            Text(title)
                .font(.headline)
                .foregroundStyle(RTTheme.primaryText)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(RTTheme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

extension ModelState {
    public var label: String {
        switch self {
        case .unloaded:
            return "Pending"
        case .downloading(let progress, _):
            return "\(Int(progress * 100))%"
        case .loading:
            return "Loading"
        case .ready:
            return "Ready"
        case .error:
            return "Error"
        }
    }

    public var badgeTone: RTStatusBadge.Tone {
        switch self {
        case .ready:
            return .success
        case .downloading, .loading:
            return .progress
        case .error:
            return .danger
        case .unloaded:
            return .neutral
        }
    }

    public var badgeIcon: String {
        switch self {
        case .ready:
            return "checkmark.circle.fill"
        case .downloading:
            return "arrow.down.circle.fill"
        case .loading:
            return "clock.fill"
        case .error:
            return "exclamationmark.triangle.fill"
        case .unloaded:
            return "circle"
        }
    }

    public var progress: Double? {
        if case .downloading(let progress, _) = self {
            return progress
        }
        return nil
    }

    public var detail: String {
        switch self {
        case .unloaded:
            return "Waiting to prepare local files"
        case .downloading(_, let speed):
            return String(format: "Downloading at %.1f MB/s", speed)
        case .loading:
            return "Preparing local runtime"
        case .ready:
            return "Available offline"
        case .error(let message):
            return message
        }
    }
}

extension View {
    public func rtGlassSurface(
        tint: Color = Color.clear,
        interactive: Bool = false,
        cornerRadius: CGFloat = 16
    ) -> some View {
        modifier(
            RTGlassSurfaceModifier(
                tint: tint,
                interactive: interactive,
                cornerRadius: cornerRadius
            )
        )
    }

    public func appCard(padding: CGFloat = 16) -> some View {
        RTCard(padding: padding) {
            self
        }
    }

    public func appListRowBackground() -> some View {
        self
            .listRowBackground(RTTheme.cardBackground)
            .listRowSeparatorTint(RTTheme.separator)
    }
}

private struct RTGlassSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    let tint: Color
    let interactive: Bool
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if reduceTransparency || contrast == .increased {
            content
                .background(RTTheme.cardBackground.opacity(0.98), in: shape)
                .overlay(
                    shape.stroke(
                        contrast == .increased ? RTTheme.primaryText.opacity(0.45) : RTTheme.separator,
                        lineWidth: contrast == .increased ? 1 : 0.5
                    )
                )
        } else {
            #if os(iOS)
            if #available(iOS 26.0, *) {
                if interactive {
                    content.glassEffect(.regular.tint(tint).interactive(), in: .rect(cornerRadius: cornerRadius))
                } else {
                    content.glassEffect(.regular.tint(tint), in: .rect(cornerRadius: cornerRadius))
                }
            } else {
                content
                    .background {
                        ZStack {
                            Rectangle().fill(.regularMaterial)
                            if tint != .clear {
                                Rectangle().fill(tint)
                            }
                        }
                    }
                    .clipShape(shape)
                    .overlay(shape.stroke(RTTheme.separator.opacity(0.32), lineWidth: 0.5))
            }
            #else
            content
                .background(RTTheme.cardBackground, in: shape)
                .overlay(shape.stroke(RTTheme.separator.opacity(0.45), lineWidth: 0.5))
            #endif
        }
    }
}
