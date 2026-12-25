import AVFoundation
import Foundation
import PiperNativeC

public struct PiperNativeVoice: Sendable {
    public let modelURL: URL
    public let configURL: URL
    public let espeakDataURL: URL?
    public let phonemeMode: String
    public let displayName: String
    public let sampleRate: Int

    public init(
        modelURL: URL,
        configURL: URL,
        espeakDataURL: URL?,
        phonemeMode: String,
        displayName: String,
        sampleRate: Int
    ) {
        self.modelURL = modelURL
        self.configURL = configURL
        self.espeakDataURL = espeakDataURL
        self.phonemeMode = phonemeMode
        self.displayName = displayName
        self.sampleRate = sampleRate
    }
}

public struct PiperNativeGenerationMetrics: Sendable {
    public let firstChunkSeconds: TimeInterval
    public let totalGenerationSeconds: TimeInterval
    public let frames: Int
    public let chunks: Int
    public let sampleRate: Int
}

public enum PiperNativeRuntimeError: LocalizedError {
    case createFailed(String)
    case startFailed(String)
    case generationFailed(String)
    case emptyAudio

    public var errorDescription: String? {
        switch self {
        case .createFailed(let message):
            return "Piper native create failed: \(message)"
        case .startFailed(let message):
            return "Piper native start failed: \(message)"
        case .generationFailed(let message):
            return "Piper native generation failed: \(message)"
        case .emptyAudio:
            return "Piper native generated no audio."
        }
    }
}

public enum PiperNativeRuntime {
    private static let nativeLock = NSLock()

    public final class Session: @unchecked Sendable {
        private let voice: PiperNativeVoice
        private let synthesizer: OpaquePointer
        private let lock = NSLock()

        public init(voice: PiperNativeVoice) throws {
            PiperNativeRuntime.nativeLock.lock()
            defer { PiperNativeRuntime.nativeLock.unlock() }
            let created = VTPiperNativeCreate(
                voice.modelURL.path,
                voice.configURL.path,
                voice.espeakDataURL?.path
            )

            guard let synthesizer = created else {
                throw PiperNativeRuntimeError.createFailed(PiperNativeRuntime.lastNativeError())
            }
            self.voice = voice
            self.synthesizer = synthesizer
        }

        deinit {
            PiperNativeRuntime.nativeLock.lock()
            VTPiperNativeFree(synthesizer)
            PiperNativeRuntime.nativeLock.unlock()
        }

