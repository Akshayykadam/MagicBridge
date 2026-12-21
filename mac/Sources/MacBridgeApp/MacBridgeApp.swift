import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers
import MacBridgeCore
import Sparkle

enum SidebarTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case notifications = "Notifications"
    case files = "Files"
    case photos = "Photos"
    case music = "Music"
    case clipboard = "Clipboard"
    case settings = "Settings"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .notifications: return "bell"
        case .files: return "folder"
        case .photos: return "photo"
        case .music: return "music.note"
        case .clipboard: return "doc.on.clipboard"
        case .settings: return "gearshape"
        }
    }
}

enum MacOnboardingStep: Int, CaseIterable {
    case welcome = 0
    case pairDevice = 1
    case ready = 2
}

struct ActivityItem: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let subtitle: String
    let timestamp: Date
}

struct TransferQueueItem: Identifiable, Equatable {
    let id = UUID()
    let fileName: String
    let sizeLabel: String
    let savedURL: URL
}

struct PhoneBrowserEntry: Identifiable, Equatable {
    var id: String { relativePath }
    let name: String
    let relativePath: String
    let isFolder: Bool
    let byteSize: Int64
}

@MainActor
final class DashboardViewModel: ObservableObject {
    @Published var showOnboarding: Bool
    @Published var onboardingStep: MacOnboardingStep = .welcome
    @Published var pairingURI: String = ""
    @Published var pairingExpiry: Date?
    @Published var listenerReady = false
    @Published var selectedTab: SidebarTab = .overview
    @Published var connectionState: ConnectionState = .unpaired
    @Published var deviceName: String = "No phone paired"
    @Published var batteryPercent: Int? = nil
    @Published var isCharging: Bool = false
    @Published var quietMode = UserDefaults.standard.bool(forKey: "macbridge.notifications.quiet") {
        didSet { UserDefaults.standard.set(quietMode, forKey: "macbridge.notifications.quiet") }
    }
    @Published var recentActivity: [ActivityItem] = []
    @Published var notifications: [SyncedNotification] = []
    @Published var transferQueue: [TransferQueueItem] = []
    @Published var remotePhotos: [LivePhotoItem] = []
    @Published var phoneFileBaseURL: String? = nil
    @Published var receiveBaseURL: String?
    @Published var isSendingFiles = false
    @Published var sendProgress: String?
    @Published var sendFeedback: String?
    var canSendFiles: Bool { connectionState == .connected && receiveBaseURL != nil && !isSendingFiles }
    @Published var currentBrowsePath = ""
    @Published var browseError: String?
    @Published var lastClipboard: (count: Int, time: Date)?
    private var browseRequest = UUID()
    private var lastSeen: Date?
    private var pairingGeneration = UUID()
    private var refreshTask: Task<Void, Never>?
    @Published var browserEntries: [PhoneBrowserEntry] = []
    @Published var isBrowsing: Bool = false

    private let pairingServer = LocalPairingServer()
    private var listeningPort: Int?

