import Foundation
@testable import MLXLLM
import MLXLMCommon
import Testing

@Suite struct HunyuanV1DenseTests {
    @Test func decodesHyMT2Configuration() throws {
        let data = Data(
            """
            {
              "model_type": "hunyuan_v1_dense",
              "vocab_size": 32,
              "hidden_size": 16,
              "num_hidden_layers": 1,
              "intermediate_size": 32,
              "num_attention_heads": 2,
              "num_key_value_heads": 1,
              "rms_norm_eps": 0.00001,
              "rope_theta": 10000.0,
              "rope_scaling": {
                "alpha": 1000,
                "factor": 1.0,
                "type": "dynamic"
              },
              "tie_word_embeddings": true,
              "use_qk_norm": true,
              "head_dim": 8
            }
            """.utf8
        )

        let configuration = try JSONDecoder().decode(HunyuanV1DenseConfiguration.self, from: data)

        #expect(configuration.modelType == "hunyuan_v1_dense")
        #expect(configuration.headDim == 8)
        #expect(configuration.useQKNorm)
        #expect(configuration.ropeScaling?["type"] == .string("dynamic"))
    }
}
