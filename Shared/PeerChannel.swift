import Foundation
import Network

/// An ordered, length-prefixed message stream. Callbacks and connection state live on the main queue.
final class PeerChannel {
    var onReady: () -> Void = {}
    var onMessage: (WireMessage) -> Void = { _ in }
    // A receiver with a second input path merges the original wire messages
    // first, then passes each ordered control to deliverReceived for coalescing.
    var onWireMessage: ((WireMessage) -> Void)?
    var onClose: (String?) -> Void = { _ in }
    var onRouteChange: (String?) -> Void = { _ in }
    private(set) var routeLabel: String?

    private let connection: NWConnection
    var activeInterface: NWInterface? {
        guard let path = connection.currentPath else { return nil }
        return path.localEndpoint?.interface ?? path.remoteEndpoint?.interface ??
            (path.availableInterfaces.count == 1 ? path.availableInterfaces.first : nil)
    }
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var buffer = Data()
    private var ready = false
    private var closed = false
    private var pendingSends = 0
    private var pendingSamples = 0
    private var waitingMotion: Motion?
    private var dragging = false
    private let coalesceReceivedMotion: Bool
    private var receivingDrag = false
    private var lastDeliveredMotion: Motion?
    private var receiveDeadline: DispatchTime = .now()
    private var receivedTail: Motion?
    private var tailWork: DispatchWorkItem?
    private var watchdog: DispatchSourceTimer?
    private var lastReceived = ProcessInfo.processInfo.systemUptime
    private static let maxMessage = 1_048_576

    init(_ connection: NWConnection, coalesceReceivedMotion: Bool = false) {
        self.connection = connection
        self.coalesceReceivedMotion = coalesceReceivedMotion
    }

    func start() {
        lastReceived = ProcessInfo.processInfo.systemUptime
        connection.pathUpdateHandler = { [weak self] path in self?.updateRoute(path) }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !closed else { return }
            switch state {
            case .ready:
                ready = true
                updateRoute(connection.currentPath)
                lastReceived = ProcessInfo.processInfo.systemUptime
                receive()
                onReady()
            case .failed(let error):
                finish(error.localizedDescription)
            case .cancelled:
                finish(nil)
            default: break
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - lastReceived
            if elapsed >= (ready ? 4 : 10) {
                finish(ready ? "Connection lost." : "Connection timed out. Check the network and pairing key.")
            } else if ready && elapsed >= 1 {
                send(.ping)
            }
        }
        watchdog = timer
        timer.resume()
        connection.start(queue: .main)
    }

    private func updateRoute(_ path: NWPath?) {
        guard !closed else { return }
        let label = Self.routeLabel(for: path)
        guard label != routeLabel else { return }
        routeLabel = label
        onRouteChange(label)
    }

    static func routeLabel(for path: NWPath?) -> String? {
        guard let path, path.status == .satisfied else { return nil }
        // A scoped local address identifies the interface carrying this socket.
        // availableInterfaces can include other routes to the same Mac.
        switch path.localEndpoint?.interface?.type {
        case .wiredEthernet: return "USB‑C"
        case .wifi: return "Wi‑Fi"
        case .none:
            if path.usesInterfaceType(.wiredEthernet) { return "USB‑C" }
            if path.usesInterfaceType(.wifi) { return "Wi‑Fi" }
            return "Network"
        default: return "Network"
        }
    }

    func send(_ message: WireMessage) {
        guard ready, !closed else { return }
        // A stalled LAN must not replay seconds of old pointer events when it recovers.
        guard pendingSamples < 256 else {
            finish("The connection could not keep up with input.")
            return
        }
        pendingSamples += 1
        // The first samples go straight to the wire. Only combine motion while
        // Network.framework is still processing two earlier writes.
        if pendingSends >= 2, let motion = Motion(message, dragging: dragging) {
            if waitingMotion?.append(motion) == true { return }
            flushMotion()
            waitingMotion = motion
            return
        }
        flushMotion()
        switch message {
        case .input(.dragBegin): dragging = true
        case .input(.dragEnd), .input(.releaseAll): dragging = false
        default: break
        }
        write(message, samples: 1)
    }

    private func flushMotion() {
        guard let motion = waitingMotion else { return }
        waitingMotion = nil
        write(motion.message, samples: motion.samples)
    }

