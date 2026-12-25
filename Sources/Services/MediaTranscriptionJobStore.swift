import Foundation
import Combine

@MainActor
public final class MediaTranscriptionJobStore: ObservableObject {
    @Published public private(set) var jobs: [MediaTranscriptionJob] = []

    private var revision: UInt64 = 0
    private let fileManager: FileManager
    private let rootDirectoryOverride: URL?

    public init(
        fileManager: FileManager = .default,
        rootDirectory: URL? = nil
    ) {
        self.fileManager = fileManager
        self.rootDirectoryOverride = rootDirectory
        reload()
    }

    public var rootDirectory: URL {
        if let rootDirectoryOverride {
            return rootDirectoryOverride
        }
        let appSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
        return appSupport
            .appendingPathComponent("VTranslator", isDirectory: true)
            .appendingPathComponent("MediaTranscription", isDirectory: true)
    }

    public func jobDirectory(for job: MediaTranscriptionJob) -> URL {
        rootDirectory.appendingPathComponent(job.id.uuidString, isDirectory: true)
    }

    public func manifestURL(for job: MediaTranscriptionJob) -> URL {
        jobDirectory(for: job).appendingPathComponent("job.json")
    }

    public func originalMediaURL(for job: MediaTranscriptionJob) -> URL? {
        guard let filename = job.originalMediaFilename else { return nil }
        return jobDirectory(for: job).appendingPathComponent(filename)
    }

    public func preparedAudioURL(for job: MediaTranscriptionJob) -> URL? {
        guard let filename = job.preparedAudioFilename else { return nil }
        return jobDirectory(for: job).appendingPathComponent(filename)
    }

    public func exportedVideoURL(for job: MediaTranscriptionJob) -> URL? {
        guard let filename = job.exportedVideoFilename else { return nil }
        let url = jobDirectory(for: job).appendingPathComponent(filename)
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return url
    }

    public func create(_ job: MediaTranscriptionJob) throws {
        let directory = jobDirectory(for: job)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(job)
        revision &+= 1
        jobs.removeAll { $0.id == job.id }
        jobs.insert(job, at: 0)
        sortJobs()
    }

    public func update(_ job: MediaTranscriptionJob) throws {
        var updated = job
        updated.updatedAt = Date()
        try write(updated)
        revision &+= 1
        guard let index = jobs.firstIndex(where: { $0.id == updated.id }) else {
            jobs.insert(updated, at: 0)
            sortJobs()
            return
        }
        jobs[index] = updated
        sortJobs()
    }

    public func update(
        jobID: UUID,
        _ transform: (inout MediaTranscriptionJob) -> Void
    ) throws -> MediaTranscriptionJob {
        guard var job = jobs.first(where: { $0.id == jobID }) else {
            throw VTranslatorError.operationFailed("The media task no longer exists.")
        }
        transform(&job)
        try update(job)
        return job
    }

    public func remove(_ job: MediaTranscriptionJob) throws {
        try fileManager.removeItem(at: jobDirectory(for: job))
        revision &+= 1
        jobs.removeAll { $0.id == job.id }
    }

    // Export percentages are transient. Checkpoints and terminal stages still use update().
    public func updateExportProgress(jobID: UUID, progress: Double) {
        guard progress.isFinite,
              let index = jobs.firstIndex(where: { $0.id == jobID }),
              jobs[index].stage == .exportingVideo else { return }
        let value = min(0.99, max(0, progress))
        guard Int(value * 100) > Int(jobs[index].progress * 100) else { return }
        revision &+= 1
        jobs[index].progress = value
    }

    public func reload() {
        guard let decoded = try? Self.readJobs(root: rootDirectory, fileManager: fileManager) else { return }
        revision &+= 1
        if jobs != decoded { jobs = decoded }
    }

    public func reloadAsync() async {
        let expectedRevision = revision
        let root = rootDirectory
        let manager = fileManager
        let decoded = try? await Task.detached(priority: .utility) {
            try Self.readJobs(root: root, fileManager: manager)
        }.value
        // A scan must not replace a checkpoint or progress published while it was in flight.
        guard !Task.isCancelled, revision == expectedRevision, let decoded else { return }
        revision &+= 1
        if jobs != decoded { jobs = decoded }
    }

    private nonisolated static func readJobs(root: URL, fileManager: FileManager) throws -> [MediaTranscriptionJob] {
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let directories = try fileManager.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )
        return directories.compactMap { url -> MediaTranscriptionJob? in
            let manifest = url.appendingPathComponent("job.json")
            guard let data = try? Data(contentsOf: manifest) else { return nil }
            guard var job = try? JSONDecoder().decode(MediaTranscriptionJob.self, from: data) else { return nil }
            // Old builds could skip all windows when a language was supplied. Offer a
            // retry without modifying the user's manifest or auto-starting the model.
            if job.stage == .ready, job.transcriptionCompleted == nil, job.sourceLanguageCode != nil,
               job.preparedAudioFilename != nil, !job.hasTranscript {
                job.transcriptionNextWindowIndex = 0
                job.setStage(.failed, progress: 0.1,
                             errorMessage: "No transcript was saved. Retry to recognize the prepared audio.",
                             at: job.updatedAt)
            }
            return job
        }.sorted(by: mostRecentlyUpdated)
    }

    private func write(_ job: MediaTranscriptionJob) throws {
        let directory = jobDirectory(for: job)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(job)
        let destination = manifestURL(for: job)
        let temporary = destination.appendingPathExtension("tmp")
        try data.write(to: temporary, options: .atomic)
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }
    }

    private func sortJobs() {
        jobs.sort(by: Self.mostRecentlyUpdated)
    }

    private nonisolated static func mostRecentlyUpdated(_ lhs: MediaTranscriptionJob, _ rhs: MediaTranscriptionJob) -> Bool {
        if lhs.updatedAt == rhs.updatedAt { return lhs.id.uuidString > rhs.id.uuidString }
        return lhs.updatedAt > rhs.updatedAt
    }
}
