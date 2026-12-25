import Foundation
import HuggingFace
import MLX
import MLXAudioCore
import MLXFast
import MLXLMCommon
import MLXNN
import Tokenizers

private let funASRLanguagePromptNames: [String: String] = [
    "zh": "中文",
    "en": "英语",
    "ja": "日语",
    "ko": "韩语",
    "es": "西班牙语",
    "fr": "法语",
    "de": "德语",
    "it": "意大利语",
    "pt": "葡萄牙语",
    "ru": "俄语",
    "ar": "阿拉伯语",
    "th": "泰语",
    "vi": "越南语",
    "yue": "粤语",
]

private let funASRLanguageAliases: [String: String] = [
    "zh": "zh", "zh-cn": "zh", "chinese": "zh", "mandarin": "zh", "中文": "zh",
    "en": "en", "en-us": "en", "english": "en", "英语": "en",
    "ja": "ja", "japanese": "ja", "日语": "ja",
    "ko": "ko", "korean": "ko", "韩语": "ko",
    "es": "es", "spanish": "es", "西班牙语": "es",
    "fr": "fr", "french": "fr", "法语": "fr",
    "de": "de", "german": "de", "德语": "de",
    "it": "it", "italian": "it", "意大利语": "it",
    "pt": "pt", "portuguese": "pt", "葡萄牙语": "pt",
    "ru": "ru", "russian": "ru", "俄语": "ru",
    "ar": "ar", "arabic": "ar", "阿拉伯语": "ar",
    "th": "th", "thai": "th", "泰语": "th",
    "vi": "vi", "vi-vn": "vi", "vietnamese": "vi", "越南语": "vi",
    "yue": "yue", "cantonese": "yue", "粤语": "yue",
    "auto": "auto",
]

final class FunASRAdaptorAttention: Module {
    let heads: Int
    let headDim: Int
    let featureDim: Int
    let scale: Float

    @ModuleInfo(key: "linear_q") var linearQ: Linear
    @ModuleInfo(key: "linear_k") var linearK: Linear
    @ModuleInfo(key: "linear_v") var linearV: Linear
    @ModuleInfo(key: "linear_out") var linearOut: Linear

    init(heads: Int, featureDim: Int) {
        self.heads = heads
        self.featureDim = featureDim
        self.headDim = featureDim / heads
        self.scale = pow(Float(headDim), -0.5)
        self._linearQ.wrappedValue = Linear(featureDim, featureDim)
        self._linearK.wrappedValue = Linear(featureDim, featureDim)
        self._linearV.wrappedValue = Linear(featureDim, featureDim)
        self._linearOut.wrappedValue = Linear(featureDim, featureDim)
    }

    func callAsFunction(_ query: MLXArray, _ key: MLXArray, _ value: MLXArray) -> MLXArray {
        let batch = query.shape[0]

        let q = linearQ(query)
            .reshaped([batch, -1, heads, headDim])
            .transposed(0, 2, 1, 3)
        let k = linearK(key)
            .reshaped([batch, -1, heads, headDim])
            .transposed(0, 2, 1, 3)
        let v = linearV(value)
            .reshaped([batch, -1, heads, headDim])
            .transposed(0, 2, 1, 3)

        let attended = MLXFast.scaledDotProductAttention(
            queries: q,
            keys: k,
            values: v,
            scale: scale,
            mask: nil
        )
        let merged = attended
            .transposed(0, 2, 1, 3)
            .reshaped([batch, -1, featureDim])
        return linearOut(merged)
    }
}

final class FunASRAdaptorLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttn: FunASRAdaptorAttention
    @ModuleInfo(key: "feed_forward") var feedForward: SenseVoicePositionwiseFeedForward
    @ModuleInfo(key: "norm1") var norm1: LayerNorm
    @ModuleInfo(key: "norm2") var norm2: LayerNorm

    init(size: Int, heads: Int, ffnDim: Int) {
        self._selfAttn.wrappedValue = FunASRAdaptorAttention(heads: heads, featureDim: size)
        self._feedForward.wrappedValue = SenseVoicePositionwiseFeedForward(idim: size, hiddenUnits: ffnDim)
        self._norm1.wrappedValue = LayerNorm(dimensions: size)
        self._norm2.wrappedValue = LayerNorm(dimensions: size)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var hidden = x
        var residual = hidden
        hidden = norm1(hidden)
        hidden = residual + selfAttn(hidden, hidden, hidden)

        residual = hidden
        hidden = norm2(hidden)
        hidden = residual + feedForward(hidden)
        return hidden
    }
}

