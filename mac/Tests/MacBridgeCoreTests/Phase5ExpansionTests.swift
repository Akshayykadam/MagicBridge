import Foundation
import Testing
@testable import MacBridgeCore

@Suite("Phase 5 — Expansion Modules Tests")
struct Phase5ExpansionTests {

    @Test("Continuity camera requires approval before active state")
    func continuityCamera() async {
        let cam = ContinuityCameraCoordinator()
        await cam.approve()
        #expect(await cam.state == .inactive)

        await cam.requestStart()
        #expect(await cam.state == .awaitingApproval)

        await cam.approve(resolution: "1080p")
        #expect(await cam.state == .active(resolution: "1080p"))

        await cam.stop()
        #expect(await cam.state == .stopped)
    }

    @Test("Document scanner deletes temporary captures on finalize")
    func documentScannerCleanup() async throws {
        let scanner = DocumentScannerManager()
        let tempURL = try await scanner.captureTempPage(data: Data("page-1".utf8))
        #expect(FileManager.default.fileExists(atPath: tempURL.path))
        #expect(await scanner.pendingTempCount() == 1)

        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("scan-out-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let pdf = try await scanner.finalizePDF(to: outputURL)
        #expect(FileManager.default.fileExists(atPath: pdf.path))
        #expect(!FileManager.default.fileExists(atPath: tempURL.path))
        #expect(await scanner.pendingTempCount() == 0)
    }

    @Test("Remote input enforces Accessibility permission and bounds pointer deltas")
    func remoteInputPermissions() async throws {
        let input = RemoteInputCoordinator()
        await #expect(throws: ExpansionError.permissionDenied("Accessibility")) {
            try await input.startSession()
        }

        await input.setAccessibilityTrusted(true)
        try await input.startSession()
        let clamped = try await input.sendPointerDelta(dx: 9_999, dy: -9_999)
        #expect(clamped == (500.0, -500.0))

        await input.setAccessibilityTrusted(false)
        #expect(await input.sessionActive == false)
    }

    @Test("Automation engine enforces battery floor and per-action confirmation")
    func automationLimits() async throws {
        let engine = AutomationRuleEngine()
        await engine.register(AutomationRule(
            id: "r1",
            trigger: "on_wifi_home",
            action: "sync_recent_photos",
            requiresConfirmation: true,
            minBatteryPercent: 25
        ))

        await #expect(throws: ExpansionError.batteryTooLow(current: 15, minimum: 25)) {
            try await engine.evaluate(ruleId: "r1", batteryPercent: 15, userConfirmed: true)
        }

        await #expect(throws: ExpansionError.confirmationRequired("sync_recent_photos")) {
            try await engine.evaluate(ruleId: "r1", batteryPercent: 80, userConfirmed: false)
        }

        let action = try await engine.evaluate(ruleId: "r1", batteryPercent: 80, userConfirmed: true)
        #expect(action == "sync_recent_photos")
    }
}
