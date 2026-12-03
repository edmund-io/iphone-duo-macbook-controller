import Foundation
import Network
import Security

// Exercise the production phone lifecycle with a loopback Bonjour service standing in for AWDL.
// A process-local pairing store lets the test simulate iOS locking Keychain without touching it.
enum DuoNetwork {
    static let serviceType = "_dp-test._tcp"
    static let directServiceType = "_dp-direct-test._tcp"
    static let keyText = "0001-0203-0405-0607-0809-0A0B-0C0D-0E0F"
    static let key = Data(0..<16)
    static var attempts = 0
    static func newKey() throws -> Data { key }
    static func decodeKey(_ text: String) -> Data? { text == keyText ? key : nil }
    static func isDirectInterface(_ interface: NWInterface) -> Bool { interface.type == .loopback }
    static func isDirectPath(_ path: NWPath?) -> Bool { path?.usesInterfaceType(.loopback) == true }
    static func parameters(key: Data) -> NWParameters {
        precondition(key == decodeKey(keyText), "Reconnect must use the saved pairing key")
        attempts += 1
        return .tcp
    }
}

enum PairingStore {
    static var data: Data?
    static var locked = false
    static var writes = 0
    static func read() throws -> Data? {
        if locked { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed)) }
        return data
    }
    static func save(_ pairing: Data) throws {
        writes += 1
        data = pairing
    }
    static func remove() throws { data = nil }
}

@main
enum ReconnectTests {
    static func main() throws {
        let name = "Reconnect-\(UUID().uuidString)"
        var channels: [PeerChannel] = []
        var assistRequests = 0
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        listener.service = .init(name: name, type: DuoNetwork.directServiceType)
        listener.newConnectionHandler = { connection in
            let peer = PeerChannel(connection)
            channels.append(peer)
            peer.onReady = { [weak peer] in
                peer?.send(.welcome(aspectRatio: 1.6, supportsNavigationGestures: true, supportsBluetoothAssist: true))
            }
            peer.onMessage = { if $0 == .startBluetoothAssist { assistRequests += 1 } }
            peer.start()
        }
        listener.start(queue: .main)
        defer {
            listener.cancel()
            channels.forEach { $0.close() }
        }

        // The test executable receives the saved direct-mode preference as a launch argument.
        let first = PadConnection()
        first.start()
        wait("first-time discovery") { first.peers.contains(name) }
        precondition(first.pairedPeer == nil && !first.connected)
        first.pair(peer: name, key: DuoNetwork.keyText)
        wait("first pairing requests assistance") { first.connected && assistRequests == 1 }
        precondition(savedDirectInterface() == "lo0")
        checkCanvas(first, channel: channels.last!)
        checkNowPlaying(first, channel: channels.last!)
        checkKeyboard(first, channel: channels.last!)
        first.stop()
        precondition(first.nowPlaying == nil && first.nowPlayingArtwork == nil && !first.supportsKeyboard)

        let initialAttempts = DuoNetwork.attempts
        first.start()
        precondition(DuoNetwork.attempts == initialAttempts + 1, "Try the saved route before Bonjour reports new results")
        wait("foreground restores the direct session") { first.connected && assistRequests == 2 }
        precondition(!first.supportsKeyboard)
        channels.last?.close()
        wait("receiver disconnect recovers while the app stays open") { first.connected && assistRequests == 3 }
        first.stop()

        // The version 0.6 pairing record contains just the advertised name and key.
        let legacyPairing = ["peer": name, "key": DuoNetwork.key.base64EncodedString()]
        PairingStore.data = try JSONEncoder().encode(legacyPairing)
        PairingStore.locked = true
        let reopened = PadConnection()
        reopened.start()
        wait("Mac discovered while saved key is locked") { reopened.peers.contains(name) }
        precondition(reopened.checkingSavedPairing && !reopened.connected)
        PairingStore.locked = false
        reopened.start()
        wait("unlock notification restores pairing and requests assistance") { reopened.connected && assistRequests == 4 }
        precondition(!reopened.checkingSavedPairing && reopened.pairedPeer == name)
        precondition(savedDirectInterface() == "lo0")
        reopened.stop()

        PairingStore.locked = true
        let waiting = PadConnection()
        waiting.start()
        wait("Mac rediscovered before protected data is ready") { waiting.peers.contains(name) }
        PairingStore.locked = false
        // No start() or additional lifecycle notification. The foreground retry must recover.
        wait("still-open app recovers from a transient Keychain lock") { waiting.connected && assistRequests == 5 }
        precondition(!waiting.checkingSavedPairing && waiting.pairedPeer == name)
        precondition(PairingStore.writes == 2, "Save once for initial pairing and once to upgrade the legacy record")
        waiting.forget()
        waiting.stop()

        let forgotten = PadConnection()
        forgotten.start()
        wait("forgotten Mac remains discoverable for explicit setup") { forgotten.peers.contains(name) }
        precondition(!forgotten.checkingSavedPairing && forgotten.pairedPeer == nil && !forgotten.connected)
        forgotten.stop()
        checkPencilEntry(listener: listener, name: name)
        print("Reconnect passed: pairing, foreground, connection loss, Keychain retry, Bluetooth assist, and one-time Pencil picker requests.")
    }

