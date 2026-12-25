import SwiftUI

public enum HomeModeSection: String, Equatable {
    case primary
    case quick
    case specialized
}

public enum HomeModeProminence: String, Equatable {
    case hero
    case regular
}

public enum HomeModeTile: String, CaseIterable, Identifiable, Equatable {
    case faceToFace = "face_to_face"
    case liveTranslate = "live_translate"
    case conversation
    case text
    case image = "image_translation"
    case copyIsland = "copy_island"
    case mediaTranscription = "media_transcription"

    public var id: String { rawValue }

    public static let visible: [HomeModeTile] = [
        .liveTranslate,
        .text,
        .image,
        .copyIsland,
        .mediaTranscription,
        .faceToFace,
        .conversation
    ]

    public static let primary: [HomeModeTile] = [.liveTranslate]
    public static let quick: [HomeModeTile] = [.text, .faceToFace, .image]
    public static let specialized: [HomeModeTile] = [.mediaTranscription, .conversation, .copyIsland]

    public var section: HomeModeSection {
        switch self {
        case .liveTranslate:
            return .primary
        case .text, .image, .faceToFace:
            return .quick
        case .mediaTranscription, .conversation, .copyIsland:
            return .specialized
        }
    }

    public var prominence: HomeModeProminence {
        self == .liveTranslate ? .hero : .regular
    }
}

public struct HomeModeUsage: Codable, Equatable {
    public let modeID: String
    public var lastUsedAt: Date
    public var useCount: Int

    public init(modeID: String, lastUsedAt: Date, useCount: Int) {
        self.modeID = modeID
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
    }
}

public final class HomeModeUsageStore: ObservableObject {
    @Published public private(set) var usageByMode: [String: HomeModeUsage]

