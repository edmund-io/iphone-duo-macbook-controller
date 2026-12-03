import Foundation
import Network

// Localhost only. No Keychain entries, Bonjour announcements, or system input events.
@main
enum TransportTests {
    static func main() throws {
        try checkWireCompatibility()
        checkReceivedBursts()
        try checkSessionHandoff()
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

        // Enqueue this burst in one turn, before any send completions can run.
        let baseline = received.count
        let forward = WireMessage.input(.move(dx: 1, dy: 2))
        let turn = WireMessage.input(.move(dx: 2, dy: 0))
        let reverse = WireMessage.input(.move(dx: -1, dy: -2))
        let scroll = WireMessage.input(.scroll(dx: 0.5, dy: 1.5, phase: .changed))
        let legacyScroll = WireMessage.input(.scroll(dx: 0.5, dy: 1.5))
        let boundaries: [WireMessage] = [.input(.dragBegin), forward, forward, .input(.dragEnd),
                                         .input(.pencilDown(x: 0, y: 0)), .input(.pencilMove(x: 0.2, y: 0.6)),
                                         .input(.pencilMove(x: 0.3, y: 0.7)), .input(.pencilUp),
                                         .input(.click(count: 1)), .input(.insertText("café")), .input(.editingKey(.tab)),
                                         .input(.insertText("第二 👋")), .input(.scroll(dx: 0, dy: 0, phase: .began))]
        let end: [WireMessage] = [.input(.scroll(dx: 0, dy: 0, phase: .ended)),
                                  .input(.scroll(dx: 0, dy: 0, phase: .began)), scroll,
                                  .input(.scroll(dx: 0, dy: 0, phase: .cancelled)), .input(.releaseAll)]
        // The first two moves start immediately. The following six share one frame.
        let movement = Array(repeating: forward, count: 8) + [turn, reverse]
        let scrolls = Array(repeating: scroll, count: 4) + [legacyScroll, legacyScroll]
        (movement + boundaries + scrolls + end).forEach(client.send)
        wait("burst delivered") { received.last == .input(.releaseAll) }
        let expectedMovement = [forward, forward, .input(.move(dx: 6, dy: 12)), turn, reverse]
        let expectedScrolls: [WireMessage] = [.input(.scroll(dx: 2, dy: 6, phase: .changed)),
                                              .input(.scroll(dx: 1, dy: 3))]
        precondition(Array(received.dropFirst(baseline)) == expectedMovement + boundaries + expectedScrolls + end)

        // The last buffered delta also flushes as writes complete with no subsequent input.
        let tailStart = received.count
        Array(repeating: forward, count: 12).forEach(client.send)
        wait("idle tail flushed") {
            received.dropFirst(tailStart).reduce(0) { sum, message in
                if case let .input(.move(dx, _)) = message { return sum + Int(dx) }
                return sum
            } == 12
        }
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
        let priorMessages = received.count
        let body = try JSONEncoder().encode(WireMessage.input(.dragBegin))
        var size = UInt32(body.count).bigEndian
        let frame = withUnsafeBytes(of: &size) { Data($0) } + body
        silent.stateUpdateHandler = { [weak silent] state in
            if case .ready = state { silent?.send(content: frame, completion: .idempotent) }
        }
        silent.start(queue: .main)
        wait("silent peer started a drag") { received.count == priorMessages + 1 }
        wait("heartbeat expiry released the drag") { interruptedDrags == 1 }
        silent.cancel()
        listener.cancel()
        accepted.forEach { $0.close() }
        print("Transport passed: scoped Bonjour routes, authenticated handoff, wire compatibility, ordered input, reconnect, and timeout.")
    }

    static func checkSessionHandoff() throws {
        let key = try DuoNetwork.newKey()
        let server = ReceiverServer()
        var held = false
        var releases = 0
        var inputs: [WireMessage] = []
        server.onConnectionChange = { connected in
            if held {
                releases += 1
                held = false
            }
            if connected { server.send(.welcome(aspectRatio: 1.6, supportsNavigationGestures: true)) }
        }
        server.onMessage = { message in
            if message == .input(.dragBegin) { held = true }
            inputs.append(message)
        }

        let listener = try NWListener(using: DuoNetwork.parameters(key: key))
        listener.newConnectionHandler = server.accept
        var listening = false
        listener.stateUpdateHandler = { if case .ready = $0 { listening = true } }
        listener.start(queue: .main)
        wait("handoff listener") { listening }
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: listener.port!)
        func makePeer(key: Data) -> PeerChannel {
            PeerChannel(NWConnection(to: endpoint, using: DuoNetwork.parameters(key: key)))
        }
        let socket = NWConnection(to: endpoint, using: DuoNetwork.parameters(key: key))
        let original = PeerChannel(socket)
        var retired = false
        original.onMessage = { [weak original] in
            if case .welcome = $0 { original?.send(.input(.dragBegin)) }
        }
        original.onClose = { _ in retired = true }
        original.start()
        wait("drag on original connection") { held }
        precondition(original.routeLabel != nil)
        // Network.framework supplies real interface objects. Exercise route construction using
        // the test's loopback interface without advertising a Bonjour service on the user's LAN.
        guard let loopback = socket.currentPath?.availableInterfaces.first(where: { $0.type == .loopback }) else {
            preconditionFailure("Expected a loopback interface for the localhost session")
        }
        let service = NWEndpoint.service(name: "Test Mac", type: DuoNetwork.serviceType, domain: "local.", interface: nil)
        let route = ConnectionRoute(endpoint: service, interface: loopback)
        let scoped = route.connection(key: key)
        precondition(scoped.endpoint.interface == loopback && scoped.parameters.requiredInterface == loopback)

