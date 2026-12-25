import Foundation
import PiperNativeRuntime

public enum PiperPhonemeMode: String, Equatable, Hashable, Sendable {
    case espeak
    case pinyin
}

public enum PiperVoiceGender: String, Equatable, Hashable, Sendable {
    case female
    case male
    case neutral
}

public struct PiperVoiceDefinition: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let languageCode: String
    public let displayName: String
    public let voiceName: String
    public let gender: PiperVoiceGender
    public let isCommon: Bool
    public let quality: String
    public let modelPath: String
    public let configPath: String
    public let espeakDataPath: String?
    public let phonemeMode: PiperPhonemeMode
    public let sampleRate: Int
    public let sourceRepo: String
    public let sourceModelPath: String
    public let sourceConfigPath: String
    public let sourceEspeakDataRepo: String?
    public let sourceEspeakDataPath: String?
    public let sampleRepo: String
    public let samplePath: String?

    public init(
        id: String,
        languageCode: String,
        displayName: String,
        voiceName: String? = nil,
        gender: PiperVoiceGender = .neutral,
        isCommon: Bool = false,
        quality: String = "medium",
        modelPath: String,
        configPath: String,
        espeakDataPath: String?,
        phonemeMode: PiperPhonemeMode,
        sampleRate: Int,
        sourceRepo: String = "vanch007/VTranslator-Piper-TTS-Int8",
        sourceModelPath: String? = nil,
        sourceConfigPath: String? = nil,
        sourceEspeakDataRepo: String? = nil,
        sourceEspeakDataPath: String? = nil,
        sampleRepo: String? = nil,
        samplePath: String? = nil
    ) {
        self.id = id
        self.languageCode = languageCode
        self.displayName = displayName
        self.voiceName = voiceName ?? Self.voiceName(from: id)
        self.gender = gender
        self.isCommon = isCommon
        self.quality = quality
        self.modelPath = modelPath
        self.configPath = configPath
        self.espeakDataPath = espeakDataPath
        self.phonemeMode = phonemeMode
        self.sampleRate = sampleRate
        self.sourceRepo = sourceRepo
        self.sourceModelPath = sourceModelPath ?? modelPath
        self.sourceConfigPath = sourceConfigPath ?? configPath
        self.sourceEspeakDataRepo = sourceEspeakDataRepo
        self.sourceEspeakDataPath = sourceEspeakDataPath
        self.sampleRepo = sampleRepo ?? sourceRepo
        self.samplePath = samplePath
    }

    public var folderPath: String {
        modelPath.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
    }

    public var requiredPaths: [String] {
        var paths = [modelPath, configPath]
        if let espeakDataPath {
            paths.append(espeakDataPath)
        }
        return paths
    }

    public var sampleURL: URL? {
        guard let samplePath else { return nil }
        let encodedPath = samplePath
            .split(separator: "/")
            .map { segment in
                String(segment).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(segment)
            }
            .joined(separator: "/")
        return URL(string: "https://huggingface.co/\(sampleRepo)/resolve/main/\(encodedPath)")
    }

    public func modelURL(root: URL) -> URL {
        root.appendingPathComponent(modelPath)
    }

    public func configURL(root: URL) -> URL {
        root.appendingPathComponent(configPath)
    }

    public func espeakDataURL(root: URL) -> URL? {
        espeakDataPath.map { root.appendingPathComponent($0, isDirectory: true) }
    }

    public func nativeVoice(root: URL) -> PiperNativeVoice {
        PiperNativeVoice(
            modelURL: modelURL(root: root),
            configURL: configURL(root: root),
            espeakDataURL: espeakDataURL(root: root),
            phonemeMode: phonemeMode.rawValue,
            displayName: displayName,
            sampleRate: sampleRate
        )
    }

    public var supportsNativeSynthesis: Bool {
        true
    }

    public func isReady(root: URL) -> Bool {
        guard Self.isUsableDownloadedFile(at: modelURL(root: root), relativePath: modelPath),
              Self.isUsableDownloadedFile(at: configURL(root: root), relativePath: configPath) else {
            return false
        }
        if let espeakDataURL = espeakDataURL(root: root),
           !Self.hasUsableEspeakData(at: espeakDataURL) {
            return false
        }
        return true
    }

    public func isReadyForSynthesis(root: URL) -> Bool {
        supportsNativeSynthesis && isReady(root: root)
    }

    public static func isUsableDownloadedFile(at url: URL, relativePath: String) -> Bool {
        let lowercased = relativePath.lowercased()
        if lowercased.hasSuffix(".onnx") {
            return hasUsableFile(at: url, minimumBytes: 1_024)
                && firstBytes(at: url, count: 2) != Data("VT".utf8)
        }
        if lowercased.hasSuffix(".onnx.json") {
            guard hasUsableFile(at: url, minimumBytes: 128),
                  let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let phonemeMap = object["phoneme_id_map"] as? [String: Any],
                  !phonemeMap.isEmpty,
                  object["audio"] != nil else {
                return false
            }
            return true
        }
        return hasUsableFile(at: url, minimumBytes: 1)
    }

    public static func hasUsableEspeakData(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        let requiredFiles = PiperVoiceCatalog.requiredEspeakDataFiles
        guard requiredFiles.allSatisfy({
            hasUsableFile(at: url.appendingPathComponent($0), minimumBytes: 1)
        }) else {
            return false
        }
        var languageDirectory: ObjCBool = false
        return FileManager.default.fileExists(
            atPath: url.appendingPathComponent("lang", isDirectory: true).path,
            isDirectory: &languageDirectory
        ) && languageDirectory.boolValue
    }

    private static func hasUsableFile(at url: URL, minimumBytes: Int) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileType = attributes[.type] as? FileAttributeType,
              fileType == .typeRegular,
              let size = attributes[.size] as? NSNumber else {
            return false
        }
        return size.intValue >= minimumBytes
    }

    private static func firstBytes(at url: URL, count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }

    private static func voiceName(from id: String) -> String {
        let parts = id.split(separator: "-")
        guard parts.count >= 2 else { return id }
        return String(parts.dropFirst().dropLast().joined(separator: "-"))
            .replacingOccurrences(of: "_", with: " ")
            .capitalized
    }
}

