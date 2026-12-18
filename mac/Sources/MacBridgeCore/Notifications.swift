import Foundation

public enum NotificationError: Error, Equatable, Sendable {
    case notificationNotFound(String)
    case actionExpired(String)
    case replyNotSupported(String)
    case permissionRevoked
}

public enum NotificationActionKind: String, Codable, Sendable {
    case reply
    case dismiss
}

public struct SyncedNotification: Codable, Equatable, Sendable, Identifiable {
    public var id: String { key }
    public let key: String
    public let packageName: String
    public let appName: String
    public let title: String
    public let body: String
    public let isRedacted: Bool
    public let canReply: Bool
    public let canDismiss: Bool
    public let expiresAt: Date

    public init(
        key: String,
        packageName: String,
        appName: String,
        title: String,
        body: String,
        isRedacted: Bool = false,
        canReply: Bool = false,
        canDismiss: Bool = true,
        expiresAt: Date
    ) {
        self.key = key
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.body = body
        self.isRedacted = isRedacted
        self.canReply = canReply
        self.canDismiss = canDismiss
        self.expiresAt = expiresAt
    }
}

public enum OTPRedactor {
    private static let patterns = [
        #"\b\d{4,8}\b"#,
        #"(?i)\b(otp|verification\s+code|one[-\s]time\s+password|passcode)\b"#
    ]

    public static func containsSensitiveOTP(_ text: String) -> Bool {
        let lower = text.lowercased()
        let hasKeyword = lower.contains("otp") || lower.contains("verification") || lower.contains("code") || lower.contains("passcode")
        if hasKeyword, text.range(of: #"\b\d{4,8}\b"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    public static func sanitize(_ notification: SyncedNotification) -> SyncedNotification {
        if notification.isRedacted || containsSensitiveOTP(notification.body) || containsSensitiveOTP(notification.title) {
            return SyncedNotification(
                key: notification.key,
                packageName: notification.packageName,
                appName: notification.appName,
                title: notification.appName,
                body: "Sensitive notification content hidden",
                isRedacted: true,
                canReply: false,
                canDismiss: notification.canDismiss,
                expiresAt: notification.expiresAt
            )
        }
        return notification
    }
}

public actor NotificationSyncManager {
    public private(set) var accessGranted: Bool = true
    public private(set) var quietMode: Bool = false
    public private(set) var allowlist: Set<String> = []
    private var notifications: [String: SyncedNotification] = [:]

    public init() {}

    public func setAccessGranted(_ granted: Bool) {
        accessGranted = granted
        if !granted {
            notifications.removeAll()
        }
    }

    public func setQuietMode(_ enabled: Bool) {
        quietMode = enabled
    }

    public func setAllowlist(_ packages: Set<String>) {
        allowlist = packages
    }

    public func upsert(_ raw: SyncedNotification, now: Date = Date()) -> SyncedNotification? {
        guard accessGranted, !quietMode else { return nil }
        if !allowlist.isEmpty && !allowlist.contains(raw.packageName) {
            return nil
        }
        guard raw.expiresAt > now else { return nil }
        let sanitized = OTPRedactor.sanitize(raw)
        notifications[sanitized.key] = sanitized
        return sanitized
    }

    public func remove(key: String) {
        notifications.removeValue(forKey: key)
    }

    public func performAction(key: String, action: NotificationActionKind, replyText: String? = nil, now: Date = Date()) throws {
        guard accessGranted else {
            throw NotificationError.permissionRevoked
        }
        guard let item = notifications[key] else {
            throw NotificationError.notificationNotFound(key)
        }
        guard item.expiresAt > now else {
            notifications.removeValue(forKey: key)
            throw NotificationError.actionExpired(key)
        }
        if action == .reply {
            guard item.canReply, let text = replyText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NotificationError.replyNotSupported(key)
            }
        }
        if action == .dismiss {
            notifications.removeValue(forKey: key)
        }
    }

    public func activeNotifications(now: Date = Date()) -> [SyncedNotification] {
        notifications = notifications.filter { $0.value.expiresAt > now }
        return Array(notifications.values).sorted { $0.key < $1.key }
    }

    public func clearOnUnpair() {
        notifications.removeAll()
    }
}
