import Foundation
import Combine
import CryptoKit

/// Represents the downloading and load status of an on-device AI model.
public enum ModelState: Equatable {
    case unloaded
    case downloading(progress: Double, speedMBs: Double)
    case loading
    case ready
    case error(message: String)
}

/// Metadata structure for on-device AI models.
public struct AIModelInfo: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String { repo }
    public let name: String
    public let repo: String
    /// Approximate downloaded/cache size.
    public let size: String
    /// Estimated peak runtime memory while the model is loaded.
    public let ram: String
}

public struct ModelCacheManifest: Codable, Equatable, Sendable {
    public struct FileEntry: Codable, Equatable, Sendable {
        public let path: String
        public let bytes: Int64
    }

    public let repo: String
    public let downloadedAt: Date
    public let files: [FileEntry]

    public init(repo: String, downloadedAt: Date, files: [FileEntry]) {
        self.repo = repo
        self.downloadedAt = downloadedAt
        self.files = files
    }

    enum CodingKeys: String, CodingKey {
        case repo
        case downloadedAt
        case files
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repo = try container.decode(String.self, forKey: .repo)
        files = try container.decode([FileEntry].self, forKey: .files)

        if let timestamp = try? container.decode(Double.self, forKey: .downloadedAt) {
            downloadedAt = Date(timeIntervalSinceReferenceDate: timestamp)
        } else {
            let string = try container.decode(String.self, forKey: .downloadedAt)
            downloadedAt = try Self.decodeDateString(string)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(repo, forKey: .repo)
        try container.encode(downloadedAt, forKey: .downloadedAt)
        try container.encode(files, forKey: .files)
    }

    private static func decodeDateString(_ string: String) throws -> Date {
        let isoWithFractionalSeconds = ISO8601DateFormatter()
        isoWithFractionalSeconds.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoWithFractionalSeconds.date(from: string) {
            return date
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: string) {
            return date
        }

        throw DecodingError.dataCorrupted(
            .init(
                codingPath: [CodingKeys.downloadedAt],
                debugDescription: "Unsupported manifest downloadedAt date: \(string)"
            )
        )
    }
}

public struct HuggingFaceEndpoint: Equatable, Sendable {
    public let name: String
    public let baseURL: URL
}

private struct HuggingFaceModelResponse: Decodable {
    struct Sibling: Decodable {
        let rfilename: String
    }

    let siblings: [Sibling]
}

private struct HuggingFaceFileListing {
    let endpoint: HuggingFaceEndpoint?
    let files: [String]
}

private struct ModelDownloadFile {
    let repo: String
    let remotePath: String
    let localPath: String
    let preferredEndpoint: HuggingFaceEndpoint?
}

// A repo has one writer. Cancelling one screen's wait must not cancel other consumers.
@MainActor
final class ModelDownloadPool {
    private final class Transfer {
        var worker: Task<Void, Never>?
        var waiters: [UUID: AsyncStream<Void>.Continuation] = [:]
    }

    private var transfers: [String: Transfer] = [:]

    func waiterCount(for repo: String) -> Int { transfers[repo]?.waiters.count ?? 0 }

    func cancel(_ repo: String) {
        guard let transfer = transfers.removeValue(forKey: repo) else { return }
        transfer.worker?.cancel()
        for waiter in transfer.waiters.values { waiter.finish() }
    }

    func cancelAll() {
        for repo in Array(transfers.keys) { cancel(repo) }
    }

    func run(_ repo: String, onLastCancellation: () -> Void, operation: @escaping @MainActor () async -> Void) async {
        guard !Task.isCancelled else { return }
        let transfer = transfers[repo] ?? Transfer()
        let id = UUID()
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        transfer.waiters[id] = continuation
        if transfer.worker == nil {
            transfers[repo] = transfer
            transfer.worker = Task {
                if !Task.isCancelled { await operation() }
                guard transfers[repo] === transfer else { return }
                transfers[repo] = nil
                for waiter in transfer.waiters.values { waiter.finish() }
            }
        }
        for await _ in stream {}
        transfer.waiters[id] = nil
        if transfer.waiters.isEmpty, transfers[repo] === transfer {
            transfers[repo] = nil
            transfer.worker?.cancel()
            onLastCancellation()
        }
    }
}

extension MediaTranscriptionJobStage {
    var requiredDownload: AIModelInfo? { requiredDownload(translation: ModelManager.translationModels[0]) }

    func requiredDownload(translation: AIModelInfo, speech: AIModelInfo = ModelManager.qwen3ASRGGUFModel) -> AIModelInfo? {
        switch self {
        case .needsMossModel: return speech
        case .needsHyMTModel: return translation
        default: return nil
        }
    }
}

extension MediaSubtitleMode {
    func missingModels(downloaded: Set<String>, translation: AIModelInfo = ModelManager.translationModels[0],
                       speech: AIModelInfo = ModelManager.qwen3ASRGGUFModel) -> [AIModelInfo] {
        var models = [speech]
        if self != .source { models.append(translation) }
        return models.filter { !downloaded.contains($0.repo) }
    }
}

@MainActor
public final class ModelManager: ObservableObject {
    private let downloads = ModelDownloadPool()
    @Published public private(set) var downloadStates: [String: ModelState] = [:]
    @Published public var whisperState: ModelState = .unloaded
    @Published public var translationState: ModelState = .unloaded
    @Published public var ttsState: ModelState = .unloaded
    @Published public var selectedWhisperModel: AIModelInfo
    @Published public var selectedTranslationModel: AIModelInfo
    @Published public var selectedTTSModel: AIModelInfo
    @Published public var aneAccelerationEnabled: Bool
    @Published public var downloadedModels: Set<String>

