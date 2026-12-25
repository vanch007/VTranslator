import Combine
import Foundation
#if os(iOS)
import UIKit
#endif

public enum NearbyConversationDeviceNameResolver {
    @MainActor
    public static func current(nickname: String, senderID: UUID) -> String {
        #if os(iOS)
        return resolve(
            nickname: nickname,
            systemName: UIDevice.current.name,
            modelName: UIDevice.current.localizedModel,
            senderID: senderID
        )
        #else
        return resolve(
            nickname: nickname,
            systemName: ProcessInfo.processInfo.hostName,
            modelName: "Mac",
            senderID: senderID
        )
        #endif
    }

    public static func resolve(
        nickname: String,
        systemName: String,
        modelName: String,
        senderID: UUID
    ) -> String {
        let trimmedNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNickname.isEmpty,
           trimmedNickname.caseInsensitiveCompare("VTranslator") != .orderedSame {
            return trimmedNickname
        }

        let trimmedSystemName = systemName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModelName = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName = trimmedSystemName.isEmpty
            ? (trimmedModelName.isEmpty ? "Device" : trimmedModelName)
            : trimmedSystemName
        let genericNames = ["iPhone", "iPad", "iPod touch", "Device"]
        let isGenericName = genericNames.contains(baseName) || baseName == trimmedModelName

        guard isGenericName else { return baseName }
        return "\(baseName) · \(senderID.uuidString.prefix(4))"
    }
}

public enum NearbyConversationRole: String, Codable, Sendable {
    case publisher
    case subscriber
}

public struct NearbyConversationProfile: Equatable, Sendable {
    public let senderID: UUID
    public let displayName: String
    public let localLanguage: String
    public let appVersion: String

    public init(
        senderID: UUID,
        displayName: String,
        localLanguage: String,
        appVersion: String
    ) {
        self.senderID = senderID
        self.displayName = displayName
        self.localLanguage = localLanguage
        self.appVersion = appVersion
    }
}

public struct NearbyConversationDevice: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct NearbyConversationPeer: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let deviceID: String
    public let displayName: String
    public let localLanguage: String

    public init(
        id: UUID,
        deviceID: String,
        displayName: String,
        localLanguage: String
    ) {
        self.id = id
        self.deviceID = deviceID
        self.displayName = displayName
        self.localLanguage = localLanguage
    }
}

public struct NearbyConversationFailure: Equatable, Sendable, Error {
    public enum Code: String, Codable, Sendable {
        case unavailable
        case pairingRequired
        case connectionFailed
        case connectionLost
        case notConnected
        case protocolMismatch
        case languageMismatch
        case peerBusy
        case sendFailed
        case deliveryTimeout
        case invalidMessage
    }

    public let code: Code
    public let message: String
    public let isRecoverable: Bool

    public init(code: Code, message: String, isRecoverable: Bool = true) {
        self.code = code
        self.message = message
        self.isRecoverable = isRecoverable
    }
}

extension NearbyConversationFailure: LocalizedError {
    public var errorDescription: String? { message }
}

public enum NearbyConversationConnectionState: Equatable, Sendable {
    case unsupported
    case disconnected
    case discovering
    case awaitingConfirmation
    case connecting
    case connected(NearbyConversationPeer)
    case reconnecting(NearbyConversationDevice, attempt: Int)
    case failed(NearbyConversationFailure)
}

extension NearbyConversationService {
    func startBluetoothTransport() {
        let callbacks = NearbyConversationTransportCallbacks(
            pairedDevicesChanged: { [weak self] devices in
                Task { @MainActor in self?.handleAvailableDevices(devices) }
            },
            eventChanged: { [weak self] event in
                Task { @MainActor in self?.handleTransportEvent(event) }
            },
            envelopeReceived: { [weak self] envelope in
                Task { @MainActor in self?.handle(envelope) }
            }
        )
        let transport = NearbyConversationBluetoothTransport(
            localName: profile?.displayName ?? NearbyConversationDeviceNameResolver.current(nickname: "", senderID: senderID),
            callbacks: callbacks
        )
        self.transport = transport
        transport.start(
            preferredDeviceID: defaults.string(forKey: preferredDeviceIDKey),
            role: role
        )
    }

