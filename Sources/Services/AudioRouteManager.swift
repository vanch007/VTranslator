import Foundation
import AVFoundation

public enum AudioRouteManager {
    public struct RouteStatus: Equatable {
        public let hasHeadphones: Bool
        public let inputName: String?
        public let outputName: String?
        public let warning: String?
    }

    #if os(iOS)
    private static let sessionQueue = DispatchQueue(label: "com.vanch.VTranslator.audioSession")
    private static let stateLock = NSLock()
    private static var _isRecordingActive = false
    private static var _sessionGeneration: UInt64 = 0

    private static func bumpSessionGeneration() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        _sessionGeneration &+= 1
        return _sessionGeneration
    }

    private static func currentSessionGeneration() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _sessionGeneration
    }
    public static var isRecordingActive: Bool {
        get {
            stateLock.lock()
            defer { stateLock.unlock() }
            return _isRecordingActive
        }
        set {
            stateLock.lock()
            defer { stateLock.unlock() }
            _isRecordingActive = newValue
        }
    }
    #else
    public static var isRecordingActive: Bool {
        get { false }
        set {}
    }
    #endif

    public static func configureDefaultAmbientSession() {
        #if os(iOS)
        let scheduledGen = currentSessionGeneration()
        sessionQueue.async {
            guard currentSessionGeneration() == scheduledGen else { return }
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
                try session.setActive(false, options: [.notifyOthersOnDeactivation])
            } catch {
                // Non-critical ambient configuration
            }
        }
        #endif
    }

    public static func deactivateSession(notifyOthers: Bool = true, force: Bool = false) {
        #if os(iOS)
        _ = bumpSessionGeneration()
        let session = AVAudioSession.sharedInstance()
        if !force && isRecordingActive { return }
        if force { isRecordingActive = false }
        if !force && session.category == .ambient { return }
        let options: AVAudioSession.SetActiveOptions = notifyOthers ? [.notifyOthersOnDeactivation] : []
        do {
            try session.setActive(false, options: options)
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        } catch {
            // Ignore errors when deactivating audio session
        }
        #endif
    }

    public static func deactivateSessionAsync(notifyOthers: Bool = true, force: Bool = false) {
        #if os(iOS)
        if !force && isRecordingActive { return }
        if force { isRecordingActive = false }
        let scheduledGen = bumpSessionGeneration()
        sessionQueue.async {
            guard currentSessionGeneration() == scheduledGen else { return }
            let session = AVAudioSession.sharedInstance()
            if !force && (isRecordingActive || session.category == .ambient) { return }
            let options: AVAudioSession.SetActiveOptions = notifyOthers ? [.notifyOthersOnDeactivation] : []
            do {
                try session.setActive(false, options: options)
                try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            } catch {
                // Ignore errors when deactivating audio session
            }
        }
        #endif
    }

    public static func configureForRecording(preferBuiltInMic: Bool = true) throws -> RouteStatus {
        #if os(iOS)
        _ = bumpSessionGeneration()
        let session = AVAudioSession.sharedInstance()
        if requiresRecordingCategoryChange(category: session.category, mode: session.mode) {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.duckOthers, .allowBluetoothHFP, .allowBluetoothA2DP]
            )
        }
        try? session.setPreferredSampleRate(48_000)
        try? session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true, options: [])
        isRecordingActive = true

        if preferBuiltInMic,
           let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
            try? session.setPreferredInput(builtInMic)
        }

        return status(for: session.currentRoute)
        #else
        return RouteStatus(hasHeadphones: false, inputName: nil, outputName: nil, warning: nil)
        #endif
    }

    public static func prepareForPlayback(destination: SpeechOutputDestination) -> RouteStatus {
        #if os(iOS)
        _ = bumpSessionGeneration()
        let session = AVAudioSession.sharedInstance()
        do {
            switch destination {
            case .speaker:
                // A warm recorder may still be in measurement mode, which suppresses
                // the built-in speaker's normal playback processing.
                let needsCategoryOrMode = session.category != .playAndRecord || session.mode != .default
                let outputs = session.currentRoute.outputs
                let alreadySpeaker = outputs.count == 1 && outputs.first?.portType == .builtInSpeaker
                if needsCategoryOrMode {
                    try session.setCategory(
                        .playAndRecord,
                        mode: .default,
                        options: [.duckOthers, .allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker]
                    )
                }
                if needsCategoryOrMode || !alreadySpeaker {
                    try session.setActive(true, options: [])
                    try session.overrideOutputAudioPort(.speaker)
                }
            case .headphonesPreferred:
                let current = status(for: session.currentRoute)
                if shouldPreserveRecordingSession(
                    category: session.category,
                    destination: destination,
                    hasHeadphones: current.hasHeadphones
                ) {
                    try session.setActive(true, options: [])
                    return current
                }
                try session.setCategory(
                    .playAndRecord,
                    mode: .spokenAudio,
                    options: [.duckOthers, .allowBluetoothHFP, .allowBluetoothA2DP, .mixWithOthers]
                )
                try session.setActive(true, options: [])
            case .systemDefault:
                try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .mixWithOthers])
                try session.setActive(true, options: [])
            }
        } catch {
            let current = status(for: session.currentRoute)
            return RouteStatus(
                hasHeadphones: current.hasHeadphones,
                inputName: current.inputName,
                outputName: current.outputName,
                warning: error.localizedDescription
            )
        }

        let current = status(for: session.currentRoute)
        if destination == .headphonesPreferred, !current.hasHeadphones {
            return RouteStatus(
                hasHeadphones: false,
                inputName: current.inputName,
                outputName: current.outputName,
                warning: "No headphones detected. Partner translation will use the system output."
            )
        }
        return current
        #else
        return RouteStatus(hasHeadphones: false, inputName: nil, outputName: nil, warning: nil)
        #endif
    }

    public static func currentRouteStatus() -> RouteStatus {
        #if os(iOS)
        return status(for: AVAudioSession.sharedInstance().currentRoute)
        #else
        return RouteStatus(hasHeadphones: false, inputName: nil, outputName: nil, warning: nil)
        #endif
    }

    public static func hasHeadphoneOutput(portType: String) -> Bool {
        [
            AVAudioSession.Port.headphones.rawValue,
            AVAudioSession.Port.bluetoothA2DP.rawValue,
            AVAudioSession.Port.bluetoothHFP.rawValue,
            AVAudioSession.Port.bluetoothLE.rawValue,
            AVAudioSession.Port.usbAudio.rawValue,
            AVAudioSession.Port.carAudio.rawValue
        ].contains(portType)
    }

    static func shouldPreserveRecordingSession(
        category: AVAudioSession.Category,
        destination: SpeechOutputDestination,
        hasHeadphones: Bool
    ) -> Bool {
        category == .playAndRecord
            && destination == .headphonesPreferred
            && hasHeadphones
    }

    static func requiresRecordingCategoryChange(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode
    ) -> Bool {
        guard category == .playAndRecord else { return true }
        return mode != .measurement && mode != .default
    }

    private static func status(for route: AVAudioSessionRouteDescription) -> RouteStatus {
        let outputs = route.outputs
        let inputs = route.inputs
        let hasHeadphones = outputs.contains { hasHeadphoneOutput(portType: $0.portType.rawValue) }
        return RouteStatus(
            hasHeadphones: hasHeadphones,
            inputName: inputs.first?.portName,
            outputName: outputs.first?.portName,
            warning: nil
        )
    }
}
