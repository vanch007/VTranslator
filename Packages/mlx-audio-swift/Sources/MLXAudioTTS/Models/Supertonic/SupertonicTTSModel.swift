import Foundation
import HuggingFace
@preconcurrency import MLX
import MLXAudioCore
@preconcurrency import MLXLMCommon

private let supertonicDefaultVoice = "M1"
private let supertonicDefaultSteps = 8
private let supertonicDefaultSpeed: Float = 1.05
private let supertonicDefaultSilenceDuration: Float = 0.3

private let supertonicLanguages: Set<String> = [
    "en", "ko", "ja", "ar", "bg", "cs", "da", "de", "el", "es", "et", "fi",
    "fr", "hi", "hr", "hu", "id", "it", "lt", "lv", "nl", "pl", "pt", "ro",
    "ru", "sk", "sl", "sv", "tr", "uk", "vi", "na",
]

public final class SupertonicTTSModel: SpeechGenerationModel, @unchecked Sendable {
    public let sampleRate: Int
    public let defaultGenerationParameters: GenerateParameters

    private let modelDir: URL
    private let textProcessor: SupertonicUnicodeProcessor
    private let durationPredictor: SupertonicMLXGraph
    private let textEncoder: SupertonicMLXGraph
    private let vectorEstimator: SupertonicMLXGraph
    private let vocoder: SupertonicMLXGraph
    private let baseChunkSize: Int
    private let chunkCompressFactor: Int
    private let latentDim: Int

    private init(
        modelDir: URL,
        textProcessor: SupertonicUnicodeProcessor,
        durationPredictor: SupertonicMLXGraph,
        textEncoder: SupertonicMLXGraph,
        vectorEstimator: SupertonicMLXGraph,
        vocoder: SupertonicMLXGraph,
        sampleRate: Int,
        baseChunkSize: Int,
        chunkCompressFactor: Int,
        latentDim: Int
    ) {
        self.modelDir = modelDir
        self.textProcessor = textProcessor
        self.durationPredictor = durationPredictor
        self.textEncoder = textEncoder
        self.vectorEstimator = vectorEstimator
        self.vocoder = vocoder
        self.sampleRate = sampleRate
        self.baseChunkSize = baseChunkSize
        self.chunkCompressFactor = chunkCompressFactor
        self.latentDim = latentDim
        self.defaultGenerationParameters = GenerateParameters(maxTokens: supertonicDefaultSteps, temperature: 0)
    }

    public static func fromPretrained(
        _ modelRepo: String,
        cache: HubCache = .default
    ) async throws -> SupertonicTTSModel {
        let hfToken: String? = ProcessInfo.processInfo.environment["HF_TOKEN"]
            ?? Bundle.main.object(forInfoDictionaryKey: "HF_TOKEN") as? String

        guard let repoID = Repo.ID(rawValue: modelRepo) else {
            throw AudioGenerationError.invalidInput("Invalid repository ID: \(modelRepo)")
        }

        let modelDir = try await ModelUtils.resolveOrDownloadModel(
            repoID: repoID,
            requiredExtension: "npz",
            configurationFileName: "tts.json",
            hfToken: hfToken,
            cache: cache
        )
        return try await fromModelDirectory(modelDir)
    }

    public static func fromModelDirectory(_ modelDir: URL) async throws -> SupertonicTTSModel {
        try validateModelDirectory(modelDir)

        let configData = try Data(contentsOf: modelDir.appendingPathComponent("tts.json"))
        let config = try JSONDecoder().decode(SupertonicConfig.self, from: configData)
        let textProcessor = try SupertonicUnicodeProcessor(
            url: modelDir.appendingPathComponent("unicode_indexer.json")
        )

        let graphsDir = modelDir.appendingPathComponent("graphs")
        let weightsDir = modelDir.appendingPathComponent("weights")
        let model = try SupertonicTTSModel(
            modelDir: modelDir,
            textProcessor: textProcessor,
            durationPredictor: SupertonicMLXGraph(
                graphURL: graphsDir.appendingPathComponent("duration_predictor.json"),
                weightsURL: weightsDir.appendingPathComponent("duration_predictor.npz")
            ),
            textEncoder: SupertonicMLXGraph(
                graphURL: graphsDir.appendingPathComponent("text_encoder.json"),
                weightsURL: weightsDir.appendingPathComponent("text_encoder.npz")
            ),
            vectorEstimator: SupertonicMLXGraph(
                graphURL: graphsDir.appendingPathComponent("vector_estimator.json"),
                weightsURL: weightsDir.appendingPathComponent("vector_estimator.npz")
            ),
            vocoder: SupertonicMLXGraph(
                graphURL: graphsDir.appendingPathComponent("vocoder.json"),
                weightsURL: weightsDir.appendingPathComponent("vocoder.npz")
            ),
            sampleRate: config.ae.sampleRate,
            baseChunkSize: config.ae.baseChunkSize,
            chunkCompressFactor: config.ttl.chunkCompressFactor,
            latentDim: config.ttl.latentDim
        )
        MLX.eval(model.durationPredictor.weightsForEvaluation)
        MLX.eval(model.textEncoder.weightsForEvaluation)
        MLX.eval(model.vectorEstimator.weightsForEvaluation)
        MLX.eval(model.vocoder.weightsForEvaluation)
        return model
    }

