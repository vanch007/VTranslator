import BackgroundTasks
import Foundation

public enum MediaBackgroundProcessingCoordinator {
    public static var taskIdentifier: String {
        let prefix = Bundle.main.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 } ?? "com.vanch.V-Translator"
        return "\(prefix).media-processing"
    }
    public static var continuedTaskIdentifierWildcard: String { "\(taskIdentifier).*" }
    private static var registeredContinuedTaskIdentifiers = Set<String>()

    @MainActor
    public static func register() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: taskIdentifier,
            using: nil
        ) { task in
            guard let processingTask = task as? BGProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                let store = MediaTranscriptionJobStore()
                for job in store.jobs where [
                    .preparingMedia,
                    .transcribing,
                    .translating
                ].contains(job.stage) {
                    _ = try? store.update(jobID: job.id) {
                        $0.setStage(.waitingToResume, errorMessage: nil)
                    }
                }
                processingTask.setTaskCompleted(success: true)
            }
        }
        if #available(iOS 26.0, *) {
            registerPersistedContinuedProcessingTasks()
        }
    }

    @MainActor
    public static func schedule(jobID: UUID) -> Bool {
        if #available(iOS 26.0, *) {
            return submitContinuedProcessingTask(for: jobID)
        }
        submitBackgroundProcessingTask()
        return false
    }

    @MainActor
    public static func cancel(jobID: UUID) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
        if #available(iOS 26.0, *) {
            BGTaskScheduler.shared.cancel(
                taskRequestWithIdentifier: continuedTaskIdentifier(for: jobID)
            )
        }
    }

    private static func submitBackgroundProcessingTask() {
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // The system may already have a pending request. Checkpoints still resume on foreground.
        }
    }

    @available(iOS 26.0, *)
    @MainActor
    private static func registerPersistedContinuedProcessingTasks() {
        let store = MediaTranscriptionJobStore()
        for job in store.jobs where [
            .preparingMedia,
            .transcribing,
            .translating,
            .waitingToResume
        ].contains(job.stage) {
            _ = registerContinuedProcessingTask(for: job.id)
        }
    }

    @available(iOS 26.0, *)
    @MainActor
    private static func registerContinuedProcessingTask(for jobID: UUID) -> Bool {
        let identifier = continuedTaskIdentifier(for: jobID)
        guard registeredContinuedTaskIdentifiers.insert(identifier).inserted else {
            return true
        }
        let registered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: identifier,
            using: nil
        ) { task in
            guard let continuedTask = task as? BGContinuedProcessingTask,
                  let jobID = continuedJobID(from: task.identifier) else {
                task.setTaskCompleted(success: false)
                return
            }
            let worker = MediaBackgroundWorker()
            continuedTask.progress.totalUnitCount = 100
            continuedTask.progress.completedUnitCount = 1
            continuedTask.expirationHandler = {
                Task {
                    await worker.cancel()
                }
            }
            Task { @MainActor in
                let modelManager = ModelManager()
                let settings = AppSettings()
                let coordinator = MediaTranscriptionCoordinator(
                    modelManager: modelManager,
                    settings: settings
                )
                continuedTask.updateTitle(
                    "Media transcription",
                    subtitle: "Continuing \(coordinator.store.jobs.first(where: { $0.id == jobID })?.displayName ?? "media task")"
                )
                let didFinish = await worker.run(coordinator: coordinator, jobIDs: [jobID])
                continuedTask.progress.completedUnitCount = 100
                continuedTask.setTaskCompleted(success: didFinish)
            }
        }
        if !registered {
            registeredContinuedTaskIdentifiers.remove(identifier)
        }
        return registered
    }

    @available(iOS 26.0, *)
    @MainActor
    private static func submitContinuedProcessingTask(for jobID: UUID) -> Bool {
        guard registerContinuedProcessingTask(for: jobID) else {
            return false
        }
        let request = BGContinuedProcessingTaskRequest(
            identifier: continuedTaskIdentifier(for: jobID),
            title: "Media transcription",
            subtitle: "VTranslator will continue this task"
        )
        request.strategy = .queue
        request.requiredResources = .gpu
        do {
            try BGTaskScheduler.shared.submit(request)
            return true
        } catch {
            return false
        }
    }

    @available(iOS 26.0, *)
    private static func continuedTaskIdentifier(for jobID: UUID) -> String {
        "\(taskIdentifier).\(jobID.uuidString.lowercased())"
    }

    @available(iOS 26.0, *)
    private static func continuedJobID(from identifier: String) -> UUID? {
        let prefix = "\(taskIdentifier)."
        guard identifier.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(identifier.dropFirst(prefix.count)))
    }
}

private actor MediaBackgroundWorker {
    private var isCancelled = false

    func cancel() {
        isCancelled = true
    }

    func run(
        coordinator: MediaTranscriptionCoordinator,
        jobIDs requestedJobIDs: [UUID]? = nil
    ) async -> Bool {
        let jobIDs: [UUID]
        if let requestedJobIDs {
            jobIDs = requestedJobIDs
        } else {
            jobIDs = await MainActor.run {
                coordinator.store.jobs
                    .filter {
                        [
                            .preparingMedia,
                            .transcribing,
                            .translating,
                            .waitingToResume
                        ].contains($0.stage)
                    }
                    .map(\.id)
            }
        }
        for jobID in jobIDs {
            guard !isCancelled else { return false }
            await coordinator.processForBackground(jobID)
        }
        return true
    }
}