    init() {
        let completed = UserDefaults.standard.bool(forKey: "macbridge.ftue.completed")
        self.showOnboarding = !completed
        if UserDefaults.standard.string(forKey: "nearspan.session") != nil,
           let savedName = UserDefaults.standard.string(forKey: "macbridge.paired.deviceName"), !savedName.isEmpty {
            self.deviceName = savedName
            self.connectionState = .offline
        }
        pairingServer.start(
            onReady: { [weak self] _, port in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.listeningPort = port
                    self.listenerReady = true
                    if self.onboardingStep == .pairDevice { await self.regeneratePairingQR() }
                }
            },
            onPair: { [weak self] signal in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    withAnimation(.snappy) {
                        self.handlePairedDevice(
                            deviceName: signal.deviceName,
                            batteryPercent: signal.batteryPercent,
                            isCharging: signal.isCharging
                        )
                    }
                }
            },
            onUnpair: { [weak self] in
                Task { @MainActor [weak self] in self?.clearDevice() }
            },
            onStatus: { [weak self] status in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let name = status.deviceName, !name.isEmpty, self.deviceName != name {
                        self.deviceName = name
                        UserDefaults.standard.set(name, forKey: "macbridge.paired.deviceName")
                    }
                    self.connectionState = .connected
                    self.lastSeen = Date()
                    self.batteryPercent = status.batteryPercent
                    self.isCharging = status.isCharging
                    self.receiveBaseURL = status.receiveBaseURL
                    if self.phoneFileBaseURL != status.fileBaseURL {
                        self.phoneFileBaseURL = status.fileBaseURL
                        self.browserEntries = []
                        if status.fileBaseURL == nil { self.remotePhotos = [] }
                        if self.selectedTab == .files { await self.browsePhoneFolder(path: self.currentBrowsePath) }
                    }
                }
            },
            onClipboard: { [weak self] clip in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(clip.text, forType: .string)
                    self.lastClipboard = (clip.text.count, Date())
                    self.logActivity(
                        title: "Clipboard received",
                        subtitle: "\(clip.text.count) characters copied"
                    )
                }
            },
            onNotification: { [weak self] notif in
                Task { @MainActor [weak self] in
                    guard let self, !self.quietMode else { return }
                    if let idx = self.notifications.firstIndex(where: { $0.key == notif.key }) {
                        self.notifications[idx] = notif
                    } else {
                        self.notifications.insert(notif, at: 0)
                        if self.notifications.count > 100 { self.notifications.removeLast() }
                    }
                }
            },
            onNotificationRemove: { [weak self] key in
                Task { @MainActor [weak self] in
                    self?.notifications.removeAll { $0.key == key }
                }
            },
            onPhotos: { [weak self] photos in
                Task { @MainActor [weak self] in
                    self?.remotePhotos = photos
                }
            },
            onFileUpload: { [weak self] uploaded in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let sizeStr = ByteCountFormatter.string(fromByteCount: uploaded.byteSize, countStyle: .file)
                    self.transferQueue.insert(
                        TransferQueueItem(fileName: uploaded.fileName, sizeLabel: sizeStr, savedURL: uploaded.savedURL),
                        at: 0
                    )
                    if self.transferQueue.count > 30 { self.transferQueue.removeLast() }
                    self.logActivity(
                        title: "Received \(uploaded.fileName)",
                        subtitle: "Downloads/MacBridge • \(sizeStr)"
                    )
                }
            }
        )
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                self.refreshConnection()
            }
        }
    }

    deinit {
        refreshTask?.cancel()
    }

    func regeneratePairingQR() async {
        let generation = UUID()
        pairingGeneration = generation
        guard let port = listeningPort, let endpoint = LocalPairingServer.localWiFiIPv4() else {
            pairingURI = ""
            pairingExpiry = nil
            return
        }
        let payload = await pairingServer.makeInvitation(endpoint: endpoint, port: port)
        guard pairingGeneration == generation, onboardingStep == .pairDevice else { return }
        pairingURI = (try? payload.encodeURI()) ?? ""
        pairingExpiry = payload.expiresAt
    }

    func refreshConnection() {
        if connectionState == .connected, let lastSeen, Date().timeIntervalSince(lastSeen) > 50 {
            connectionState = .offline
            batteryPercent = nil
            isCharging = false
        }
        notifications.removeAll { $0.expiresAt <= Date() }
    }

    func handlePairedDevice(deviceName: String, batteryPercent: Int?, isCharging: Bool) {
        UserDefaults.standard.set(deviceName, forKey: "macbridge.paired.deviceName")
        self.deviceName = deviceName
        self.connectionState = .connected
        self.batteryPercent = batteryPercent
        self.isCharging = isCharging
        self.lastSeen = Date()
        self.phoneFileBaseURL = nil
        self.receiveBaseURL = nil
        self.browserEntries = []
        self.remotePhotos = []
        self.notifications = []
        self.lastClipboard = nil
        self.pairingURI = ""
        self.pairingExpiry = nil
        self.onboardingStep = .ready

        logActivity(
            title: "Paired with \(deviceName)",
            subtitle: "Local Wi-Fi"
        )
    }

    func logActivity(title: String, subtitle: String) {
        recentActivity.insert(
            ActivityItem(title: title, subtitle: subtitle, timestamp: Date()),
            at: 0
        )
        if recentActivity.count > 30 { recentActivity.removeLast() }
    }

    func dismissNotification(key: String) {
        notifications.removeAll { $0.key == key }
    }

    func browsePhoneFolder(path: String) async {
        let request = UUID()
        browseRequest = request
        if currentBrowsePath != path { browserEntries = [] }
        currentBrowsePath = path
        browseError = nil
        isBrowsing = false
        guard let baseURL = phoneFileBaseURL,
              let url = liveMediaURL(base: baseURL, resource: "browse", query: [URLQueryItem(name: "path", value: path)]) else {
            browserEntries = []
            return
        }
        isBrowsing = true
        defer { if browseRequest == request { isBrowsing = false } }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawItems = obj["items"] as? [[String: Any]] else { throw URLError(.badServerResponse) }
            guard browseRequest == request, phoneFileBaseURL == baseURL else { return }
            browserEntries = rawItems.compactMap { entry in
                guard let name = entry["name"] as? String,
                      let path = entry["relativePath"] as? String else { return nil }
                let isFolder = (entry["isFolder"] as? Bool) ?? false
                let bytes = (entry["byteSize"] as? NSNumber)?.int64Value ?? 0
                return PhoneBrowserEntry(name: name, relativePath: path, isFolder: isFolder, byteSize: bytes)
            }
        } catch {
            guard browseRequest == request, phoneFileBaseURL == baseURL else { return }
            browserEntries = []
            browseError = "Couldn’t load this folder. Open MagicBridge on your phone and try again."
        }
    }

    func downloadURLForEntry(_ entry: PhoneBrowserEntry) -> String? {
        guard let baseURL = phoneFileBaseURL else { return nil }
        return liveMediaURL(base: baseURL, resource: "file", query: [
            URLQueryItem(name: "path", value: entry.relativePath)
        ])?.absoluteString
    }

    func remoteFileItem(for entry: PhoneBrowserEntry) -> LiveRemoteFileItem {
        LiveRemoteFileItem(
            folder: currentBrowsePath.isEmpty ? "Storage" : currentBrowsePath,
            name: entry.name,
            byteSize: entry.byteSize,
            downloadURL: downloadURLForEntry(entry)
        )
    }

    func fetchOriginalPhotoData(for photo: LivePhotoItem) async -> Data? {
        guard let urlString = photo.originalURL, let url = URL(string: urlString),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        return data
    }

    func copyOriginalPhoto(_ photo: LivePhotoItem) async -> Bool {
        guard let data = await fetchOriginalPhotoData(for: photo),
              let image = NSImage(data: data) else { return false }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.writeObjects([image]) else { return false }
        logActivity(title: "Copied \(photo.fileName)", subtitle: "Image copied to clipboard")
        return true
    }

    func downloadOriginalPhoto(_ photo: LivePhotoItem) async -> URL? {
        await download(urlString: photo.originalURL, name: photo.fileName)
    }

    func downloadRemoteFile(_ file: LiveRemoteFileItem) async -> URL? {
        await download(urlString: file.downloadURL, name: file.name)
    }

    private func download(urlString: String?, name: String) async -> URL? {
        guard let urlString, let url = URL(string: urlString),
              let (temporary, response) = try? await URLSession.shared.download(from: url) else { return nil }
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let files = FileManager.default
        let folder = files.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(LocalPairingServer.receivedFolderName, isDirectory: true)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let safeName = try FileNameSanitizer.sanitize(name)
            let destination = try FileNameSanitizer.uniqueDestinationURL(in: folder, fileName: safeName)
            try files.moveItem(at: temporary, to: destination)
            logActivity(title: "Downloaded \(destination.lastPathComponent)", subtitle: "Downloads/MacBridge")
            return destination
        } catch {
            return nil
        }
    }

    func sendFiles(_ files: [URL]) async {
        guard canSendFiles, let base = receiveBaseURL, !files.isEmpty else { return }
        isSendingFiles = true
        sendFeedback = nil
        defer {
            isSendingFiles = false
            sendProgress = nil
        }

        var sent = 0
        var failures: [String] = []
        for (offset, file) in files.enumerated() {
            let name = file.lastPathComponent
            sendProgress = "Sending \(offset + 1) of \(files.count) · \(name)"
            guard connectionState == .connected, receiveBaseURL == base else {
                failures.append("The phone disconnected before the remaining files could be sent.")
                break
            }
            let hasAccess = file.startAccessingSecurityScopedResource()
            defer { if hasAccess { file.stopAccessingSecurityScopedResource() } }
            do {
                try await PhoneFileSender.send(file: file, to: base)
                sent += 1
                logActivity(title: "Sent \(name)", subtitle: "Saved to Downloads/MagicBridge on \(deviceName)")
            } catch let failure as PhoneFileSender.Failure {
                failures.append("\(name): \(failure.localizedDescription)")
            } catch {
                failures.append("Couldn’t confirm delivery of \(name). Check Downloads/MagicBridge on your phone before retrying.")
            }
        }
        var messages: [String] = []
        if sent > 0 {
            messages.append(sent == 1 ? "1 file saved to Downloads/MagicBridge on your phone."
                                    : "\(sent) files saved to Downloads/MagicBridge on your phone.")
        }
        messages.append(contentsOf: failures)
        sendFeedback = messages.joined(separator: "\n")
    }

    func dragProvider(urlString: String?, fileName: String) -> NSItemProvider {
        let provider = NSItemProvider()
        guard let urlString, let url = URL(string: urlString),
              let name = try? FileNameSanitizer.sanitize(fileName) else { return provider }
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
        provider.suggestedName = name
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            Task {
                do {
                    let (source, response) = try await URLSession.shared.download(from: url)
                    defer { try? FileManager.default.removeItem(at: source) }
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let folder = FileManager.default.temporaryDirectory
                        .appendingPathComponent("MagicBridgeDrag", isDirectory: true)
                        .appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let destination = folder.appendingPathComponent(name)
                    try FileManager.default.moveItem(at: source, to: destination)
                    completion(destination, false, nil)
                    try? await Task.sleep(for: .seconds(300))
                    try? FileManager.default.removeItem(at: folder)
                } catch {
                    completion(nil, false, error)
                }
            }
            return nil
        }
        return provider
    }

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "macbridge.ftue.completed")
        withAnimation(.snappy) {
            showOnboarding = false
        }
    }

    func restartOnboarding() {
        onboardingStep = .pairDevice
        showOnboarding = true
    }

    func unpairDevice() {
        pairingServer.revokePairing()
        clearDevice()
    }

    private func clearDevice() {
        UserDefaults.standard.removeObject(forKey: "macbridge.paired.deviceName")
        connectionState = .unpaired
        deviceName = "No phone paired"
        batteryPercent = nil
        lastSeen = nil
        isCharging = false
        notifications = []
        remotePhotos = []
        phoneFileBaseURL = nil
        receiveBaseURL = nil
        browserEntries = []
        browseRequest = UUID()
        isBrowsing = false
        lastClipboard = nil
        if showOnboarding { onboardingStep = .welcome }
        logActivity(title: "Phone unpaired", subtitle: "Sharing ended")
    }
}

