import XCTest
@testable import VTranslator

final class TranslationHistoryStoreTests: XCTestCase {
    @MainActor
    func testStaleWriterPreservesOtherModesAndDoesNotRestoreDeletedRecords() async throws {
        let suite = "HistoryRegression.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = TranslationHistoryStore(defaults: defaults)
        let second = TranslationHistoryStore(defaults: defaults)
        let a = record("first", mode: .textTranslation)
        let b = record("second", mode: .liveTranslate)
        let c = record("third", mode: .copyIsland)

        first.append(a)
        second.append(b)
        XCTAssertEqual(second.records.map(\.id), [b.id, a.id])
        first.remove(id: a.id)
        second.append(c)
        XCTAssertEqual(second.records.map(\.id), [c.id, b.id])

        first.clear()
        second.append(a)
        XCTAssertEqual(second.records.map(\.id), [a.id])
    }

    @MainActor
    func testBatchRemovalUsesStableIDsAndPersistsSurvivors() async throws {
        let suite = "HistoryRegression.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranslationHistoryStore(defaults: defaults)
        for index in 0..<5 { store.append(record("\(index)")) }
        let before = store.records
        store.remove(ids: [before[1].id, before[3].id, before[4].id])
        XCTAssertEqual(store.records.map(\.id), [before[0].id, before[2].id])
        XCTAssertEqual(TranslationHistoryStore(defaults: defaults).records, store.records)
    }

    @MainActor
    func testDeduplicationAndLimitSurviveInterleavedWriters() async throws {
        let suite = "HistoryRegression.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = TranslationHistoryStore(defaults: defaults)
        let second = TranslationHistoryStore(defaults: defaults)
        for index in 0..<120 {
            (index.isMultiple(of: 2) ? first : second).append(record("\(index)"))
        }
        first.append(record("119"))
        XCTAssertEqual(first.records.count, TranslationHistoryStore.maxRecordCount)
        XCTAssertEqual(first.records.first?.sourceText, "119")
        XCTAssertEqual(Set(first.records.map(\.sourceText)).count, 100)
        second.reload()
        XCTAssertEqual(second.records, first.records)
    }

    private func record(_ text: String, mode: TranslationMode = .textTranslation) -> TranslationHistoryRecord {
        TranslationHistoryRecord(
            mode: mode, sourceText: text, translatedText: "译文 \(text)",
            sourceLanguageCode: "en", targetLanguageCode: "zh", provider: .mlxLLM
        )
    }
}