    private let defaults: UserDefaults
    private let modelRootDirectoryOverride: URL?
    private let downloadedKey = "VTranslator.DownloadedModels.v1"
    private let whisperSelectionKey = "VTranslator.SelectedSpeechModel.v1"
    private let translationSelectionKey = "VTranslator.SelectedTranslationModel.v1"
    private let ttsSelectionKey = "VTranslator.SelectedTTSModel.v1"
    private let ttsMossNanoMigrationKey = "VTranslator.TTSDefaultMigratedToMossNano.v1"
    private let ttsPiperMigrationKey = "VTranslator.TTSDefaultMigratedToPiper.v1"
    private let aneKey = "VTranslator.ANEEnabled.v1"
    nonisolated public static let hyMT3Repo = "illitan/Hy-MT3-1.8B-4bit"
    nonisolated static let pinnedRevisions = [
        hyMT3Repo: "4c409dc781de38d5d869dd5048d0590340bb0d7d"
    ]
    nonisolated static let piperRetrainRevision = "496a42ec36e99a5b544de784a102fbbb35b9967d"
    nonisolated private static let pinnedDigests: [String: [String: String]] = [
        hyMT3Repo: [
            "LICENSE.txt": "974b62424d5627567283a4808181293e3ea53894cea7e75341d8e9f5f1b874cc",
            "chat_template.jinja": "b7491ec0e9c869dfce20f2176758099bf248d979dd05530ede99deb21698acee",
            "config.json": "3f660a83f094be53064f62a9dadca6a32e65fc4259a74ab92a241c57522ce289",
            "generation_config.json": "726f6353ca88628275c13ecab6e7f337c8573a9aa70776eae0bbd3eed6888035",
            "model.safetensors": "8c531057ba8ff068e8132fb094cdc93a9c21f64d063ebe92564b504247b7cbf2",
            "model.safetensors.index.json": "6026955be1656bf6cf7b9ffd56aac91c88287ba13fbab8b9f140655464b9de4b",
            "tokenizer.json": "b475bbef1b0b2fd57dcb865332b546475bd1ede2deb3bb91bafd0c047a8a530a",
            "tokenizer_config.json": "9c8fad86305966b62964ad3f4b56d00fb3234141028a31710ca312ba3e417cd9"
        ],
        PiperVoiceCatalog.officialRepo: [
            PiperVoiceCatalog.chaowenRetrained.sourceModelPath: "83a5268616ad0aa2d3e2b67158824b5e23b24e0973473ce28859c059457b824e",
            PiperVoiceCatalog.chaowenRetrained.sourceConfigPath: "48477042ba5f07dc1f10ac535a25f21bb6a0f9c40581d2f6d0ce5f51a1d347a6",
            PiperVoiceCatalog.vaisRetrained.sourceModelPath: "0567643f67b8329a46b3f0b549befc58e1e7e21ef558677768068d23a41d8471",
            PiperVoiceCatalog.vaisRetrained.sourceConfigPath: "19240ab1eb13e5eb9c7dd00f9d1de5db08ff88d591c5008cbd24f1a25f51e13a",
        ]
    ]