public enum PiperVoiceCatalog {
    public static let officialRepo = "rhasspy/piper-voices"
    public static let vtranslatorRepo = "vanch007/VTranslator-Piper-TTS-Int8"
    public static let sharedEspeakDataPath = "shared/espeak-ng-data"
    public static let sharedEspeakSourcePath = "vits-piper-en_US-lessac-medium-int8/espeak-ng-data"
    public static let requiredEspeakDataFiles = [
        "phontab",
        "phondata",
        "phonindex",
        "intonations",
        "en_dict",
        "vi_dict",
        "lang/gmw/en-US",
        "lang/gmw/en",
        "lang/aav/vi",
        "lang/aav/vi-VN-x-central",
        "voices/!v/Alex"
    ]

    public static let vietnamese = PiperVoiceDefinition(
        id: "vi_VN-vais1000-medium-int8",
        languageCode: "vi",
        displayName: "Vietnamese · Vais1000",
        voiceName: "Vais1000",
        gender: .neutral,
        isCommon: true,
        quality: "medium",
        modelPath: "vits-piper-vi_VN-vais1000-medium-int8/vi_VN-vais1000-medium.onnx",
        configPath: "vits-piper-vi_VN-vais1000-medium-int8/vi_VN-vais1000-medium.onnx.json",
        espeakDataPath: "vits-piper-vi_VN-vais1000-medium-int8/espeak-ng-data",
        phonemeMode: .espeak,
        sampleRate: 22_050,
        sampleRepo: officialRepo,
        samplePath: "vi/vi_VN/vais1000/medium/samples/speaker_0.mp3"
    )

    public static let chinese = PiperVoiceDefinition(
        id: "zh_CN-xiao_ya-medium-int8",
        languageCode: "zh",
        displayName: "Chinese · Xiao Ya",
        voiceName: "Xiao Ya",
        gender: .female,
        isCommon: true,
        quality: "medium",
        modelPath: "vits-piper-zh_CN-xiao_ya-medium-int8/zh_CN-xiao_ya-medium.onnx",
        configPath: "vits-piper-zh_CN-xiao_ya-medium-int8/zh_CN-xiao_ya-medium.onnx.json",
        espeakDataPath: nil,
        phonemeMode: .pinyin,
        sampleRate: 22_050,
        sampleRepo: officialRepo,
        samplePath: "zh/zh_CN/xiao_ya/medium/samples/speaker_0.mp3"
    )

    public static let chineseMale = PiperVoiceDefinition(
        id: "zh_CN-chaowen-medium-int8",
        languageCode: "zh",
        displayName: "Chinese · Chaowen",
        voiceName: "Chaowen",
        gender: .male,
        isCommon: true,
        quality: "medium",
        modelPath: "vits-piper-zh_CN-chaowen-medium-int8/zh_CN-chaowen-medium.onnx",
        configPath: "vits-piper-zh_CN-chaowen-medium-int8/zh_CN-chaowen-medium.onnx.json",
        espeakDataPath: nil,
        phonemeMode: .pinyin,
        sampleRate: 22_050,
        sampleRepo: officialRepo,
        samplePath: "zh/zh_CN/chaowen/medium/samples/speaker_0.mp3"
    )