        public func audioStream(
            text: String,
            lengthScale: Float = 1.0,
            onFirstChunk: (@Sendable (PiperNativeGenerationMetrics) -> Void)? = nil,
            onComplete: (@Sendable (PiperNativeGenerationMetrics) -> Void)? = nil
        ) -> AsyncThrowingStream<AVAudioPCMBuffer, Error> {
            return AsyncThrowingStream { continuation in
                let task = Task.detached(priority: .userInitiated) { [self] in
                    do {
                        let metrics = try synthesizeRaw(
                            text: text,
                            lengthScale: lengthScale,
                            emit: { samples, count, sampleRate, metrics in
                                let buffer = try PiperNativeRuntime.makePCMBuffer(
                                    samples: samples,
                                    count: count,
                                    sampleRate: sampleRate
                                )
                                if metrics.chunks == 1 {
                                    onFirstChunk?(metrics)
                                }
                                continuation.yield(buffer)
                            }
                        )
                        onComplete?(metrics)
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }

                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }

        public func generateMetrics(
            text: String,
            lengthScale: Float = 1.0
        ) async throws -> PiperNativeGenerationMetrics {
            return try await Task.detached(priority: .userInitiated) { [self] in
                try synthesizeRaw(text: text, lengthScale: lengthScale) { _, _, _, _ in }
            }.value
        }

        public func synthesizeRaw(
            text: String,
            lengthScale: Float,
            emit: (UnsafePointer<Float>, Int, Int, PiperNativeGenerationMetrics) throws -> Void
        ) throws -> PiperNativeGenerationMetrics {
            let normalized = PiperNativeRuntime.normalizeInput(text, phonemeMode: voice.phonemeMode)
            return try synthesizeRaw(normalizedText: normalized, lengthScale: lengthScale, emit: emit)
        }

        fileprivate func synthesizeRaw(
            normalizedText text: String,
            lengthScale: Float,
            emit: (UnsafePointer<Float>, Int, Int, PiperNativeGenerationMetrics) throws -> Void
        ) throws -> PiperNativeGenerationMetrics {
            PiperNativeRuntime.nativeLock.lock()
            defer { PiperNativeRuntime.nativeLock.unlock() }
            lock.lock()
            defer { lock.unlock() }
            return try PiperNativeRuntime.synthesizeRaw(
                text: text,
                voice: voice,
                synthesizer: synthesizer,
                lengthScale: lengthScale,
                emit: emit
            )
        }
    }

    public static func audioStream(
        text: String,
        voice: PiperNativeVoice,
        lengthScale: Float = 1.0,
        onFirstChunk: (@Sendable (PiperNativeGenerationMetrics) -> Void)? = nil,
        onComplete: (@Sendable (PiperNativeGenerationMetrics) -> Void)? = nil
    ) -> AsyncThrowingStream<AVAudioPCMBuffer, Error> {
        let normalized = normalizeInput(text, phonemeMode: voice.phonemeMode)
        return AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    let metrics = try synthesize(
                        text: normalized,
                        voice: voice,
                        lengthScale: lengthScale,
                        emit: { buffer, metrics in
                            if metrics.chunks == 1 {
                                onFirstChunk?(metrics)
                            }
                            continuation.yield(buffer)
                        }
                    )
                    onComplete?(metrics)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public static func generateMetrics(
        text: String,
        voice: PiperNativeVoice,
        lengthScale: Float = 1.0
    ) async throws -> PiperNativeGenerationMetrics {
        try await Session(voice: voice).generateMetrics(text: text, lengthScale: lengthScale)
    }

    public static func normalizeInput(_ text: String, phonemeMode: String = "espeak") -> String {
        let filteredScalars = text.unicodeScalars.map { scalar -> Character in
            if CharacterSet.controlCharacters.contains(scalar),
               scalar != "\n",
               scalar != "\t" {
                return " "
            }
            return Character(scalar)
        }
        var normalized = String(filteredScalars)
        let replacements: [(String, String)] = [
            ("，", ","), ("。", "."), ("？", "?"), ("！", "!"),
            ("：", ":"), ("；", ";"), ("、", ","), ("（", "("),
            ("）", ")"), ("“", "\""), ("”", "\""), ("‘", "'"),
            ("’", "'")
        ]
        for (source, target) in replacements {
            normalized = normalized.replacingOccurrences(of: source, with: target)
        }
        normalized = normalized
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if phonemeMode == "pinyin" {
            return mandarinPinyinWithToneNumbers(normalized)
        }
        return normalized
    }

    private static func mandarinPinyinWithToneNumbers(_ text: String) -> String {
        let mutable = NSMutableString(string: mandarinReadableLatinRuns(in: text))
        CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false)
        let latin = mutable.precomposedStringWithCanonicalMapping
        var result = ""
        var syllable = ""
        var tone: Character?

        func flush() {
            guard !syllable.isEmpty else { return }
            result += syllable + String(tone ?? "5") + " "
            syllable = ""
            tone = nil
        }

        for scalar in latin.unicodeScalars {
            let char = Character(scalar)
            if let mapped = pinyinToneMap[char] {
                syllable += mapped.base
                tone = mapped.tone
                continue
            }
            if scalar == "\u{0304}" || scalar == "\u{0301}" || scalar == "\u{030C}" || scalar == "\u{0300}" {
                tone = combiningToneMap[scalar]
                continue
            }
            if scalar.value >= 49, scalar.value <= 53, !syllable.isEmpty {
                tone = char
                flush()
                continue
            }
            if CharacterSet.letters.contains(scalar) {
                let lower = String(char).lowercased()
                syllable += lower == "ü" ? "v" : lower
                continue
            }
            if scalar == "\u{0308}" {
                syllable += "v"
                continue
            }
            flush()
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                continue
            }
            result.append(char)
            result.append(" ")
        }
        flush()
        return result
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mandarinReadableLatinRuns(in text: String) -> String {
        var result = ""
        var latinRun = ""

        func flushLatinRun() {
            guard !latinRun.isEmpty else { return }
            let tokens = latinRun.flatMap { mandarinPinyinSpelling(for: $0) }
            if !tokens.isEmpty {
                result += " " + tokens.joined(separator: " ") + " "
            }
            latinRun.removeAll(keepingCapacity: true)
        }

        for scalar in text.unicodeScalars {
            if isASCIILetterOrDigit(scalar) {
                latinRun.unicodeScalars.append(scalar)
            } else {
                flushLatinRun()
                result.unicodeScalars.append(scalar)
            }
        }
        flushLatinRun()
        return result
    }

    private static func isASCIILetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 48 && scalar.value <= 57)
            || (scalar.value >= 65 && scalar.value <= 90)
            || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func mandarinPinyinSpelling(for character: Character) -> [String] {
        switch character.lowercased() {
        case "a": return ["ei1"]
        case "b": return ["bi4"]
        case "c": return ["xi1"]
        case "d": return ["di4"]
        case "e": return ["yi1"]
        case "f": return ["ai4", "fu1"]
        case "g": return ["ji4"]
        case "h": return ["ei4", "chi3"]
        case "i": return ["ai1"]
        case "j": return ["jie2"]
        case "k": return ["kei1"]
        case "l": return ["ai4", "er2"]
        case "m": return ["ai4", "mu3"]
        case "n": return ["en1"]
        case "o": return ["ou1"]
        case "p": return ["pi1"]
        case "q": return ["qiu1"]
        case "r": return ["er2"]
        case "s": return ["ai4", "si1"]
        case "t": return ["ti4"]
        case "u": return ["you1"]
        case "v": return ["wei1"]
        case "w": return ["da2", "bu4", "liu4"]
        case "x": return ["ai4", "ke4", "si1"]
        case "y": return ["wai4"]
        case "z": return ["zei4"]
        case "0": return ["ling2"]
        case "1": return ["yi1"]
        case "2": return ["er4"]
        case "3": return ["san1"]
        case "4": return ["si4"]
        case "5": return ["wu3"]
        case "6": return ["liu4"]
        case "7": return ["qi1"]
        case "8": return ["ba1"]
        case "9": return ["jiu3"]
        default: return []
        }
    }

