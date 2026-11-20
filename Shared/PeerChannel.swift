import Foundation
import Network

/// An ordered, length-prefixed message stream. Callbacks and connection state live on the main queue.
final class PeerChannel {
    var onReady: () -> Void = {}
    var onMessage: (WireMessage) -> Void = { _ in }
    var onClose: (String?) -> Void = { _ in }

    private let connection: NWConnection
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var buffer = Data()
    private var ready = false
    private var closed = false
    private var pendingSends = 0
    private var watchdog: DispatchSourceTimer?
    private var lastReceived = ProcessInfo.processInfo.systemUptime
    private static let maxMessage = 1_048_576

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        lastReceived = ProcessInfo.processInfo.systemUptime
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !closed else { return }
            switch state {
            case .ready:
                ready = true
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

    func send(_ message: WireMessage) {
        guard ready, !closed else { return }
        guard let payload = try? encoder.encode(message), payload.count <= Self.maxMessage else {
            finish("The message exceeded the connection limit.")
            return
        }
        // A stalled LAN must not replay seconds of old pointer events when it recovers.
        guard pendingSends < 256 else {
            finish("The connection could not keep up with input.")
            return
        }
        var length = UInt32(payload.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(payload)
        pendingSends += 1
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            pendingSends -= 1
            if let error { finish(error.localizedDescription) }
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
                        finish("Incompatible message. Update both Duo apps.")
                        return
                    }
                    buffer.removeFirst(4 + length)
                    lastReceived = ProcessInfo.processInfo.systemUptime
                    switch message {
                    case .ping: send(.pong)
                    case .pong: break
                    default: onMessage(message)
                    }
                }
            }
            if let error { finish(error.localizedDescription) }
            else if complete { finish(nil) }
            else { receive() }
        }
    }

    private func finish(_ reason: String?) {
        guard !closed else { return }
        closed = true
        watchdog?.cancel()
        watchdog = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        onClose(reason)
    }
}
