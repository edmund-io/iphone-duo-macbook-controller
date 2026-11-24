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
        first.stop()

        let initialAttempts = DuoNetwork.attempts
        first.start()
        precondition(DuoNetwork.attempts == initialAttempts + 1, "Try the saved route before Bonjour reports new results")
        wait("foreground restores the direct session") { first.connected && assistRequests == 2 }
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
        print("Reconnect passed: pair once, foreground, connection loss, Keychain unlock and retry, direct assist requests, and forget.")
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