    func configureBluetoothRole() {
        guard let transport = transport as? NearbyConversationBluetoothTransport else { return }
        transport.updateConfiguration(
            preferredDeviceID: defaults.string(forKey: preferredDeviceIDKey),
            role: role
        )
    }

    public func startHosting() {
        defaults.removeObject(forKey: preferredDeviceIDKey)
        defaults.set(NearbyConversationRole.publisher.rawValue, forKey: roleKey)
        preferredDevice = nil
        lastError = nil
        state = .discovering
        configureBluetoothRole()
    }

    public func startScanning() {
        defaults.set(NearbyConversationRole.subscriber.rawValue, forKey: roleKey)
        lastError = nil
        state = .discovering
        configureBluetoothRole()
    }

    public func connect(to device: NearbyConversationDevice) {
        defaults.set(device.id, forKey: preferredDeviceIDKey)
        defaults.set(NearbyConversationRole.subscriber.rawValue, forKey: roleKey)
        preferredDevice = device
        state = .connecting
        guard let transport = transport as? NearbyConversationBluetoothTransport else { return }
        transport.connect(to: device.id)
    }
}

public enum NearbyConversationDeliveryState: String, Codable, Equatable, Sendable {
    case processing
    case sending
    case delivered
    case failed
}

public enum NearbyConversationEnvelopeType: String, Codable, Sendable {
    case hello
    case utterance
    case acknowledgement
    case ping
    case pong
    case goodbye
    case error
}

public struct NearbyConversationHello: Codable, Equatable, Sendable {
    public let appVersion: String
    public let displayName: String
    public let localLanguage: String

    public init(appVersion: String, displayName: String, localLanguage: String) {
        self.appVersion = appVersion
        self.displayName = displayName
        self.localLanguage = localLanguage
    }
}

public struct NearbyConversationUtterance: Codable, Equatable, Sendable {
    public let originalText: String
    public let translatedText: String
    public let sourceLanguage: String
    public let targetLanguage: String
    public let isFinal: Bool

    public init(
        originalText: String,
        translatedText: String,
        sourceLanguage: String,
        targetLanguage: String,
        isFinal: Bool = true
    ) {
        self.originalText = originalText
        self.translatedText = translatedText
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.isFinal = isFinal
    }
}

public struct NearbyConversationAcknowledgement: Codable, Equatable, Sendable {
    public let messageID: UUID
    public let accepted: Bool
    public let reason: String?

    public init(messageID: UUID, accepted: Bool, reason: String? = nil) {
        self.messageID = messageID
        self.accepted = accepted
        self.reason = reason
    }
}

public struct NearbyConversationEnvelope: Codable, Equatable, Sendable, Identifiable {
    public static let currentProtocolVersion = 3

    public let protocolVersion: Int
    public let sessionID: UUID
    public let id: UUID
    public let senderID: UUID
    public let sequence: UInt64
    public let type: NearbyConversationEnvelopeType
    public let timestamp: Date
    public let hello: NearbyConversationHello?
    public let utterance: NearbyConversationUtterance?
    public let acknowledgement: NearbyConversationAcknowledgement?
    public let errorCode: NearbyConversationFailure.Code?
    public let errorMessage: String?

    public init(
        protocolVersion: Int = NearbyConversationEnvelope.currentProtocolVersion,
        sessionID: UUID,
        id: UUID = UUID(),
        senderID: UUID,
        sequence: UInt64,
        type: NearbyConversationEnvelopeType,
        timestamp: Date = Date(),
        hello: NearbyConversationHello? = nil,
        utterance: NearbyConversationUtterance? = nil,
        acknowledgement: NearbyConversationAcknowledgement? = nil,
        errorCode: NearbyConversationFailure.Code? = nil,
        errorMessage: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.sessionID = sessionID
        self.id = id
        self.senderID = senderID
        self.sequence = sequence
        self.type = type
        self.timestamp = timestamp
        self.hello = hello
        self.utterance = utterance
        self.acknowledgement = acknowledgement
        self.errorCode = errorCode
        self.errorMessage = errorMessage
    }
}

public struct NearbyConversationDeduplicator: Sendable {
    private let capacity: Int
    private var ids: Set<UUID> = []
    private var order: [UUID] = []

