#if os(iOS)
@preconcurrency import CoreBluetooth
import Foundation

@MainActor
final class NearbyConversationBluetoothTransport: NSObject, NearbyConversationTransporting {
    private static let serviceUUID = CBUUID(string: "D33D9D5A-FF10-4D8A-9E91-31B526B57501")
    private static let channelUUID = CBUUID(string: "D33D9D5A-FF11-4D8A-9E91-31B526B57501")
    private static let maximumFrameSize = 1_048_576

    private let localName: String
    private let callbacks: NearbyConversationTransportCallbacks
    private var role: NearbyConversationRole?
    private var preferredDeviceID: String?

    private var centralManager: CBCentralManager?
    private var peripheralManager: CBPeripheralManager?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var discoveredDevices: [UUID: NearbyConversationDevice] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var connectedCentral: CBCentral?
    private var channel: CBMutableCharacteristic?
    private var remoteChannel: CBCharacteristic?

    private var incomingBuffer = Data()
    private var centralWriteQueue: [Data] = []
    private var centralWriteInFlight = false
    private var notificationQueue: [Data] = []

    init(localName: String, callbacks: NearbyConversationTransportCallbacks) {
        self.localName = String(localName.prefix(24))
        self.callbacks = callbacks
        super.init()
    }

    func start(preferredDeviceID: String?, role: NearbyConversationRole?) {
        self.preferredDeviceID = preferredDeviceID
        self.role = role
        applyConfiguration()
    }

    func updateConfiguration(preferredDeviceID: String?, role: NearbyConversationRole?) {
        self.preferredDeviceID = preferredDeviceID
        self.role = role
        centralManager?.stopScan()
        peripheralManager?.stopAdvertising()
        applyConfiguration()
    }

    func connect(to deviceID: String) {
        guard let id = UUID(uuidString: deviceID) else {
            callbacks.eventChanged(.failed(.init(code: .connectionFailed, message: "The selected Bluetooth device is invalid.")))
            return
        }
        role = .subscriber
        preferredDeviceID = deviceID
        ensureCentralManager()
        guard centralManager?.state == .poweredOn else { return }
        if let peripheral = discoveredPeripherals[id] ?? centralManager?.retrievePeripherals(withIdentifiers: [id]).first {
            connect(peripheral)
        } else {
            startScan()
        }
    }

    func send(_ envelope: NearbyConversationEnvelope) async throws {
        let payload = try JSONEncoder().encode(envelope)
        guard payload.count <= Self.maximumFrameSize else {
            throw NearbyConversationFailure(code: .sendFailed, message: "This translated turn is too large to send over Bluetooth.")
        }
        let frame = Self.frame(payload)

        switch role {
        case .subscriber:
            guard connectedPeripheral?.state == .connected, remoteChannel != nil else {
                throw NearbyConversationFailure(code: .notConnected, message: "No nearby device is connected.")
            }
            centralWriteQueue.append(contentsOf: centralChunks(for: frame))
            flushCentralWrites()
        case .publisher:
            guard connectedCentral != nil, channel != nil else {
                throw NearbyConversationFailure(code: .notConnected, message: "No nearby device is connected.")
            }
            notificationQueue.append(contentsOf: peripheralChunks(for: frame))
            flushNotifications()
        case .none:
            throw NearbyConversationFailure(code: .notConnected, message: "Create or join a Bluetooth conversation first.")
        }
    }

    func disconnectCurrent() async {
        centralManager?.stopScan()
        if let connectedPeripheral {
            centralManager?.cancelPeripheralConnection(connectedPeripheral)
        }
        peripheralManager?.stopAdvertising()
        peripheralManager?.removeAllServices()
        resetConnection()
    }

    func stop() async {
        await disconnectCurrent()
        centralManager?.delegate = nil
        peripheralManager?.delegate = nil
        centralManager = nil
        peripheralManager = nil
        discoveredPeripherals.removeAll()
        discoveredDevices.removeAll()
    }

    private func applyConfiguration() {
        switch role {
        case .publisher:
            ensurePeripheralManager()
            if peripheralManager?.state == .poweredOn { startAdvertising() }
        case .subscriber:
            ensureCentralManager()
            guard centralManager?.state == .poweredOn else { return }
            if let preferredDeviceID, let id = UUID(uuidString: preferredDeviceID),
               let restored = centralManager?.retrievePeripherals(withIdentifiers: [id]).first {
                connect(restored)
            } else {
                startScan()
            }
        case .none:
            break
        }
    }

