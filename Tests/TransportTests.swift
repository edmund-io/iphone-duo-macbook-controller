import Foundation
import Network

// Localhost only. No Keychain entries, Bonjour announcements, or system input events.
@main
enum TransportTests {
    static func main() throws {
        let key = try DuoNetwork.newKey()
        precondition(DuoNetwork.decodeKey(DuoNetwork.displayKey(key)) == key)
        precondition(DuoNetwork.decodeKey("1234") == nil)
        let listener = try NWListener(using: DuoNetwork.parameters(key: key))
        var accepted: [PeerChannel] = []
        var authenticated = 0
        var received: [WireMessage] = []
        var closed = false

        listener.newConnectionHandler = { connection in
            let peer = PeerChannel(connection)
            accepted.append(peer)
            peer.onReady = {
                authenticated += 1
                peer.send(.welcome(aspectRatio: 1.6))
            }
            peer.onMessage = { message in
                received.append(message)
                peer.send(message)
            }
            peer.onClose = { _ in closed = true }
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
        var replies: [WireMessage] = []
        client.onMessage = { replies.append($0) }
        client.start()
        wait("authenticated welcome") { replies == [.welcome(aspectRatio: 1.6)] }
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
        listener.cancel()
        accepted.forEach { $0.close() }
        print("Transport passed: key format, authenticated TLS, ordered messages, disconnect, wrong key, reconnect.")
    }

    static func wait(_ name: String, until condition: () -> Bool) {
        let limit = Date().addingTimeInterval(12)
        while !condition(), Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(condition(), "Timed out: \(name)")
    }
}
