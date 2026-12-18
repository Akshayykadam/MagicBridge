import CryptoKit
import Foundation

public enum PhotoMediaError: Error, Equatable, Sendable {
    case accessRevoked
    case assetNotFound(String)
    case exportChecksumMismatch
    case unsupportedMediaCommand(String)
}

public struct PhotoAsset: Equatable, Sendable, Identifiable {
    public let id: String
    public let fileName: String
    public let mimeType: String
    public let byteSize: Int64
    public let sha256: String
    public let capturedAt: Date
    public let sourceDevice: String

    public init(
        id: String,
        fileName: String,
        mimeType: String,
        byteSize: Int64,
        sha256: String,
        capturedAt: Date,
        sourceDevice: String
    ) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.sha256 = sha256.lowercased()
        self.capturedAt = capturedAt
        self.sourceDevice = sourceDevice
    }
}

public actor PhotoGalleryManager {
    public private(set) var accessGranted: Bool = true
    private var assets: [String: PhotoAsset] = [:]

    public init() {}

    public func setAccessGranted(_ granted: Bool) {
        accessGranted = granted
        if !granted {
            assets.removeAll()
        }
    }

    public func registerAssets(_ items: [PhotoAsset]) {
        guard accessGranted else { return }
        for item in items {
            assets[item.id] = item
        }
    }

    public func listAssets() -> [PhotoAsset] {
        guard accessGranted else { return [] }
        return Array(assets.values).sorted { $0.capturedAt > $1.capturedAt }
    }

    public func verifyExportedOriginal(assetId: String, data: Data) throws -> PhotoAsset {
        guard accessGranted else { throw PhotoMediaError.accessRevoked }
        guard let asset = assets[assetId] else { throw PhotoMediaError.assetNotFound(assetId) }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == asset.sha256 else {
            throw PhotoMediaError.exportChecksumMismatch
        }
        return asset
    }
}

public enum MediaCommand: String, Codable, Sendable {
    case play
    case pause
    case next
    case previous
}

public struct MediaSessionState: Equatable, Sendable {
    public let packageName: String
    public let appName: String
    public let title: String
    public let artist: String
    public let isPlaying: Bool
    public let supportsPlayPause: Bool
    public let supportsSkip: Bool

    public init(
        packageName: String,
        appName: String,
        title: String,
        artist: String,
        isPlaying: Bool,
        supportsPlayPause: Bool = true,
        supportsSkip: Bool = true
    ) {
        self.packageName = packageName
        self.appName = appName
        self.title = title
        self.artist = artist
        self.isPlaying = isPlaying
        self.supportsPlayPause = supportsPlayPause
        self.supportsSkip = supportsSkip
    }
}

public actor MediaControlManager {
    public private(set) var currentSession: MediaSessionState?

    public init() {}

    public func updateSession(_ session: MediaSessionState?) {
        currentSession = session
    }

    public func validateCommand(_ command: MediaCommand) throws -> MediaCommand {
        guard let session = currentSession else {
            throw PhotoMediaError.unsupportedMediaCommand(command.rawValue)
        }
        switch command {
        case .play, .pause:
            guard session.supportsPlayPause else {
                throw PhotoMediaError.unsupportedMediaCommand(command.rawValue)
            }
        case .next, .previous:
            guard session.supportsSkip else {
                throw PhotoMediaError.unsupportedMediaCommand(command.rawValue)
            }
        }
        return command
    }
}
