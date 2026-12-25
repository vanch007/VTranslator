import Foundation

public struct AppSettingsSnapshot: Codable, Equatable {
    public var nickname: String
    public var avatarPath: String
    public var appLanguageCode: String
    public var primaryLanguageCode: String
    public var partnerLanguageCode: String
    public var textTranslationBridgeLanguageCode: String
    public var enableLowQualityLanguages: Bool
    public var commonLanguageCodes: [String]
    public var showOriginalText: Bool
    public var copyIslandEnabled: Bool
    public var speechBackendPreference: SpeechBackendPreference
    public var asrLanguagePreferences: [String: ASRLanguagePreference]
    public var backendPreference: AIBackendPreference
    public var translationLanguagePreferences: [String: TranslationLanguagePreference]
    public var micSensitivity: Double
    public var speechTimeoutSeconds: Double
    public var preSpeechBufferSeconds: Double
    public var liveDeepFilterNetEnabled: Bool
    /// Live Translate owns its ASR model choice instead of inheriting the global Hear/Smart routing.
    public var liveASRModelRepo: String
    public var beamSize: Int
    public var autoSpeakTranslations: Bool
    public var manualWalkieMode: Bool
    public var ttsBackendPreference: TTSBackendPreference
    public var ttsLanguagePreferences: [String: TTSLanguagePreference]
    public var ttsVoiceName: String
    public var systemTTSRate: Double
    public var systemTTSPitch: Double
    public var mlxTTSTemperature: Double

    public static let defaultValue = AppSettingsSnapshot(
        nickname: "VTranslator",
        avatarPath: "",
        appLanguageCode: "en",
        primaryLanguageCode: "en",
        partnerLanguageCode: "zh",
        textTranslationBridgeLanguageCode: "en",
        enableLowQualityLanguages: false,
        commonLanguageCodes: LanguageCatalog.defaultCommonLanguageCodes,
        showOriginalText: true,
        copyIslandEnabled: true,
        speechBackendPreference: .hybrid,
        asrLanguagePreferences: [:],
        backendPreference: .hybrid,
        translationLanguagePreferences: [:],
        micSensitivity: 0.45,
        speechTimeoutSeconds: 2.0,
        preSpeechBufferSeconds: 0.5,
        liveDeepFilterNetEnabled: false,
        liveASRModelRepo: ModelManager.qwen3ASRGGUFRepo,
        beamSize: 3,
        autoSpeakTranslations: true,
        manualWalkieMode: true,
        ttsBackendPreference: .hybrid,
        ttsLanguagePreferences: [:],
        ttsVoiceName: "",
        systemTTSRate: 0.5,
        systemTTSPitch: 1.0,
        mlxTTSTemperature: 0.6
    )

    private enum CodingKeys: String, CodingKey {
        case nickname
        case avatarPath
        case appLanguageCode
        case primaryLanguageCode
        case partnerLanguageCode
        case textTranslationBridgeLanguageCode
        case enableLowQualityLanguages
        case commonLanguageCodes
        case showOriginalText
        case copyIslandEnabled
        case speechBackendPreference
        case asrLanguagePreferences
        case backendPreference
        case translationLanguagePreferences
        case micSensitivity
        case speechTimeoutSeconds
        case preSpeechBufferSeconds
        case liveDeepFilterNetEnabled
        case liveASRModelRepo
        case beamSize
        case autoSpeakTranslations
        case manualWalkieMode
        case ttsBackendPreference
        case ttsLanguagePreferences
        case ttsVoiceName
        case systemTTSRate
        case systemTTSPitch
        case mlxTTSTemperature
    }

    public init(
        nickname: String,
        avatarPath: String,
        appLanguageCode: String,
        primaryLanguageCode: String,
        partnerLanguageCode: String,
        textTranslationBridgeLanguageCode: String,
        enableLowQualityLanguages: Bool,
        commonLanguageCodes: [String] = LanguageCatalog.defaultCommonLanguageCodes,
        showOriginalText: Bool,
        copyIslandEnabled: Bool,
        speechBackendPreference: SpeechBackendPreference,
        asrLanguagePreferences: [String: ASRLanguagePreference] = [:],
        backendPreference: AIBackendPreference,
        translationLanguagePreferences: [String: TranslationLanguagePreference] = [:],
        micSensitivity: Double,
        speechTimeoutSeconds: Double,
        preSpeechBufferSeconds: Double,
        liveDeepFilterNetEnabled: Bool = false,
        liveASRModelRepo: String = ModelManager.qwen3ASRGGUFRepo,
        beamSize: Int,
        autoSpeakTranslations: Bool,
        manualWalkieMode: Bool,
        ttsBackendPreference: TTSBackendPreference,
        ttsLanguagePreferences: [String: TTSLanguagePreference] = [:],
        ttsVoiceName: String,
        systemTTSRate: Double,
        systemTTSPitch: Double,
        mlxTTSTemperature: Double
    ) {
        self.nickname = nickname
        self.avatarPath = avatarPath
        self.appLanguageCode = appLanguageCode
        self.primaryLanguageCode = primaryLanguageCode
        self.partnerLanguageCode = partnerLanguageCode
        self.textTranslationBridgeLanguageCode = textTranslationBridgeLanguageCode
        self.enableLowQualityLanguages = enableLowQualityLanguages
        self.commonLanguageCodes = commonLanguageCodes
        self.showOriginalText = showOriginalText
        self.copyIslandEnabled = copyIslandEnabled
        self.speechBackendPreference = speechBackendPreference
        self.asrLanguagePreferences = asrLanguagePreferences
        self.backendPreference = backendPreference
        self.translationLanguagePreferences = translationLanguagePreferences
        self.micSensitivity = micSensitivity
        self.speechTimeoutSeconds = speechTimeoutSeconds
        self.preSpeechBufferSeconds = preSpeechBufferSeconds
        self.liveDeepFilterNetEnabled = liveDeepFilterNetEnabled
        self.liveASRModelRepo = liveASRModelRepo
        self.beamSize = beamSize
        self.autoSpeakTranslations = autoSpeakTranslations
        self.manualWalkieMode = manualWalkieMode
        self.ttsBackendPreference = ttsBackendPreference
        self.ttsLanguagePreferences = ttsLanguagePreferences
        self.ttsVoiceName = ttsVoiceName
        self.systemTTSRate = systemTTSRate
        self.systemTTSPitch = systemTTSPitch
        self.mlxTTSTemperature = mlxTTSTemperature
    }

