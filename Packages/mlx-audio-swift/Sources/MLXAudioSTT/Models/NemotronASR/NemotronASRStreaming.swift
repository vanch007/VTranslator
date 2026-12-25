import Foundation
import MLX
import MLXNN

// Cache-aware streaming for Nemotron 3.5 ASR. The stateful encoder loop is shared
// by one-shot `generateStream` and live `NemotronASRStreamSession`.

private let nemoPreEncodeMelCache = 16

final class NemotronASRStreamEncoderState {
    var attnCache: [MLXArray?]
    var convCache: [MLXArray?]
    var melCache: MLXArray?
    var emitted = 0
    var consumed = 0

    init(layers: Int) {
        attnCache = [MLXArray?](repeating: nil, count: layers)
        convCache = [MLXArray?](repeating: nil, count: layers)
    }
}

extension NemotronASRModel {
    private func nemoStreamBlock(
        _ block: NemotronASRConformerBlock,
        _ x: MLXArray,
        attnCache: MLXArray?,
        convCache: MLXArray?,
        leftCache: Int,
        convLeft: Int
    ) -> (MLXArray, MLXArray, MLXArray) {
        var residual = x + MLXArray(Float(0.5)).asType(x.dtype) * block.feedForward1(block.normFeedForward1(x))

        let xn = block.normSelfAtt(residual)
        let cacheLen = attnCache?.shape[1] ?? 0
        let kv = attnCache == nil ? xn : MLX.concatenated([attnCache!, xn], axis: 1)
        let posEmb = encoder.posEnc(xn, offset: cacheLen).1
        residual = residual + block.selfAttn(xn, kv, kv, posEmb: posEmb, mask: nil)
        let kvLen = kv.shape[1]
        let attnNext = kv[0..., max(0, kvLen - leftCache)..<kvLen, 0...]

        let xc = block.normConv(residual)
        let pw = block.conv.pointwiseConv1(xc)
        let sp = pw.split(parts: 2, axis: 2)
        let g = sp[0] * sigmoid(sp[1])
        let cc = convCache ?? MLXArray.zeros([g.shape[0], convLeft, g.shape[2]], dtype: g.dtype)
        let din = MLX.concatenated([cc, g], axis: 1)
        let dw = block.conv.depthwiseConv(din)
        let dinLen = din.shape[1]
        let convNext = din[0..., max(0, dinLen - convLeft)..<dinLen, 0...]
        var y = block.conv.batchNorm(dw)
        y = silu(y)
        residual = residual + block.conv.pointwiseConv2(y)

        residual = residual + MLXArray(Float(0.5)).asType(residual.dtype)
            * block.feedForward2(block.normFeedForward2(residual))
        return (block.normOut(residual), attnNext, convNext)
    }

    func cacheAwareStreamEncode(
        _ mel: MLXArray,
        language: String?,
        chunkFrames: Int? = nil,
        onChunk: (MLXArray) -> Void
    ) {
        var features = mel
        if features.ndim == 2 { features = features.expandedDimensions(axis: 0) }
        let state = NemotronASRStreamEncoderState(layers: encoder.layers.count)
        streamEncodeChunks(
            features,
            language: language,
            limit: features.shape[1],
            chunkFrames: chunkFrames,
            flushTail: true,
            state: state,
            onChunk: onChunk
        )
    }

    func streamEncodeChunks(
        _ mel: MLXArray,
        language: String?,
        limit: Int,
        chunkFrames: Int?,
        flushTail: Bool,
        state: NemotronASRStreamEncoderState,
        onChunk: (MLXArray) -> Void
    ) {
        var features = mel
        if features.ndim == 2 { features = features.expandedDimensions(axis: 0) }
        features = features.asType(computeDType)

        let sf = encoderConfig.subsamplingFactor
        let right = defaultAttContextSize.count > 1 ? defaultAttContextSize[1] : 13
        let cf = chunkFrames ?? max(1, right + 1)
        let chunkMel = cf * sf
        let leftCache = defaultAttContextSize.first ?? 56
        let convLeft = encoderConfig.convKernelSize - 1

        while state.consumed < limit {
            let end = min(state.consumed + chunkMel, limit)
            if !flushTail && (end - state.consumed) < chunkMel { break }

            let m = features[0..., state.consumed..<end, 0...]
            let cacheLen = state.melCache?.shape[1] ?? 0
            let win = state.melCache == nil ? m : MLX.concatenated([state.melCache!, m], axis: 1)
            let winLen = win.shape[1]
            let lengths = MLXArray([Int32(winLen)]).asType(.int32)
            let sub = encoder.preEncode(win, lengths: lengths).0

            let isFinal = flushTail && (end >= limit)
            let base = (state.consumed - cacheLen) / sf
            let lo = state.emitted - base
            let hi = isFinal ? sub.shape[1] : (end / sf - base)
            state.consumed = end
            state.melCache = win[0..., max(0, winLen - nemoPreEncodeMelCache)..<winLen, 0...]

            if hi <= lo {
                state.emitted = base + max(lo, hi)
                continue
            }
            state.emitted = base + hi
            var h = sub[0..., lo..<hi, 0...]
            for li in encoder.layers.indices {
                let r = nemoStreamBlock(
                    encoder.layers[li],
                    h,
                    attnCache: state.attnCache[li],
                    convCache: state.convCache[li],
                    leftCache: leftCache,
                    convLeft: convLeft
                )
                h = r.0
                state.attnCache[li] = r.1
                state.convCache[li] = r.2
            }
            onChunk(applyPrompt(h, language: language))
        }
    }
}
