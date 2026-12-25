import Foundation
import MLX
import MLXLMCommon

public struct FunASREncoderConfig: Codable, Sendable {
    public let inputDim: Int
    public let encoderDim: Int
    public let numHeads: Int
    public let ffnDim: Int
    public let kernelSize: Int
    public let sanmShift: Int
    public let numEncoders0: Int
    public let numEncoders: Int
    public let numTPEncoders: Int
    public let dropout: Float

    public init(
        inputDim: Int = 560,
        encoderDim: Int = 512,
        numHeads: Int = 4,
        ffnDim: Int = 2048,
        kernelSize: Int = 11,
        sanmShift: Int = 0,
        numEncoders0: Int = 1,
        numEncoders: Int = 49,
        numTPEncoders: Int = 20,
        dropout: Float = 0.0
    ) {
        self.inputDim = inputDim
        self.encoderDim = encoderDim
        self.numHeads = numHeads
        self.ffnDim = ffnDim
        self.kernelSize = kernelSize
        self.sanmShift = sanmShift
        self.numEncoders0 = numEncoders0
        self.numEncoders = numEncoders
        self.numTPEncoders = numTPEncoders
        self.dropout = dropout
    }

    enum CodingKeys: String, CodingKey {
        case inputDim = "input_dim"
        case encoderDim = "encoder_dim"
        case numHeads = "num_heads"
        case ffnDim = "ffn_dim"
        case kernelSize = "kernel_size"
        case sanmShift = "sanm_shift"
        case numEncoders0 = "num_encoders0"
        case numEncoders = "num_encoders"
        case numTPEncoders = "num_tp_encoders"
        case dropout
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        inputDim = try container.decodeIfPresent(Int.self, forKey: .inputDim) ?? 560
        encoderDim = try container.decodeIfPresent(Int.self, forKey: .encoderDim) ?? 512
        numHeads = try container.decodeIfPresent(Int.self, forKey: .numHeads) ?? 4
        ffnDim = try container.decodeIfPresent(Int.self, forKey: .ffnDim) ?? 2048
        kernelSize = try container.decodeIfPresent(Int.self, forKey: .kernelSize) ?? 11
        sanmShift = try container.decodeIfPresent(Int.self, forKey: .sanmShift) ?? 0
        numEncoders0 = try container.decodeIfPresent(Int.self, forKey: .numEncoders0) ?? 1
        numEncoders = try container.decodeIfPresent(Int.self, forKey: .numEncoders) ?? 49
        numTPEncoders = try container.decodeIfPresent(Int.self, forKey: .numTPEncoders) ?? 20
        dropout = try container.decodeIfPresent(Float.self, forKey: .dropout) ?? 0.0
    }
}

public struct FunASRAdaptorConfig: Codable, Sendable {
    public let downsampleRate: Int
    public let encoderDim: Int
    public let llmDim: Int
    public let ffnDim: Int
    public let nLayer: Int
    public let attentionHeads: Int
    public let dropout: Float
    public let useLowFrameRate: Bool

    public init(
        downsampleRate: Int = 1,
        encoderDim: Int = 512,
        llmDim: Int = 1024,
        ffnDim: Int = 2048,
        nLayer: Int = 2,
        attentionHeads: Int = 8,
        dropout: Float = 0.0,
        useLowFrameRate: Bool = true
    ) {
        self.downsampleRate = downsampleRate
        self.encoderDim = encoderDim
        self.llmDim = llmDim
        self.ffnDim = ffnDim
        self.nLayer = nLayer
        self.attentionHeads = attentionHeads
        self.dropout = dropout
        self.useLowFrameRate = useLowFrameRate
    }

    enum CodingKeys: String, CodingKey {
        case downsampleRate = "downsample_rate"
        case encoderDim = "encoder_dim"
        case llmDim = "llm_dim"
        case ffnDim = "ffn_dim"
        case nLayer = "n_layer"
        case attentionHeads = "attention_heads"
        case dropout
        case useLowFrameRate = "use_low_frame_rate"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        downsampleRate = try container.decodeIfPresent(Int.self, forKey: .downsampleRate) ?? 1
        encoderDim = try container.decodeIfPresent(Int.self, forKey: .encoderDim) ?? 512
        llmDim = try container.decodeIfPresent(Int.self, forKey: .llmDim) ?? 1024
        ffnDim = try container.decodeIfPresent(Int.self, forKey: .ffnDim) ?? 2048
        nLayer = try container.decodeIfPresent(Int.self, forKey: .nLayer) ?? 2
        attentionHeads = try container.decodeIfPresent(Int.self, forKey: .attentionHeads) ?? 8
        dropout = try container.decodeIfPresent(Float.self, forKey: .dropout) ?? 0.0
        useLowFrameRate = try container.decodeIfPresent(Bool.self, forKey: .useLowFrameRate) ?? true
    }
}

public struct FunASRQuantizationConfig: Codable, Sendable {
    public let bits: Int
    public let groupSize: Int
    public let quantizedComponents: [String]

    public init(bits: Int = 4, groupSize: Int = 64, quantizedComponents: [String] = []) {
        self.bits = bits
        self.groupSize = groupSize
        self.quantizedComponents = quantizedComponents
    }