final class FunASRAudioAdaptor: Module {
    let config: FunASRAdaptorConfig
    let downsampleRate: Int

    @ModuleInfo(key: "linear1") var linear1: Linear
    @ModuleInfo(key: "linear2") var linear2: Linear
    @ModuleInfo(key: "blocks") var blocks: [FunASRAdaptorLayer]

    init(config: FunASRAdaptorConfig) {
        self.config = config
        self.downsampleRate = max(1, config.downsampleRate)
        self._linear1.wrappedValue = Linear(config.encoderDim * max(1, config.downsampleRate), config.ffnDim)
        self._linear2.wrappedValue = Linear(config.ffnDim, config.llmDim)
        self._blocks.wrappedValue = (0..<config.nLayer).map { _ in
            FunASRAdaptorLayer(
                size: config.llmDim,
                heads: config.attentionHeads,
                ffnDim: config.llmDim / 4
            )
        }
    }

    func callAsFunction(_ x: MLXArray, lengths: MLXArray? = nil) -> (MLXArray, MLXArray) {
        let batch = x.shape[0]
        let seqLen = x.shape[1]
        let dim = x.shape[2]
        let chunkCount = (seqLen - 1) / downsampleRate + 1
        let padCount = chunkCount * downsampleRate - seqLen

        var hidden = x
        if padCount > 0 {
            hidden = MLX.padded(hidden, widths: [.init(0), .init((0, padCount)), .init(0)])
        }

        hidden = hidden.reshaped([batch, chunkCount, dim * downsampleRate])
        hidden = relu(linear1(hidden))
        hidden = linear2(hidden)

        let outputLengths: MLXArray
        if let lengths {
            outputLengths = ((lengths - 1) / downsampleRate + 1).asType(.int32)
        } else {
            outputLengths = MLX.full([batch], values: chunkCount, type: Int32.self)
        }

        for block in blocks {
            hidden = block(hidden)
        }

        return (hidden, outputLengths)
    }
}

public final class FunASRQwen3ForCausalLM: Module {
    public let config: Qwen3TextConfig

    @ModuleInfo(key: "model") var model: Qwen3ASRTextModel
    @ModuleInfo(key: "lm_head") var lmHead: Linear?

    public init(_ config: Qwen3TextConfig) {
        self.config = config
        self._model.wrappedValue = Qwen3ASRTextModel(config)
        if config.tieWordEmbeddings {
            self._lmHead.wrappedValue = nil
        } else {
            self._lmHead.wrappedValue = Linear(config.hiddenSize, config.vocabSize, bias: false)
        }
    }

    public func callAsFunction(
        inputIds: MLXArray? = nil,
        inputEmbeddings: MLXArray? = nil,
        cache: [KVCache]? = nil
    ) -> MLXArray {
        let hidden = model(inputIds: inputIds, inputsEmbeds: inputEmbeddings, cache: cache)
        if let lmHead {
            return lmHead(hidden)
        }
        return model.embedTokens.asLinear(hidden)
    }

    public func makeCache() -> [KVCache] {
        (0..<config.numHiddenLayers).map { _ in KVCacheSimple() }
    }
}

public final class FunASRModel: Module, STTGenerationModel {
    public let config: FunASRConfig

    @ModuleInfo(key: "audio_encoder") var audioEncoder: SenseVoiceEncoder
    @ModuleInfo(key: "audio_adaptor") var audioAdaptor: FunASRAudioAdaptor
    @ModuleInfo(key: "llm") var llm: FunASRQwen3ForCausalLM

    public var tokenizer: Tokenizers.Tokenizer?
    private var eosTokenIDs: Set<Int> = [151645]

    public var defaultGenerationParameters: STTGenerateParameters {
        STTGenerateParameters(
            maxTokens: config.maxTokens,
            temperature: config.temperature,
            topP: 0.95,
            topK: 0,
            verbose: false,
            language: "auto",
            chunkDuration: 30.0,
            minChunkDuration: 0.6,
            repetitionPenalty: 1.05,
            repetitionContextSize: 32
        )
    }

    public init(_ config: FunASRConfig) {
        self.config = config
        self._audioEncoder.wrappedValue = SenseVoiceEncoder(config: config.senseVoiceConfig)
        self._audioAdaptor.wrappedValue = FunASRAudioAdaptor(config: config.adaptor)
        self._llm.wrappedValue = FunASRQwen3ForCausalLM(config.llm)
    }