    static func checkKeyboard(_ phone: PadConnection, channel: PeerChannel) {
        let oldHandler = channel.onMessage
        defer { channel.onMessage = oldHandler }
        var controls: [SessionControl] = []
        channel.onMessage = { message in
            if case let .numberedControl(_, control) = message { controls.append(control) }
            oldHandler(message)
        }
        precondition(!phone.supportsKeyboard)
        phone.send(.input(.insertText("unsupported")))
        phone.send(.input(.editingKey(.returnKey)))
        phone.send(.media(.mute))
        wait("legacy receiver keyboard barrier") { controls.last == .media(.mute) }
        precondition(controls == [.media(.mute)])

        channel.send(.welcome(aspectRatio: 1.6, supportsBluetoothAssist: true, supportsNowPlaying: true,
                              supportsKeyboard: true))
        wait("phone learns keyboard support") { phone.supportsKeyboard }
        let actions: [InputAction] = [.click(count: 1), .insertText("field A"), .editingKey(.tab), .insertText("👋🏽")]
        for action in actions { phone.send(.input(action)) }
        wait("keyboard events use the ordered input session") { controls.last == .input(.insertText("👋🏽")) }
        precondition(controls == [.media(.mute)] + actions.map(SessionControl.input))
    }

    static func checkPencilEntry(listener: NWListener, name: String) {
        let phone = PadConnection()
        var peers: [PeerChannel] = []
        var readyCount = 0
        var requests: [UUID] = []
        var barriers = 0
        // Hold each welcome until the test chooses the receiver version and entry timing.
        listener.newConnectionHandler = { connection in
            let peer = PeerChannel(connection)
            peers.append(peer)
            peer.onReady = { readyCount += 1 }
            peer.onMessage = { message in
                if case let .requestCanvas(id) = message { requests.append(id) }
                if case .media(.mute) = message { barriers += 1 }
            }
            peer.start()
        }
        defer { phone.stop(); peers.forEach { $0.close() } }
        let current = WireMessage.welcome(aspectRatio: 1.6, supportsWindowCanvas: true)
        let older = WireMessage.welcome(aspectRatio: 1.6)
        func peer(at index: Int) -> PeerChannel {
            wait("picker test handshake \(index)") { readyCount > index }
            return peers[index]
        }
        // The echo-free marker goes through the same ordered channel as any picker requests.
        func verifyCount(_ count: Int) {
            let target = barriers + 1
            phone.send(.media(.mute))
            wait("picker message barrier") { barriers == target }
            precondition(requests.count == count)
        }

        phone.start()
        phone.requestCanvas()
        wait("target discovered before first pairing") { phone.peers.contains(name) }
        phone.pair(peer: name, key: DuoNetwork.keyText)
        let first = peer(at: 0)
        first.send(current)
        wait("deferred entry opens one picker after first pairing") { requests.count == 1 }
        first.send(.canvasStatus(id: requests[0], message: "Canceled", ended: true))
        wait("picker canceled") { phone.canvasStatus == "Canceled" && !phone.canvasRequested }
        first.send(current)
        first.send(.notice("welcome processed"))
        wait("second welcome processed") { phone.notice == "welcome processed" }
        phone.start()
        verifyCount(1)
        phone.requestCanvas()
        wait("explicit retry opens a fresh picker") { requests.count == 2 }
        precondition(requests[0] != requests[1])
        first.close()
        peer(at: 1).send(current)
        wait("reconnected without sharing") { phone.connected && !phone.canvasRequested }
        verifyCount(2)

        phone.stop()
        phone.start()
        phone.requestCanvas()
        phone.stopCanvas()
        peer(at: 2).send(current)
        wait("connection completes after leaving Pencil") { phone.connected }
        verifyCount(2)
        phone.stop()
        phone.start()
        phone.requestCanvas()
        let legacy = peer(at: 3)
        legacy.send(older)
        wait("older receiver connected") { phone.connected }
        precondition(!phone.supportsWindowCanvas && !phone.canvasRequested)
        verifyCount(2)
        legacy.send(current)
        wait("capability refreshed") { phone.supportsWindowCanvas }
        verifyCount(2)
    }

