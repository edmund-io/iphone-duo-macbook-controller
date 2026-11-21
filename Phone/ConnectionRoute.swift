import Foundation
import Network

/// A single advertised path to a receiver. A service name alone lets the OS pick Wi-Fi even with USB attached.
struct ConnectionRoute: Hashable {
    let endpoint: NWEndpoint
    let interface: NWInterface?

    var isDirect: Bool {
        guard case let .service(_, type, _, _) = endpoint, let interface else { return false }
        let directService = type.trimmingCharacters(in: CharacterSet(charactersIn: ".")) == DuoNetwork.directServiceType
        return directService && DuoNetwork.isDirectInterface(interface)
    }

    init(endpoint: NWEndpoint, interface: NWInterface?) {
        if case let .service(name, type, domain, _) = endpoint {
            self.endpoint = .service(name: name, type: type, domain: domain, interface: interface)
        } else {
            self.endpoint = endpoint
        }
        self.interface = interface
    }

    /// Resolve the saved Bonjour name on the last successful peer interface while browsing for other routes.
    static func previousDirect(peer: String, interfaceName: String) -> ConnectionRoute? {
        // The Network overlay resolves an IPv6 zone ID to the current NWInterface. Only
        // the interface is reused; Bonjour supplies the Mac's current address and port.
        guard let scope = IPv6Address("::%\(interfaceName)")?.interface,
              DuoNetwork.isDirectInterface(scope) else { return nil }
        let endpoint = NWEndpoint.service(name: peer, type: DuoNetwork.directServiceType,
                                          domain: "local.", interface: scope)
        return ConnectionRoute(endpoint: endpoint, interface: scope)
    }

    var isWired: Bool { interface?.type == .wiredEthernet }

    func connection(key: Data) -> NWConnection {
        let parameters = DuoNetwork.parameters(key: key)
        parameters.includePeerToPeer = isDirect
        parameters.requiredInterface = interface
        return NWConnection(to: endpoint, using: parameters)
    }

    static func discovered(in results: Set<NWBrowser.Result>) -> [String: [ConnectionRoute]] {
        var found: [String: Set<ConnectionRoute>] = [:]
        for result in results {
            guard case let .service(name, _, _, scope) = result.endpoint else { continue }
            if result.interfaces.isEmpty {
                found[name, default: []].insert(ConnectionRoute(endpoint: result.endpoint, interface: scope))
            } else {
                for interface in result.interfaces {
                    found[name, default: []].insert(ConnectionRoute(endpoint: result.endpoint, interface: interface))
                }
            }
        }
        return found.mapValues { routes in routes.sorted(by: preferred) }
    }

    static func preferred(_ left: ConnectionRoute, _ right: ConnectionRoute) -> Bool {
        left.sortOrder < right.sortOrder
    }

    var priority: Int {
        if isWired { return 0 }
        if isDirect { return 1 }
        return interface?.type == .wifi ? 2 : 3
    }

    private var sortOrder: (Int, Int) { (priority, interface?.index ?? 0) }
}