    public static let english = PiperVoiceDefinition(
        id: "en_US-lessac-medium-int8",
        languageCode: "en",
        displayName: "English · Lessac",
        voiceName: "Lessac",
        gender: .female,
        isCommon: true,
        quality: "medium",
        modelPath: "vits-piper-en_US-lessac-medium-int8/en_US-lessac-medium.onnx",
        configPath: "vits-piper-en_US-lessac-medium-int8/en_US-lessac-medium.onnx.json",
        espeakDataPath: "vits-piper-en_US-lessac-medium-int8/espeak-ng-data",
        phonemeMode: .espeak,
        sampleRate: 22_050,
        sampleRepo: officialRepo,
        samplePath: "en/en_US/lessac/medium/samples/speaker_0.mp3"
    )

    public static let englishMale = officialVoice(
        id: "en_US-ryan-high",
        languageCode: "en",
        displayName: "English · Ryan",
        voiceName: "Ryan",
        gender: .male,
        quality: "high",
        modelPath: "en/en_US/ryan/high/en_US-ryan-high.onnx",
        configPath: "en/en_US/ryan/high/en_US-ryan-high.onnx.json",
        isCommon: true
    )

    private static func officialVoice(
        id: String,
        languageCode: String,
        displayName: String,
        voiceName: String? = nil,
        gender: PiperVoiceGender = .neutral,
        quality: String,
        modelPath: String,
        configPath: String,
        isCommon: Bool = false
    ) -> PiperVoiceDefinition {
        let samplePath = modelPath
            .split(separator: "/")
            .dropLast()
            .joined(separator: "/")
            + "/samples/speaker_0.mp3"
        return PiperVoiceDefinition(
            id: id,
            languageCode: languageCode,
            displayName: displayName,
            voiceName: voiceName,
            gender: gender,
            isCommon: isCommon,
            quality: quality,
            modelPath: modelPath,
            configPath: configPath,
            espeakDataPath: sharedEspeakDataPath,
            phonemeMode: .espeak,
            sampleRate: 22_050,
            sourceRepo: officialRepo,
            sourceModelPath: modelPath,
            sourceConfigPath: configPath,
            sourceEspeakDataRepo: vtranslatorRepo,
            sourceEspeakDataPath: sharedEspeakSourcePath,
            samplePath: samplePath
        )
    }