    public init(from decoder: Decoder) throws {
        let defaults = Self.defaultValue
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nickname = try container.decodeIfPresent(String.self, forKey: .nickname) ?? defaults.nickname
        avatarPath = try container.decodeIfPresent(String.self, forKey: .avatarPath) ?? defaults.avatarPath
        appLanguageCode = try container.decodeIfPresent(String.self, forKey: .appLanguageCode) ?? defaults.appLanguageCode
        primaryLanguageCode = try container.decodeIfPresent(String.self, forKey: .primaryLanguageCode) ?? defaults.primaryLanguageCode
        partnerLanguageCode = try container.decodeIfPresent(String.self, forKey: .partnerLanguageCode) ?? defaults.partnerLanguageCode
        textTranslationBridgeLanguageCode = try container.decodeIfPresent(String.self, forKey: .textTranslationBridgeLanguageCode) ?? defaults.textTranslationBridgeLanguageCode
        enableLowQualityLanguages = try container.decodeIfPresent(Bool.self, forKey: .enableLowQualityLanguages) ?? defaults.enableLowQualityLanguages
        commonLanguageCodes = try container.decodeIfPresent([String].self, forKey: .commonLanguageCodes) ?? defaults.commonLanguageCodes
        showOriginalText = try container.decodeIfPresent(Bool.self, forKey: .showOriginalText) ?? defaults.showOriginalText
        copyIslandEnabled = try container.decodeIfPresent(Bool.self, forKey: .copyIslandEnabled) ?? defaults.copyIslandEnabled
        speechBackendPreference = try container.decodeIfPresent(SpeechBackendPreference.self, forKey: .speechBackendPreference) ?? defaults.speechBackendPreference
        asrLanguagePreferences = try container.decodeIfPresent(
            [String: ASRLanguagePreference].self,
            forKey: .asrLanguagePreferences
        ) ?? defaults.asrLanguagePreferences
        backendPreference = try container.decodeIfPresent(AIBackendPreference.self, forKey: .backendPreference) ?? defaults.backendPreference
        translationLanguagePreferences = try container.decodeIfPresent(
            [String: TranslationLanguagePreference].self,
            forKey: .translationLanguagePreferences
        ) ?? defaults.translationLanguagePreferences
        micSensitivity = try container.decodeIfPresent(Double.self, forKey: .micSensitivity) ?? defaults.micSensitivity
        speechTimeoutSeconds = try container.decodeIfPresent(Double.self, forKey: .speechTimeoutSeconds) ?? defaults.speechTimeoutSeconds
        preSpeechBufferSeconds = try container.decodeIfPresent(Double.self, forKey: .preSpeechBufferSeconds) ?? defaults.preSpeechBufferSeconds
        liveDeepFilterNetEnabled = try container.decodeIfPresent(Bool.self, forKey: .liveDeepFilterNetEnabled) ?? defaults.liveDeepFilterNetEnabled
        liveASRModelRepo = try container.decodeIfPresent(String.self, forKey: .liveASRModelRepo) ?? defaults.liveASRModelRepo
        beamSize = try container.decodeIfPresent(Int.self, forKey: .beamSize) ?? defaults.beamSize
        autoSpeakTranslations = try container.decodeIfPresent(Bool.self, forKey: .autoSpeakTranslations) ?? defaults.autoSpeakTranslations
        manualWalkieMode = try container.decodeIfPresent(Bool.self, forKey: .manualWalkieMode) ?? defaults.manualWalkieMode
        ttsBackendPreference = try container.decodeIfPresent(TTSBackendPreference.self, forKey: .ttsBackendPreference) ?? defaults.ttsBackendPreference
        ttsLanguagePreferences = try container.decodeIfPresent(
            [String: TTSLanguagePreference].self,
            forKey: .ttsLanguagePreferences
        ) ?? defaults.ttsLanguagePreferences
        ttsVoiceName = try container.decodeIfPresent(String.self, forKey: .ttsVoiceName) ?? defaults.ttsVoiceName
        systemTTSRate = try container.decodeIfPresent(Double.self, forKey: .systemTTSRate) ?? defaults.systemTTSRate
        systemTTSPitch = try container.decodeIfPresent(Double.self, forKey: .systemTTSPitch) ?? defaults.systemTTSPitch
        mlxTTSTemperature = try container.decodeIfPresent(Double.self, forKey: .mlxTTSTemperature) ?? defaults.mlxTTSTemperature
        normalizeEngineSelections()
    }

    public mutating func normalizeEngineSelections() {
        normalizeCommonLanguages()

        if backendPreference == .appleFoundationModels || backendPreference == .appleNative {
            backendPreference = .appleTranslation
        }
        if speechBackendPreference == .moonshine {
            speechBackendPreference = .mlxAudio
        }
        if ttsBackendPreference == .moonshine {
            ttsBackendPreference = .piper
        }
        if ModelManager.whisperModel(repo: liveASRModelRepo) == nil {
            liveASRModelRepo = Self.defaultValue.liveASRModelRepo
        } else if !Self.isSelectableLiveASRModelRepo(liveASRModelRepo) {
            liveASRModelRepo = Self.defaultValue.liveASRModelRepo
        }
        var normalizedASRPreferences: [String: ASRLanguagePreference] = [:]
        for (languageCode, preference) in asrLanguagePreferences where preference.backend != .hybrid {
            let backend: SpeechBackendPreference = preference.backend == .moonshine ? .mlxAudio : preference.backend
            let modelRepo = preference.modelRepo.map { ModelManager.normalizedSpeechDefault(from: $0) }
            if backend == .mlxAudio, let modelRepo,
               !EngineCapabilityMatrix.supportsMLXAudioASR(languageCode: languageCode, modelRepo: modelRepo) { continue }
            normalizedASRPreferences[EngineCapabilityMatrix.normalizedLanguageCode(languageCode)] = ASRLanguagePreference(
                backend: backend,
                modelRepo: modelRepo
            )
        }
        asrLanguagePreferences = normalizedASRPreferences

        var normalizedTranslationPreferences: [String: TranslationLanguagePreference] = [:]
        for (key, preference) in translationLanguagePreferences where preference.backend != .hybrid {
            let resolvedRepo = preference.backend == .mlxLocal
                ? ModelManager.hyMT3Repo
                : preference.modelRepo
            guard let pair = Self.decodeTranslationPreferenceKey(key) else { continue }
            let backend: AIBackendPreference
            switch preference.backend {
            case .appleFoundationModels, .appleNative:
                backend = .appleTranslation
            default:
                backend = preference.backend
            }
            normalizedTranslationPreferences[
                Self.translationPreferenceKey(source: pair.source, target: pair.target)
            ] = TranslationLanguagePreference(
                backend: backend,
                modelRepo: resolvedRepo
            )
        }
        translationLanguagePreferences = normalizedTranslationPreferences

        var normalizedTTSPreferences: [String: TTSLanguagePreference] = [:]
        for (languageCode, preference) in ttsLanguagePreferences where preference.backend != .hybrid {
            guard preference.backend != .moonshine else { continue }
            if let repo = preference.modelRepo, ModelManager.ttsModel(repo: repo) == nil { continue }
            normalizedTTSPreferences[EngineCapabilityMatrix.normalizedLanguageCode(languageCode)] = TTSLanguagePreference(
                backend: preference.backend,
                modelRepo: preference.modelRepo,
                voiceID: preference.voiceID
            )
        }
        ttsLanguagePreferences = normalizedTTSPreferences
    }

    public mutating func migrateToExplicitEngineDefaults() {
        if backendPreference == .appleFoundationModels || backendPreference == .appleNative {
            backendPreference = .appleTranslation
        }
        if speechBackendPreference == .moonshine {
            speechBackendPreference = .mlxAudio
        }
        if ttsBackendPreference == .moonshine {
            ttsBackendPreference = .piper
        }
    }

    public mutating func migrateToRecommendedProductionDefaults() {
        speechBackendPreference = .hybrid
        backendPreference = .hybrid
        ttsBackendPreference = .hybrid
    }

    public mutating func migrateToFaceToFaceSpeedDefaults() {
        ttsBackendPreference = .hybrid
        ttsLanguagePreferences.removeAll()
    }

    private mutating func normalizeCommonLanguages() {
        let availableCodes = Set(
            LanguageCatalog.languages(includeLowQuality: true).map {
                EngineCapabilityMatrix.normalizedLanguageCode($0.code)
            }
        )
        var seen = Set<String>()
        commonLanguageCodes = commonLanguageCodes.compactMap { code in
            let normalized = EngineCapabilityMatrix.normalizedLanguageCode(code)
            guard availableCodes.contains(normalized), !seen.contains(normalized) else { return nil }
            seen.insert(normalized)
            return normalized
        }
        if commonLanguageCodes.count < 2 {
            commonLanguageCodes = LanguageCatalog.defaultCommonLanguageCodes.filter {
                availableCodes.contains(EngineCapabilityMatrix.normalizedLanguageCode($0))
            }
        }
        if !commonLanguageCodes.contains(EngineCapabilityMatrix.normalizedLanguageCode(primaryLanguageCode)) {
            primaryLanguageCode = commonLanguageCodes.first ?? "en"
        }
        if !commonLanguageCodes.contains(EngineCapabilityMatrix.normalizedLanguageCode(partnerLanguageCode))
            || partnerLanguageCode == primaryLanguageCode {
            partnerLanguageCode = commonLanguageCodes.first { $0 != primaryLanguageCode }
                ?? commonLanguageCodes.first
                ?? "zh"
        }
        if !commonLanguageCodes.contains(EngineCapabilityMatrix.normalizedLanguageCode(textTranslationBridgeLanguageCode)) {
            textTranslationBridgeLanguageCode = "en"
        }
    }

    public func asrLanguagePreference(for languageCode: String) -> ASRLanguagePreference? {
        asrLanguagePreferences[EngineCapabilityMatrix.normalizedLanguageCode(languageCode)]
    }

