import Foundation
import MLX
import MLXAudioCore
import MLXNN

final class NemotronASRStreamRNNTState {
    var results: [ParakeetAlignedToken] = []
    var lastToken: Int
    var decoderState: ParakeetLSTMState?
    var globalTime = 0

    init(blankToken: Int) {
        lastToken = blankToken
    }
}

extension NemotronASRModel {
    func streamRNNTDecode(
        _ prompted: MLXArray,
        state: NemotronASRStreamRNNTState,
        frameSeconds: Double
    ) {
        let chunkLen = prompted.shape[1]
        var time = 0
        var newSymbols = 0
        while time < chunkLen {
            let frame = prompted[0..., time..<(time + 1), 0...]
            let currentToken: MLXArray? = state.lastToken == blankTokenID
                ? nil
                : MLXArray(Int32(state.lastToken)).reshaped([1, 1]).asType(.int32)
            let decoderOutput = decoder(currentToken, state: state.decoderState)
            let pred = decoderOutput.0.asType(frame.dtype)
            let proposedState: ParakeetLSTMState = (
                hidden: decoderOutput.1.hidden?.asType(frame.dtype),
                cell: decoderOutput.1.cell?.asType(frame.dtype)
            )
            let jointOutput = joint(frame, pred)
            let token = jointOutput.argMax(axis: -1).item(Int.self)
            let step = ParakeetDecodingLogic.rnntStep(
                predictedToken: token,
                blankToken: blankTokenID,
                time: time,
                newSymbols: newSymbols,
                maxSymbols: maxSymbols
            )
            if step.emittedToken {
                state.lastToken = token
                state.decoderState = proposedState
                if !NemotronASRTokenizer.isSpecialToken(token, vocabulary: vocabulary) {
                    state.results.append(
                        ParakeetAlignedToken(
                            id: token,
                            text: NemotronASRTokenizer.decode(tokens: [token], vocabulary: vocabulary),
                            start: Double(state.globalTime + time) * frameSeconds,
                            duration: frameSeconds
                        )
                    )
                }
            }
            time = step.nextTime
            newSymbols = step.nextNewSymbols
        }
        state.globalTime += chunkLen
    }
}

public final class NemotronASRStreamSession {
    public struct Delta {
        public let text: String
        public let tokenIds: [Int]
    }

    private let model: NemotronASRModel
    private let language: String?
    private let chunkFrames: Int?
    private let frameSeconds: Double

    private var rawBuffer: [Float] = []
    private let encState: NemotronASRStreamEncoderState
    private let rnntState: NemotronASRStreamRNNTState
    private var emittedText = ""
    private var done = false

    init(model: NemotronASRModel, language: String?, chunkFrames: Int?) {
        self.model = model
        self.language = language
        self.chunkFrames = chunkFrames
        self.encState = NemotronASRStreamEncoderState(layers: model.encoder.layers.count)
        self.rnntState = NemotronASRStreamRNNTState(blankToken: model.blankTokenID)
        self.frameSeconds = Double(model.encoderConfig.subsamplingFactor * model.preprocessConfig.hopLength)
            / Double(model.preprocessConfig.sampleRate)
        let norm = model.preprocessConfig.normalize.lowercased()
        precondition(
            norm == "na" || norm == "none",
            "NemotronASRStreamSession requires NA mel normalization (got \(model.preprocessConfig.normalize))."
        )
    }

    public var text: String { emittedText }

    public var segments: [[String: Any]] {
        ParakeetAlignment.sentencesToResult(
            ParakeetAlignment.tokensToSentences(rnntState.results)
        ).segments
    }

    public var tokens: [Int] {
        rnntState.results.map(\.id)
    }

    public var isFinished: Bool {
        done
    }

    @discardableResult
    public func step(_ samples: [Float]) -> Delta {
        rawBuffer.append(contentsOf: samples)
        return advance(final: false)
    }

    @discardableResult
    public func step(_ samples: MLXArray) -> Delta {
        let mono = samples.ndim > 1 ? samples.mean(axis: -1) : samples
        return step(mono.asType(.float32).asArray(Float.self))
    }

    @discardableResult
    public func finish() -> Delta {
        advance(final: true)
    }