private let macUpdatesConfigured = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?
    private var updates: SPUStandardUpdaterController?

    func checkForUpdates() {
        updates?.checkForUpdates(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if macUpdatesConfigured {
            updates = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
            )
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let openMainWindow else { return true }
        sender.activate()
        openMainWindow()
        return false
    }
}

@main
struct MacBridgeLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = DashboardViewModel()

    var body: some Scene {
        Window("MagicBridge", id: "main") {
            MainWindowContent(model: model, appDelegate: appDelegate)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…", action: appDelegate.checkForUpdates)
                    .disabled(!macUpdatesConfigured)
            }
        }

        MenuBarExtra("MagicBridge", systemImage: "laptopcomputer.and.iphone") {
            MenuBarPopoverView(model: model, checkForUpdates: appDelegate.checkForUpdates)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MainWindowContent: View {
    @ObservedObject var model: DashboardViewModel
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if model.showOnboarding {
                MacOnboardingView(model: model)
            } else {
                DashboardRootView(model: model, checkForUpdates: appDelegate.checkForUpdates)
            }
        }
        .frame(minWidth: 760, minHeight: 540)
        .tint(magicBridgeBlue)
        .onAppear {
            let action = openWindow
            appDelegate.openMainWindow = { action(id: "main") }
        }
    }
}

struct StatusPill: View {
    let state: ConnectionState