    private let defaults: UserDefaults
    private let storageKey: String

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = "VTranslator.HomeModeUsage.v1"
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        if let data = defaults.data(forKey: storageKey),
           let usage = try? JSONDecoder().decode([String: HomeModeUsage].self, from: data) {
            usageByMode = usage
        } else {
            usageByMode = [:]
        }
    }

    public func record(_ tile: HomeModeTile, at date: Date = Date()) {
        var usage = usageByMode[tile.rawValue] ?? HomeModeUsage(modeID: tile.rawValue, lastUsedAt: date, useCount: 0)
        usage.lastUsedAt = date
        usage.useCount += 1
        usageByMode[tile.rawValue] = usage
        persist()
    }

    public func recommendedTiles(
        from tiles: [HomeModeTile] = HomeModeTile.visible,
        limit: Int = 2
    ) -> [HomeModeTile] {
        let defaultOrder: [HomeModeTile] = [.image, .copyIsland, .liveTranslate, .text, .mediaTranscription, .faceToFace, .conversation]
        let defaultRank = Dictionary(uniqueKeysWithValues: defaultOrder.enumerated().map { ($0.element, $0.offset) })
        let ranked = tiles.sorted { lhs, rhs in
            let leftUsage = usageByMode[lhs.rawValue]
            let rightUsage = usageByMode[rhs.rawValue]
            switch (leftUsage, rightUsage) {
            case let (left?, right?):
                if left.lastUsedAt != right.lastUsedAt {
                    return left.lastUsedAt > right.lastUsedAt
                }
                if left.useCount != right.useCount {
                    return left.useCount > right.useCount
                }
                return (defaultRank[lhs] ?? Int.max) < (defaultRank[rhs] ?? Int.max)
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                return (defaultRank[lhs] ?? Int.max) < (defaultRank[rhs] ?? Int.max)
            }
        }
        return Array(ranked.prefix(limit))
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(usageByMode) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

public struct MainView: View {
    @ObservedObject var modelManager: ModelManager
    @ObservedObject var settings: AppSettings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var nearbyConversationService = NearbyConversationService()
    @StateObject private var copyIsland: CopyIslandTranslationCoordinator
    @StateObject private var voiceReplyController: VoiceReplyController
    @StateObject private var homeUsageStore: HomeModeUsageStore
    @StateObject private var mediaJobStore = MediaTranscriptionJobStore()
    @State private var showSettings = false
    @State private var launchPath = NavigationPath()
    @State private var lastRoutedLaunchID: UUID?
    @EnvironmentObject private var launchRouter: VTranslatorLaunchRouter

    private var ui: AppUIText {
        settings.uiText
    }

    public init(modelManager: ModelManager, settings: AppSettings) {
        self.modelManager = modelManager
        self.settings = settings
        _copyIsland = StateObject(
            wrappedValue: CopyIslandTranslationCoordinator(modelManager: modelManager, settings: settings)
        )
        _voiceReplyController = StateObject(
            wrappedValue: VoiceReplyController(modelManager: modelManager, settings: settings)
        )
        _homeUsageStore = StateObject(wrappedValue: HomeModeUsageStore())
    }

    public var body: some View {
        NavigationStack(path: launchPathBinding) {
            RTAppBackground {
                ScrollView {
                    VStack(alignment: .leading, spacing: RTTheme.sectionSpacing) {
                        languagePairCard
                        resumeRecentTaskCard
                        primaryExperience
                        quickActions
                        specializedModes
                    }
                    .padding(.horizontal, RTTheme.pagePadding)
                    .padding(.vertical, 16)
                    .padding(.bottom, 24)
                    .frame(maxWidth: horizontalSizeClass == .regular ? 1080 : .infinity)
                    .frame(maxWidth: .infinity)
                }
            }
            .navigationTitle("VTranslator")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel(ui.settings)
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(modelManager: modelManager, settings: settings)
            }
            .navigationDestination(for: VTranslatorLaunchRouteKind.self) { kind in
                switch kind {
                case let .textTranslation(context):
                    TextTranslationView(modelManager: modelManager, settings: settings, launchContext: context)
                case .imageTranslation:
                    ImageTranslationView(modelManager: modelManager, settings: settings)
                case .liveTranslate:
                    LiveTranslateView(modelManager: modelManager, settings: settings)
                case .faceToFace:
                    WalkieTalkieView(modelManager: modelManager, settings: settings)
                case .mediaTranscription:
                    MediaTranscriptionView(modelManager: modelManager, settings: settings)
                case .conversation:
                    ConversationView(modelManager: modelManager, settings: settings, service: nearbyConversationService)
                }
            }
            .navigationDestination(for: TranslationHistoryRoute.self) { _ in
                TranslationHistoryView(settings: settings)
            }
            .onAppear {
                AudioRouteManager.deactivateSession(notifyOthers: true)
                copyIsland.ensureActivityIfEnabled()
                if scenePhase == .active {
                    copyIsland.resumePendingExternalClipboardTranslationIfNeeded()
                    consumePendingDeepLinkIfNeeded()
                }
                syncLaunchRouteIfNeeded()
            }
            .onChange(of: settings.snapshot) { _, _ in
                copyIsland.ensureActivityIfEnabled()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    copyIsland.dismissPasteWindow()
                    lastRoutedLaunchID = nil
                    launchRouter.clear()
                    voiceReplyController.cancelRecording()
                    AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
                } else if phase == .active {
                    AudioRouteManager.deactivateSession(notifyOthers: true)
                    copyIsland.ensureActivityIfEnabled()
                    copyIsland.resumePendingExternalClipboardTranslationIfNeeded()
                    consumePendingDeepLinkIfNeeded()
                    syncLaunchRouteIfNeeded()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                copyIsland.dismissPasteWindow()
                lastRoutedLaunchID = nil
                launchRouter.clear()
                voiceReplyController.cancelRecording()
                AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
            }
            .onReceive(launchRouter.objectWillChange) { _ in
                syncLaunchRouteIfNeeded()
            }
            .onOpenURL { url in
                handleExternalURL(url)
            }
            .onReceive(NotificationCenter.default.publisher(for: VTranslatorPendingDeepLinkStore.pendingDeepLinkDidChangeNotification)) { _ in
                guard scenePhase == .active else { return }
                consumePendingDeepLinkIfNeeded()
            }
            .overlay(alignment: .bottom) {
                if copyIsland.isPasteWindowPresented {
                    ZStack(alignment: .bottom) {
                        Color.black.opacity(0.18)
                            .ignoresSafeArea()
                            .onTapGesture {
                                copyIsland.dismissPasteWindow()
                            }

                        CopyIslandPasteWindowView(
                            isProcessing: copyIsland.isProcessing,
                            record: copyIsland.presentedRecord,
                            errorMessage: copyIsland.alert?.message,
                            onDismiss: { copyIsland.dismissPasteWindow() },
                            onRetry: { copyIsland.translateClipboard() },
                            onCopy: {
                                if let record = copyIsland.presentedRecord {
                                    copyIsland.copyTranslation(record)
                                }
                            },
                            onSpeak: {
                                if let record = copyIsland.presentedRecord {
                                    copyIsland.speak(record)
                                }
                            },
                            voiceReplyController: voiceReplyController,
                            settings: settings,
                            onEndIsland: { copyIsland.endIsland() }
                        )
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: copyIsland.isPasteWindowPresented)
            .alert(item: $copyIsland.alert) { alert in
                Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    dismissButton: .default(Text(ui.ok))
                )
            }
        }
    }

    private var languagePairCard: some View {
        RTSectionSurface(padding: 10, tint: RTTheme.accent.opacity(0.04)) {
            HStack(spacing: 10) {
                languageMenuPill(
                    title: ui.partner,
                    systemImage: "person.2.fill",
                    tint: RTTheme.success,
                    code: Binding(
                        get: { settings.snapshot.partnerLanguageCode },
                        set: { settings.snapshot.partnerLanguageCode = $0 }
                    )
                )

                Button {
                    settings.swapPrimaryAndPartnerLanguages()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.headline.weight(.bold))
                }
                .buttonStyle(RTIconButtonStyle(tint: RTTheme.accent, isProminent: true))
                .accessibilityLabel(ui.swapLanguages)

                languageMenuPill(
                    title: ui.you,
                    systemImage: "person.crop.circle.fill",
                    tint: RTTheme.accent,
                    code: Binding(
                        get: { settings.snapshot.primaryLanguageCode },
                        set: { settings.snapshot.primaryLanguageCode = $0 }
                    )
                )
            }
        }
    }

    private var primaryExperience: some View {
        NavigationLink(value: VTranslatorLaunchRouteKind.liveTranslate) {
            primaryExperienceLabel
        }
        .simultaneousGesture(TapGesture().onEnded {
            recordUsage(.liveTranslate)
        })
        .buttonStyle(RTPressableButtonStyle())
        .accessibilityElement(children: .combine)
    }

    private var primaryExperienceLabel: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(Color.teal)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 5) {
                        Text(ui.liveTranslate)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(RTTheme.primaryText)

                        Text(ui.liveTranslateSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(RTTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Image(systemName: "arrow.up.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.teal)
                        .frame(width: 32, height: 32)
                        .background(Color.teal.opacity(0.12))
                        .clipShape(Circle())
                }

                HStack(spacing: 8) {
                    RTStatusBadge(ui.realTime, systemImage: "waveform", tone: .progress)
                    RTStatusBadge(ui.headphones, systemImage: "headphones", tone: .neutral)
                    if let readinessWarning {
                        RTStatusBadge(readinessWarning, systemImage: "exclamationmark.triangle.fill", tone: .warning)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .rtGlassSurface(tint: Color.teal.opacity(0.12), interactive: true, cornerRadius: 18)
    }

    private var quickActions: some View {
        VStack(alignment: .leading, spacing: 12) {
            RTSectionTitle(settings.snapshot.appLanguageCode == "zh" ? "常用工具" : "Quick Tools")

            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(minimum: 0), spacing: 10),
                    count: dynamicTypeSize.isAccessibilitySize ? 1 : 3
                ),
                spacing: 10
            ) {
                ForEach(HomeModeTile.quick) { tile in
                    compactModeTile(tile)
                }
            }
        }
    }

    @ViewBuilder
    private var resumeRecentTaskCard: some View {
        if let job = mediaJobStore.jobs.first(where: { !$0.stage.isTerminal }) {
            NavigationLink(value: VTranslatorLaunchRouteKind.mediaTranscription) {
                HStack(spacing: 12) {
                    Image(systemName: job.mediaType == .video ? "video.badge.waveform" : "waveform.badge.magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(RTTheme.accent)
                        .frame(width: 40, height: 40)
                        .background(RTTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(settings.snapshot.appLanguageCode == "zh" ? "继续处理媒体" : "Resume Media Task")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RTTheme.primaryText)
                        Text("(job.displayName) • (job.stage.title)")
                            .font(.caption)
                            .foregroundStyle(RTTheme.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
                .padding(12)
                .rtGlassSurface(tint: RTTheme.accent.opacity(0.06), interactive: true, cornerRadius: 14)
            }
            .buttonStyle(RTPressableButtonStyle())
        }
    }

    private var specializedModes: some View {
        VStack(alignment: .leading, spacing: 12) {
            RTSectionTitle(ui.allFeatures)

            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 12),
                    count: horizontalSizeClass == .regular ? 2 : 1
                ),
                spacing: 12
            ) {
                ForEach(HomeModeTile.specialized) { tile in
                    modeRow(tile)
                }

                NavigationLink(value: TranslationHistoryRoute()) {
                    modeRowLabel(
                        title: ui.translationHistory,
                        subtitle: ui.translationHistorySubtitle,
                        systemImage: "clock.arrow.circlepath",
                        tint: .orange
                    )
                }
                .buttonStyle(RTPressableButtonStyle())
            }
        }
    }

    @ViewBuilder
    private func compactModeTile(_ tile: HomeModeTile) -> some View {
        switch tile {
        case .text:
            NavigationLink(value: VTranslatorLaunchRouteKind.textTranslation(TextTranslationLaunchContext())) {
                quickTileLabel(title: ui.textTranslation, subtitle: ui.typeOrPaste, systemImage: "text.bubble.fill", tint: .purple)
            }
            .simultaneousGesture(TapGesture().onEnded {
                recordUsage(tile)
            })
            .buttonStyle(RTPressableButtonStyle())
        case .image:
            NavigationLink(value: VTranslatorLaunchRouteKind.imageTranslation) {
                quickTileLabel(title: ui.imageTranslation, subtitle: ui.photo, systemImage: "camera.viewfinder", tint: .cyan)
            }
            .simultaneousGesture(TapGesture().onEnded {
                recordUsage(tile)
            })
            .buttonStyle(RTPressableButtonStyle())
        case .faceToFace:
            NavigationLink(value: VTranslatorLaunchRouteKind.faceToFace) {
                quickTileLabel(
                    title: ui.passOnePhoneMode,
                    subtitle: ui.onePhone,
                    systemImage: "mic.and.signal.meter.fill",
                    tint: .green
                )
            }
            .simultaneousGesture(TapGesture().onEnded {
                recordUsage(tile)
            })
            .buttonStyle(RTPressableButtonStyle())
        case .copyIsland:
            Button {
                recordUsage(tile)
                copyIsland.ensureActivityIfEnabled()
                copyIsland.showPasteWindowAndTranslate()
            } label: {
                quickTileLabel(
                    title: ui.clipboardTranslation,
                    subtitle: copyIsland.isProcessing ? ui.busy : ui.clipboard,
                    systemImage: "doc.on.clipboard.fill",
                    tint: .indigo
                )
            }
            .buttonStyle(RTPressableButtonStyle())
            .disabled(copyIsland.isProcessing)
        default:
            EmptyView()
        }
    }

    private func quickTileLabel(
        title: String,
        subtitle: String,
        systemImage: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(tint)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(RTTheme.primaryText)
                .lineLimit(2, reservesSpace: true)
                .minimumScaleFactor(0.82)
                .allowsTightening(true)

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(RTTheme.secondaryText)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 138, alignment: .leading)
        .rtGlassSurface(tint: tint.opacity(0.08), interactive: true, cornerRadius: 18)
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func modeRow(_ tile: HomeModeTile) -> some View {
        switch tile {
        case .mediaTranscription:
            Button {
                launchPath.append(VTranslatorLaunchRouteKind.mediaTranscription)
                recordUsage(tile)
            } label: {
                modeRowLabel(
                    title: "Media Transcription",
                    subtitle: "Transcribe audio or video with local subtitles",
                    systemImage: "waveform.badge.magnifyingglass",
                    tint: .teal
                )
            }
            .buttonStyle(RTPressableButtonStyle())
        case .conversation:
            NavigationLink(value: VTranslatorLaunchRouteKind.conversation) {
                modeRowLabel(title: ui.twoPhoneConversation, subtitle: ui.twoPhoneConversationSubtitle, systemImage: "person.2.wave.2.fill", tint: .blue)
            }
            .simultaneousGesture(TapGesture().onEnded {
                recordUsage(tile)
            })
            .buttonStyle(RTPressableButtonStyle())
        case .copyIsland:
            Button {
                recordUsage(tile)
                copyIsland.ensureActivityIfEnabled()
                copyIsland.showPasteWindowAndTranslate()
            } label: {
                modeRowLabel(
                    title: ui.clipboardTranslation,
                    subtitle: copyIsland.isProcessing ? ui.busy : ui.clipboardTranslationSubtitle,
                    systemImage: "doc.on.clipboard.fill",
                    tint: .indigo
                )
            }
            .buttonStyle(RTPressableButtonStyle())
            .disabled(copyIsland.isProcessing)
        default:
            EmptyView()
        }
    }

    private func modeRowLabel(title: String, subtitle: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .background(tint.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(RTTheme.primaryText)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(RTTheme.secondaryText)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(RTTheme.tertiaryText)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .rtGlassSurface(tint: tint.opacity(0.04), interactive: true, cornerRadius: 16)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func modeTile(_ tile: HomeModeTile) -> some View {
        switch tile {
        case .mediaTranscription:
                Button {
                    launchPath.append(VTranslatorLaunchRouteKind.mediaTranscription)
                    recordUsage(tile)
                } label: {
                    RTIconTile(
                        title: "Media Transcription",
                        subtitle: "Audio, video, and subtitles",
                        kicker: "Offline",
                        systemImage: "waveform.badge.magnifyingglass",
                        tint: .teal
                    )
                }
                .buttonStyle(RTPressableButtonStyle())

        case .faceToFace:
                NavigationLink {
                    WalkieTalkieView(modelManager: modelManager, settings: settings)
                } label: {
                    RTIconTile(
                        title: ui.passOnePhoneMode,
                        subtitle: ui.passOnePhoneModeSubtitle,
                        kicker: ui.onePhone,
                        systemImage: "mic.and.signal.meter.fill",
                        tint: .green
                    )
                }

        case .liveTranslate:
                NavigationLink {
                    LiveTranslateView(modelManager: modelManager, settings: settings)
                } label: {
                    RTIconTile(
                        title: ui.liveTranslate,
                        subtitle: ui.liveTranslateSubtitle,
                        kicker: ui.realTime,
                        systemImage: "waveform.circle.fill",
                        tint: .teal
                    )
                }

        case .conversation:
                NavigationLink {
                    ConversationView(modelManager: modelManager, settings: settings, service: nearbyConversationService)
                } label: {
                    RTIconTile(
                        title: ui.twoPhoneConversation,
                        subtitle: ui.twoPhoneConversationSubtitle,
                        kicker: ui.wifi,
                        systemImage: "person.2.wave.2.fill",
                        tint: .blue
                    )
                }

        case .text:
                NavigationLink {
                    TextTranslationView(modelManager: modelManager, settings: settings)
                } label: {
                    RTIconTile(
                        title: ui.textTranslation,
                        subtitle: ui.typeOrPaste,
                        kicker: ui.noAudio,
                        systemImage: "text.bubble.fill",
                        tint: .purple
                    )
                }

        case .image:
                NavigationLink {
                    ImageTranslationView(modelManager: modelManager, settings: settings)
                } label: {
                    RTIconTile(
                        title: ui.imageTranslation,
                        subtitle: ui.imageTranslationSubtitle,
                        kicker: ui.photo,
                        systemImage: "camera.viewfinder",
                        tint: .cyan
                    )
                }

        case .copyIsland:
                Button {
                    recordUsage(tile)
                    copyIsland.ensureActivityIfEnabled()
                    copyIsland.showPasteWindowAndTranslate()
                } label: {
                    RTIconTile(
                        title: ui.clipboardTranslation,
                        subtitle: copyIsland.activityController.isActive ? ui.ready : ui.clipboardTranslationSubtitle,
                        kicker: ui.clipboard,
                        systemImage: "doc.on.clipboard.fill",
                        tint: .indigo,
                        status: copyIsland.isProcessing ? ui.busy : nil
                    )
                }
                .buttonStyle(.plain)
                .disabled(copyIsland.isProcessing)
                .accessibilityLabel(ui.clipboardTranslation)
        }
    }

    private func recordUsage(_ tile: HomeModeTile) {
        homeUsageStore.record(tile)
    }

    private func syncLaunchRouteIfNeeded() {
        guard let route = launchRouter.activeRoute else { return }
        guard lastRoutedLaunchID != route.id else { return }
        lastRoutedLaunchID = route.id
        switch route.kind {
        case let .textTranslation(context):
            launchPath.append(VTranslatorLaunchRouteKind.textTranslation(context))
        case .imageTranslation:
            launchPath.append(VTranslatorLaunchRouteKind.imageTranslation)
        case .liveTranslate:
            launchPath.append(VTranslatorLaunchRouteKind.liveTranslate)
        case .faceToFace:
            launchPath.append(VTranslatorLaunchRouteKind.faceToFace)
        case .mediaTranscription:
            launchPath.append(VTranslatorLaunchRouteKind.mediaTranscription)
        case .conversation:
            launchPath.append(VTranslatorLaunchRouteKind.conversation)
        }
        launchRouter.clear()
    }

    private func consumePendingDeepLinkIfNeeded() {
        guard let url = VTranslatorPendingDeepLinkStore.consume() else { return }
        handleExternalURL(url)
    }

    private func handleExternalURL(_ url: URL) {
        if launchRouter.handle(url: url) {
            syncLaunchRouteIfNeeded()
        } else {
            copyIsland.handleOpenURL(url, appIsActive: scenePhase == .active)
        }
    }

    private func languageMenuPill(title: String, systemImage: String, tint: Color, code: Binding<String>) -> some View {
        Menu {
            ForEach(settings.commonLanguages) { language in
                Button(ui.languageMenuTitle(language)) {
                    code.wrappedValue = language.code
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(tint)
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RTTheme.secondaryText)
                }

                HStack(spacing: 6) {
                    Text(ui.languageName(LanguageCatalog.language(for: code.wrappedValue, includeLowQuality: settings.snapshot.enableLowQualityLanguages)))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RTTheme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)

                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(RTTheme.secondaryText)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(tint.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityLabel("\(title) \(ui.languages)")
    }

    private var readinessWarning: String? {
        if isError(modelManager.whisperState)
            || isError(modelManager.translationState)
            || isError(modelManager.ttsState) {
            return ui.liveNeedsSetup
        }
        return nil
    }

    private func isError(_ state: ModelState) -> Bool {
        if case .error = state { return true }
        return false
    }

    private var launchPathBinding: Binding<NavigationPath> {
        Binding(
            get: { launchPath },
            set: { launchPath = $0 }
        )
    }

}

private struct TranslationHistoryRoute: Hashable {}
