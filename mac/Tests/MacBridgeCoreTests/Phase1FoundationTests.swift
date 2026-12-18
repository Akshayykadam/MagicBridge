import Foundation
import Testing
@testable import MacBridgeCore

@Suite("Phase 1 — Foundation Tests")
struct Phase1FoundationTests {

    @Test("Protocol v1 envelope round-trip and test vectors")
    func protocolVectors() throws {
        let vectors: [String] = [
            #"{"version":1,"id":"msg-001","type":"hello","deviceId":"mac-001","timestamp":"2026-12-17T06:00:00Z","payload":{"protocolVersion":1,"deviceName":"MacBook Pro","platform":"macos","capabilities":["device.status","transfer","clipboard","ring"]}}"#,
            #"{"version":1,"id":"msg-002","type":"device.status","deviceId":"pixel-8-pro","timestamp":"2026-12-17T06:00:01Z","payload":{"battery":78,"charging":true,"deviceModel":"Pixel 8 Pro"}}"#,
            #"{"version":1,"id":"msg-003","type":"transfer.offer","deviceId":"mac-001","timestamp":"2026-12-17T06:00:02Z","payload":{"transferId":"tx-100","fileName":"Screenshot_1432.png","byteSize":1048576,"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855","mimeType":"image/png","chunkSize":65536}}"#,
            #"{"version":1,"id":"msg-004","type":"clipboard.offer","deviceId":"pixel-8-pro","timestamp":"2026-12-17T06:00:03Z","payload":{"originId":"orig-99","text":"https://example.com/design","isSensitive":false}}"#,
            #"{"version":1,"id":"msg-005","type":"notification.upsert","deviceId":"pixel-8-pro","timestamp":"2026-12-17T06:00:04Z","payload":{"key":"notif-whatsapp-1","packageName":"com.whatsapp","appName":"WhatsApp","title":"Rahul","body":"Are we meeting this weekend?","isRedacted":false,"canReply":true,"canDismiss":true,"expiresAt":"2026-12-17T07:00:04Z"}}"#,
            #"{"version":1,"id":"msg-006","type":"error","deviceId":"mac-001","timestamp":"2026-12-17T06:00:05Z","payload":{"correlationId":"msg-003","code":"INSUFFICIENT_SPACE","retryable":false,"message":"Not enough free disk space"}}"#
        ]

        for raw in vectors {
            let data = Data(raw.utf8)
            let decoded = try Envelope.decodeJSON(data)
            let reencoded = try decoded.encodeJSON()
            let redecoded = try Envelope.decodeJSON(reencoded)
            #expect(decoded == redecoded)
        }
    }