    public func generate(audio: MLXArray, generationParameters: STTGenerateParameters) -> STTOutput {
        generate(
            audio: audio,
            maxTokens: generationParameters.maxTokens,
            temperature: generationParameters.temperature,
            topP: generationParameters.topP,
            topK: generationParameters.topK,
            language: generationParameters.language,
            repetitionPenalty: generationParameters.repetitionPenalty,
            repetitionContextSize: generationParameters.repetitionContextSize
        )
    }

    public func generateStream(
        audio: MLXArray,
        generationParameters: STTGenerateParameters
    ) -> AsyncThrowingStream<STTGeneration, Error> {
        let sendableModel = UncheckedSendableBox(self)
        let sendableAudio = UncheckedSendableBox(audio)
        return AsyncThrowingStream { continuation in
            let task = Task.detached {
                let model = sendableModel.value
                do {
                    let output = model.generate(audio: sendableAudio.value, generationParameters: generationParameters)
                    continuation.yield(.result(output))
                    continuation.finish()
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    public func generate(
        audio: MLXArray,
        maxTokens: Int = 512,
        temperature: Float = 0.0,
        topP: Float = 0.95,
        topK: Int = 0,
        language: String? = "auto",
        repetitionPenalty: Float = 1.05,
        repetitionContextSize: Int = 32
    ) -> STTOutput {
        let start = Date()
        let normalizedLanguage = normalizeLanguage(language)
        let audioEmbeddings = encodeAudio(audio)
        let (preIDs, postIDs) = buildPromptTokenIDs(language: normalizedLanguage)
        let inputEmbeddings = spliceEmbeddings(preIDs: preIDs, audioEmbeddings: audioEmbeddings, postIDs: postIDs)
        let promptTokenCount = inputEmbeddings.shape[1]
        let cache = llm.makeCache()

        var logits = prefill(inputEmbeddings: inputEmbeddings, cache: cache)
        var generatedTokens: [Int] = []
        generatedTokens.reserveCapacity(maxTokens)

        for index in 0..<maxTokens {
            var lastLogits = logits[0..., -1, 0...]
            if temperature > 0 {
                lastLogits = lastLogits / MLXArray(temperature)
            }
            if repetitionPenalty != 1.0 && !generatedTokens.isEmpty {
                let recent = Array(generatedTokens.suffix(max(1, repetitionContextSize))).map(Int32.init)
                let recentArray = MLXArray(recent)
                let logitsForRecent = lastLogits[0..., recentArray]
                let penalty = MLXArray(repetitionPenalty)
                let penalized = MLX.where(
                    logitsForRecent .> 0,
                    logitsForRecent / penalty,
                    logitsForRecent * penalty
                )
                lastLogits[0..., recentArray] = penalized
            }

            let nextToken = sampleNextToken(lastLogits, temperature: temperature, topP: topP, topK: topK)
            let tokenID = nextToken.item(Int.self)
            if eosTokenIDs.contains(tokenID) {
                break
            }
            generatedTokens.append(tokenID)

            if generatedTokens.count >= 24, Set(generatedTokens.suffix(24)).count <= 3 {
                break
            }
            if index == maxTokens - 1 {
                break
            }

            let nextInput = llm.model.embedTokens(MLXArray([Int32(tokenID)]).reshaped([1, 1]))
            logits = llm(inputEmbeddings: nextInput, cache: cache)
            asyncEval(logits)
        }

        let text = cleanOutput(tokenizer?.decode(tokens: generatedTokens) ?? "")
        let elapsed = Date().timeIntervalSince(start)
        let detectedLanguage = normalizedLanguage == "auto" ? detectLanguage(from: text) : normalizedLanguage

        Memory.clearCache()

        return STTOutput(
            text: text,
            segments: [[
                "text": text,
                "language": detectedLanguage,
            ]],
            language: detectedLanguage,
            promptTokens: promptTokenCount,
            generationTokens: generatedTokens.count,
            totalTokens: promptTokenCount + generatedTokens.count,
            promptTps: elapsed > 0 ? Double(promptTokenCount) / elapsed : 0,
            generationTps: elapsed > 0 ? Double(generatedTokens.count) / elapsed : 0,
            totalTime: elapsed,
            peakMemoryUsage: Double(Memory.peakMemory) / 1e9
        )
    }

    public func encodeAudio(_ audio: MLXArray) -> MLXArray {
        var waveform = audio
        if waveform.ndim > 1 {
            waveform = waveform.mean(axis: -1)
        }
        waveform = waveform.reshaped([-1]).asType(.float32)

        let frontend = config.senseVoiceConfig.frontendConf
        var features = SenseVoiceAudio.computeFbank(
            waveform,
            sampleRate: frontend.fs,
            nMels: frontend.nMels,
            frameLengthMS: frontend.frameLength,
            frameShiftMS: frontend.frameShift,
            window: frontend.window
        )
        features = SenseVoiceAudio.applyLFR(features, lfrM: frontend.lfrM, lfrN: frontend.lfrN)

        let batchedFeatures = features.expandedDimensions(axis: 0)
        let lengths = MLXArray([Int32(features.shape[0])])
        let encoded = audioEncoder(batchedFeatures)
        let (adapted, _) = audioAdaptor(encoded, lengths: lengths)

        let audioTokenLength: Int
        if config.adaptor.useLowFrameRate {
            audioTokenLength = Self.fakeTokenLength(lfrFrameCount: features.shape[0])
        } else {
            audioTokenLength = adapted.shape[1]
        }
        let truncated = min(audioTokenLength, adapted.shape[1])
        return adapted[0..., 0..<truncated, 0...]
    }

    private static func fakeTokenLength(lfrFrameCount: Int) -> Int {
        let first = 1 + (lfrFrameCount - 1) / 2
        let second = 1 + (first - 1) / 2
        return (second - 1) / 2 + 1
    }

    private func buildPromptTokenIDs(language: String) -> ([Int], [Int]) {
        guard let tokenizer else {
            fatalError("Tokenizer not loaded")
        }

        let instruction: String
        if language == "auto" {
            instruction = "语音转写："
        } else if let languageName = funASRLanguagePromptNames[language] {
            instruction = "语音转写成\(languageName)："
        } else {
            instruction = "语音转写："
        }

        let preText = "\(config.imStartToken)system\n"
            + "You are a helpful assistant."
            + "\(config.imEndToken)\n"
            + "\(config.imStartToken)user\n"
            + instruction
        let postText = "\(config.imEndToken)\n\(config.imStartToken)assistant\n"

        return (
            tokenizer.encode(text: preText, addSpecialTokens: false),
            tokenizer.encode(text: postText, addSpecialTokens: false)
        )
    }

    private func spliceEmbeddings(preIDs: [Int], audioEmbeddings: MLXArray, postIDs: [Int]) -> MLXArray {
        let pre = llm.model.embedTokens(MLXArray(preIDs.map(Int32.init)))
        let post = llm.model.embedTokens(MLXArray(postIDs.map(Int32.init)))
        let audio = audioEmbeddings.ndim == 3 ? audioEmbeddings.squeezed(axis: 0) : audioEmbeddings
        return MLX.concatenated([pre, audio, post], axis: 0).expandedDimensions(axis: 0)
    }

    private func prefill(inputEmbeddings: MLXArray, cache: [KVCache]) -> MLXArray {
        let prefillStepSize = 2048
        let totalTokens = inputEmbeddings.shape[1]
        var processed = 0
        var logits: MLXArray = MLXArray.zeros([1, 1, config.llm.vocabSize], type: Float.self)

        while totalTokens - processed > 0 {
            let take = min(prefillStepSize, totalTokens - processed)
            let chunk = inputEmbeddings[0..., processed..<(processed + take), 0...]
            logits = llm(inputEmbeddings: chunk, cache: cache)
            eval(logits)
            processed += take
            if processed < totalTokens {
                Memory.clearCache()
            }
        }

        return logits
    }

    private func sampleNextToken(
        _ logits: MLXArray,
        temperature: Float,
        topP: Float,
        topK: Int
    ) -> MLXArray {
        if temperature <= 0 {
            return logits.argMax(axis: -1)
        }

        return TopPSampler(temperature: temperature, topP: topP, topK: topK).sample(logits: logits)
    }

    private func normalizeLanguage(_ language: String?) -> String {
        guard let language else { return "auto" }
        let lower = language.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        if let alias = funASRLanguageAliases[lower] {
            return alias
        }
        if let prefix = lower.split(separator: "-").first,
           let alias = funASRLanguageAliases[String(prefix)] {
            return alias
        }
        return "auto"
    }

    private func detectLanguage(from text: String) -> String {
        guard !text.isEmpty else { return "unknown" }
        let scalars = text.unicodeScalars
        let total = max(scalars.count, 1)
        let cjk = scalars.filter { (0x4E00...0x9FFF).contains(Int($0.value)) }.count
        let japanese = scalars.filter { (0x3040...0x30FF).contains(Int($0.value)) }.count
        let korean = scalars.filter { (0xAC00...0xD7AF).contains(Int($0.value)) }.count
        let arabic = scalars.filter { (0x0600...0x06FF).contains(Int($0.value)) }.count
        let thai = scalars.filter { (0x0E00...0x0E7F).contains(Int($0.value)) }.count
        let cyrillic = scalars.filter { (0x0400...0x04FF).contains(Int($0.value)) }.count

        if Float(japanese) / Float(total) > 0.1 { return "ja" }
        if Float(korean) / Float(total) > 0.1 { return "ko" }
        if Float(cjk) / Float(total) > 0.2 { return "zh" }
        if Float(arabic) / Float(total) > 0.2 { return "ar" }
        if Float(thai) / Float(total) > 0.2 { return "th" }
        if Float(cyrillic) / Float(total) > 0.2 { return "ru" }
        return "en"
    }

    private func cleanOutput(_ text: String) -> String {
        var cleaned = text
        if let regex = try? NSRegularExpression(pattern: "<think>.*?</think>", options: [.dotMatchesLineSeparators]) {
            let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
            cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: "")
        }
        for token in [config.imStartToken, config.imEndToken, config.sosToken, config.eosToken, "<|endoftext|>"] {
            cleaned = cleaned.replacingOccurrences(of: token, with: "")
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sanitize(weights: [String: MLXArray]) -> [String: MLXArray] {
        var sanitized: [String: MLXArray] = [:]
        sanitized.reserveCapacity(weights.count)

        for (key, var value) in weights {
            if key.contains("fsmn_block"), key.contains("weight"), value.ndim == 3, value.shape[1] == 1 {
                value = value.squeezed(axis: 1).expandedDimensions(axis: -1)
            } else if key.lowercased().contains("conv"), key.contains("weight"), value.ndim == 3, value.shape[2] < value.shape[1] {
                value = value.transposed(0, 2, 1)
            }
            sanitized[key] = value
        }

        return sanitized
    }

    private func setupEOSTokens() {
        guard let tokenizer else { return }
        var ids: Set<Int> = [151645]
        for token in ["<|endoftext|>", "<|im_end|>", "</s>"] {
            let encoded = tokenizer.encode(text: token, addSpecialTokens: false)
            if encoded.count == 1 {
                ids.insert(encoded[0])
            }
        }
        eosTokenIDs = ids
    }

    public static func fromPretrained(
        _ modelPath: String,
        cache: HubCache = .default
    ) async throws -> FunASRModel {
        let hfToken: String? = ProcessInfo.processInfo.environment["HF_TOKEN"]
            ?? Bundle.main.object(forInfoDictionaryKey: "HF_TOKEN") as? String

        guard let repoID = Repo.ID(rawValue: modelPath) else {
            throw NSError(
                domain: "FunASRModel",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid repository ID: \(modelPath)"]
            )
        }

        let modelDir = try await ModelUtils.resolveOrDownloadModel(
            repoID: repoID,
            requiredExtension: "safetensors",
            additionalMatchingPatterns: ["tokenizer*", "vocab.json", "merges.txt"],
            hfToken: hfToken,
            cache: cache
        )
        return try await fromModelDirectory(modelDir)
    }

    public static func fromModelDirectory(_ modelDir: URL) async throws -> FunASRModel {
        let configData = try Data(contentsOf: modelDir.appendingPathComponent("config.json"))
        let config = try JSONDecoder().decode(FunASRConfig.self, from: configData)
        let model = FunASRModel(config)

        try Qwen3ASRModel.generateTokenizerJSONIfMissing(in: modelDir)
        model.tokenizer = try await AutoTokenizer.from(modelFolder: modelDir)
        model.setupEOSTokens()

        let files = try FileManager.default.contentsOfDirectory(
            at: modelDir,
            includingPropertiesForKeys: nil
        )
        let safetensors = files
            .filter { $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var weights: [String: MLXArray] = [:]
        for file in safetensors {
            let shard = try MLX.loadArrays(url: file)
            weights.merge(shard) { _, new in new }
        }
        let sanitizedWeights = sanitize(weights: weights)

        if let quantization = config.quantization {
            let components = Set(quantization.quantizedComponents)
            quantize(model: model) { path, module in
                guard sanitizedWeights["\(path).scales"] != nil else { return nil }
                if components.isEmpty {
                    return quantization.asTuple
                }
                return components.contains { path.hasPrefix($0) } ? quantization.asTuple : nil
            }
        }

        try model.update(parameters: ModuleParameters.unflattened(sanitizedWeights), verify: .all)
        eval(model)
        return model
    }
}
