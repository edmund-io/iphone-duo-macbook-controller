import Foundation
import Network

@main
enum CanvasVideoTests {
    static func frame(_ id: UInt64, bytes: Int = 50) -> CanvasVideoFrame {
        var length = UInt32(bytes).bigEndian
        var accessUnit = withUnsafeBytes(of: &length) { Data($0) }
        accessUnit.append(0x65)
        accessUnit.append(Data(repeating: 0xff, count: bytes - 1))
        return CanvasVideoFrame(revision: id, width: 1400, height: 854, sps: Data([0x67, 42]),
                                pps: Data([0x68, 12]), avcc: accessUnit)
    }

    static func main() throws {
        let sample = frame(9, bytes: 350_000)
        let body = sample.packet()!.dropFirst(4)
        precondition(CanvasVideoFrame.decode(body) == sample)
        precondition(CanvasVideoFrame.decode(body.dropLast()) == nil)
        for count in 0..<16 { precondition(CanvasVideoFrame.decode(Data(repeating: 0, count: count)) == nil) }
        var damaged = Data(body)
        damaged[12] = 0xff
        precondition(CanvasVideoFrame.decode(damaged) == nil)
        damaged = Data(body)
        damaged[24] = 0x61 // dependent P-slice rather than a self-contained IDR
        precondition(CanvasVideoFrame.decode(damaged) == nil)

        enum OldWelcome: Codable, Equatable {
            case welcome(aspectRatio: Double, supportsNavigationGestures: Bool?, supportsBluetoothAssist: Bool?)
        }
        let old = OldWelcome.welcome(aspectRatio: 1.6, supportsNavigationGestures: true, supportsBluetoothAssist: true)
        let new = WireMessage.welcome(aspectRatio: 1.6, supportsNavigationGestures: true, supportsBluetoothAssist: true,
                                      supportsWindowCanvas: true)
        let legacyPayload = try JSONEncoder().encode(old)
        let currentPayload = try JSONEncoder().encode(new)
        let oldDecoded = try JSONDecoder().decode(OldWelcome.self, from: currentPayload)
        let newDecoded = try JSONDecoder().decode(WireMessage.self, from: legacyPayload)
        precondition(oldDecoded == old)
        precondition(newDecoded == .welcome(aspectRatio: 1.6, supportsNavigationGestures: true, supportsBluetoothAssist: true))

        // Use a real resolved control path, then negotiate an independent TLS preview on its loopback interface.
        let controlKey = try DuoNetwork.newKey()
        let controlParameters = DuoNetwork.parameters(key: controlKey)
        controlParameters.requiredInterfaceType = .loopback
        controlParameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: controlParameters)
        var peer: PeerChannel?
        var listening = false
        listener.stateUpdateHandler = { if case .ready = $0 { listening = true } }
        listener.newConnectionHandler = { socket in
            let channel = PeerChannel(socket)
            peer = channel
            channel.onMessage = { [weak channel] message in channel?.send(message) }
            channel.start()
        }
        listener.start(queue: .main)
        wait("control listener") { listening }
        let control = NWConnection(host: "127.0.0.1", port: listener.port!, using: DuoNetwork.parameters(key: controlKey))
        let input = PeerChannel(control)
        var controlReady = false
        input.onReady = { controlReady = true }
        input.start()
        wait("control path") { controlReady && peer != nil }
        let interface = control.currentPath?.availableInterfaces.first { $0.type == .loopback }
        precondition(interface != nil)
        let sender = CanvasVideoSender()
        var offer: (UInt16, Data)?
        var authenticated = false
        var failures: [String] = []
        sender.start(interface: interface, direct: false, onOffer: { offer = ($0, $1) },
                     onReady: { authenticated = true }, onFailure: { failures.append($0) })
        var encoded: [Int] = [] // These callbacks always run on the media queue; checked after deliveries.
        for id in 1...5 {
            sender.submitLatest { done in
                encoded.append(id)
                done(frame(UInt64(id), bytes: 350_000))
            }
        }
        wait("dedicated unadvertised port") { offer != nil }
        let (port, key) = offer!

        let wrong = CanvasVideoReceiver(controlPath: control.currentPath, interface: interface, port: port,
                                       key: try DuoNetwork.newKey(), onFrame: { _ in fatalError("Unpaired viewer") },
                                       onFailure: { _ in failures.append("bad key") })!
        wrong.start()
        wait("video rejects wrong key") { failures.contains("bad key") }
        precondition(!authenticated)
        wrong.stop()

