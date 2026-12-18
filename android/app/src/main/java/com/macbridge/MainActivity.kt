package com.macbridge

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import com.macbridge.core.PairingQRPayload
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.time.Instant

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        )
        setContent { MaterialTheme(colorScheme = MagicBridgeColors) { MagicBridgeScreen() } }
    }
}

private val Ink = Color(0xFF0F1C31)
private val Blue = Color(0xFF72B9FF)
private val LightBlue = Color(0xFFBDDFFF)
private val Mint = Color(0xFFB3F1D5)

private val MagicBridgeColors = darkColorScheme(
    primary = Blue, onPrimary = Color(0xFF06213B),
    primaryContainer = Color(0xFF123C63), onPrimaryContainer = Color(0xFFDAEDFF),
    secondary = Color(0xFFA8C7E6), onSecondary = Color(0xFF142E48),
    secondaryContainer = Color(0xFF203B56), onSecondaryContainer = Color(0xFFD8E9FA),
    background = Color(0xFF101824), onBackground = Color(0xFFE9F2FF),
    surface = Color(0xFF172336), onSurface = Color(0xFFE9F2FF),
    surfaceVariant = Color(0xFF24364D), onSurfaceVariant = Color(0xFFBCCBDE),
    surfaceContainer = Color(0xFF19273B), surfaceContainerHigh = Color(0xFF21334A),
    inverseSurface = Color(0xFFDDEBFA), inverseOnSurface = Color(0xFF172336),
    inversePrimary = Color(0xFF005FAE),
    outline = Color(0xFF7A90AA), outlineVariant = Color(0xFF354B64)
)
private const val ACCESS_ONBOARDING_COMPLETED = "required_access_onboarding_completed"

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun MagicBridgeScreen() {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences(AndroidSyncClient.PREFS, Context.MODE_PRIVATE) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    var macName by remember {
        mutableStateOf(prefs.getString("paired_mac_name", null).takeIf { prefs.contains(AndroidSyncClient.SESSION) })
    }
    var manual by rememberSaveable { mutableStateOf(false) }
    var invitation by remember { mutableStateOf("") }
    var pairError by remember { mutableStateOf<String?>(null) }
    var busyPairing by remember { mutableStateOf(false) }
    var status by remember { mutableStateOf(AndroidSyncClient.SyncStatus(false, "Looking for your Mac…")) }
    var syncRequested by remember { mutableIntStateOf(0) }
    var syncing by remember { mutableStateOf(false) }
    var uploading by remember { mutableStateOf(false) }
    var sending by remember { mutableStateOf(false) }
    var disconnecting by remember { mutableStateOf(false) }
    var confirmUnpair by remember { mutableStateOf(false) }
    var draft by remember { mutableStateOf("") }
    var activity by remember { mutableStateOf(emptyList<String>()) }
    var shareMedia by remember { mutableStateOf(prefs.getBoolean(AndroidSyncClient.SHARE_MEDIA, false)) }
    var shareNotifications by remember { mutableStateOf(prefs.getBoolean(AndroidSyncClient.SHARE_NOTIFICATIONS, false)) }
    var notificationAccess by remember { mutableStateOf(RequiredAccess.hasNotifications(context)) }
    var photoAccess by remember { mutableStateOf(RequiredAccess.hasPhotos(context)) }
    var accessOnboardingCompleted by remember {
        mutableStateOf(prefs.getBoolean(ACCESS_ONBOARDING_COMPLETED, false))
    }
    val accessGranted = photoAccess && notificationAccess
    val showAccessOnboarding = !accessOnboardingCompleted || !accessGranted

    fun refreshAccess() {
        notificationAccess = RequiredAccess.hasNotifications(context)
        photoAccess = RequiredAccess.hasPhotos(context)
        if (!photoAccess || !notificationAccess) AndroidSyncClient.stopSharingMedia()
    }

    fun appSettings() = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
        Uri.fromParts("package", context.packageName, null))

    fun record(message: String) {
        activity = (listOf(message) + activity).take(6)
    }

    fun pair(rawCode: String) {
        if (busyPairing) return
        refreshAccess()
        if (!accessOnboardingCompleted || !photoAccess || !notificationAccess) return
        val payload = runCatching {
            PairingQRPayload.decodeUri(rawCode.trim()).also {
                require(it.version == 1 && it.port in 1..65535 && it.token.isNotBlank() && it.fingerprint.isEmpty())
            }
        }.getOrElse {
            pairError = "Use the code shown in MagicBridge on your Mac."
            return
        }
        if (runCatching { Instant.parse(payload.expiresAt) <= Instant.now() }.getOrDefault(true)) {
            pairError = "That code expired. Refresh it on your Mac and try again."
            return
        }
        pairError = null
        busyPairing = true
        scope.launch {
            try {
                AndroidSyncClient.pair(context, payload).onSuccess {
                    macName = payload.deviceName
                    manual = false
                    invitation = ""
                    shareMedia = false
                    shareNotifications = false
                    status = AndroidSyncClient.SyncStatus(true, "Connected over Wi-Fi")
                    record("Paired with ${payload.deviceName}")
                }.onFailure {
                    pairError = if (it is java.io.IOException) {
                        "Couldn’t reach your Mac. Check that both devices are on the same Wi-Fi."
                    } else it.localizedMessage ?: "Pairing failed. Refresh the code and try again."
                }
            } finally {
                busyPairing = false
            }
        }
    }

    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        refreshAccess()
    }
    val systemSettings = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        refreshAccess()
    }
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        refreshAccess()
        if (uri != null && macName != null && !disconnecting && photoAccess && notificationAccess) {
            uploading = true
            scope.launch {
                try {
                    val message = AndroidSyncClient.uploadUriToMac(context, uri).fold(
                        onSuccess = { "Sent $it".also(::record) },
                        onFailure = { it.localizedMessage ?: "Couldn’t send the file." }
                    )
                    uploading = false
                    snackbar.showSnackbar(message)
                } finally {
                    uploading = false
                }
            }
        }
    }

    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) refreshAccess()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    val eligibleToReceive = macName != null && !disconnecting && !showAccessOnboarding
    DisposableEffect(lifecycle, eligibleToReceive) {
        fun updateReceiver() {
            AndroidSyncClient.receivingFiles = eligibleToReceive && lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
        }
        val observer = LifecycleEventObserver { _, _ -> updateReceiver() }
        lifecycle.addObserver(observer)
        updateReceiver()
        onDispose {
            lifecycle.removeObserver(observer)
            AndroidSyncClient.receivingFiles = false
        }
    }

    LaunchedEffect(macName, syncRequested, disconnecting, showAccessOnboarding) {
        if (macName == null || disconnecting || showAccessOnboarding) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                syncing = true
                try {
                    status = AndroidSyncClient.syncAll(context)
                } finally {
                    syncing = false
                }
                delay(15_000)
            }
        }
    }

    BackHandler(enabled = !showAccessOnboarding && macName == null && manual && !busyPairing) { manual = false }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = { Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    DeviceMark(Modifier.size(29.dp), MaterialTheme.colorScheme.primary)
                    Text(stringResource(R.string.app_name), fontWeight = FontWeight.Bold, letterSpacing = (-0.6).sp)
                } },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = MaterialTheme.colorScheme.background)
            )
        },
        snackbarHost = { SnackbarHost(snackbar) }
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).imePadding(), contentAlignment = Alignment.TopCenter) {
            Column(
                Modifier.widthIn(max = 580.dp).fillMaxWidth().verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 16.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)
            ) {
                val connectedMac = macName
                if (showAccessOnboarding) {
                    ConnectionCard(
                        if (connectedMac == null) "Set up MagicBridge" else "Check app permissions",
                        "Allow photo and notification access to continue.",
                        null
                    )
                    Panel {
                        PermissionRow(
                            title = "Photo access",
                            description = "MagicBridge can show the photos you allow on your Mac.",
                            granted = photoAccess,
                            actionLabel = "Allow photos",
                            onRequest = { permissions.launch(RequiredAccess.photoPermissions()) }
                        )
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        PermissionRow(
                            title = "Notification access",
                            description = "Enable MagicBridge in Android’s notification access settings.",
                            granted = notificationAccess,
                            actionLabel = "Open notification settings",
                            onRequest = { systemSettings.launch(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }
                        )
                        if (!photoAccess) {
                            TextButton(onClick = { systemSettings.launch(appSettings()) }) {
                                Text("Open app settings")
                            }
                        }
                        Button(
                            onClick = {
                                refreshAccess()
                                if (photoAccess && notificationAccess) {
                                    prefs.edit().putBoolean(ACCESS_ONBOARDING_COMPLETED, true).apply()
                                    accessOnboardingCompleted = true
                                }
                            },
                            enabled = accessGranted,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                        ) { Text("Continue") }
                    }
                } else if (connectedMac == null) {
                    ConnectionCard("Pair your Mac", "Keep MagicBridge open on your Mac and join the same Wi-Fi network.", null)
                    Panel {
                        Button(
                            onClick = {
                                pairError = null
                                val options = GmsBarcodeScannerOptions.Builder()
                                    .setBarcodeFormats(Barcode.FORMAT_QR_CODE).enableAutoZoom().build()
                                GmsBarcodeScanning.getClient(context, options).startScan()
                                    .addOnSuccessListener { pair(it.rawValue.orEmpty()) }
                                    .addOnFailureListener {
                                        pairError = "Scanner unavailable. Paste the setup code below."
                                        manual = true
                                    }
                            },
                            enabled = !busyPairing,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                        ) { Text(if (busyPairing) "Connecting…" else "Scan Mac QR code") }
                        if (manual) {
                            OutlinedTextField(
                                value = invitation, onValueChange = { invitation = it; pairError = null },
                                label = { Text("Setup code") }, singleLine = true, enabled = !busyPairing,
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                                modifier = Modifier.fillMaxWidth()
                            )
                            OutlinedButton(onClick = { pair(invitation) }, enabled = invitation.isNotBlank() && !busyPairing) {
                                Text("Connect with code")
                            }
                        } else {
                            TextButton(onClick = { manual = true }, enabled = !busyPairing) { Text("Enter setup code") }
                        }
                        pairError?.let {
                            Text(it, color = MaterialTheme.colorScheme.error, modifier = Modifier.semantics {
                                liveRegion = LiveRegionMode.Polite
                            })
                        }
                    }
                    Text("Use a trusted Wi-Fi network. This preview sends data over unencrypted local connections.",
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                } else {
                    ConnectionCard(connectedMac, status.message, status.online)
                    Panel {
                        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                            Text("Send to Mac", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
                            TextButton(
                                onClick = { if (status.needsPairing) confirmUnpair = true else syncRequested++ },
                                enabled = !syncing && !disconnecting
                            ) {
                                Text(if (status.needsPairing) "Pair again" else if (syncing) "Checking…" else "Refresh")
                            }
                        }
                        Button(
                            onClick = { filePicker.launch("*/*") }, enabled = status.online && !uploading && !disconnecting,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                        ) { Text(if (uploading) "Sending file…" else "Choose a file") }
                        Text("Up to 18 MB per file", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        OutlinedTextField(
                            value = draft, onValueChange = { if (it.length <= 16_000) draft = it },
                            label = { Text("Text or link") }, modifier = Modifier.fillMaxWidth(), minLines = 2, maxLines = 4
                        )
                        OutlinedButton(
                            onClick = {
                                val text = draft
                                sending = true
                                scope.launch {
                                    try {
                                        val sent = AndroidSyncClient.sendText(context, text)
                                        if (sent) {
                                            if (draft == text) draft = ""
                                            record("Sent text to $connectedMac")
                                        }
                                        sending = false
                                        snackbar.showSnackbar(if (sent) "Copied to the Mac clipboard" else "Couldn’t send text. Try again.")
                                    } finally {
                                        sending = false
                                    }
                                }
                            },
                            enabled = status.online && draft.isNotBlank() && !sending && !disconnecting
                        ) { Text(if (sending) "Sending…" else "Send text") }
                    }

                    Panel {
                        Text("Receive from Mac", style = MaterialTheme.typography.titleLarge)
                        Text("Keep MagicBridge open while sending from your Mac. Files are saved to Downloads/MagicBridge.",
                            style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }

                    Panel {
                        Text("Sharing", style = MaterialTheme.typography.titleLarge)
                        SharingSwitch("Phone files", "Let your Mac browse Android’s accessible media and public folders.", shareMedia) {
                            shareMedia = it
                            prefs.edit().putBoolean(AndroidSyncClient.SHARE_MEDIA, it).apply()
                            syncRequested++
                        }
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        SharingSwitch(
                            "Notification previews",
                            "Show eligible phone notifications on your Mac.",
                            shareNotifications
                        ) { enabled ->
                            shareNotifications = enabled
                            prefs.edit().putBoolean(AndroidSyncClient.SHARE_NOTIFICATIONS, enabled).apply()
                        }
                        TextButton(onClick = { systemSettings.launch(appSettings()) }) {
                            Text("Manage Android permissions")
                        }
                    }

                    if (activity.isNotEmpty()) {
                        Panel {
                            Text("Recent activity", style = MaterialTheme.typography.titleLarge)
                            activity.forEach { Text(it, style = MaterialTheme.typography.bodyMedium) }
                        }
                    }
                    TextButton(
                        onClick = { confirmUnpair = true },
                        enabled = !disconnecting && !sending && !uploading
                    ) { Text(if (disconnecting) "Unpairing…" else "Unpair Mac", color = MaterialTheme.colorScheme.error) }
                }
            }
        }
    }
    if (confirmUnpair) {
        AlertDialog(
            onDismissRequest = { confirmUnpair = false },
            title = { Text("Unpair $macName?") },
            text = { Text("File access and notification sharing will stop.") },
            dismissButton = { TextButton(onClick = { confirmUnpair = false }) { Text("Cancel") } },
            confirmButton = { TextButton(onClick = {
                confirmUnpair = false
                disconnecting = true
                scope.launch {
                    val notified = AndroidSyncClient.unpair(context)
                    macName = null
                    draft = ""
                    activity = emptyList()
                    disconnecting = false
                    if (!notified) snackbar.showSnackbar("Unpaired here. Remove this phone in MagicBridge on your Mac.")
                }
            }) { Text("Unpair") } }
        )
    }
}

@Composable
private fun PermissionRow(
    title: String,
    description: String,
    granted: Boolean,
    actionLabel: String,
    onRequest: () -> Unit
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(title, style = MaterialTheme.typography.titleMedium)
        Text(description, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (granted) {
            Text("Allowed", color = Mint, style = MaterialTheme.typography.labelLarge,
                modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
        } else {
            OutlinedButton(onClick = onRequest) { Text(actionLabel) }
        }
    }
}

@Composable
private fun Panel(content: @Composable ColumnScope.() -> Unit) {
    Surface(
        shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant), modifier = Modifier.fillMaxWidth()
    ) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp), content = content)
    }
}

