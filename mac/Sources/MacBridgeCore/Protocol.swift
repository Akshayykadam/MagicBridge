import Foundation

public enum ProtocolConstants {
    public static let version: Int = 1
    public static let serviceType: String = "_macbridge._tcp"
    public static let maxEnvelopeBytes: Int = 65_536
    public static let qrPairingTTLSeconds: TimeInterval = 120
}

public enum MessageType: String, Codable, Sendable, CaseIterable {
    case hello
    case capabilities
    case pairRequest = "pair.request"
    case pairConfirm = "pair.confirm"
    case pairRevoke = "pair.revoke"
    case deviceStatus = "device.status"
    case ping
    case pong
    case clipboardOffer = "clipboard.offer"
    case linkOpen = "link.open"
    case notificationUpsert = "notification.upsert"
    case notificationRemove = "notification.remove"
    case notificationAction = "notification.action"
    case mediaControl = "media.control"
    case mediaStatus = "media.status"
    case photoList = "photo.list"
    case photoThumbnail = "photo.thumbnail"
    case photoExport = "photo.export"
    case transferOffer = "transfer.offer"
    case transferAccept = "transfer.accept"
    case transferProgress = "transfer.progress"
    case transferComplete = "transfer.complete"
    case transferCancel = "transfer.cancel"
    case ringRequest = "ring.request"
    case ringStop = "ring.stop"
    case mirrorRequest = "mirror.request"
    case mirrorStatus = "mirror.status"
    case mirrorStop = "mirror.stop"
    case error
    case ack
}

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int64)
    case double(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let strVal = try? container.decode(String.self) {
            self = .string(strVal)
        } else if let arrVal = try? container.decode([JSONValue].self) {
            self = .array(arrVal)
        } else if let objVal = try? container.decode([String: JSONValue].self) {
            self = .object(objVal)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var intValue: Int64? {
        if case .int(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }
}

public enum ProtocolError: Error, Equatable, Sendable {
    case unsupportedVersion(Int)
    case payloadTooLarge(Int)
    case emptyField(String)
    case invalidTimestamp(String)
    case unknownMessageType(String)
    case invalidJSON
}

public struct Envelope: Codable, Equatable, Sendable {
    public let version: Int
    public let id: String
    public let type: MessageType
    public let deviceId: String
    public let timestamp: String
    public let payload: [String: JSONValue]

    public init(
        version: Int = ProtocolConstants.version,
        id: String = UUID().uuidString,
        type: MessageType,
        deviceId: String,
        timestamp: String = ISO8601DateFormatter().string(from: Date()),
        payload: [String: JSONValue] = [:]
    ) {
        self.version = version
        self.id = id
        self.type = type
        self.deviceId = deviceId
        self.timestamp = timestamp
        self.payload = payload
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        if data.count > ProtocolConstants.maxEnvelopeBytes {
            throw ProtocolError.payloadTooLarge(data.count)
        }
        return data
    }

    public static func decodeJSON(_ data: Data) throws -> Envelope {
        if data.count > ProtocolConstants.maxEnvelopeBytes {
            throw ProtocolError.payloadTooLarge(data.count)
        }
        let decoder = JSONDecoder()
        let envelope: Envelope
        do {
            envelope = try decoder.decode(Envelope.self, from: data)
        } catch {
            throw ProtocolError.invalidJSON
        }
        try envelope.validate()
        return envelope
    }

    public func validate() throws {
        guard version == ProtocolConstants.version else {
            throw ProtocolError.unsupportedVersion(version)
        }
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.count <= 128 else {
            throw ProtocolError.emptyField("id")
        }
        guard !deviceId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, deviceId.count <= 128 else {
            throw ProtocolError.emptyField("deviceId")
        }
        let formatter = ISO8601DateFormatter()
        if formatter.date(from: timestamp) == nil {
            let fracFormatter = ISO8601DateFormatter()
            fracFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if fracFormatter.date(from: timestamp) == nil {
                throw ProtocolError.invalidTimestamp(timestamp)
            }
        }
    }
}
