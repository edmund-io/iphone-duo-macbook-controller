import Foundation
import Network

final class ReceiverServer {
    var onMessage: (WireMessage) -> Void = { _ in }
    var onConnectionChange: (Bool) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }
    private(set) var pairingKey = ""

    private var listener: NWListener?
    private var active: PeerChannel?
    private var pending: [UUID: PeerChannel] = [:]
    private var retry: DispatchWorkItem?
    private var running = false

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
            listen(key: key)
        } catch {
            running = false
            onStatus("Could not access pairing key: \(error.localizedDescription)")
        }
    }

    func stop() {
        running = false
        retry?.cancel()
        retry = nil
        listener?.cancel()
        listener = nil
        let handshakes = pending.values
        pending.removeAll()
        for channel in handshakes { channel.close() }
        active?.close()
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

    private func listen(key: Data) {
        guard running else { return }
        do {
            let server = try NWListener(using: DuoNetwork.parameters(key: key))
            listener = server
            // The advertised name contains no pairing material.
            let name = String(decoding: (Host.current().localizedName ?? "Duo Mac").utf8.prefix(60), as: UTF8.self)
            // Let Bonjour handle collisions and non-ASCII host names.
            server.service = NWListener.Service(name: name, type: DuoNetwork.serviceType)
            server.newConnectionHandler = { [weak self, weak server] connection in
                guard let self, let server, listener === server else { connection.cancel(); return }
                accept(connection)
            }
            server.stateUpdateHandler = { [weak self, weak server] state in
                guard let self, let server, listener === server else { return }
                switch state {
                case .ready: onStatus(active == nil ? "Ready to pair or reconnect" : "Duo connected")
                case .waiting(let error): onStatus("Waiting for the local network: \(error.localizedDescription)")
                case .failed(let error):
                    listener = nil
                    server.cancel()
                    retryListening(key: key, error: error)
                default: break
                }
            }
            server.start(queue: .main)
        } catch {
            retryListening(key: key, error: error)
        }
    }

    private func retryListening(key: Data, error: Error) {
        guard running else { return }
        onStatus("Local network unavailable: \(error.localizedDescription). Retrying…")
        let item = DispatchWorkItem { [weak self] in self?.listen(key: key) }
        retry = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
    }

    private func accept(_ connection: NWConnection) {
        guard pending.count < 4 else { connection.cancel(); return }
        let id = UUID()
        let channel = PeerChannel(connection, coalesceReceivedMotion: true)
        pending[id] = channel
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel, pending.removeValue(forKey: id) != nil else { return }
            // An authenticated reconnect takes ownership immediately, even if the old Wi-Fi session is stale.
            active?.close()
            active = channel
            onStatus("Duo connected")
            onConnectionChange(true)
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
                onConnectionChange(false)
                if running { onStatus("Ready to reconnect") }
            }
        }
        channel.start()
    }
}