    static func checkCanvas(_ phone: PadConnection, channel: PeerChannel) {
        phone.requestCanvas()
        precondition(!phone.canvasRequested, "An old receiver never gets a window request")
        let oldHandler = channel.onMessage
        defer { channel.onMessage = oldHandler }
        var messages: [WireMessage] = []
        channel.onMessage = { messages.append($0); oldHandler($0) }
        channel.send(.welcome(aspectRatio: 1.6, supportsNavigationGestures: true, supportsBluetoothAssist: true,
                              supportsWindowCanvas: true))
        wait("canvas negotiation") { phone.supportsWindowCanvas }
        phone.requestCanvas()
        phone.requestCanvas()
        wait("single canvas request") { messages.contains { if case .requestCanvas = $0 { return true }; return false } }
        let requests: [UUID] = messages.compactMap { if case let .requestCanvas(id) = $0 { return id }; return nil }
        precondition(requests.count == 1)
        let id = requests[0]
        let frame = CanvasVideoFrame(revision: 10, width: 640, height: 480, sps: Data([0x67, 1]),
                                     pps: Data([0x68, 1]), avcc: Data([0,0,0,1,0x65]))

        func offer(_ sender: CanvasVideoSender, generation: UUID) {
            sender.start(interface: channel.activeInterface, direct: true, onOffer: { port, key in
                channel.send(.canvasOffer(id: id, port: port, key: key, generation: generation))
            }, onReady: {}, onFailure: { fatalError($0) })
            sender.send(frame)
        }
        var sender = CanvasVideoSender()
        let firstGeneration = UUID()
        offer(sender, generation: firstGeneration)
        wait("production phone frame") { phone.canvasFrames.value == frame }
        channel.send(.canvasStatus(id: id, message: "Covered", ended: false))
        wait("covered target preserves static frame") { phone.canvasStatus == "Covered" }
        precondition(phone.canvasFrames.value == frame)
        phone.send(.input(.windowPencilDown(revision: 10, x: 0.3, y: 0.5)))
        precondition(phone.canvasStatus == "Covered", "Keep the warning until the Mac accepts an uncovered target")
        phone.send(.input(.pencilUp))
        let interruption = phone.canvasInterruption
        channel.send(.canvasStatus(id: id, message: "", ended: false))
        wait("recovered target") { phone.canvasStatus == nil }
        precondition(phone.canvasInterruption == interruption, "A successful retry must not interrupt its new stroke")
        channel.send(.canvasStatus(id: id, message: "Geometry updated", ended: false, clearFrame: true,
                                   minimumRevision: 10))
        phone.send(.input(.windowPencilDown(revision: 10, x: 0.2, y: 0.7)))
        wait("visible frame input uses ordered channel") {
            messages.contains { if case .numberedControl(_, .input(.windowPencilDown(10, 0.2, 0.7))) = $0 { return true }; return false }
        }
        precondition(phone.canvasFrames.value == frame)

        // A closed old generation reports its failure to the receiver without terminating
        // the request while the person is still choosing a different window in the Mac picker.
        sender.stop()
        wait("loss identifies exact offer") { messages.contains(.canvasVideoLost(id: id, generation: firstGeneration)) }
        precondition(phone.canvasRequested && phone.canvasFrames.value == nil)
        sender = CanvasVideoSender()
        offer(sender, generation: UUID())
        wait("replacement window on same control session") { phone.canvasFrames.value == frame }
        channel.send(.canvasStatus(id: id, message: "Geometry updated", ended: false, clearFrame: true,
                                   minimumRevision: 11))
        wait("geometry invalidation") { phone.canvasFrames.value == nil }
        sender.send(frame)
        let latest = CanvasVideoFrame(revision: 11, width: frame.width, height: frame.height, sps: frame.sps,
                                      pps: frame.pps, avcc: frame.avcc)
        sender.send(latest)
        wait("new revision after resize") { phone.canvasFrames.value == latest }
        phone.stopCanvas()
        wait("explicit stop on paired session") { messages.contains(.stopCanvas(id: id)) }
        precondition(!phone.canvasRequested && phone.canvasFrames.value == nil && phone.connected)
        sender.stop()
    }

