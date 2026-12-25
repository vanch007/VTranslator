import AVFoundation
import CryptoKit
import Foundation

public final class LiveTranslateAuditSession: @unchecked Sendable {
    public static let directoryName = "LiveTranslateAudit"
    public static let sampleRate = 16_000.0

    public let sessionID: UUID
    public let directoryURL: URL

    private let sourceLanguageCode: String
    private let targetLanguageCode: String
    private let startedAt = Date()
    private let clock = ContinuousClock()
    private let clockStart: ContinuousClock.Instant
    private let writerQueue = DispatchQueue(label: "com.vanch.VTranslator.LiveTranslateAudit.writer")
    private let stateLock = NSLock()
    private var audioFile: AVAudioFile?
    private var eventHandle: FileHandle?
    private var audioFramesWritten: Int64 = 0
    private var audioFramesDropped: Int64 = 0
    private var pendingAudioWrites = 0
    private var firstAudioEventSeconds: Double?
    private var lastAudioEventSeconds: Double?
    private var eventCount = 0
    private var recordingError: String?
    private var isFinalized = false
    private var segmentIntervals: [UUID: (start: Double, end: Double)] = [:]

    public init(
        sourceLanguageCode: String,
        targetLanguageCode: String,
        sessionID: UUID = UUID(),
        rootDirectory: URL? = nil
    ) throws {
        self.sessionID = sessionID
        self.sourceLanguageCode = sourceLanguageCode
        self.targetLanguageCode = targetLanguageCode
        self.clockStart = clock.now

        let documents = rootDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        directoryURL = documents
            .appendingPathComponent(Self.directoryName, isDirectory: true)
            .appendingPathComponent(sessionID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw VTranslatorError.operationFailed("Unable to create live audit audio format.")
        }
        audioFile = try AVAudioFile(
            forWriting: directoryURL.appendingPathComponent("raw-microphone.wav"),
            settings: format.settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        let eventsURL = directoryURL.appendingPathComponent("phone-events.jsonl")
        FileManager.default.createFile(atPath: eventsURL.path, contents: nil)
        eventHandle = try FileHandle(forWritingTo: eventsURL)
        recordEvent(
            type: "session_started",
            payload: [
                "sourceLanguage": sourceLanguageCode,
                "targetLanguage": targetLanguageCode
            ]
        )
        LiveDiagnostics.log(
            "LIVE_AUDIT_STARTED session=\(sessionID.uuidString) path=\(directoryURL.path)"
        )
    }

    deinit {
        finalize(completionState: "aborted")
    }

    public var elapsedSeconds: Double {
        let duration = clockStart.duration(to: clock.now)
        return Double(duration.components.seconds)
            + Double(duration.components.attoseconds) / 1_000_000_000_000_000_000
    }

    public func appendAudio(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let eventSeconds = elapsedSeconds
        stateLock.lock()
        let canAppend = !isFinalized && pendingAudioWrites < 256
        if canAppend {
            pendingAudioWrites += 1
            if firstAudioEventSeconds == nil {
                firstAudioEventSeconds = eventSeconds
            }
            lastAudioEventSeconds = eventSeconds
        } else if !isFinalized {
            audioFramesDropped += Int64(samples.count)
            if recordingError == nil {
                recordingError = "Live audit writer queue overflowed."
            }
        }
        stateLock.unlock()
        guard canAppend else {
            LiveDiagnostics.log(
                "LIVE_AUDIT_AUDIO_DROP session=\(sessionID.uuidString) samples=\(samples.count) reason=writerQueueOverflow"
            )
            return
        }
        writerQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self.pendingAudioWrites = max(0, self.pendingAudioWrites - 1)
                self.stateLock.unlock()
            }
            guard let audioFile = self.audioFile else { return }

            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Self.sampleRate,
                channels: 1,
                interleaved: false
            ),
            let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(samples.count)
            ),
            let channel = buffer.floatChannelData?[0] else {
                self.noteAudioFailure("Unable to allocate live audit audio buffer.", dropped: samples.count)
                return
            }

            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { source in
                channel.update(from: source.baseAddress!, count: samples.count)
            }
            do {
                try audioFile.write(from: buffer)
                self.stateLock.lock()
                self.audioFramesWritten += Int64(samples.count)
                self.stateLock.unlock()
            } catch {
                self.noteAudioFailure(error.localizedDescription, dropped: samples.count)
            }
        }
    }

    public func rememberSegment(
        id: UUID,
        startSeconds: Double,
        endSeconds: Double
    ) {
        stateLock.lock()
        segmentIntervals[id] = (max(0, startSeconds), max(startSeconds, endSeconds))
        if segmentIntervals.count > 128 {
            segmentIntervals.removeValue(forKey: segmentIntervals.keys.first!)
        }
        stateLock.unlock()
    }

    public func interval(for segmentID: UUID) -> (start: Double, end: Double)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return segmentIntervals[segmentID]
    }

    public func recordEvent(
        type: String,
        paragraphID: UUID? = nil,
        segmentID: UUID? = nil,
        version: Int? = nil,
        audioStartSeconds: Double? = nil,
        audioEndSeconds: Double? = nil,
        payload: [String: Any] = [:]
    ) {
        stateLock.lock()
        let canAppend = !isFinalized
        stateLock.unlock()
        guard canAppend else { return }
        var event: [String: Any] = [
            "schemaVersion": 1,
            "eventID": UUID().uuidString,
            "sessionID": sessionID.uuidString,
            "type": type,
            "eventSeconds": elapsedSeconds
        ]
        if let paragraphID {
            event["paragraphID"] = paragraphID.uuidString
        }
        if let segmentID {
            event["segmentID"] = segmentID.uuidString
        }
        if let version {
            event["version"] = version
        }
        if let audioStartSeconds {
            event["audioStartSeconds"] = audioStartSeconds
        }
        if let audioEndSeconds {
            event["audioEndSeconds"] = audioEndSeconds
        }
        if !payload.isEmpty {
            event["payload"] = payload
        }

        writerQueue.async { [weak self] in
            guard let self else { return }
            guard let eventHandle = self.eventHandle else { return }
            do {
                var data = try JSONSerialization.data(
                    withJSONObject: event,
                    options: [.sortedKeys]
                )
                data.append(0x0A)
                try eventHandle.write(contentsOf: data)
                self.stateLock.lock()
                self.eventCount += 1
                self.stateLock.unlock()
            } catch {
                LiveDiagnostics.log(
                    "LIVE_AUDIT_EVENT_ERROR session=\(self.sessionID.uuidString) error=\(error.localizedDescription)"
                )
            }
        }
    }

    public func finalize(completionState: String = "complete") {
        stateLock.lock()
        guard !isFinalized else {
            stateLock.unlock()
            return
        }
        isFinalized = true
        stateLock.unlock()

        writerQueue.sync {
            try? eventHandle?.synchronize()
            try? eventHandle?.close()
            eventHandle = nil
            audioFile = nil
            writeManifest(completionState: completionState)
        }
        LiveDiagnostics.log(
            "LIVE_AUDIT_FINALIZED session=\(sessionID.uuidString) state=\(completionState) frames=\(audioFramesWritten) dropped=\(audioFramesDropped)"
        )
    }

    private func noteAudioFailure(_ message: String, dropped: Int) {
        stateLock.lock()
        audioFramesDropped += Int64(dropped)
        if recordingError == nil {
            recordingError = message
        }
        stateLock.unlock()
        LiveDiagnostics.log(
            "LIVE_AUDIT_AUDIO_ERROR session=\(sessionID.uuidString) dropped=\(dropped) error=\(message)"
        )
    }

    private func writeManifest(completionState: String) {
        let audioURL = directoryURL.appendingPathComponent("raw-microphone.wav")
        let eventsURL = directoryURL.appendingPathComponent("phone-events.jsonl")
        let audioAttributes = try? FileManager.default.attributesOfItem(atPath: audioURL.path)
        let eventAttributes = try? FileManager.default.attributesOfItem(atPath: eventsURL.path)
        let bundle = Bundle.main
        let captureSpanSeconds: Double? = {
            guard let firstAudioEventSeconds, let lastAudioEventSeconds else { return nil }
            return max(0, lastAudioEventSeconds - firstAudioEventSeconds)
        }()
        let finalState: String
        if recordingError != nil || audioFramesDropped > 0 {
            finalState = "partial"
        } else {
            finalState = completionState
        }
        var manifest: [String: Any] = [
            "schemaVersion": 1,
            "sessionID": sessionID.uuidString,
            "completionState": finalState,
            "startedAt": ISO8601DateFormatter().string(from: startedAt),
            "endedAt": ISO8601DateFormatter().string(from: Date()),
            "monotonicDurationSeconds": elapsedSeconds,
            "sourceLanguage": sourceLanguageCode,
            "targetLanguage": targetLanguageCode,
            "audio": [
                "filename": "raw-microphone.wav",
                "sampleRate": Self.sampleRate,
                "channels": 1,
                "commonFormat": "pcmFloat32",
                "framesWritten": audioFramesWritten,
                "durationSeconds": Double(audioFramesWritten) / Self.sampleRate,
                "captureStartedAtSeconds": firstAudioEventSeconds ?? NSNull(),
                "captureEndedAtSeconds": lastAudioEventSeconds ?? NSNull(),
                "captureSpanSeconds": captureSpanSeconds ?? NSNull(),
                "framesDropped": audioFramesDropped,
                "byteSize": audioAttributes?[.size] as? NSNumber ?? 0,
                "sha256": Self.sha256(of: audioURL) ?? "unknown"
            ],
            "events": [
                "filename": "phone-events.jsonl",
                "count": eventCount,
                "byteSize": eventAttributes?[.size] as? NSNumber ?? 0,
                "sha256": Self.sha256(of: eventsURL) ?? "unknown"
            ],
            "app": [
                "bundleIdentifier": bundle.bundleIdentifier ?? "unknown",
                "version": bundle.object(
                    forInfoDictionaryKey: "CFBundleShortVersionString"
                ) as? String ?? "unknown",
                "build": bundle.object(
                    forInfoDictionaryKey: "CFBundleVersion"
                ) as? String ?? "unknown"
            ]
        ]
        if let recordingError {
            manifest["recordingError"] = recordingError
        }
        do {
            let data = try JSONSerialization.data(
                withJSONObject: manifest,
                options: [.prettyPrinted, .sortedKeys]
            )
            try data.write(
                to: directoryURL.appendingPathComponent("session.json"),
                options: .atomic
            )
        } catch {
            LiveDiagnostics.log(
                "LIVE_AUDIT_MANIFEST_ERROR session=\(sessionID.uuidString) error=\(error.localizedDescription)"
            )
        }
    }

    private static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let data = try? handle.read(upToCount: 1_048_576),
                  !data.isEmpty else {
                break
            }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
