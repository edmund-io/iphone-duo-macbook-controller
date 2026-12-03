import Combine
import Foundation
import Network
import Security

final class PadConnection: ObservableObject {
    @Published private(set) var peers: [String] = []
    @Published private(set) var pairedPeer: String?
    @Published private(set) var checkingSavedPairing = true
    @Published private(set) var status = "Looking for a Mac…"
    @Published private(set) var connected = false
    @Published private(set) var activeRoute: String?
    @Published private(set) var directWiFiEnabled = UserDefaults.standard.bool(forKey: "directWiFiEnabled")
    @Published private(set) var bluetoothStatus: String?
    @Published private(set) var supportsNavigationGestures = false
    @Published private(set) var supportsKeyboard = false
    @Published private(set) var supportsWindowCanvas = false
    @Published private(set) var waitingToRequestCanvas = false
    @Published private(set) var canvasRequested = false
    @Published private(set) var canvasStatus: String?
    @Published private(set) var canvasInterruption: UInt64 = 0
    // Frames update the video surface directly, without rebuilding the SwiftUI control deck.
    let canvasFrames = CurrentValueSubject<CanvasVideoFrame?, Never>(nil)
    @Published private(set) var shortcuts: [MacShortcut] = []
    @Published private(set) var nowPlaying: NowPlayingItem?
    @Published private(set) var nowPlayingArtwork: Data?
    private(set) var nowPlayingUpdated = Date()
    @Published var notice: String?

    var inputSessionID: UUID? { session?.id }

    private struct Pairing: Codable {
        let peer: String
        let key: Data
        var directInterface: String?
    }

    private final class Session {
        let id = UUID()
        let pairing: Pairing
        let route: ConnectionRoute
        let socket: NWConnection
        let channel: PeerChannel
        var numbered = false
        let rememberedRoute: Bool
        var nextSequence: UInt64 = 0
        var holdingPointer = false
        var bluetooth: BluetoothMotionPeripheral?
        var bluetoothConfirmed = false
        var supportsCanvas = false
        var subscribedToNowPlaying = false

        init(pairing: Pairing, route: ConnectionRoute, rememberedRoute: Bool) {
            self.pairing = pairing
            self.route = route
            self.rememberedRoute = rememberedRoute
            self.socket = route.connection(key: pairing.key)
            self.channel = PeerChannel(socket)
        }
    }

    private var stored: Pairing?
    private var manualPairing: Pairing?
    private var active = false
    private var reconnectEnabled = true
    private var routes: [String: [ConnectionRoute]] = [:]
    private enum Discovery: Hashable {
        case standard, direct
    }

    private var browsers: [Discovery: NWBrowser] = [:]
    private var discoveries: [Discovery: [String: [ConnectionRoute]]] = [:]
    private var session: Session?
    private var trial: Session?
    private var failedRoutes: Set<ConnectionRoute> = []
    private var browseRetries: [Discovery: DispatchWorkItem] = [:]
    private var peerRetry: DispatchWorkItem?
    private var pairingReadRetry: DispatchWorkItem?
    private var tryPreviousDirect = false
    private var handshakeTimeout: DispatchWorkItem?
    private var browseDelays: [Discovery: TimeInterval] = [:]
    private var peerDelay: TimeInterval = 1
    private var canvasID: UUID?
    private var video: CanvasVideoReceiver?
    private var videoID: UUID?
    private var minimumRevision: UInt64 = 0

    private var target: Pairing? { manualPairing ?? (reconnectEnabled ? stored : nil) }