    nonisolated static func matchesPinnedFile(_ url: URL, repo: String, path: String) async throws -> Bool {
        guard let digest = pinnedDigests[repo]?[path] else { return pinnedRevisions[repo] == nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == digest
    }

    nonisolated private static let legacyMossTTSNanoRepo = "mlx-community/MOSS-TTS-Nano-100M"
    nonisolated public static let piperTTSPackRepo = "vanch007/VTranslator-Piper-TTS-Int8"
    nonisolated public static let metaMMSTTSRepo = "willwade/mms-tts-multilingual-models-onnx"
    nonisolated public static let qwen3ASRGGUFRepo = EngineCapabilityMatrix.qwen3ASRGGUFRepo
    /// Optional UserDefaults flag (`true`) or environment variable (`VTRANSLATOR_PREFER_HF_MIRROR=1`)
    /// to try `hf-mirror.com` before `huggingface.co` in regions where direct access is slow.
    nonisolated public static let preferHFMirrorDefaultsKey = "VTranslator.PreferHFMirror.v1"
    nonisolated public static let huggingFaceEndpoints = [
        HuggingFaceEndpoint(name: "Hugging Face", baseURL: URL(string: "https://huggingface.co")!),
        HuggingFaceEndpoint(name: "HF Mirror", baseURL: URL(string: "https://hf-mirror.com")!)
    ]

    nonisolated public static func configuredHuggingFaceEndpoints(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [HuggingFaceEndpoint] {
        let envFlag = environment["VTRANSLATOR_PREFER_HF_MIRROR"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let preferMirror = defaults.bool(forKey: preferHFMirrorDefaultsKey)
            || envFlag == "1"
            || envFlag == "true"
        return preferMirror ? Array(huggingFaceEndpoints.reversed()) : huggingFaceEndpoints
    }
    nonisolated private static let modelDownloadRetryCount = 3
    nonisolated private static let modelDownloadRequestTimeout: TimeInterval = 120
    nonisolated private static let modelDownloadResourceTimeout: TimeInterval = 1_800
    nonisolated private static let knownHuggingFaceFiles: [String: [String]] = [
        qwen3ASRGGUFRepo: [
            "README.md",
            "qwen3-asr-0.6b-q4_k.gguf"
        ],
        hyMT3Repo: [
            "LICENSE.txt", "chat_template.jinja", "config.json", "generation_config.json",
            "model.safetensors", "model.safetensors.index.json", "tokenizer.json", "tokenizer_config.json"
        ],
        PiperVoiceCatalog.vtranslatorRepo: Array(
            Set(
                ["README.md"]
                + PiperVoiceCatalog.requiredEspeakDataFiles.map {
                        PiperVoiceCatalog.sharedEspeakSourcePath + "/" + $0
                    }
                + PiperVoiceCatalog.voices
                    .filter { $0.sourceRepo == PiperVoiceCatalog.vtranslatorRepo }
                    .flatMap(\.requiredPaths)
            )
        ).sorted(),
        metaMMSTTSRepo: [
            "README.md",
            "languages-supported.json",
            "eng/model.onnx",
            "eng/tokens.txt",
            "ind/model.onnx",
            "ind/tokens.txt",
            "tha/model.onnx",
            "tha/tokens.txt",
            "vie/model.onnx",
            "vie/tokens.txt",
            "zlm/model.onnx",
            "zlm/tokens.txt"
        ],
    ]

    nonisolated public static let qwen3ASRGGUFModel = AIModelInfo(
        name: "Qwen3-ASR 0.6B · Metal GGUF", repo: qwen3ASRGGUFRepo, size: "638 MB", ram: "~0.8 GB"
    )

    nonisolated static func mediaSpeechModel(repo: String?, source: String?) -> AIModelInfo {
        _ = repo
        _ = source
        return qwen3ASRGGUFModel
    }

    nonisolated static func resolvedMediaSpeechModel(
        preferredRepo: String?,
        source: String?,
        isReady: (AIModelInfo) -> Bool
    ) -> AIModelInfo {
        _ = preferredRepo
        _ = source
        _ = isReady
        return qwen3ASRGGUFModel
    }

    nonisolated public static let whisperModels = [
        qwen3ASRGGUFModel
    ]

    nonisolated public static func whisperModel(repo: String) -> AIModelInfo? {
        whisperModels.first { $0.repo == repo }
    }

    nonisolated public static let translationModels = [
        AIModelInfo(name: "Hy-MT3 1.8B 4bit", repo: hyMT3Repo, size: "1.02 GB", ram: "~1.2 GB")
    ]

    nonisolated public static func translationModel(repo: String) -> AIModelInfo? {
        translationModels.first { $0.repo == repo }
    }

    nonisolated public static let unsupportedTranslationModels: [AIModelInfo] = []

    nonisolated public static let piperTTSModel = AIModelInfo(
        name: "Piper TTS Pack",
        repo: piperTTSPackRepo,
        size: "~600 MB",
        ram: "<300 MB"
    )

    nonisolated public static let metaMMSTTSModel = AIModelInfo(
        name: "Meta MMS-TTS Common Pack",
        repo: metaMMSTTSRepo,
        size: "~570 MB",
        ram: "<450 MB"
    )

    nonisolated public static let ttsModels = [
        piperTTSModel,
        metaMMSTTSModel
    ]

    nonisolated public static func ttsModel(repo: String) -> AIModelInfo? {
        ttsModels.first { $0.repo == repo }
    }

    public init(defaults: UserDefaults = .standard, modelRootDirectory: URL? = nil) {
        self.defaults = defaults
        self.modelRootDirectoryOverride = modelRootDirectory
        let selectedSpeechRepo = Self.normalizedSpeechDefault(from: defaults.string(forKey: whisperSelectionKey))
        let selectedTranslationRepo = Self.normalizedTranslationDefault(from: defaults.string(forKey: translationSelectionKey))
        let selectedTTSRepo = Self.normalizedTTSDefault(
            from: defaults.string(forKey: ttsSelectionKey),
            hasMigratedToMossNano: defaults.bool(forKey: ttsMossNanoMigrationKey),
            hasMigratedToPiper: defaults.bool(forKey: ttsPiperMigrationKey)
        )
        selectedWhisperModel = Self.whisperModels.first { $0.repo == selectedSpeechRepo } ?? Self.whisperModels[0]
        selectedTranslationModel = Self.translationModels.first { $0.repo == selectedTranslationRepo } ?? Self.translationModels[0]
        selectedTTSModel = Self.ttsModels.first { $0.repo == selectedTTSRepo } ?? Self.ttsModels[0]
        aneAccelerationEnabled = defaults.object(forKey: aneKey) as? Bool ?? true
        downloadedModels = Set(defaults.stringArray(forKey: downloadedKey) ?? [])
        let previousCount = downloadedModels.count
        downloadedModels.formIntersection((Self.whisperModels + Self.ttsModels + Self.translationModels).map(\.repo))
        defaults.set(selectedWhisperModel.repo, forKey: whisperSelectionKey)
        defaults.set(selectedTranslationModel.repo, forKey: translationSelectionKey)
        defaults.set(selectedTTSModel.repo, forKey: ttsSelectionKey)
        defaults.set(true, forKey: ttsMossNanoMigrationKey)
        defaults.set(true, forKey: ttsPiperMigrationKey)
        if previousCount != downloadedModels.count {
            persistDownloadedModels()
        }

        Task { await refreshCacheState() }
    }

    nonisolated static func normalizedSpeechDefault(from storedRepo: String?) -> String {
        guard let storedRepo, whisperModels.contains(where: { $0.repo == storedRepo }) else {
            return qwen3ASRGGUFRepo
        }
        return storedRepo
    }

    private static func normalizedTranslationDefault(from storedRepo: String?) -> String {
        _ = storedRepo
        return hyMT3Repo
    }

    private static func normalizedTTSDefault(
        from storedRepo: String?,
        hasMigratedToMossNano: Bool,
        hasMigratedToPiper: Bool
    ) -> String {
        guard let storedRepo else {
            return ttsModels[0].repo
        }
        if !hasMigratedToPiper {
            return piperTTSPackRepo
        }
        if !hasMigratedToMossNano {
            return ttsModels[0].repo
        }
        if storedRepo == legacyMossTTSNanoRepo {
            return piperTTSPackRepo
        }
        if !ttsModels.contains(where: { $0.repo == storedRepo }) {
            return ttsModels[0].repo
        }
        return storedRepo
    }

    public var modelRootDirectory: URL {
        if let modelRootDirectoryOverride {
            return modelRootDirectoryOverride
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("VTranslator/Models", isDirectory: true)
    }

    public var whisperDirectory: URL {
        modelRootDirectory.appendingPathComponent("Whisper", isDirectory: true)
    }

    public var translationDirectory: URL {
        modelRootDirectory.appendingPathComponent("Translation", isDirectory: true)
    }

    public var ttsDirectory: URL {
        modelRootDirectory.appendingPathComponent("TTS", isDirectory: true)
    }

    public var selectedTTSModelDirectory: URL {
        modelDirectory(for: selectedTTSModel, kind: .tts)
    }

    public var selectedWhisperModelDirectory: URL {
        modelDirectory(for: selectedWhisperModel, kind: .speech)
    }

    public var selectedTranslationModelDirectory: URL {
        modelDirectory(for: selectedTranslationModel, kind: .translation)
    }

    public var appleAvailabilityDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VTranslator/AppleAvailabilityCache", isDirectory: true)
    }

    public func startDownload() async {
        await prepareDirectories()
        await changeWhisperModel(to: selectedWhisperModel)
        await changeTranslationModel(to: selectedTranslationModel)
        await changeTTSModel(to: selectedTTSModel)
    }

    public func downloadAllModels() async {
        await prepareDirectories()
        await changeWhisperModel(to: Self.qwen3ASRGGUFModel)
        await changeTranslationModel(to: Self.translationModels[0])
        for ttsModel in Self.ttsModels {
            await downloadIfNeeded(model: ttsModel, kind: .tts)
        }
        await refreshCacheState()
    }

    public func changeWhisperModel(to newModel: AIModelInfo) async {
        guard Self.whisperModel(repo: newModel.repo) != nil else { return }
        selectedWhisperModel = newModel
        defaults.set(newModel.repo, forKey: whisperSelectionKey)
        await downloadIfNeeded(model: newModel, kind: .speech)
    }

    public func ensureSpeechModel(_ model: AIModelInfo) async {
        await downloadIfNeeded(model: model, kind: .speech)
    }

    public func isSpeechModelReady(_ model: AIModelInfo) -> Bool {
        verifyManifest(for: model, kind: .speech)
    }

    public func speechModelDirectory(for model: AIModelInfo) -> URL {
        modelDirectory(for: model, kind: .speech)
    }

    public func changeTranslationModel(to newModel: AIModelInfo) async {
        guard Self.translationModel(repo: newModel.repo) != nil else { return }
        selectedTranslationModel = newModel
        defaults.set(newModel.repo, forKey: translationSelectionKey)
        await downloadIfNeeded(model: newModel, kind: .translation)
    }

    public func ensureTranslationModel(_ model: AIModelInfo) async {
        await downloadIfNeeded(model: model, kind: .translation)
    }

    public func isTranslationModelReady(_ model: AIModelInfo) -> Bool {
        verifyManifest(for: model, kind: .translation)
    }

    public func translationModelDirectory(for model: AIModelInfo) -> URL {
        modelDirectory(for: model, kind: .translation)
    }

    public func changeTTSModel(to newModel: AIModelInfo) async {
        guard Self.ttsModel(repo: newModel.repo) != nil else { return }
        selectedTTSModel = newModel
        defaults.set(newModel.repo, forKey: ttsSelectionKey)
        await downloadIfNeeded(model: newModel, kind: .tts)
    }

    public func isPiperVoiceReady(_ voice: PiperVoiceDefinition) -> Bool {
        voice.isReady(root: modelDirectory(for: Self.piperTTSModel, kind: .tts))
    }

    public func downloadPiperVoice(_ voice: PiperVoiceDefinition) async {
        await prepareDirectories()
        let piperModel = Self.piperTTSModel
        if selectedTTSModel == piperModel {
            setState(.loading, for: .tts)
        }
        downloadStates[Self.piperTTSPackRepo] = .loading

        do {
            let destination = modelDirectory(for: piperModel, kind: .tts)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            try await downloadPiperVoiceFiles(voice, destination: destination)
            try writeManifestFromCurrentFiles(model: piperModel, kind: .tts, destination: destination)
            downloadedModels.insert(Self.piperTTSPackRepo)
            persistDownloadedModels()
            publishDownload(.ready, model: piperModel, kind: .tts)
        } catch {
            publishDownload(.error(message: error.localizedDescription), model: piperModel, kind: .tts)
        }
    }

    public func purgePiperVoice(_ voice: PiperVoiceDefinition) {
        let destination = modelDirectory(for: Self.piperTTSModel, kind: .tts)
        guard !voice.folderPath.isEmpty else { return }
        try? FileManager.default.removeItem(at: destination.appendingPathComponent(voice.folderPath, isDirectory: true))
        try? writeManifestFromCurrentFiles(model: Self.piperTTSModel, kind: .tts, destination: destination)
        if !PiperVoiceCatalog.hasReadyVoice(root: destination) {
            downloadedModels.remove(Self.piperTTSPackRepo)
            downloadStates[Self.piperTTSPackRepo] = nil
            if selectedTTSModel == Self.piperTTSModel {
                ttsState = .unloaded
            }
        }
        persistDownloadedModels()
    }

    public func purgeCachedModels() {
        downloads.cancelAll()
        downloadStates.removeAll()
        try? FileManager.default.removeItem(at: modelRootDirectory)
        downloadedModels.removeAll()
        persistDownloadedModels()
        whisperState = .unloaded
        translationState = .unloaded
        ttsState = .unloaded
    }

    public func purgeWhisperModel(_ model: AIModelInfo) {
        purgeCachedModel(model, kind: .speech)
    }

    public func purgeTranslationModel(_ model: AIModelInfo) {
        purgeCachedModel(model, kind: .translation)
    }

    public func purgeTTSModel(_ model: AIModelInfo) {
        purgeCachedModel(model, kind: .tts)
    }

    public func ttsModelDirectory(for model: AIModelInfo) -> URL {
        modelDirectory(for: model, kind: .tts)
    }

    public func isTTSModelReady(_ model: AIModelInfo) -> Bool {
        verifyManifest(for: model, kind: .tts)
    }

    public func cacheSizeBytes() -> Int64 {
        directorySize(modelRootDirectory)
    }

    public func setANEAcceleration(enabled: Bool) {
        aneAccelerationEnabled = enabled
        defaults.set(enabled, forKey: aneKey)
    }

    private enum ModelKind {
        case speech
        case translation
        case tts
    }

    private func state(for kind: ModelKind) -> ModelState {
        switch kind {
        case .speech:
            return whisperState
        case .translation:
            return translationState
        case .tts:
            return ttsState
        }
    }

    private func setState(_ state: ModelState, for kind: ModelKind) {
        switch kind {
        case .speech:
            whisperState = state
        case .translation:
            translationState = state
        case .tts:
            ttsState = state
        }
    }

    private func baseDirectory(for kind: ModelKind) -> URL {
        switch kind {
        case .speech:
            return whisperDirectory
        case .translation:
            return translationDirectory
        case .tts:
            return ttsDirectory
        }
    }

    private func directoryName(for kind: ModelKind) -> String {
        switch kind {
        case .speech:
            return "Whisper"
        case .translation:
            return "Translation"
        case .tts:
            return "TTS"
        }
    }

    private func modelDirectory(for model: AIModelInfo, kind: ModelKind) -> URL {
        baseDirectory(for: kind).appendingPathComponent(safeRepoDirectoryName(model.repo), isDirectory: true)
    }

    private func manifestURL(for model: AIModelInfo, kind: ModelKind) -> URL {
        modelDirectory(for: model, kind: kind).appendingPathComponent("vtranslator-manifest.json")
    }

    private func purgeCachedModel(_ model: AIModelInfo, kind: ModelKind) {
        downloads.cancel(model.repo)
        downloadStates[model.repo] = nil
        try? FileManager.default.removeItem(at: modelDirectory(for: model, kind: kind))
        downloadedModels.remove(model.repo)
        persistDownloadedModels()

        if isSelected(model, for: kind) {
            setState(.unloaded, for: kind)
        }
    }

    private func isSelected(_ model: AIModelInfo, for kind: ModelKind) -> Bool {
        switch kind {
        case .speech:
            return selectedWhisperModel == model
        case .translation:
            return selectedTranslationModel == model
        case .tts:
            return selectedTTSModel == model
        }
    }

    private func publishDownload(_ state: ModelState, model: AIModelInfo, kind: ModelKind) {
        if downloadStates[model.repo] != state { downloadStates[model.repo] = state }
        if isSelected(model, for: kind), self.state(for: kind) != state {
            setState(state, for: kind)
        }
    }

    private func downloadIfNeeded(model: AIModelInfo, kind: ModelKind) async {
        guard !Task.isCancelled, knownModels.contains(where: { $0.0.repo == model.repo && $0.1 == kind }) else { return }
        if downloads.waiterCount(for: model.repo) > 0, isSelected(model, for: kind) {
            setState(downloadStates[model.repo] ?? .loading, for: kind)
        }
        await downloads.run(model.repo, onLastCancellation: {
            publishDownload(.unloaded, model: model, kind: kind)
        }) { [self] in
            do {
                if !verifyManifest(for: model, kind: kind) {
                    if downloadedModels.remove(model.repo) != nil { persistDownloadedModels() }
                    publishDownload(.loading, model: model, kind: kind)
                    try await downloadModel(model, kind: kind)
                    try Task.checkCancellation()
                    guard verifyManifest(for: model, kind: kind) else {
                        throw VTranslatorError.operationFailed("Incomplete model cache for \(model.name).")
                    }
                }
                if downloadedModels.insert(model.repo).inserted { persistDownloadedModels() }
                publishDownload(.ready, model: model, kind: kind)
            } catch {
                guard !Task.isCancelled else { return }
                publishDownload(.error(message: error.localizedDescription), model: model, kind: kind)
            }
        }
    }

    private func downloadModel(_ model: AIModelInfo, kind: ModelKind) async throws {
        let destination = modelDirectory(for: model, kind: kind)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

        if kind == .tts, model.repo == Self.piperTTSPackRepo {
            try await downloadSupplementaryPiperPack(model: model, destination: destination)
            return
        }

        let previousSizes = recordedFileSizes(for: model, kind: kind)
        let listing: HuggingFaceFileListing
        if Self.pinnedRevisions[model.repo] != nil, let files = Self.knownHuggingFaceFiles[model.repo] {
            listing = HuggingFaceFileListing(endpoint: nil, files: files)
        } else {
            listing = try await fetchHuggingFaceFiles(repo: model.repo)
        }
        let listedFiles = listing.files
            .filter { !$0.hasSuffix("/") && !$0.hasPrefix(".git") }
        let files = Self.filteredDownloadFiles(for: model, kind: kind, files: listedFiles)
            .map { ModelDownloadFile(repo: model.repo, remotePath: $0, localPath: $0, preferredEndpoint: listing.endpoint) }

        guard !files.isEmpty else {
            throw VTranslatorError.operationFailed("No files were found for \(model.repo).")
        }

        var entries: [ModelCacheManifest.FileEntry] = []
        var completedBytes: Int64 = 0
        let startedAt = Date()

        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let progress = Double(index) / Double(files.count)
            let elapsed = max(Date().timeIntervalSince(startedAt), 0.2)
            let mb = Double(completedBytes) / 1_000_000
            publishDownload(.downloading(progress: progress, speedMBs: mb / elapsed), model: model, kind: kind)

            let localURL = try Self.cacheFileURL(for: file.localPath, in: destination)
            let isPiperPack = kind == .tts && model.repo == Self.piperTTSPackRepo
            if FileManager.default.fileExists(atPath: localURL.path),
               let bytes = fileSize(localURL),
               bytes > 0, previousSizes[file.localPath].map({ $0 == bytes }) ?? true,
               hasReadableModelHeader(localURL),
               try await Self.matchesPinnedFile(localURL, repo: file.repo, path: file.remotePath),
               (!isPiperPack || PiperVoiceDefinition.isUsableDownloadedFile(at: localURL, relativePath: file.localPath)) {
                completedBytes += bytes
                entries.append(.init(path: file.localPath, bytes: bytes))
                continue
            }
            if isPiperPack {
                try? FileManager.default.removeItem(at: localURL)
            }

            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await downloadRemoteFile(file, to: localURL)

            guard let bytes = fileSize(localURL), bytes > 0 else {
                throw VTranslatorError.operationFailed("Downloaded file is empty: \(file.remotePath)")
            }
            if isPiperPack,
               !PiperVoiceDefinition.isUsableDownloadedFile(at: localURL, relativePath: file.localPath) {
                try? FileManager.default.removeItem(at: localURL)
                throw VTranslatorError.operationFailed("Downloaded Piper file is invalid: \(file.remotePath)")
            }
            completedBytes += bytes
            entries.append(.init(path: file.localPath, bytes: bytes))
        }

        let manifest = ModelCacheManifest(repo: model.repo, downloadedAt: Date(), files: entries)
        try Task.checkCancellation()
        let manifestData = try JSONEncoder().encode(manifest)
        try manifestData.write(to: manifestURL(for: model, kind: kind), options: [.atomic])
        publishDownload(.downloading(progress: 1.0, speedMBs: 0), model: model, kind: kind)
    }

    private static func filteredDownloadFiles(for model: AIModelInfo, kind: ModelKind, files: [String]) -> [String] {
        if kind == .speech {
            if model.repo == qwen3ASRGGUFRepo {
                let allowed = Set(knownHuggingFaceFiles[qwen3ASRGGUFRepo] ?? [])
                return files.filter { allowed.contains($0) }
            }
        }
        guard kind == .tts else {
            return files
        }
        if model.repo == metaMMSTTSRepo {
            let allowedPaths: Set<String> = [
                "README.md",
                "languages-supported.json",
                "eng/model.onnx",
                "eng/tokens.txt",
                "ind/model.onnx",
                "ind/tokens.txt",
                "tha/model.onnx",
                "tha/tokens.txt",
                "vie/model.onnx",
                "vie/tokens.txt",
                "zlm/model.onnx",
                "zlm/tokens.txt"
            ]
            return files.filter { allowedPaths.contains($0) }
        }
        guard model.repo == piperTTSPackRepo else {
            return files
        }
        let allowedPrefixes = [
            "vits-piper-en_US-lessac-medium-int8/",
            "vits-piper-vi_VN-vais1000-medium-int8/",
            "vits-piper-zh_CN-xiao_ya-medium-int8/",
            "vits-piper-zh_CN-chaowen-medium-int8/"
        ]
        return files.filter { path in
            path == "README.md"
                || allowedPrefixes.contains(where: { path.hasPrefix($0) })
        }
    }

    private func downloadPiperVoiceFiles(
        _ voice: PiperVoiceDefinition,
        destination: URL
    ) async throws {
        var files: [ModelDownloadFile] = []
        let voiceListing = try await fetchHuggingFaceFiles(repo: voice.sourceRepo)
        let voiceRemotePaths = [voice.sourceModelPath, voice.sourceConfigPath]
        files += voiceRemotePaths.map {
            ModelDownloadFile(
                repo: voice.sourceRepo,
                remotePath: $0,
                localPath: $0 == voice.sourceModelPath ? voice.modelPath : voice.configPath,
                preferredEndpoint: voiceListing.endpoint
            )
        }

        if let sourceEspeakDataRepo = voice.sourceEspeakDataRepo,
           let sourceEspeakDataPath = voice.sourceEspeakDataPath,
           let espeakDataPath = voice.espeakDataPath {
            let espeakListing = sourceEspeakDataRepo == voice.sourceRepo
                ? voiceListing
                : try await fetchHuggingFaceFiles(repo: sourceEspeakDataRepo)
            let remotePrefix = "\(sourceEspeakDataPath)/"
            let localPrefix = "\(espeakDataPath)/"
            files += espeakListing.files
                .filter { !$0.hasSuffix("/") && !$0.hasPrefix(".git") && $0.hasPrefix(remotePrefix) }
                .map {
                    ModelDownloadFile(
                        repo: sourceEspeakDataRepo,
                        remotePath: $0,
                        localPath: localPrefix + String($0.dropFirst(remotePrefix.count)),
                        preferredEndpoint: espeakListing.endpoint
                    )
                }
        } else if let espeakDataPath = voice.espeakDataPath {
            let prefix = "\(espeakDataPath)/"
            files += voiceListing.files
                .filter { !$0.hasSuffix("/") && !$0.hasPrefix(".git") && $0.hasPrefix(prefix) }
                .map { ModelDownloadFile(repo: voice.sourceRepo, remotePath: $0, localPath: $0, preferredEndpoint: voiceListing.endpoint) }
        }

        guard !files.isEmpty else {
            throw VTranslatorError.operationFailed("No files were found for Piper \(voice.displayName).")
        }

        let startedAt = Date()
        var completedBytes: Int64 = 0
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let progress = Double(index) / Double(files.count)
            let elapsed = max(Date().timeIntervalSince(startedAt), 0.2)
            setState(.downloading(progress: progress, speedMBs: Double(completedBytes) / 1_000_000 / elapsed), for: .tts)

            let localURL = try Self.cacheFileURL(for: file.localPath, in: destination)
            if FileManager.default.fileExists(atPath: localURL.path),
               let bytes = fileSize(localURL),
               bytes > 0,
               try await Self.matchesPinnedFile(localURL, repo: file.repo, path: file.remotePath),
               PiperVoiceDefinition.isUsableDownloadedFile(at: localURL, relativePath: file.localPath) {
                completedBytes += bytes
                continue
            }
            try? FileManager.default.removeItem(at: localURL)

            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await downloadRemoteFile(file, to: localURL)

            guard let bytes = fileSize(localURL), bytes > 0 else {
                throw VTranslatorError.operationFailed("Downloaded file is empty: \(file.remotePath)")
            }
            guard PiperVoiceDefinition.isUsableDownloadedFile(at: localURL, relativePath: file.localPath) else {
                try? FileManager.default.removeItem(at: localURL)
                throw VTranslatorError.operationFailed("Downloaded Piper file is invalid: \(file.remotePath)")
            }
            completedBytes += bytes
        }
        setState(.downloading(progress: 1.0, speedMBs: 0), for: .tts)
    }

    private func fetchHuggingFaceFiles(repo: String) async throws -> HuggingFaceFileListing {
        var errors: [String] = []
        for endpoint in Self.configuredHuggingFaceEndpoints(defaults: defaults) {
            try Task.checkCancellation()
            do {
                let url = try Self.huggingFaceAPIURL(endpoint: endpoint, repo: repo)
                var request = URLRequest(url: url)
                request.timeoutInterval = 30
                request.setValue("VTranslator iOS", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    errors.append("\(endpoint.name) API HTTP \(http.statusCode)")
                    continue
                }
                let files = try JSONDecoder().decode(HuggingFaceModelResponse.self, from: data).siblings.map(\.rfilename)
                return HuggingFaceFileListing(endpoint: endpoint, files: files)
            } catch {
                try Task.checkCancellation()
                errors.append("\(endpoint.name) API: \(error.localizedDescription)")
            }
        }

        if let knownFiles = Self.knownHuggingFaceFiles[repo] {
            return HuggingFaceFileListing(endpoint: nil, files: knownFiles)
        }

        throw VTranslatorError.operationFailed("Hugging Face API failed for \(repo): \(errors.joined(separator: "; "))")
    }

    private func downloadRemoteFile(_ file: ModelDownloadFile, to localURL: URL) async throws {
        var errors: [String] = []
        for endpoint in Self.orderedHuggingFaceEndpoints(preferred: file.preferredEndpoint, defaults: defaults) {
            try Task.checkCancellation()
            do {
                let remoteURL = try Self.huggingFaceResolveURL(endpoint: endpoint, repo: file.repo, file: file.remotePath)
                let (tempURL, response) = try await downloadRemoteURLWithRetry(remoteURL)
                try Task.checkCancellation()
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: tempURL)
                    errors.append("\(endpoint.name) HTTP \(http.statusCode) \(file.remotePath)")
                    continue
                }

                defer { try? FileManager.default.removeItem(at: tempURL) }
                guard try await Self.matchesPinnedFile(tempURL, repo: file.repo, path: file.remotePath) else {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: file.remotePath])
                }
                if FileManager.default.fileExists(atPath: localURL.path) {
                    try FileManager.default.removeItem(at: localURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: localURL)
                return
            } catch {
                try Task.checkCancellation()
                errors.append("\(endpoint.name) \(file.remotePath): \(error.localizedDescription)")
            }
        }