        let rejected = makePeer(key: try DuoNetwork.newKey())
        var rejectedClosed = false
        rejected.onClose = { _ in rejectedClosed = true }
        rejected.start()
        wait("reject invalid replacement") { rejectedClosed }
        precondition(held && !retired && releases == 0)

        let replacement = makePeer(key: key)
        replacement.onMessage = { [weak replacement] in
            if case .welcome = $0 { replacement?.send(.input(.click(count: 1))) }
        }
        replacement.start()
        wait("authenticated handoff") { retired && inputs.last == .input(.click(count: 1)) }
        original.send(.input(.dragEnd))
        replacement.send(.input(.rightClick))
        wait("input from replacement") { inputs.last == .input(.rightClick) }
        precondition(inputs == [.input(.dragBegin), .input(.click(count: 1)), .input(.rightClick)])
        precondition(releases == 1 && !held)
        replacement.close()
        listener.cancel()
        server.stop()
    }

    static func checkWireCompatibility() throws {
        enum OriginalMessage: Codable, Equatable { case welcome(aspectRatio: Double) }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let original = OriginalMessage.welcome(aspectRatio: 1.6)
        let newPhoneWelcome = try decoder.decode(WireMessage.self, from: encoder.encode(original))
        precondition(newPhoneWelcome == .welcome(aspectRatio: 1.6, supportsNavigationGestures: nil))

        let updated = WireMessage.welcome(aspectRatio: 1.6, supportsNavigationGestures: true,
                                          supportsNowPlaying: true, supportsKeyboard: true)
        let oldPhoneWelcome = try decoder.decode(OriginalMessage.self, from: encoder.encode(updated))
        precondition(oldPhoneWelcome == original)

        enum V02Input: Codable, Equatable { case scroll(dx: Double, dy: Double) }
        enum V02Message: Codable, Equatable { case input(V02Input) }
        let legacyScroll = V02Message.input(.scroll(dx: -2.5, dy: 4))
        let decoded = try decoder.decode(WireMessage.self, from: encoder.encode(legacyScroll))
        precondition(decoded == .input(.scroll(dx: -2.5, dy: 4, phase: nil)))
        for phase in [ScrollPhase.began, .changed, .ended, .cancelled] {
            let dx = phase == .changed ? -2.5 : 0
            let dy = phase == .changed ? 4.0 : 0
            let current = WireMessage.input(.scroll(dx: dx, dy: dy, phase: phase))
            let oldReceiverScroll = try decoder.decode(V02Message.self, from: encoder.encode(current))
            precondition(oldReceiverScroll == .input(.scroll(dx: dx, dy: dy)))
        }
    }

    static func checkReceivedBursts() {
        func channel() -> PeerChannel {
            PeerChannel(NWConnection(host: "127.0.0.1", port: 1234, using: .tcp), coalesceReceivedMotion: true)
        }
        let peer = channel()
        var input: [WireMessage] = []
        peer.onMessage = { input.append($0) }
        let move = WireMessage.input(.move(dx: 1, dy: 2))
        var time = DispatchTime.now()
        for interval in [17, 8, 4, 4, 8, 17] {
            time = time + .milliseconds(interval)
            let count = input.count
            peer.deliverReceived(move, at: time)
            precondition(input.count == count + 1 && input.last == move, "Paced updates must post immediately")
        }
        time = time + .milliseconds(100)
        input.removeAll()
        for i in 0..<10 { peer.deliverReceived(move, at: time + .microseconds(i * 40)) }
        precondition(input == [move])
        let corner = WireMessage.input(.move(dx: -3, dy: 1))
        peer.deliverReceived(corner, at: time + .microseconds(500))
        precondition(input == [move, .input(.move(dx: 9, dy: 18)), corner])

        input.removeAll()
        let scroll = WireMessage.input(.scroll(dx: 1, dy: 1.5, phase: .changed))
        let began = WireMessage.input(.scroll(dx: 0, dy: 0, phase: .began))
        let ended = WireMessage.input(.scroll(dx: 0, dy: 0, phase: .ended))
        let controls: [WireMessage] = [ended, .input(.dragBegin), move, move, .input(.dragEnd),
                                       .input(.pencilDown(x: 0, y: 0)), .input(.pencilMove(x: 0.5, y: 0.6)),
                                       .input(.pencilMove(x: 0.6, y: 0.5)), .input(.pencilUp), .input(.releaseAll)]
        peer.deliverReceived(began, at: time)
        for _ in 0..<10 { peer.deliverReceived(scroll, at: time) }
        for control in controls { peer.deliverReceived(control, at: time) }
        precondition(input == [began, scroll, .input(.scroll(dx: 9, dy: 13.5, phase: .changed))] + controls)
        peer.close()

        // Exercise the actual main-queue trailing timer and cancellation path.
        let next = channel()
        input.removeAll()
        next.onMessage = { input.append($0) }
        let now = DispatchTime.now()
        for _ in 0..<10 { next.deliverReceived(move, at: now) }
        wait("received burst flushed without another event") { input == [move, .input(.move(dx: 9, dy: 18))] }
        next.onClose = { _ in input.append(.input(.releaseAll)) }
        next.deliverReceived(.input(.click(count: 1)))
        let beforeClose = DispatchTime.now()
        for _ in 0..<10 { next.deliverReceived(move, at: beforeClose) }
        next.close()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        precondition(input.suffix(3) == [.input(.click(count: 1)), move, .input(.releaseAll)],
                     "A disconnected receiver must discard its trailing motion")
    }

    static func wait(_ name: String, until condition: () -> Bool) {
        let limit = Date().addingTimeInterval(12)
        while !condition(), Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(condition(), "Timed out: \(name)")
    }
}