    public init(capacity: Int = 128) {
        self.capacity = max(1, capacity)
    }

    public mutating func insert(_ id: UUID) -> Bool {
        guard !ids.contains(id) else { return false }
        ids.insert(id)
        order.append(id)
        if order.count > capacity {
            ids.remove(order.removeFirst())
        }
        return true
    }
}

protocol NearbyConversationTransporting: AnyObject {
    func stop() async
    func disconnectCurrent() async
    func send(_ envelope: NearbyConversationEnvelope) async throws
}

enum NearbyConversationTransportEvent: Sendable {
    case discovering
    case connecting(NearbyConversationDevice)
    case ready(NearbyConversationDevice)
    case disconnected(NearbyConversationDevice?)
    case failed(NearbyConversationFailure)
}

struct NearbyConversationTransportCallbacks: Sendable {
    let pairedDevicesChanged: @Sendable ([NearbyConversationDevice]) -> Void
    let eventChanged: @Sendable (NearbyConversationTransportEvent) -> Void
    let envelopeReceived: @Sendable (NearbyConversationEnvelope) -> Void
}

@MainActor
public final class NearbyConversationService: ObservableObject {
    @Published public private(set) var state: NearbyConversationConnectionState = .disconnected
    @Published public private(set) var pairedDevices: [NearbyConversationDevice] = []
    @Published public private(set) var preferredDevice: NearbyConversationDevice?
    @Published public private(set) var lastError: NearbyConversationFailure?

    public var onUtteranceReceived: ((NearbyConversationEnvelope, NearbyConversationUtterance) -> Void)?
    public var onDeliveryChanged: ((UUID, NearbyConversationDeliveryState, String?) -> Void)?

    private let defaults: UserDefaults
    private let senderIDKey: String
    private let preferredDeviceIDKey: String
    private let roleKey: String
    private var profile: NearbyConversationProfile?
    private var transport: (any NearbyConversationTransporting)?
    private var sessionID = UUID()
    private var nextSequence: UInt64 = 0
    private var deduplicator = NearbyConversationDeduplicator()
    private var pendingAcknowledgements: [UUID: Task<Void, Never>] = [:]
    private var transportDevice: NearbyConversationDevice?
    private var reconnectAttempt = 0

    public init(
        defaults: UserDefaults = .standard,
        senderIDKey: String = "VTranslator.NearbyConversation.SenderID.v2",
        preferredDeviceIDKey: String = "VTranslator.NearbyConversation.PreferredDeviceID.v2",
        roleKey: String = "VTranslator.NearbyConversation.Role.v2"
    ) {
        self.defaults = defaults
        self.senderIDKey = senderIDKey
        self.preferredDeviceIDKey = preferredDeviceIDKey
        self.roleKey = roleKey
    }

    public var senderID: UUID {
        if let stored = defaults.string(forKey: senderIDKey), let id = UUID(uuidString: stored) {
            return id
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: senderIDKey)
        return id
    }

    public var role: NearbyConversationRole? {
        guard let rawValue = defaults.string(forKey: roleKey) else { return nil }
        return NearbyConversationRole(rawValue: rawValue)
    }

    public func start(settings: AppSettingsSnapshot) {
        let displayName = NearbyConversationDeviceNameResolver.current(
            nickname: settings.nickname,
            senderID: senderID
        )
        profile = NearbyConversationProfile(
            senderID: senderID,
            displayName: displayName,
            localLanguage: settings.primaryLanguageCode,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        )

        guard transport == nil else {
            reconnect()
            return
        }

        startBluetoothTransport()
    }

    public func updateProfile(settings: AppSettingsSnapshot) {
        guard profile != nil else {
            start(settings: settings)
            return
        }
        let displayName = NearbyConversationDeviceNameResolver.current(
            nickname: settings.nickname,
            senderID: senderID
        )
        let updatedProfile = NearbyConversationProfile(
            senderID: senderID,
            displayName: displayName,
            localLanguage: settings.primaryLanguageCode,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        )
        let didChange = profile != updatedProfile
        profile = updatedProfile
        if didChange, case .connected = state {
            sendHello()
        }
    }

