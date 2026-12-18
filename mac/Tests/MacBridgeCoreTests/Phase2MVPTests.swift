import CryptoKit
import Foundation
import Testing
@testable import MacBridgeCore

@Suite("Phase 2 — MVP Transfer & Clipboard Tests")
struct Phase2MVPTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macbridge-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Chunked transfer, pause/resume, SHA-256 verification, and atomic finalization")
    func chunkedResumeAndChecksum() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = Data((0..<250_000).map { UInt8($0 % 251) })
        let expectedHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let offer = TransferOffer(
            transferId: "tx-resume-1",
            fileName: "video_clip.mp4",
            byteSize: Int64(payload.count),
            sha256: expectedHash
        )

        let manager = FileTransferManager(downloadDirectory: dir)
        _ = try await manager.acceptIncomingOffer(offer, fromPeerAuthorized: true)

        let firstHalf = payload.prefix(100_000)
        let r1 = try await manager.appendChunk(transferId: "tx-resume-1", offset: 0, data: firstHalf)
        #expect(r1.bytesTransferred == 100_000)

        _ = try await manager.pauseTransfer(transferId: "tx-resume-1")
        let resumeAt = try await manager.resumeOffset(transferId: "tx-resume-1")
        #expect(resumeAt == 100_000)

        let secondHalf = payload.dropFirst(Int(resumeAt))
        let r2 = try await manager.appendChunk(transferId: "tx-resume-1", offset: resumeAt, data: Data(secondHalf))
        #expect(r2.bytesTransferred == Int64(payload.count))

        let completed = try await manager.finalizeIncoming(transferId: "tx-resume-1")
        #expect(completed.state == .completed)
        #expect(completed.destinationURL != nil)
        let saved = try Data(contentsOf: completed.destinationURL!)
        #expect(saved == payload)
    }

    @Test("Path traversal, unauthorized peer, insufficient space, and checksum mismatch rejected")
    func transferSecurityAndValidation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let manager = FileTransferManager(downloadDirectory: dir, freeSpaceProvider: { _ in 1_000 })

        let traversalOffer = TransferOffer(transferId: "t1", fileName: "../../etc/passwd", byteSize: 10, sha256: "abc")
        await #expect(throws: TransferError.pathTraversalDetected("../../etc/passwd")) {
            try await manager.acceptIncomingOffer(traversalOffer, fromPeerAuthorized: true)
        }

        let unauthOffer = TransferOffer(transferId: "t2", fileName: "note.txt", byteSize: 10, sha256: "abc")
        await #expect(throws: TransferError.unauthorizedPeer("t2")) {
            try await manager.acceptIncomingOffer(unauthOffer, fromPeerAuthorized: false)
        }

        let hugeOffer = TransferOffer(transferId: "t3", fileName: "big.bin", byteSize: 5_000, sha256: "abc")
        await #expect(throws: TransferError.insufficientDiskSpace(required: 5_000, available: 1_000)) {
            try await manager.acceptIncomingOffer(hugeOffer, fromPeerAuthorized: true)
        }

        let badHashOffer = TransferOffer(transferId: "t4", fileName: "doc.txt", byteSize: 5, sha256: "deadbeef")
        _ = try await manager.acceptIncomingOffer(badHashOffer, fromPeerAuthorized: true)
        _ = try await manager.appendChunk(transferId: "t4", offset: 0, data: Data("hello".utf8))
        await #expect(throws: TransferError.self) {
            try await manager.finalizeIncoming(transferId: "t4")
        }
    }

    @Test("Duplicate filename resolution appends counter")
    func duplicateFilenames() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let existing = dir.appendingPathComponent("photo.png")
        try Data("orig".utf8).write(to: existing)

        let unique = try FileNameSanitizer.uniqueDestinationURL(in: dir, fileName: "photo.png")
        #expect(unique.lastPathComponent == "photo (1).png")
    }

    @Test("Clipboard loop prevention, default-off history, and safe URL validation")
    func clipboardAndLinks() async {
        let coordinator = ClipboardCoordinator()
        #expect(await coordinator.historyEnabled == false)

        // First receive succeeds, duplicate originId is dropped
        let first = await coordinator.receiveOffer(originId: "orig-1", text: "https://example.com", isSensitive: false)
        #expect(first != nil)
        #expect(await coordinator.items.isEmpty) // history off by default

        let dup = await coordinator.receiveOffer(originId: "orig-1", text: "https://example.com", isSensitive: false)
        #expect(dup == nil)

        // Enable history: sensitive items still never stored
        await coordinator.setHistoryEnabled(true)
        _ = await coordinator.receiveOffer(originId: "orig-2", text: "otp-123456", isSensitive: true)
        #expect(await coordinator.items.isEmpty)

        _ = await coordinator.receiveOffer(originId: "orig-3", text: "hello mac", isSensitive: false)
        #expect(await coordinator.items.count == 1)

        #expect(LinkValidator.validateExternalURL("https://developer.apple.com") != nil)
        #expect(LinkValidator.validateExternalURL("javascript:alert(1)") == nil)
        #expect(LinkValidator.validateExternalURL("file:///etc/passwd") == nil)
    }
}
