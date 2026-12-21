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
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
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
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        )
        setContent {
            MaterialExpressiveTheme(
                colorScheme = MagicBridgeColors,
                motionScheme = MotionScheme.expressive(),
                typography = MagicBridgeType,
                shapes = MagicBridgeShapes
            ) {
                MagicBridgeScreen()
            }
        }
    }
}

private val Blue = Color(0xFF72B9FF)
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
private val MagicBridgeType = Typography(
    headlineMedium = TextStyle(fontSize = 30.sp, lineHeight = 36.sp, fontWeight = FontWeight.Bold),
    titleLarge = TextStyle(fontSize = 22.sp, lineHeight = 28.sp, fontWeight = FontWeight.SemiBold)
)

private val MagicBridgeShapes = Shapes(
    medium = RoundedCornerShape(16.dp),
    large = RoundedCornerShape(22.dp),
    extraLarge = RoundedCornerShape(28.dp)
)

private enum class Destination(val label: String) {
    TRANSFER("Transfer"),
    ACTIVITY("Activity"),
    SETTINGS("Settings")
}

private const val ACCESS_ONBOARDING_COMPLETED = "required_access_onboarding_completed"

@OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun MagicBridgeScreen() {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences(AndroidSyncClient.PREFS, Context.MODE_PRIVATE) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val installedVersion = remember { GitHubUpdates.installedVersion(context) }
    var availableUpdate by remember { mutableStateOf<GitHubUpdates.Release?>(null) }
    var checkingUpdates by remember { mutableStateOf(false) }
    var lastUpdateCheck by remember { mutableStateOf<Long?>(null) }
    var downloadingUpdate by remember { mutableStateOf(false) }
    var updateMessage by remember { mutableStateOf<String?>(null) }
    var pendingInstall by rememberSaveable { mutableStateOf<String?>(null) }

    suspend fun checkForUpdates(manual: Boolean) {
        if (checkingUpdates || downloadingUpdate) return
        val now = android.os.SystemClock.elapsedRealtime()
        if (!manual && lastUpdateCheck?.let { now - it < 86_400_000 } == true) return
        checkingUpdates = true
        if (manual) updateMessage = null
        lastUpdateCheck = now
        try {
            availableUpdate = GitHubUpdates.latest(context)
            if (manual && availableUpdate == null) updateMessage = "MagicBridge is up to date."
        } catch (error: CancellationException) {
            lastUpdateCheck = null
            throw error
        } catch (_: Exception) {
            if (manual) updateMessage = "Couldn’t check GitHub Releases. Try again later."
        } finally {
            checkingUpdates = false
        }
    }

    fun openInstaller(file: File) {
        try {
            context.startActivity(GitHubUpdates.installIntent(context, file))
        } catch (_: Exception) {
            scope.launch { snackbar.showSnackbar("Couldn’t open the Android package installer.") }
        }
    }

    val installPermission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        val file = pendingInstall?.let { File(context.cacheDir, "updates/$it") }
        pendingInstall = null
        if (file?.isFile == true && context.packageManager.canRequestPackageInstalls()) {
            openInstaller(file)
        }
    }

    fun installUpdate(release: GitHubUpdates.Release) {
        if (downloadingUpdate) return
        downloadingUpdate = true
        scope.launch {
            try {
                val apk = GitHubUpdates.download(context, release)
                if (context.packageManager.canRequestPackageInstalls()) {
                    openInstaller(apk)
                } else {
                    pendingInstall = apk.name
                    installPermission.launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.fromParts("package", context.packageName, null)))
                }
            } catch (error: CancellationException) {
                throw error
            } catch (_: Exception) {
                pendingInstall = null
                snackbar.showSnackbar("Couldn’t download or verify the MagicBridge update.")
            } finally {
                downloadingUpdate = false
            }
        }
    }

    LaunchedEffect(lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                checkForUpdates(manual = false)
                delay(86_400_000)
            }
        }
    }
    var macName by remember {
        mutableStateOf(prefs.getString("paired_mac_name", null).takeIf { prefs.contains(AndroidSyncClient.SESSION) })
    }
    var manual by rememberSaveable { mutableStateOf(false) }
    var invitation by remember { mutableStateOf("") }
    var pairError by remember { mutableStateOf<String?>(null) }
    var busyPairing by remember { mutableStateOf(false) }
    var scanning by remember { mutableStateOf(false) }
    val connectionUI by BridgeConnectionService.connectionUI.collectAsState()
    val status = connectionUI.status
    val syncing = connectionUI.syncing
    var uploading by remember { mutableStateOf(false) }
    var sending by remember { mutableStateOf(false) }
    var disconnecting by remember { mutableStateOf(false) }
    var confirmUnpair by remember { mutableStateOf(false) }
    var draft by remember { mutableStateOf("") }
    var destination by rememberSaveable { mutableStateOf(Destination.TRANSFER) }
    val activity by BridgeActivityHistory.entries.collectAsState()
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
        if (!photoAccess || !notificationAccess) BridgeConnectionService.stop(context)
    }

    fun appSettings() = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
        Uri.fromParts("package", context.packageName, null))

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
                    BridgeActivityHistory.add("Paired with ${payload.deviceName}", "Device connected")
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
                        onSuccess = { name -> "Sent $name".also { BridgeActivityHistory.add(name, "Sent to Mac") } },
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

    val eligibleToConnect = macName != null && !disconnecting && !showAccessOnboarding
    DisposableEffect(lifecycle, eligibleToConnect) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME && eligibleToConnect && RequiredAccess.granted(context)) {
                BridgeConnectionService.startOrRefresh(context)
            }
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }

    val pairedDashboard = macName != null && !showAccessOnboarding
    val keyboardVisible = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    BackHandler(enabled = !showAccessOnboarding && macName == null && manual && !busyPairing) { manual = false }
    BackHandler(enabled = pairedDashboard && destination != Destination.TRANSFER) {
        destination = Destination.TRANSFER
    }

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
        bottomBar = {
            if (pairedDashboard && !keyboardVisible) {
                FloatingDestinationBar(
                    selected = destination,
                    onSelect = { destination = it }
                )
            }
        },
        snackbarHost = { SnackbarHost(snackbar) }
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).imePadding(), contentAlignment = Alignment.TopCenter) {
            key(pairedDashboard, destination) {
                Column(
                    Modifier.widthIn(max = 580.dp).fillMaxWidth().verticalScroll(rememberScrollState())
                        .padding(horizontal = 20.dp, vertical = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp)
                ) {
                    availableUpdate?.let { release ->
                        Panel {
                            PanelTitle("MagicBridge ${release.version} available")
                            Text("Install the latest release from GitHub.")
                            Button(onClick = { installUpdate(release) }, enabled = !downloadingUpdate) {
                                BusyButtonText(if (downloadingUpdate) "Downloading…" else "Download and install",
                                    busy = downloadingUpdate)
                            }
                        }
                    }
                    val connectedMac = macName
                    if (showAccessOnboarding) {
                        ConnectionSummary(
                            if (connectedMac == null) "Set up MagicBridge" else "Check app permissions",
                            if (connectedMac == null) "Allow photo and notification access before pairing."
                            else "Restore these permissions to reconnect.",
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
                            Text(
                                "${listOf(photoAccess, notificationAccess).count { it }} of 2 permissions allowed",
                                style = MaterialTheme.typography.labelLarge,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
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
                        ConnectionSummary("Pair your Mac", "On your Mac, open MagicBridge and choose Pair your phone. Keep both devices on the same Wi-Fi.", null)
                        Panel {
                            Button(
                                shapes = ButtonDefaults.shapes(),
                                onClick = {
                                    pairError = null
                                    scanning = true
                                    val options = GmsBarcodeScannerOptions.Builder()
                                        .setBarcodeFormats(Barcode.FORMAT_QR_CODE).enableAutoZoom().build()
                                    GmsBarcodeScanning.getClient(context, options).startScan()
                                        .addOnSuccessListener { pair(it.rawValue.orEmpty()) }
                                        .addOnFailureListener {
                                            pairError = "Scanner unavailable. Paste the setup code below."
                                            manual = true
                                        }
                                        .addOnCompleteListener { scanning = false }
                                },
                                enabled = !busyPairing && !scanning,
                                modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                            ) {
                                BusyButtonText(
                                    when {
                                        busyPairing -> "Connecting…"
                                        scanning -> "Opening scanner…"
                                        else -> "Scan Mac QR code"
                                    },
                                    busy = busyPairing || scanning
                                )
                            }
                            if (manual) {
                                OutlinedTextField(
                                    value = invitation, onValueChange = { invitation = it; pairError = null },
                                    label = { Text("Setup code") }, singleLine = true, enabled = !busyPairing,
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri),
                                    modifier = Modifier.fillMaxWidth()
                                )
                                OutlinedButton(onClick = { pair(invitation) }, enabled = invitation.isNotBlank() && !busyPairing,
                                    modifier = Modifier.fillMaxWidth()) {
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
                    } else when (destination) {
                        Destination.TRANSFER -> {
                            ConnectionSummary(connectedMac, status.message, status.online) {
                                TextButton(
                                    onClick = { if (status.needsPairing) confirmUnpair = true else BridgeConnectionService.startOrRefresh(context) },
                                    enabled = !syncing && !disconnecting
                                ) {
                                    BusyButtonText(
                                        when {
                                            status.needsPairing -> "Pair again"
                                            syncing && !status.online -> "Checking…"
                                            connectionUI.running -> "Refresh"
                                            else -> "Reconnect"
                                        },
                                        busy = syncing && !status.online
                                    )
                                }
                            }
                            Panel {
                                PanelTitle("Send files")
                                Text("Choose a file up to 18 MB to send to your Mac.",
                                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                Button(
                                    shapes = ButtonDefaults.shapes(),
                                    onClick = { filePicker.launch("*/*") }, enabled = status.online && !uploading && !disconnecting,
                                    modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp)
                                ) { BusyButtonText(if (uploading) "Sending file…" else "Choose a file", busy = uploading) }
                            }
                            Panel {
                                PanelTitle("Send text")
                                Text("Copy text or a link directly to your Mac clipboard.",
                                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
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
                                                    BridgeActivityHistory.add("Text sent", "Copied to the Mac clipboard")
                                                }
                                                sending = false
                                                snackbar.showSnackbar(if (sent) "Copied to the Mac clipboard" else "Couldn’t send text. Try again.")
                                            } finally {
                                                sending = false
                                            }
                                        }
                                    },
                                    enabled = status.online && draft.isNotBlank() && !sending && !disconnecting,
                                    modifier = Modifier.fillMaxWidth()
                                ) { BusyButtonText(if (sending) "Sending…" else "Send text", busy = sending) }
                            }

                            Panel {
                                PanelTitle("Receive from Mac")
                                Text("Files from your Mac are saved to Downloads/MagicBridge while the connection is active.",
                                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                        }

                        Destination.ACTIVITY -> {
                            ActivityPanel(activity)
                        }

                        Destination.SETTINGS -> {
                            Panel {
                                PanelTitle("Connection")
                                Text(connectedMac, style = MaterialTheme.typography.titleMedium)
                                Text(status.message, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                if (connectionUI.running) {
                                    OutlinedButton(onClick = { BridgeConnectionService.stop(context) }) {
                                        Text("Pause connection")
                                    }
                                } else {
                                    OutlinedButton(onClick = {
                                        if (status.needsPairing) confirmUnpair = true
                                        else BridgeConnectionService.startOrRefresh(context)
                                    }, enabled = !disconnecting) {
                                        Text(if (status.needsPairing) "Pair again" else "Reconnect")
                                    }
                                }
                            }

                            Panel {
                                PanelTitle("Sharing")
                                SharingSwitch("Phone files", "Let your Mac browse Android’s accessible media and public folders.", shareMedia) {
                                    shareMedia = it
                                    prefs.edit().putBoolean(AndroidSyncClient.SHARE_MEDIA, it).apply()
                                    if (connectionUI.running) BridgeConnectionService.startOrRefresh(context)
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

                            Panel {
                                PanelTitle("Paired device")
                                Text("Unpair to stop sharing with $connectedMac.",
                                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                                TextButton(
                                    onClick = { confirmUnpair = true },
                                    enabled = !disconnecting && !sending && !uploading
                                ) { Text(if (disconnecting) "Unpairing…" else "Unpair Mac", color = MaterialTheme.colorScheme.error) }
                            }
                        }
                    }

                    if (!pairedDashboard || destination == Destination.SETTINGS) {
                        Panel {
                            PanelTitle("Software update")
                            Text("MagicBridge $installedVersion", color = MaterialTheme.colorScheme.onSurfaceVariant)
                            updateMessage?.let { Text(it) }
                            OutlinedButton(onClick = { scope.launch { checkForUpdates(manual = true) } },
                                enabled = !checkingUpdates && !downloadingUpdate) {
                                BusyButtonText(if (checkingUpdates) "Checking…" else "Check for updates",
                                    busy = checkingUpdates)
                            }
                        }
                    }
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
                BridgeConnectionService.stop(context)
                scope.launch {
                    val notified = AndroidSyncClient.unpair(context)
                    macName = null
                    draft = ""
                    BridgeActivityHistory.clear()
                    destination = Destination.TRANSFER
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
        shape = MaterialTheme.shapes.extraLarge, color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant), modifier = Modifier.fillMaxWidth()
    ) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(10.dp), content = content)
    }
}

@Composable
private fun ConnectionSummary(
    title: String,
    message: String,
    online: Boolean?,
    actions: (@Composable () -> Unit)? = null
) {
    val surface = MaterialTheme.colorScheme.surface
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = MaterialTheme.shapes.large,
        color = surface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant)
    ) {
        ListItem(
            headlineContent = {
                Text(title, fontWeight = FontWeight.SemiBold, modifier = Modifier.semantics { heading() })
            },
            supportingContent = {
                Row(
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    if (online != null) {
                        Box(
                            Modifier.padding(top = 6.dp).size(6.dp).background(
                                if (online) Mint else MaterialTheme.colorScheme.outline,
                                CircleShape
                            )
                        )
                    }
                    Text(message)
                }
            },
            leadingContent = {
                DeviceMark(Modifier.size(27.dp), MaterialTheme.colorScheme.primary, background = surface)
            },
            trailingContent = actions,
            colors = ListItemDefaults.colors(containerColor = surface)
        )
    }
}

@Composable
private fun DeviceMark(
    modifier: Modifier,
    color: Color,
    background: Color = MaterialTheme.colorScheme.background
) {
    Canvas(modifier) {
        val unit = size.minDimension / 32
        val corner = CornerRadius(3 * unit)
        val stroke = Stroke(1.7f * unit)
        drawRoundRect(color, Offset(2 * unit, 5 * unit), Size(22 * unit, 15 * unit), corner, style = stroke)
        drawLine(color, Offset(1 * unit, 24 * unit), Offset(17 * unit, 24 * unit), strokeWidth = stroke.width)
        drawRoundRect(background, Offset(19 * unit, 12 * unit), Size(11 * unit, 16 * unit), corner)
        drawRoundRect(color, Offset(19 * unit, 12 * unit), Size(11 * unit, 16 * unit), corner, style = stroke)
    }
}

@Composable
private fun PanelTitle(title: String) {
    Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold,
        modifier = Modifier.semantics { heading() })
}

@Composable
private fun ActivityPanel(activity: List<BridgeActivityHistory.Entry>) {
    val formatter = remember { DateTimeFormatter.ofLocalizedDateTime(FormatStyle.SHORT).withZone(ZoneId.systemDefault()) }
    Panel {
        PanelTitle("Activity")
        if (activity.isEmpty()) {
            Text("No transfers yet", style = MaterialTheme.typography.titleMedium)
            Text("Files sent or received and text sent to your Mac will appear here.",
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        } else {
            activity.forEachIndexed { index, entry ->
                if (index != 0) HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                Column(Modifier.padding(vertical = 6.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(entry.title, style = MaterialTheme.typography.titleMedium)
                    Text(entry.detail, style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text(formatter.format(entry.time), style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun FloatingDestinationBar(selected: Destination, onSelect: (Destination) -> Unit) {
    BoxWithConstraints(
        modifier = Modifier
            .fillMaxWidth()
            .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Bottom))
            .padding(horizontal = 16.dp, vertical = 10.dp),
        contentAlignment = Alignment.Center
    ) {
        val iconPosition = if (maxWidth >= 360.dp && LocalDensity.current.fontScale <= 1.15f) {
            NavigationItemIconPosition.Start
        } else {
            NavigationItemIconPosition.Top
        }
        Surface(
            modifier = Modifier.widthIn(max = 444.dp).fillMaxWidth(),
            shape = CircleShape,
            color = MaterialTheme.colorScheme.surfaceContainerHigh,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
            shadowElevation = 8.dp
        ) {
            // Let the bar divide the available width without imposing the pill's minimum width on each item.
            Box(Modifier.padding(horizontal = 5.dp)) {
                ShortNavigationBar(
                    containerColor = Color.Transparent,
                    windowInsets = WindowInsets(0, 0, 0, 0),
                    arrangement = ShortNavigationBarArrangement.EqualWeight
                ) {
                    Destination.entries.forEach { tab ->
                        ShortNavigationBarItem(
                            selected = selected == tab,
                            onClick = { onSelect(tab) },
                            icon = { NavigationGlyph(tab) },
                            label = { Text(tab.label) },
                            iconPosition = iconPosition,
                            colors = ShortNavigationBarItemDefaults.colors(
                                selectedIconColor = MaterialTheme.colorScheme.onPrimary,
                                selectedTextColor = if (iconPosition == NavigationItemIconPosition.Start) {
                                    MaterialTheme.colorScheme.onPrimary
                                } else {
                                    MaterialTheme.colorScheme.primary
                                },
                                selectedIndicatorColor = MaterialTheme.colorScheme.primary,
                                unselectedIconColor = MaterialTheme.colorScheme.onSurfaceVariant,
                                unselectedTextColor = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun BusyButtonText(label: String, busy: Boolean) {
    if (busy) {
        LoadingIndicator(modifier = Modifier.size(20.dp), color = LocalContentColor.current)
        Spacer(Modifier.width(8.dp))
    }
    Text(label)
}

@Composable
private fun NavigationGlyph(destination: Destination) {
    val tint = LocalContentColor.current
    Canvas(Modifier.size(24.dp)) {
        val unit = size.width / 24
        fun line(x1: Int, y1: Int, x2: Int, y2: Int) {
            drawLine(tint, Offset(x1 * unit, y1 * unit), Offset(x2 * unit, y2 * unit),
                strokeWidth = 2 * unit, cap = StrokeCap.Round)
        }
        when (destination) {
            Destination.TRANSFER -> {
                line(4, 8, 20, 8); line(20, 8, 16, 4); line(20, 8, 16, 12)
                line(20, 16, 4, 16); line(4, 16, 8, 12); line(4, 16, 8, 20)
            }
            Destination.ACTIVITY -> {
                drawCircle(tint, 8 * unit, style = Stroke(2 * unit))
                line(12, 8, 12, 12); line(12, 12, 15, 14)
            }
            Destination.SETTINGS -> {
                line(4, 7, 20, 7); line(8, 5, 8, 9)
                line(4, 12, 20, 12); line(16, 10, 16, 14)
                line(4, 17, 20, 17); line(10, 15, 10, 19)
            }
        }
    }
}

@Composable
private fun SharingSwitch(title: String, description: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    ListItem(
        headlineContent = { Text(title, fontWeight = FontWeight.Medium) },
        supportingContent = { Text(description) },
        trailingContent = { Switch(checked = checked, onCheckedChange = null) },
        modifier = Modifier.toggleable(value = checked, role = Role.Switch, onValueChange = onChange),
        colors = ListItemDefaults.colors(containerColor = MaterialTheme.colorScheme.surface)
    )
}
