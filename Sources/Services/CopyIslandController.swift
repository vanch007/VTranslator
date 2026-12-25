import Foundation

#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

@MainActor
public final class CopyIslandController: ObservableObject {
    private static let migrationDefaultsKey = "VTranslator.CopyIsland.ActionPanelMigrationVersion"
    private static let migrationVersion = CopyIslandActionPanelActivityAttributes.activityIDPrefix

    @Published public private(set) var lastError: String?
    @Published public private(set) var isActive = false
    private var ensureActivityTask: Task<Void, Never>?
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        refreshActivityState()
    }

    deinit {
        ensureActivityTask?.cancel()
    }

    public func ensureActivityStarted(refreshIdleState: Bool = true) {
        #if canImport(ActivityKit) && os(iOS)
        ensureActivityTask?.cancel()
        ensureActivityTask = Task {
            _ = await ensureActionPanelActivity(refreshIdleState: refreshIdleState)
        }
        #else
        isActive = false
        #endif
    }

    public func updateTranslating(sourcePreview: String) {
        update(
            .init(
                status: .translating,
                sourcePreview: "",
                translatedPreview: "",
                sourceLanguage: "",
                targetLanguage: ""
            )
        )
    }

    public func updateCompleted(result: TranslationResult) {
        update(
            .init(
                status: .done,
                sourcePreview: "",
                translatedPreview: "",
                sourceLanguage: result.sourceLanguage.code,
                targetLanguage: result.targetLanguage.code
            )
        )
    }

    public func updateFailed(message: String) {
        update(
            .init(
                status: .failed,
                errorMessage: message
            )
        )
    }

    public func endActivity() {
        #if canImport(ActivityKit) && os(iOS)
        ensureActivityTask?.cancel()
        Task {
            await Self.endAllActivities()
            await MainActor.run {
                self.isActive = false
            }
        }
        #else
        isActive = false
        #endif
    }

    public func refreshActivityState() {
        #if canImport(ActivityKit) && os(iOS)
        isActive = Activity<CopyIslandActionPanelActivityAttributes>.activities.contains {
            isCurrentActionPanelActivity($0)
        }
        #else
        isActive = false
        #endif
    }

    public static func endAllActivities() async {
        #if canImport(ActivityKit) && os(iOS)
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
        #endif
    }

    private func update(_ state: CopyIslandActivityAttributes.ContentState) {
        #if canImport(ActivityKit) && os(iOS)
        Task {
            guard let activity = await ensureActionPanelActivity(refreshIdleState: false) else { return }
            await activity.update(ActivityContent(state: state, staleDate: nil))
            isActive = true
        }
        #endif
    }

    private func ensureActionPanelActivity(refreshIdleState: Bool) async -> Activity<CopyIslandActionPanelActivityAttributes>? {
        #if canImport(ActivityKit) && os(iOS)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            lastError = "Live Activities are disabled for VTranslator."
            isActive = false
            return nil
        }

        let needsMigration = defaults.string(forKey: Self.migrationDefaultsKey) != Self.migrationVersion
        if needsMigration {
            isActive = false
            await Self.endAllActivities()
            try? await Task.sleep(nanoseconds: 600_000_000)
        } else {
            await endLegacyActivities()
        }

        let activities = Activity<CopyIslandActionPanelActivityAttributes>.activities
        let staleActivities = activities.filter { !isCurrentActionPanelActivity($0) }

        if !staleActivities.isEmpty {
            isActive = false
            for activity in staleActivities {
                await activity.end(
                    ActivityContent(state: .init(status: .ended), staleDate: nil),
                    dismissalPolicy: .immediate
                )
            }
            try? await Task.sleep(nanoseconds: 350_000_000)
        }

        let currentActivities = Activity<CopyIslandActionPanelActivityAttributes>.activities
            .filter(isCurrentActionPanelActivity)
        if let currentActivity = currentActivities.first {
            lastError = nil
            isActive = true
            if refreshIdleState {
                await refreshActivitiesToIdle(currentActivities)
            }
            return currentActivity
        }

        do {
            let activity = try Activity.request(
                attributes: CopyIslandActionPanelActivityAttributes(
                    activityID: "\(CopyIslandActionPanelActivityAttributes.activityIDPrefix)-\(UUID().uuidString)"
                ),
                content: ActivityContent(state: .idle, staleDate: nil),
                pushType: nil
            )
            lastError = nil
            isActive = true
            defaults.set(Self.migrationVersion, forKey: Self.migrationDefaultsKey)
            return activity
        } catch {
            lastError = error.localizedDescription
            isActive = false
            return nil
        }
        #else
        isActive = false
        return nil
        #endif
    }

    private func refreshActivitiesToIdle(_ activities: [Activity<CopyIslandActionPanelActivityAttributes>]) async {
        #if canImport(ActivityKit) && os(iOS)
        for activity in activities {
            guard activity.content.state.status != .received else { continue }
            await activity.update(ActivityContent(state: .idle, staleDate: nil))
        }
        #endif
    }

    private func endLegacyActivities() async {
        #if canImport(ActivityKit) && os(iOS)
        let legacyActivities = Activity<CopyIslandActivityAttributes>.activities
        guard !legacyActivities.isEmpty else { return }
        for activity in legacyActivities {
            await activity.end(
                ActivityContent(state: .init(status: .ended), staleDate: nil),
                dismissalPolicy: .immediate
            )
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        #endif
    }

    private func isCurrentActionPanelActivity(_ activity: Activity<CopyIslandActionPanelActivityAttributes>) -> Bool {
        #if canImport(ActivityKit) && os(iOS)
        activity.attributes.activityID.hasPrefix(CopyIslandActionPanelActivityAttributes.activityIDPrefix)
            && activity.content.state.status != .ended
        #else
        false
        #endif
    }
}