    public func stop() {
        pendingAcknowledgements.values.forEach { $0.cancel() }
        pendingAcknowledgements.removeAll()
        let current = transport
        transport = nil
        Task { await current?.stop() }
        state = .disconnected
        transportDevice = nil
    }

    public func disconnect() {
        let current = transport
        Task { await current?.disconnectCurrent() }
        state = .disconnected
        transportDevice = nil
    }

    public func reconnect() {
        guard let preferredDevice else {
            state = .disconnected
            return
        }
        reconnectAttempt += 1
        state = .reconnecting(preferredDevice, attempt: reconnectAttempt)
        configureBluetoothRole()
    }

    public func forgetPreferredDevice() {
        disconnect()
        defaults.removeObject(forKey: preferredDeviceIDKey)
        defaults.removeObject(forKey: roleKey)
        preferredDevice = nil
        state = .disconnected
    }

    public func sendUtterance(
        id: UUID,
        originalText: String,
        translatedText: String,
        sourceLanguage: String,
        targetLanguage: String
    ) async throws {
        guard case .connected = state else {
            throw NearbyConversationFailure(code: .notConnected, message: "Connect the other device before sending.")
        }
        guard let profile else {
            throw NearbyConversationFailure(code: .notConnected, message: "Conversation profile is unavailable.")
        }

        let envelope = makeEnvelope(
            id: id,
            type: .utterance,
            senderID: profile.senderID,
            utterance: NearbyConversationUtterance(
                originalText: originalText,
                translatedText: translatedText,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage
            )
        )
        onDeliveryChanged?(id, .sending, nil)
        do {
            try await transport?.send(envelope)
            scheduleAcknowledgementTimeout(for: id)
        } catch {
            onDeliveryChanged?(id, .failed, error.localizedDescription)
            throw error
        }
    }

    public func retry(_ envelope: NearbyConversationEnvelope) async throws {
        guard case .connected = state else {
            throw NearbyConversationFailure(code: .notConnected, message: "Reconnect before retrying.")
        }
        onDeliveryChanged?(envelope.id, .sending, nil)
        try await transport?.send(envelope)
        scheduleAcknowledgementTimeout(for: envelope.id)
    }

    private func makeEnvelope(
        id: UUID = UUID(),
        type: NearbyConversationEnvelopeType,
        senderID: UUID,
        hello: NearbyConversationHello? = nil,
        utterance: NearbyConversationUtterance? = nil,
        acknowledgement: NearbyConversationAcknowledgement? = nil,
        errorCode: NearbyConversationFailure.Code? = nil,
        errorMessage: String? = nil
    ) -> NearbyConversationEnvelope {
        defer { nextSequence &+= 1 }
        return NearbyConversationEnvelope(
            sessionID: sessionID,
            id: id,
            senderID: senderID,
            sequence: nextSequence,
            type: type,
            hello: hello,
            utterance: utterance,
            acknowledgement: acknowledgement,
            errorCode: errorCode,
            errorMessage: errorMessage
        )
    }

