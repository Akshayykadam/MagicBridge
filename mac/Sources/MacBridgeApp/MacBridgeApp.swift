import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers
import MacBridgeCore

enum SidebarTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case notifications = "Notifications"
    case files = "Files"
    case photos = "Photos"
    case clipboard = "Clipboard"
    case settings = "Settings"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .notifications: return "bell"
        case .files: return "folder"
        case .photos: return "photo"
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
    @Published var quietMode: Bool = false
    @Published var recentActivity: [ActivityItem] = []
    @Published var notifications: [SyncedNotification] = []
    @Published var transferQueue: [TransferQueueItem] = []
    @Published var remotePhotos: [LivePhotoItem] = []
    @Published var phoneFileBaseURL: String? = nil
    @Published var receiveBaseURL: String?
    @Published var isSendingFiles = false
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
        defer { isSendingFiles = false }

        var sent = 0
        var failures: [String] = []
        for file in files {
            let name = file.lastPathComponent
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

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct MacBridgeLauncherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = DashboardViewModel()

    var body: some Scene {
        WindowGroup("MagicBridge", id: "main") {
            Group {
                if model.showOnboarding {
                    MacOnboardingView(model: model)
                } else {
                    DashboardRootView(model: model)
                }
            }
            .frame(minWidth: 760, minHeight: 540)
            .tint(magicBridgeBlue)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))

        MenuBarExtra("MagicBridge", systemImage: "laptopcomputer.and.iphone") {
            MenuBarPopoverView(model: model)
        }
        .menuBarExtraStyle(.window)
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
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.deviceName)
                        .font(.headline)
                    Text(model.connectionState.displayTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let battery = model.batteryPercent {
                    Text("\(battery)%")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Button("Open MagicBridge") {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 240)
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
                title("Pair your phone", subtitle: "Join the same Wi-Fi network, then scan this code in MagicBridge on Android.")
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
                                model.pairingExpiry != nil ? "Code expired" : "Waiting for Wi-Fi",
                                systemImage: model.pairingExpiry != nil ? "clock" : "wifi"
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

    var body: some View {
        NavigationSplitView {
            List(SidebarTab.allCases, selection: $model.selectedTab) { tab in
                HStack {
                    Label(tab.rawValue, systemImage: tab.systemImage)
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
                    case .clipboard:
                        ClipboardPane(model: model)
                    case .settings:
                        SettingsPane(model: model)
                    }
                }
                .padding(32)
                .frame(maxWidth: 840, alignment: .topLeading)
                .frame(maxWidth: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    StatusPill(state: model.connectionState)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }
}

struct OverviewPane: View {
    @ObservedObject var model: DashboardViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 15) {
                HStack {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(magicBridgeLightBlue)
                        .accessibilityHidden(true)
                    Spacer()
                    Text(model.connectionState.displayTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(model.connectionState == .connected ? magicBridgeMint : magicBridgeLightBlue)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.white.opacity(0.12), in: Capsule())
                }
                Text(model.deviceName).font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                HStack {
                    Group {
                        if let battery = model.batteryPercent {
                            Label("Battery \(battery)%", systemImage: model.isCharging ? "bolt.fill" : "battery.75percent")
                        } else {
                            Text(model.connectionState == .offline
                                 ? "Open MagicBridge on your phone to reconnect."
                                 : "Link your Android phone over Wi-Fi.")
                        }
                    }
                    .foregroundStyle(magicBridgeLightBlue)
                    Spacer()
                    if model.connectionState != .connected {
                        Button(model.connectionState == .offline ? "Pair again" : "Pair phone") { model.restartOnboarding() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(24)
            .background { MagicBridgeBackdrop().clipShape(RoundedRectangle(cornerRadius: 22)) }

            HStack(spacing: 12) {
                MinimalActionRow(title: "Send files", systemImage: "arrow.up.doc") { model.selectedTab = .files }
                MinimalActionRow(title: "View photos", systemImage: "photo") { model.selectedTab = .photos }
            }

            // Recent Activity
            VStack(alignment: .leading, spacing: 10) {
                Text("Recent Activity")
                    .font(.headline)
                    .foregroundStyle(.secondary)

                if model.recentActivity.isEmpty {
                    Label("Files and text sent from your phone will appear here.", systemImage: "tray")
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
}

struct MinimalActionRow: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(magicBridgeBlue)
                Text(title)
                    .font(.callout.weight(.medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(hovering ? AnyShapeStyle(.thickMaterial) : AnyShapeStyle(.regularMaterial), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct NotificationsPane: View {
    @ObservedObject var model: DashboardViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Notifications").font(.title2.weight(.semibold))
                Spacer()
                Toggle("Quiet", isOn: $model.quietMode)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            if model.notifications.isEmpty {
                ContentUnavailableView(
                    "No Notifications",
                    systemImage: "bell.slash",
                    description: Text("Synced Android notifications appear here.")
                )
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                VStack(spacing: 10) {
                    ForEach(model.notifications) { item in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(item.appName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text("•").foregroundStyle(.tertiary)
                                Text(item.title)
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Button {
                                    withAnimation { model.dismissNotification(key: item.key) }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Hide on Mac")
                                .accessibilityLabel("Hide notification")
                            }
                            Text(item.body)
                                .font(.callout)
                                .foregroundStyle(.secondary)

                        }
                        .padding(14)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Files").font(.largeTitle.bold())
            sendSection
            if !model.transferQueue.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Received on this Mac").font(.headline)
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
                    "Phone files unavailable", systemImage: "folder.badge.questionmark",
                    description: Text("Open MagicBridge on your phone and enable Phone files in Sharing.")
                )
                .frame(minHeight: 220)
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
                    if let downloadError {
                        Text(downloadError).font(.callout).foregroundStyle(.red)
                    }
                    if let error = model.browseError {
                        Text(error).foregroundStyle(.secondary)
                    } else if model.browserEntries.isEmpty && !model.isBrowsing {
                        Text("No accessible files in this folder.").foregroundStyle(.secondary)
                    }
                    ForEach(model.browserEntries) { entry in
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
                                        downloadError = "Couldn’t download \(file.name). Try again with MagicBridge open on your phone."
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
                    Text(model.canSendFiles || model.isSendingFiles
                         ? "Drop files here or choose files up to 18 MB each."
                         : "Pair your phone and keep MagicBridge open on it to receive files.")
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
            if let feedback = model.sendFeedback {
                Text(feedback).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(dropTargeted && model.canSendFiles ? magicBridgeBlue : .clear, lineWidth: 2)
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
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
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
    @State private var selectedFolder: String = "All"
    @State private var selectedPhotoId: String? = nil
    @State private var photoStatusMessage: String? = nil
    @State private var isDownloading = false
    @State private var isCopying = false

    private var availableFolders: [String] {
        let counts = Dictionary(grouping: model.remotePhotos, by: \.bucketName).mapValues(\.count)
        let sorted = counts.keys.sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }
        return ["All"] + sorted
    }

    private var filteredPhotos: [LivePhotoItem] {
        if selectedFolder == "All" { return model.remotePhotos }
        return model.remotePhotos.filter { $0.bucketName == selectedFolder }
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
            HStack {
                Text("Photos").font(.largeTitle.bold())
                Spacer()
                if !filteredPhotos.isEmpty {
                    Text("\(filteredPhotos.count) items")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if model.remotePhotos.isEmpty {
                ContentUnavailableView(
                    "No photos available",
                    systemImage: "photo",
                    description: Text("In MagicBridge on your phone, enable Phone files and allow photo access.")
                )
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(availableFolders, id: \.self) { folder in
                            Button(folder) {
                                selectedFolder = folder
                            }
                            .buttonStyle(.plain)
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selectedFolder == folder ? AnyShapeStyle(magicBridgeBlue) : AnyShapeStyle(.quaternary.opacity(0.6)), in: Capsule())
                            .foregroundStyle(selectedFolder == folder ? .white : .primary)
                        }
                    }
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                    ForEach(filteredPhotos) { photo in
                        Button {
                            photoStatusMessage = nil
                            isDownloading = false
                            isCopying = false
                            selectedPhotoId = photo.id
                        } label: {
                            PhotoThumbnailImage(photo: photo, contentMode: .fill)
                                .frame(minWidth: 0, maxWidth: .infinity)
                                .frame(height: 130)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
            if !availableFolders.contains(selectedFolder) { selectedFolder = "All" }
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
}

struct ClipboardPane: View {
    @ObservedObject var model: DashboardViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Clipboard").font(.largeTitle.bold())
            if let last = model.lastClipboard {
                Label("Text copied to this Mac", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(magicBridgeBlue)
                Text("\(last.count) characters received at \(last.time.formatted(date: .omitted, time: .shortened)).")
                    .foregroundStyle(.secondary)
                Text("Paste with Command–V in any app.")
                    .font(.callout)
            } else {
                ContentUnavailableView("No text received", systemImage: "doc.on.clipboard",
                    description: Text("Enter text or a link in MagicBridge on your phone and tap Send text."))
                    .frame(minHeight: 220)
            }
        }
    }
}

struct SettingsPane: View {
    @ObservedObject var model: DashboardViewModel
    @State private var confirmUnpair = false

    var body: some View {
        Form {
            Section("Device") {
                LabeledContent("Name", value: model.deviceName)
                LabeledContent("Status", value: model.connectionState.displayTitle)
                if model.connectionState != .unpaired {
                    Button("Unpair Device", role: .destructive) {
                        confirmUnpair = true
                    }
                }
            }
            Section("Pairing") {
                Button(model.connectionState == .unpaired ? "Pair a phone" : "Replace paired phone") {
                    model.restartOnboarding()
                }
                Text("This preview uses unencrypted connections over your local network.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Unpair \(model.deviceName)?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { model.unpairDevice() }
        } message: {
            Text("This phone will lose access to clipboard, file and notification sharing.")
        }
    }
}
