import CryptoKit
import Foundation

public enum TransferError: Error, Equatable, Sendable {
    case invalidFileName(String)
    case pathTraversalDetected(String)
    case invalidByteSize(Int64)
    case insufficientDiskSpace(required: Int64, available: Int64)
    case checksumMismatch(expected: String, actual: String)
    case transferNotFound(String)
    case transferCancelled(String)
    case unauthorizedPeer(String)
    case invalidOffset(Int64)
}

public enum TransferDirection: String, Codable, Sendable {
    case incoming
    case outgoing
}

public enum TransferState: String, Codable, Sendable {
    case pending
    case active
    case paused
    case completed
    case cancelled
    case failed
}

public struct TransferOffer: Codable, Equatable, Sendable {
    public let transferId: String
    public let fileName: String
    public let byteSize: Int64
    public let sha256: String
    public let mimeType: String
    public let chunkSize: Int

    public init(
        transferId: String = UUID().uuidString,
        fileName: String,
        byteSize: Int64,
        sha256: String,
        mimeType: String = "application/octet-stream",
        chunkSize: Int = 65_536
    ) {
        self.transferId = transferId
        self.fileName = fileName
        self.byteSize = byteSize
        self.sha256 = sha256.lowercased()
        self.mimeType = mimeType
        self.chunkSize = max(4_096, min(chunkSize, 1_048_576))
    }
}

public struct TransferRecord: Equatable, Sendable, Identifiable {
    public let id: String
    public let fileName: String
    public let byteSize: Int64
    public var bytesTransferred: Int64
    public let direction: TransferDirection
    public var state: TransferState
    public var destinationURL: URL?
    public var errorReason: String?

    public var progress: Double {
        guard byteSize > 0 else { return state == .completed ? 1.0 : 0.0 }
        return min(1.0, Double(bytesTransferred) / Double(byteSize))
    }
}

public enum FileNameSanitizer {
    public static func sanitize(_ rawName: String) throws -> String {
        if rawName.contains("\0") || rawName.contains("..") || rawName.contains("/") || rawName.contains("\\") {
            throw TransferError.pathTraversalDetected(rawName)
        }
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            throw TransferError.invalidFileName(rawName)
        }
        let cleaned = String(trimmed.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        if cleaned.isEmpty {
            throw TransferError.invalidFileName(rawName)
        }
        return cleaned
    }