    public static let officialRecommendedVoices: [PiperVoiceDefinition] = [
        officialVoice(id: "ar_JO-kareem-medium", languageCode: "ar", displayName: "Arabic", quality: "medium", modelPath: "ar/ar_JO/kareem/medium/ar_JO-kareem-medium.onnx", configPath: "ar/ar_JO/kareem/medium/ar_JO-kareem-medium.onnx.json"),
        officialVoice(id: "bg_BG-dimitar-medium", languageCode: "bg", displayName: "Bulgarian", quality: "medium", modelPath: "bg/bg_BG/dimitar/medium/bg_BG-dimitar-medium.onnx", configPath: "bg/bg_BG/dimitar/medium/bg_BG-dimitar-medium.onnx.json"),
        officialVoice(id: "ca_ES-upc_ona-medium", languageCode: "ca", displayName: "Catalan", quality: "medium", modelPath: "ca/ca_ES/upc_ona/medium/ca_ES-upc_ona-medium.onnx", configPath: "ca/ca_ES/upc_ona/medium/ca_ES-upc_ona-medium.onnx.json"),
        officialVoice(id: "cs_CZ-jirka-medium", languageCode: "cs", displayName: "Czech", quality: "medium", modelPath: "cs/cs_CZ/jirka/medium/cs_CZ-jirka-medium.onnx", configPath: "cs/cs_CZ/jirka/medium/cs_CZ-jirka-medium.onnx.json"),
        officialVoice(id: "cy_GB-bu_tts-medium", languageCode: "cy", displayName: "Welsh", quality: "medium", modelPath: "cy/cy_GB/bu_tts/medium/cy_GB-bu_tts-medium.onnx", configPath: "cy/cy_GB/bu_tts/medium/cy_GB-bu_tts-medium.onnx.json"),
        officialVoice(id: "da_DK-talesyntese-medium", languageCode: "da", displayName: "Danish", quality: "medium", modelPath: "da/da_DK/talesyntese/medium/da_DK-talesyntese-medium.onnx", configPath: "da/da_DK/talesyntese/medium/da_DK-talesyntese-medium.onnx.json"),
        officialVoice(id: "de_DE-thorsten-high", languageCode: "de", displayName: "German", quality: "high", modelPath: "de/de_DE/thorsten/high/de_DE-thorsten-high.onnx", configPath: "de/de_DE/thorsten/high/de_DE-thorsten-high.onnx.json"),
        officialVoice(id: "el_GR-rapunzelina-medium", languageCode: "el", displayName: "Greek", quality: "medium", modelPath: "el/el_GR/rapunzelina/medium/el_GR-rapunzelina-medium.onnx", configPath: "el/el_GR/rapunzelina/medium/el_GR-rapunzelina-medium.onnx.json"),
        officialVoice(id: "es_AR-daniela-high", languageCode: "es", displayName: "Spanish", quality: "high", modelPath: "es/es_AR/daniela/high/es_AR-daniela-high.onnx", configPath: "es/es_AR/daniela/high/es_AR-daniela-high.onnx.json"),
        officialVoice(id: "eu_ES-antton-medium", languageCode: "eu", displayName: "Basque", quality: "medium", modelPath: "eu/eu_ES/antton/medium/eu_ES-antton-medium.onnx", configPath: "eu/eu_ES/antton/medium/eu_ES-antton-medium.onnx.json"),
        officialVoice(id: "fa_IR-amir-medium", languageCode: "fa", displayName: "Farsi", quality: "medium", modelPath: "fa/fa_IR/amir/medium/fa_IR-amir-medium.onnx", configPath: "fa/fa_IR/amir/medium/fa_IR-amir-medium.onnx.json"),
        officialVoice(id: "fi_FI-harri-medium", languageCode: "fi", displayName: "Finnish", quality: "medium", modelPath: "fi/fi_FI/harri/medium/fi_FI-harri-medium.onnx", configPath: "fi/fi_FI/harri/medium/fi_FI-harri-medium.onnx.json"),
        officialVoice(id: "fr_FR-mls-medium", languageCode: "fr", displayName: "French", quality: "medium", modelPath: "fr/fr_FR/mls/medium/fr_FR-mls-medium.onnx", configPath: "fr/fr_FR/mls/medium/fr_FR-mls-medium.onnx.json"),
        officialVoice(id: "hi_IN-pratham-medium", languageCode: "hi", displayName: "Hindi", quality: "medium", modelPath: "hi/hi_IN/pratham/medium/hi_IN-pratham-medium.onnx", configPath: "hi/hi_IN/pratham/medium/hi_IN-pratham-medium.onnx.json"),
        officialVoice(id: "hu_HU-anna-medium", languageCode: "hu", displayName: "Hungarian", quality: "medium", modelPath: "hu/hu_HU/anna/medium/hu_HU-anna-medium.onnx", configPath: "hu/hu_HU/anna/medium/hu_HU-anna-medium.onnx.json"),
        officialVoice(id: "id_ID-news_tts-medium", languageCode: "id", displayName: "Indonesian", quality: "medium", modelPath: "id/id_ID/news_tts/medium/id_ID-news_tts-medium.onnx", configPath: "id/id_ID/news_tts/medium/id_ID-news_tts-medium.onnx.json"),
        officialVoice(id: "is_IS-bui-medium", languageCode: "is", displayName: "Icelandic", quality: "medium", modelPath: "is/is_IS/bui/medium/is_IS-bui-medium.onnx", configPath: "is/is_IS/bui/medium/is_IS-bui-medium.onnx.json"),
        officialVoice(id: "it_IT-paola-medium", languageCode: "it", displayName: "Italian", quality: "medium", modelPath: "it/it_IT/paola/medium/it_IT-paola-medium.onnx", configPath: "it/it_IT/paola/medium/it_IT-paola-medium.onnx.json"),
        officialVoice(id: "ka_GE-natia-medium", languageCode: "ka", displayName: "Georgian", quality: "medium", modelPath: "ka/ka_GE/natia/medium/ka_GE-natia-medium.onnx", configPath: "ka/ka_GE/natia/medium/ka_GE-natia-medium.onnx.json"),
        officialVoice(id: "kk_KZ-issai-high", languageCode: "kk", displayName: "Kazakh", quality: "high", modelPath: "kk/kk_KZ/issai/high/kk_KZ-issai-high.onnx", configPath: "kk/kk_KZ/issai/high/kk_KZ-issai-high.onnx.json"),
        officialVoice(id: "ku_TR-berfin_renas-medium", languageCode: "ku", displayName: "Kurmanji Kurdish", quality: "medium", modelPath: "ku/ku_TR/berfin_renas/medium/ku_TR-berfin_renas-medium.onnx", configPath: "ku/ku_TR/berfin_renas/medium/ku_TR-berfin_renas-medium.onnx.json"),
        officialVoice(id: "lb_LU-marylux-medium", languageCode: "lb", displayName: "Luxembourgish", quality: "medium", modelPath: "lb/lb_LU/marylux/medium/lb_LU-marylux-medium.onnx", configPath: "lb/lb_LU/marylux/medium/lb_LU-marylux-medium.onnx.json"),
        officialVoice(id: "lv_LV-aivars-medium", languageCode: "lv", displayName: "Latvian", quality: "medium", modelPath: "lv/lv_LV/aivars/medium/lv_LV-aivars-medium.onnx", configPath: "lv/lv_LV/aivars/medium/lv_LV-aivars-medium.onnx.json"),
        officialVoice(id: "ml_IN-arjun-medium", languageCode: "ml", displayName: "Malayalam", quality: "medium", modelPath: "ml/ml_IN/arjun/medium/ml_IN-arjun-medium.onnx", configPath: "ml/ml_IN/arjun/medium/ml_IN-arjun-medium.onnx.json"),
        officialVoice(id: "ne_NP-chitwan-medium", languageCode: "ne", displayName: "Nepali", quality: "medium", modelPath: "ne/ne_NP/chitwan/medium/ne_NP-chitwan-medium.onnx", configPath: "ne/ne_NP/chitwan/medium/ne_NP-chitwan-medium.onnx.json"),
        officialVoice(id: "nl_BE-nathalie-medium", languageCode: "nl", displayName: "Dutch", quality: "medium", modelPath: "nl/nl_BE/nathalie/medium/nl_BE-nathalie-medium.onnx", configPath: "nl/nl_BE/nathalie/medium/nl_BE-nathalie-medium.onnx.json"),
        officialVoice(id: "no_NO-nvcc-medium", languageCode: "no", displayName: "Norwegian", quality: "medium", modelPath: "no/no_NO/nvcc/medium/no_NO-nvcc-medium.onnx", configPath: "no/no_NO/nvcc/medium/no_NO-nvcc-medium.onnx.json"),
        officialVoice(id: "pl_PL-bass-high", languageCode: "pl", displayName: "Polish", quality: "high", modelPath: "pl/pl_PL/bass/high/pl_PL-bass-high.onnx", configPath: "pl/pl_PL/bass/high/pl_PL-bass-high.onnx.json"),
        officialVoice(id: "pt_BR-cadu-medium", languageCode: "pt", displayName: "Portuguese", quality: "medium", modelPath: "pt/pt_BR/cadu/medium/pt_BR-cadu-medium.onnx", configPath: "pt/pt_BR/cadu/medium/pt_BR-cadu-medium.onnx.json"),
        officialVoice(id: "ro_RO-mihai-medium", languageCode: "ro", displayName: "Romanian", quality: "medium", modelPath: "ro/ro_RO/mihai/medium/ro_RO-mihai-medium.onnx", configPath: "ro/ro_RO/mihai/medium/ro_RO-mihai-medium.onnx.json"),
        officialVoice(id: "ru_RU-denis-medium", languageCode: "ru", displayName: "Russian", quality: "medium", modelPath: "ru/ru_RU/denis/medium/ru_RU-denis-medium.onnx", configPath: "ru/ru_RU/denis/medium/ru_RU-denis-medium.onnx.json"),
        officialVoice(id: "sk_SK-lili-medium", languageCode: "sk", displayName: "Slovak", quality: "medium", modelPath: "sk/sk_SK/lili/medium/sk_SK-lili-medium.onnx", configPath: "sk/sk_SK/lili/medium/sk_SK-lili-medium.onnx.json"),
        officialVoice(id: "sl_SI-artur-medium", languageCode: "sl", displayName: "Slovenian", quality: "medium", modelPath: "sl/sl_SI/artur/medium/sl_SI-artur-medium.onnx", configPath: "sl/sl_SI/artur/medium/sl_SI-artur-medium.onnx.json"),
        officialVoice(id: "sq_AL-edon-medium", languageCode: "sq", displayName: "Albanian", quality: "medium", modelPath: "sq/sq_AL/edon/medium/sq_AL-edon-medium.onnx", configPath: "sq/sq_AL/edon/medium/sq_AL-edon-medium.onnx.json"),
        officialVoice(id: "sr_RS-serbski_institut-medium", languageCode: "sr", displayName: "Serbian", quality: "medium", modelPath: "sr/sr_RS/serbski_institut/medium/sr_RS-serbski_institut-medium.onnx", configPath: "sr/sr_RS/serbski_institut/medium/sr_RS-serbski_institut-medium.onnx.json"),
        officialVoice(id: "sv_SE-alma-medium", languageCode: "sv", displayName: "Swedish", quality: "medium", modelPath: "sv/sv_SE/alma/medium/sv_SE-alma-medium.onnx", configPath: "sv/sv_SE/alma/medium/sv_SE-alma-medium.onnx.json"),
        officialVoice(id: "sw_CD-lanfrica-medium", languageCode: "sw", displayName: "Swahili", quality: "medium", modelPath: "sw/sw_CD/lanfrica/medium/sw_CD-lanfrica-medium.onnx", configPath: "sw/sw_CD/lanfrica/medium/sw_CD-lanfrica-medium.onnx.json"),
        officialVoice(id: "te_IN-maya-medium", languageCode: "te", displayName: "Telugu", quality: "medium", modelPath: "te/te_IN/maya/medium/te_IN-maya-medium.onnx", configPath: "te/te_IN/maya/medium/te_IN-maya-medium.onnx.json"),
        officialVoice(id: "tr_TR-dfki-medium", languageCode: "tr", displayName: "Turkish", quality: "medium", modelPath: "tr/tr_TR/dfki/medium/tr_TR-dfki-medium.onnx", configPath: "tr/tr_TR/dfki/medium/tr_TR-dfki-medium.onnx.json"),
        officialVoice(id: "uk_UA-mykyta-high", languageCode: "uk", displayName: "Ukrainian", quality: "high", modelPath: "uk/uk_UA/mykyta/high/uk_UA-mykyta-high.onnx", configPath: "uk/uk_UA/mykyta/high/uk_UA-mykyta-high.onnx.json"),
        officialVoice(id: "ur_PK-fasih-medium", languageCode: "ur", displayName: "Urdu", quality: "medium", modelPath: "ur/ur_PK/fasih/medium/ur_PK-fasih-medium.onnx", configPath: "ur/ur_PK/fasih/medium/ur_PK-fasih-medium.onnx.json")
    ]