    public var liveASRModel: AIModelInfo {
        ModelManager.whisperModel(repo: liveASRModelRepo) ?? ModelManager.qwen3ASRGGUFModel
    }

    public mutating func setLiveASRModel(_ model: AIModelInfo) {
        guard Self.isSelectableLiveASRModelRepo(model.repo) else {
            liveASRModelRepo = ModelManager.qwen3ASRGGUFRepo
            return
        }
        liveASRModelRepo = model.repo
    }

    public nonisolated static func isSelectableLiveASRModelRepo(_ repo: String) -> Bool {
        ModelManager.whisperModel(repo: repo) != nil
    }

    public mutating func setASRLanguagePreference(
        _ preference: ASRLanguagePreference?,
        for languageCode: String
    ) {
        let normalized = EngineCapabilityMatrix.normalizedLanguageCode(languageCode)
        guard let preference, preference.backend != .hybrid else {
            asrLanguagePreferences.removeValue(forKey: normalized)
            return
        }
        asrLanguagePreferences[normalized] = preference
    }

    public func ttsLanguagePreference(for languageCode: String) -> TTSLanguagePreference? {
        ttsLanguagePreferences[EngineCapabilityMatrix.normalizedLanguageCode(languageCode)]
    }

    public mutating func setTTSLanguagePreference(
        _ preference: TTSLanguagePreference?,
        for languageCode: String
    ) {
        let normalized = EngineCapabilityMatrix.normalizedLanguageCode(languageCode)
        guard let preference, preference.backend != .hybrid else {
            ttsLanguagePreferences.removeValue(forKey: normalized)
            return
        }
        ttsLanguagePreferences[normalized] = preference
    }

    public static func translationPreferenceKey(source: String, target: String) -> String {
        "\(EngineCapabilityMatrix.normalizedLanguageCode(source))->\(EngineCapabilityMatrix.normalizedLanguageCode(target))"
    }

    public static func decodeTranslationPreferenceKey(_ key: String) -> (source: String, target: String)? {
        let parts = key.components(separatedBy: "->")
        guard parts.count == 2 else { return nil }
        return (
            EngineCapabilityMatrix.normalizedLanguageCode(parts[0]),
            EngineCapabilityMatrix.normalizedLanguageCode(parts[1])
        )
    }

    public func translationLanguagePreference(
        source sourceCode: String,
        target targetCode: String
    ) -> TranslationLanguagePreference? {
        translationLanguagePreferences[
            Self.translationPreferenceKey(source: sourceCode, target: targetCode)
        ]
    }