    public static func isSupertonicDirectory(_ modelDir: URL) -> Bool {
        let requiredFiles = [
            "tts.json",
            "unicode_indexer.json",
            "graphs/duration_predictor.json",
            "graphs/text_encoder.json",
            "graphs/vector_estimator.json",
            "graphs/vocoder.json",
            "weights/duration_predictor.npz",
            "weights/text_encoder.npz",
            "weights/vector_estimator.npz",
            "weights/vocoder.npz",
            "voice_styles/M1.json",
        ]
        return requiredFiles.allSatisfy {
            FileManager.default.fileExists(atPath: modelDir.appendingPathComponent($0).path)
        }
    }

    public func generate(
        text: String,
        voice: String?,
        refAudio: MLXArray?,
        refText: String?,
        language: String?,
        generationParameters: GenerateParameters
    ) async throws -> MLXArray {
        _ = refAudio
        _ = refText
        let lang = Self.normalizedLanguage(language)
        guard supertonicLanguages.contains(lang) else {
            throw AudioGenerationError.invalidInput("Supertonic does not support language: \(language ?? "")")
        }

        let voiceStyle = try loadVoiceStyle(voice ?? supertonicDefaultVoice)
        let totalStep = max(1, generationParameters.maxTokens ?? supertonicDefaultSteps)
        let chunks = Self.chunkText(text, maxLength: lang == "ko" || lang == "ja" ? 120 : 300)
        var audioChunks: [MLXArray] = []
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let audio = try infer(
                text: chunk,
                language: lang,
                style: voiceStyle,
                totalStep: totalStep,
                speed: supertonicDefaultSpeed,
                seed: index
            )
            audioChunks.append(audio.reshaped([-1]))
            if index < chunks.count - 1 {
                audioChunks.append(MLXArray.zeros([Int(Float(sampleRate) * supertonicDefaultSilenceDuration)]))
            }
        }
        guard !audioChunks.isEmpty else { return MLXArray.zeros([0]) }
        let output = audioChunks.count == 1 ? audioChunks[0] : MLX.concatenated(audioChunks, axis: 0)
        MLX.eval(output)
        return output
    }

    public func generateStream(
        text: String,
        voice: String?,
        refAudio: MLXArray?,
        refText: String?,
        language: String?,
        generationParameters: GenerateParameters
    ) -> AsyncThrowingStream<AudioGeneration, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioGeneration, Error>.makeStream()
        let task = Task { @Sendable [weak self] in
            guard let self else {
                continuation.finish(throwing: AudioGenerationError.modelNotInitialized("Model deallocated"))
                return
            }
            do {
                let audio = try await self.generate(
                    text: text,
                    voice: voice,
                    refAudio: refAudio,
                    refText: refText,
                    language: language,
                    generationParameters: generationParameters
                )
                continuation.yield(.audio(audio))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { @Sendable _ in task.cancel() }
        return stream
    }

    private func infer(
        text: String,
        language: String,
        style: SupertonicStyle,
        totalStep: Int,
        speed: Float,
        seed: Int?
    ) throws -> MLXArray {
        let processed = try textProcessor.process(texts: [text], languages: [language])
        var duration = try durationPredictor([
            "text_ids": processed.textIDs,
            "style_dp": style.dp,
            "text_mask": processed.textMask,
        ])[0].asType(.float32)
        duration = duration / speed

        let textEmbedding = try textEncoder([
            "text_ids": processed.textIDs,
            "style_ttl": style.ttl,
            "text_mask": processed.textMask,
        ])[0]

        var (latent, latentMask) = sampleNoisyLatent(duration: duration, seed: seed)
        let batchSize = processed.textIDs.shape.first ?? 1
        let totalStepArray = MLXArray(Array(repeating: Float(totalStep), count: batchSize), [batchSize])
        for step in 0 ..< totalStep {
            try Task.checkCancellation()
            let currentStep = MLXArray(Array(repeating: Float(step), count: batchSize), [batchSize])
            latent = try vectorEstimator([
                "noisy_latent": latent,
                "text_emb": textEmbedding,
                "style_ttl": style.ttl,
                "text_mask": processed.textMask,
                "latent_mask": latentMask,
                "current_step": currentStep,
                "total_step": totalStepArray,
            ])[0]
            MLX.eval(latent)
        }

        return try vocoder(["latent": latent])[0].asType(.float32)
    }

    private func sampleNoisyLatent(duration: MLXArray, seed: Int?) -> (MLXArray, MLXArray) {
        let durationValues = duration.asArray(Float.self)
        let batchSize = max(durationValues.count, 1)
        let maxDuration = max(durationValues.max() ?? 0.1, 0.1)
        let wavLenMax = Int(ceil(maxDuration * Float(sampleRate)))
        let wavLengths = durationValues.map { max(1, Int(ceil($0 * Float(sampleRate)))) }
        let chunkSize = baseChunkSize * chunkCompressFactor
        let latentLength = max(1, (wavLenMax + chunkSize - 1) / chunkSize)
        let latentDimension = latentDim * chunkCompressFactor
        let shape = [batchSize, latentDimension, latentLength]
        let noisy: MLXArray
        if let seed {
            noisy = MLXRandom.normal(shape, dtype: .float32, key: MLXRandom.key(UInt64(seed)))
        } else {
            noisy = MLXRandom.normal(shape, dtype: .float32)
        }
        let latentLengths = wavLengths.map { max(1, ($0 + chunkSize - 1) / chunkSize) }
        let mask = Self.lengthToMask(lengths: latentLengths, maxLength: latentLength)
        return (noisy * mask, mask)
    }

    private func loadVoiceStyle(_ voice: String) throws -> SupertonicStyle {
        let normalized = voice
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ".json", with: "")
        let voiceName = normalized.isEmpty ? supertonicDefaultVoice : normalized
        let url: URL
        if voiceName.contains("/") {
            url = URL(fileURLWithPath: voiceName)
        } else {
            url = modelDir.appendingPathComponent("voice_styles").appendingPathComponent("\(voiceName).json")
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioGenerationError.invalidInput("Missing Supertonic voice style: \(voiceName)")
        }
        let data = try Data(contentsOf: url)
        let raw = try JSONDecoder().decode(SupertonicVoiceStyleFile.self, from: data)
        return try SupertonicStyle(raw)
    }

    private static func validateModelDirectory(_ modelDir: URL) throws {
        guard isSupertonicDirectory(modelDir) else {
            throw AudioGenerationError.modelNotInitialized("Invalid Supertonic MLX directory: \(modelDir.path)")
        }
    }

    private static func normalizedLanguage(_ language: String?) -> String {
        let normalized = (language ?? "en")
            .replacingOccurrences(of: "_", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized == "fil" || normalized.hasPrefix("fil-") {
            return "na"
        }
        if normalized == "zh" || normalized.hasPrefix("zh-") || normalized == "yue" || normalized.hasPrefix("yue-") {
            return "na"
        }
        return normalized.split(separator: "-", maxSplits: 1).first.map(String.init) ?? "en"
    }

    private static func lengthToMask(lengths: [Int], maxLength: Int? = nil) -> MLXArray {
        let width = max(maxLength ?? (lengths.max() ?? 1), 1)
        var values = [Float]()
        values.reserveCapacity(lengths.count * width)
        for length in lengths {
            for index in 0 ..< width {
                values.append(index < length ? 1 : 0)
            }
        }
        return MLXArray(values, [lengths.count, 1, width])
    }

    private static func chunkText(_ text: String, maxLength: Int) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var chunks: [String] = []
        let paragraphs = trimmed
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for paragraph in paragraphs.isEmpty ? [trimmed] : paragraphs {
            var current = ""
            for part in splitSentences(paragraph) {
                guard !part.isEmpty else { continue }
                if current.count + part.count + 1 <= maxLength {
                    current += current.isEmpty ? part : " \(part)"
                } else {
                    if !current.isEmpty { chunks.append(current) }
                    current = part
                }
            }
            if current.isEmpty {
                chunks.append(paragraph)
            } else {
                chunks.append(current)
            }
        }
        return chunks
    }

    private static func splitSentences(_ text: String) -> [String] {
        let terminalPunctuation = Set(".!?。！？")
        let chars = Array(text)
        var sentences: [String] = []
        var current = ""
        for index in chars.indices {
            let char = chars[index]
            current.append(char)
            guard terminalPunctuation.contains(char) else { continue }
            let next = chars.index(after: index)
            if next == chars.endIndex || chars[next].isWhitespace {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { sentences.append(trimmed) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences.isEmpty ? [text] : sentences
    }
}

private struct SupertonicConfig: Decodable {
    struct AE: Decodable {
        let sampleRate: Int
        let baseChunkSize: Int

        enum CodingKeys: String, CodingKey {
            case sampleRate = "sample_rate"
            case baseChunkSize = "base_chunk_size"
        }
    }

    struct TTL: Decodable {
        let latentDim: Int
        let chunkCompressFactor: Int

        enum CodingKeys: String, CodingKey {
            case latentDim = "latent_dim"
            case chunkCompressFactor = "chunk_compress_factor"
        }
    }

    let ae: AE
    let ttl: TTL
}

private struct SupertonicProcessedText {
    let textIDs: MLXArray
    let textMask: MLXArray
}

private final class SupertonicUnicodeProcessor {
    private let indexer: [UInt32: Int]

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        let raw = try JSONSerialization.jsonObject(with: data)
        if let list = raw as? [Any] {
            var map: [UInt32: Int] = [:]
            for (index, value) in list.enumerated() {
                if let intValue = value as? Int {
                    map[UInt32(index)] = intValue
                }
            }
            indexer = map
        } else if let dictionary = raw as? [String: Any] {
            var map: [UInt32: Int] = [:]
            for (key, value) in dictionary {
                if let scalar = UInt32(key), let intValue = value as? Int {
                    map[scalar] = intValue
                }
            }
            indexer = map
        } else {
            throw AudioGenerationError.invalidInput("Invalid unicode_indexer.json")
        }
    }

    func process(texts: [String], languages: [String]) throws -> SupertonicProcessedText {
        let processed = try zip(texts, languages).map { try preprocess(text: $0.0, language: $0.1) }
        let lengths = processed.map { $0.unicodeScalars.count }
        let maxLength = max(lengths.max() ?? 1, 1)
        var ids = Array(repeating: Int(0), count: processed.count * maxLength)
        for (row, text) in processed.enumerated() {
            for (column, scalar) in text.unicodeScalars.enumerated() {
                guard let token = indexer[scalar.value] else {
                    throw AudioGenerationError.invalidInput("Supertonic unicode index missing scalar: \(scalar.value)")
                }
                ids[row * maxLength + column] = token
            }
        }
        let textIDs = MLXArray(int64: ids, [processed.count, maxLength])
        let textMask = SupertonicTTSModel.lengthToMaskForProcessor(lengths: lengths, maxLength: maxLength)
        return SupertonicProcessedText(textIDs: textIDs, textMask: textMask)
    }

    private func preprocess(text: String, language: String) throws -> String {
        guard supertonicLanguages.contains(language) else {
            throw AudioGenerationError.invalidInput("Invalid Supertonic language: \(language)")
        }
        var result = text.decomposedStringWithCompatibilityMapping
        result = String(result.unicodeScalars.filter { scalar in
            !Self.isEmojiOrSymbolScalar(scalar.value)
        })
        let replacements: [(String, String)] = [
            ("–", "-"), ("‑", "-"), ("—", "-"), ("_", " "),
            ("\u{201c}", "\""), ("\u{201d}", "\""),
            ("\u{2018}", "'"), ("\u{2019}", "'"),
            ("´", "'"), ("`", "'"),
            ("[", " "), ("]", " "), ("|", " "), ("/", " "),
            ("#", " "), ("→", " "), ("←", " "),
            ("@", " at "), ("e.g.,", "for example, "), ("i.e.,", "that is, "),
        ]
        for (source, target) in replacements {
            result = result.replacingOccurrences(of: source, with: target)
        }
        result = Self.replace(result, pattern: "[♥☆♡©\\\\]", with: "")
        for (pattern, replacement) in [
            (" ,", ","), (" \\.", "."), (" !", "!"), (" \\?", "?"),
            (" ;", ";"), (" :", ":"), (" '", "'"),
        ] {
            result = Self.replace(result, pattern: pattern, with: replacement)
        }
        while result.contains("\"\"") { result = result.replacingOccurrences(of: "\"\"", with: "\"") }
        while result.contains("''") { result = result.replacingOccurrences(of: "''", with: "'") }
        while result.contains("``") { result = result.replacingOccurrences(of: "``", with: "`") }
        result = Self.replace(result, pattern: "\\s+", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !Self.hasTerminalPunctuation(result) {
            result += "."
        }
        return "<\(language)>\(result)</\(language)>"
    }

    private static func isEmojiOrSymbolScalar(_ value: UInt32) -> Bool {
        switch value {
        case 0x1F600...0x1F64F, 0x1F300...0x1F5FF, 0x1F680...0x1F6FF,
             0x1F700...0x1F77F, 0x1F780...0x1F7FF, 0x1F800...0x1F8FF,
             0x1F900...0x1F9FF, 0x1FA00...0x1FA6F, 0x1FA70...0x1FAFF,
             0x2600...0x26FF, 0x2700...0x27BF, 0x1F1E6...0x1F1FF:
            return true
        default:
            return false
        }
    }

    private static func replace(_ text: String, pattern: String, with replacement: String) -> String {
        text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
    }

    private static func hasTerminalPunctuation(_ text: String) -> Bool {
        guard let last = text.unicodeScalars.last else { return false }
        return ".!?;:,'\"')]}…。」』】〉》›»".unicodeScalars.contains(last)
    }
}

private extension SupertonicTTSModel {
    static func lengthToMaskForProcessor(lengths: [Int], maxLength: Int) -> MLXArray {
        lengthToMask(lengths: lengths, maxLength: maxLength)
    }
}

private struct SupertonicStyle {
    let ttl: MLXArray
    let dp: MLXArray

    init(_ raw: SupertonicVoiceStyleFile) throws {
        ttl = try raw.styleTTL.array()
        dp = try raw.styleDP.array()
    }
}

private struct SupertonicVoiceStyleFile: Decodable {
    let styleTTL: SupertonicVoiceStyleArray
    let styleDP: SupertonicVoiceStyleArray

    enum CodingKeys: String, CodingKey {
        case styleTTL = "style_ttl"
        case styleDP = "style_dp"
    }
}

private struct SupertonicVoiceStyleArray: Decodable {
    let dims: [Int]
    let data: [Float]

    enum CodingKeys: String, CodingKey {
        case dims
        case data
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dims = try container.decode([Int].self, forKey: .dims)
        data = try container.decode(SupertonicJSONValue.self, forKey: .data).flattenedFloats
    }

    func array() throws -> MLXArray {
        guard dims.count >= 3 else {
            throw AudioGenerationError.invalidInput("Invalid Supertonic voice style dims: \(dims)")
        }
        guard data.count == dims.reduce(1, *) else {
            throw AudioGenerationError.invalidInput("Invalid Supertonic voice style data count")
        }
        return MLXArray(data, dims)
    }
}

private final class SupertonicMLXGraph {
    let weightsForEvaluation: [MLXArray]

    private let inputs: [String]
    private let outputs: [String]
    private let nodes: [SupertonicGraphNode]
    private let weights: [String: MLXArray]

    init(graphURL: URL, weightsURL: URL) throws {
        let definition = try JSONDecoder().decode(
            SupertonicGraphDefinition.self,
            from: Data(contentsOf: graphURL)
        )
        let arrays = try SupertonicNPZ.load(url: weightsURL)
        var resolvedWeights: [String: MLXArray] = [:]
        for (name, key) in definition.weightMap {
            guard let array = arrays[key] else {
                throw AudioGenerationError.modelNotInitialized("Missing Supertonic weight \(key) for \(name)")
            }
            resolvedWeights[name] = array
        }
        inputs = definition.inputs
        outputs = definition.outputs
        nodes = definition.nodes
        weights = resolvedWeights
        weightsForEvaluation = Array(resolvedWeights.values)
    }

    func callAsFunction(_ inputValues: [String: MLXArray]) throws -> [MLXArray] {
        var env = weights
        for input in inputs {
            if let value = inputValues[input] {
                env[input] = value
            }
        }

        for node in nodes {
            let values = try node.inputs.compactMap { name -> MLXArray? in
                guard !name.isEmpty else { return nil }
                guard let value = env[name] else {
                    throw AudioGenerationError.modelNotInitialized("Missing Supertonic graph input \(name)")
                }
                return value
            }
            let result = try run(node.opType, values, node.attrs, outputCount: node.outputs.count)
            if node.outputs.count == 1 {
                guard let first = result.first else {
                    throw AudioGenerationError.modelNotInitialized("Supertonic op \(node.opType) returned no output")
                }
                env[node.outputs[0]] = first
            } else {
                for (name, value) in zip(node.outputs, result) {
                    env[name] = value
                }
            }
        }

        return try outputs.map { name in
            guard let value = env[name] else {
                throw AudioGenerationError.modelNotInitialized("Missing Supertonic graph output \(name)")
            }
            return value
        }
    }

    private func run(
        _ op: String,
        _ inputs: [MLXArray],
        _ attrs: [String: SupertonicJSONValue],
        outputCount: Int
    ) throws -> [MLXArray] {
        switch op {
        case "Add":
            return [inputs[0] + inputs[1]]
        case "Sub":
            return [inputs[0] - inputs[1]]
        case "Mul":
            return [inputs[0] * inputs[1]]
        case "Div":
            return [inputs[0] / inputs[1]]
        case "Pow":
            return [MLX.pow(inputs[0], inputs[1])]
        case "Equal":
            return [inputs[0] .== inputs[1]]
        case "Where":
            return [MLX.where(inputs[0], inputs[1], inputs[2])]
        case "MatMul":
            return [MLX.matmul(inputs[0], inputs[1])]
        case "Gemm":
            var a = inputs[0]
            var b = inputs[1]
            if attrs["transA"]?.intValue == 1 { a = a.transposed() }
            if attrs["transB"]?.intValue == 1 { b = b.transposed() }
            let alpha = attrs["alpha"]?.floatValue ?? 1
            let beta = attrs["beta"]?.floatValue ?? 1
            var y = MLX.matmul(a, b) * alpha
            if inputs.count > 2 { y = y + inputs[2] * beta }
            return [y]
        case "Conv":
            var x = inputs[0].transposed(0, 2, 1)
            let pads = attrs["pads"]?.intArray ?? [0, 0]
            if pads.count >= 2, pads[0] != 0 || pads[1] != 0 {
                x = MLX.padded(x, widths: [0, pads[0], 0].zipPairs([0, pads[1], 0]))
            }
            let w = inputs[1].transposed(0, 2, 1)
            let stride = attrs["strides"]?.intArray.first ?? 1
            let dilation = attrs["dilations"]?.intArray.first ?? 1
            let group = attrs["group"]?.intValue ?? 1
            var y = MLX.conv1d(x, w, stride: stride, padding: 0, dilation: dilation, groups: group)
                .transposed(0, 2, 1)
            if inputs.count > 2 {
                y = y + inputs[2].reshaped([1, -1, 1])
            }
            return [y]
        case "BatchNormalization":
            let x = inputs[0]
            let epsilon = attrs["epsilon"]?.floatValue ?? 1e-5
            var shape = Array(repeating: 1, count: x.ndim)
            if shape.count > 1 { shape[1] = -1 }
            let scale = inputs[1].reshaped(shape)
            let bias = inputs[2].reshaped(shape)
            let mean = inputs[3].reshaped(shape)
            let variance = inputs[4].reshaped(shape)
            return [((x - mean) / MLX.sqrt(variance + epsilon)) * scale + bias]
        case "PRelu":
            let x = inputs[0]
            let slope = inputs[1]
            return [MLX.maximum(x, 0) + slope * MLX.minimum(x, 0)]
        case "Relu":
            return [MLX.maximum(inputs[0], 0)]
        case "Erf":
            return [MLX.erf(inputs[0])]
        case "Exp":
            return [MLX.exp(inputs[0])]
        case "Sin":
            return [MLX.sin(inputs[0])]
        case "Cos":
            return [MLX.cos(inputs[0])]
        case "Tanh":
            return [MLX.tanh(inputs[0])]
        case "Softplus":
            return [MLX.logAddExp(inputs[0], MLXArray(0, dtype: inputs[0].dtype))]
        case "Softmax":
            return [MLX.softmax(inputs[0], axis: attrs["axis"]?.intValue ?? -1)]
        case "LayerNormalization":
            let axis = attrs["axis"]?.intValue ?? -1
            guard axis == -1 || axis == inputs[0].ndim - 1 else {
                throw AudioGenerationError.modelNotInitialized("Supertonic LayerNormalization only supports last axis")
            }
            return [MLX.layerNorm(
                inputs[0],
                weight: inputs.count > 1 ? inputs[1] : nil,
                bias: inputs.count > 2 ? inputs[2] : nil,
                eps: attrs["epsilon"]?.floatValue ?? 1e-5
            )]
        case "Shape":
            return [MLXArray(int64: inputs[0].shape, [inputs[0].ndim])]
        case "Gather":
            return [MLX.take(inputs[0], inputs[1], axis: attrs["axis"]?.intValue ?? 0)]
        case "Concat":
            return [MLX.concatenated(inputs, axis: attrs["axis"]?.intValue ?? 0)]
        case "Unsqueeze":
            var x = inputs[0]
            for axis in inputs[1].intVector().sorted() {
                x = x.expandedDimensions(axis: axis)
            }
            return [x]
        case "Squeeze":
            if inputs.count > 1 {
                return [MLX.squeezed(inputs[0], axes: inputs[1].intVector())]
            }
            return [MLX.squeezed(inputs[0])]
        case "Reshape":
            return [inputs[0].reshaped(inputs[1].intVector())]
        case "Transpose":
            if let perm = attrs["perm"]?.intArray {
                return [inputs[0].transposed(axes: perm)]
            }
            return [inputs[0].transposed()]
        case "Slice":
            return [try slice(inputs)]
        case "Pad":
            let pads = inputs[1].intVector()
            let rank = inputs[0].ndim
            guard pads.count >= rank * 2 else {
                throw AudioGenerationError.modelNotInitialized("Invalid Supertonic Pad widths")
            }
            let widths = (0 ..< rank).map { IntOrPair((pads[$0], pads[$0 + rank])) }
            let mode = attrs["mode"]?.stringValue == "edge" ? PadMode.edge : PadMode.constant
            let value = inputs.count > 2 ? MLXArray(inputs[2].item(Float.self), dtype: inputs[0].dtype) : nil
            return [MLX.padded(inputs[0], widths: widths, mode: mode, value: value)]
        case "Cast":
            guard let dtype = attrs["to"]?.intValue.flatMap(SupertonicNPZ.dtypeFromONNX) else {
                return [inputs[0]]
            }
            return [inputs[0].asType(dtype)]
        case "ConstantOfShape":
            let shape = inputs[0].intVector()
            guard let value = attrs["value"]?.objectValue else {
                return [MLXArray.zeros(shape, dtype: .float32)]
            }
            let dtype = SupertonicNPZ.dtypeFromName(value["dtype"]?.stringValue ?? "float32")
            let fill = value["data"]?.floatArray.first ?? 0
            return [MLX.full(shape, values: MLXArray(fill, dtype: dtype), dtype: dtype)]
        case "Clip":
            var x = inputs[0]
            if inputs.count > 1 { x = MLX.maximum(x, inputs[1].item(Float.self)) }
            if inputs.count > 2 { x = MLX.minimum(x, inputs[2].item(Float.self)) }
            return [x]
        case "Expand":
            let requested = inputs[1].intVector()
            let inputShape = inputs[0].shape
            let rank = max(requested.count, inputShape.count)
            let paddedRequested = Array(repeating: 1, count: rank - requested.count) + requested
            let paddedInput = Array(repeating: 1, count: rank - inputShape.count) + inputShape
            let shape = zip(paddedRequested, paddedInput).map { max($0.0, $0.1) }
            return [MLX.broadcast(inputs[0], to: shape)]
        case "Tile":
            return [MLX.tiled(inputs[0], repetitions: inputs[1].intVector())]
        case "Split":
            let axis = attrs["axis"]?.intValue ?? 0
            if inputs.count > 1 {
                let indices = Array(inputs[1].intVector().dropLast()).reduce(into: [Int]()) { partial, value in
                    partial.append((partial.last ?? 0) + value)
                }
                return MLX.split(inputs[0], indices: indices, axis: axis)
            }
            let parts = max(1, attrs["num_outputs"]?.intValue ?? outputCount)
            return MLX.split(inputs[0], parts: parts, axis: axis)
        case "ReduceSum":
            let keepDims = (attrs["keepdims"]?.intValue ?? 1) != 0
            if inputs.count > 1 {
                return [MLX.sum(inputs[0], axes: inputs[1].intVector(), keepDims: keepDims)]
            }
            return [MLX.sum(inputs[0], keepDims: keepDims)]
        case "Reciprocal":
            return [MLXArray(1, dtype: inputs[0].dtype) / inputs[0]]
        default:
            throw AudioGenerationError.modelNotInitialized("Unsupported Supertonic ONNX op: \(op)")
        }
    }

    private func slice(_ inputs: [MLXArray]) throws -> MLXArray {
        let data = inputs[0]
        let starts = inputs[1].intVector()
        let ends = inputs[2].intVector()
        let axes = inputs.count > 3 ? inputs[3].intVector() : Array(0 ..< starts.count)
        let steps = inputs.count > 4 ? inputs[4].intVector() : Array(repeating: 1, count: starts.count)
        var slices: [any MLXArrayIndex] = Array(repeating: MLXSlice(), count: data.ndim)
        for index in 0 ..< starts.count {
            let startValue = starts[index]
            let endValue = ends[index]
            let axisValue = axes[index]
            let stepValue = steps[index]
            guard stepValue != 0 else {
                throw AudioGenerationError.modelNotInitialized("Invalid Supertonic Slice step")
            }
            let axis = axisValue < 0 ? axisValue + data.ndim : axisValue
            let dim = data.shape[axis]
            let start = onnxSliceIndex(
                startValue,
                dimension: dim,
                step: stepValue
            )
            let end = onnxSliceIndex(
                endValue,
                dimension: dim,
                step: stepValue
            )
            let mlxEnd: Int32? = stepValue < 0 && end == -1 ? nil : Int32(end)
            slices[axis] = MLXSlice(start: Int32(start), end: mlxEnd, stride: Int32(stepValue))
        }
        return data[slices]
    }

    private func onnxSliceIndex(_ value: Int, dimension: Int, step: Int) -> Int {
        let adjusted = value < 0 ? value + dimension : value
        if step < 0 {
            return max(-1, min(adjusted, dimension - 1))
        }
        return max(0, min(adjusted, dimension))
    }
}

private struct SupertonicGraphDefinition: Decodable {
    let inputs: [String]
    let outputs: [String]
    let nodes: [SupertonicGraphNode]
    let weightMap: [String: String]

    enum CodingKeys: String, CodingKey {
        case inputs
        case outputs
        case nodes
        case weightMap = "weight_map"
    }
}

private struct SupertonicGraphNode: Decodable {
    let opType: String
    let inputs: [String]
    let outputs: [String]
    let attrs: [String: SupertonicJSONValue]

    enum CodingKeys: String, CodingKey {
        case opType = "op_type"
        case inputs
        case outputs
        case attrs
    }
}

private enum SupertonicJSONValue: Decodable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([SupertonicJSONValue])
    case object([String: SupertonicJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([SupertonicJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: SupertonicJSONValue].self))
        }
    }

    var intValue: Int? {
        switch self {
        case .int(let value):
            return value
        case .double(let value):
            return Int(value)
        case .bool(let value):
            return value ? 1 : 0
        case .string(let value):
            return Int(value)
        default:
            return nil
        }
    }

    var floatValue: Float? {
        switch self {
        case .int(let value):
            return Float(value)
        case .double(let value):
            return Float(value)
        case .string(let value):
            return Float(value)
        default:
            return nil
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intArray: [Int] {
        if case .array(let values) = self {
            return values.compactMap(\.intValue)
        }
        return intValue.map { [$0] } ?? []
    }

    var floatArray: [Float] {
        if case .array(let values) = self {
            return values.compactMap(\.floatValue)
        }
        return floatValue.map { [$0] } ?? []
    }

    var flattenedFloats: [Float] {
        switch self {
        case .array(let values):
            return values.flatMap(\.flattenedFloats)
        default:
            return floatValue.map { [$0] } ?? []
        }
    }

    var objectValue: [String: SupertonicJSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

private enum SupertonicNPZ {
    static func load(url: URL) throws -> [String: MLXArray] {
        let data = try Data(contentsOf: url)
        var offset = 0
        var arrays: [String: MLXArray] = [:]
        while offset + 30 <= data.count {
            let signature = try data.uint32LE(at: offset)
            if signature != 0x0403_4B50 { break }
            let flags = try data.uint16LE(at: offset + 6)
            let method = try data.uint16LE(at: offset + 8)
            var compressedSize = UInt64(try data.uint32LE(at: offset + 18))
            var uncompressedSize = UInt64(try data.uint32LE(at: offset + 22))
            let fileNameLength = Int(try data.uint16LE(at: offset + 26))
            let extraLength = Int(try data.uint16LE(at: offset + 28))
            let nameStart = offset + 30
            let nameEnd = nameStart + fileNameLength
            guard nameEnd + extraLength <= data.count else {
                throw AudioGenerationError.modelNotInitialized("Invalid Supertonic NPZ header")
            }
            let name = String(data: data.subdata(in: nameStart ..< nameEnd), encoding: .utf8) ?? ""
            let extraStart = nameEnd
            if compressedSize == UInt64(UInt32.max) || uncompressedSize == UInt64(UInt32.max) {
                let zip64 = try zip64Sizes(in: data, range: extraStart ..< (extraStart + extraLength))
                uncompressedSize = zip64.uncompressed ?? uncompressedSize
                compressedSize = zip64.compressed ?? compressedSize
            }
            let dataStart = extraStart + extraLength
            let dataEnd = dataStart + Int(compressedSize)
            guard dataEnd <= data.count else {
                throw AudioGenerationError.modelNotInitialized("Truncated Supertonic NPZ entry \(name)")
            }
            guard method == 0 else {
                throw AudioGenerationError.modelNotInitialized("Compressed Supertonic NPZ entries are not supported: \(name)")
            }
            guard flags & 0x0008 == 0 else {
                throw AudioGenerationError.modelNotInitialized("Supertonic NPZ data descriptors are not supported: \(name)")
            }
            if name.hasSuffix(".npy"), uncompressedSize > 0 {
                let key = String(name.dropLast(4))
                arrays[key] = try loadNPY(data.subdata(in: dataStart ..< dataEnd))
            }
            offset = dataEnd
        }
        return arrays
    }

    static func dtypeFromONNX(_ code: Int) -> DType? {
        switch code {
        case 1:
            return .float32
        case 6:
            return .int32
        case 7:
            return .int64
        case 9:
            return .bool
        case 10:
            return .float16
        default:
            return nil
        }
    }

    static func dtypeFromName(_ name: String) -> DType {
        switch name.lowercased() {
        case "int64":
            return .int64
        case "int32":
            return .int32
        case "bool":
            return .bool
        case "float16":
            return .float16
        default:
            return .float32
        }
    }

    private static func zip64Sizes(in data: Data, range: Range<Int>) throws -> (uncompressed: UInt64?, compressed: UInt64?) {
        var offset = range.lowerBound
        var uncompressed: UInt64?
        var compressed: UInt64?
        while offset + 4 <= range.upperBound {
            let headerID = try data.uint16LE(at: offset)
            let size = Int(try data.uint16LE(at: offset + 2))
            let payload = offset + 4
            guard payload + size <= range.upperBound else { break }
            if headerID == 0x0001 {
                if size >= 8 { uncompressed = try data.uint64LE(at: payload) }
                if size >= 16 { compressed = try data.uint64LE(at: payload + 8) }
                break
            }
            offset = payload + size
        }
        return (uncompressed, compressed)
    }

    private static func loadNPY(_ data: Data) throws -> MLXArray {
        guard data.count >= 10,
              data[0] == 0x93,
                  String(data: data.subdata(in: 1 ..< 6), encoding: .ascii) == "NUMPY"
        else {
            throw AudioGenerationError.modelNotInitialized("Invalid Supertonic NPY entry")
        }
        let major = data[6]
        let headerLength: Int
        let headerStart: Int
        if major == 1 {
            headerLength = Int(try data.uint16LE(at: 8))
            headerStart = 10
        } else {
            headerLength = Int(try data.uint32LE(at: 8))
            headerStart = 12
        }
        let headerEnd = headerStart + headerLength
        guard headerEnd <= data.count,
              let header = String(data: data.subdata(in: headerStart ..< headerEnd), encoding: .ascii)
        else {
            throw AudioGenerationError.modelNotInitialized("Invalid Supertonic NPY header")
        }
        let descr = try capture(header, pattern: "'descr'\\s*:\\s*'([^']+)'")
        let fortran = try capture(header, pattern: "'fortran_order'\\s*:\\s*(True|False)")
        guard fortran == "False" else {
            throw AudioGenerationError.modelNotInitialized("Fortran-order Supertonic NPY arrays are not supported")
        }
        let shapeText = try capture(header, pattern: "'shape'\\s*:\\s*\\(([^\\)]*)\\)")
        let shape = shapeText
            .split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let payload = data.subdata(in: headerEnd ..< data.count)
        let byteOrder = descr.first ?? "<"
        guard byteOrder == "<" || byteOrder == "|" else {
            throw AudioGenerationError.modelNotInitialized("Big-endian Supertonic NPY arrays are not supported")
        }
        switch descr.dropFirst() {
        case "f4":
            return MLXArray(payload, shape, type: Float.self)
        case "f8":
            return MLXArray(payload, shape, type: Double.self)
        case "i8":
            return MLXArray(payload, shape, type: Int64.self)
        case "i4":
            return MLXArray(payload, shape, type: Int32.self)
        case "i2":
            return MLXArray(payload, shape, type: Int16.self)
        case "i1":
            return MLXArray(payload, shape, type: Int8.self)
        case "u1":
            return MLXArray(payload, shape, type: UInt8.self)
        case "b1", "?":
            let bools = payload.map { $0 != 0 }
            return MLXArray(bools, shape)
        default:
            throw AudioGenerationError.modelNotInitialized("Unsupported Supertonic NPY dtype: \(descr)")
        }
    }

    private static func capture(_ text: String, pattern: String) throws -> String {
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captureRange = Range(match.range(at: 1), in: text)
        else {
            throw AudioGenerationError.modelNotInitialized("Invalid Supertonic NPY header field")
        }
        return String(text[captureRange])
    }
}

private extension MLXArray {
    func intVector() -> [Int] {
        if dtype == .int64 {
            return asArray(Int64.self).map(Int.init)
        }
        return asArray(Int32.self).map(Int.init)
    }
}

private extension Array where Element == Int {
    func zipPairs(_ high: [Int]) -> [IntOrPair] {
        zip(self, high).map { IntOrPair(($0.0, $0.1)) }
    }
}

private extension Data {
    func uint16LE(at offset: Int) throws -> UInt16 {
        guard offset + 2 <= count else { throw AudioGenerationError.modelNotInitialized("Unexpected EOF") }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func uint32LE(at offset: Int) throws -> UInt32 {
        guard offset + 4 <= count else { throw AudioGenerationError.modelNotInitialized("Unexpected EOF") }
        return UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }

    func uint64LE(at offset: Int) throws -> UInt64 {
        guard offset + 8 <= count else { throw AudioGenerationError.modelNotInitialized("Unexpected EOF") }
        var value: UInt64 = 0
        for index in 0 ..< 8 {
            value |= UInt64(self[offset + index]) << UInt64(index * 8)
        }
        return value
    }
}