    private func scheduleAcknowledgementTimeout(for id: UUID) {
        pendingAcknowledgements[id]?.cancel()
        pendingAcknowledgements[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.pendingAcknowledgements.removeValue(forKey: id)
                self?.onDeliveryChanged?(id, .failed, "The other iPhone did not confirm delivery.")
            }
        }
    }

    private func handle(_ envelope: NearbyConversationEnvelope) {
        guard envelope.protocolVersion == NearbyConversationEnvelope.currentProtocolVersion else {
            fail(
                NearbyConversationFailure(
                    code: .protocolMismatch,
                    message: "The other device is using an incompatible VTranslator version.",
                    isRecoverable: false
                )
            )
            sendError(.protocolMismatch, "Update VTranslator on both devices.")
            return
        }

        switch envelope.type {
        case .hello:
            handleHello(envelope)
        case .utterance:
            handleUtterance(envelope)
        case .acknowledgement:
            guard let acknowledgement = envelope.acknowledgement else { return }
            pendingAcknowledgements.removeValue(forKey: acknowledgement.messageID)?.cancel()
            onDeliveryChanged?(
                acknowledgement.messageID,
                acknowledgement.accepted ? .delivered : .failed,
                acknowledgement.reason
            )
        case .ping:
            sendControl(.pong)
        case .pong:
            break
        case .goodbye:
            state = .disconnected
            transportDevice = nil
        case .error:
            fail(
                NearbyConversationFailure(
                    code: envelope.errorCode ?? .invalidMessage,
                    message: envelope.errorMessage ?? "The other iPhone reported a conversation error."
                )
            )
        }
    }

    private func handleHello(_ envelope: NearbyConversationEnvelope) {
        guard let hello = envelope.hello, profile != nil else {
            sendAcknowledgement(for: envelope.id, accepted: false, reason: "Missing hello profile")
            return
        }
        guard !hello.localLanguage.isEmpty else {
            sendAcknowledgement(for: envelope.id, accepted: false, reason: "Missing local language")
            return
        }

        let device = transportDevice ?? preferredDevice ?? NearbyConversationDevice(id: "unknown", name: hello.displayName)
        let peer = NearbyConversationPeer(
            id: envelope.senderID,
            deviceID: device.id,
            displayName: hello.displayName,
            localLanguage: hello.localLanguage
        )
        reconnectAttempt = 0
        lastError = nil
        state = .connected(peer)
    }

    private func handleUtterance(_ envelope: NearbyConversationEnvelope) {
        guard let utterance = envelope.utterance, let profile else {
            sendAcknowledgement(for: envelope.id, accepted: false, reason: "Missing utterance")
            return
        }
        guard utterance.targetLanguage == profile.localLanguage else {
            sendAcknowledgement(for: envelope.id, accepted: false, reason: "Utterance target does not match this device language")
            return
        }
        guard deduplicator.insert(envelope.id) else {
            sendAcknowledgement(for: envelope.id, accepted: true)
            return
        }
        sendAcknowledgement(for: envelope.id, accepted: true)
        onUtteranceReceived?(envelope, utterance)
    }

    private func sendHello() {
        guard let profile else { return }
        let envelope = makeEnvelope(
            type: .hello,
            senderID: profile.senderID,
            hello: NearbyConversationHello(
                appVersion: profile.appVersion,
                displayName: profile.displayName,
                localLanguage: profile.localLanguage
            )
        )
        Task { [weak self] in try? await self?.transport?.send(envelope) }
    }

    private func sendAcknowledgement(for messageID: UUID, accepted: Bool, reason: String? = nil) {
        guard let profile else { return }
        let envelope = makeEnvelope(
            type: .acknowledgement,
            senderID: profile.senderID,
            acknowledgement: NearbyConversationAcknowledgement(
                messageID: messageID,
                accepted: accepted,
                reason: reason
            )
        )
        Task { [weak self] in try? await self?.transport?.send(envelope) }
    }

    private func sendControl(_ type: NearbyConversationEnvelopeType) {
        guard let profile else { return }
        let envelope = makeEnvelope(type: type, senderID: profile.senderID)
        Task { [weak self] in try? await self?.transport?.send(envelope) }
    }

    private func sendError(_ code: NearbyConversationFailure.Code, _ message: String) {
        guard let profile else { return }
        let envelope = makeEnvelope(
            type: .error,
            senderID: profile.senderID,
            errorCode: code,
            errorMessage: message
        )
        Task { [weak self] in try? await self?.transport?.send(envelope) }
    }

    private func fail(_ failure: NearbyConversationFailure) {
        lastError = failure
        state = .failed(failure)
    }

    private func handleTransportEvent(_ event: NearbyConversationTransportEvent) {
        switch event {
        case .discovering:
            if preferredDevice != nil { state = .discovering }
        case .connecting(let device):
            transportDevice = device
            state = .connecting
        case .ready(let device):
            transportDevice = device
            state = .connecting
            sendHello()
        case .disconnected(let device):
            transportDevice = nil
            if let device = device ?? preferredDevice {
                reconnectAttempt += 1
                state = .reconnecting(device, attempt: reconnectAttempt)
            } else {
                state = .disconnected
            }
        case .failed(let failure):
            fail(failure)
        }
    }

    private func handleAvailableDevices(_ devices: [NearbyConversationDevice]) {
        pairedDevices = devices
        let storedID = defaults.string(forKey: preferredDeviceIDKey)
        if let storedID, let stored = devices.first(where: { $0.id == storedID }) {
            preferredDevice = stored
        }
    }
}
