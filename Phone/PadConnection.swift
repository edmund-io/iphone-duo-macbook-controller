import Combine
import Foundation
import Network

final class PadConnection: ObservableObject {
    @Published private(set) var peers: [String] = []
    @Published private(set) var pairedPeer: String?
    @Published private(set) var status = "Looking for a Mac…"
    @Published private(set) var connected = false
    @Published private(set) var supportsNavigationGestures = false
    @Published private(set) var aspectRatio = 16.0 / 10.0
    @Published private(set) var shortcuts: [MacShortcut] = []
    @Published var notice: String?

    private struct Pairing: Codable {
        let peer: String
        let key: Data
    }

    private var stored: Pairing?
    private var loadedPairing = false
    private var active = false
    private var reconnectEnabled = true
    private var endpoints: [String: NWEndpoint] = [:]
    private var browser: NWBrowser?
    private var channel: PeerChannel?
    private var browseRetry: DispatchWorkItem?
    private var peerRetry: DispatchWorkItem?
    private var handshakeTimeout: DispatchWorkItem?
    private var browseDelay: TimeInterval = 1
    private var peerDelay: TimeInterval = 1

    // The UI and both Network.framework callbacks use the main queue.
    func start() {
        guard !active else { return }
        active = true
        reconnectEnabled = true
        browseDelay = 1
        peerDelay = 1
        if !loadedPairing {
            do {
                if let data = try PairingStore.read() {
                    stored = try JSONDecoder().decode(Pairing.self, from: data)
                    pairedPeer = stored?.peer
                }
                loadedPairing = true
            } catch {
                notice = "Couldn’t read the saved Mac pairing. You can pair again."
            }
        }
        startBrowser()
    }

    func stop() {
        active = false
        browseRetry?.cancel()
        browseRetry = nil
        cancelPeerRetry()
        let oldBrowser = browser
        browser = nil
        oldBrowser?.cancel()
        dropChannel()
        endpoints = [:]
        peers = []
        status = "Paused"
    }

    func pair(peer: String, key: String) {
        guard active, let endpoint = endpoints[peer] else {
            notice = "This Mac is no longer visible. Open Duo Receiver and check both devices are on the same Wi-Fi."
            return
        }
        guard let keyData = DuoNetwork.decodeKey(key.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            notice = "Copy the full pairing key from Duo Receiver on your Mac."
            return
        }
        cancelPeerRetry()
        dropChannel()
        notice = nil
        reconnectEnabled = false
        connect(Pairing(peer: peer, key: keyData), endpoint: endpoint, manual: true)
    }

    func forget() {
        cancelPeerRetry()
        dropChannel()
        stored = nil
        pairedPeer = nil
        loadedPairing = true
        reconnectEnabled = false
        notice = nil
        do {
            try PairingStore.remove()
        } catch {
            notice = "Couldn’t remove the saved pairing from Keychain. It may return when you restart the app."
        }
        status = peers.isEmpty ? "Looking for a Mac…" : "Choose a Mac to pair"
    }

    func send(_ message: WireMessage) {
        guard connected, let channel else { return }
        switch message {
        case .input(.gesture) where !supportsNavigationGestures:
            return
        case .input, .media, .listShortcuts, .runShortcut:
            channel.send(message)
        default:
            break
        }
    }