    private func advance(final: Bool) -> Delta {
        guard !done else { return Delta(text: "", tokenIds: []) }
        guard !rawBuffer.isEmpty else {
            if final { done = true }
            return Delta(text: "", tokenIds: [])
        }

        let audio = MLXArray(rawBuffer)
        let mel = NemotronASRAudio.logMelSpectrogram(audio, config: model.preprocessConfig)
        let totalMel = mel.shape[1]
        let limit = final ? totalMel : frozenMelFrames(totalMel: totalMel)

        let firstNew = rnntState.results.count
        model.streamEncodeChunks(
            mel,
            language: language,
            limit: limit,
            chunkFrames: chunkFrames,
            flushTail: final,
            state: encState
        ) { prompted in
            model.streamRNNTDecode(prompted, state: rnntState, frameSeconds: frameSeconds)
        }

        var live: [MLXArray] = []
        if let melCache = encState.melCache { live.append(melCache) }
        for cache in encState.attnCache where cache != nil { live.append(cache!) }
        for cache in encState.convCache where cache != nil { live.append(cache!) }
        if !live.isEmpty { MLX.asyncEval(live) }

        let alignedText = ParakeetAlignment.sentencesToResult(
            ParakeetAlignment.tokensToSentences(rnntState.results)
        ).text
        let decodedText = NemotronASRTokenizer.decode(
            tokens: rnntState.results.map(\.id),
            vocabulary: model.vocabulary
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let fullText = alignedText.isEmpty ? decodedText : alignedText
        let deltaText = fullText.hasPrefix(emittedText)
            ? String(fullText.dropFirst(emittedText.count))
            : fullText
        emittedText = fullText
        let deltaIds = rnntState.results[firstNew...].map(\.id)

        if final { done = true }
        Memory.clearCache()
        return Delta(text: deltaText, tokenIds: Array(deltaIds))
    }

    private func frozenMelFrames(totalMel: Int) -> Int {
        let hop = model.preprocessConfig.hopLength
        let half = model.preprocessConfig.nFft / 2
        guard rawBuffer.count >= half else { return 0 }
        let largestFrozen = (rawBuffer.count - half) / hop
        return min(totalMel, largestFrozen + 1)
    }
}

public extension NemotronASRModel {
    func makeStreamSession(
        language: String? = nil,
        chunkMs: Int? = nil
    ) -> NemotronASRStreamSession {
        let chunkFrames: Int?
        if let chunkMs {
            let msPerSubframe = encoderConfig.subsamplingFactor * preprocessConfig.hopLength * 1000
                / preprocessConfig.sampleRate
            chunkFrames = max(1, Int((Double(chunkMs) / Double(msPerSubframe)).rounded()))
        } else {
            chunkFrames = nil
        }
        return NemotronASRStreamSession(model: self, language: language, chunkFrames: chunkFrames)
    }

    func transcribeStreaming(
        audio: MLXArray,
        generationParameters: STTGenerateParameters = STTGenerateParameters(),
        chunkMs: Int = 480,
        onDelta: ((String) -> Void)? = nil
    ) -> STTOutput {
        let mono = audio.ndim > 1 ? audio.mean(axis: -1) : audio
        let samples = mono.asType(.float32).asArray(Float.self)
        let chunk = max(1, preprocessConfig.sampleRate * chunkMs / 1000)
        let session = makeStreamSession(language: generationParameters.language)
        let start = CFAbsoluteTimeGetCurrent()

        func emit(_ delta: NemotronASRStreamSession.Delta) {
            guard !delta.text.isEmpty else { return }
            onDelta?(delta.text)
        }

        var index = 0
        while index < samples.count {
            let end = min(index + chunk, samples.count)
            emit(session.step(Array(samples[index..<end])))
            index = end
        }
        emit(session.finish())

        let totalTime = CFAbsoluteTimeGetCurrent() - start
        let tokenCount = session.tokens.count
        return STTOutput(
            text: session.text.trimmingCharacters(in: .whitespacesAndNewlines),
            segments: session.segments,
            language: generationParameters.language,
            generationTokens: tokenCount,
            totalTokens: tokenCount,
            generationTps: totalTime > 0 ? Double(tokenCount) / totalTime : 0,
            totalTime: totalTime
        )
    }
}
