import Foundation
import Network

/// Each independently decodable H.264 frame contains a 4-byte-length-prefixed AVCC access unit.
struct CanvasVideoFrame: Equatable {
    let revision: UInt64
    let width: Int
    let height: Int
    let sps: Data
    let pps: Data
    let avcc: Data

    static let maximumBytes = 4 * 1024 * 1024

    private var valid: Bool {
        guard (1...4096).contains(width), (1...4096).contains(height), width * height <= 8_400_000,
              (1...4096).contains(sps.count), (1...4096).contains(pps.count),
              sps.first.map({ $0 & 31 == 7 }) == true, pps.first.map({ $0 & 31 == 8 }) == true,
              (5...Self.maximumBytes).contains(avcc.count),
              16 + sps.count + pps.count + avcc.count <= Self.maximumBytes else { return false }
        var offset = 0
        var hasIDR = false
        while offset < avcc.count {
            guard offset + 4 <= avcc.count else { return false }
            let size = Int(avcc.bigInteger(UInt32.self, at: offset))
            offset += 4
            guard size > 0, size <= avcc.count - offset else { return false }
            if avcc[avcc.startIndex + offset] & 31 == 5 { hasIDR = true }
            offset += size
        }
        return hasIDR
    }

    func packet() -> Data? {
        guard valid else { return nil }
        let count = 16 + sps.count + pps.count + avcc.count
        var packet = Data(capacity: count + 4)
        packet.appendBig(UInt32(count))
        packet.appendBig(revision)
        packet.appendBig(UInt16(width))
        packet.appendBig(UInt16(height))
        packet.appendBig(UInt16(sps.count))
        packet.appendBig(UInt16(pps.count))
        packet.append(sps)
        packet.append(pps)
        packet.append(avcc)
        return packet
    }

    static func decode(_ body: Data) -> CanvasVideoFrame? {
        guard (16...maximumBytes).contains(body.count) else { return nil }
        let spsEnd = 16 + Int(body.bigInteger(UInt16.self, at: 12))
        let ppsEnd = spsEnd + Int(body.bigInteger(UInt16.self, at: 14))
        guard ppsEnd < body.count else { return nil }
        let i = body.startIndex
        let frame = CanvasVideoFrame(revision: body.bigInteger(UInt64.self, at: 0),
                                     width: Int(body.bigInteger(UInt16.self, at: 8)),
                                     height: Int(body.bigInteger(UInt16.self, at: 10)),
                                     sps: Data(body[i+16..<i+spsEnd]), pps: Data(body[i+spsEnd..<i+ppsEnd]),
                                     avcc: Data(body[i+ppsEnd..<body.endIndex]))
        return frame.valid ? frame : nil
    }
}

private extension Data {
    mutating func appendBig<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    func bigInteger<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        withUnsafeBytes { T(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
}

/// An unadvertised, one-use TLS-PSK listener. A fresh key is offered over the paired input session.
/// Acknowledging frames on receipt prevents a fast encoder from building a TCP backlog on a slow route.
final class CanvasVideoSender {
    typealias Encode = (@escaping (CanvasVideoFrame?) -> Void) -> Void
    private let queue = DispatchQueue(label: "io.edmund.iphone-duo-macbook-controller.window-video.send", qos: .userInitiated)
    private var listener: NWListener?
    private var connecting: [UUID: NWConnection] = [:]
    private var connection: NWConnection?
    private var pending: Encode?
    private var busy = false
    private var stopped = false
    private var onFailure: ((String) -> Void)?
    private var timeout: DispatchWorkItem?

    func start(interface: NWInterface?, direct: Bool, onOffer: @escaping (UInt16, Data) -> Void,
               onReady: @escaping () -> Void, onFailure: @escaping (String) -> Void) {
        queue.async { [self] in
            guard !self.stopped, self.listener == nil, self.connection == nil else { return }
            self.onFailure = onFailure
            do {
                let key = try DuoNetwork.newKey()
                let parameters = DuoNetwork.parameters(key: key)
                parameters.includePeerToPeer = direct
                parameters.requiredInterface = interface
                // Keep the interactive input socket at its higher responsive-data priority.
                parameters.serviceClass = .bestEffort
                let listener = try NWListener(using: parameters)
                self.listener = listener
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        guard let port = listener.port?.rawValue else { self.finish("Couldn’t open a window preview port."); return }
                        DispatchQueue.main.async { onOffer(port, key) }
                    case .failed: self.finish("Couldn’t open the window preview connection.")
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self] socket in
                    guard let self, !self.stopped, self.connection == nil, self.connecting.count < 4 else {
                        socket.cancel()
                        return
                    }
                    let attempt = UUID()
                    self.connecting[attempt] = socket
                    socket.stateUpdateHandler = { [weak self, weak socket] state in
                        guard let self, let socket, !self.stopped else { return }
                        switch state {
                        case .ready:
                            guard self.connecting.removeValue(forKey: attempt) != nil, self.connection == nil else { return }
                            self.connection = socket
                            self.listener?.cancel()
                            self.listener = nil
                            self.cancelCandidates()
                            self.timeout?.cancel()
                            self.timeout = nil
                            DispatchQueue.main.async(execute: onReady)
                            self.drain()
                        case .failed, .cancelled:
                            if self.connection === socket { self.finish("The window preview disconnected.") }
                            else { self.connecting.removeValue(forKey: attempt)?.cancel() }
                        default: break
                        }
                    }
                    socket.start(queue: self.queue)
                }
                self.armTimeout(seconds: 15, message: "The Duo couldn’t connect to the window preview.")
                listener.start(queue: self.queue)
            } catch { self.finish("Couldn’t start the window preview. \(error.localizedDescription)") }
        }
    }

