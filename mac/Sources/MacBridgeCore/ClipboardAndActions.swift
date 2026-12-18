import Foundation

public struct ClipboardItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let originId: String
    public let text: String
    public let isSensitive: Bool
    public let receivedAt: Date

    public init(
        id: String = UUID().uuidString,
        originId: String,
        text: String,
        isSensitive: Bool = false,
        receivedAt: Date = Date()
    ) {
        self.id = id
        self.originId = originId
        self.text = text
        self.isSensitive = isSensitive
        self.receivedAt = receivedAt
    }
}

public actor ClipboardCoordinator {
    public private(set) var historyEnabled: Bool
    public private(set) var items: [ClipboardItem] = []
    private var seenOriginIds: [String] = []
    private let maxOriginHistory = 200
    private let historyTTLSeconds: TimeInterval

    public init(historyEnabled: Bool = false, historyTTLSeconds: TimeInterval = 3_600) {
        self.historyEnabled = historyEnabled
        self.historyTTLSeconds = historyTTLSeconds
    }

    public func setHistoryEnabled(_ enabled: Bool) {
        historyEnabled = enabled
        if !enabled {
            items.removeAll()
        }
    }

    public func receiveOffer(originId: String, text: String, isSensitive: Bool, now: Date = Date()) -> ClipboardItem? {
        if seenOriginIds.contains(originId) {
            return nil
        }
        seenOriginIds.append(originId)
        if seenOriginIds.count > maxOriginHistory {
            seenOriginIds.removeFirst(seenOriginIds.count - maxOriginHistory)
        }

        let item = ClipboardItem(originId: originId, text: text, isSensitive: isSensitive, receivedAt: now)
        if historyEnabled && !isSensitive {
            pruneExpired(now: now)
            items.insert(item, at: 0)
        }
        return item
    }

    public func pruneExpired(now: Date = Date()) {
        items.removeAll { now.timeIntervalSince($0.receivedAt) > historyTTLSeconds }
    }

    public func clearHistory() {
        items.removeAll()
    }
}

public enum LinkValidator {
    public static func validateExternalURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }
}
