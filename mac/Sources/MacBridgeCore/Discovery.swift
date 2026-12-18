import Foundation
import Network

public struct DiscoveredEndpoint: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let host: String
    public let port: Int
    public let protocolVersion: Int

    public init(id: String, name: String, host: String, port: Int, protocolVersion: Int = ProtocolConstants.version) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.protocolVersion = protocolVersion
    }

    public static func parseManual(input: String, defaultPort: Int = 8443) -> DiscoveredEndpoint? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
        let host = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !host.contains(" "), !host.contains("/") else { return nil }

        let port: Int
        if parts.count == 2 {
            guard let parsed = Int(parts[1]), (1...65535).contains(parsed) else {
                return nil
            }
            port = parsed
        } else {
            port = defaultPort
        }
        return DiscoveredEndpoint(id: "manual-\(host):\(port)", name: host, host: host, port: port)
    }
}

public final class BonjourDiscoveryService: @unchecked Sendable {
    private var listener: NWListener?
    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.macbridge.discovery")

    public init() {}

    public func startAdvertising(
        serviceName: String,
        port: UInt16 = 0,
        onReady: @escaping @Sendable (UInt16) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        do {
            let nwPort = port == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: port) ?? .any)
            let params = NWParameters.tcp
            let listener = try NWListener(using: params, on: nwPort)
            let txtRecord = NWTXTRecord(["v": "\(ProtocolConstants.version)", "caps": "status,transfer,clipboard"])
            listener.service = NWListener.Service(
                name: serviceName,
                type: ProtocolConstants.serviceType,
                txtRecord: txtRecord
            )
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let assignedPort = listener.port?.rawValue {
                        onReady(assignedPort)
                    }
                case .failed(let err):
                    onError(err)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { connection in
                connection.cancel()
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            onError(error)
        }
    }

    public func startBrowsing(
        onUpdate: @escaping @Sendable ([String]) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        let descriptor = NWBrowser.Descriptor.bonjour(type: ProtocolConstants.serviceType, domain: "local.")
        let browser = NWBrowser(for: descriptor, using: .tcp)
        browser.stateUpdateHandler = { state in
            if case .failed(let err) = state {
                onError(err)
            }
        }
        browser.browseResultsChangedHandler = { results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint {
                    return name
                }
                return nil
            }
            onUpdate(names.sorted())
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
    }
}