    func submitLatest(_ encode: @escaping Encode) {
        queue.async {
            guard !self.stopped else { return }
            self.pending = encode
            self.drain()
        }
    }

    func send(_ frame: CanvasVideoFrame) { submitLatest { $0(frame) } }

    private func drain() {
        guard !stopped, !busy, let socket = connection, let encode = pending else { return }
        pending = nil
        busy = true
        encode { [weak self, weak socket] frame in
            guard let self, let socket else { return }
            self.queue.async { [self] in
                guard !self.stopped, self.connection === socket else { return }
                guard let frame else { self.busy = false; self.drain(); return }
                guard let packet = frame.packet() else { self.finish("The window preview encoder produced an unsupported frame."); return }
                self.armTimeout(seconds: 8, message: "The window preview stopped responding.")
                socket.send(content: packet, completion: .contentProcessed { [weak self] error in
                    if error != nil { self?.finish("Couldn’t send the window preview.") }
                })
                socket.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] data, _, complete, error in
                    guard let self, !self.stopped else { return }
                    guard data == Data([1]), !complete, error == nil else { self.finish("The window preview disconnected."); return }
                    self.timeout?.cancel()
                    self.timeout = nil
                    self.busy = false
                    self.drain()
                }
            }
        }
    }

    private func armTimeout(seconds: Int, message: String) {
        timeout?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.finish(message) }
        timeout = item
        queue.asyncAfter(deadline: .now() + .seconds(seconds), execute: item)
    }

    func stop() { queue.async { self.finish(nil) } }

    private func cancelCandidates() {
        let candidates = connecting.values
        connecting.removeAll()
        for socket in candidates { socket.cancel() }
    }

    private func finish(_ message: String?) {
        guard !stopped else { return }
        stopped = true
        timeout?.cancel()
        timeout = nil
        listener?.cancel()
        listener = nil
        cancelCandidates()
        connection?.cancel()
        connection = nil
        pending = nil
        if let message, let onFailure { DispatchQueue.main.async { onFailure(message) } }
        onFailure = nil
    }
}

final class CanvasVideoReceiver {
    private let queue = DispatchQueue(label: "io.edmund.iphone-duo-macbook-controller.window-video.receive", qos: .userInitiated)
    private let socket: NWConnection
    private let onFrame: (CanvasVideoFrame) -> Void
    private let onFailure: (String) -> Void
    private var stopped = false

    init?(controlPath: NWPath?, interface: NWInterface?, port: UInt16, key: Data,
          onFrame: @escaping (CanvasVideoFrame) -> Void, onFailure: @escaping (String) -> Void) {
        guard port != 0, let port = NWEndpoint.Port(rawValue: port), key.count == 16,
              case let .hostPort(host, _)? = controlPath?.remoteEndpoint else { return nil }
        let parameters = DuoNetwork.parameters(key: key)
        let scope = controlPath?.localEndpoint?.interface ?? controlPath?.remoteEndpoint?.interface ?? interface
        parameters.requiredInterface = scope
        parameters.includePeerToPeer = DuoNetwork.isDirectPath(controlPath)
        parameters.serviceClass = .bestEffort
        socket = NWConnection(host: host, port: port, using: parameters)
        self.onFrame = onFrame
        self.onFailure = onFailure
    }

    func start() {
        queue.async { [self] in
            guard !self.stopped else { return }
            self.socket.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped else { return }
                switch state {
                case .ready: self.receiveHeader()
                case .waiting, .failed, .cancelled: self.finish("The window preview disconnected.")
                default: break
                }
            }
            self.socket.start(queue: self.queue)
        }
    }

    private func receiveHeader() {
        socket.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, error in
            guard let self, !self.stopped else { return }
            guard error == nil, let data, data.count == 4 else { self.finish("The window preview disconnected."); return }
            let length = Int(data.bigInteger(UInt32.self, at: 0))
            guard (16...CanvasVideoFrame.maximumBytes).contains(length) else { self.finish("Invalid window preview length."); return }
            self.receiveBody(length)
        }
    }

    private func receiveBody(_ length: Int) {
        socket.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            guard let self, !self.stopped else { return }
            guard error == nil, let data, data.count == length, let frame = CanvasVideoFrame.decode(data) else {
                self.finish("The window preview frame was incomplete or invalid.")
                return
            }
            // Only one callback can wait for the UI, even if the app briefly stalls.
            DispatchQueue.main.async { [self] in
                self.onFrame(frame)
                self.queue.async { [self] in
                    guard !self.stopped else { return }
                    self.socket.send(content: Data([1]), completion: .contentProcessed { [weak self] error in
                        guard let self, !self.stopped else { return }
                        if error != nil { self.finish("Couldn’t acknowledge the window preview.") }
                        else { self.receiveHeader() }
                    })
                }
            }
        }
    }

    func stop() { queue.async { self.finish(nil) } }

    private func finish(_ message: String?) {
        guard !stopped else { return }
        stopped = true
        socket.cancel()
        if let message { DispatchQueue.main.async { self.onFailure(message) } }
    }
}