    public mutating func setTranslationLanguagePreference(
        _ preference: TranslationLanguagePreference?,
        source sourceCode: String,
        target targetCode: String
    ) {
        let key = Self.translationPreferenceKey(source: sourceCode, target: targetCode)
        guard let preference, preference.backend != .hybrid else {
            translationLanguagePreferences.removeValue(forKey: key)
            return
        }
        translationLanguagePreferences[key] = preference
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    private let defaults: UserDefaults
    private let storageKey = "VTranslator.AppSettings.v1"
    private let engineSelectionMigrationKey = "VTranslator.EngineSelectionV2.v1"
    private let fastTTSDefaultMigrationKey = "VTranslator.FastTTSDefault.v1"
    private let recommendedDefaultMigrationKey = "VTranslator.RecommendedDefaults.AppleSpeechHyMT2SystemTTS.v1"
    private let asrPriorityMigrationKey = "VTranslator.ASRPriority.SenseVoiceMoonshineApple.v1"
    private let piperTTSDefaultMigrationKey = "VTranslator.PiperTTSDefault.v1"
    private let removedMossTTSMigrationKey = "VTranslator.RemovedMossTTS.v1"
    private let removedMoonshineTTSMigrationKey = "VTranslator.RemovedMoonshineTTS.v1"
    private let removedMoonshineASRMigrationKey = "VTranslator.RemovedMoonshineASR.v1"
    private let indonesianCommonLanguageMigrationKey = "VTranslator.CommonLanguages.Indonesian.v1"
    private let southeastAsiaCommonLanguageMigrationKey = "VTranslator.CommonLanguages.SoutheastAsia.v1"
    private let faceToFaceSpeedDefaultsMigrationKey = "VTranslator.FaceToFaceSpeedDefaults.v1"

    @Published public var snapshot: AppSettingsSnapshot {
        didSet { persist() }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let stored = try? JSONDecoder().decode(AppSettingsSnapshot.self, from: data) {
            var normalized = stored
            normalized.normalizeEngineSelections()
            if !defaults.bool(forKey: engineSelectionMigrationKey) {
                normalized.migrateToExplicitEngineDefaults()
            }
            snapshot = normalized
        } else {
            snapshot = .defaultValue
        }
        if !defaults.bool(forKey: fastTTSDefaultMigrationKey),
           snapshot.ttsBackendPreference == .mlxAudio {
            snapshot.ttsBackendPreference = .system
        }
        if !defaults.bool(forKey: recommendedDefaultMigrationKey) {
            snapshot.migrateToRecommendedProductionDefaults()
        }
        if !defaults.bool(forKey: asrPriorityMigrationKey) {
            snapshot.speechBackendPreference = .hybrid
        }
        if !defaults.bool(forKey: piperTTSDefaultMigrationKey),
           snapshot.ttsBackendPreference == .mlxAudio {
            snapshot.ttsBackendPreference = .piper
        }
        if !defaults.bool(forKey: removedMossTTSMigrationKey),
           snapshot.ttsBackendPreference == .mlxAudio {
            snapshot.ttsBackendPreference = .piper
        }
        if !defaults.bool(forKey: removedMoonshineTTSMigrationKey),
           snapshot.ttsBackendPreference == .moonshine {
            snapshot.ttsBackendPreference = .piper
        }
        if !defaults.bool(forKey: removedMoonshineASRMigrationKey) {
            snapshot.normalizeEngineSelections()
        }
        if !defaults.bool(forKey: indonesianCommonLanguageMigrationKey),
           snapshot.commonLanguageCodes == ["en", "zh", "vi"] {
            snapshot.commonLanguageCodes.append("id")
        }
        let normalizedCommonLanguageCodes = snapshot.commonLanguageCodes.map(EngineCapabilityMatrix.normalizedLanguageCode)
        if !defaults.bool(forKey: southeastAsiaCommonLanguageMigrationKey),
           normalizedCommonLanguageCodes == ["en", "zh", "vi", "id"] {
            snapshot.commonLanguageCodes = LanguageCatalog.defaultCommonLanguageCodes
        }
        if !defaults.bool(forKey: faceToFaceSpeedDefaultsMigrationKey) {
            snapshot.migrateToFaceToFaceSpeedDefaults()
        }
        defaults.set(true, forKey: engineSelectionMigrationKey)
        defaults.set(true, forKey: fastTTSDefaultMigrationKey)
        defaults.set(true, forKey: recommendedDefaultMigrationKey)
        defaults.set(true, forKey: asrPriorityMigrationKey)
        defaults.set(true, forKey: piperTTSDefaultMigrationKey)
        defaults.set(true, forKey: removedMossTTSMigrationKey)
        defaults.set(true, forKey: removedMoonshineTTSMigrationKey)
        defaults.set(true, forKey: removedMoonshineASRMigrationKey)
        defaults.set(true, forKey: indonesianCommonLanguageMigrationKey)
        defaults.set(true, forKey: southeastAsiaCommonLanguageMigrationKey)
        defaults.set(true, forKey: faceToFaceSpeedDefaultsMigrationKey)
        persist()
    }

    public var nickname: String {
        get { snapshot.nickname }
        set { snapshot.nickname = newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "VTranslator" : newValue }
    }

    public var appLanguage: AppLanguage {
        interfaceLanguage(for: snapshot.appLanguageCode)
    }

    public var primaryLanguage: AppLanguage {
        LanguageCatalog.language(for: snapshot.primaryLanguageCode, includeLowQuality: snapshot.enableLowQualityLanguages)
    }

    public var partnerLanguage: AppLanguage {
        LanguageCatalog.language(for: snapshot.partnerLanguageCode, includeLowQuality: snapshot.enableLowQualityLanguages)
    }

    public var languages: [AppLanguage] {
        LanguageCatalog.languages(includeLowQuality: snapshot.enableLowQualityLanguages)
    }

    public var commonLanguages: [AppLanguage] {
        let filtered = LanguageCatalog.languages(
            matching: snapshot.commonLanguageCodes,
            includeLowQuality: snapshot.enableLowQualityLanguages
        )
        guard filtered.count >= 2 else {
            return LanguageCatalog.languages(
                matching: LanguageCatalog.defaultCommonLanguageCodes,
                includeLowQuality: snapshot.enableLowQualityLanguages
            )
        }
        return filtered
    }

    public var interfaceLanguages: [AppLanguage] {
        ["en", "zh"].map { interfaceLanguage(for: $0) }
    }

    public var uiText: AppUIText {
        AppUIText(languageCode: snapshot.appLanguageCode)
    }

    public var appLocaleIdentifier: String {
        AppUIText.localeIdentifier(for: snapshot.appLanguageCode)
    }

    public func setAppLanguage(_ language: AppLanguage) {
        snapshot.appLanguageCode = AppUIText.supportedLanguageCodes.contains(language.code) ? language.code : "en"
    }

    public func interfaceLanguage(for code: String) -> AppLanguage {
        switch code {
        case "zh":
            return AppLanguage(code: "zh", name: "Chinese", nativeName: "中文", ttsCode: "zh-CN", isLowQuality: false, textOnly: false)
        default:
            return AppLanguage(code: "en", name: "English", nativeName: "English", ttsCode: "en-US", isLowQuality: false, textOnly: false)
        }
    }

    public func setPrimaryLanguage(_ language: AppLanguage) {
        snapshot.primaryLanguageCode = language.code
    }

    public func setPartnerLanguage(_ language: AppLanguage) {
        snapshot.partnerLanguageCode = language.code
    }

    public var textTranslationBridgeLanguage: AppLanguage {
        LanguageCatalog.language(for: snapshot.textTranslationBridgeLanguageCode, includeLowQuality: snapshot.enableLowQualityLanguages)
    }

    public func setTextTranslationBridgeLanguage(_ language: AppLanguage) {
        snapshot.textTranslationBridgeLanguageCode = language.code
    }

    public func swapPrimaryAndPartnerLanguages() {
        let current = snapshot.primaryLanguageCode
        snapshot.primaryLanguageCode = snapshot.partnerLanguageCode
        snapshot.partnerLanguageCode = current
    }

    public func reset() {
        snapshot = .defaultValue
    }

    public func isCommonLanguage(_ language: AppLanguage) -> Bool {
        snapshot.commonLanguageCodes.contains(EngineCapabilityMatrix.normalizedLanguageCode(language.code))
    }

    public func setCommonLanguage(_ language: AppLanguage, isEnabled: Bool) {
        let normalized = EngineCapabilityMatrix.normalizedLanguageCode(language.code)
        var codes = snapshot.commonLanguageCodes.map(EngineCapabilityMatrix.normalizedLanguageCode)
        if isEnabled {
            if !codes.contains(normalized) {
                codes.append(normalized)
            }
        } else {
            guard codes.count > 2 else { return }
            codes.removeAll { $0 == normalized }
        }

        var next = snapshot
        next.commonLanguageCodes = codes
        if !codes.contains(EngineCapabilityMatrix.normalizedLanguageCode(next.primaryLanguageCode)) {
            next.primaryLanguageCode = codes.first ?? "en"
        }
        if !codes.contains(EngineCapabilityMatrix.normalizedLanguageCode(next.partnerLanguageCode))
            || next.partnerLanguageCode == next.primaryLanguageCode {
            next.partnerLanguageCode = codes.first { $0 != next.primaryLanguageCode }
                ?? codes.first
                ?? "zh"
        }
        snapshot = next
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(snapshot) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

public struct AppUIText {
    public static let supportedLanguageCodes: Set<String> = ["en", "zh"]

    public let languageCode: String

    public init(languageCode: String) {
        self.languageCode = Self.supportedLanguageCodes.contains(languageCode) ? languageCode : "en"
    }

    public static func localeIdentifier(for code: String) -> String {
        code == "zh" ? "zh-Hans" : "en"
    }

    private var zh: Bool { languageCode == "zh" }

    public var ok: String { zh ? "确定" : "OK" }
    public var cancel: String { zh ? "取消" : "Cancel" }
    public var done: String { zh ? "完成" : "Done" }
    public var back: String { zh ? "返回" : "Back" }
    public var close: String { zh ? "关闭" : "Close" }
    public var clear: String { zh ? "清除" : "Clear" }
    public var newTranslation: String { zh ? "新建翻译" : "New Translation" }
    public var purge: String { zh ? "清除" : "Purge" }
    public var settings: String { zh ? "设置" : "Settings" }
    public var speech: String { zh ? "听写" : "Speech" }
    public var translate: String { zh ? "翻译" : "Translate" }
    public var voice: String { zh ? "语音" : "Voice" }
    public var image: String { zh ? "图片" : "Image" }
    public var you: String { zh ? "我方" : "You" }
    public var partner: String { zh ? "对方" : "Partner" }
    public var swapLanguages: String { zh ? "交换语言" : "Swap languages" }
    public var languages: String { zh ? "语言" : "Languages" }
    public var models: String { zh ? "模型" : "Models" }
    public var chooseMode: String { zh ? "选择模式" : "Choose a mode" }
    public var chooseModeSubtitle: String { zh ? "点选符合场景的图标。" : "Tap the picture that matches the situation." }
    public var recentShortcuts: String { zh ? "最近常用" : "Recent shortcuts" }
    public var recentShortcutsSubtitle: String { zh ? "按你的使用习惯排序。" : "Sorted by how you use VTranslator." }
    public var allFeatures: String { zh ? "全部功能" : "All features" }
    public var allFeaturesSubtitle: String { zh ? "需要其他场景时再进入。" : "Open another mode when you need it." }
    public var startHere: String { zh ? "从这里开始" : "Start here" }
    public var startHereSubtitle: String { zh ? "大多数实时翻译场景都在这里。" : "Most live translation situations start here." }
    public var quickActions: String { zh ? "快速操作" : "Quick actions" }
    public var quickActionsSubtitle: String { zh ? "输入文本或翻译剪贴板。" : "Type text or translate the clipboard." }
    public var specializedModes: String { zh ? "专用模式" : "Specialized modes" }
    public var specializedModesSubtitle: String { zh ? "需要固定手势或两台手机时使用。" : "Use these for hold-to-talk or two phones." }
    public var faceToFace: String { zh ? "面对面" : "Face-to-face" }
    public var passOnePhone: String { zh ? "面对面" : "Face-to-face" }
    public var passOnePhoneMode: String { zh ? "面对面" : "Face-to-face" }
    public var passOnePhoneModeSubtitle: String { zh ? "按住一边说话，松手翻译。" : "Hold one side, release to translate." }
    public var onePhone: String { zh ? "单手机" : "One phone" }
    public var liveTranslate: String { zh ? "实时翻译" : "Live Translate" }
    public var liveTranslateSubtitle: String { zh ? "耳机实时听译，无耳机显示字幕" : "Headphone live listening with captions fallback" }
    public var liveTranslationTitle: String { zh ? "Live Translation" : "Live Translation" }
    public var liveHeadphonesHeroText: String {
        zh ? "戴耳机听对方的实时译文。未连接耳机时，仅显示字幕。" :
            "Use headphones to hear translations as someone speaks. Without headphones, read captions on screen."
    }
    public var theirLanguage: String { zh ? "对方语言" : "Their Language" }
    public var yourLanguage: String { zh ? "你的语言" : "Your Language" }
    public var startTranslation: String { zh ? "开始翻译" : "Start Translation" }
    public var hideOriginal: String { zh ? "隐藏原文" : "Hide Original" }
    public var showOriginal: String { zh ? "显示原文" : "Show Original" }
    public var liveHeadphonesReady: String { zh ? "耳机听译已就绪" : "Headphone live translation ready" }
    public var liveCaptionsReady: String { zh ? "字幕兜底已就绪" : "Captions fallback ready" }
    public var liveCaptionsOnlyRoute: String { zh ? "未连接耳机时只显示译文，不自动外放。" : "Without headphones, translations stay on screen and do not play through speaker." }
    public var captionsOnlyStatus: String { zh ? "仅显示字幕" : "Captions only" }
    public var headphonesDisconnectedStatus: String { zh ? "未连接耳机，已切换为字幕兜底。" : "No headphones connected. Captions fallback is active." }
    public func automaticallyTranslating(_ language: String) -> String {
        zh ? "正在自动翻译\(language)" : "Automatically translating \(language)"
    }
    public var realTime: String { zh ? "实时" : "Real-time" }
    public var liveTranslateMode: String { zh ? "实时翻译模式" : "Live translate mode" }
    public var liveTranslateScene: String { zh ? "实时翻译场景" : "Live translation scene" }
    public var liveScenePickerSubtitle: String { zh ? "选择你现在要用的翻译方式。" : "Choose how you want to translate right now." }
    public var listening: String { zh ? "聆听" : "Listening" }
    public var liveConversation: String { zh ? "对话" : "Conversation" }
    public var textOnly: String { zh ? "纯文字" : "Text only" }
    public var customSettings: String { zh ? "自定义" : "Custom" }
    public var liveListeningSubtitle: String { zh ? "戴耳机听外部语音译文。" : "Hear outside speech through headphones." }
    public var liveConversationSubtitle: String { zh ? "两个人轮流说，自动生成会话稿。" : "Take turns speaking with a shared transcript." }
    public var liveTextOnlySubtitle: String { zh ? "只显示文字，不自动朗读。" : "Read translations without automatic voice." }
    public var liveFaceToFaceSubtitle: String { zh ? "两边分屏，各看自己的语言。" : "Split view for two people facing each other." }
    public var liveCustomSubtitle: String { zh ? "高级输出和回放设置。" : "Advanced output and replay settings." }
    public var liveReadyLine: String { zh ? "开始前检查麦克风、模型和音频输出。" : "Checks microphone, models, and audio output before start." }
    public var liveNeedsSetup: String { zh ? "需要设置" : "Needs setup" }
    public var liveListeningStatus: String { zh ? "正在听..." : "Listening..." }
    public var liveTranslatingStatus: String { zh ? "正在翻译..." : "Translating..." }
    public var livePlayingStatus: String { zh ? "正在播放译文..." : "Playing translation..." }
    public var livePausedStatus: String { zh ? "已暂停" : "Paused" }
    public var liveConnectHeadphones: String { zh ? "连接耳机" : "Connect headphones" }
    public var liveSession: String { zh ? "会话" : "Session" }
    public var on: String { zh ? "开" : "On" }
    public var off: String { zh ? "关" : "Off" }
    public var liveSourceText: String { zh ? "原文" : "Source" }
    public var liveTranslationText: String { zh ? "译文" : "Translation" }
    public var liveDraftListening: String { zh ? "正在听..." : "Listening..." }
    public var liveDebugTools: String { zh ? "调试工具" : "Debug tools" }
    public var liveReplayHiddenSubtitle: String { zh ? "仅开发构建显示，不进入主流程。" : "Development-only tools stay out of the main flow." }
    public var captions: String { zh ? "字幕" : "Captions" }
    public var headphones: String { zh ? "耳机" : "Headphones" }
    public var transcript: String { zh ? "转录" : "Transcript" }
    public var noLinesYet: String { zh ? "还没有内容" : "No lines yet" }
    public var liveTranslateEmptyMessage: String { zh ? "开始后会显示语音原文和译文。" : "Speech and translations will appear after you start." }
    public var liveCaptionsRoute: String { zh ? "译文显示在屏幕上，按设置自动朗读。" : "Translations appear on screen and follow auto voice settings." }
    public var liveHeadphonesRoute: String { zh ? "译文优先从耳机播放。" : "Translations prefer headphone output." }
    public var micLevel: String { zh ? "麦克风音量" : "Mic level" }
    public var waitingForSpeech: String { zh ? "等待语音" : "Waiting for speech" }
    public var hearingSpeech: String { zh ? "检测到语音" : "Hearing speech" }
    public var lastSegment: String { zh ? "最近分句" : "Last segment" }
    public var segmentSubmitted: String { zh ? "已提交分句" : "Segment submitted" }
    public var segmentProcessing: String { zh ? "正在转写和翻译" : "Transcribing and translating" }
    public var segmentSpoken: String { zh ? "译文已播放" : "Translation spoken" }
    public var segmentFailed: String { zh ? "分句失败" : "Segment failed" }
    public var segmentEndedBySilence: String { zh ? "静音结束" : "Ended by silence" }
    public var segmentEndedByMaxDuration: String { zh ? "最长片段自动提交" : "Max segment reached" }
    public var segmentEndedByFlush: String { zh ? "停止时提交" : "Flushed" }
    public var pending: String { zh ? "待处理" : "Pending" }
    public var debugReplay: String { zh ? "调试回放" : "Debug Replay" }
    public var replayLocalAudio: String { zh ? "回放本地录音" : "Replay local audio" }
    public var replayAudioReady: String { zh ? "replay.wav 已就绪" : "replay.wav is ready" }
    public var replayFileMissing: String { zh ? "未找到 replay.wav" : "replay.wav is missing" }
    public var audioRoute: String { zh ? "音频路线" : "Audio route" }
    public var systemOutput: String { zh ? "系统输出" : "System output" }
    public var start: String { zh ? "开始" : "Start" }
    public var screen: String { zh ? "屏幕" : "Screen" }
    public var pipCaptions: String { zh ? "画中画字幕" : "PiP captions" }
    public var otherApps: String { zh ? "其他 App" : "Other apps" }
    public var conversation: String { zh ? "跨设备对话" : "Conversation" }
    public var twoPhoneConversation: String { zh ? "两台手机对话" : "Two-phone conversation" }
    public var twoPhoneConversationSubtitle: String { zh ? "通过蓝牙连接附近的 Apple 设备。" : "Connect a nearby Apple device over Bluetooth." }
    public var twoPhones: String { zh ? "两台手机" : "Two phones" }
    public var wifi: String { zh ? "附近连接" : "Nearby" }
    public var text: String { zh ? "文本" : "Text" }
    public var typeOrPaste: String { zh ? "输入或粘贴" : "Type or paste" }
    public var noAudio: String { zh ? "无音频" : "No audio" }
    public var imageTranslation: String { zh ? "图片翻译" : "Image Translation" }
    public var imageTranslationSubtitle: String { zh ? "拍照或选择图片，译文直接覆盖显示。" : "Take or choose a photo; translations appear on the image." }
    public var photo: String { zh ? "照片" : "Photo" }
    public var takePhoto: String { zh ? "拍照" : "Take Photo" }
    public var choosePhoto: String { zh ? "选择图片" : "Choose Photo" }
    public var translateImage: String { zh ? "翻译图片" : "Translate Image" }
    public var imageRecognizing: String { zh ? "正在识别图片文字" : "Recognizing image text" }
    public var imageTranslating: String { zh ? "正在翻译图片" : "Translating image" }
    public var imageNoReadableText: String { zh ? "没有识别到可翻译文字" : "No readable text found" }
    public var imageLoadFailed: String { zh ? "图片读取失败" : "Image could not be loaded" }
    public var imageNeedsSelection: String { zh ? "先选择一张图片" : "Choose an image first" }
    public var cameraUnavailable: String { zh ? "这台设备没有可用相机" : "Camera is unavailable on this device" }
    public var cameraPermissionRequired: String { zh ? "请允许相机权限以拍照翻译" : "Allow camera access to translate from the camera" }
    public func imageTranslationReady(_ count: Int) -> String {
        zh ? "已翻译 \(count) 处文字" : "Translated \(count) text blocks"
    }
    public var actionButtonScreenshot: String { zh ? "Action Button 截图翻译" : "Action Button Screenshot" }
    public var actionButtonScreenshotSubtitle: String {
        zh ? "长按 Action Button 运行快捷指令，截图后自动打开覆盖译文。" :
            "Hold Action Button to run a shortcut, capture the screen, and open translated overlays."
    }
    public var actionButtonShortcutName: String { zh ? "VTranslator Screenshot Translate" : "VTranslator Screenshot Translate" }
    public var actionButtonSetupStepTakeScreenshot: String {
        zh ? "添加 Shortcuts 的 Take Screenshot 动作。" : "Add the Shortcuts Take Screenshot action."
    }
    public var actionButtonSetupStepTranslateScreenshot: String {
        zh ? "添加 VTranslator 的 Translate Screenshot 动作，并传入截图。" :
            "Add VTranslator's Translate Screenshot action and pass the screenshot."
    }
    public var actionButtonSetupStepAssign: String {
        zh ? "在 Settings > Action Button > Shortcut 里选择这个快捷方式。" :
            "In Settings > Action Button > Shortcut, choose this shortcut."
    }
    public var createActionButtonShortcut: String { zh ? "创建快捷方式" : "Create Shortcut" }
    public var installActionButtonShortcut: String { zh ? "安装快捷方式模板" : "Install Shortcut Template" }
    public var actionButtonTemplatePending: String {
        zh ? "共享模板链接需要先在真机创建；当前按钮会打开 Shortcuts 创建页。" :
            "The shared template link is added after the first phone setup; this opens Shortcuts creation for now."
    }
    public var copyIsland: String { zh ? "复制岛" : "Copy Island" }
    public var clipboardTranslation: String { zh ? "剪贴板翻译" : "Clipboard Translation" }
    public var clipboardTranslationSubtitle: String { zh ? "翻译刚复制的文本。" : "Translate the text you just copied." }
    public var ready: String { zh ? "就绪" : "Ready" }
    public var clipboard: String { zh ? "剪贴板" : "Clipboard" }
    public var dynamicIsland: String { zh ? "灵动岛" : "Dynamic Island" }
    public var busy: String { zh ? "处理中" : "Busy" }
    public var from: String { zh ? "从" : "From" }
    public var to: String { zh ? "到" : "To" }
    public var input: String { zh ? "输入" : "Input" }
    public var result: String { zh ? "结果" : "Result" }
    public var textTranslation: String { zh ? "文本翻译" : "Text Translation" }
    public var bridgeLanguage: String { zh ? "桥" : "Bridge" }
    public var typeOrPasteTextHere: String { zh ? "在这里输入或粘贴文本" : "Type or paste text here" }
    public var translating: String { zh ? "翻译中" : "Translating" }
    public var noResultYet: String { zh ? "还没有结果" : "No result yet" }
    public var translationResultWillAppearHere: String { zh ? "翻译结果会显示在这里。" : "The translation result will appear here." }
    public var pasteText: String { zh ? "粘贴文本" : "Paste text" }
    public var playSourceText: String { zh ? "播放原文" : "Play source text" }
    public var copyTranslation: String { zh ? "复制译文" : "Copy translation" }
    public var copied: String { zh ? "已复制" : "Copied" }
    public var playTranslation: String { zh ? "播放译文" : "Play translation" }
    public var voiceReply: String { zh ? "语音回复" : "Voice Reply" }
    public var voiceReplySubtitle: String { zh ? "说出回复，自动翻译并复制。" : "Speak a reply, translate, and copy." }
    public var holdToReply: String { zh ? "按住说回复" : "Hold to reply" }
    public var releaseToTranslate: String { zh ? "松开后翻译并复制" : "Release to translate and copy" }
    public var recognizingSpeech: String { zh ? "正在识别语音" : "Recognizing speech" }
    public var translatingReply: String { zh ? "正在翻译回复" : "Translating reply" }
    public var copiedToClipboard: String { zh ? "已复制到剪贴板" : "Copied to clipboard" }
    public var editSourceText: String { zh ? "编辑原文" : "Edit source text" }
    public var retranslate: String { zh ? "重新翻译" : "Retranslate" }
    public var copyAgain: String { zh ? "再次复制" : "Copy again" }
    public var used: String { zh ? "使用" : "Used" }
    public var pipeline: String { zh ? "流程" : "Pipeline" }
    public var pipelineSubtitle: String { zh ? "根据选择的模型自动匹配引擎。" : "Automatic engine matching for the selected models." }
    public var hear: String { zh ? "听" : "Hear" }
    public var speak: String { zh ? "说" : "Speak" }
    public var quickSetup: String { zh ? "快速设置" : "Quick setup" }
    public var quickSetupSubtitle: String { zh ? "设置常用语言，保持智能模型自动选择。" : "Set common languages and keep Smart Model in control." }
    public var advanced: String { zh ? "高级" : "Advanced" }
    public var advancedSubtitle: String { zh ? "模型、诊断、音频、存储" : "Models, diagnostics, audio, storage" }
    public var advancedAccessibility: String { zh ? "高级设置" : "Advanced settings" }
    public var manageModels: String { zh ? "管理模型" : "Manage models" }
    public var manageModelsSubtitle: String { zh ? "模型、诊断、音频、存储在高级页。" : "Models, diagnostics, audio, and storage are in Advanced." }
    public var manageModelsAccessibility: String { zh ? "管理模型和高级设置" : "Manage models and advanced settings" }
    public var expertTools: String { zh ? "专家工具" : "Expert tools" }
    public var expertToolsSubtitle: String { zh ? "日常选择保留在快速设置。" : "Daily choices stay in Quick setup." }
    public var tune: String { zh ? "调校" : "Tune" }
    public var test: String { zh ? "测试" : "Test" }
    public var hardware: String { zh ? "硬件" : "Hardware" }
    public var hardwareSubtitle: String { zh ? "设备加速。" : "Device acceleration." }
    public var neuralEngine: String { zh ? "神经引擎" : "Neural Engine" }
    public var useAppleAcceleration: String { zh ? "使用 Apple 加速" : "Use Apple acceleration" }
    public var name: String { zh ? "名称" : "Name" }
    public var shownOnNearbyPhones: String { zh ? "显示在附近手机上" : "Shown on nearby phones" }
    public var nickname: String { zh ? "昵称" : "Nickname" }
    public var dailyControls: String { zh ? "常用控制" : "Daily controls" }
    public var dailyControlsSubtitle: String { zh ? "常用开关一键调整。" : "Common switches stay one tap away." }
    public var autoVoice: String { zh ? "自动朗读" : "Auto voice" }
    public var playTranslations: String { zh ? "播放译文" : "Play translations" }
    public var originalText: String { zh ? "原文" : "Original text" }
    public var showSourceLines: String { zh ? "显示原文行" : "Show source lines" }
    public var clipboardShortcut: String { zh ? "剪贴板入口" : "Clipboard shortcut" }
    public var moreLanguages: String { zh ? "更多语言" : "More languages" }
    public var includeTextOnlyOptions: String { zh ? "包含纯文本语言" : "Include text-only options" }
    public var commonLanguagesSubtitle: String { zh ? "首页和模型测试只使用这些语言。" : "Home and model tests use only these languages." }
    public var commonLanguageSelection: String { zh ? "常用语言选择" : "Common language selection" }
    public var smartModel: String { zh ? "智能模型" : "Smart Model" }
    public var appLanguage: String { zh ? "App 语言" : "App language" }
    public var interfacePreference: String { zh ? "界面显示语言" : "Interface preference" }
    public var interfaceLanguage: String { zh ? "界面语言" : "App Language" }
    public var smartModelStatus: String { zh ? "智能模型状态" : "Smart Model status" }
    public var smartModelStatusSubtitle: String { zh ? "日常使用只看状态；具体模型在高级页管理。" : "Daily use shows status only; exact models live in Advanced." }
    public var autoStatus: String { zh ? "自动" : "Auto" }
    public var manualStatus: String { zh ? "手动" : "Manual" }
    public var smartSpeechSummary: String { zh ? "自动选择听写，必要时托底。" : "Automatic speech choice with fallback." }
    public var smartTranslationSummary: String { zh ? "自动选择翻译，必要时托底。" : "Automatic translation choice with fallback." }
    public var smartVoiceSummary: String { zh ? "自动选择语音，必要时托底。" : "Automatic voice choice with fallback." }
    public var quickEnginePath: String { zh ? "引擎和模型" : "Engine and model" }
    public var quickEngineSubtitle: String { zh ? "选择模型后自动切换到对应引擎。" : "Pick a model; the app switches engines automatically." }
    public var appleSpeech: String { zh ? "Apple 听写" : "Apple Speech" }
    public var autoSpeechRecognition: String { smartModel }
    public var autoSpeechRecognitionDetail: String { zh ? "按语言使用测试推荐的听写模型，未设置时自动托底。" : "Uses tested ASR choices per language, with automatic fallback." }
    public var smartTranslationDetail: String { zh ? "按语向使用测试推荐的翻译模型，未设置时自动托底。" : "Uses tested translation choices per language pair, with automatic fallback." }
    public var smartTTSDetail: String { zh ? "优先使用 Piper 语音包，缺失语种自动切换 Meta MMS-TTS 或系统语音。" : "Prefers Piper TTS Pack, falling back to Meta MMS-TTS or system voice." }
    public var manualModelDetail: String { zh ? "手动选择；到高级页管理模型。" : "Manual selection; manage models in Advanced." }
    public var appleFoundation: String { zh ? "Apple Foundation" : "Apple Foundation" }
    public var appleTranslation: String { zh ? "Apple 翻译" : "Apple Translation" }
    public var appleSystemTTS: String { zh ? "Apple 系统语音" : "Apple TTS" }
    public var piperTTS: String { zh ? "Piper 语音包" : "Piper TTS Pack" }
    public var piperTTSDetail: String { zh ? "主要语音引擎；支持 40+ Piper voice，未下载时用 Apple TTS 托底。" : "Primary voice engine with 40+ Piper voices; Apple TTS fallback when missing." }
    public var metaMMSTTS: String { zh ? "Meta MMS-TTS" : "Meta MMS-TTS" }
    public var metaMMSTTSDetail: String { zh ? "覆盖英、越、印尼、马来、泰；模型许可为 CC-BY-NC 4.0。" : "Covers English, Vietnamese, Indonesian, Malay, and Thai; model license is CC-BY-NC 4.0." }
    public var iosUnsupported: String { zh ? "iOS 不支持" : "iOS unsupported" }
    public var systemSpeechRecognition: String { zh ? "系统语音识别。" : "System speech recognition." }
    public var appleFoundationDetail: String { zh ? "Apple Intelligence 语言模型。" : "Apple Intelligence language model." }
    public var systemTranslationModel: String { zh ? "系统翻译模型" : "System translation model" }
    public var checking: String { zh ? "检查中" : "Checking" }
    public var installedSystemVoice: String { zh ? "已安装系统语音。" : "Installed system voice." }
    public var languageUsesAppleTTS: String { zh ? "此语言使用 Apple TTS，因为" : "This language uses Apple TTS because" }
    public var modelDoesNotSupportIt: String { zh ? "不支持。" : "does not support it." }
    public var purgeCachedModelsTitle: String { zh ? "清除缓存模型？" : "Purge cached models?" }
    public var purgeCachedModelsMessage: String { zh ? "这会删除 App 缓存中的本地模型文件。离线使用前需要重新下载。" : "This removes local model files from the app cache. They must be downloaded again before offline use." }
    public var clearModelCacheTitle: String { zh ? "清除这个模型？" : "Clear model cache?" }
    public func clearModelCacheMessage(_ modelName: String) -> String {
        zh ? "这会从本地存储删除 \(modelName)，之后可以重新下载。" : "This removes \(modelName) from local storage. It can be downloaded again later."
    }
    public var hearModels: String { zh ? "听写模型" : "Hear models" }
    public var hearModelsSubtitle: String { zh ? "下载或删除本地语音识别。" : "Download or remove local speech recognition." }
    public var translateModels: String { zh ? "翻译模型" : "Translate models" }
    public var translateModelsSubtitle: String { zh ? "下载或删除本地翻译。" : "Download or remove local translation." }
    public var voiceModels: String { zh ? "语音模型" : "Voice models" }
    public var voiceModelsSubtitle: String { zh ? "下载或删除本地语音。" : "Download or remove local voice." }
    public var downloadAllLocalModels: String { zh ? "一键下载全部本地模型" : "Download all local models" }
    public var downloadingLocalModels: String { zh ? "正在下载本地模型..." : "Downloading local models..." }
    public var allLocalModelsReady: String { zh ? "全部本地模型已就绪" : "All local models ready" }
    public var piperLanguageVoices: String { zh ? "Piper 语言语音" : "Piper language voices" }
    public var piperLanguageVoicesSubtitle: String { zh ? "先试听，再按语言下载；已下载和常用语音默认显示，其他语言可展开。" : "Preview first, then download by language; downloaded and common voices stay visible, others are collapsed." }
    public var commonVoices: String { zh ? "已下载与常用语音" : "Downloaded and common voices" }
    public var commonLanguages: String { zh ? "常用语言" : "Common languages" }
    public var showMoreVoices: String { zh ? "展开更多语言" : "Show more languages" }
    public var hideMoreVoices: String { zh ? "收起更多语言" : "Hide more languages" }
    public var showMoreLanguages: String { zh ? "展开更多语言" : "Show more languages" }
    public var hideMoreLanguages: String { zh ? "收起更多语言" : "Hide more languages" }
    public var sampleVoice: String { zh ? "试听声音" : "Preview voice" }
    public var femaleVoice: String { zh ? "女声" : "Female" }
    public var maleVoice: String { zh ? "男声" : "Male" }
    public var defaultVoice: String { zh ? "默认声线" : "Default voice" }
    public var cached: String { zh ? "已缓存" : "Cached" }
    public var cloud: String { zh ? "云端" : "Cloud" }
    public var memory: String { zh ? "内存" : "memory" }
    public var voiceOutput: String { zh ? "语音输出" : "Voice output" }
    public var testVoice: String { zh ? "试听语音" : "Test voice" }
    public var generating: String { zh ? "生成中" : "Generating" }
    public var speaking: String { zh ? "播放中" : "Speaking" }
    public var stop: String { zh ? "停止" : "Stop" }
    public var systemReady: String { zh ? "系统就绪" : "System ready" }
    public var voiceTuning: String { zh ? "语音调校" : "Voice tuning" }
    public var voiceTuningSubtitle: String { zh ? "调整速度、音高和本地语音生成。" : "Fine tune speed, pitch, and local voice generation." }
    public var mlxVoiceName: String { zh ? "MLX 声音名称或声音描述" : "MLX voice name or voice description" }
    public var mlxTemperature: String { zh ? "MLX 温度" : "MLX Temperature" }
    public var systemVoiceRate: String { zh ? "系统语速" : "System Voice Rate" }
    public var systemVoicePitch: String { zh ? "系统音高" : "System Voice Pitch" }
    public var audio: String { zh ? "音频" : "Audio" }
    public var audioSubtitle: String { zh ? "控制麦克风分句和 MLX 生成参数。" : "Controls microphone turn detection and MLX generation settings." }
    public var micSensitivity: String { zh ? "麦克风灵敏度" : "Mic Sensitivity" }
    public var speechTimeout: String { zh ? "静音结束时间" : "Speech Timeout" }
    public var preSpeechCache: String { zh ? "预录缓存" : "Pre-speech Cache" }
    public var deepFilterNetEnhancement: String { zh ? "DeepFilterNet3 增强" : "DeepFilterNet3 Enhancement" }
    public var deepFilterNetEnhancementSubtitle: String {
        zh ? "实验功能。降低背景噪声并保留原始人声线索；重新开始实时翻译后生效。" :
            "Experimental. Reduces background noise while preserving raw voice cues; restart Live Translate to apply."
    }
    public var liveASRModel: String { zh ? "实时 ASR 模型" : "Live ASR model" }
    public var liveASRModelSubtitle: String {
        zh ? "仅用于实时翻译；不跟随全局智能听写路由。" :
            "Used only for Live Translate; does not follow the global Smart ASR route."
    }
    public var modelNotReady: String { zh ? "未下载" : "Not downloaded" }
    public var beamSize: String { zh ? "Beam 数量" : "Beam Size" }
    public var holdToTalk: String { zh ? "按住说话" : "Hold to talk" }
    public var releaseToSend: String { zh ? "松开发送" : "Release to send" }
    public var slideUpToCancel: String { zh ? "上滑取消" : "Slide up to cancel" }
    public var releaseToCancel: String { zh ? "松开取消" : "Release to cancel" }
    public var processingSpeech: String { zh ? "正在处理语音" : "Processing speech" }
    public var pressAndReleaseManually: String { zh ? "按住开始，松开结束" : "Press and release manually" }
    public var stepEngineBenchmark: String { zh ? "分步引擎测速" : "Step engine benchmark" }
    public var stepEngineBenchmarkSubtitle: String { zh ? "分别测听写、翻译和语音。TTS 只算生成，不算播放。" : "Measures ASR, LM, and TTS engines independently. TTS timing counts production only, not playback." }
    public var testing: String { zh ? "测试中" : "Testing" }
    public var currentTest: String { zh ? "当前测试" : "Current test" }
    public var benchmark: String { zh ? "全量测速" : "Benchmark" }
    public var stepBenchmarkResults: String { zh ? "分步测速结果" : "Step benchmark results" }
    public var asrResults: String { zh ? "听写测速结果" : "ASR results" }
    public var translationResults: String { zh ? "翻译测速结果" : "Translation results" }
    public var voiceResults: String { zh ? "语音测速结果" : "Voice results" }
    public var recognition: String { zh ? "识别" : "Recognition" }
    public var accuracy: String { zh ? "准确度" : "Accuracy" }
    public var quality: String { zh ? "质量" : "Quality" }
    public var bidirectionalQuality: String { zh ? "双向质量" : "Two-way quality" }
    public var reference: String { zh ? "参考文本" : "Reference" }
    public var total: String { zh ? "总计" : "Total" }
    public var bidirectionalTotal: String { zh ? "双向总计" : "Two-way total" }
    public var asr: String { zh ? "听写" : "ASR" }
    public var translation: String { zh ? "译文" : "Translation" }
    public var unknown: String { zh ? "未知" : "Unknown" }
    public var provider: String { zh ? "提供方" : "Provider" }
    public var providers: String { zh ? "提供方" : "Providers" }
    public var generatedFrames: String { zh ? "生成帧数" : "Generated frames" }
    public var previewAudio: String { zh ? "试听结果" : "Preview audio" }
    public var recommendedPerStep: String { zh ? "分步推荐" : "Recommended per step" }
    public var apply: String { zh ? "应用" : "Apply" }
    public var applied: String { zh ? "已应用" : "Applied" }
    public var notApplied: String { zh ? "未应用" : "Not applied" }
    public var smartModelEnabled: String { zh ? "智能模型已启用" : "Smart Model enabled" }
    public var smartModelNotEnabled: String { zh ? "智能模型未启用" : "Smart Model not enabled" }
    public var selectedModel: String { zh ? "已选模型" : "Selected model" }
    public var noModelSelected: String { zh ? "未设置模型" : "No model set" }
    public var set: String { zh ? "已设置" : "Set" }
    public var notSet: String { zh ? "未设置" : "Not set" }
    public var useForThisLanguage: String { zh ? "用于此语言" : "Use for this language" }
    public var usedForThisLanguage: String { zh ? "已用于此语言" : "Used for this language" }
    public var storage: String { zh ? "存储" : "Storage" }
    public var storageSubtitle: String { zh ? "缓存模型保存在 App 沙盒中。" : "Cached models are stored locally in the app sandbox." }
    public var modelCache: String { zh ? "模型缓存" : "Model cache" }
    public var translationHistory: String { zh ? "翻译历史" : "Translation history" }
    public var translationHistorySubtitle: String { zh ? "仅保存在这台设备上" : "Saved on this device" }
    public var noTranslationHistory: String { zh ? "暂无翻译历史" : "No translation history" }
    public var noTranslationHistoryDescription: String { zh ? "完成的翻译会保存在这台设备上。" : "Completed translations are saved on this device." }
    public var clearAllHistory: String { zh ? "清除全部历史" : "Clear All History" }
    public var clearHistoryMessage: String { zh ? "此操作会从这台设备移除所有翻译历史。" : "This removes all translation history from this device." }
    public var delete: String { zh ? "删除" : "Delete" }
    public func itemCount(_ count: Int) -> String { zh ? "\(count) 条" : "\(count) items" }
    public var clearHistory: String { zh ? "清除历史" : "Clear History" }
    public var purgeModels: String { zh ? "清除模型" : "Purge Models" }

    public func languageName(_ language: AppLanguage) -> String {
        guard zh else { return language.name }
        return localizedChineseLanguageNames[EngineCapabilityMatrix.normalizedLanguageCode(language.code)] ?? language.name
    }

    public func localizedLanguageName(code: String, fallback: String) -> String {
        let normalized = EngineCapabilityMatrix.normalizedLanguageCode(code)
        if zh {
            return localizedChineseLanguageNames[normalized] ?? fallback
        }
        let language = LanguageCatalog.language(for: normalized, includeLowQuality: true)
        return language.code == normalized ? language.name : fallback
    }

    public func languageMenuTitle(_ language: AppLanguage) -> String {
        languageName(language)
    }

    private var localizedChineseLanguageNames: [String: String] {
        [
            "af": "南非荷兰语",
            "am": "阿姆哈拉语",
            "ar": "阿拉伯语",
            "as": "阿萨姆语",
            "bg": "保加利亚语",
            "bn": "孟加拉语",
            "ca": "加泰罗尼亚语",
            "cs": "捷克语",
            "cy": "威尔士语",
            "da": "丹麦语",
            "de": "德语",
            "el": "希腊语",
            "en": "英语",
            "es": "西班牙语",
            "et": "爱沙尼亚语",
            "eu": "巴斯克语",
            "fa": "波斯语",
            "fi": "芬兰语",
            "fr": "法语",
            "gl": "加利西亚语",
            "gu": "古吉拉特语",
            "he": "希伯来语",
            "hi": "印地语",
            "hr": "克罗地亚语",
            "hu": "匈牙利语",
            "id": "印尼语",
            "is": "冰岛语",
            "it": "意大利语",
            "ja": "日语",
            "ka": "格鲁吉亚语",
            "kk": "哈萨克语",
            "kn": "卡纳达语",
            "ko": "韩语",
            "lo": "老挝语",
            "lt": "立陶宛语",
            "lv": "拉脱维亚语",
            "mk": "马其顿语",
            "ml": "马拉雅拉姆语",
            "ms": "马来语",
            "ne": "尼泊尔语",
            "nl": "荷兰语",
            "no": "挪威语",
            "pl": "波兰语",
            "pt": "葡萄牙语",
            "ro": "罗马尼亚语",
            "ru": "俄语",
            "sk": "斯洛伐克语",
            "sl": "斯洛文尼亚语",
            "sq": "阿尔巴尼亚语",
            "sr": "塞尔维亚语",
            "sv": "瑞典语",
            "sw": "斯瓦希里语",
            "ta": "泰米尔语",
            "te": "泰卢固语",
            "th": "泰语",
            "tl": "菲律宾语",
            "tr": "土耳其语",
            "uk": "乌克兰语",
            "ur": "乌尔都语",
            "vi": "越南语",
            "yue": "粤语",
            "zh": "中文",
            "zh-hant": "繁体中文"
        ]
    }

    public func modelStateLabel(_ state: ModelState) -> String {
        switch state {
        case .unloaded:
            return zh ? "待准备" : "Pending"
        case .downloading(let progress, _):
            return "\(Int(progress * 100))%"
        case .loading:
            return zh ? "加载中" : "Loading"
        case .ready:
            return zh ? "就绪" : "Ready"
        case .error:
            return zh ? "错误" : "Error"
        }
    }

    public func modelStateDetail(_ state: ModelState) -> String {
        switch state {
        case .unloaded:
            return zh ? "等待准备本地文件" : "Waiting to prepare local files"
        case .downloading(_, let speed):
            return zh ? String(format: "下载中 %.1f MB/s", speed) : String(format: "Downloading at %.1f MB/s", speed)
        case .loading:
            return zh ? "正在准备本地运行环境" : "Preparing local runtime"
        case .ready:
            return zh ? "可离线使用" : "Available offline"
        case .error(let message):
            return message
        }
    }
}