@Composable
private fun ConnectionCard(title: String, message: String, online: Boolean?) {
    Surface(shape = RoundedCornerShape(28.dp), modifier = Modifier.fillMaxWidth(), color = Ink) {
        Column(
            Modifier.fillMaxWidth().padding(2.dp),
        ) {
            Column(
                Modifier.fillMaxWidth().backgroundMagicBridge().padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    DeviceMark(Modifier.size(54.dp), LightBlue)
                    Spacer(Modifier.weight(1f))
                    if (online != null) {
                        Surface(shape = RoundedCornerShape(50), color = (if (online) Mint else LightBlue).copy(alpha = 0.12f)) {
                            Text(
                                if (online) "Online" else "Offline", color = if (online) Mint else LightBlue,
                                style = MaterialTheme.typography.labelMedium, modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp)
                            )
                        }
                    }
                }
                Text(title, color = Color.White, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                Text(message, color = LightBlue, style = MaterialTheme.typography.bodyMedium,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            }
        }
    }
}

private fun Modifier.backgroundMagicBridge(): Modifier = this.then(
    Modifier.background(Brush.linearGradient(listOf(Ink, Color(0xFF17395D))), RoundedCornerShape(26.dp))
)

@Composable
private fun DeviceMark(modifier: Modifier, color: Color) {
    Canvas(modifier) {
        val unit = size.minDimension / 32
        val corner = CornerRadius(3 * unit)
        val stroke = Stroke(1.7f * unit)
        drawRoundRect(color, Offset(2 * unit, 5 * unit), Size(22 * unit, 15 * unit), corner, style = stroke)
        drawLine(color, Offset(1 * unit, 24 * unit), Offset(17 * unit, 24 * unit), strokeWidth = stroke.width)
        drawRoundRect(Ink, Offset(19 * unit, 12 * unit), Size(11 * unit, 16 * unit), corner)
        drawRoundRect(color, Offset(19 * unit, 12 * unit), Size(11 * unit, 16 * unit), corner, style = stroke)
    }
}

@Composable
private fun SharingSwitch(title: String, description: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    ListItem(
        headlineContent = { Text(title, fontWeight = FontWeight.Medium) },
        supportingContent = { Text(description) },
        trailingContent = { Switch(checked = checked, onCheckedChange = onChange, modifier = Modifier.semantics {
            contentDescription = title
        }) },
        colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surface)
    )
}
