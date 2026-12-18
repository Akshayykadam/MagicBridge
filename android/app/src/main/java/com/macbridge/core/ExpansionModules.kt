package com.macbridge.core

import java.io.File
import java.util.UUID

sealed class ExpansionException(message: String) : Exception(message) {
    class PermissionDenied(perm: String) : ExpansionException("Permission denied: $perm")
    class BatteryTooLow(val current: Int, val minimum: Int) : ExpansionException("Battery too low: $current% < $minimum%")
    class ConfirmationRequired(action: String) : ExpansionException("Confirmation required: $action")
    data object SessionNotActive : ExpansionException("Session not active")
}

sealed class VirtualCameraState {
    data object Inactive : VirtualCameraState()
    data object AwaitingApproval : VirtualCameraState()
    data class Active(val resolution: String) : VirtualCameraState()
    data object Stopped : VirtualCameraState()
}

class ContinuityCameraCoordinator {
    var state: VirtualCameraState = VirtualCameraState.Inactive
        private set

    fun requestStart() {
        state = VirtualCameraState.AwaitingApproval
    }

    fun approve(resolution: String = "1080p") {
        if (state != VirtualCameraState.AwaitingApproval) return
        state = VirtualCameraState.Active(resolution)
    }

    fun stop() {
        state = VirtualCameraState.Stopped
    }
}

class DocumentScannerManager(private val tempDir: File) {
    private val tempFiles = mutableListOf<File>()

    fun captureTempPage(data: ByteArray): File {
        if (!tempDir.exists()) tempDir.mkdirs()
        val file = File(tempDir, "scan-${UUID.randomUUID()}.tmp")
        file.writeBytes(data)
        tempFiles.add(file)
        return file
    }

    fun finalizePdf(destination: File): File {
        if (tempFiles.isEmpty()) throw ExpansionException.SessionNotActive
        destination.outputStream().use { out ->
            out.write("%PDF-1.4\n".toByteArray())
            tempFiles.forEach { file ->
                if (file.exists()) out.write(file.readBytes())
            }
        }
        cleanupTempFiles()
        return destination
    }

    fun cleanupTempFiles() {
        tempFiles.forEach { it.delete() }
        tempFiles.clear()
    }

    fun pendingTempCount(): Int = tempFiles.size
}

data class AutomationRule(
    val id: String,
    val trigger: String,
    val action: String,
    val requiresConfirmation: Boolean = true,
    val minBatteryPercent: Int = 20
)

class AutomationRuleEngine {
    private val rules = linkedMapOf<String, AutomationRule>()

    fun register(rule: AutomationRule) {
        rules[rule.id] = rule
    }

    fun evaluate(ruleId: String, batteryPercent: Int, userConfirmed: Boolean): String {
        val rule = rules[ruleId] ?: throw ExpansionException.SessionNotActive
        if (batteryPercent < rule.minBatteryPercent) {
            throw ExpansionException.BatteryTooLow(batteryPercent, rule.minBatteryPercent)
        }
        if (rule.requiresConfirmation && !userConfirmed) {
            throw ExpansionException.ConfirmationRequired(rule.action)
        }
        return rule.action
    }
}