    static func checkNowPlaying(_ phone: PadConnection, channel: PeerChannel) {
        let previous = channel.onMessage
        defer { channel.onMessage = previous }
        var subscriptions = 0
        channel.onMessage = {
            if $0 == .subscribeNowPlaying { subscriptions += 1 }
            previous($0)
        }
        func barrier(_ marker: String) {
            channel.send(.notice(marker))
            wait(marker) { phone.notice == marker }
        }
        let item = NowPlayingItem(title: "Test track", subtitle: "Artist", source: "Spotify",
                                  duration: 180, elapsed: 10, playing: true, rate: 1, artworkID: "cover-a")
        let cover = Data([0, 1, 2])
        channel.send(.nowPlaying(item))
        barrier("ignore unsolicited metadata")
        precondition(phone.nowPlaying == nil && subscriptions == 0)
        let welcome = WireMessage.welcome(aspectRatio: 1.6, supportsNowPlaying: true)
        channel.send(welcome)
        channel.send(welcome)
        wait("phone subscribed to Now Playing") { subscriptions == 1 }
        channel.send(.nowPlaying(item))
        channel.send(.nowPlayingArtwork(id: "cover-a", data: cover))
        wait("artwork and metadata received") { phone.nowPlayingArtwork == cover && phone.nowPlaying == item }
        let paused = NowPlayingItem(title: item.title, subtitle: item.subtitle, source: item.source,
                                    duration: 180, elapsed: 35, playing: false, rate: 0, artworkID: "cover-a")
        channel.send(.nowPlaying(paused))
        wait("seek and pause applied") { phone.nowPlaying == paused }
        precondition(phone.nowPlayingArtwork == cover)
        let live = NowPlayingItem(title: "Live video", subtitle: nil, source: "Chrome",
                                  duration: nil, elapsed: nil, playing: true, rate: nil, artworkID: "cover-b")
        channel.send(.nowPlaying(live))
        channel.send(.nowPlayingArtwork(id: "cover-a", data: cover))
        channel.send(.nowPlayingArtwork(id: "cover-b", data: Data(count: NowPlayingItem.maxArtworkBytes + 1)))
        barrier("changed source and skipped stale or oversized artwork")
        precondition(phone.nowPlaying == live && phone.nowPlayingArtwork == nil)
        channel.send(.nowPlaying(nil))
        barrier("system cleared Now Playing")
        precondition(phone.nowPlaying == nil && subscriptions == 1)
        channel.send(.nowPlaying(item))
        channel.send(.nowPlayingArtwork(id: "cover-a", data: cover))
        wait("active metadata before disconnect") { phone.nowPlayingArtwork == cover }
    }

    static func savedDirectInterface() -> String? {
        guard let data = PairingStore.data else { return nil }
        let saved = try? JSONDecoder().decode([String: String].self, from: data)
        return saved?["directInterface"]
    }

    static func wait(_ description: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(8)
        while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        precondition(condition(), description)
    }
}