    public static func uniqueDestinationURL(in directory: URL, fileName: String, fileManager: FileManager = .default) throws -> URL {
        let safeName = try sanitize(fileName)
        let baseDir = directory.standardizedFileURL
        var candidate = baseDir.appendingPathComponent(safeName).standardizedFileURL
        guard candidate.path.hasPrefix(baseDir.path + "/") || candidate.path == baseDir.path else {
            throw TransferError.pathTraversalDetected(fileName)
        }
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }
        let ext = (safeName as NSString).pathExtension
        let stem = (safeName as NSString).deletingPathExtension
        var index = 1
        while true {
            let nextName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            candidate = baseDir.appendingPathComponent(nextName).standardizedFileURL
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}

public actor FileTransferManager {
    private let downloadDirectory: URL
    private let fileManager: FileManager
    private let freeSpaceProvider: @Sendable (URL) -> Int64
    private var records: [String: TransferRecord] = [:]
    private var partURLs: [String: URL] = [:]
    private var finalURLs: [String: URL] = [:]
    private var expectedHashes: [String: String] = [:]

    public init(
        downloadDirectory: URL,
        fileManager: FileManager = .default,
        freeSpaceProvider: (@Sendable (URL) -> Int64)? = nil
    ) {
        self.downloadDirectory = downloadDirectory
        self.fileManager = fileManager
        self.freeSpaceProvider = freeSpaceProvider ?? { url in
            let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return values?.volumeAvailableCapacityForImportantUsage ?? 10_737_418_240
        }
    }

    public func acceptIncomingOffer(
        _ offer: TransferOffer,
        fromPeerAuthorized: Bool
    ) throws -> TransferRecord {
        guard fromPeerAuthorized else {
            throw TransferError.unauthorizedPeer(offer.transferId)
        }
        guard offer.byteSize >= 0 else {
            throw TransferError.invalidByteSize(offer.byteSize)
        }
        try fileManager.createDirectory(at: downloadDirectory, withIntermediateDirectories: true)

        let available = freeSpaceProvider(downloadDirectory)
        if offer.byteSize > available {
            throw TransferError.insufficientDiskSpace(required: offer.byteSize, available: available)
        }

        let finalURL = try FileNameSanitizer.uniqueDestinationURL(
            in: downloadDirectory,
            fileName: offer.fileName,
            fileManager: fileManager
        )
        let partURL = downloadDirectory.appendingPathComponent(".\(offer.transferId).part")
        if !fileManager.fileExists(atPath: partURL.path) {
            fileManager.createFile(atPath: partURL.path, contents: nil)
        }

        let record = TransferRecord(
            id: offer.transferId,
            fileName: finalURL.lastPathComponent,
            byteSize: offer.byteSize,
            bytesTransferred: 0,
            direction: .incoming,
            state: .active,
            destinationURL: nil,
            errorReason: nil
        )
        records[offer.transferId] = record
        partURLs[offer.transferId] = partURL
        finalURLs[offer.transferId] = finalURL
        expectedHashes[offer.transferId] = offer.sha256.lowercased()
        return record
    }

    public func appendChunk(transferId: String, offset: Int64, data: Data) throws -> TransferRecord {
        guard var record = records[transferId], let partURL = partURLs[transferId] else {
            throw TransferError.transferNotFound(transferId)
        }
        if record.state == .cancelled {
            throw TransferError.transferCancelled(transferId)
        }
        guard offset == record.bytesTransferred else {
            throw TransferError.invalidOffset(offset)
        }
        let handle = try FileHandle(forWritingTo: partURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)

        record.bytesTransferred += Int64(data.count)
        record.state = .active
        records[transferId] = record
        return record
    }

    public func pauseTransfer(transferId: String) throws -> TransferRecord {
        guard var record = records[transferId] else {
            throw TransferError.transferNotFound(transferId)
        }
        record.state = .paused
        records[transferId] = record
        return record
    }

    public func resumeOffset(transferId: String) throws -> Int64 {
        guard let record = records[transferId] else {
            throw TransferError.transferNotFound(transferId)
        }
        return record.bytesTransferred
    }

    public func cancelTransfer(transferId: String) throws {
        guard var record = records[transferId] else {
            throw TransferError.transferNotFound(transferId)
        }
        record.state = .cancelled
        records[transferId] = record
        if let partURL = partURLs[transferId], fileManager.fileExists(atPath: partURL.path) {
            try? fileManager.removeItem(at: partURL)
        }
    }

    public func finalizeIncoming(transferId: String) throws -> TransferRecord {
        guard var record = records[transferId],
              let partURL = partURLs[transferId],
              let finalURL = finalURLs[transferId],
              let expectedHash = expectedHashes[transferId] else {
            throw TransferError.transferNotFound(transferId)
        }

        let actualHash = try Self.computeSHA256(of: partURL)
        guard actualHash == expectedHash else {
            record.state = .failed
            record.errorReason = "Checksum mismatch"
            records[transferId] = record
            try? fileManager.removeItem(at: partURL)
            throw TransferError.checksumMismatch(expected: expectedHash, actual: actualHash)
        }

        if fileManager.fileExists(atPath: finalURL.path) {
            try fileManager.removeItem(at: finalURL)
        }
        try fileManager.moveItem(at: partURL, to: finalURL)
        record.state = .completed
        record.destinationURL = finalURL
        records[transferId] = record
        return record
    }

    public func history() -> [TransferRecord] {
        Array(records.values)
    }

    public static func computeSHA256(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
