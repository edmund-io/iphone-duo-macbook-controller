import Foundation
import Network

/// A single advertised path to a receiver. A service name alone lets the OS pick Wi-Fi even with USB attached.
struct ConnectionRoute: Hashable {
    let endpoint: NWEndpoint
    let interface: NWInterface?

    init(endpoint: NWEndpoint, interface: NWInterface?) {
        if case let .service(name, type, domain, _) = endpoint {
            self.endpoint = .service(name: name, type: type, domain: domain, interface: interface)
        } else {
            self.endpoint = endpoint
        }
        self.interface = interface
    }

    var isWired: Bool { interface?.type == .wiredEthernet }

    func connection(key: Data) -> NWConnection {
        let parameters = DuoNetwork.parameters(key: key)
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
        return found.mapValues { routes in routes.sorted { $0.sortOrder < $1.sortOrder } }
    }

    private var sortOrder: (Int, Int) {
        let rank: Int
        switch interface?.type {
        case .wiredEthernet: rank = 0
        case .wifi: rank = 1
        default: rank = 2
        }
        return (rank, interface?.index ?? 0)
    }
}
