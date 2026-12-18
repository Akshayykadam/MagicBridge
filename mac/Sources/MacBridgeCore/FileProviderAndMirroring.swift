import Foundation

public enum FileProviderError: Error, Equatable, Sendable {
    case deviceOffline
    case itemNotFound(String)
    case versionConflict(expected: String, actual: String)
    case readOnlyMode
}

public struct RemoteFileItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let parentId: String
    public let name: String
    public let isFolder: Bool
    public let byteSize: Int64
    public let contentVersion: String
    public var isCachedLocally: Bool

    public init(
        id: String,
        parentId: String,
        name: String,
        isFolder: Bool,
        byteSize: Int64,
        contentVersion: String,
        isCachedLocally: Bool = false
    ) {
        self.id = id
        self.parentId = parentId
        self.name = name
        self.isFolder = isFolder
        self.byteSize = byteSize
        self.contentVersion = contentVersion
        self.isCachedLocally = isCachedLocally
    }
}

public actor FileProviderDomainManager {
    public private(set) var isPhoneOnline: Bool = false
    public private(set) var readOnly: Bool = true
    private var items: [String: RemoteFileItem] = [:]

    public init() {}

    public func setPhoneOnline(_ online: Bool) {
        isPhoneOnline = online
    }

    public func setReadOnly(_ value: Bool) {
        readOnly = value
    }

    public func indexRemoteItems(_ newItems: [RemoteFileItem]) {
        for item in newItems {
            items[item.id] = item
        }
    }

    public func enumerateChildren(of parentId: String) throws -> [RemoteFileItem] {
        if !isPhoneOnline {
            let cached = items.values.filter { $0.parentId == parentId && $0.isCachedLocally }
            if cached.isEmpty {
                throw FileProviderError.deviceOffline
            }
            return cached.sorted { $0.name < $1.name }
        }
        return items.values.filter { $0.parentId == parentId }.sorted { $0.name < $1.name }
    }

    public func updateItem(id: String, expectedVersion: String, newVersion: String) throws -> RemoteFileItem {
        guard !readOnly else { throw FileProviderError.readOnlyMode }
        guard isPhoneOnline else { throw FileProviderError.deviceOffline }
        guard let existing = items[id] else { throw FileProviderError.itemNotFound(id) }
        guard existing.contentVersion == expectedVersion else {
            throw FileProviderError.versionConflict(expected: expectedVersion, actual: existing.contentVersion)
        }
        let updated = RemoteFileItem(
            id: existing.id,
            parentId: existing.parentId,
            name: existing.name,
            isFolder: existing.isFolder,
            byteSize: existing.byteSize,
            contentVersion: newVersion,
            isCachedLocally: existing.isCachedLocally
        )
        items[id] = updated
        return updated
    }
}

public enum MirrorSessionState: Equatable, Sendable {
    case idle
    case waitingForApproval
    case streaming(width: Int, height: Int, fps: Int, bitrateKbps: Int)
    case interrupted(String)
    case stopped
}

public actor MirroringCoordinator {
    public private(set) var state: MirrorSessionState = .idle
    public private(set) var viewOnly: Bool = true

    public init() {}

    public func requestMirror() {
        state = .waitingForApproval
    }

    public func onUserConsentGranted() {
        guard state == .waitingForApproval else { return }
        state = .streaming(width: 1080, height: 2400, fps: 30, bitrateKbps: 6_000)
    }

    public func onUserConsentDenied() {
        state = .stopped
    }

    public func adaptQuality(p95LatencyMs: Int, droppedFrames: Int) {
        guard case .streaming = state else { return }
        if p95LatencyMs > 250 || droppedFrames > 5 {
            state = .streaming(width: 720, height: 1600, fps: 24, bitrateKbps: 2_500)
        } else {
            state = .streaming(width: 1080, height: 2400, fps: 30, bitrateKbps: 6_000)
        }
    }

    public func stop() {
        state = .stopped
    }
}

public struct ADBDeviceInfo: Equatable, Sendable {
    public let serial: String
    public let state: String
    public let model: String?
    public var isAuthorized: Bool { state == "device" }
}

public enum ADBDeveloperManager {
    public static func parseDevicesOutput(_ output: String) -> [ADBDeviceInfo] {
        output
            .split(separator: "\n")
            .dropFirst()
            .compactMap { line -> ADBDeviceInfo? in
                let parts = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                guard parts.count >= 2 else { return nil }
                let serial = parts[0]
                let state = parts[1]
                let modelPart = parts.first(where: { $0.hasPrefix("model:") })
                let model = modelPart.map { String($0.dropFirst("model:".count)) }
                return ADBDeviceInfo(serial: serial, state: state, model: model)
            }
    }
}
