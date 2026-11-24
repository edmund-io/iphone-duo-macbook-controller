import CryptoKit
import Foundation

/// Exchanged over the paired TLS session. A new offer always uses a new key;
/// the motion sequence never restarts while that key can encrypt notifications.
struct BluetoothAssistKey {
    static let characteristicUUID = UUID(uuidString: "C2843805-6A41-48B5-817E-05DA553919E8")!
    static let frameSize = 40
    private let secret: SymmetricKey
    private let motionKey: SymmetricKey
    private let proofKey: SymmetricKey

    init() { self.init(secret: SymmetricKey(size: .bits256)) }

    init?(data: Data) {
        guard data.count == 32 else { return nil }
        self.init(secret: SymmetricKey(data: data))
    }

    private init(secret: SymmetricKey) {
        self.secret = secret
        // Both peers derive their keys with this fixed v1 protocol salt.
        let salt = Data("DuoPad Bluetooth v1".utf8)
        motionKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt,
                                           info: Data("motion".utf8), outputByteCount: 32)
        proofKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: salt,
                                          info: Data("handshake".utf8), outputByteCount: 32)
    }

    var data: Data { secret.withUnsafeBytes { Data($0) } }

    func centralProof(_ challenge: UUID) -> Data {
        let nonce = withUnsafeBytes(of: challenge.uuid) { Data($0) }
        let tag = HMAC<SHA256>.authenticationCode(for: Data("central".utf8) + nonce, using: proofKey)
        return nonce + Data(tag)
    }

    func centralChallenge(_ frame: Data) -> UUID? {
        guard frame.count == 48 else { return nil }
        let nonce = frame.prefix(16)
        guard HMAC<SHA256>.isValidAuthenticationCode(frame.suffix(32), authenticating: Data("central".utf8) + nonce,
                                                    using: proofKey) else { return nil }
        return UUID(uuid: nonce.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
    }

    func peripheralProof(_ challenge: UUID) -> Data {
        let nonce = withUnsafeBytes(of: challenge.uuid) { Data($0) }
        return Data(HMAC<SHA256>.authenticationCode(for: Data("peripheral".utf8) + nonce, using: proofKey))
    }

    func verifiesPeripheralProof(_ frame: Data, challenge: UUID) -> Bool {
        let nonce = withUnsafeBytes(of: challenge.uuid) { Data($0) }
        return HMAC<SHA256>.isValidAuthenticationCode(frame, authenticating: Data("peripheral".utf8) + nonce,
                                                       using: proofKey)
    }

    func seal(sequence: UInt64, dx: Double, dy: Double) -> Data? {
        guard sequence < .max, dx.isFinite, dy.isFinite else { return nil }
        let header = withUnsafeBytes(of: sequence.bigEndian) { Data($0) }
        var coordinates = withUnsafeBytes(of: dx.bitPattern.bigEndian) { Data($0) }
        withUnsafeBytes(of: dy.bitPattern.bigEndian) { coordinates.append(contentsOf: $0) }
        guard let nonce = try? ChaChaPoly.Nonce(data: Data(repeating: 0, count: 4) + header),
              let box = try? ChaChaPoly.seal(coordinates, using: motionKey, nonce: nonce, authenticating: header)
        else { return nil }
        return header + box.ciphertext + box.tag
    }

    func open(_ frame: Data) -> (sequence: UInt64, dx: Double, dy: Double)? {
        guard frame.count == Self.frameSize else { return nil }
        let header = frame.prefix(8)
        guard let nonce = try? ChaChaPoly.Nonce(data: Data(repeating: 0, count: 4) + header),
              let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: frame.dropFirst(8).prefix(16),
                                                   tag: frame.suffix(16)),
              let coordinates = try? ChaChaPoly.open(box, using: motionKey, authenticating: header)
        else { return nil }
        let sequence = header.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
        let (dx, dy) = coordinates.withUnsafeBytes { bytes in
            (Double(bitPattern: bytes.loadUnaligned(as: UInt64.self).bigEndian),
             Double(bitPattern: bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self).bigEndian))
        }
        guard sequence < .max, dx.isFinite, dy.isFinite else { return nil }
        return (sequence, dx, dy)
    }
}

/// Merges one reliable, ordered copy of every control and an optional Bluetooth
/// copy of ordinary motion. Used only on the receiver's serial executor.
struct OrderedControls {
    enum SequenceError: Error { case unexpectedPrimary, mismatchedCopy }

    private var nextPrimary: UInt64 = 0
    private var nextToApply: UInt64 = 0
    // Keep early copies until the reliable stream confirms them. This also bounds
    // memory if Wi-Fi stalls while Bluetooth continues to deliver new samples.
    private var bluetooth: [UInt64: SessionControl] = [:]
    private static let window: UInt64 = 256

    mutating func receivePrimary(sequence: UInt64, control: SessionControl) throws -> [SessionControl] {
        guard sequence == nextPrimary, sequence < .max else { throw SequenceError.unexpectedPrimary }
        if let copy = bluetooth[sequence], copy != control { throw SequenceError.mismatchedCopy }
        bluetooth.removeValue(forKey: sequence)
        nextPrimary += 1
        return sequence == nextToApply ? drain(first: control) : []
    }

    mutating func receiveBluetooth(sequence: UInt64, dx: Double, dy: Double) -> [SessionControl] {
        guard sequence >= nextToApply, sequence < .max, sequence - nextPrimary < Self.window,
              dx.isFinite, dy.isFinite, bluetooth[sequence] == nil else { return [] }
        let control = SessionControl.input(.move(dx: dx, dy: dy))
        bluetooth[sequence] = control
        return sequence == nextToApply ? drain(first: control) : []
    }

    private mutating func drain(first: SessionControl) -> [SessionControl] {
        var ready = [first]
        nextToApply += 1
        while let next = bluetooth[nextToApply] {
            ready.append(next)
            nextToApply += 1
        }
        return ready
    }
}
