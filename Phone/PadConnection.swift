import Combine
import Foundation
import Network

final class PadConnection: ObservableObject {
    @Published private(set) var peers: [String] = []
    @Published private(set) var pairedPeer: String?
    @Published private(set) var status = "Looking for a Mac…"
    @Published private(set) var connected = false
    @Published private(set) var activeRoute: String?
    @Published private(set) var supportsNavigationGestures = false
    @Published private(set) var aspectRatio = 16.0 / 10.0
    @Published private(set) var shortcuts: [MacShortcut] = []
    @Published var notice: String?

    var inputSessionID: UUID? { session?.id }

    private struct Pairing: Codable {
        let peer: String
        let key: Data
    }

    private final class Session {
        let id = UUID()
        let pairing: Pairing
        let route: ConnectionRoute
        let channel: PeerChannel

        init(pairing: Pairing, route: ConnectionRoute) {
            self.pairing = pairing
            self.route = route
            self.channel = PeerChannel(route.connection(key: pairing.key))
        }
    }

    private var stored: Pairing?
    private var manualPairing: Pairing?
    private var loadedPairing = false
    private var active = false
    private var reconnectEnabled = true
    private var routes: [String: [ConnectionRoute]] = [:]
    private var browser: NWBrowser?
    private var session: Session?
    private var trial: Session?
    private var failedRoutes: Set<ConnectionRoute> = []
    private var browseRetry: DispatchWorkItem?
    private var peerRetry: DispatchWorkItem?
    private var handshakeTimeout: DispatchWorkItem?
    private var browseDelay: TimeInterval = 1
    private var peerDelay: TimeInterval = 1