    public static let officialCompanionVoices: [PiperVoiceDefinition] = [
        officialVoice(id: "de_DE-ramona-low", languageCode: "de", displayName: "German · Ramona", voiceName: "Ramona", gender: .female, quality: "low", modelPath: "de/de_DE/ramona/low/de_DE-ramona-low.onnx", configPath: "de/de_DE/ramona/low/de_DE-ramona-low.onnx.json"),
        officialVoice(id: "es_MX-claude-high", languageCode: "es", displayName: "Spanish · Claude", voiceName: "Claude", gender: .male, quality: "high", modelPath: "es/es_MX/claude/high/es_MX-claude-high.onnx", configPath: "es/es_MX/claude/high/es_MX-claude-high.onnx.json"),
        officialVoice(id: "eu_ES-maider-medium", languageCode: "eu", displayName: "Basque · Maider", voiceName: "Maider", gender: .female, quality: "medium", modelPath: "eu/eu_ES/maider/medium/eu_ES-maider-medium.onnx", configPath: "eu/eu_ES/maider/medium/eu_ES-maider-medium.onnx.json"),
        officialVoice(id: "fr_FR-tom-medium", languageCode: "fr", displayName: "French · Tom", voiceName: "Tom", gender: .male, quality: "medium", modelPath: "fr/fr_FR/tom/medium/fr_FR-tom-medium.onnx", configPath: "fr/fr_FR/tom/medium/fr_FR-tom-medium.onnx.json"),
        officialVoice(id: "fr_FR-upmc-medium", languageCode: "fr", displayName: "French · UPMC", voiceName: "UPMC", gender: .female, quality: "medium", modelPath: "fr/fr_FR/upmc/medium/fr_FR-upmc-medium.onnx", configPath: "fr/fr_FR/upmc/medium/fr_FR-upmc-medium.onnx.json"),
        officialVoice(id: "hi_IN-priyamvada-medium", languageCode: "hi", displayName: "Hindi · Priyamvada", voiceName: "Priyamvada", gender: .female, quality: "medium", modelPath: "hi/hi_IN/priyamvada/medium/hi_IN-priyamvada-medium.onnx", configPath: "hi/hi_IN/priyamvada/medium/hi_IN-priyamvada-medium.onnx.json"),
        officialVoice(id: "hi_IN-rohan-medium", languageCode: "hi", displayName: "Hindi · Rohan", voiceName: "Rohan", gender: .male, quality: "medium", modelPath: "hi/hi_IN/rohan/medium/hi_IN-rohan-medium.onnx", configPath: "hi/hi_IN/rohan/medium/hi_IN-rohan-medium.onnx.json"),
        officialVoice(id: "hu_HU-imre-medium", languageCode: "hu", displayName: "Hungarian · Imre", voiceName: "Imre", gender: .male, quality: "medium", modelPath: "hu/hu_HU/imre/medium/hu_HU-imre-medium.onnx", configPath: "hu/hu_HU/imre/medium/hu_HU-imre-medium.onnx.json"),
        officialVoice(id: "is_IS-salka-medium", languageCode: "is", displayName: "Icelandic · Salka", voiceName: "Salka", gender: .female, quality: "medium", modelPath: "is/is_IS/salka/medium/is_IS-salka-medium.onnx", configPath: "is/is_IS/salka/medium/is_IS-salka-medium.onnx.json"),
        officialVoice(id: "ml_IN-meera-medium", languageCode: "ml", displayName: "Malayalam · Meera", voiceName: "Meera", gender: .female, quality: "medium", modelPath: "ml/ml_IN/meera/medium/ml_IN-meera-medium.onnx", configPath: "ml/ml_IN/meera/medium/ml_IN-meera-medium.onnx.json"),
        officialVoice(id: "nl_NL-alex-medium", languageCode: "nl", displayName: "Dutch · Alex", voiceName: "Alex", gender: .male, quality: "medium", modelPath: "nl/nl_NL/alex/medium/nl_NL-alex-medium.onnx", configPath: "nl/nl_NL/alex/medium/nl_NL-alex-medium.onnx.json"),
        officialVoice(id: "pl_PL-gosia-medium", languageCode: "pl", displayName: "Polish · Gosia", voiceName: "Gosia", gender: .female, quality: "medium", modelPath: "pl/pl_PL/gosia/medium/pl_PL-gosia-medium.onnx", configPath: "pl/pl_PL/gosia/medium/pl_PL-gosia-medium.onnx.json"),
        officialVoice(id: "ru_RU-irina-medium", languageCode: "ru", displayName: "Russian · Irina", voiceName: "Irina", gender: .female, quality: "medium", modelPath: "ru/ru_RU/irina/medium/ru_RU-irina-medium.onnx", configPath: "ru/ru_RU/irina/medium/ru_RU-irina-medium.onnx.json"),
        officialVoice(id: "te_IN-venkatesh-medium", languageCode: "te", displayName: "Telugu · Venkatesh", voiceName: "Venkatesh", gender: .male, quality: "medium", modelPath: "te/te_IN/venkatesh/medium/te_IN-venkatesh-medium.onnx", configPath: "te/te_IN/venkatesh/medium/te_IN-venkatesh-medium.onnx.json"),
        officialVoice(id: "uk_UA-tetiana-high", languageCode: "uk", displayName: "Ukrainian · Tetiana", voiceName: "Tetiana", gender: .female, quality: "high", modelPath: "uk/uk_UA/tetiana/high/uk_UA-tetiana-high.onnx", configPath: "uk/uk_UA/tetiana/high/uk_UA-tetiana-high.onnx.json")
    ]

