import Foundation
import Combine

public final class TextTranslationSessionStore: ObservableObject {
    public static let shared = TextTranslationSessionStore()

    private let defaults: UserDefaults
    private let storageKey = "VTranslator.TextTranslationSession.v1"

    @Published public var inputText: String = ""
    @Published public var primaryOutputText: String = ""
    @Published public var bridgeOutputText: String = ""
    @Published public var sourceCode: String?
    @Published public var targetCode: String?
    @Published public var bridgeCode: String?
    @Published public var hasTranslationResult: Bool = false
    @Published public var lastSavedAt: Date?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    public func save(
        input: String,
        primaryOutput: String,
        bridgeOutput: String,
        source: String,
        target: String,
        bridge: String
    ) {
        guard input != inputText || primaryOutput != primaryOutputText || bridgeOutput != bridgeOutputText
                || source != sourceCode || target != targetCode || bridge != bridgeCode else { return }
        self.inputText = input
        self.primaryOutputText = primaryOutput
        self.bridgeOutputText = bridgeOutput
        self.sourceCode = source
        self.targetCode = target
        self.bridgeCode = bridge
        self.hasTranslationResult = !primaryOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.lastSavedAt = Date()
        persist()
    }

    public func clear() {
        self.inputText = ""
        self.primaryOutputText = ""
        self.bridgeOutputText = ""
        self.sourceCode = nil
        self.targetCode = nil
        self.bridgeCode = nil
        self.hasTranslationResult = false
        self.lastSavedAt = nil
        defaults.removeObject(forKey: storageKey)
    }

    private func persist() {
        let payload: [String: String] = [
            "input": inputText,
            "primaryOutput": primaryOutputText,
            "bridgeOutput": bridgeOutputText,
            "sourceCode": sourceCode ?? "",
            "targetCode": targetCode ?? "",
            "bridgeCode": bridgeCode ?? ""
        ]
        if let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: storageKey)
        }
    }

    private func load() {
        guard let data = defaults.data(forKey: storageKey),
              let payload = try? JSONDecoder().decode([String: String].self, from: data) else {
            return
        }
        self.inputText = payload["input"] ?? ""
        self.primaryOutputText = payload["primaryOutput"] ?? ""
        self.bridgeOutputText = payload["bridgeOutput"] ?? ""
        let src = payload["sourceCode"] ?? ""
        let tgt = payload["targetCode"] ?? ""
        let brg = payload["bridgeCode"] ?? ""
        self.sourceCode = src.isEmpty ? nil : src
        self.targetCode = tgt.isEmpty ? nil : tgt
        self.bridgeCode = brg.isEmpty ? nil : brg
        self.hasTranslationResult = !self.primaryOutputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