    private var target: Pairing? { manualPairing ?? (reconnectEnabled ? stored : nil) }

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
        let oldBrowser = browser
        browser = nil
        oldBrowser?.cancel()
        resetConnections()
        routes = [:]
        peers = []
        status = "Paused"
    }

    func pair(peer: String, key: String) {
        guard active, routes[peer] != nil else {
            notice = "This Mac is no longer visible. Open Duo Receiver and check the cable or Wi-Fi connection."
            return
        }
        guard let keyData = DuoNetwork.decodeKey(key.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            notice = "Copy the full pairing key from Duo Receiver on your Mac."
            return
        }
        resetConnections()
        notice = nil
        reconnectEnabled = false
        manualPairing = Pairing(peer: peer, key: keyData)
        selectRoute()
    }

    func forget() {
        resetConnections()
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
        guard let session else { return }
        switch message {
        case .input(.gesture) where !supportsNavigationGestures:
            return
        case .input, .media, .listShortcuts, .runShortcut:
            session.channel.send(message)
        default:
            break
        }
    }

    private func startBrowser() {
        guard active, browser == nil else { return }
        if session == nil && trial == nil { status = discoveryStatus }
        let newBrowser = NWBrowser(for: .bonjour(type: DuoNetwork.serviceType, domain: "local."), using: .tcp)
        browser = newBrowser
        newBrowser.browseResultsChangedHandler = { [weak self, weak newBrowser] results, _ in
            guard let self, let newBrowser, self.browser === newBrowser else { return }
            self.routes = ConnectionRoute.discovered(in: results)
            self.peers = self.routes.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            if let target = self.target {
                self.failedRoutes.formIntersection(self.routes[target.peer] ?? [])
            }
            if self.session == nil && self.trial == nil && self.peerRetry == nil && self.reconnectEnabled {
                self.status = self.discoveryStatus
            }
            self.selectRoute()
        }
        newBrowser.stateUpdateHandler = { [weak self, weak newBrowser] state in
            guard let self, let newBrowser, self.browser === newBrowser else { return }
            switch state {
            case .ready:
                self.browseDelay = 1
                if self.session == nil && self.trial == nil && self.reconnectEnabled { self.status = self.discoveryStatus }
            case .waiting(let error):
                if self.session == nil && self.trial == nil {
                    self.status = "Discovery is waiting. Check the connection and Local Network permission. \(error.localizedDescription)"
                }
            case .failed(let error):
                self.browser = nil
                newBrowser.cancel()
                self.routes = [:]
                self.peers = []
                if self.session == nil { self.status = "Retrying discovery. \(error.localizedDescription)" }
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

    /// Try each available interface once before backoff. A failed USB probe leaves an active Wi-Fi session usable.
    private func selectRoute(lastError: String? = nil) {
        guard active, trial == nil, let target else { return }
        var candidates = routes[target.peer] ?? []
        if let session {
            guard !session.route.isWired && activeRoute != "USB‑C" else { return }
            candidates = candidates.filter(\.isWired)
        }
        if let route = candidates.first(where: { !failedRoutes.contains($0) }) {
            cancelPeerRetry()
            connect(target, route: route)
        } else if manualPairing != nil {
            manualPairing = nil
            status = "Couldn’t pair with \(target.peer)"
            notice = "\(status). Check the pairing key and that Duo Receiver is open." + (lastError.map { " \($0)" } ?? "")
        } else if !candidates.isEmpty && peerRetry == nil {
            // Retry an unavailable cable in the background while Wi-Fi is working.
            let delay = session == nil ? peerDelay : 30
            let retry = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.peerRetry = nil
                self.failedRoutes.removeAll()
                self.selectRoute()
            }
            peerRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
            if session == nil { peerDelay = min(peerDelay * 2, 30) }
        }
    }

    private func connect(_ pairing: Pairing, route: ConnectionRoute) {
        if session == nil { status = "Connecting to \(pairing.peer)…" }
        let next = Session(pairing: pairing, route: route)
        trial = next
        next.channel.onMessage = { [weak self, weak next] message in
            guard let self, let next, self.trial === next || self.session === next else { return }
            switch message {
            case .welcome(let ratio, let supportsGestures):
                guard ratio.isFinite, ratio > 0 else {
                    self.ended(next, reason: "The Mac sent an invalid display size.")
                    return
                }
                self.aspectRatio = ratio
                self.supportsNavigationGestures = supportsGestures == true
                if self.trial === next { self.accept(next) }
            case .shortcuts(let items) where self.session === next:
                self.shortcuts = items
            case .notice(let text) where self.session === next:
                self.notice = text
            default:
                break
            }
        }
        next.channel.onRouteChange = { [weak self, weak next] label in
            guard let self, let next, self.session === next else { return }
            if let label {
                self.activeRoute = label
            } else {
                self.ended(next, reason: "The active network path is unavailable.")
            }
        }
        next.channel.onClose = { [weak self, weak next] reason in
            guard let self, let next else { return }
            self.ended(next, reason: reason)
        }
        // Don't leave an otherwise usable phone waiting on a stale Bonjour USB advertisement.
        let timeout = DispatchWorkItem { [weak self, weak next] in
            guard let self, let next, self.trial === next else { return }
            self.ended(next, reason: "Timed out waiting for the receiver.")
        }
        handshakeTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + (route.isWired ? 2 : 10), execute: timeout)
        next.channel.start()
    }

    private func accept(_ next: Session) {
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        trial = nil
        let previous = session
        session = next
        previous?.channel.close()
        activeRoute = next.channel.routeLabel
        connected = true
        reconnectEnabled = true
        peerDelay = 1
        pairedPeer = next.pairing.peer
        status = "Connected to \(next.pairing.peer)"
        if manualPairing != nil {
            do {
                try PairingStore.save(JSONEncoder().encode(next.pairing))
            } catch {
                notice = "Connected, but the pairing couldn’t be saved in Keychain."
            }
            manualPairing = nil
        }
        stored = next.pairing
        loadedPairing = true
        if next.route.isWired { failedRoutes.removeAll() }
        next.channel.send(.listShortcuts)
        selectRoute()
    }

    private func ended(_ ended: Session, reason: String?) {
        let wasConnected = session === ended
        if trial === ended {
            trial = nil
            handshakeTimeout?.cancel()
            handshakeTimeout = nil
            failedRoutes.insert(ended.route)
        } else if wasConnected {
            clearSession()
            cancelPeerRetry()
            peerDelay = 1
            if trial == nil { failedRoutes.insert(ended.route) }
        } else {
            return
        }
        ended.channel.close()
        if session == nil && trial == nil {
            status = wasConnected
                ? "Reconnecting to \(ended.pairing.peer)…"
                : "Retrying \(ended.pairing.peer). If its pairing key changed, forget this Mac and pair again."
        }
        selectRoute(lastError: reason)
    }

    private func cancelPeerRetry() {
        peerRetry?.cancel()
        peerRetry = nil
    }

    private func clearSession() {
        session = nil
        connected = false
        activeRoute = nil
        supportsNavigationGestures = false
        shortcuts = []
    }

    private func resetConnections() {
        cancelPeerRetry()
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        failedRoutes.removeAll()
        manualPairing = nil
        let previous = session
        let pending = trial
        trial = nil
        clearSession()
        pending?.channel.close()
        previous?.channel.close()
    }
}