        throw VTranslatorError.operationFailed("Download failed for \(file.remotePath): \(errors.joined(separator: "; "))")
    }

    private func downloadRemoteURL(_ remoteURL: URL, to localURL: URL) async throws {
        let (tempURL, response) = try await downloadRemoteURLWithRetry(remoteURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw VTranslatorError.operationFailed("Download failed for \(remoteURL.lastPathComponent): HTTP \(http.statusCode) \(remoteURL.absoluteString)")
        }

        if FileManager.default.fileExists(atPath: localURL.path) {
            try FileManager.default.removeItem(at: localURL)
        }
        try FileManager.default.moveItem(at: tempURL, to: localURL)
    }

    private func downloadRemoteURLWithRetry(_ remoteURL: URL) async throws -> (URL, URLResponse) {
        var errors: [String] = []
        for attempt in 1...Self.modelDownloadRetryCount {
            try Task.checkCancellation()
            do {
                let result = try await downloadRemoteURLOnce(remoteURL)
                if let http = result.1 as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: result.0)
                    errors.append("attempt \(attempt) HTTP \(http.statusCode)")
                } else {
                    return result
                }
            } catch {
                try Task.checkCancellation()
                errors.append("attempt \(attempt): \(error.localizedDescription)")
            }

            if attempt < Self.modelDownloadRetryCount {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000)
            }
        }

        throw VTranslatorError.operationFailed("Download failed for \(remoteURL.lastPathComponent): \(errors.joined(separator: "; "))")
    }

    private static let downloadSession: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = ModelManager.modelDownloadRequestTimeout
        configuration.timeoutIntervalForResource = ModelManager.modelDownloadResourceTimeout
        return URLSession(configuration: configuration)
    }()

    private func downloadRemoteURLOnce(_ remoteURL: URL) async throws -> (URL, URLResponse) {
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = Self.modelDownloadRequestTimeout
        request.setValue("VTranslator iOS", forHTTPHeaderField: "User-Agent")
        return try await Self.downloadSession.download(for: request)
    }

    nonisolated public static func huggingFaceAPIURL(endpoint: HuggingFaceEndpoint, repo: String) throws -> URL {
        guard let url = URL(string: "\(endpoint.baseURL.normalizedAbsoluteString)/api/models/\(repo)") else {
            throw VTranslatorError.operationFailed("Invalid Hugging Face API URL for \(repo).")
        }
        return url
    }

    nonisolated public static func huggingFaceResolveURL(endpoint: HuggingFaceEndpoint, repo: String, file: String) throws -> URL {
        let isRetrain = repo == PiperVoiceCatalog.officialRepo && pinnedDigests[repo]?[file] != nil
        let revision = isRetrain ? piperRetrainRevision : (pinnedRevisions[repo] ?? "main")
        let encoded = file
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")

        guard let url = URL(string: "\(endpoint.baseURL.normalizedAbsoluteString)/\(repo)/resolve/\(revision)/\(encoded)") else {
            throw VTranslatorError.operationFailed("Invalid Hugging Face URL for \(repo)/\(file).")
        }
        return url
    }

    nonisolated private static func orderedHuggingFaceEndpoints(
        preferred: HuggingFaceEndpoint?,
        defaults: UserDefaults = .standard
    ) -> [HuggingFaceEndpoint] {
        let endpoints = configuredHuggingFaceEndpoints(defaults: defaults)
        guard let preferred else { return endpoints }
        return [preferred] + endpoints.filter { $0 != preferred }
    }

    public func refreshCacheState() async {
        await prepareDirectories()
        if modelRootDirectoryOverride == nil {
            adoptMisplacedSideloadedModelCaches()
            purgeRetiredModelCaches()
        }

        // One snapshot per refresh. Recheck only manifests that were actually repaired.
        var ready = Set<String>()
        for (model, kind) in knownModels {
            guard downloads.waiterCount(for: model.repo) == 0 else { continue }
            if verifyManifest(for: model, kind: kind)
                || (repairSideloadedManifestIfPossible(model: model, kind: kind)
                    && verifyManifest(for: model, kind: kind)) {
                ready.insert(model.repo)
            }
        }
        for (repo, state) in downloadStates where downloads.waiterCount(for: repo) == 0 {
            if (state == .ready) != ready.contains(repo) { downloadStates[repo] = nil }
        }
        if downloadedModels != ready {
            downloadedModels = ready
            persistDownloadedModels()
        }
        repairSelectedModelReferences()
        for (model, kind) in [(selectedWhisperModel, ModelKind.speech),
                              (selectedTranslationModel, .translation), (selectedTTSModel, .tts)] {
            guard !isDownloading(kind) else { continue }
            let next: ModelState = ready.contains(model.repo) ? .ready : .unloaded
            if state(for: kind) != next { setState(next, for: kind) }
        }
    }

    private func isDownloading(_ kind: ModelKind) -> Bool {
        switch state(for: kind) {
        case .loading, .downloading: return true
        default: return false
        }
    }

    private var knownModels: [(AIModelInfo, ModelKind)] {
        Self.whisperModels.map { ($0, .speech) }
            + Self.translationModels.map { ($0, .translation) }
            + Self.ttsModels.map { ($0, .tts) }
    }

    private func adoptMisplacedSideloadedModelCaches() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let misplacedRoots = [
            appSupport.appendingPathComponent("Models", isDirectory: true),
            appSupport.appendingPathComponent("VTranslator", isDirectory: true)
        ]
        for root in misplacedRoots {
            for (model, kind) in knownModels {
                let source = root
                    .appendingPathComponent(directoryName(for: kind), isDirectory: true)
                    .appendingPathComponent(safeRepoDirectoryName(model.repo), isDirectory: true)
                let destination = modelDirectory(for: model, kind: kind)
                adoptMisplacedCacheIfNeeded(source: source, destination: destination)
            }
        }
    }

    func purgeRetiredModelCaches() {
        let activeByDirectory: [(URL, [AIModelInfo])] = [
            (whisperDirectory, Self.whisperModels),
            (translationDirectory, Self.translationModels),
            (ttsDirectory, Self.ttsModels)
        ]
        let fm = FileManager.default
        for (directory, activeModels) in activeByDirectory {
            let allowed = Set(activeModels.map { safeRepoDirectoryName($0.repo) })
            guard let contents = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for item in contents where !allowed.contains(item.lastPathComponent) {
                try? fm.removeItem(at: item)
            }
        }
    }

    private func adoptMisplacedCacheIfNeeded(source: URL, destination: URL) {
        guard source.standardizedFileURL != destination.standardizedFileURL,
              FileManager.default.fileExists(atPath: source.appendingPathComponent("vtranslator-manifest.json").path),
              !FileManager.default.fileExists(atPath: destination.appendingPathComponent("vtranslator-manifest.json").path) else {
            return
        }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return
        }

        try? FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            do {
                try FileManager.default.copyItem(at: source, to: destination)
                try? FileManager.default.removeItem(at: source)
            } catch {
                try? FileManager.default.removeItem(at: destination)
            }
        }
    }

    // Keep trusted sizes across refreshes. Piper's optional voice packs change independently.
    private func recordedFileSizes(for model: AIModelInfo, kind: ModelKind) -> [String: Int64] {
        guard model.repo != Self.piperTTSPackRepo,
              let data = try? Data(contentsOf: manifestURL(for: model, kind: kind)),
              let previous = try? JSONDecoder().decode(ModelCacheManifest.self, from: data),
              previous.repo == model.repo else { return [:] }
        return previous.files.reduce(into: [:]) { $0[$1.path] = $1.bytes }
    }

    private func repairSideloadedManifestIfPossible(model: AIModelInfo, kind: ModelKind) -> Bool {
        let base = modelDirectory(for: model, kind: kind)
        var isDirectory: ObjCBool = false
        guard Self.pinnedRevisions[model.repo] == nil, !isDownloading(kind),
              FileManager.default.fileExists(atPath: base.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              hasRequiredSideloadedFiles(for: model, kind: kind, base: base) else { return false }

        let entries = currentManifestEntries(in: base)
        let sizes = recordedFileSizes(for: model, kind: kind)
        guard !entries.isEmpty, entries.allSatisfy({ entry in
            sizes[entry.path].map { $0 == entry.bytes } ?? true
        }) else { return false }
        let manifest = ModelCacheManifest(repo: model.repo, downloadedAt: Date(), files: entries)
        do {
            try JSONEncoder().encode(manifest).write(to: manifestURL(for: model, kind: kind), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func downloadSupplementaryPiperPack(model: AIModelInfo, destination: URL) async throws {
        let voices = PiperVoiceCatalog.supplementaryDefaultVoices
        var files: [ModelDownloadFile] = []
        var seenPaths = Set<String>()
        let officialListing = try await fetchHuggingFaceFiles(repo: PiperVoiceCatalog.officialRepo)
        let vtranslatorListing = try await fetchHuggingFaceFiles(repo: PiperVoiceCatalog.vtranslatorRepo)

        for voice in voices {
            let voiceListing = voice.sourceRepo == PiperVoiceCatalog.officialRepo ? officialListing : vtranslatorListing
            for (remotePath, localPath) in [(voice.sourceModelPath, voice.modelPath), (voice.sourceConfigPath, voice.configPath)] {
                if seenPaths.insert(localPath).inserted {
                    files.append(
                        ModelDownloadFile(
                            repo: voice.sourceRepo,
                            remotePath: remotePath,
                            localPath: localPath,
                            preferredEndpoint: voiceListing.endpoint
                        )
                    )
                }
            }
        }

        let remoteEspeakPrefix = "\(PiperVoiceCatalog.sharedEspeakSourcePath)/"
        let localEspeakPrefix = "\(PiperVoiceCatalog.sharedEspeakDataPath)/"
        for path in vtranslatorListing.files
        where !path.hasSuffix("/") && !path.hasPrefix(".git") && path.hasPrefix(remoteEspeakPrefix) {
            let localPath = localEspeakPrefix + String(path.dropFirst(remoteEspeakPrefix.count))
            if seenPaths.insert(localPath).inserted {
                files.append(
                    ModelDownloadFile(
                        repo: PiperVoiceCatalog.vtranslatorRepo,
                        remotePath: path,
                        localPath: localPath,
                        preferredEndpoint: vtranslatorListing.endpoint
                    )
                )
            }
        }

        guard !files.isEmpty else {
            throw VTranslatorError.operationFailed("No files were found for \(model.name).")
        }

        var completedBytes: Int64 = 0
        let startedAt = Date()
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let progress = Double(index) / Double(files.count)
            let elapsed = max(Date().timeIntervalSince(startedAt), 0.2)
            let mb = Double(completedBytes) / 1_000_000
            publishDownload(.downloading(progress: progress, speedMBs: mb / elapsed), model: model, kind: .tts)

            let localURL = try Self.cacheFileURL(for: file.localPath, in: destination)
            if FileManager.default.fileExists(atPath: localURL.path),
               let bytes = fileSize(localURL),
               bytes > 0,
               try await Self.matchesPinnedFile(localURL, repo: file.repo, path: file.remotePath),
               PiperVoiceDefinition.isUsableDownloadedFile(at: localURL, relativePath: file.localPath) {
                completedBytes += bytes
                continue
            }
            try? FileManager.default.removeItem(at: localURL)
            try FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await downloadRemoteFile(file, to: localURL)

            guard let bytes = fileSize(localURL), bytes > 0 else {
                throw VTranslatorError.operationFailed("Downloaded file is empty: \(file.remotePath)")
            }
            guard PiperVoiceDefinition.isUsableDownloadedFile(at: localURL, relativePath: file.localPath) else {
                try? FileManager.default.removeItem(at: localURL)
                throw VTranslatorError.operationFailed("Downloaded Piper file is invalid: \(file.remotePath)")
            }
            completedBytes += bytes
        }

        try writeManifestFromCurrentFiles(model: model, kind: .tts, destination: destination)
        publishDownload(.downloading(progress: 1.0, speedMBs: 0), model: model, kind: .tts)
    }

    private func hasRequiredSideloadedFiles(for model: AIModelInfo, kind: ModelKind, base: URL) -> Bool {
        if kind == .tts, model.repo == Self.piperTTSPackRepo {
            return PiperVoiceCatalog.hasAllSupplementaryVoices(root: base)
        }
        guard let requiredPaths = requiredSideloadedFiles(for: model, kind: kind) else {
            return false
        }
        return requiredPaths.allSatisfy { hasUsableModelCacheFile(base.appendingPathComponent($0)) }
    }

    nonisolated public static func ggufModelFileURL(in directory: URL, repo: String) -> URL? {
        let preferredName: String?
        switch repo {
        case qwen3ASRGGUFRepo:
            preferredName = "qwen3-asr-0.6b-q4_k.gguf"
        default:
            preferredName = nil
        }
        if let preferredName {
            let candidate = directory.appendingPathComponent(preferredName)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        let entries = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return entries.first { $0.pathExtension.lowercased() == "gguf" }
    }

    private func requiredSideloadedFiles(for model: AIModelInfo, kind: ModelKind) -> [String]? {
        switch model.repo {
        case Self.metaMMSTTSRepo:
            return [
                "eng/model.onnx",
                "eng/tokens.txt",
                "ind/model.onnx",
                "ind/tokens.txt",
                "tha/model.onnx",
                "tha/tokens.txt",
                "vie/model.onnx",
                "vie/tokens.txt",
                "zlm/model.onnx",
                "zlm/tokens.txt"
            ]
        default:
            if let knownFiles = Self.knownHuggingFaceFiles[model.repo] {
                return knownFiles.filter { !$0.hasSuffix("/") && !$0.hasPrefix("README") }
            }
            return nil
        }
    }

    private func currentManifestEntries(in base: URL) -> [ModelCacheManifest.FileEntry] {
        guard let enumerator = FileManager.default.enumerator(
            at: base,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let basePath = base.standardizedFileURL.path
        return enumerator.compactMap { item -> ModelCacheManifest.FileEntry? in
            guard let url = item as? URL,
                  url.lastPathComponent != "vtranslator-manifest.json",
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let bytes = fileSize(url),
                  bytes > 0 else {
                return nil
            }

            let path = url.standardizedFileURL.path
            guard path.hasPrefix(basePath + "/") else { return nil }
            let relativePath = String(path.dropFirst(basePath.count + 1))
            return .init(path: relativePath, bytes: bytes)
        }
        .sorted { $0.path < $1.path }
    }

    private func writeManifestFromCurrentFiles(model: AIModelInfo, kind: ModelKind, destination: URL) throws {
        let entries = currentManifestEntries(in: destination)
        let manifest = ModelCacheManifest(repo: model.repo, downloadedAt: Date(), files: entries)
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: manifestURL(for: model, kind: kind), options: [.atomic])
    }

    private func repairSelectedModelReferences() {
        if !isDownloading(.speech), !downloadedModels.contains(selectedWhisperModel.repo),
           let cachedModel = Self.whisperModels.first(where: { downloadedModels.contains($0.repo) }) {
            selectedWhisperModel = cachedModel
            defaults.set(cachedModel.repo, forKey: whisperSelectionKey)
        }

        // Keep the user's translation choice even when another package is already cached.
        if !isDownloading(.tts), !downloadedModels.contains(selectedTTSModel.repo),
           let cachedModel = Self.ttsModels.first(where: { downloadedModels.contains($0.repo) }) {
            selectedTTSModel = cachedModel
            defaults.set(cachedModel.repo, forKey: ttsSelectionKey)
        }
    }

    private func hasNonEmptyFile(_ url: URL) -> Bool {
        hasUsableModelCacheFile(url)
    }

    private func hasUsableModelCacheFile(_ url: URL) -> Bool {
        guard (fileSize(url) ?? 0) > 0 else { return false }
        return hasReadableModelHeader(url)
    }

    private func hasReadableModelHeader(_ url: URL) -> Bool {
        guard let prefix = firstBytes(at: url, count: 2), !prefix.isEmpty else { return false }
        return prefix != Data("VT".utf8)
    }

    nonisolated static func cacheFileURL(for path: String, in directory: URL) throws -> URL {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, !path.contains("\0"), !path.contains("\\"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw VTranslatorError.operationFailed("Invalid model file path.")
        }
        return directory.appendingPathComponent(path, isDirectory: false)
    }

    private func firstBytes(at url: URL, count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }

    private func prepareDirectories() async {
        try? FileManager.default.createDirectory(at: whisperDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: translationDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: ttsDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: appleAvailabilityDirectory, withIntermediateDirectories: true)
    }

    private func verifyManifest(for model: AIModelInfo, kind: ModelKind) -> Bool {
        let url = manifestURL(for: model, kind: kind)
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(ModelCacheManifest.self, from: data),
              manifest.repo == model.repo,
              !manifest.files.isEmpty else {
            return false
        }

        let base = modelDirectory(for: model, kind: kind)
        guard hasRequiredSideloadedFiles(for: model, kind: kind, base: base) else {
            return false
        }
        return manifest.files.allSatisfy { entry in
            guard let localURL = try? Self.cacheFileURL(for: entry.path, in: base) else { return false }
            return (fileSize(localURL) ?? -1) == entry.bytes && entry.bytes > 0
        }
    }

    private func persistDownloadedModels() {
        defaults.set(Array(downloadedModels).sorted(), forKey: downloadedKey)
    }

    private func safeRepoDirectoryName(_ repo: String) -> String {
        repo.replacingOccurrences(of: "/", with: "__")
            .replacingOccurrences(of: ":", with: "_")
    }

    private func fileSize(_ url: URL) -> Int64? {
        guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else {
            return nil
        }
        return size.int64Value
    }

    private func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        return total
    }
}

private extension URL {
    var normalizedAbsoluteString: String {
        absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
