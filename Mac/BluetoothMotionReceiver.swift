import CoreBluetooth
import Foundation

/// One Bluetooth subscription for the lifetime of an authenticated direct Wi-Fi session.
final class BluetoothMotionReceiver: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let serviceID: CBUUID
    private let characteristicID = CBUUID(nsuuid: BluetoothAssistKey.characteristicUUID)
    private let key: BluetoothAssistKey
    private let onMotion: (UInt64, Double, Double) -> Void
    private let onReady: (Bool) -> Void
    private var manager: CBCentralManager!
    private var peer: CBPeripheral?
    private var characteristic: CBCharacteristic?
    private var challenge: UUID?
    private var retry: DispatchWorkItem?
    private var timeout: DispatchWorkItem?
    private var ready = false
    private var stopped = false

    init(service: UUID, key: BluetoothAssistKey, onReady: @escaping (Bool) -> Void,
         onMotion: @escaping (UInt64, Double, Double) -> Void) {
        serviceID = CBUUID(nsuuid: service)
        self.key = key
        self.onReady = onReady
        self.onMotion = onMotion
        super.init()
        manager = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    func stop() {
        stopped = true
        retry?.cancel()
        manager.delegate = nil
        if manager.state == .poweredOn { manager.stopScan() }
        clearPeer(cancelConnection: true)
    }

    private func scan() {
        guard !stopped, manager.state == .poweredOn, peer == nil else { return }
        manager.scanForPeripherals(withServices: [serviceID])
    }

    private func clearPeer(cancelConnection: Bool) {
        timeout?.cancel()
        timeout = nil
        let old = peer
        peer = nil
        characteristic = nil
        challenge = nil
        old?.delegate = nil
        if cancelConnection, let old, manager.state == .poweredOn {
            manager.cancelPeripheralConnection(old)
        }
        if ready {
            ready = false
            onReady(false)
        }
    }

    private func reconnect(_ peripheral: CBPeripheral, cancelConnection: Bool = true) {
        guard !stopped, peer === peripheral else { return }
        clearPeer(cancelConnection: cancelConnection)
        retry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.scan() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        retry?.cancel()
        if central.state == .poweredOn { scan() }
        else { clearPeer(cancelConnection: false) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard peer == nil, !stopped else { return }
        central.stopScan()
        peer = peripheral
        peripheral.delegate = self
        let work = DispatchWorkItem { [weak self, weak peripheral] in
            if let peripheral { self?.reconnect(peripheral) }
        }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peer === peripheral else { return }
        peripheral.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        reconnect(peripheral, cancelConnection: false)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        reconnect(peripheral, cancelConnection: false)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        if invalidatedServices.contains(where: { $0.uuid == serviceID }) { reconnect(peripheral) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peer === peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            reconnect(peripheral)
            return
        }
        peripheral.discoverCharacteristics([characteristicID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peer === peripheral else { return }
        guard error == nil, let item = service.characteristics?.first(where: { $0.uuid == characteristicID }),
              item.properties.contains([.notify, .write]) else {
            reconnect(peripheral)
            return
        }
        characteristic = item
        peripheral.setNotifyValue(true, for: item)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor item: CBCharacteristic,
                    error: Error?) {
        guard peer === peripheral, characteristic === item else { return }
        guard error == nil, item.isNotifying else { reconnect(peripheral); return }
        let nonce = UUID()
        let proof = key.centralProof(nonce)
        guard peripheral.maximumWriteValueLength(for: .withResponse) >= proof.count else {
            reconnect(peripheral)
            return
        }
        challenge = nonce
        peripheral.writeValue(proof, for: item, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor item: CBCharacteristic, error: Error?) {
        if error != nil, characteristic === item { reconnect(peripheral) }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor item: CBCharacteristic, error: Error?) {
        guard peer === peripheral, characteristic === item, error == nil, let data = item.value else { return }
        if let challenge, key.verifiesPeripheralProof(data, challenge: challenge) {
            self.challenge = nil
            timeout?.cancel()
            timeout = nil
            ready = true
            onReady(true)
        } else if ready, let frame = key.open(data) {
            onMotion(frame.sequence, frame.dx, frame.dy)
        }
    }
}