    private func write(_ message: WireMessage, samples: Int) {
        guard !closed else { return }
        guard let payload = try? encoder.encode(message), payload.count <= Self.maxMessage else {
            finish("The message exceeded the connection limit.")
            return
        }
        var length = UInt32(payload.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(payload)
        pendingSends += 1
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            pendingSends -= 1
            pendingSamples -= samples
            if let error { finish(error.localizedDescription) }
            else if pendingSends < 2 { flushMotion() }
        })
    }

    func close() { finish(nil) }

    private func receive() {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            guard let self, !closed else { return }
            if let data {
                buffer.append(data)
                while !closed && buffer.count >= 4 {
                    let length = buffer.prefix(4).reduce(0) { $0 * 256 + Int($1) }
                    guard length > 0, length <= Self.maxMessage else {
                        finish("Invalid message length.")
                        return
                    }
                    guard buffer.count >= length + 4 else { break }
                    let body = buffer.dropFirst(4).prefix(length)
                    guard let message = try? decoder.decode(WireMessage.self, from: body) else {
                        finish("Incompatible message. Update the controller on your Duo and the receiver on your Mac.")
                        return
                    }
                    buffer.removeFirst(4 + length)
                    lastReceived = ProcessInfo.processInfo.systemUptime
                    switch message {
                    case .ping: send(.pong)
                    case .pong: break
                    default:
                        if let onWireMessage { onWireMessage(message) }
                        else { deliverReceived(message) }
                    }
                }
            }
            if let error { finish(error.localizedDescription) }
            else if complete { finish(nil) }
            else { receive() }
        }
    }

    // Wi-Fi can deliver several display frames of movement together. The Mac
    // posts the first one immediately, then combines only the next 2 ms of a
    // compatible run. Ordinary 60/120/240 Hz arrivals take the immediate path.
    func deliverReceived(_ message: WireMessage, at now: DispatchTime = .now()) {
        guard !closed else { return }
        guard coalesceReceivedMotion else { onMessage(message); return }
        let motion = Motion(message, dragging: receivingDrag)
        if now < receiveDeadline, let motion, lastDeliveredMotion?.canAppend(motion) == true {
            if receivedTail?.append(motion) == true { return }
            if receivedTail == nil {
                receivedTail = motion
                let work = DispatchWorkItem { [weak self] in self?.flushReceivedTail() }
                tailWork = work
                DispatchQueue.main.asyncAfter(deadline: receiveDeadline, execute: work)
                return
            }
        }
        flushReceivedTail()
        guard !closed else { return }
        switch message {
        case .input(.dragBegin): receivingDrag = true
        case .input(.dragEnd), .input(.releaseAll): receivingDrag = false
        default: break
        }
        lastDeliveredMotion = motion
        receiveDeadline = now + .milliseconds(2)
        onMessage(message)
    }

    private func flushReceivedTail() {
        guard let tail = receivedTail else { return }
        receivedTail = nil
        tailWork?.cancel()
        tailWork = nil
        lastDeliveredMotion = tail
        receiveDeadline = .now() + .milliseconds(2)
        onMessage(tail.message)
    }

    private func finish(_ reason: String?) {
        guard !closed else { return }
        closed = true
        waitingMotion = nil
        receivedTail = nil
        tailWork?.cancel()
        tailWork = nil
        watchdog?.cancel()
        watchdog = nil
        connection.pathUpdateHandler = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose(reason)
    }

    /// A queued run of ordinary cursor or scroll deltas. Keep turns, drag paths,
    /// Pencil samples, and gesture boundaries as individual events.
    private struct Motion {
        enum Kind: Equatable { case cursor, scroll(ScrollPhase?) }
        let kind: Kind
        var dx: Double
        var dy: Double
        var samples = 1

        init?(_ message: WireMessage, dragging: Bool) {
            switch message {
            case let .input(.move(x, y)) where !dragging:
                (kind, dx, dy) = (.cursor, x, y)
            case let .input(.scroll(x, y, phase)) where phase == nil || phase == .changed:
                (kind, dx, dy) = (.scroll(phase), x, y)
            default: return nil
            }
            guard dx.isFinite, dy.isFinite else { return nil }
        }

        func canAppend(_ next: Motion) -> Bool {
            let dot = dx * next.dx + dy * next.dy
            let cross = dx * next.dy - dy * next.dx
            // Within about 15 degrees of the accumulated direction. A horizontal
            // movement followed by a vertical one must still turn the corner.
            return kind == next.kind && dx * next.dx >= 0 && dy * next.dy >= 0
                && abs(cross) <= 0.268 * dot
                && abs(dx + next.dx) <= 65_535 && abs(dy + next.dy) <= 65_535
        }

        mutating func append(_ next: Motion) -> Bool {
            guard canAppend(next) else { return false }
            dx += next.dx
            dy += next.dy
            samples += 1
            return true
        }

        var message: WireMessage {
            switch kind {
            case .cursor: return .input(.move(dx: dx, dy: dy))
            case .scroll(let phase): return .input(.scroll(dx: dx, dy: dy, phase: phase))
            }
        }
    }
}