    private static let pinyinToneMap: [Character: (base: String, tone: Character)] = [
        "ā": ("a", "1"), "á": ("a", "2"), "ǎ": ("a", "3"), "à": ("a", "4"),
        "ē": ("e", "1"), "é": ("e", "2"), "ě": ("e", "3"), "è": ("e", "4"),
        "ī": ("i", "1"), "í": ("i", "2"), "ǐ": ("i", "3"), "ì": ("i", "4"),
        "ō": ("o", "1"), "ó": ("o", "2"), "ǒ": ("o", "3"), "ò": ("o", "4"),
        "ū": ("u", "1"), "ú": ("u", "2"), "ǔ": ("u", "3"), "ù": ("u", "4"),
        "ǖ": ("v", "1"), "ǘ": ("v", "2"), "ǚ": ("v", "3"), "ǜ": ("v", "4"),
        "ü": ("v", "5")
    ]

    private static let combiningToneMap: [Unicode.Scalar: Character] = [
        "\u{0304}": "1",
        "\u{0301}": "2",
        "\u{030C}": "3",
        "\u{0300}": "4"
    ]

    private static func synthesize(
        text: String,
        voice: PiperNativeVoice,
        lengthScale: Float,
        emit: (AVAudioPCMBuffer, PiperNativeGenerationMetrics) throws -> Void
    ) throws -> PiperNativeGenerationMetrics {
        let session = try Session(voice: voice)
        return try session.synthesizeRaw(
            normalizedText: text,
            lengthScale: lengthScale,
            emit: { samples, count, sampleRate, metrics in
                let buffer = try makePCMBuffer(samples: samples, count: count, sampleRate: sampleRate)
                try emit(buffer, metrics)
            }
        )
    }