        var frames: [UInt64] = []
        let receiver = CanvasVideoReceiver(controlPath: control.currentPath, interface: interface, port: port,
                                          key: key, onFrame: { value in
            precondition(value == frame(value.revision, bytes: 350_000))
            frames.append(value.revision)
        }, onFailure: { failures.append($0) })!
        receiver.start()
        wait("latest waiting capture delivered") { frames == [5] }
        precondition(authenticated && encoded == [5])

        // All but the first and latest closures must be discarded *before* encoding.
        var firstCompletion: ((CanvasVideoFrame?) -> Void)?
        sender.submitLatest { done in DispatchQueue.main.async { firstCompletion = done } }
        wait("encoder started") { firstCompletion != nil }
        for id in 6...30 {
            sender.submitLatest { done in
                encoded.append(id)
                done(frame(UInt64(id), bytes: 350_000))
            }
        }
        firstCompletion?(frame(6, bytes: 350_000))
        wait("stationary tail after ACK") { frames == [5, 6, 30] }
        precondition(encoded == [5, 30])
        sender.stop()
        wait("video-only loss") { failures.count == 2 }
        precondition(control.currentPath?.status == .satisfied)
        receiver.stop()
        checkDelayedAcknowledgment(input: input, interface: interface!)
        peer?.close()
        input.close()
        listener.cancel()
        print("Window video passed: compatibility, bounded frames, scoped TLS, wrong key, and a 300 ms video hitch with independent Pencil input and latest-frame recovery.")
    }

    /// Stall the viewer *after* it has read a real frame. The authenticated input stream remains
    /// usable while new capture samples arrive, and the final sample is sent when the ACK resumes.
    static func checkDelayedAcknowledgment(input: PeerChannel, interface: NWInterface) {
        let sender = CanvasVideoSender()
        var offer: (UInt16, Data)?
        sender.start(interface: interface, direct: false, onOffer: { offer = ($0, $1) },
                     onReady: {}, onFailure: { fatalError($0) })
        wait("stalled viewer offer") { offer != nil }
        let (port, key) = offer!
        let params = DuoNetwork.parameters(key: key)
        params.requiredInterface = interface
        let viewer = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: params)
        var ready = false
        viewer.stateUpdateHandler = { if case .ready = $0 { ready = true } }
        viewer.start(queue: .main)
        wait("stalled viewer TLS handshake") { ready }
        defer { sender.stop(); viewer.cancel() }

        var encoded: [UInt64] = []
        func submit(_ revision: UInt64) {
            sender.submitLatest { finish in
                DispatchQueue.main.async {
                    encoded.append(revision)
                    finish(frame(revision))
                }
            }
        }
        submit(1)
        let first = readFrame(on: viewer)
        precondition(first == frame(1))

        let pencil: [WireMessage] = [.input(.windowPencilDown(revision: 1, x: 0.25, y: 0.5)),
                                     .input(.windowPencilMove(revision: 1, x: 0.35, y: 0.5)), .input(.pencilUp)]
        var echoes: [WireMessage] = []
        input.onMessage = { echoes.append($0) }
        pencil.forEach(input.send)
        for revision in 2...10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(25 * (revision - 2))) {
                submit(UInt64(revision))
            }
        }
        var delayElapsed = false
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(300)) { delayElapsed = true }
        wait("independent Pencil down/move/up returned while video ACK withheld") { delayElapsed && echoes == pencil }
        precondition(encoded == [1], "Network backpressure must drop superseded samples before encoding")

        viewer.send(content: Data([1]), completion: .idempotent)
        let newest = readFrame(on: viewer)
        precondition(newest == frame(10) && encoded == [1, 10], "Resume with the last actual capture even when no more samples arrive")
        viewer.send(content: Data([1]), completion: .idempotent)
    }

    private static func readFrame(on viewer: NWConnection) -> CanvasVideoFrame {
        var decoded: CanvasVideoFrame?
        viewer.receive(minimumIncompleteLength: 4, maximumLength: 4) { prefix, _, _, error in
            guard error == nil, let prefix, prefix.count == 4 else { fatalError("Missing video length") }
            let size = prefix.reduce(0) { ($0 << 8) + Int($1) }
            precondition((16...CanvasVideoFrame.maximumBytes).contains(size))
            viewer.receive(minimumIncompleteLength: size, maximumLength: size) { body, _, _, error in
                guard error == nil, let body, body.count == size else { fatalError("Incomplete video body") }
                decoded = CanvasVideoFrame.decode(body)
            }
        }
        wait("viewer read a complete frame") { decoded != nil }
        return decoded!
    }

    static func wait(_ name: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(7)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(condition(), name)
    }
}
