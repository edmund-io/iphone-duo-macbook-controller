import Foundation
import Network

// Localhost only. No Keychain entries, Bonjour announcements, or system input events.
@main
enum TransportTests {
    static func main() throws {
        try checkWelcomeCompatibility()
        let key = try DuoNetwork.newKey()
        precondition(DuoNetwork.decodeKey(DuoNetwork.displayKey(key)) == key)
        precondition(DuoNetwork.decodeKey("1234") == nil)
        let listener = try NWListener(using: DuoNetwork.parameters(key: key))
        var accepted: [PeerChannel] = []
        var authenticated = 0
        var received: [WireMessage] = []
        var closed = false
        var interruptedDrags = 0

        listener.newConnectionHandler = { connection in
            let peer = PeerChannel(connection)
            accepted.append(peer)
            peer.onReady = {
                authenticated += 1
                peer.send(.welcome(aspectRatio: 1.6, supportsNavigationGestures: true))
            }
            var held = false
            peer.onMessage = { [weak peer] message in
                received.append(message)
                if message == .input(.dragBegin) { held = true }
                if message == .input(.releaseAll) || message == .input(.dragEnd) { held = false }
                peer?.send(message)
            }
            peer.onClose = { _ in
                if held { interruptedDrags += 1 }
                closed = true
            }
            peer.start()
        }
        var listening = false
        listener.stateUpdateHandler = { state in
            if case .ready = state { listening = true }
        }
        listener.start(queue: .main)
        wait("listener ready") { listening }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: listener.port!)

        let client = PeerChannel(NWConnection(to: endpoint, using: DuoNetwork.parameters(key: key)))
        let actions: [WireMessage] = [.input(.dragBegin), .input(.move(dx: 1, dy: -2)), .input(.releaseAll)]
            + NavigationGesture.allCases.map { .input(.gesture($0)) }
        var replies: [WireMessage] = []
        client.onMessage = { replies.append($0) }
        client.start()
        wait("authenticated welcome") { replies == [.welcome(aspectRatio: 1.6, supportsNavigationGestures: true)] }
        actions.forEach(client.send)
        wait("ordered round trip") { Array(replies.dropFirst()) == actions }
        precondition(received == actions)
        client.close()
        wait("disconnect") { closed }

        let wrongKey = try DuoNetwork.newKey()
        let badClient = PeerChannel(NWConnection(to: endpoint, using: DuoNetwork.parameters(key: wrongKey)))
        var rejected = false
        badClient.onReady = { fatalError("A wrong pairing key connected") }
        badClient.onClose = { _ in rejected = true }
        badClient.start()
        wait("reject wrong pairing key") { rejected }
        precondition(authenticated == 1)

        let replacement = PeerChannel(NWConnection(to: endpoint, using: DuoNetwork.parameters(key: key)))
        var reconnected = false
        replacement.onMessage = { if case .welcome = $0 { reconnected = true } }
        replacement.start()
        wait("reconnect after failed handshake") { reconnected }
        precondition(authenticated == 2)
        replacement.close()

        // A suspended peer can leave TCP open. Stop answering heartbeats after starting a drag.
        let silent = NWConnection(to: endpoint, using: DuoNetwork.parameters(key: key))
        let body = try JSONEncoder().encode(WireMessage.input(.dragBegin))
        var size = UInt32(body.count).bigEndian
        let frame = withUnsafeBytes(of: &size) { Data($0) } + body
        silent.stateUpdateHandler = { [weak silent] state in
            if case .ready = state { silent?.send(content: frame, completion: .idempotent) }
        }
        silent.start(queue: .main)
        wait("silent peer started a drag") { received.count == actions.count + 1 }
        wait("heartbeat expiry released the drag") { interruptedDrags == 1 }
        silent.cancel()
        listener.cancel()
        accepted.forEach { $0.close() }
        print("Transport passed: key format, authenticated TLS, ordered messages, disconnect, wrong key, reconnect, silent-peer timeout.")
    }

    static func checkWelcomeCompatibility() throws {
        enum OriginalMessage: Codable, Equatable { case welcome(aspectRatio: Double) }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let original = OriginalMessage.welcome(aspectRatio: 1.6)
        let newPhoneWelcome = try decoder.decode(WireMessage.self, from: encoder.encode(original))
        precondition(newPhoneWelcome == .welcome(aspectRatio: 1.6, supportsNavigationGestures: nil))

        let updated = WireMessage.welcome(aspectRatio: 1.6, supportsNavigationGestures: true)
        let oldPhoneWelcome = try decoder.decode(OriginalMessage.self, from: encoder.encode(updated))
        precondition(oldPhoneWelcome == original)
    }

    static func wait(_ name: String, until condition: () -> Bool) {
        let limit = Date().addingTimeInterval(12)
        while !condition(), Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(condition(), "Timed out: \(name)")
    }
}