    private var dotColor: Color {
        switch state {
        case .connected: return .green
        case .reconnecting, .pairing: return .orange
        case .permissionNeeded: return .yellow
        case .offline, .unpaired: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 6, height: 6)
            Text(state.displayTitle)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var model: DashboardViewModel
    let checkForUpdates: () -> Void
    @Environment(\.openWindow) private var openWindow
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                openWindow(id: "main")
                NSApp.activate()
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.deviceName)
                            .font(.headline)
                            .lineLimit(1)
                        Text(model.connectionState.displayTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 6)
                    if let battery = model.batteryPercent {
                        Text("\(battery)%")
                            .font(.callout.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Battery \(battery) percent")
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(8)
                .background(hovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovered = $0 }
            .accessibilityHint("Opens the MagicBridge window")

            if model.connectionState == .connected, let base = model.receiveBaseURL {
                Divider()
                PhonePlaybackControls(base: base)
                    .id(base)
            }
            if macUpdatesConfigured {
                Divider()
                Button(action: checkForUpdates) {
                    Label("Check for Updates…", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
        .padding(10)
        .frame(width: 260)
    }
}

private struct PhonePlaybackControls: View {
    enum Layout {
        case menuBar, overview, music
    }

    let base: String
    var layout: Layout = .menuBar
    private var compact: Bool { layout != .music }
    @State private var playback: PhonePlayback?
    @State private var loaded = false
    @State private var unavailable = false
    @State private var sending = false
    @State private var pendingVolume: Int?
    @State private var editingVolume = false
    @State private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 16) {
            if let playback {
                if layout == .overview {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 20) {
                            trackDetails(playback)
                                .frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
                            playerControls(playback).frame(width: 205)
                        }
                        stackedPlayer(playback)
                    }
                } else {
                    stackedPlayer(playback)
                }
            } else if compact || !loaded {
                Label(unavailable ? "Playback unavailable" : loaded ? "Nothing playing on your phone" : "Checking playback…",
                      systemImage: "music.note")
                    .font(compact ? .caption : .callout)
                    .foregroundStyle(.secondary)
            } else {
                ContentUnavailableView(
                    unavailable ? "Playback unavailable" : "Nothing playing",
                    systemImage: unavailable ? "wifi.slash" : "music.note",
                    description: Text(unavailable
                        ? "Reconnect MagicBridge on Android and check for app updates."
                        : "Start music in an Android app. The track and playback controls will appear here.")
                )
                .frame(maxWidth: .infinity, minHeight: 160)
            }
            if let feedback {
                Text(feedback).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .task {
            while !Task.isCancelled {
                if !sending, !editingVolume, pendingVolume == nil { await refresh() }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .task(id: editingVolume ? nil : pendingVolume) {
            guard !editingVolume, let level = pendingVolume, let playback else { return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard !Task.isCancelled else { return }
            await performControl {
                try await PhonePlaybackClient.setVolume(level, session: playback.session, to: base)
            }
            pendingVolume = nil
        }
    }

    private func stackedPlayer(_ playback: PhonePlayback) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 24) {
            trackDetails(playback)
            playerControls(playback)
        }
    }

    private func trackDetails(_ playback: PhonePlayback) -> some View {
        HStack(spacing: compact ? 10 : 24) {
            PhonePlaybackCover(base: base, playback: playback, size: compact ? 42 : 220, cornerRadius: compact ? 8 : 16)
                .id([playback.session, playback.artworkKey ?? ""])
            VStack(alignment: .leading, spacing: compact ? 3 : 10) {
                Text(playback.title)
                    .font(compact ? .callout.weight(.semibold) : .system(size: 32, weight: .bold))
                    .lineLimit(compact ? 1 : 2)
                    .help(playback.title)
                if !playback.artist.isEmpty {
                    playbackDetail(playback.artist, symbol: "person", compactFont: .caption)
                }
                if let album = playback.album, !album.isEmpty {
                    playbackDetail(album, symbol: "opticaldisc", compactFont: .caption2)
                        .accessibilityLabel("Album, \(album)")
                }
            }
        }
    }

    private func playbackDetail(_ text: String, symbol: String, compactFont: Font) -> some View {
        HStack(spacing: 10) {
            if !compact {
                Image(systemName: symbol)
                    .frame(width: 18)
                    .accessibilityHidden(true)
            }
            Text(text).lineLimit(1)
        }
        .font(compact ? compactFont : .system(size: 16))
        .foregroundStyle(.secondary)
        .help(text)
    }

    private func playerControls(_ playback: PhonePlayback) -> some View {
        VStack(spacing: compact ? 8 : 22) {
            HStack(spacing: compact ? 10 : 20) {
                playbackButton("Previous track", symbol: "backward.fill", .previous, enabled: playback.canPrevious)
                playbackButton(
                    playback.playing ? "Pause" : "Play",
                    symbol: playback.playing ? "pause.fill" : "play.fill",
                    playback.playing ? .pause : .play,
                    enabled: playback.playing ? playback.canPause : playback.canPlay
                )
                playbackButton("Next track", symbol: "forward.fill", .next, enabled: playback.canNext)
            }
            .frame(maxWidth: .infinity)
            if let volume = playback.volume, volume.maximum > 0 {
                volumeControls(volume, session: playback.session)
            }
        }
    }

    @ViewBuilder
    private func volumeControls(_ volume: PhonePlayback.Volume, session: String) -> some View {
        let currentLevel = min(max(pendingVolume ?? volume.level, 0), volume.maximum)
        let percentage = Int((Double(currentLevel) / Double(volume.maximum) * 100).rounded())
        if volume.absolute {
            HStack(spacing: 8) {
                Image(systemName: currentLevel == 0 ? "speaker.slash" : compact ? "speaker.wave.1" : "speaker.wave.2")
                    .font(compact ? .caption : .body)
                    .foregroundStyle(.secondary)
                    .frame(width: compact ? 16 : 24)
                    .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { Double(currentLevel) },
                        set: { updateVolume(Int($0.rounded()), current: currentLevel, maximum: volume.maximum) }
                    ),
                    in: 0...Double(volume.maximum),
                    label: { Text("Phone volume") },
                    onEditingChanged: { editingVolume = $0 }
                )
                .labelsHidden()
                .controlSize(compact ? .small : .regular)
                .tint(magicBridgeBlue)
                .accessibilityValue("\(percentage) percent")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: updateVolume(currentLevel + 1, current: currentLevel, maximum: volume.maximum)
                    case .decrement: updateVolume(currentLevel - 1, current: currentLevel, maximum: volume.maximum)
                    @unknown default: break
                    }
                }
                .onKeyPress(.leftArrow) {
                    updateVolume(currentLevel - 1, current: currentLevel, maximum: volume.maximum)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    updateVolume(currentLevel + 1, current: currentLevel, maximum: volume.maximum)
                    return .handled
                }
                .disabled(sending)
                Text("\(percentage)%")
                    .font((compact ? Font.caption : .body).monospacedDigit())
                    .foregroundStyle(compact ? .secondary : .primary)
                    .frame(width: compact ? 32 : 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: compact ? 320 : 620)
            .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 8) {
                Text("Phone volume").font(.caption).foregroundStyle(.secondary)
                Spacer()
                controlButton("Lower phone volume", symbol: "speaker.wave.1", enabled: currentLevel > 0) {
                    try await PhonePlaybackClient.adjustVolume(louder: false, session: session, to: base)
                }
                Text("\(percentage)%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                controlButton("Raise phone volume", symbol: "speaker.wave.3", enabled: currentLevel < volume.maximum) {
                    try await PhonePlaybackClient.adjustVolume(louder: true, session: session, to: base)
                }
            }
            .frame(maxWidth: 320)
            .frame(maxWidth: .infinity)
        }
    }

    private func updateVolume(_ level: Int, current: Int, maximum: Int) {
        let clamped = min(max(level, 0), maximum)
        guard !sending, clamped != current else { return }
        pendingVolume = clamped
    }

    private func playbackButton(
        _ label: String, symbol: String, _ command: PhonePlaybackClient.Command, enabled: Bool
    ) -> some View {
        controlButton(
            label, symbol: symbol, enabled: enabled,
            prominent: layout == .music && (command == .play || command == .pause)
        ) {
            guard let playback else { return }
            try await PhonePlaybackClient.send(command, session: playback.session, to: base)
        }
    }

    @ViewBuilder
    private func controlButton(
        _ label: String, symbol: String, enabled: Bool, prominent: Bool = false,
        action: @escaping () async throws -> Void
    ) -> some View {
        let button = Button {
            Task { await performControl(action) }
        } label: {
            Label(label, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(compact ? nil : .system(size: prominent ? 23 : 18, weight: .semibold))
                .frame(width: compact ? 26 : prominent ? 84 : 78, height: compact ? 20 : prominent ? 52 : 46)
        }
        .disabled(!enabled || sending || pendingVolume != nil)
        .help(label)

        if compact {
            button.buttonStyle(.bordered)
        } else {
            button.buttonStyle(MusicControlStyle(prominent: prominent))
        }
    }

    private func performControl(_ action: () async throws -> Void) async {
        guard !sending else { return }
        sending = true
        feedback = nil
        defer { sending = false }
        do {
            try await action()
            try await Task.sleep(for: .milliseconds(250))
        } catch {
            guard !Task.isCancelled else { return }
            feedback = "The phone couldn’t apply that control."
        }
        await refresh(afterCommand: true)
    }

    private func refresh(afterCommand: Bool = false) async {
        do {
            let result = try await PhonePlaybackClient.current(at: base)
            guard !Task.isCancelled, afterCommand || (!sending && !editingVolume && pendingVolume == nil) else { return }
            playback = result
            unavailable = false
        } catch {
            guard !Task.isCancelled, afterCommand || (!sending && !editingVolume && pendingVolume == nil) else { return }
            playback = nil
            unavailable = true
        }
        loaded = true
    }
}

private struct MusicControlStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: prominent ? 17 : 15)
        configuration.label
            .foregroundStyle(.white)
            .background(prominent ? magicBridgeBlue : .white.opacity(0.13), in: shape)
            .overlay {
                shape.strokeBorder(.white.opacity(focused ? 0.8 : 0.10), lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .opacity(enabled ? (configuration.isPressed ? 0.76 : 1) : 0.45)
    }
}

private struct PhonePlaybackCover: View {
    let base: String
    let playback: PhonePlayback
    let size: CGFloat
    let cornerRadius: CGFloat
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius).fill(.quaternary)
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .accessibilityHidden(true)
        .task {
            guard let key = playback.artworkKey,
                  let data = try? await PhonePlaybackClient.artwork(session: playback.session, key: key, at: base),
                  !Task.isCancelled else { return }
            image = NSImage(data: data)
        }
    }
}

private let magicBridgeBlue = Color(nsColor: .systemBlue)
private let magicBridgeLightBlue = Color(red: 0.73, green: 0.86, blue: 1)
private let magicBridgeMint = Color(red: 0.70, green: 0.95, blue: 0.84)

