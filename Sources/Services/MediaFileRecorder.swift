import AVFoundation
import Foundation

@MainActor
public final class MediaFileRecorder: NSObject, ObservableObject {
    @Published public private(set) var isRecording = false
    @Published public private(set) var isPaused = false
    @Published public private(set) var duration: TimeInterval = 0
    @Published public private(set) var inputLevel: Float = 0
    @Published public private(set) var errorMessage: String?

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var outputURL: URL?
    private var notificationTokens: [NSObjectProtocol] = []

    public override init() {
        super.init()
        observeAudioSessionNotifications()
    }

    deinit {
        timer?.invalidate()
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func start() throws {
        guard !isRecording else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        try session.setActive(true)
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("VTranslatorRecording-\(UUID().uuidString)")
            .appendingPathExtension("m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
        let recorder = try AVAudioRecorder(url: destination, settings: settings)
        recorder.isMeteringEnabled = true
        guard recorder.record() else {
            throw VTranslatorError.operationFailed("Unable to start media recording.")
        }
        self.recorder = recorder
        outputURL = destination
        duration = 0
        inputLevel = 0
        errorMessage = nil
        isRecording = true
        isPaused = false
        startTimer()
    }

    public func pauseOrResume() {
        guard let recorder, isRecording else { return }
        if isPaused {
            recorder.record()
            isPaused = false
            errorMessage = nil
        } else {
            recorder.pause()
            isPaused = true
        }
    }

    public func finish() -> URL? {
        guard let recorder, isRecording else { return nil }
        recorder.stop()
        timer?.invalidate()
        timer = nil
        isRecording = false
        isPaused = false
        inputLevel = 0
        self.recorder = nil
        #if os(iOS)
        AudioRouteManager.deactivateSession(notifyOthers: true, force: true)
        #endif
        return outputURL
    }

    public func cancel() {
        let url = outputURL
        _ = finish()
        if let url {
            try? FileManager.default.removeItem(at: url)
        }
        outputURL = nil
        duration = 0
    }

    private func observeAudioSessionNotifications() {
        let center = NotificationCenter.default
        notificationTokens = [
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] notification in
                guard let rawValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: rawValue) == .began else {
                    return
                }
                Task { @MainActor in
                    self?.pauseForSystemEvent("Recording paused by an audio interruption.")
                }
            },
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] notification in
                guard let rawValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: rawValue) == .oldDeviceUnavailable else {
                    return
                }
                Task { @MainActor in
                    self?.pauseForSystemEvent("Recording paused because the audio route changed.")
                }
            }
        ]
    }

    private func pauseForSystemEvent(_ message: String) {
        guard let recorder, isRecording, !isPaused else { return }
        recorder.pause()
        isPaused = true
        errorMessage = message
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let recorder = self.recorder else { return }
                self.duration = recorder.currentTime
                recorder.updateMeters()
                let decibels = recorder.averagePower(forChannel: 0)
                self.inputLevel = min(1, max(0, pow(10, decibels / 20)))
            }
        }
    }
}
