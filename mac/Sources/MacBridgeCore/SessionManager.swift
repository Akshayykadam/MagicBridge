import Foundation

public enum ConnectionState: Equatable, Sendable {
    case unpaired
    case pairing
    case connected
    case reconnecting(attempt: Int)
    case offline
    case permissionNeeded(String)

    public var displayTitle: String {
        switch self {
        case .unpaired: return "Unpaired"
        case .pairing: return "Pairing"
        case .connected: return "Connected"
        case .reconnecting(let attempt): return "Reconnecting (\(attempt))"
        case .offline: return "Offline"
        case .permissionNeeded: return "Permission needed"
        }
    }
}

public struct DeviceStatus: Equatable, Sendable {
    public let deviceId: String
    public let deviceModel: String
    public let batteryPercent: Int
    public let isCharging: Bool
    public let lastSeen: Date
    public let isStale: Bool

    public init(
        deviceId: String,
        deviceModel: String,
        batteryPercent: Int,
        isCharging: Bool,
        lastSeen: Date = Date(),
        isStale: Bool = false
    ) {
        self.deviceId = deviceId
        self.deviceModel = deviceModel
        self.batteryPercent = min(100, max(0, batteryPercent))
        self.isCharging = isCharging
        self.lastSeen = lastSeen
        self.isStale = isStale
    }

    public func markedStale() -> DeviceStatus {
        DeviceStatus(
            deviceId: deviceId,
            deviceModel: deviceModel,
            batteryPercent: batteryPercent,
            isCharging: isCharging,
            lastSeen: lastSeen,
            isStale: true
        )
    }
}

public struct ReconnectPolicy: Sendable {
    public let baseDelaySeconds: TimeInterval
    public let maxDelaySeconds: TimeInterval
    public let jitterFraction: Double

    public init(
        baseDelaySeconds: TimeInterval = 1.0,
        maxDelaySeconds: TimeInterval = 30.0,
        jitterFraction: Double = 0.2
    ) {
        self.baseDelaySeconds = baseDelaySeconds
        self.maxDelaySeconds = maxDelaySeconds
        self.jitterFraction = jitterFraction
    }

    public func delay(forAttempt attempt: Int, randomUnit: Double = Double.random(in: 0...1)) -> TimeInterval {
        let clampedAttempt = max(1, attempt)
        let exp = baseDelaySeconds * pow(2.0, Double(clampedAttempt - 1))
        let capped = min(maxDelaySeconds, exp)
        let jitterRange = capped * jitterFraction
        let offset = (randomUnit * 2.0 - 1.0) * jitterRange
        return max(0.1, capped + offset)
    }
}

public actor SessionManager {
    public private(set) var state: ConnectionState = .unpaired
    public private(set) var activePeer: TrustedPeer?
    public private(set) var peerCapabilities: Set<String> = []
    public private(set) var deviceStatus: DeviceStatus?
    public private(set) var autoReconnectSuppressed: Bool = false
    public private(set) var reconnectAttempt: Int = 0
    public private(set) var lastHeartbeatAt: Date?

    private let pairingManager: PairingManager
    private let reconnectPolicy: ReconnectPolicy
    private let logger: RedactedLogger
    private var heartbeatCounter: Int = 0

    public init(
        pairingManager: PairingManager,
        reconnectPolicy: ReconnectPolicy = ReconnectPolicy(),
        logger: RedactedLogger = RedactedLogger()
    ) {
        self.pairingManager = pairingManager
        self.reconnectPolicy = reconnectPolicy
        self.logger = logger
    }

    public func restoreInitialState() async throws {
        let peers = try await pairingManager.trustedPeers()
        if let first = peers.first {
            activePeer = first
            state = .offline
            autoReconnectSuppressed = false
        } else {
            activePeer = nil
            state = .unpaired
        }
    }

    public func beginPairing() {
        state = .pairing
        autoReconnectSuppressed = false
        reconnectAttempt = 0
    }

    public func connectAuthenticatedPeer(deviceId: String, fingerprint: String, now: Date = Date()) async throws {
        let peer = try await pairingManager.verifyPeer(deviceId: deviceId, presentedFingerprint: fingerprint)
        activePeer = peer
        state = .connected
        autoReconnectSuppressed = false
        reconnectAttempt = 0
        lastHeartbeatAt = now
        await logger.log(category: "session", message: "Peer connected", metadata: ["deviceId": peer.id])
    }

    public func handleEnvelope(_ envelope: Envelope, now: Date = Date()) async throws -> Envelope? {
        guard let peer = activePeer, peer.id == envelope.deviceId else {
            throw SecurityError.unknownPeer(envelope.deviceId)
        }
        try envelope.validate()

        switch envelope.type {
        case .hello, .capabilities:
            if let caps = envelope.payload["capabilities"]?.arrayValue {
                peerCapabilities = Set(caps.compactMap { $0.stringValue })
            }
            return Envelope(
                type: .ack,
                deviceId: envelope.deviceId,
                payload: ["correlationId": .string(envelope.id), "status": .string("ok")]
            )

        case .deviceStatus:
            let battery = Int(envelope.payload["battery"]?.intValue ?? 0)
            let charging = envelope.payload["charging"]?.boolValue ?? false
            let model = envelope.payload["deviceModel"]?.stringValue ?? peer.deviceName
            deviceStatus = DeviceStatus(
                deviceId: peer.id,
                deviceModel: model,
                batteryPercent: battery,
                isCharging: charging,
                lastSeen: now,
                isStale: false
            )
            lastHeartbeatAt = now
            return nil

        case .ping:
            lastHeartbeatAt = now
            heartbeatCounter += 1
            return Envelope(
                type: .pong,
                deviceId: peer.id,
                payload: ["correlationId": .string(envelope.id)]
            )

        case .pong:
            lastHeartbeatAt = now
            return nil

        default:
            return nil
        }
    }

    public func handleConnectionLoss(userInitiated: Bool) async {
        if let status = deviceStatus {
            deviceStatus = status.markedStale()
        }
        if userInitiated {
            autoReconnectSuppressed = true
            reconnectAttempt = 0
            state = activePeer == nil ? .unpaired : .offline
            await logger.log(category: "session", message: "User disconnected; auto-reconnect suppressed")
        } else {
            guard activePeer != nil else {
                state = .unpaired
                return
            }
            autoReconnectSuppressed = false
            reconnectAttempt += 1
            state = .reconnecting(attempt: reconnectAttempt)
            await logger.log(category: "session", message: "Connection lost", metadata: ["attempt": "\(reconnectAttempt)"])
        }
    }

    public func nextReconnectDelay(randomUnit: Double = 0.5) -> TimeInterval? {
        guard !autoReconnectSuppressed, activePeer != nil else { return nil }
        return reconnectPolicy.delay(forAttempt: max(1, reconnectAttempt), randomUnit: randomUnit)
    }

    public func handleUnpair(deviceId: String) async throws {
        try await pairingManager.unpair(deviceId: deviceId)
        if activePeer?.id == deviceId {
            activePeer = nil
            peerCapabilities = []
            deviceStatus = nil
            autoReconnectSuppressed = true
            reconnectAttempt = 0
            state = .unpaired
        }
        await logger.log(category: "session", message: "Unpaired device", metadata: ["deviceId": deviceId])
    }

    public func markPermissionNeeded(_ reason: String) {
        state = .permissionNeeded(reason)
    }
}