    // The UI and both Network.framework callbacks use the main queue.
    func start() {
        if !active {
            active = true
            reconnectEnabled = true
            tryPreviousDirect = true
            browseDelays = [:]
            peerDelay = 1
        }
        if checkingSavedPairing {
            do {
                if let data = try PairingStore.read() {
                    stored = try JSONDecoder().decode(Pairing.self, from: data)
                    pairedPeer = stored?.peer
                }
                checkingSavedPairing = false
                status = discoveryStatus
            } catch let error as NSError where error.domain == NSOSStatusErrorDomain &&
                (error.code == Int(errSecInteractionNotAllowed) || error.code == Int(errSecNotAvailable)) {
                // Unlock and foreground notifications can precede Keychain availability.
                status = discoveryStatus
                if pairingReadRetry == nil {
                    let retry = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.pairingReadRetry = nil
                        if self.active && self.checkingSavedPairing { self.start() }
                    }
                    pairingReadRetry = retry
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: retry)
                }
            } catch {
                checkingSavedPairing = false
                notice = "Couldn’t read the saved Mac pairing. You can pair again."
            }
            if !checkingSavedPairing { cancelPairingReadRetry() }
        }
        startBrowser(.standard)
        updateDirectDiscovery()
        // Bonjour may already have delivered the saved Mac while its key was inaccessible.
        selectRoute()
    }

    func setDirectWiFiEnabled(_ enabled: Bool) {
        guard enabled != directWiFiEnabled else { return }
        directWiFiEnabled = enabled
        tryPreviousDirect = enabled
        UserDefaults.standard.set(enabled, forKey: "directWiFiEnabled")
        if !enabled {
            stopBrowser(.direct)
            discoveries.removeValue(forKey: .direct)
            refreshRoutes()
            if let trial, trial.route.isDirect { ended(trial, reason: nil) }
            if let session, session.route.isDirect { ended(session, reason: nil) }
        }
        updateDirectDiscovery()
        selectRoute()
    }

    func stop() {
        active = false
        cancelPairingReadRetry()
        stopBrowser(.standard)
        stopBrowser(.direct)
        discoveries.removeAll()
        resetConnections()
        routes = [:]
        peers = []
        status = "Paused"
    }

    func pair(peer: String, key: String) {
        guard active, routes[peer] != nil else {
            notice = "This Mac is no longer visible. Open the receiver on your Mac and check the cable or Wi-Fi connection."
            return
        }
        guard let keyData = DuoNetwork.decodeKey(key.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            notice = "Copy the full pairing key from the receiver on your Mac."
            return
        }
        // First-time pairing can begin while the user is already waiting in Pencil mode.
        let requestOnFirstConnection = session == nil && waitingToRequestCanvas
        resetConnections()
        waitingToRequestCanvas = requestOnFirstConnection
        notice = nil
        reconnectEnabled = false
        manualPairing = Pairing(peer: peer, key: keyData)
        selectRoute()
    }

    func forget() {
        cancelPairingReadRetry()
        resetConnections()
        stored = nil
        pairedPeer = nil
        checkingSavedPairing = false
        reconnectEnabled = false
        notice = nil
        do {
            try PairingStore.remove()
        } catch {
            notice = "Couldn’t remove the saved pairing from Keychain. It may return when you restart the app."
        }
        status = peers.isEmpty ? "Looking for a Mac…" : "Choose a Mac to pair"
        updateDirectDiscovery()
    }

    func send(_ message: WireMessage) {
        guard let session else { return }
        switch message {
        case .input(.insertText), .input(.editingKey):
            guard supportsKeyboard else { return }
        case let .input(.windowPencilDown(revision, _, _)), let .input(.windowPencilMove(revision, _, _)):
            guard canvasRequested, supportsWindowCanvas, revision == canvasFrames.value?.revision else { return }
        default: break
        }
        switch message {
        case .input(.gesture) where !supportsNavigationGestures:
            return
        case .input, .media, .listShortcuts, .runShortcut:
            guard session.numbered, let control = SessionControl(message: message) else {
                session.channel.send(message)
                return
            }
            let sequence = session.nextSequence
            guard sequence < UInt64.max else {
                ended(session, reason: "Starting a new input session.")
                return
            }
            session.nextSequence += 1
            session.channel.send(.numberedControl(sequence: sequence, control: control))
            switch message {
            case let .input(.move(dx, dy)) where !session.holdingPointer:
                session.bluetooth?.send(sequence: sequence, dx: dx, dy: dy)
            case .input(.dragBegin), .input(.windowPencilDown): session.holdingPointer = true
            case .input(.dragEnd), .input(.pencilUp), .input(.releaseAll): session.holdingPointer = false
            default: break
            }
        default:
            break
        }
    }

    func requestCanvas() {
        guard active else { return }
        guard let session else {
            waitingToRequestCanvas = true
            return
        }
        waitingToRequestCanvas = false
        guard session.supportsCanvas, canvasID == nil else { return }
        let id = UUID()
        canvasID = id
        canvasRequested = true
        canvasStatus = "Choose the drawing window on your Mac."
        session.channel.send(.requestCanvas(id: id))
    }

    func stopCanvas() {
        if let id = canvasID { session?.channel.send(.stopCanvas(id: id)) }
        clearCanvas()
    }

    private func clearCanvas(message: String? = nil) {
        waitingToRequestCanvas = false
        videoID = nil
        video?.stop()
        video = nil
        minimumRevision = 0
        canvasID = nil
        if canvasRequested {
            // The receiver releases the Pencil when the request ends. After removing the
            // surface its touch-up may never arrive to re-enable Bluetooth pointer copies.
            session?.holdingPointer = false
            canvasInterruption &+= 1
        }
        canvasRequested = false
        canvasFrames.send(nil)
        canvasStatus = message
    }

    private func receiveCanvasStatus(_ message: String, ended: Bool, clearFrame: Bool, minimum: UInt64?) {
        if ended { clearCanvas(message: message.isEmpty ? nil : message); return }
        if message.isEmpty && !clearFrame {
            canvasStatus = nil
            return
        }
        if let minimum { minimumRevision = max(minimumRevision, minimum) }
        if clearFrame, let cached = canvasFrames.value, minimum == nil || cached.revision < minimumRevision {
            canvasFrames.send(nil)
        }
        // A video frame on the other channel may already contain the newer geometry.
        if let minimum, let current = canvasFrames.value, current.revision >= minimum { return }
        canvasInterruption &+= 1
        canvasStatus = message.isEmpty ? nil : message
    }

    private func receiveCanvas(on next: Session, id: UUID, port: UInt16, key: Data, token: UUID) {
        videoID = token
        video?.stop()
        canvasFrames.send(nil)
        canvasInterruption &+= 1
        canvasStatus = "Opening the shared window…"
        let fail: (String) -> Void = { [weak self, weak next] message in
            guard let self, let next, self.session === next, self.canvasID == id, self.videoID == token else { return }
            // The Mac may have closed this socket deliberately while opening the picker for a
            // replacement. It alone knows whether this offer still owns the capture.
            self.videoID = nil
            self.video?.stop()
            self.video = nil
            self.canvasFrames.send(nil)
            self.canvasInterruption &+= 1
            // A deliberate Mac-side replacement can close the old video before or after its
            // picker notice arrives on the control stream. Preserve that notice if present.
            if self.canvasStatus == nil { self.canvasStatus = message }
            next.channel.send(.canvasVideoLost(id: id, generation: token))
        }
        let receiver = CanvasVideoReceiver(controlPath: next.socket.currentPath, interface: next.route.interface,
                                          port: port, key: key, onFrame: { [weak self] frame in
            guard let self, self.canvasID == id, self.videoID == token,
                  frame.revision >= self.minimumRevision else { return }
            self.minimumRevision = frame.revision
            if self.canvasFrames.value?.revision != frame.revision { self.canvasStatus = nil }
            self.canvasFrames.send(frame)
        }, onFailure: fail)
        guard let receiver else { fail("Couldn’t reach the Mac’s window preview on the current connection."); return }
        video = receiver
        receiver.start()
    }

    /// The ordinary browser keeps watching for a cable. Peer-to-peer discovery is only needed
    /// to find a direct session; stop it during use to avoid competing with pointer traffic.
    private func updateDirectDiscovery() {
        if active, directWiFiEnabled, session?.route.isWired != true, session?.route.isDirect != true {
            startBrowser(.direct)
        } else {
            stopBrowser(.direct)
            if discoveries.removeValue(forKey: .direct) != nil {
                refreshRoutes()
            }
        }
    }

    private func stopBrowser(_ kind: Discovery) {
        browseRetries.removeValue(forKey: kind)?.cancel()
        let previous = browsers.removeValue(forKey: kind)
        previous?.cancel()
    }

    private func refreshRoutes() {
        let ordinary = discoveries[.standard] ?? [:]
        let direct = discoveries[.direct] ?? [:]
        routes = ordinary.merging(direct) { $0 + $1 }.mapValues { $0.sorted(by: ConnectionRoute.preferred) }
        peers = routes.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if let target { failedRoutes.formIntersection(routes[target.peer] ?? []) }
    }

    private func startBrowser(_ kind: Discovery) {
        guard active, browsers[kind] == nil, browseRetries[kind] == nil else { return }
        if session == nil && trial == nil { status = discoveryStatus }
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = kind == .direct
        let serviceType = kind == .direct ? DuoNetwork.directServiceType : DuoNetwork.serviceType
        let newBrowser = NWBrowser(for: .bonjour(type: serviceType, domain: "local."), using: parameters)
        browsers[kind] = newBrowser
        newBrowser.browseResultsChangedHandler = { [weak self, weak newBrowser] results, _ in
            guard let self, let newBrowser, self.browsers[kind] === newBrowser else { return }
            var found = ConnectionRoute.discovered(in: results)
            if kind == .direct {
                found = found.compactMapValues { routes in
                    let direct = routes.filter(\.isDirect)
                    return direct.isEmpty ? nil : direct
                }
            }
            self.discoveries[kind] = found
            self.refreshRoutes()
            if self.session == nil && self.trial == nil && self.peerRetry == nil && self.reconnectEnabled {
                self.status = self.discoveryStatus
            }
            self.selectRoute()
        }
        newBrowser.stateUpdateHandler = { [weak self, weak newBrowser] state in
            guard let self, let newBrowser, self.browsers[kind] === newBrowser else { return }
            switch state {
            case .ready:
                self.browseDelays[kind] = 1
                if self.session == nil && self.trial == nil && self.reconnectEnabled { self.status = self.discoveryStatus }
            case .waiting(let error):
                if self.session == nil && self.trial == nil {
                    self.status = "Discovery is waiting. Check the connection and Local Network permission. \(error.localizedDescription)"
                }
            case .failed(let error):
                self.browsers.removeValue(forKey: kind)
                newBrowser.cancel()
                self.discoveries.removeValue(forKey: kind)
                self.refreshRoutes()
                if self.session == nil { self.status = "Retrying discovery. \(error.localizedDescription)" }
                let retry = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.browseRetries.removeValue(forKey: kind)
                    if kind == .direct { self.updateDirectDiscovery() } else { self.startBrowser(.standard) }
                }
                self.browseRetries[kind] = retry
                let delay = self.browseDelays[kind] ?? 1
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: retry)
                self.browseDelays[kind] = min(delay * 2, 30)
                self.selectRoute()
            default:
                break
            }
        }
        newBrowser.start(queue: .main)
    }

    private var discoveryStatus: String {
        if checkingSavedPairing { return "Checking saved pairing…" }
        if let pairedPeer { return "Looking for \(pairedPeer)…" }
        return peers.isEmpty ? "Looking for a Mac…" : "Choose a Mac to pair"
    }

    /// Try each available interface once before backoff. A failed USB probe leaves an active Wi-Fi session usable.
    private func selectRoute(lastError: String? = nil) {
        guard active, let target else { return }
        var candidates = routes[target.peer] ?? []
        if let session {
            guard !session.route.isWired && activeRoute != "USB‑C" else { return }
            candidates = candidates.filter { $0.isWired || ($0.isDirect && !session.route.isDirect) }
        }
        let preferred = candidates.first { !failedRoutes.contains($0) }
        if let pending = trial {
            // A new cable or direct advertisement can overtake a stalled router. If the
            // pending advertisement vanished, use an available replacement on any interface.
            guard let preferred else { return }
            if pending.rememberedRoute, preferred.isDirect, preferred.interface == pending.route.interface {
                return
            }
            guard preferred.priority < pending.route.priority || !candidates.contains(pending.route) else { return }
            trial = nil
            handshakeTimeout?.cancel()
            handshakeTimeout = nil
            pending.channel.close()
        }
        if let route = preferred {
            cancelPeerRetry()
            connect(target, route: route)
        } else if tryPreviousDirect, session == nil, manualPairing == nil, directWiFiEnabled,
                  let name = target.directInterface,
                  let route = ConnectionRoute.previousDirect(peer: target.peer, interfaceName: name),
                  !failedRoutes.contains(route) {
            tryPreviousDirect = false
            cancelPeerRetry()
            connect(target, route: route, rememberedRoute: true)
        } else if manualPairing != nil {
            manualPairing = nil
            status = "Couldn’t pair with \(target.peer)"
            notice = "\(status). Check the pairing key and make sure the receiver is open on your Mac." + (lastError.map { " \($0)" } ?? "")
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

    private func connect(_ pairing: Pairing, route: ConnectionRoute, rememberedRoute: Bool = false) {
        if session == nil { status = "Connecting to \(pairing.peer)…" }
        let next = Session(pairing: pairing, route: route, rememberedRoute: rememberedRoute)
        trial = next
        updateDirectDiscovery()
        next.channel.onMessage = { [weak self, weak next] message in
            guard let self, let next, self.trial === next || self.session === next else { return }
            switch message {
            case .welcome(let ratio, let supportsGestures, let supportsBluetooth, let supportsCanvas, let supportsNowPlaying, let keyboard):
                guard ratio.isFinite, ratio > 0 else {
                    self.ended(next, reason: "The Mac sent an invalid display size.")
                    return
                }
                if next.route.isDirect, !DuoNetwork.isDirectPath(next.socket.currentPath) {
                    self.ended(next, reason: "Direct Wi-Fi is unavailable.")
                    return
                }
                self.supportsNavigationGestures = supportsGestures == true
                next.supportsCanvas = supportsCanvas == true
                if self.trial === next {
                    next.numbered = next.route.isDirect && supportsBluetooth == true
                    self.accept(next)
                }
                self.supportsKeyboard = keyboard == true
                self.supportsWindowCanvas = next.supportsCanvas
                if supportsNowPlaying == true && !next.subscribedToNowPlaying {
                    next.subscribedToNowPlaying = true
                    next.channel.send(.subscribeNowPlaying)
                } else if supportsNowPlaying != true && next.subscribedToNowPlaying {
                    next.subscribedToNowPlaying = false
                    self.updateNowPlaying(nil)
                }
                if self.waitingToRequestCanvas { self.requestCanvas() }
            case let .nowPlaying(item) where self.session === next && next.subscribedToNowPlaying:
                self.updateNowPlaying(item)
            case let .nowPlayingArtwork(id, data) where self.session === next && next.subscribedToNowPlaying:
                if self.nowPlaying?.artworkID == id, !data.isEmpty, data.count <= NowPlayingItem.maxArtworkBytes {
                    self.nowPlayingArtwork = data
                }
            case let .canvasOffer(id, port, key, generation) where self.session === next && self.canvasID == id:
                self.receiveCanvas(on: next, id: id, port: port, key: key, token: generation)
            case let .canvasStatus(id, text, ended, clearFrame, minimum) where self.session === next && self.canvasID == id:
                self.receiveCanvasStatus(text, ended: ended, clearFrame: clearFrame, minimum: minimum)
            case let .bluetoothOffer(service, key) where self.session === next && next.numbered:
                self.startBluetooth(on: next, service: service, rawKey: key)
            case let .bluetoothState(service, enabled) where self.session === next && next.bluetooth?.serviceID == service:
                next.bluetoothConfirmed = enabled && next.bluetooth?.hasAuthenticatedSubscriber == true
                if next.bluetoothConfirmed { self.bluetoothStatus = "Bluetooth is assisting pointer movement." }
                else if next.bluetooth?.hasAuthenticatedSubscriber == true { self.bluetoothStatus = "Waiting for the Mac’s Bluetooth connection…" }
                self.displayRoute(next)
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
            if label != nil {
                self.displayRoute(next)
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
        if previous != nil {
            clearCanvas()
            updateNowPlaying(nil)
        }
        session = next
        previous?.bluetooth?.stop()
        previous?.channel.close()
        bluetoothStatus = nil
        displayRoute(next)
        connected = true
        reconnectEnabled = true
        tryPreviousDirect = false
        peerDelay = 1
        pairedPeer = next.pairing.peer
        status = "Connected to \(next.pairing.peer)"
        var pairing = next.pairing
        if next.route.isDirect { pairing.directInterface = next.route.interface?.name }
        if manualPairing != nil || pairing.directInterface != stored?.directInterface {
            do {
                try PairingStore.save(JSONEncoder().encode(pairing))
            } catch {
                if manualPairing != nil { notice = "Connected, but the pairing couldn’t be saved in Keychain." }
            }
            manualPairing = nil
        }
        stored = pairing
        checkingSavedPairing = false
        cancelPairingReadRetry()
        if next.route.isWired { failedRoutes.removeAll() }
        if next.numbered {
            bluetoothStatus = "Starting Bluetooth assistance…"
            next.channel.send(.startBluetoothAssist)
        }
        send(.listShortcuts)
        updateDirectDiscovery()
        selectRoute()
    }

    private func ended(_ ended: Session, reason: String?) {
        let wasConnected = session === ended
        if trial === ended {
            trial = nil
            handshakeTimeout?.cancel()
            handshakeTimeout = nil
            // A speculative resolve can fail before Bonjour announces this same Mac.
            if !ended.rememberedRoute { failedRoutes.insert(ended.route) }
        } else if wasConnected {
            clearSession()
            tryPreviousDirect = true
            cancelPeerRetry()
            peerDelay = 1
            if trial == nil, routes[ended.pairing.peer]?.contains(ended.route) == true {
                failedRoutes.insert(ended.route)
            }
        } else {
            return
        }
        ended.channel.close()
        if session == nil && trial == nil {
            status = "Reconnecting to \(ended.pairing.peer)…"
        }
        updateDirectDiscovery()
        selectRoute(lastError: reason)
    }

    private func startBluetooth(on next: Session, service: UUID, rawKey: Data) {
        guard let key = BluetoothAssistKey(data: rawKey), next.bluetooth?.serviceID != service else { return }
        next.bluetooth?.stop()
        next.bluetoothConfirmed = false
        let peripheral = BluetoothMotionPeripheral(serviceID: service, key: key) { [weak self, weak next] status in
            guard let self, let next, self.session === next, next.bluetooth?.serviceID == service else { return }
            self.bluetoothStatus = status
            next.bluetoothConfirmed = false
            self.displayRoute(next)
        }
        next.bluetooth = peripheral
        displayRoute(next)
        peripheral.start()
    }

    private func displayRoute(_ current: Session) {
        if current.route.isDirect {
            activeRoute = current.bluetoothConfirmed ? "Direct Wi‑Fi + Bluetooth" : "Direct Wi‑Fi"
        } else {
            activeRoute = current.channel.routeLabel
        }
    }

    private func cancelPeerRetry() {
        peerRetry?.cancel()
        peerRetry = nil
    }

    private func cancelPairingReadRetry() {
        pairingReadRetry?.cancel()
        pairingReadRetry = nil
    }

    private func updateNowPlaying(_ item: NowPlayingItem?) {
        if nowPlayingArtwork != nil && (item == nil || item?.artworkID != nowPlaying?.artworkID) {
            nowPlayingArtwork = nil
        }
        guard item != nil || nowPlaying != nil else { return }
        nowPlayingUpdated = Date()
        nowPlaying = item
    }

    private func clearSession() {
        clearCanvas()
        updateNowPlaying(nil)
        supportsWindowCanvas = false
        session?.bluetooth?.stop()
        session = nil
        bluetoothStatus = nil
        connected = false
        activeRoute = nil
        supportsNavigationGestures = false
        supportsKeyboard = false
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