    // Keep the upstream full-precision retrains separate from the previous int8 cache.
    public static let chaowenRetrained = PiperVoiceDefinition(
        id: "zh_CN-chaowen-hifi92", languageCode: "zh", displayName: "Chinese · Chaowen (Hi-Fi 92)",
        voiceName: "Chaowen (Hi-Fi 92)", gender: .male, isCommon: false, quality: "medium",
        modelPath: "zh_CN-chaowen-hifi92/model.onnx", configPath: "zh_CN-chaowen-hifi92/model.onnx.json",
        espeakDataPath: nil, phonemeMode: .pinyin, sampleRate: 22_050, sourceRepo: officialRepo,
        sourceModelPath: "zh/zh_CN/chaowen/medium/zh_CN-chaowen-medium.onnx",
        sourceConfigPath: "zh/zh_CN/chaowen/medium/zh_CN-chaowen-medium.onnx.json"
    )

    public static let vaisRetrained = PiperVoiceDefinition(
        id: "vi_VN-vais1000-hifi92", languageCode: "vi", displayName: "Vietnamese · Vais1000 (Hi-Fi 92)",
        voiceName: "Vais1000 (Hi-Fi 92)", gender: .neutral, isCommon: false, quality: "medium",
        modelPath: "vi_VN-vais1000-hifi92/model.onnx", configPath: "vi_VN-vais1000-hifi92/model.onnx.json",
        espeakDataPath: sharedEspeakDataPath, phonemeMode: .espeak, sampleRate: 22_050, sourceRepo: officialRepo,
        sourceModelPath: "vi/vi_VN/vais1000/medium/vi_VN-vais1000-medium.onnx",
        sourceConfigPath: "vi/vi_VN/vais1000/medium/vi_VN-vais1000-medium.onnx.json",
        sourceEspeakDataRepo: vtranslatorRepo, sourceEspeakDataPath: sharedEspeakSourcePath
    )

