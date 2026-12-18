import CryptoKit
import Foundation
import Security

public enum SecurityError: Error, Equatable, Sendable {
    case expiredPairingToken
    case tokenAlreadyUsed
    case invalidPairingToken
    case fingerprintMismatch
    case unknownPeer(String)
    case keychainFailure(OSStatus)
    case invalidQRPayload
}

public struct TrustedPeer: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let deviceName: String
    public let platform: String
    public let certificateFingerprint: String
    public let pairedAt: Date

    public init(
        id: String,
        deviceName: String,
        platform: String,
        certificateFingerprint: String,
        pairedAt: Date = Date()
    ) {
        self.id = id
        self.deviceName = deviceName
        self.platform = platform
        self.certificateFingerprint = CertificateFingerprint.normalize(certificateFingerprint)
        self.pairedAt = pairedAt
    }
}

public enum CertificateFingerprint {
    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func normalize(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: ":", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(normalize(lhs).utf8)
        let b = Array(normalize(rhs).utf8)
        guard a.count == b.count, !a.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}

public struct PairingQRPayload: Codable, Equatable, Sendable {
    public let version: Int
    public let endpoint: String
    public let port: Int
    public let fingerprint: String
    public let token: String
    public let expiresAt: Date
    public let deviceId: String
    public let deviceName: String

    public init(
        version: Int = ProtocolConstants.version,
        endpoint: String,
        port: Int,
        fingerprint: String,
        token: String,
        expiresAt: Date,
        deviceId: String,
        deviceName: String
    ) {
        self.version = version
        self.endpoint = endpoint
        self.port = port
        self.fingerprint = CertificateFingerprint.normalize(fingerprint)
        self.token = token
        self.expiresAt = expiresAt
        self.deviceId = deviceId
        self.deviceName = deviceName
    }

    public func encodeURI() throws -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        let b64 = data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "macbridge://pair?v=1&d=\(b64)"
    }

    public static func decodeURI(_ uri: String) throws -> PairingQRPayload {
        guard let components = URLComponents(string: uri),
              components.scheme == "macbridge",
              components.host == "pair",
              let b64Param = components.queryItems?.first(where: { $0.name == "d" })?.value else {
            throw SecurityError.invalidQRPayload
        }
        var b64 = b64Param
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 {
            b64.append("=")
        }
        guard let data = Data(base64Encoded: b64) else {
            throw SecurityError.invalidQRPayload
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(PairingQRPayload.self, from: data)
        } catch {
            throw SecurityError.invalidQRPayload
        }
    }
}

public protocol PeerTrustStore: Sendable {
    func savePeer(_ peer: TrustedPeer) async throws
    func loadPeers() async throws -> [TrustedPeer]
    func removePeer(id: String) async throws
    func clearAllPeers() async throws
}

public actor InMemoryPeerTrustStore: PeerTrustStore {
    private var peers: [String: TrustedPeer] = [:]

    public init() {}

    public func savePeer(_ peer: TrustedPeer) async throws {
        peers[peer.id] = peer
    }

    public func loadPeers() async throws -> [TrustedPeer] {
        Array(peers.values).sorted { $0.pairedAt < $1.pairedAt }
    }

    public func removePeer(id: String) async throws {
        peers.removeValue(forKey: id)
    }

    public func clearAllPeers() async throws {
        peers.removeAll()
    }
}

public actor KeychainPeerTrustStore: PeerTrustStore {
    private let service: String
    private let account: String

    public init(service: String = "com.macbridge.trusted-peers", account: String = "peers-v1") {
        self.service = service
        self.account = account
    }

    public func savePeer(_ peer: TrustedPeer) async throws {
        var current = try await loadPeers().filter { $0.id != peer.id }
        current.append(peer)
        try writePeers(current)
    }

    public func loadPeers() async throws -> [TrustedPeer] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw SecurityError.keychainFailure(status)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([TrustedPeer].self, from: data)
    }

    public func removePeer(id: String) async throws {
        let remaining = try await loadPeers().filter { $0.id != id }
        try writePeers(remaining)
    }

    public func clearAllPeers() async throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw SecurityError.keychainFailure(status)
        }
    }

    private func writePeers(_ peers: [TrustedPeer]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(peers)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SecurityError.keychainFailure(status)
        }
    }
}

