import CoreBluetooth
import Foundation

/// An optional notification channel owned by a single authenticated direct Wi-Fi session.
final class BluetoothMotionPeripheral: NSObject, CBPeripheralManagerDelegate {
    let serviceID: UUID
    private let key: BluetoothAssistKey
    private let statusChanged: (String) -> Void
    private var manager: CBPeripheralManager?
    private var characteristic: CBMutableCharacteristic?
    private var central: CBCentral?
    private var usedChallenges = Set<UUID>()
    private var proof: Data?
    private var frames: [Data] = []
    private var blocked = false
    private var retry: DispatchWorkItem?

    var hasAuthenticatedSubscriber: Bool { central != nil }

    init(serviceID: UUID, key: BluetoothAssistKey, statusChanged: @escaping (String) -> Void) {
        self.serviceID = serviceID
        self.key = key
        self.statusChanged = statusChanged
    }

    func start() {
        guard manager == nil else { return }
        manager = CBPeripheralManager(delegate: self, queue: .main)
    }

    func stop() {
        retry?.cancel()
        retry = nil
        if let manager {
            manager.delegate = nil
            if manager.state == .poweredOn {
                manager.stopAdvertising()
                manager.removeAllServices()
            }
        }
        manager = nil
        characteristic = nil
        clearSubscriber()
    }

    func send(sequence: UInt64, dx: Double, dy: Double) {
        guard central != nil, let frame = key.seal(sequence: sequence, dx: dx, dy: dy) else { return }
        // TLS carries all samples. Limit how much old movement the optional radio can queue.
        if frames.count == 32 { frames.removeFirst() }
        frames.append(frame)
        drain()
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        retry?.cancel()
        retry = nil
        clearSubscriber()
        characteristic = nil
        switch peripheral.state {
        case .poweredOn:
            publish(on: peripheral)
        case .poweredOff:
            statusChanged("Bluetooth is off on the Duo.")
        case .unauthorized:
            statusChanged("In Settings, allow Bluetooth for iPhone Duo MacBook Controller to assist pointer movement.")
        case .unsupported:
            statusChanged("Bluetooth assistance is unavailable on this device.")
        default:
            statusChanged("Waiting for Bluetooth…")
        }
    }

    private func publish(on peripheral: CBPeripheralManager) {
        let item = CBMutableCharacteristic(type: CBUUID(nsuuid: BluetoothAssistKey.characteristicUUID),
                                           properties: [.write, .notify], value: nil, permissions: [.writeable])
        let service = CBMutableService(type: CBUUID(nsuuid: serviceID), primary: true)
        service.characteristics = [item]
        characteristic = item
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager else { return }
        if error != nil {
            characteristic = nil
            retryAfterFailure()
        } else {
            advertise()
        }
    }

    private func advertise() {
        guard let manager, manager.state == .poweredOn, central == nil else { return }
        statusChanged("Waiting for the Mac’s Bluetooth connection…")
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [CBUUID(nsuuid: serviceID)]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager, error != nil else { return }
        retryAfterFailure()
    }

    private func retryAfterFailure() {
        statusChanged("Bluetooth is unavailable. Retrying…")
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let manager, manager.state == .poweredOn, central == nil else { return }
            if characteristic == nil { publish(on: manager) } else { advertise() }
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        guard peripheral === manager, requests.count == 1, first.characteristic.uuid == characteristic?.uuid,
              first.characteristic.service?.uuid == CBUUID(nsuuid: serviceID),
              first.offset == 0, let value = first.value,
              let challenge = key.centralChallenge(value), !usedChallenges.contains(challenge),
              central == nil || central?.identifier == first.central.identifier,
              first.central.maximumUpdateValueLength >= BluetoothAssistKey.frameSize,
              characteristic?.subscribedCentrals?.contains(where: { $0.identifier == first.central.identifier }) == true else {
            peripheral.respond(to: first, withResult: .insufficientAuthorization)
            return
        }
        usedChallenges.insert(challenge)
        clearSubscriber()
        central = first.central
        proof = key.peripheralProof(challenge)
        peripheral.stopAdvertising()
        peripheral.setDesiredConnectionLatency(.low, for: first.central)
        peripheral.respond(to: first, withResult: .success)
        statusChanged("Verifying the Bluetooth link…")
        drain()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard peripheral === manager, self.central?.identifier == central.identifier else { return }
        clearSubscriber()
        advertise()
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        blocked = false
        drain()
    }

    private func drain() {
        guard !blocked, let manager, let characteristic, let central else { return }
        if let proof {
            guard manager.updateValue(proof, for: characteristic, onSubscribedCentrals: [central]) else {
                blocked = true
                return
            }
            self.proof = nil
        }
        while let first = frames.first {
            guard manager.updateValue(first, for: characteristic, onSubscribedCentrals: [central]) else {
                blocked = true
                return
            }
            frames.removeFirst()
        }
    }

    private func clearSubscriber() {
        central = nil
        proof = nil
        blocked = false
        frames.removeAll()
    }
}
