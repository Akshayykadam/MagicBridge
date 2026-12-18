import Foundation
import Testing
@testable import MacBridgeCore

@Suite("Phase 4 — Finder, Mirroring & ADB Tests")
struct Phase4IntegrationTests {

    @Test("FileProvider enumerates scoped folders, handles offline cache, and detects version conflicts")
    func fileProviderDomain() async throws {
        let fp = FileProviderDomainManager()
        let items = [
            RemoteFileItem(id: "f1", parentId: "DCIM", name: "IMG_1.jpg", isFolder: false, byteSize: 1024, contentVersion: "v1", isCachedLocally: true),
            RemoteFileItem(id: "f2", parentId: "DCIM", name: "IMG_2.jpg", isFolder: false, byteSize: 2048, contentVersion: "v1", isCachedLocally: false)
        ]
        await fp.indexRemoteItems(items)

        // Offline: only cached items returned
        let offlineItems = try await fp.enumerateChildren(of: "DCIM")
        #expect(offlineItems.map(\.id) == ["f1"])

        // Online: all items returned
        await fp.setPhoneOnline(true)
        let onlineItems = try await fp.enumerateChildren(of: "DCIM")
        #expect(onlineItems.count == 2)

        // Read-only mode blocks edits
        await #expect(throws: FileProviderError.readOnlyMode) {
            try await fp.updateItem(id: "f1", expectedVersion: "v1", newVersion: "v2")
        }

        // Editable mode checks version conflict
        await fp.setReadOnly(false)
        let updated = try await fp.updateItem(id: "f1", expectedVersion: "v1", newVersion: "v2")
        #expect(updated.contentVersion == "v2")

        await #expect(throws: FileProviderError.versionConflict(expected: "v1", actual: "v2")) {
            try await fp.updateItem(id: "f1", expectedVersion: "v1", newVersion: "v3")
        }
    }

    @Test("Mirroring requires user consent, defaults to view-only, and adapts quality")
    func mirroringConsentAndAdaptation() async {
        let mirror = MirroringCoordinator()
        #expect(await mirror.viewOnly == true)

        await mirror.onUserConsentGranted()
        #expect(await mirror.state == .idle) // cannot start without request

        await mirror.requestMirror()
        #expect(await mirror.state == .waitingForApproval)

        await mirror.onUserConsentGranted()
        #expect(await mirror.state == .streaming(width: 1080, height: 2400, fps: 30, bitrateKbps: 6_000))

        await mirror.adaptQuality(p95LatencyMs: 320, droppedFrames: 8)
        #expect(await mirror.state == .streaming(width: 720, height: 1600, fps: 24, bitrateKbps: 2_500))

        await mirror.stop()
        #expect(await mirror.state == .stopped)
    }

    @Test("ADB parser distinguishes authorized devices from unauthorized")
    func adbDeviceParsing() {
        let sample = """
        List of devices attached
        39041FDJG00021         device usb:34603008X product:husky model:Pixel_8_Pro device:husky
        99999UNAUTH001         unauthorized usb:1234
        """
        let devices = ADBDeveloperManager.parseDevicesOutput(sample)
        #expect(devices.count == 2)
        #expect(devices[0].isAuthorized == true)
        #expect(devices[0].model == "Pixel_8_Pro")
        #expect(devices[1].isAuthorized == false)
    }
}