struct MagicBridgeBackdrop: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.06, green: 0.11, blue: 0.20), Color(red: 0.09, green: 0.22, blue: 0.36)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct MacOnboardingView: View {
    @ObservedObject var model: DashboardViewModel
    @State private var copiedCode = false
    @State private var qrImage: NSImage?

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { MagicBridgeBackdrop().ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .task(id: model.onboardingStep) {
            if model.onboardingStep == .pairDevice { await model.regeneratePairingQR() }
        }
        .task(id: model.pairingURI) {
            qrImage = model.pairingURI.isEmpty ? nil : generateQRCode(from: model.pairingURI)
            copiedCode = false
        }
    }

    private var content: some View {
        VStack(spacing: 20) {
            switch model.onboardingStep {
            case .welcome:
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(magicBridgeLightBlue)
                    .accessibilityHidden(true)
                title("MagicBridge", subtitle: "Bring your Android files, photos, text and notifications to this Mac.")
                Button("Pair your phone") { model.onboardingStep = .pairDevice }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                Button("Explore MagicBridge") { model.finishOnboarding() }
                    .buttonStyle(.borderless)

            case .pairDevice:
                title("Pair your phone", subtitle: "On the same Wi-Fi network, open MagicBridge on Android and choose Scan Mac QR code.")
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    let remaining = max(0, Int(ceil(model.pairingExpiry?.timeIntervalSince(clock.date) ?? 0)))
                    let qr = remaining > 0 ? qrImage : nil
                    Group {
                        if let qr {
                            Image(nsImage: qr).interpolation(.none).resizable().scaledToFit()
                                .padding(16)
                                .background(.white, in: RoundedRectangle(cornerRadius: 18))
                                .accessibilityLabel("Pairing QR code")
                        } else {
                            ContentUnavailableView(
                                model.pairingExpiry != nil ? "Code expired" : model.listenerReady ? "Waiting for Wi-Fi" : "Preparing pairing",
                                systemImage: model.pairingExpiry != nil ? "clock" : "wifi",
                                description: Text(model.pairingExpiry != nil
                                    ? "Refresh to create a new code."
                                    : "Your Mac needs a local network connection.")
                            )
                            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
                        }
                    }
                    .frame(width: 228, height: 228)
                    if qr != nil {
                        Text("Code expires in \(Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond)))")
                            .font(.caption.monospacedDigit()).foregroundStyle(magicBridgeLightBlue)
                    }
                    HStack {
                        Button(copiedCode ? "Code copied" : "Copy setup code") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(model.pairingURI, forType: .string)
                            copiedCode = true
                        }
                        .disabled(qr == nil)
                        Button("Refresh code") {
                            copiedCode = false
                            Task { await model.regeneratePairingQR() }
                        }
                        .disabled(!model.listenerReady)
                    }
                }
                Text("If scanning is unavailable, copy the setup code and paste it into Enter setup code on your phone.")
                    .font(.callout).foregroundStyle(magicBridgeLightBlue).multilineTextAlignment(.center)
                Text("Use a trusted Wi-Fi network. This preview sends data over unencrypted local connections.")
                    .font(.caption).foregroundStyle(magicBridgeLightBlue)
                Button("Back") {
                    if UserDefaults.standard.bool(forKey: "macbridge.ftue.completed") {
                        model.finishOnboarding()
                    } else {
                        model.onboardingStep = .welcome
                    }
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)

            case .ready:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(magicBridgeMint)
                    .accessibilityHidden(true)
                title("Paired with \(model.deviceName)", subtitle: "Send a file from your phone or enable sharing in the Android app.")
                Button("Open MagicBridge") { model.finishOnboarding() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 30)
        .padding(.vertical, 24)
    }

    private func title(_ heading: String, subtitle: String) -> some View {
        VStack(spacing: 6) {
            Text(heading).font(.system(size: 36, weight: .bold)).foregroundStyle(.white)
            Text(subtitle).font(.callout).foregroundStyle(magicBridgeLightBlue)
        }
        .multilineTextAlignment(.center)
    }

    private func generateQRCode(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let image = Self.qrContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: 196, height: 196))
    }

    private static let qrContext = CIContext()
}

struct DashboardRootView: View {
    @ObservedObject var model: DashboardViewModel
    let checkForUpdates: () -> Void