public actor PairingManager {
    private struct IssuedToken {
        let token: String
        let expiresAt: Date
        var consumed: Bool
    }

    private let trustStore: PeerTrustStore
    private var activeTokens: [String: IssuedToken] = [:]
    private let localDeviceId: String
    private let localDeviceName: String
    private let localFingerprint: String

    public init(
        trustStore: PeerTrustStore,
        localDeviceId: String,
        localDeviceName: String,
        localFingerprint: String
    ) {
        self.trustStore = trustStore
        self.localDeviceId = localDeviceId
        self.localDeviceName = localDeviceName
        self.localFingerprint = CertificateFingerprint.normalize(localFingerprint)
    }

    public func createPairingQR(
        endpoint: String,
        port: Int,
        now: Date = Date(),
        ttl: TimeInterval = ProtocolConstants.qrPairingTTLSeconds
    ) -> PairingQRPayload {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let expiresAt = now.addingTimeInterval(ttl)
        activeTokens[token] = IssuedToken(token: token, expiresAt: expiresAt, consumed: false)
        return PairingQRPayload(
            endpoint: endpoint,
            port: port,
            fingerprint: localFingerprint,
            token: token,
            expiresAt: expiresAt,
            deviceId: localDeviceId,
            deviceName: localDeviceName
        )
    }

    public func completePairing(
        token: String,
        peerDeviceId: String,
        peerDeviceName: String,
        peerPlatform: String,
        peerFingerprint: String,
        now: Date = Date()
    ) async throws -> TrustedPeer {
        guard var issued = activeTokens[token] else {
            throw SecurityError.invalidPairingToken
        }
        if issued.consumed {
            throw SecurityError.tokenAlreadyUsed
        }
        if now > issued.expiresAt {
            activeTokens.removeValue(forKey: token)
            throw SecurityError.expiredPairingToken
        }
        guard !peerDeviceId.isEmpty, !CertificateFingerprint.normalize(peerFingerprint).isEmpty else {
            throw SecurityError.fingerprintMismatch
        }
        issued.consumed = true
        activeTokens[token] = issued

        let peer = TrustedPeer(
            id: peerDeviceId,
            deviceName: peerDeviceName,
            platform: peerPlatform,
            certificateFingerprint: peerFingerprint,
            pairedAt: now
        )
        try await trustStore.savePeer(peer)
        return peer
    }

    public func verifyPeer(deviceId: String, presentedFingerprint: String) async throws -> TrustedPeer {
        let peers = try await trustStore.loadPeers()
        guard let peer = peers.first(where: { $0.id == deviceId }) else {
            throw SecurityError.unknownPeer(deviceId)
        }
        guard CertificateFingerprint.constantTimeEqual(peer.certificateFingerprint, presentedFingerprint) else {
            throw SecurityError.fingerprintMismatch
        }
        return peer
    }

    public func unpair(deviceId: String) async throws {
        try await trustStore.removePeer(id: deviceId)
    }

    public func trustedPeers() async throws -> [TrustedPeer] {
        try await trustStore.loadPeers()
    }
}

public actor RedactedLogger {
    private var entries: [String] = []
    private let forbiddenKeys = ["token", "secret", "password", "otp", "body", "clipboard", "text"]

    public init() {}

    public func log(category: String, message: String, metadata: [String: String] = [:]) {
        let safeMeta = metadata.map { key, value -> String in
            let lowered = key.lowercased()
            if forbiddenKeys.contains(where: { lowered.contains($0) }) {
                return "\(key)=<REDACTED>"
            }
            return "\(key)=\(value)"
        }.sorted().joined(separator: " ")
        let line = safeMeta.isEmpty ? "[\(category)] \(message)" : "[\(category)] \(message) \(safeMeta)"
        entries.append(line)
        if entries.count > 500 {
            entries.removeFirst(entries.count - 500)
        }
    }

    public func recentEntries() -> [String] {
        entries
    }

    public func clear() {
        entries.removeAll()
    }
}
