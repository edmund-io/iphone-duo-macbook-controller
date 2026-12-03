import Foundation

@main
enum AssistTests {
    static func main() throws {
        try legacyWelcome()
        framesAndProofs()
        try duplicatesAndBoundaries()
        try fallbackAndWindow()
        print("Bluetooth assist passed: peer proofs, authenticated motion, exact ordering and Wi-Fi fallback.")
    }

    static func legacyWelcome() throws {
        enum Previous: Codable, Equatable {
            case welcome(aspectRatio: Double, supportsNavigationGestures: Bool?)
        }
        let old = Previous.welcome(aspectRatio: 1.6, supportsNavigationGestures: true)
        let latest = WireMessage.welcome(aspectRatio: 1.6, supportsNavigationGestures: true, supportsBluetoothAssist: true)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let decodedOld = try decoder.decode(WireMessage.self, from: encoder.encode(old))
        let decodedNew = try decoder.decode(Previous.self, from: encoder.encode(latest))
        precondition(decodedOld == .welcome(aspectRatio: 1.6, supportsNavigationGestures: true))
        precondition(decodedNew == old)
    }

    static func framesAndProofs() {
        let sender = BluetoothAssistKey()
        let receiver = BluetoothAssistKey(data: sender.data)!
        let otherSession = BluetoothAssistKey()
        precondition(BluetoothAssistKey(data: Data(count: 31)) == nil)
        let dx = -Double.pi, dy = Double.leastNormalMagnitude
        let frame = sender.seal(sequence: 18, dx: dx, dy: dy)!
        let sample = receiver.open(frame)!
        precondition(sample.sequence == 18 && sample.dx.bitPattern == dx.bitPattern && sample.dy.bitPattern == dy.bitPattern)
        precondition(frame.count == BluetoothAssistKey.frameSize && otherSession.open(frame) == nil)
        precondition(receiver.open(frame.dropLast()) == nil && receiver.open(frame + Data([0])) == nil)
        for i in frame.indices {
            var changed = frame
            changed[i] ^= 1
            precondition(receiver.open(changed) == nil)
        }
        precondition(sender.seal(sequence: 1, dx: .nan, dy: 0) == nil)
        precondition(sender.seal(sequence: .max, dx: 0, dy: 1) == nil)

        let challenge = UUID()
        let request = receiver.centralProof(challenge)
        var modified = request
        modified[0] ^= 1
        precondition(request.count == 48 && sender.centralChallenge(request) == challenge)
        precondition(sender.centralChallenge(modified) == nil && otherSession.centralChallenge(request) == nil)
        let proof = sender.peripheralProof(challenge)
        precondition(proof.count == 32 && receiver.verifiesPeripheralProof(proof, challenge: challenge))
        precondition(!receiver.verifiesPeripheralProof(proof, challenge: UUID()))
        precondition(!otherSession.verifiesPeripheralProof(proof, challenge: challenge))
        precondition(!receiver.verifiesPeripheralProof(request.suffix(32), challenge: challenge))
        precondition(receiver.open(proof) == nil && sender.centralChallenge(frame) == nil)
    }

    static func duplicatesAndBoundaries() throws {
        let moves: [SessionControl] = [
            .input(.move(dx: 1, dy: 2)), .input(.click(count: 1)), .input(.move(dx: -3, dy: 4)),
            .input(.dragBegin), .input(.move(dx: 5, dy: 6)), .input(.dragEnd),
            .input(.scroll(dx: 7, dy: 8, phase: .changed)), .input(.gesture(.zoomIn)),
            .input(.pencilDown(x: 0.1, y: 0.2)), .input(.pencilMove(x: 0.2, y: 0.3)), .input(.pencilUp),
            .media(.playPause), .runShortcut("chosen"), .listShortcuts,
            .input(.insertText("field A")), .input(.editingKey(.tab)), .input(.insertText("field B")),
            .input(.move(dx: 1, dy: -1)), .input(.releaseAll)
        ]
        var order = OrderedControls()
        var received = order.receiveBluetooth(sequence: 0, dx: 1, dy: 2)
        precondition(received == [moves[0]])
        // Future Bluetooth movement waits for the preceding click and all intervening controls.
        let lastMove = UInt64(moves.count - 2)
        precondition(order.receiveBluetooth(sequence: lastMove, dx: 1, dy: -1).isEmpty)
        precondition(order.receiveBluetooth(sequence: 2, dx: -3, dy: 4).isEmpty)
        precondition(order.receiveBluetooth(sequence: 2, dx: -3, dy: 4).isEmpty)
        precondition(order.receiveBluetooth(sequence: 0, dx: 1, dy: 2).isEmpty)
        for (i, control) in moves.enumerated() {
            received += try order.receivePrimary(sequence: UInt64(i), control: control)
            if i == 1 { precondition(received == Array(moves.prefix(3))) }
            if i == 12 { precondition(received == Array(moves.prefix(13))) }
            let message = WireMessage.numberedControl(sequence: UInt64(i), control: control)
            let decoded = try JSONDecoder().decode(WireMessage.self, from: JSONEncoder().encode(message))
            precondition(decoded == message && SessionControl(message: control.message) == control)
        }
        precondition(received == moves)
        precondition(order.receiveBluetooth(sequence: lastMove, dx: 1, dy: -1).isEmpty)
    }

    static func fallbackAndWindow() throws {
        var order = OrderedControls()
        let motion = SessionControl.input(.move(dx: 1, dy: 0))
        // Let the primary stall. The bounded auxiliary lead eventually waits
        // for Wi-Fi; when it recovers, every subsequent real sample still applies.
        var result: [SessionControl] = []
        for seq: UInt64 in 0..<400 {
            result += order.receiveBluetooth(sequence: seq, dx: 1, dy: 0)
        }
        precondition(result.count == 256)
        for seq: UInt64 in 0..<600 {
            result += try order.receivePrimary(sequence: seq, control: motion)
        }
        precondition(result == Array(repeating: motion, count: 600))
        precondition(order.receiveBluetooth(sequence: .max, dx: 1, dy: 0).isEmpty)
        do {
            _ = try order.receivePrimary(sequence: 601, control: motion)
            preconditionFailure("A gap on the reliable stream must be rejected")
        } catch OrderedControls.SequenceError.unexpectedPrimary {}
        _ = order.receiveBluetooth(sequence: 600, dx: 3, dy: 0)
        do {
            _ = try order.receivePrimary(sequence: 600, control: motion)
            preconditionFailure("Mismatched copies must be rejected")
        } catch OrderedControls.SequenceError.mismatchedCopy {}
    }
}
