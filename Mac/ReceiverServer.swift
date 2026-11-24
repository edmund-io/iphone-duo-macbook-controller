import Foundation
import Network

final class ReceiverServer {
    var onMessage: (WireMessage) -> Void = { _ in }
    var onConnectionChange: (Bool) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }
    private(set) var pairingKey = ""
    private(set) var directEnabled = false
    var usesDirectWiFi: Bool { activeService == .direct }
    var activeInterface: NWInterface? { active?.activeInterface }

    private enum Service { case standard, direct }
    private var listeners: [Service: NWListener] = [:]
    private var retries: [Service: DispatchWorkItem] = [:]
    private var active: PeerChannel?
    private var activeService: Service?
    private var pending: [UUID: PeerChannel] = [:]
    private var running = false

    private var ordered: OrderedControls?
    private var bluetooth: BluetoothMotionReceiver?
    private var bluetoothService: UUID?
    private var bluetoothReady = false

    func start() {
        guard !running else { return }
        running = true
        do {
            let key: Data
            if let saved = try PairingStore.read() {
                guard saved.count == DuoNetwork.keyLength else {
                    running = false
                    onStatus("Saved key is unreadable. Choose Forget pairing to reset it.")
                    return
                }
                key = saved
            } else {
                key = try DuoNetwork.newKey()
                try PairingStore.save(key)
            }
            pairingKey = DuoNetwork.displayKey(key)
            listen(.standard, key: key)
            if directEnabled { listen(.direct, key: key) }
        } catch {
            running = false
            onStatus("Could not access pairing key: \(error.localizedDescription)")
        }
    }

    func setDirectEnabled(_ enabled: Bool) {
        guard enabled != directEnabled else { return }
        directEnabled = enabled
        if enabled {
            if running, let key = DuoNetwork.decodeKey(pairingKey) { listen(.direct, key: key) }
        } else {
            stopListener(.direct)
            if activeService == .direct { active?.close() }
        }
    }

    func stop() {
        running = false
        stopListener(.standard)
        stopListener(.direct)
        let handshakes = pending.values
        pending.removeAll()
        for channel in handshakes { channel.close() }
        active?.close()
    }

    private func stopListener(_ service: Service) {
        retries.removeValue(forKey: service)?.cancel()
        listeners.removeValue(forKey: service)?.cancel()
    }

    func forget() {
        stop()
        pairingKey = ""
        do {
            try PairingStore.remove()
            start()
        } catch {
            onStatus("Could not forget pairing: \(error.localizedDescription)")
        }
    }

    func send(_ message: WireMessage) { active?.send(message) }

    private var advertisedName: String {
        String(decoding: (Host.current().localizedName ?? "Duo Mac").utf8.prefix(60), as: UTF8.self)
    }

    private func listen(_ service: Service, key: Data) {
        guard running, listeners[service] == nil, service == .standard || directEnabled else { return }
        do {
            let parameters = DuoNetwork.parameters(key: key)
            if service == .direct { parameters.includePeerToPeer = true }
            let server = try NWListener(using: parameters)
            listeners[service] = server
            let type = service == .direct ? DuoNetwork.directServiceType : DuoNetwork.serviceType
            server.service = NWListener.Service(name: advertisedName, type: type)
            server.newConnectionHandler = { [weak self, weak server] connection in
                guard let self, let server, listeners[service] === server else { connection.cancel(); return }
                accept(connection, service: service)
            }
            server.stateUpdateHandler = { [weak self, weak server] state in
                guard let self, let server, listeners[service] === server else { return }
                switch state {
                case .ready:
                    if active == nil { onStatus("Ready to pair or reconnect") }
                case .waiting(let error):
                    if active == nil { onStatus("Waiting for the local network: \(error.localizedDescription)") }
                case .failed(let error):
                    stopListener(service)
                    retryListening(service, key: key, error: error)
                default: break
                }
            }
            server.start(queue: .main)
        } catch {
            retryListening(service, key: key, error: error)
        }
    }

    private func retryListening(_ service: Service, key: Data, error: Error) {
        guard running else { return }
        if active == nil { onStatus("Local network unavailable: \(error.localizedDescription). Retrying…") }
        let item = DispatchWorkItem { [weak self] in self?.listen(service, key: key) }
        retries[service] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    func accept(_ connection: NWConnection) { accept(connection, service: .standard) }

    private func accept(_ connection: NWConnection, service: Service) {
        guard pending.count < 4 else { connection.cancel(); return }
        let id = UUID()
        let channel = PeerChannel(connection, coalesceReceivedMotion: true)
        pending[id] = channel
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel, pending.removeValue(forKey: id) != nil else { return }
            if service == .direct, !directEnabled || !DuoNetwork.isDirectPath(connection.currentPath) {
                channel.close()
                return
            }
            // Only an authenticated primary takes ownership, including a new USB connection.
            active?.close()
            active = channel
            activeService = service
            connectedStatus()
            onConnectionChange(true)
        }
        channel.onWireMessage = { [weak self, weak channel] message in
            guard let self, let channel, active === channel else { return }
            receive(message, from: channel)
        }
        channel.onMessage = { [weak self, weak channel] message in
            guard let self, let channel, active === channel else { return }
            onMessage(message)
        }
        channel.onClose = { [weak self, weak channel] _ in
            guard let self else { return }
            pending.removeValue(forKey: id)
            if let channel, active === channel {
                active = nil
                activeService = nil
                ordered = nil
                bluetoothService = nil
                bluetoothReady = false
                bluetooth?.stop()
                bluetooth = nil
                onConnectionChange(false)
                if running { onStatus("Ready to reconnect") }
            }
        }
        channel.start()
    }

    private func receive(_ message: WireMessage, from channel: PeerChannel) {
        switch message {
        case .startBluetoothAssist:
            guard activeService == .direct else { channel.close(); return }
            if ordered == nil { startBluetooth(on: channel) }
        case let .numberedControl(sequence, control):
            do {
                guard let actions = try ordered?.receivePrimary(sequence: sequence, control: control) else {
                    channel.close()
                    return
                }
                for action in actions { channel.deliverReceived(action.message) }
            } catch {
                channel.close()
            }
        case .input, .media, .listShortcuts, .runShortcut:
            guard ordered == nil else { channel.close(); return }
            channel.deliverReceived(message)
        default:
            channel.deliverReceived(message)
        }
    }

    private func startBluetooth(on channel: PeerChannel) {
        ordered = OrderedControls()
        let service = UUID()
        let key = BluetoothAssistKey()
        bluetoothService = service
        bluetooth = BluetoothMotionReceiver(service: service, key: key, onReady: { [weak self, weak channel] ready in
            guard let self, let channel, active === channel, bluetoothService == service else { return }
            bluetoothReady = ready
            channel.send(.bluetoothState(service: service, active: ready))
            connectedStatus()
        }, onMotion: { [weak self, weak channel] sequence, dx, dy in
            guard let self, let channel, active === channel, bluetoothService == service,
                  let actions = ordered?.receiveBluetooth(sequence: sequence, dx: dx, dy: dy) else { return }
            for action in actions { channel.deliverReceived(action.message) }
        })
        channel.send(.bluetoothOffer(service: service, key: key.data))
    }

    private func connectedStatus() {
        if activeService == .direct {
            onStatus(bluetoothReady ? "Direct Wi-Fi + Bluetooth" : "Direct Wi-Fi")
        } else if let route = active?.routeLabel {
            onStatus("Duo connected · \(route)")
        } else {
            onStatus("Duo connected")
        }
    }
}
