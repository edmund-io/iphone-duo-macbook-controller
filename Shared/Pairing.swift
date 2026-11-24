import Foundation
import Network
import Security

enum DuoNetwork {
    // Existing versions discover and authenticate using these original v1 identifiers.
    static let serviceType = "_duopad._tcp"
    static let directServiceType = "_duopad-p2p._tcp"
    static let keyLength = 16

    // Network.framework's .wifi also covers the router interface. These are
    // the Apple peer-to-peer interfaces observed on the two target devices.
    static func isDirectInterface(_ interface: NWInterface) -> Bool {
        interface.type == .wifi && (interface.name.hasPrefix("awdl") || interface.name.hasPrefix("llw"))
    }

    static func isDirectPath(_ path: NWPath?) -> Bool {
        guard let path, path.status == .satisfied else { return false }
        if let interface = path.localEndpoint?.interface { return isDirectInterface(interface) }
        return !path.availableInterfaces.isEmpty && path.availableInterfaces.allSatisfy(isDirectInterface)
    }

    static func newKey() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: keyLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw PairingStore.error(status) }
        return Data(bytes)
    }

    static func displayKey(_ data: Data) -> String {
        let bytes = data.map { String(format: "%02X", $0) }
        return stride(from: 0, to: bytes.count, by: 2)
            .map { bytes[$0..<min($0 + 2, bytes.count)].joined() }
            .joined(separator: "-")
    }

    static func decodeKey(_ text: String) -> Data? {
        let digits = text.filter { !$0.isWhitespace && $0 != "-" }
        guard digits.utf8.count == keyLength * 2,
              digits.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        var bytes = Data()
        var index = digits.startIndex
        while index < digits.endIndex {
            let end = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<end], radix: 16) else { return nil }
            bytes.append(byte)
            index = end
        }
        return bytes
    }

    // Both endpoints authenticate with the random secret exchanged on first pairing.
    static func parameters(key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("DuoPad-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, identity as __DispatchData)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.serviceClass = .responsiveData
        parameters.includePeerToPeer = false
        return parameters
    }
}

enum PairingStore {
    private static var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "io.edmund.duotrackpad",
         kSecAttrAccount as String: "local-pairing-v1"]
    }

    static func error(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error (\(status))."])
    }

    static func read() throws -> Data? {
        var query = item
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw error(status) }
        return data
    }

    static func save(_ data: Data) throws {
        var attributes: [String: Any] = [kSecValueData as String: data]
        #if os(iOS)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        let status = SecItemUpdate(item as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let inserted = SecItemAdd(item.merging(attributes) { _, new in new } as CFDictionary, nil)
            guard inserted == errSecSuccess else { throw error(inserted) }
        } else if status != errSecSuccess { throw error(status) }
    }

    static func remove() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw error(status) }
    }
}
