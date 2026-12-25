import Foundation
import Combine

public struct TranslationHistoryRecord: Codable, Equatable, Identifiable {
    public let id: UUID
    public let mode: TranslationMode
    public let sourceText: String
    public let translatedText: String
    public let sourceLanguageCode: String
    public let targetLanguageCode: String
    public let provider: AIBackendProvider?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        mode: TranslationMode,
        sourceText: String,
        translatedText: String,
        sourceLanguageCode: String,
        targetLanguageCode: String,
        provider: AIBackendProvider?,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.mode = mode
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.provider = provider
        self.timestamp = timestamp
    }
}

@MainActor
public final class TranslationHistoryStore: ObservableObject {
    public static let shared = TranslationHistoryStore()

    @Published public private(set) var records: [TranslationHistoryRecord] = []

    public static let maxRecordCount = 100
    private let defaults: UserDefaults
    private let storageKey = "VTranslator.TranslationHistory.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }

    public func append(_ record: TranslationHistoryRecord) {
        reload()
        records.removeAll { existing in
            existing.mode == record.mode
                && existing.sourceText == record.sourceText
                && existing.translatedText == record.translatedText
                && existing.sourceLanguageCode == record.sourceLanguageCode
                && existing.targetLanguageCode == record.targetLanguageCode
        }
        records.insert(record, at: 0)
        if records.count > Self.maxRecordCount {
            records = Array(records.prefix(Self.maxRecordCount))
        }
        persist()
    }

    public func append(result: TranslationResult, mode: TranslationMode, timestamp: Date = Date()) {
        append(
            TranslationHistoryRecord(
                mode: mode,
                sourceText: result.sourceText,
                translatedText: result.translatedText,
                sourceLanguageCode: result.sourceLanguage.code,
                targetLanguageCode: result.targetLanguage.code,
                provider: result.provider,
                timestamp: timestamp
            )
        )
    }

    public func clear() {
        records.removeAll()
        defaults.removeObject(forKey: storageKey)
    }

    public func remove(id: UUID) {
        remove(ids: [id])
    }

    public func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        reload()
        records.removeAll { ids.contains($0.id) }
        persist()
    }

    public func reload() {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([TranslationHistoryRecord].self, from: data) else {
            records = []
            return
        }
        records = Array(decoded.prefix(Self.maxRecordCount))
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
