package com.macbridge

import com.macbridge.core.*
import org.junit.Assert.*
import org.junit.Test
import java.io.File
import java.nio.file.Files

class Phase5ExpansionTest {

    @Test
    fun continuityCameraAndDocumentScannerCleanup() {
        val cam = ContinuityCameraCoordinator()
        cam.approve()
        assertEquals(VirtualCameraState.Inactive, cam.state)

        cam.requestStart()
        assertEquals(VirtualCameraState.AwaitingApproval, cam.state)

        cam.approve("1080p")
        assertEquals(VirtualCameraState.Active("1080p"), cam.state)
        cam.stop()
        assertEquals(VirtualCameraState.Stopped, cam.state)

        val dir = Files.createTempDirectory("macbridge-scan").toFile()
        try {
            val scanner = DocumentScannerManager(dir)
            val temp = scanner.captureTempPage("page1".toByteArray())
            assertTrue(temp.exists())
            assertEquals(1, scanner.pendingTempCount())

            val outPdf = File(dir, "scan.pdf")
            scanner.finalizePdf(outPdf)
            assertTrue(outPdf.exists())
            assertFalse(temp.exists())
            assertEquals(0, scanner.pendingTempCount())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun automationEngineBatteryAndConfirmation() {
        val engine = AutomationRuleEngine()
        engine.register(
            AutomationRule(
                id = "r1",
                trigger = "on_wifi_home",
                action = "sync_photos",
                requiresConfirmation = true,
                minBatteryPercent = 25
            )
        )

        assertThrows(ExpansionException.BatteryTooLow::class.java) {
            engine.evaluate("r1", batteryPercent = 15, userConfirmed = true)
        }
        assertThrows(ExpansionException.ConfirmationRequired::class.java) {
            engine.evaluate("r1", batteryPercent = 80, userConfirmed = false)
        }
        assertEquals("sync_photos", engine.evaluate("r1", batteryPercent = 80, userConfirmed = true))
    }
}