    private func ensureCentralManager() {
        guard centralManager == nil else { return }
        centralManager = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionShowPowerAlertKey: true]
        )
    }

    private func ensurePeripheralManager() {
        guard peripheralManager == nil else { return }
        peripheralManager = CBPeripheralManager(
            delegate: self,
            queue: .main,
            options: [CBPeripheralManagerOptionShowPowerAlertKey: true]
        )
    }

    private func startAdvertising() {
        guard let peripheralManager, peripheralManager.state == .poweredOn else { return }
        peripheralManager.stopAdvertising()
        peripheralManager.removeAllServices()

        // Encryption-required GATT access lets iOS establish device trust while keeping Personal Team signing viable.
        // Source: https://developer.apple.com/documentation/corebluetooth/cbattributepermissions
        let channel = CBMutableCharacteristic(
            type: Self.channelUUID,
            properties: [.write, .notifyEncryptionRequired],
            value: nil,
            permissions: [.writeEncryptionRequired]
        )
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [channel]
        self.channel = channel
        peripheralManager.add(service)
        callbacks.eventChanged(.discovering)
    }

    private func startScan() {
        guard let centralManager, centralManager.state == .poweredOn else { return }
        callbacks.eventChanged(.discovering)
        centralManager.scanForPeripherals(withServices: [Self.serviceUUID], options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    private func connect(_ peripheral: CBPeripheral) {
        guard peripheral.state != .connected && peripheral.state != .connecting else { return }
        centralManager?.stopScan()
        connectedPeripheral = peripheral
        peripheral.delegate = self
        let device = device(for: peripheral)
        callbacks.eventChanged(.connecting(device))
        centralManager?.connect(peripheral, options: nil)
    }

    private func device(for peripheral: CBPeripheral, advertisedName: String? = nil) -> NearbyConversationDevice {
        NearbyConversationDevice(
            id: peripheral.identifier.uuidString,
            name: advertisedName ?? peripheral.name ?? "Nearby Apple device"
        )
    }

    private func markReady(_ device: NearbyConversationDevice) {
        incomingBuffer.removeAll(keepingCapacity: true)
        callbacks.eventChanged(.ready(device))
    }

    private func resetConnection() {
        connectedPeripheral = nil
        connectedCentral = nil
        remoteChannel = nil
        incomingBuffer.removeAll()
        centralWriteQueue.removeAll()
        notificationQueue.removeAll()
        centralWriteInFlight = false
    }

    private func receive(_ data: Data) {
        incomingBuffer.append(data)
        while incomingBuffer.count >= 4 {
            let length = Int(incomingBuffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
            guard length <= Self.maximumFrameSize else {
                incomingBuffer.removeAll()
                callbacks.eventChanged(.failed(.init(code: .invalidMessage, message: "The Bluetooth peer sent an invalid message.")))
                return
            }
            guard incomingBuffer.count >= 4 + length else { return }
            let payload = incomingBuffer.subdata(in: 4..<(4 + length))
            incomingBuffer.removeSubrange(0..<(4 + length))
            do {
                callbacks.envelopeReceived(try JSONDecoder().decode(NearbyConversationEnvelope.self, from: payload))
            } catch {
                callbacks.eventChanged(.failed(.init(code: .invalidMessage, message: "Unable to decode a Bluetooth conversation message.")))
            }
        }
    }

    private static func frame(_ payload: Data) -> Data {
        var length = UInt32(payload.count).bigEndian
        var framed = Data(bytes: &length, count: MemoryLayout<UInt32>.size)
        framed.append(payload)
        return framed
    }

    private func centralChunks(for data: Data) -> [Data] {
        let maximum = max(20, connectedPeripheral?.maximumWriteValueLength(for: .withResponse) ?? 20)
        return stride(from: 0, to: data.count, by: maximum).map {
            data.subdata(in: $0..<min($0 + maximum, data.count))
        }
    }

    private func peripheralChunks(for data: Data) -> [Data] {
        let maximum = max(20, connectedCentral?.maximumUpdateValueLength ?? 20)
        return stride(from: 0, to: data.count, by: maximum).map {
            data.subdata(in: $0..<min($0 + maximum, data.count))
        }
    }

    private func flushCentralWrites() {
        guard !centralWriteInFlight, let peripheral = connectedPeripheral, let remoteChannel, !centralWriteQueue.isEmpty else { return }
        centralWriteInFlight = true
        peripheral.writeValue(centralWriteQueue.removeFirst(), for: remoteChannel, type: .withResponse)
    }

    private func flushNotifications() {
        guard let peripheralManager, let channel, let central = connectedCentral else { return }
        while let next = notificationQueue.first {
            guard peripheralManager.updateValue(next, for: channel, onSubscribedCentrals: [central]) else { return }
            notificationQueue.removeFirst()
        }
    }

    private func reportManagerState(_ state: CBManagerState) {
        switch state {
        case .poweredOff:
            callbacks.eventChanged(.failed(.init(code: .unavailable, message: "Turn on Bluetooth to connect nearby devices.")))
        case .unauthorized:
            callbacks.eventChanged(.failed(.init(code: .unavailable, message: "Allow Bluetooth access in Settings to use Nearby Conversation.", isRecoverable: false)))
        case .unsupported:
            callbacks.eventChanged(.failed(.init(code: .unavailable, message: "This device does not support Bluetooth Low Energy.", isRecoverable: false)))
        default:
            break
        }
    }
}

extension NearbyConversationBluetoothTransport: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { applyConfiguration() } else { reportManagerState(central.state) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let device = device(for: peripheral, advertisedName: advertisedName)
        discoveredPeripherals[peripheral.identifier] = peripheral
        discoveredDevices[peripheral.identifier] = device
        callbacks.pairedDevicesChanged(discoveredDevices.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        if preferredDeviceID == device.id { connect(peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.delegate = self
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        callbacks.eventChanged(.failed(.init(code: .connectionFailed, message: error?.localizedDescription ?? "Unable to connect to the nearby device.")))
        resetConnection()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        let device = device(for: peripheral)
        callbacks.eventChanged(.disconnected(device))
        resetConnection()
    }
}

extension NearbyConversationBluetoothTransport: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            callbacks.eventChanged(.failed(.init(code: .connectionFailed, message: error?.localizedDescription ?? "Bluetooth conversation service was not found.")))
            return
        }
        peripheral.discoverCharacteristics([Self.channelUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil, let channel = service.characteristics?.first(where: { $0.uuid == Self.channelUUID }) else {
            callbacks.eventChanged(.failed(.init(code: .connectionFailed, message: error?.localizedDescription ?? "Bluetooth conversation channel was not found.")))
            return
        }
        remoteChannel = channel
        peripheral.setNotifyValue(true, for: channel)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            callbacks.eventChanged(.failed(.init(code: .connectionFailed, message: "Unable to secure the Bluetooth channel: \(error.localizedDescription)")))
        } else if characteristic.isNotifying {
            markReady(device(for: peripheral))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            callbacks.eventChanged(.failed(.init(code: .connectionLost, message: error.localizedDescription)))
        } else if let value = characteristic.value {
            receive(value)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        centralWriteInFlight = false
        if let error {
            centralWriteQueue.removeAll()
            callbacks.eventChanged(.failed(.init(code: .sendFailed, message: error.localizedDescription)))
        } else {
            flushCentralWrites()
        }
    }
}

extension NearbyConversationBluetoothTransport: @preconcurrency CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state == .poweredOn { applyConfiguration() } else { reportManagerState(peripheral.state) }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            callbacks.eventChanged(.failed(.init(code: .connectionFailed, message: "Unable to create the Bluetooth conversation: \(error.localizedDescription)")))
            return
        }
        peripheral.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
            CBAdvertisementDataLocalNameKey: localName
        ])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error {
            callbacks.eventChanged(.failed(.init(code: .connectionFailed, message: "Unable to advertise this device: \(error.localizedDescription)")))
        } else {
            callbacks.eventChanged(.discovering)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard connectedCentral == nil || connectedCentral?.identifier == central.identifier else {
            callbacks.eventChanged(.failed(.init(code: .peerBusy, message: "This device is already in another conversation.")))
            return
        }
        connectedCentral = central
        let device = NearbyConversationDevice(id: central.identifier.uuidString, name: "Nearby Apple device")
        callbacks.pairedDevicesChanged([device])
        markReady(device)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        let device = NearbyConversationDevice(id: central.identifier.uuidString, name: "Nearby Apple device")
        callbacks.eventChanged(.disconnected(device))
        resetConnection()
        if role == .publisher { startAdvertising() }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            guard request.characteristic.uuid == Self.channelUUID, let value = request.value else {
                peripheral.respond(to: request, withResult: .requestNotSupported)
                continue
            }
            receive(value)
            peripheral.respond(to: request, withResult: .success)
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        flushNotifications()
    }
}
#endif
