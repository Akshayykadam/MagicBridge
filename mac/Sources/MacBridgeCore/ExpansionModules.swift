import Foundation

public enum ExpansionError: Error, Equatable, Sendable {
    case permissionDenied(String)
    case batteryTooLow(current: Int, minimum: Int)
    case confirmationRequired(String)
    case sessionNotActive
}

public enum VirtualCameraState: Equatable, Sendable {
    case inactive
    case awaitingApproval
    case active(resolution: String)
    case stopped
}

public actor ContinuityCameraCoordinator {
    public private(set) var state: VirtualCameraState = .inactive

    public init() {}

    public func requestStart() {
        state = .awaitingApproval
    }

    public func approve(resolution: String = "1080p") {
        guard state == .awaitingApproval else { return }
        state = .active(resolution: resolution)
    }

    public func stop() {
        state = .stopped
    }
}

public actor DocumentScannerManager {
    private let fileManager: FileManager
    private var tempFiles: [URL] = []

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func captureTempPage(data: Data) throws -> URL {
        let tempURL = fileManager.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString).tmp")
        try data.write(to: tempURL)
        tempFiles.append(tempURL)
        return tempURL
    }

    public func finalizePDF(to destination: URL) throws -> URL {
        guard !tempFiles.isEmpty else { throw ExpansionError.sessionNotActive }
        var combined = Data("%PDF-1.4\n".utf8)
        for url in tempFiles {
            if let chunk = try? Data(contentsOf: url) {
                combined.append(chunk)
            }
        }
        try combined.write(to: destination)
        cleanupTempFiles()
        return destination
    }

    public func cleanupTempFiles() {
        for url in tempFiles {
            try? fileManager.removeItem(at: url)
        }
        tempFiles.removeAll()
    }

    public func pendingTempCount() -> Int {
        tempFiles.count
    }
}

public actor RemoteInputCoordinator {
    public private(set) var accessibilityTrusted: Bool = false
    public private(set) var sessionActive: Bool = false

    public init() {}

    public func setAccessibilityTrusted(_ trusted: Bool) {
        accessibilityTrusted = trusted
        if !trusted {
            sessionActive = false
        }
    }

    public func startSession() throws {
        guard accessibilityTrusted else {
            throw ExpansionError.permissionDenied("Accessibility")
        }
        sessionActive = true
    }

    public func sendPointerDelta(dx: Double, dy: Double) throws -> (Double, Double) {
        guard accessibilityTrusted else { throw ExpansionError.permissionDenied("Accessibility") }
        guard sessionActive else { throw ExpansionError.sessionNotActive }
        let clampedX = max(-500.0, min(500.0, dx))
        let clampedY = max(-500.0, min(500.0, dy))
        return (clampedX, clampedY)
    }

    public func stopSession() {
        sessionActive = false
    }
}

public struct AutomationRule: Equatable, Sendable, Identifiable {
    public let id: String
    public let trigger: String
    public let action: String
    public let requiresConfirmation: Bool
    public let minBatteryPercent: Int

    public init(
        id: String,
        trigger: String,
        action: String,
        requiresConfirmation: Bool = true,
        minBatteryPercent: Int = 20
    ) {
        self.id = id
        self.trigger = trigger
        self.action = action
        self.requiresConfirmation = requiresConfirmation
        self.minBatteryPercent = minBatteryPercent
    }
}

public actor AutomationRuleEngine {
    private var rules: [String: AutomationRule] = [:]

    public init() {}

    public func register(_ rule: AutomationRule) {
        rules[rule.id] = rule
    }

    public func evaluate(ruleId: String, batteryPercent: Int, userConfirmed: Bool) throws -> String {
        guard let rule = rules[ruleId] else {
            throw ExpansionError.sessionNotActive
        }
        guard batteryPercent >= rule.minBatteryPercent else {
            throw ExpansionError.batteryTooLow(current: batteryPercent, minimum: rule.minBatteryPercent)
        }
        if rule.requiresConfirmation && !userConfirmed {
            throw ExpansionError.confirmationRequired(rule.action)
        }
        return rule.action
    }
}