    private func startBrowser() {
        guard active, browser == nil else { return }
        if channel == nil { status = discoveryStatus }
        let newBrowser = NWBrowser(for: .bonjour(type: DuoNetwork.serviceType, domain: "local."), using: .tcp)
        browser = newBrowser
        newBrowser.browseResultsChangedHandler = { [weak self, weak newBrowser] results, _ in
            guard let self, let newBrowser, self.browser === newBrowser else { return }
            var found: [String: NWEndpoint] = [:]
            for result in results {
                if case .service(let name, _, _, _) = result.endpoint {
                    found[name] = result.endpoint
                }
            }
            self.endpoints = found
            self.peers = found.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            if self.channel == nil && self.peerRetry == nil && (self.reconnectEnabled || self.stored == nil) {
                self.status = self.discoveryStatus
            }
            self.reconnectIfPossible()
        }
        newBrowser.stateUpdateHandler = { [weak self, weak newBrowser] state in
            guard let self, let newBrowser, self.browser === newBrowser else { return }
            switch state {
            case .ready:
                self.browseDelay = 1
                if self.channel == nil && self.reconnectEnabled { self.status = self.discoveryStatus }
            case .waiting(let error):
                if self.channel == nil {
                    self.status = "Discovery is waiting. Check Wi-Fi and Local Network permission. \(error.localizedDescription)"
                }
            case .failed(let error):
                self.browser = nil
                newBrowser.cancel()
                self.endpoints = [:]
                self.peers = []
                if self.channel == nil { self.status = "Retrying discovery. \(error.localizedDescription)" }
                let retry = DispatchWorkItem { [weak self] in
                    self?.browseRetry = nil
                    self?.startBrowser()
                }
                self.browseRetry = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + self.browseDelay, execute: retry)
                self.browseDelay = min(self.browseDelay * 2, 30)
            default:
                break
            }
        }
        newBrowser.start(queue: .main)
    }

    private var discoveryStatus: String {
        if let pairedPeer { return "Looking for \(pairedPeer)…" }
        return peers.isEmpty ? "Looking for a Mac…" : "Choose a Mac to pair"
    }

    private func reconnectIfPossible() {
        guard active, reconnectEnabled, channel == nil, peerRetry == nil,
              let stored, let endpoint = endpoints[stored.peer] else { return }
        connect(stored, endpoint: endpoint, manual: false)
    }

    private func connect(_ pairing: Pairing, endpoint: NWEndpoint, manual: Bool) {
        status = "Connecting to \(pairing.peer)…"
        let socket = NWConnection(to: endpoint, using: DuoNetwork.parameters(key: pairing.key))
        let newChannel = PeerChannel(socket)
        channel = newChannel
        newChannel.onMessage = { [weak self, weak newChannel] message in
            guard let self, let newChannel, self.channel === newChannel else { return }
            switch message {
            case .welcome(let ratio, let supportsGestures):
                guard ratio.isFinite, ratio > 0 else {
                    self.endConnection(pairing, manual: manual, reason: "The Mac sent an invalid display size.")
                    return
                }
                self.aspectRatio = ratio
                self.supportsNavigationGestures = supportsGestures == true
                guard !self.connected else { return }
                self.handshakeTimeout?.cancel()
                self.handshakeTimeout = nil
                self.connected = true
                self.reconnectEnabled = true
                self.peerDelay = 1
                self.pairedPeer = pairing.peer
                self.status = "Connected to \(pairing.peer)"
                if manual {
                    do {
                        try PairingStore.save(JSONEncoder().encode(pairing))
                    } catch {
                        self.notice = "Connected, but the pairing couldn’t be saved in Keychain."
                    }
                }
                self.stored = pairing
                self.loadedPairing = true
                newChannel.send(.listShortcuts)
            case .shortcuts(let items) where self.connected:
                self.shortcuts = items
            case .notice(let text):
                self.notice = text
            default:
                break
            }
        }
        newChannel.onClose = { [weak self, weak newChannel] reason in
            guard let self, let newChannel, self.channel === newChannel else { return }
            self.endConnection(pairing, manual: manual, reason: reason)
        }
        let timeout = DispatchWorkItem { [weak self, weak newChannel] in
            guard let self, let newChannel, self.channel === newChannel, !self.connected else { return }
            self.endConnection(pairing, manual: manual, reason: "Timed out waiting for the receiver.")
        }
        handshakeTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
        newChannel.start()
    }

    private func endConnection(_ pairing: Pairing, manual: Bool, reason: String?) {
        let hadWelcome = connected
        dropChannel()
        guard active else { return }
        if manual && !hadWelcome {
            status = "Couldn’t pair with \(pairing.peer)"
            let detail = reason.map { " \($0)" } ?? ""
            if notice == nil {
                notice = "\(status). Check the pairing key and that Duo Receiver is open.\(detail)"
            }
            return
        }
        status = hadWelcome
            ? "Disconnected from \(pairing.peer). Reconnecting…"
            : "Retrying \(pairing.peer). If its pairing key changed, forget this Mac and pair again."
        let retry = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.peerRetry = nil
            self.reconnectIfPossible()
        }
        peerRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + peerDelay, execute: retry)
        peerDelay = min(peerDelay * 2, 30)
    }

    private func cancelPeerRetry() {
        peerRetry?.cancel()
        peerRetry = nil
    }

    private func dropChannel() {
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        let oldChannel = channel
        channel = nil
        connected = false
        supportsNavigationGestures = false
        shortcuts = []
        oldChannel?.close()
    }
}