    public static let commonVoices = [chinese, chineseMale, vietnamese, english, englishMale]
    public static let additionalVoices = [chaowenRetrained, vaisRetrained] + officialRecommendedVoices + officialCompanionVoices
    public static let voices = commonVoices + additionalVoices
    public static let supplementaryDefaultVoices: [PiperVoiceDefinition] = {
        let targetIDs = [
            "zh_CN-chaowen-hifi92",
            "en_US-ryan-high",
            "vi_VN-vais1000-hifi92",
            "id_ID-news_tts-medium",
            "ar_JO-kareem-medium",
            "pt_BR-cadu-medium",
            "ru_RU-denis-medium",
            "tr_TR-dfki-medium",
            "uk_UA-mykyta-high"
        ]
        return targetIDs.compactMap { id in voices.first(where: { $0.id == id }) }
    }()

    public static func voice(for languageCode: String) -> PiperVoiceDefinition? {
        let normalized = EngineCapabilityMatrix.normalizedLanguageCode(languageCode)
        let lookupCode = ["zh-hant", "yue"].contains(normalized) ? "zh" : normalized
        return voices.first { $0.languageCode == lookupCode }
    }

    public static func voice(id: String) -> PiperVoiceDefinition? {
        voices.first { $0.id == id }
    }

    public static func voices(for languageCode: String) -> [PiperVoiceDefinition] {
        let normalized = EngineCapabilityMatrix.normalizedLanguageCode(languageCode)
        let lookupCode = ["zh-hant", "yue"].contains(normalized) ? "zh" : normalized
        return voices.filter { $0.languageCode == lookupCode }
    }