    fileprivate static func synthesize(
        text: String,
        voice: PiperNativeVoice,
        synthesizer: OpaquePointer,
        lengthScale: Float,
        emit: (AVAudioPCMBuffer, PiperNativeGenerationMetrics) throws -> Void
    ) throws -> PiperNativeGenerationMetrics {
        try synthesizeRaw(
            text: text,
            voice: voice,
            synthesizer: synthesizer,
            lengthScale: lengthScale,
            emit: { samples, count, sampleRate, metrics in
                let buffer = try makePCMBuffer(samples: samples, count: count, sampleRate: sampleRate)
                try emit(buffer, metrics)
            }
        )
    }

    fileprivate static func synthesizeRaw(
        text: String,
        voice: PiperNativeVoice,
        synthesizer: OpaquePointer,
        lengthScale: Float,
        emit: (UnsafePointer<Float>, Int, Int, PiperNativeGenerationMetrics) throws -> Void
    ) throws -> PiperNativeGenerationMetrics {
        guard !text.isEmpty else {
            return PiperNativeGenerationMetrics(
                firstChunkSeconds: 0,
                totalGenerationSeconds: 0,
                frames: 0,
                chunks: 0,
                sampleRate: voice.sampleRate
            )
        }

        let startTime = CFAbsoluteTimeGetCurrent()
        let startResult = VTPiperNativeStart(synthesizer, text, lengthScale)
        guard startResult == 0 else {
            throw PiperNativeRuntimeError.startFailed(lastNativeError())
        }

        var frames = 0
        var chunks = 0
        var firstChunkSeconds: TimeInterval?
        var lastSampleRate = voice.sampleRate

        while !Task.isCancelled {
            let nativeChunk = VTPiperNativeNext(synthesizer)
            defer { VTPiperNativeFreeChunk(nativeChunk) }

            if let errorMessage = nativeChunk.error_message {
                throw PiperNativeRuntimeError.generationFailed(String(cString: errorMessage))
            }

            if nativeChunk.sample_count > 0, let samples = nativeChunk.samples {
                let sampleRate = Int(nativeChunk.sample_rate > 0 ? nativeChunk.sample_rate : Int32(voice.sampleRate))
                lastSampleRate = sampleRate
                let count = Int(nativeChunk.sample_count)
                frames += count
                chunks += 1
                let currentMetrics = PiperNativeGenerationMetrics(
                    firstChunkSeconds: firstChunkSeconds ?? CFAbsoluteTimeGetCurrent() - startTime,
                    totalGenerationSeconds: CFAbsoluteTimeGetCurrent() - startTime,
                    frames: frames,
                    chunks: chunks,
                    sampleRate: sampleRate
                )
                if firstChunkSeconds == nil {
                    firstChunkSeconds = currentMetrics.firstChunkSeconds
                }
                try emit(samples, count, sampleRate, currentMetrics)
            }

            if nativeChunk.is_last {
                break
            }
        }

        try Task.checkCancellation()
        guard frames > 0 else {
            throw PiperNativeRuntimeError.emptyAudio
        }

        return PiperNativeGenerationMetrics(
            firstChunkSeconds: firstChunkSeconds ?? 0,
            totalGenerationSeconds: CFAbsoluteTimeGetCurrent() - startTime,
            frames: frames,
            chunks: chunks,
            sampleRate: lastSampleRate
        )
    }

    private static func makePCMBuffer(
        samples: UnsafePointer<Float>,
        count: Int,
        sampleRate: Int
    ) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: Double(sampleRate),
            channels: 1
        ),
        let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(count)
        ) else {
            throw PiperNativeRuntimeError.generationFailed("Could not allocate PCM buffer.")
        }
        buffer.frameLength = AVAudioFrameCount(count)
        buffer.floatChannelData?[0].update(from: samples, count: count)
        return buffer
    }

    fileprivate static func lastNativeError() -> String {
        guard let message = VTPiperNativeLastError() else {
            return "Unknown native Piper error."
        }
        return String(cString: message)
    }
}