    @Test("Protocol rejects unsupported version, unknown type, and oversized payload")
    func protocolRejections() throws {
        let badVersion = Data(#"{"version":2,"id":"1","type":"ping","deviceId":"d1","timestamp":"2026-12-17T06:00:00Z","payload":{}}"#.utf8)
        #expect(throws: ProtocolError.unsupportedVersion(2)) {
            try Envelope.decodeJSON(badVersion)
        }

        let badType = Data(#"{"version":1,"id":"1","type":"unknown.cmd","deviceId":"d1","timestamp":"2026-12-17T06:00:00Z","payload":{}}"#.utf8)
        #expect(throws: ProtocolError.invalidJSON) {
            try Envelope.decodeJSON(badType)
        }

        let hugeText = String(repeating: "a", count: ProtocolConstants.maxEnvelopeBytes + 100)
        let hugeEnvelope = Envelope(type: .clipboardOffer, deviceId: "d1", payload: ["text": .string(hugeText)])
        #expect(throws: ProtocolError.self) {
            try hugeEnvelope.encodeJSON()
        }
    }

    @Test("QR URI round-trip and 10 consecutive pair/unpair cycles")
    func tenConsecutivePairUnpair() async throws {
        let trustStore = InMemoryPeerTrustStore()
        let manager = PairingManager(
            trustStore: trustStore,
            localDeviceId: "mac-001",
            localDeviceName: "MacBook Pro",
            localFingerprint: "aa:bb:cc:dd:ee:ff"
        )
        let baseTime = Date(timeIntervalSince1970: 1_765_950_000)

        for i in 1...10 {
            let qr = await manager.createPairingQR(endpoint: "192.168.1.10", port: 8443, now: baseTime)
            let uri = try qr.encodeURI()
            let decodedQR = try PairingQRPayload.decodeURI(uri)
            #expect(decodedQR.token == qr.token)
            #expect(decodedQR.fingerprint == "aabbccddeeff")

            let peerId = "pixel-8-pro-\(i)"
            let peer = try await manager.completePairing(
                token: decodedQR.token,
                peerDeviceId: peerId,
                peerDeviceName: "Pixel 8 Pro",
                peerPlatform: "android",
                peerFingerprint: "11:22:33:44:55:66",
                now: baseTime.addingTimeInterval(10)
            )
            #expect(peer.id == peerId)

            let verified = try await manager.verifyPeer(deviceId: peerId, presentedFingerprint: "112233445566")
            #expect(verified == peer)

            try await manager.unpair(deviceId: peerId)
            let remaining = try await manager.trustedPeers()
            #expect(remaining.isEmpty)
        }
    }

    @Test("Expired QR, reused QR, and unknown peer are rejected")
    func securityRejections() async throws {
        let trustStore = InMemoryPeerTrustStore()
        let manager = PairingManager(
            trustStore: trustStore,
            localDeviceId: "mac-001",
            localDeviceName: "MacBook Pro",
            localFingerprint: "aabbcc"
        )
        let start = Date(timeIntervalSince1970: 1_765_950_000)
        let expiredQR = await manager.createPairingQR(endpoint: "10.0.0.2", port: 8443, now: start, ttl: 60)

        await #expect(throws: SecurityError.expiredPairingToken) {
            try await manager.completePairing(
                token: expiredQR.token,
                peerDeviceId: "p1",
                peerDeviceName: "Pixel",
                peerPlatform: "android",
                peerFingerprint: "ffeedd",
                now: start.addingTimeInterval(61)
            )
        }

        let validQR = await manager.createPairingQR(endpoint: "10.0.0.2", port: 8443, now: start, ttl: 120)
        _ = try await manager.completePairing(
            token: validQR.token,
            peerDeviceId: "p1",
            peerDeviceName: "Pixel",
            peerPlatform: "android",
            peerFingerprint: "ffeedd",
            now: start.addingTimeInterval(5)
        )

        await #expect(throws: SecurityError.tokenAlreadyUsed) {
            try await manager.completePairing(
                token: validQR.token,
                peerDeviceId: "p2",
                peerDeviceName: "Pixel 2",
                peerPlatform: "android",
                peerFingerprint: "112233",
                now: start.addingTimeInterval(6)
            )
        }

        await #expect(throws: SecurityError.unknownPeer("unknown-id")) {
            try await manager.verifyPeer(deviceId: "unknown-id", presentedFingerprint: "ffeedd")
        }

        await #expect(throws: SecurityError.fingerprintMismatch) {
            try await manager.verifyPeer(deviceId: "p1", presentedFingerprint: "000000")
        }
    }

    @Test("SessionManager lifecycle, stale status, and reconnect suppression")
    func sessionLifecycle() async throws {
        let trustStore = InMemoryPeerTrustStore()
        let pairing = PairingManager(
            trustStore: trustStore,
            localDeviceId: "mac-001",
            localDeviceName: "MacBook Pro",
            localFingerprint: "aabbcc"
        )
        let session = SessionManager(pairingManager: pairing)
        try await session.restoreInitialState()
        #expect(await session.state == .unpaired)

        let qr = await pairing.createPairingQR(endpoint: "192.168.1.5", port: 8443)
        _ = try await pairing.completePairing(
            token: qr.token,
            peerDeviceId: "pixel-1",
            peerDeviceName: "Pixel 8 Pro",
            peerPlatform: "android",
            peerFingerprint: "998877"
        )

        try await session.connectAuthenticatedPeer(deviceId: "pixel-1", fingerprint: "998877")
        #expect(await session.state == .connected)

        let statusEnv = Envelope(
            type: .deviceStatus,
            deviceId: "pixel-1",
            payload: ["battery": .int(78), "charging": .bool(true), "deviceModel": .string("Pixel 8 Pro")]
        )
        _ = try await session.handleEnvelope(statusEnv)
        let status = await session.deviceStatus
        #expect(status?.batteryPercent == 78)
        #expect(status?.isStale == false)

        await session.handleConnectionLoss(userInitiated: false)
        #expect(await session.state == .reconnecting(attempt: 1))
        #expect(await session.deviceStatus?.isStale == true)
        #expect(await session.nextReconnectDelay(randomUnit: 0.5) != nil)

        await session.handleConnectionLoss(userInitiated: true)
        #expect(await session.state == .offline)
        #expect(await session.nextReconnectDelay(randomUnit: 0.5) == nil)

        try await session.handleUnpair(deviceId: "pixel-1")
        #expect(await session.state == .unpaired)
        #expect(await session.activePeer == nil)
    }

    @Test("RedactedLogger masks sensitive keys")
    func redactedLogger() async {
        let logger = RedactedLogger()
        await logger.log(
            category: "pairing",
            message: "Issued QR",
            metadata: ["token": "super-secret-123", "deviceId": "mac-001", "notificationBody": "OTP 9999"]
        )
        let entries = await logger.recentEntries()
        #expect(entries.count == 1)
        #expect(entries[0].contains("token=<REDACTED>"))
        #expect(entries[0].contains("notificationBody=<REDACTED>"))
        #expect(!entries[0].contains("super-secret-123"))
        #expect(!entries[0].contains("OTP 9999"))
    }

    @Test("Manual endpoint parsing validates host and port")
    func manualEndpointParsing() {
        let ep1 = DiscoveredEndpoint.parseManual(input: "192.168.1.42:9443")
        #expect(ep1?.host == "192.168.1.42")
        #expect(ep1?.port == 9443)

        let ep2 = DiscoveredEndpoint.parseManual(input: "macbook.local")
        #expect(ep2?.host == "macbook.local")
        #expect(ep2?.port == 8443)

        #expect(DiscoveredEndpoint.parseManual(input: "") == nil)
        #expect(DiscoveredEndpoint.parseManual(input: "192.168.1.1:99999") == nil)
    }
}