    var body: some View {
        NavigationSplitView {
            List(SidebarTab.allCases, selection: $model.selectedTab) { tab in
                HStack {
                    Label {
                        Text(tab.rawValue)
                    } icon: {
                        Image(systemName: tab.systemImage)
                            .foregroundStyle(model.selectedTab == tab ? Color.primary : magicBridgeBlue)
                    }
                    Spacer()
                    if tab == .notifications && !model.notifications.isEmpty {
                        Text("\(model.notifications.count)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .tag(tab)
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .top) {
                Label("MagicBridge", systemImage: "laptopcomputer.and.iphone")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(magicBridgeBlue)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 18)
                    .padding(.vertical, 10)
            }
            .navigationSplitViewColumnWidth(min: 175, ideal: 196, max: 230)
        } detail: {
            ScrollView {
                Group {
                    switch model.selectedTab {
                    case .overview:
                        OverviewPane(model: model)
                    case .notifications:
                        NotificationsPane(model: model)
                    case .files:
                        FilesPane(model: model)
                    case .photos:
                        PhotosPane(model: model)
                    case .music:
                        MusicPane(model: model)
                    case .clipboard:
                        ClipboardPane(model: model)
                    case .settings:
                        SettingsPane(model: model, checkForUpdates: checkForUpdates)
                    }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, 32)
                .frame(maxWidth: 940, alignment: .topLeading)
                .frame(maxWidth: .infinity)
            }
            .id(model.selectedTab)
            .background(Color(nsColor: .windowBackgroundColor))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if model.selectedTab != .overview {
                        StatusPill(state: model.connectionState)
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }
}

private struct PageIntro: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension View {
    func bridgeCard(radius: CGFloat = 16) -> some View {
        background(.regularMaterial, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct PanelSearch: View {
    let label: String
    @Binding var query: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(label, text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Label("Clear search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct OverviewPane: View {
    @ObservedObject var model: DashboardViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            PageIntro(title: "Overview", subtitle: "Your phone, playback, and recent activity.")
            HStack(spacing: 14) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 19))
                    .foregroundStyle(magicBridgeBlue)
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(model.deviceName)
                        .font(.headline)
                        .lineLimit(1)

                    Group {
                        if let battery = model.batteryPercent {
                            Label("Battery \(battery)%", systemImage: model.isCharging ? "bolt.fill" : batterySymbol(battery))
                        } else if model.connectionState == .unpaired {
                            Text("Pair an Android phone over Wi-Fi.")
                        } else {
                            Text("Open MagicBridge on your phone to reconnect.")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .layoutPriority(1)

                Spacer(minLength: 8)
                if model.connectionState != .unpaired {
                    StatusPill(state: model.connectionState)
                        .fixedSize()
                }
                if model.connectionState != .connected {
                    Button(model.connectionState == .unpaired ? "Pair phone" : "Pair again") {
                        model.restartOnboarding()
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .bridgeCard()

            if model.connectionState == .connected, let base = model.receiveBaseURL {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Now Playing")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.horizontal, 8)
                    PhonePlaybackControls(base: base, layout: .overview)
                        .id(base)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .bridgeCard()
            }

            HStack(spacing: 12) {
                OverviewShortcut(title: "Send files", detail: "Send or browse", systemImage: "arrow.up.doc") { model.selectedTab = .files }
                OverviewShortcut(title: "Photos", detail: "Browse your gallery", systemImage: "photo") { model.selectedTab = .photos }
                OverviewShortcut(title: "Clipboard", detail: "Paste text from Android", systemImage: "doc.on.clipboard") { model.selectedTab = .clipboard }
            }

            // Recent Activity
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent activity")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                if model.recentActivity.isEmpty {
                    Label("Transfers and received text will appear here.", systemImage: "tray")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                } else {
                    VStack(spacing: 0) {
                        ForEach(model.recentActivity.prefix(6)) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.callout)
                                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(item.timestamp, style: .time)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 10)
                            if item.id != model.recentActivity.prefix(6).last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }

    private func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case 0..<15: return "battery.0percent"
        case 15..<38: return "battery.25percent"
        case 38..<63: return "battery.50percent"
        case 63..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

struct OverviewShortcut: View {
    let title: String
    let detail: String
    let systemImage: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: systemImage).foregroundStyle(magicBridgeBlue)
                        .frame(width: 30, height: 30)
                        .background(magicBridgeBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(magicBridgeBlue.opacity(hovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 16))
            .bridgeCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct NotificationsPane: View {
    @ObservedObject var model: DashboardViewModel
    @State private var query = ""

    private var matches: [SyncedNotification] {
        guard !query.isEmpty else { return model.notifications }
        return model.notifications.filter {
            [$0.appName, $0.title, $0.body].contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageIntro(title: "Notifications", subtitle: "Read and hide previews sent from your Android phone.")
            HStack {
                if !model.notifications.isEmpty {
                    PanelSearch(label: "Search notifications", query: $query)
                }
                Spacer()
                Toggle("Pause previews", isOn: $model.quietMode).toggleStyle(.switch)
            }
            if model.quietMode {
                Label("New previews are paused on this Mac.", systemImage: "bell.slash")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if model.notifications.isEmpty {
                ContentUnavailableView(
                    "No notifications yet",
                    systemImage: "bell",
                    description: Text("Turn on Notification previews in Settings on your phone.")
                )
                .frame(maxWidth: .infinity, minHeight: 200)
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(matches) { item in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "bell.fill").font(.caption)
                                .foregroundStyle(magicBridgeBlue)
                                .frame(width: 30, height: 30)
                                .background(magicBridgeBlue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.appName).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                if !item.title.isEmpty { Text(item.title).font(.headline) }
                                if !item.body.isEmpty { Text(item.body).font(.callout).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Button {
                                model.dismissNotification(key: item.key)
                            } label: {
                                Label("Hide on Mac", systemImage: "xmark").labelStyle(.iconOnly)
                            }
                            .buttonStyle(.borderless)
                            .help("Hide this preview on Mac")
                        }
                        .padding(14)
                        .bridgeCard()
                    }
                }
            }
        }
    }
}

struct FilesPane: View {
    @ObservedObject var model: DashboardViewModel
    @State private var downloads = Set<String>()
    @State private var downloadError: String?
    @State private var choosingFiles = false
    @State private var dropTargeted = false
    @State private var query = ""

    private var visibleEntries: [PhoneBrowserEntry] {
        guard !query.isEmpty else { return model.browserEntries }
        return model.browserEntries.filter { $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageIntro(title: "Files", subtitle: "Send to your phone, browse its storage, or find files received by this Mac.")
            sendSection
            if !model.transferQueue.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Received on this Mac").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if let latest = model.transferQueue.first {
                            Button("Show in Finder") {
                                NSWorkspace.shared.open(latest.savedURL.deletingLastPathComponent())
                            }
                        }
                    }
                    ForEach(model.transferQueue.prefix(5)) { transfer in
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([transfer.savedURL])
                        } label: {
                            fileRow(transfer.fileName, detail: transfer.sizeLabel, icon: "arrow.down.doc")
                        }
                        .buttonStyle(.plain)
                        .help("Show in Finder")
                    }
                }
            }

            if model.phoneFileBaseURL == nil || model.connectionState != .connected {
                ContentUnavailableView(
                    model.connectionState == .connected ? "Phone files are off" : "Phone unavailable",
                    systemImage: model.connectionState == .connected ? "folder" : "wifi.slash",
                    description: Text(model.connectionState == .connected
                        ? "Turn on Phone files in MagicBridge settings on your phone."
                        : "Open MagicBridge on your phone to connect.")
                )
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Button {
                            let parent = model.currentBrowsePath.split(separator: "/").dropLast().joined(separator: "/")
                            Task { await model.browsePhoneFolder(path: parent) }
                        } label: {
                            Label("Parent folder", systemImage: "chevron.left").labelStyle(.iconOnly)
                        }
                        .disabled(model.currentBrowsePath.isEmpty)
                        Text(model.currentBrowsePath.isEmpty ? "Phone storage" : model.currentBrowsePath)
                            .font(.headline).lineLimit(1).truncationMode(.head)
                        Spacer()
                        if model.isBrowsing {
                            ProgressView().controlSize(.small).accessibilityLabel("Loading folder")
                        }
                        Button {
                            Task { await model.browsePhoneFolder(path: model.currentBrowsePath) }
                        } label: {
                            Label("Refresh folder", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                        }
                    }
                    if !model.browserEntries.isEmpty {
                        PanelSearch(label: "Search this folder", query: $query)
                    }
                    if let downloadError {
                        Text(downloadError).font(.callout).foregroundStyle(.red)
                    }
                    if let error = model.browseError {
                        Text(error).foregroundStyle(.secondary)
                    } else if model.browserEntries.isEmpty && !model.isBrowsing {
                        Text("No accessible files in this folder.").foregroundStyle(.secondary)
                    } else if visibleEntries.isEmpty && !query.isEmpty {
                        Text("No files match your search.").foregroundStyle(.secondary)
                    }
                    ForEach(visibleEntries) { entry in
                        if entry.isFolder {
                            Button {
                                downloadError = nil
                                Task { await model.browsePhoneFolder(path: entry.relativePath) }
                            } label: {
                                fileRow(entry.name, detail: "Folder", icon: "folder.fill")
                            }
                            .buttonStyle(.plain)
                        } else {
                            let file = model.remoteFileItem(for: entry)
                            Button {
                                Task {
                                    downloadError = nil
                                    downloads.insert(file.id)
                                    defer { downloads.remove(file.id) }
                                    if let url = await model.downloadRemoteFile(file) {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    } else {
                                        downloadError = "Couldn’t download \(file.name). Check the phone’s connection and try again."
                                    }
                                }
                            } label: {
                                fileRow(file.name,
                                        detail: downloads.contains(file.id) ? "Downloading…" : ByteCountFormatter.string(fromByteCount: file.byteSize, countStyle: .file),
                                        icon: "arrow.down.circle")
                            }
                            .buttonStyle(.plain)
                            .disabled(downloads.contains(file.id))
                            .help("Download to Mac")
                            .onDrag { model.dragProvider(urlString: file.downloadURL, fileName: file.name) }
                        }
                    }
                }
            }
        }
        .task {
            await model.browsePhoneFolder(path: model.currentBrowsePath)
        }
        .onChange(of: model.currentBrowsePath) {
            query = ""
            downloadError = nil
        }
    }

    private var sendInstructions: String {
        if model.canSendFiles || model.isSendingFiles {
            return "Drop files here or choose files up to 18 MB each."
        }
        if model.connectionState == .connected {
            return "The phone isn’t ready to receive files. Reconnect in MagicBridge on Android."
        }
        return "Connect your paired phone to send files."
    }

    private var sendSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.up.doc")
                    .font(.title2)
                    .foregroundStyle(magicBridgeBlue)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Send files to phone").font(.headline)
                    Text(sendInstructions)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.isSendingFiles {
                    ProgressView().controlSize(.small).accessibilityLabel("Sending files")
                }
                Button("Choose files…") { choosingFiles = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSendFiles)
            }
            if let progress = model.sendProgress {
                Text(progress).font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            if let feedback = model.sendFeedback {
                Text(feedback).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .bridgeCard(radius: 14)
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(dropTargeted && model.canSendFiles ? magicBridgeBlue : .clear, lineWidth: 2)
                .allowsHitTesting(false)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard model.canSendFiles, !files.isEmpty else { return false }
            Task { await model.sendFiles(files) }
            return true
        } isTargeted: { dropTargeted = $0 }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files):
                Task { await model.sendFiles(files) }
            case .failure:
                model.sendFeedback = "The selected files couldn’t be opened."
            }
        }
    }