    public static func readyVoice(for languageCode: String, root: URL) -> PiperVoiceDefinition? {
        let candidates = voices(for: languageCode).filter { $0.isReadyForSynthesis(root: root) }
        return candidates.max { qualityRank(of: $0) < qualityRank(of: $1) }
    }

    private static func qualityRank(of voice: PiperVoiceDefinition) -> Int {
        let qualityScore: Int
        switch voice.quality.lowercased() {
        case "high":
            qualityScore = 400
        case "medium" where voice.id.contains("hifi92"):
            qualityScore = 350
        case "medium" where voice.sourceRepo == officialRepo:
            qualityScore = 300
        case "medium":
            qualityScore = 200
        default:
            qualityScore = 100
        }
        let primaryBonus = officialCompanionVoices.contains(voice) ? 0 : 10
        return qualityScore + primaryBonus
    }

    public static func readyVoice(
        preferredID: String?,
        languageCode: String,
        root: URL
    ) -> PiperVoiceDefinition? {
        if let preferredID,
           let voice = readyVoice(id: preferredID, languageCode: languageCode, root: root) {
            return voice
        }
        return readyVoice(for: languageCode, root: root)
    }

    public static func readyVoice(id: String, languageCode: String, root: URL) -> PiperVoiceDefinition? {
        guard let voice = voice(id: id),
              voices(for: languageCode).contains(voice),
              voice.isReadyForSynthesis(root: root) else {
            return nil
        }
        return voice
    }

    public static func isPackReady(root: URL) -> Bool {
        voices.allSatisfy { $0.isReady(root: root) }
    }

    public static func hasReadyVoice(root: URL) -> Bool {
        voices.contains { $0.isReady(root: root) }
    }

    public static func hasAllSupplementaryVoices(root: URL) -> Bool {
        supplementaryDefaultVoices.allSatisfy { $0.isReady(root: root) }
    }

    public static func downloadedVoices(root: URL) -> [PiperVoiceDefinition] {
        voices.filter { $0.isReady(root: root) }
    }

    public static func defaultVisibleVoices(root: URL) -> [PiperVoiceDefinition] {
        uniqueVoices(downloadedVoices(root: root) + commonVoices)
    }

    public static func collapsedVoices(root: URL) -> [PiperVoiceDefinition] {
        let visibleIDs = Set(defaultVisibleVoices(root: root).map(\.id))
        return voices.filter { !visibleIDs.contains($0.id) }
    }

    private static func uniqueVoices(_ candidates: [PiperVoiceDefinition]) -> [PiperVoiceDefinition] {
        var seen = Set<String>()
        return candidates.filter { voice in
            seen.insert(voice.id).inserted
        }
    }
}
