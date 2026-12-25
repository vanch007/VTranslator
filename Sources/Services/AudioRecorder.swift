import Foundation
import AVFoundation

public class AudioRecorder: NSObject {
    private let audioEngine = AVAudioEngine()
    private var isRecording = false
    private var isPrepared = false
    private var hasInstalledTap = false
    private var isRecovering = false
    private var lastRestartAt: Date?
    private var recordingStartedAt: TimeInterval?
    private var didLogFirstRecordingBuffer = false
    private let sampleRate: Double = 16000.0 // Whisper required sample rate
    private var didAttemptVoiceProcessing = false
    public let voiceProcessingEnabled: Bool
    
    public var onAudioBufferAvailable: (([Float]) -> Void)?
    
    public init(voiceProcessingEnabled: Bool = true) {
        self.voiceProcessingEnabled = voiceProcessingEnabled
        super.init()
        #if os(iOS)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioSessionRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioSessionInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )
        #endif
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioEngineConfigurationChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: audioEngine
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    /// Requests mic permissions and sets up input node tapping.
    public func startRecording() throws {
        guard !isRecording else { return }
        let startedAt = ProcessInfo.processInfo.systemUptime

        if !isPrepared {
            #if os(iOS)
            _ = try AudioRouteManager.configureForRecording(preferBuiltInMic: true)
            #endif
        }
        let routeReadyAt = ProcessInfo.processInfo.systemUptime
        if !isPrepared || !audioEngine.isRunning {
            try startAudioEngineTap()
            isPrepared = true
        }
        isRecording = true
        recordingStartedAt = ProcessInfo.processInfo.systemUptime
        didLogFirstRecordingBuffer = false
        #if DEBUG
        let engineReadyAt = ProcessInfo.processInfo.systemUptime
        let routeMilliseconds = (routeReadyAt - startedAt) * 1_000
        let engineMilliseconds = (engineReadyAt - routeReadyAt) * 1_000
        let totalMilliseconds = (engineReadyAt - startedAt) * 1_000
        LiveDiagnostics.log(
            "HOLD_TO_TALK_RECORDER_START route_ms=\(routeMilliseconds) engine_ms=\(engineMilliseconds) total_ms=\(totalMilliseconds)"
        )
        #endif
    }

    public func prepareForRecording() throws {
        guard !isPrepared || !audioEngine.isRunning else { return }
        let startedAt = ProcessInfo.processInfo.systemUptime
        if !isPrepared {
            #if os(iOS)
            _ = try AudioRouteManager.configureForRecording(preferBuiltInMic: true)
            #endif
        }
        let routeReadyAt = ProcessInfo.processInfo.systemUptime
        try startAudioEngineTap()
        isPrepared = true
        #if DEBUG
        let engineReadyAt = ProcessInfo.processInfo.systemUptime
        LiveDiagnostics.log(
            "HOLD_TO_TALK_RECORDER_PREPARED route_ms=\((routeReadyAt - startedAt) * 1_000) engine_ms=\((engineReadyAt - routeReadyAt) * 1_000) total_ms=\((engineReadyAt - startedAt) * 1_000)"
        )
        #endif
    }

    public func recoverRecordingIfNeeded() {
        guard isRecording else { return }
        restartAudioEngineTap(reason: "watchdog")
    }

    private func startAudioEngineTap() throws {
        let inputNode = audioEngine.inputNode
        enableVoiceProcessingIfAvailable(inputNode)
        let originalFormat = inputNode.inputFormat(forBus: 0)
        
        // Output format matching Whisper requirements: 16kHz mono PCM Float32
        guard let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            throw NSError(domain: "AudioRecorder", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create audio format"])
        }
        
        guard let converter = AVAudioConverter(from: originalFormat, to: outputFormat) else {
            throw NSError(domain: "AudioRecorder", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create audio converter"])
        }
        
        if hasInstalledTap {
            inputNode.removeTap(onBus: 0)
            hasInstalledTap = false
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: originalFormat) { [weak self] (buffer, time) in
            guard let self = self else { return }
            guard self.isRecording else { return }
            #if DEBUG
            if !self.didLogFirstRecordingBuffer {
                self.didLogFirstRecordingBuffer = true
                let delay = self.recordingStartedAt.map {
                    (ProcessInfo.processInfo.systemUptime - $0) * 1_000
                } ?? -1
                LiveDiagnostics.log(
                    "HOLD_TO_TALK_FIRST_AUDIO_BUFFER delay_ms=\(delay) frames=\(buffer.frameLength)"
                )
            }
            #endif
            var didProvideInput = false
            
            let inputCallback: AVAudioConverterInputBlock = { inNumPackets, outStatus in
                guard !didProvideInput else {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didProvideInput = true
                outStatus.pointee = .haveData
                return buffer
            }
            
            let bufferSize = UInt32(ceil(Double(buffer.frameLength) * Double(outputFormat.sampleRate) / originalFormat.sampleRate))
            guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: bufferSize) else { return }
            
            var error: NSError?
            converter.convert(to: convertedBuffer, error: &error, withInputFrom: inputCallback)
            
            if let error = error {
                print("Converter error: \(error.localizedDescription)")
                return
            }
            
            let frameLength = Int(convertedBuffer.frameLength)
            guard frameLength > 0 else { return }
            if let channelData = convertedBuffer.floatChannelData {
                let audioArray = Array(UnsafeBufferPointer(start: channelData[0], count: frameLength))
                self.onAudioBufferAvailable?(audioArray)
            }
        }
        hasInstalledTap = true

        audioEngine.prepare()
        try audioEngine.start()
    }

    private func enableVoiceProcessingIfAvailable(_ inputNode: AVAudioInputNode) {
        #if os(iOS)
        guard !didAttemptVoiceProcessing else { return }
        didAttemptVoiceProcessing = true
        guard voiceProcessingEnabled else { return }
        do {
            try inputNode.setVoiceProcessingEnabled(true)
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_VOICE_PROCESSING enabled=\(voiceProcessingEnabled)")
            #endif
        } catch {
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_VOICE_PROCESSING enabled=false error=\(error.localizedDescription)")
            #endif
        }
        #endif
    }

    private func restartAudioEngineTap(reason: String) {
        guard isPrepared, !isRecovering else { return }
        if let lastRestartAt,
           Date().timeIntervalSince(lastRestartAt) < 5 {
            #if DEBUG
            LiveDiagnostics.log("LIVE_TRANSLATE_RECORDER_RESTART_SKIPPED reason=\(reason)")
            #endif
            return
        }
        lastRestartAt = Date()
        isRecovering = true
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_RECORDER_RESTART reason=\(reason)")
        #endif
        audioEngine.inputNode.removeTap(onBus: 0)
        hasInstalledTap = false
        audioEngine.stop()
        #if os(iOS)
        do {
            _ = try AudioRouteManager.configureForRecording(preferBuiltInMic: true)
        } catch {
            LiveDiagnostics.log("LIVE_TRANSLATE_RECORDER_RESTART_SESSION_ERROR reason=\(reason) error=\(error.localizedDescription)")
        }
        #endif
        do {
            try startAudioEngineTap()
        } catch {
            LiveDiagnostics.log("LIVE_TRANSLATE_RECORDER_RESTART_ERROR reason=\(reason) error=\(error.localizedDescription)")
        }
        isRecovering = false
    }

    @objc private func handleAudioEngineConfigurationChange(_ notification: Notification) {
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_RECORDER_ENGINE_CONFIGURATION_CHANGE")
        #endif
    }

    #if os(iOS)
    @objc private func handleAudioSessionRouteChange(_ notification: Notification) {
        #if DEBUG
        LiveDiagnostics.log("LIVE_TRANSLATE_RECORDER_ROUTE_CHANGE")
        #endif
    }

    @objc private func handleAudioSessionInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType),
              type == .ended else {
            return
        }
        restartAudioEngineTap(reason: "interruptionEnded")
    }
    #endif
    
    public func stopRecording() {
        stopRecording(deactivateSession: true)
    }

    public func stopRecording(deactivateSession: Bool) {
        guard isRecording || isPrepared else { return }
        isRecording = false
        recordingStartedAt = nil
        guard deactivateSession else { return }
        if hasInstalledTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInstalledTap = false
        }
        audioEngine.stop()
        isPrepared = false
        #if os(iOS)
        AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
        #endif
        isRecovering = false
    }
}