    private func fileRow(_ name: String, detail: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(magicBridgeBlue).frame(width: 20)
            Text(name).lineLimit(1)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(11)
        .bridgeCard(radius: 10)
        .contentShape(Rectangle())
    }
}

struct PhotoThumbnailImage: View {
    let photo: LivePhotoItem
    var contentMode: ContentMode = .fill
    @State private var loadedImage: NSImage?
    @State private var loading = true

    var body: some View {
        Group {
            if let img = loadedImage {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Rectangle()
                    .fill(.quaternary.opacity(0.5))
                    .overlay {
                        if loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .task(id: photo) {
            loadedImage = nil
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            if let data = photo.thumbnailData, let img = NSImage(data: data) {
                loadedImage = img
                return
            }
            if let urlStr = photo.thumbnailURL, let url = URL(string: urlStr),
               let (data, response) = try? await URLSession.shared.data(from: url),
               (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled,
               let img = NSImage(data: data) {
                loadedImage = img
            }
        }
    }
}

struct PhotosPane: View {
    @ObservedObject var model: DashboardViewModel
    @State private var selectedFolder: String?
    @State private var query = ""
    @State private var selectedPhotoId: String? = nil
    @State private var photoStatusMessage: String? = nil
    @State private var isDownloading = false
    @State private var isCopying = false

    private var availableFolders: [String] {
        let counts = Dictionary(grouping: model.remotePhotos, by: \.bucketName).mapValues(\.count)
        return counts.keys.sorted {
            let lhs = counts[$0, default: 0], rhs = counts[$1, default: 0]
            return lhs == rhs ? $0.localizedStandardCompare($1) == .orderedAscending : lhs > rhs
        }
    }

    private var filteredPhotos: [LivePhotoItem] {
        model.remotePhotos.filter {
            (selectedFolder == nil || $0.bucketName == selectedFolder) &&
                (query.isEmpty || $0.fileName.localizedStandardContains(query) || $0.bucketName.localizedStandardContains(query))
        }
    }

    private var selectedIndex: Int? {
        guard let id = selectedPhotoId else { return nil }
        return filteredPhotos.firstIndex(where: { $0.id == id })
    }

    private var currentPhoto: LivePhotoItem? {
        guard let idx = selectedIndex, filteredPhotos.indices.contains(idx) else { return nil }
        return filteredPhotos[idx]
    }

    private func showPrevious() {
        guard let idx = selectedIndex, idx > 0 else { return }
        photoStatusMessage = nil
        selectedPhotoId = filteredPhotos[idx - 1].id
    }

    private func showNext() {
        guard let idx = selectedIndex, idx < filteredPhotos.count - 1 else { return }
        photoStatusMessage = nil
        selectedPhotoId = filteredPhotos[idx + 1].id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PageIntro(title: "Photos", subtitle: "Browse recent photos and save originals from your Android phone.")

            if model.remotePhotos.isEmpty {
                ContentUnavailableView(
                    "No photos available",
                    systemImage: "photo",
                    description: Text("In MagicBridge on your phone, enable Phone files and allow photo access.")
                )
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                HStack {
                    PanelSearch(label: "Search photos or albums", query: $query)
                    Text("\(filteredPhotos.count) photos")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        albumButton("All photos", folder: nil)
                        ForEach(availableFolders, id: \.self) { folder in
                            albumButton(folder, folder: folder)
                        }
                    }
                }

                if filteredPhotos.isEmpty {
                    ContentUnavailableView.search(text: query)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(filteredPhotos) { photo in
                        Button {
                            photoStatusMessage = nil
                            isDownloading = false
                            isCopying = false
                            selectedPhotoId = photo.id
                        } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                PhotoThumbnailImage(photo: photo, contentMode: .fill)
                                    .frame(minWidth: 0, maxWidth: .infinity)
                                    .frame(height: 130)
                                    .clipped()
                                Text(photo.fileName).font(.caption).lineLimit(1).truncationMode(.middle)
                                    .padding(8)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .bridgeCard(radius: 10)
                        }
                        .buttonStyle(.plain)
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityLabel(photo.fileName)
                        .onDrag { model.dragProvider(urlString: photo.originalURL, fileName: photo.fileName) }
                        .help("\(photo.bucketName) • \(photo.fileName)")
                    }
                }
            }
        }
        .onChange(of: availableFolders) {
            if let selectedFolder, !availableFolders.contains(selectedFolder) { self.selectedFolder = nil }
            if currentPhoto == nil { selectedPhotoId = nil }
        }
        .sheet(isPresented: Binding(
            get: { currentPhoto != nil },
            set: { if !$0 { selectedPhotoId = nil } }
        )) {
            if let photo = currentPhoto {
                VStack(spacing: 14) {
                    // Minimal Top Bar
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(photo.fileName)
                                .font(.headline)
                                .lineLimit(1)
                            let pos = selectedIndex.map { "\($0 + 1) of \(filteredPhotos.count) • " } ?? ""
                            Text(photoStatusMessage ?? "\(pos)\(photo.bucketName) • \(ByteCountFormatter.string(fromByteCount: photo.byteSize, countStyle: .file))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            Task {
                                isCopying = true
                                photoStatusMessage = "Copying original…"
                                let copied = await model.copyOriginalPhoto(photo)
                                isCopying = false
                                photoStatusMessage = copied ? "Copied to clipboard" : "Couldn’t copy the original photo"
                            }
                        } label: {
                            if isCopying {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("Copy", systemImage: "doc.on.doc")
                            }
                        }
                        .controlSize(.regular)
                        .disabled(isCopying || isDownloading)

                        Button {
                            Task {
                                isDownloading = true
                                photoStatusMessage = "Downloading original…"
                                if let url = await model.downloadOriginalPhoto(photo) {
                                    isDownloading = false
                                    photoStatusMessage = "Saved to Downloads/MacBridge ✓"
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                } else {
                                    isDownloading = false
                                    photoStatusMessage = "Download failed"
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isDownloading {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.down.circle.fill")
                                }
                                Text(isDownloading ? "Downloading…" : "Download")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(isDownloading || isCopying)

                        Button {
                            selectedPhotoId = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .help("Close")
                    }

                    // Photo Stage with Floating Translucent Nav Pills
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black.opacity(0.28))

                        PhotoThumbnailImage(photo: photo, contentMode: .fit)
                            .frame(maxWidth: 700, maxHeight: 480)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                            .padding(16)

                        HStack {
                            Button {
                                showPrevious()
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.callout.weight(.semibold))
                                    .frame(width: 34, height: 34)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .opacity((selectedIndex ?? 0) > 0 ? 1.0 : 0.25)
                            .disabled((selectedIndex ?? 0) <= 0 || isCopying || isDownloading)
                            .accessibilityLabel("Previous photo")
                            .keyboardShortcut(.leftArrow, modifiers: [])

                            Spacer()

                            Button {
                                showNext()
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.callout.weight(.semibold))
                                    .frame(width: 34, height: 34)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.15), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .opacity((selectedIndex ?? filteredPhotos.count) < filteredPhotos.count - 1 ? 1.0 : 0.25)
                            .disabled((selectedIndex ?? filteredPhotos.count) >= filteredPhotos.count - 1 || isCopying || isDownloading)
                            .accessibilityLabel("Next photo")
                            .keyboardShortcut(.rightArrow, modifiers: [])
                        }
                        .padding(.horizontal, 14)
                    }
                    .frame(minWidth: 660, minHeight: 480)
                }
                .padding(20)
            }
        }
    }