    enum CodingKeys: String, CodingKey {
        case bits
        case groupSize = "group_size"
        case quantizedComponents = "quantized_components"
    }

    public var asTuple: (Int, Int, QuantizationMode) {
        (groupSize, bits, .affine)
    }
}

public struct FunASRConfig: Codable {
    public let modelType: String
    public let sampleRate: Int
    public let nMels: Int
    public let lfrM: Int
    public let lfrN: Int
    public let encoder: FunASREncoderConfig
    public let adaptor: FunASRAdaptorConfig
    public let llm: Qwen3TextConfig
    public let sosToken: String
    public let eosToken: String
    public let imStartToken: String
    public let imEndToken: String
    public let maxTokens: Int
    public let temperature: Float
    public let quantization: FunASRQuantizationConfig?

    public init(
        modelType: String = "funasr",
        sampleRate: Int = 16000,
        nMels: Int = 80,
        lfrM: Int = 7,
        lfrN: Int = 6,
        encoder: FunASREncoderConfig = FunASREncoderConfig(),
        adaptor: FunASRAdaptorConfig = FunASRAdaptorConfig(),
        llm: Qwen3TextConfig = Qwen3TextConfig(tieWordEmbeddings: false),
        sosToken: String = "<|startofspeech|>",
        eosToken: String = "<|endofspeech|>",
        imStartToken: String = "<|im_start|>",
        imEndToken: String = "<|im_end|>",
        maxTokens: Int = 512,
        temperature: Float = 0.0,
        quantization: FunASRQuantizationConfig? = nil
    ) {
        self.modelType = modelType
        self.sampleRate = sampleRate
        self.nMels = nMels
        self.lfrM = lfrM
        self.lfrN = lfrN
        self.encoder = encoder
        self.adaptor = adaptor
        self.llm = llm
        self.sosToken = sosToken
        self.eosToken = eosToken
        self.imStartToken = imStartToken
        self.imEndToken = imEndToken
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.quantization = quantization
    }

    enum CodingKeys: String, CodingKey {
        case modelType = "model_type"
        case sampleRate = "sample_rate"
        case nMels = "n_mels"
        case lfrM = "lfr_m"
        case lfrN = "lfr_n"
        case encoder
        case adaptor
        case llm
        case sosToken = "sos_token"
        case eosToken = "eos_token"
        case imStartToken = "im_start_token"
        case imEndToken = "im_end_token"
        case maxTokens = "max_tokens"
        case temperature
        case quantization
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        modelType = try container.decodeIfPresent(String.self, forKey: .modelType) ?? "funasr"
        sampleRate = try container.decodeIfPresent(Int.self, forKey: .sampleRate) ?? 16000
        nMels = try container.decodeIfPresent(Int.self, forKey: .nMels) ?? 80
        lfrM = try container.decodeIfPresent(Int.self, forKey: .lfrM) ?? 7
        lfrN = try container.decodeIfPresent(Int.self, forKey: .lfrN) ?? 6
        encoder = try container.decodeIfPresent(FunASREncoderConfig.self, forKey: .encoder) ?? FunASREncoderConfig()
        adaptor = try container.decodeIfPresent(FunASRAdaptorConfig.self, forKey: .adaptor) ?? FunASRAdaptorConfig()
        llm = try container.decodeIfPresent(Qwen3TextConfig.self, forKey: .llm) ?? Qwen3TextConfig(tieWordEmbeddings: false)
        sosToken = try container.decodeIfPresent(String.self, forKey: .sosToken) ?? "<|startofspeech|>"
        eosToken = try container.decodeIfPresent(String.self, forKey: .eosToken) ?? "<|endofspeech|>"
        imStartToken = try container.decodeIfPresent(String.self, forKey: .imStartToken) ?? "<|im_start|>"
        imEndToken = try container.decodeIfPresent(String.self, forKey: .imEndToken) ?? "<|im_end|>"
        maxTokens = try container.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 512
        temperature = try container.decodeIfPresent(Float.self, forKey: .temperature) ?? 0.0
        quantization = try container.decodeIfPresent(FunASRQuantizationConfig.self, forKey: .quantization)
    }

    public var senseVoiceConfig: SenseVoiceConfig {
        SenseVoiceConfig(
            modelType: "funasr_sensevoice_encoder",
            vocabSize: 0,
            inputSize: encoder.inputDim,
            encoderConf: SenseVoiceEncoderConfig(
                outputSize: encoder.encoderDim,
                attentionHeads: encoder.numHeads,
                linearUnits: encoder.ffnDim,
                numBlocks: encoder.numEncoders0 + encoder.numEncoders,
                tpBlocks: encoder.numTPEncoders,
                dropoutRate: encoder.dropout,
                positionalDropoutRate: encoder.dropout,
                attentionDropoutRate: encoder.dropout,
                kernelSize: encoder.kernelSize,
                sanmShift: encoder.sanmShift,
                normalizeBefore: true
            ),
            frontendConf: SenseVoiceFrontendConfig(
                fs: sampleRate,
                window: "hamming",
                nMels: nMels,
                frameLength: 25,
                frameShift: 10,
                lfrM: lfrM,
                lfrN: lfrN
            )
        )
    }
}