    private func albumButton(_ title: String, folder: String?) -> some View {
        let selected = selectedFolder == folder
        return Button(title) { selectedFolder = folder }
            .buttonStyle(.plain)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(selected ? AnyShapeStyle(magicBridgeBlue.opacity(0.2)) : AnyShapeStyle(.quaternary.opacity(0.55)), in: Capsule())
            .foregroundStyle(selected ? magicBridgeBlue : .primary)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct MusicPane: View {
    @ObservedObject var model: DashboardViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageIntro(title: "Music", subtitle: "Control what’s playing on your Android phone.")
            if model.connectionState == .connected, let base = model.receiveBaseURL {
                PhonePlaybackControls(base: base, layout: .music)
                    .id(base)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 24)
                    .background(Color(red: 0.115, green: 0.12, blue: 0.14), in: RoundedRectangle(cornerRadius: 24))
                    .overlay {
                        RoundedRectangle(cornerRadius: 24)
                            .strokeBorder(.white.opacity(0.09), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
            } else {
                ContentUnavailableView(
                    "Phone playback unavailable",
                    systemImage: "wifi.slash",
                    description: Text("Connect MagicBridge on your phone to use playback controls.")
                )
                .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
    }
}

struct ClipboardPane: View {
    @ObservedObject var model: DashboardViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageIntro(title: "Clipboard", subtitle: "Send text or a link from Android and paste it into any Mac app.")
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: model.lastClipboard != nil ? "checkmark.circle.fill" : "doc.on.clipboard")
                    .font(.title2).foregroundStyle(magicBridgeBlue)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    if let last = model.lastClipboard {
                        Text("Text copied to this Mac").font(.headline)
                        Text("\(last.count) characters received at \(last.time.formatted(date: .omitted, time: .shortened)).")
                            .font(.callout).foregroundStyle(.secondary)
                        Text("Paste with Command–V.").font(.callout)
                    } else {
                        Text("Waiting for text").font(.headline)
                        Text("On your phone, open Transfer, enter your text or link, and choose Send text.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(18)
            .bridgeCard()
        }
    }
}

struct SettingsPane: View {
    @ObservedObject var model: DashboardViewModel
    let checkForUpdates: () -> Void
    @State private var confirmUnpair = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageIntro(title: "Settings", subtitle: "Manage updates, your paired device, and notifications.")

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Software Update", systemImage: "arrow.clockwise").font(.headline)
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text("MagicBridge \(version)").font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Check for Updates…", action: checkForUpdates)
                    .buttonStyle(.bordered)
                    .disabled(!macUpdatesConfigured)
            }
            .padding(18)
            .bridgeCard()

            VStack(alignment: .leading, spacing: 13) {
                Label("Paired device", systemImage: "laptopcomputer.and.iphone").font(.headline)
                HStack {
                    Text("Device")
                    Spacer()
                    Text(model.deviceName).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Connection")
                    Spacer()
                    StatusPill(state: model.connectionState)
                }
                Divider()
                HStack {
                    Button(model.connectionState == .unpaired ? "Pair a phone" : "Replace paired phone") {
                        model.restartOnboarding()
                    }
                    .buttonStyle(.borderedProminent)
                    if model.connectionState != .unpaired {
                        Button("Unpair device", role: .destructive) { confirmUnpair = true }
                    }
                }
            }
            .padding(18)
            .bridgeCard()

            VStack(alignment: .leading, spacing: 10) {
                Label("Notifications", systemImage: "bell").font(.headline)
                Toggle("Pause new previews on this Mac", isOn: $model.quietMode)
                    .toggleStyle(.switch)
                Text("Manage what your phone shares in the Android app.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .bridgeCard()

            Label("This preview uses unencrypted connections over your local network.", systemImage: "wifi")
                .font(.callout).foregroundStyle(.secondary)
        }
        .confirmationDialog("Unpair \(model.deviceName)?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { model.unpairDevice() }
        } message: {
            Text("This phone will lose access to clipboard, file and notification sharing.")
        }
    }
}
