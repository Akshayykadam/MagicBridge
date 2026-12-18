import Foundation
import Network
import OSLog
#if canImport(Darwin)
import Darwin
#endif

public struct PairedPeerSignal: Sendable {
    public let deviceId: String
    public let deviceName: String
    public let platform: String
    public let batteryPercent: Int?
    public let isCharging: Bool
}

public struct LiveStatusSignal: Sendable {
    public let deviceId: String
    public let deviceName: String?
    public let batteryPercent: Int
    public let isCharging: Bool
    public let fileBaseURL: String?
    public let receiveBaseURL: String?
}

public struct LiveClipboardSignal: Sendable {
    public let deviceId: String
    public let text: String
}

public struct LivePhotoItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let fileName: String
    public let mimeType: String
    public let byteSize: Int64
    public let bucketName: String
    public let thumbnailData: Data?
    public let thumbnailURL: String?
    public let originalURL: String?

    public init(
        id: String,
        fileName: String,
        mimeType: String,
        byteSize: Int64,
        bucketName: String = "Other",
        thumbnailData: Data? = nil,
        thumbnailURL: String? = nil,
        originalURL: String? = nil
    ) {
        self.id = id
        self.fileName = fileName
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.bucketName = bucketName
        self.thumbnailData = thumbnailData
        self.thumbnailURL = thumbnailURL
        self.originalURL = originalURL
    }
}

public struct LiveRemoteFileItem: Identifiable, Equatable, Sendable {
    public var id: String { "\(folder)/\(name)" }
    public let folder: String
    public let name: String
    public let byteSize: Int64
    public let downloadURL: String?

    public init(folder: String, name: String, byteSize: Int64, downloadURL: String? = nil) {
        self.folder = folder
        self.name = name
        self.byteSize = byteSize
        self.downloadURL = downloadURL
    }
}

public struct LiveUploadedFileSignal: Sendable {
    public let fileName: String
    public let savedURL: URL
    public let byteSize: Int64
}

public final class LocalPairingServer: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.macbridge.pairing-server")
    private var onUnpair: (@Sendable () -> Void)?
    private var onPairRequest: (@Sendable (PairedPeerSignal) -> Void)?
    private var onStatusUpdate: (@Sendable (LiveStatusSignal) -> Void)?
    private var onClipboardReceive: (@Sendable (LiveClipboardSignal) -> Void)?
    private var onNotificationUpsert: (@Sendable (SyncedNotification) -> Void)?
    private var onNotificationRemove: (@Sendable (String) -> Void)?
    private var onPhotosReceive: (@Sendable ([LivePhotoItem]) -> Void)?
    private var onFilesListReceive: (@Sendable (String, [LiveRemoteFileItem]) -> Void)?
    private var onFileUpload: (@Sendable (LiveUploadedFileSignal) -> Void)?

    private var invitation: PairingQRPayload?
    private let defaults: UserDefaults
    private let downloadDirectory: URL
    private var sessionToken: String?
    public static let receivedFolderName = "MacBridge"

    public convenience init() {
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.init(defaults: .standard, downloadDirectory: downloads.appendingPathComponent(Self.receivedFolderName))
    }

    init(defaults: UserDefaults, downloadDirectory: URL) {
        self.defaults = defaults
        self.downloadDirectory = downloadDirectory
        self.sessionToken = defaults.string(forKey: "nearspan.session")
    }

    public func makeInvitation(endpoint: String, port: Int, now: Date = Date()) async -> PairingQRPayload {
        await withCheckedContinuation { continuation in
            queue.async {
                let payload = PairingQRPayload(
                    endpoint: endpoint, port: port, fingerprint: "", token: Self.randomToken(),
                    expiresAt: now.addingTimeInterval(ProtocolConstants.qrPairingTTLSeconds),
                    deviceId: "mac-local", deviceName: Host.current().localizedName ?? "Mac"
                )
                self.invitation = payload
                continuation.resume(returning: payload)
            }
        }
    }

    public func revokePairing() {
        queue.sync { clearPairing() }
    }

    private func clearPairing() {
        invitation = nil
        sessionToken = nil
        defaults.removeObject(forKey: "nearspan.session")
    }

    private static func randomToken() -> String {
        UUID().uuidString + UUID().uuidString
    }

    public func start(
        preferredPort: UInt16 = 8443,
        serviceName: String = Host.current().localizedName ?? "MagicBridge",
        onReady: @escaping @Sendable (String, Int) -> Void,
        onPair: @escaping @Sendable (PairedPeerSignal) -> Void,
        onUnpair: @escaping @Sendable () -> Void = {},
        onStatus: @escaping @Sendable (LiveStatusSignal) -> Void = { _ in },
        onClipboard: @escaping @Sendable (LiveClipboardSignal) -> Void = { _ in },
        onNotification: @escaping @Sendable (SyncedNotification) -> Void = { _ in },
        onNotificationRemove: @escaping @Sendable (String) -> Void = { _ in },
        onPhotos: @escaping @Sendable ([LivePhotoItem]) -> Void = { _ in },
        onFilesList: @escaping @Sendable (String, [LiveRemoteFileItem]) -> Void = { _, _ in },
        onFileUpload: @escaping @Sendable (LiveUploadedFileSignal) -> Void = { _ in }
    ) {
        queue.sync {
            self.onPairRequest = onPair
            self.onUnpair = onUnpair
            self.onStatusUpdate = onStatus
            self.onClipboardReceive = onClipboard
            self.onNotificationUpsert = onNotification
            self.onNotificationRemove = onNotificationRemove
            self.onPhotosReceive = onPhotos
            self.onFilesListReceive = onFilesList
            self.onFileUpload = onFileUpload
            startListener(port: NWEndpoint.Port(rawValue: preferredPort) ?? .any, serviceName: serviceName, allowFallback: true, onReady: onReady)
        }
    }

    private func startListener(
        port: NWEndpoint.Port,
        serviceName: String,
        allowFallback: Bool,
        onReady: @escaping @Sendable (String, Int) -> Void
    ) {
        do {
            let listener = try NWListener(using: .tcp, on: port)
            let txt = NWTXTRecord(["v": "\(ProtocolConstants.version)"])
            listener.service = NWListener.Service(name: serviceName, type: ProtocolConstants.serviceType, txtRecord: txt)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let listener else { return }
                switch state {
                case .ready:
                    if let assignedPort = listener.port?.rawValue {
                        onReady(Self.localWiFiIPv4() ?? "", Int(assignedPort))
                    }
                case .failed:
                    listener.cancel()
                    if allowFallback {
                        self?.startListener(port: .any, serviceName: serviceName, allowFallback: false, onReady: onReady)
                    }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handleConnection(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            if allowFallback {
                startListener(port: .any, serviceName: serviceName, allowFallback: false, onReady: onReady)
            }
        }
    }

    public func stop() {
        queue.sync {
            listener?.stateUpdateHandler = nil
            listener?.newConnectionHandler = nil
            listener?.cancel()
            listener = nil
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 30) { [weak connection] in connection?.cancel() }
        receiveFullHTTPRequest(connection: connection, buffer: Data())
    }

    private func receiveFullHTTPRequest(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else {
                connection.cancel()
                return
            }
            var nextBuffer = buffer
            if let data { nextBuffer.append(data) }

            let maxHeader = 8_192
            if let end = nextBuffer.range(of: Data("\r\n\r\n".utf8)) {
                guard end.lowerBound <= maxHeader,
                      let header = String(data: nextBuffer[..<end.lowerBound], encoding: .utf8),
                      let request = RequestHeader(header) else {
                    self.sendJSON(connection: connection, status: "400 Bad Request", json: "{}")
                    return
                }
                let bodyLimit = request.path == "/files/upload" ? 25_000_000 : 512_000
                guard request.contentLength <= bodyLimit else {
                    self.sendJSON(connection: connection, status: "413 Payload Too Large", json: "{}")
                    return
                }
                if request.path != "/pair" {
                    guard let token = self.sessionToken, let presented = request.authorization,
                          CertificateFingerprint.constantTimeEqual(token, presented) else {
                        self.sendJSON(connection: connection, status: "401 Unauthorized", json: "{}")
                        return
                    }
                }
                let count = nextBuffer.count - end.upperBound
                if count == request.contentLength {
                    self.processHTTPRequest(connection: connection, path: request.path, bodyData: Data(nextBuffer[end.upperBound...]))
                    return
                }
                if count > request.contentLength {
                    self.sendJSON(connection: connection, status: "400 Bad Request", json: "{}")
                    return
                }
            } else if nextBuffer.count > maxHeader {
                self.sendJSON(connection: connection, status: "431 Request Header Fields Too Large", json: "{}")
                return
            }
            if isComplete {
                connection.cancel()
                return
            }
            self.receiveFullHTTPRequest(connection: connection, buffer: nextBuffer)
        }
    }

    struct RequestHeader {
        let path: String
        let contentLength: Int
        let authorization: String?

        init?(_ header: String) {
            let lines = header.components(separatedBy: "\r\n")
            let request = lines[0].split(separator: " ")
            guard request.count == 3, request[0] == "POST", request[2] == "HTTP/1.1" else { return nil }
            var fields: [String: String] = [:]
            for line in lines.dropFirst() {
                let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { return nil }
                let field = pair[0].lowercased()
                guard fields[field] == nil else { return nil }
                fields[field] = pair[1].trimmingCharacters(in: .whitespaces)
            }
            guard fields["transfer-encoding"] == nil, let value = fields["content-length"],
                  !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
                  let length = Int(value) else { return nil }
            path = String(request[1])
            contentLength = length
            let prefix = "Bearer "
            authorization = fields["authorization"].flatMap { value in
                value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : nil
            }
        }
    }

    private func processHTTPRequest(connection: NWConnection, path: String, bodyData: Data) {
        guard let body = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] else {
            sendJSON(connection: connection, status: "400 Bad Request", json: "{}")
            return
        }
        if path == "/pair" {
            guard let invitation, invitation.expiresAt > Date(), let token = body["token"] as? String,
                  CertificateFingerprint.constantTimeEqual(invitation.token, token) else {
                sendJSON(connection: connection, status: "403 Forbidden", json: "{}")
                return
            }
            self.invitation = nil
            let tokenValue = Self.randomToken()
            sessionToken = tokenValue
            defaults.set(tokenValue, forKey: "nearspan.session")
            let deviceName = (body["deviceName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Android Phone"
            let deviceId = (body["deviceId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "android-peer"
            let battery = body["battery"] as? Int
            let charging = (body["charging"] as? Bool) ?? false

            sendJSON(connection: connection, status: "200 OK", json: "{\"session\":\"\(tokenValue)\"}")
            onPairRequest?(PairedPeerSignal(
                deviceId: deviceId,
                deviceName: deviceName,
                platform: "android",
                batteryPercent: battery,
                isCharging: charging
            ))
        } else if path == "/unpair" {
            clearPairing()
            sendJSON(connection: connection, status: "200 OK", json: "{}")
            onUnpair?()
        } else if path == "/status" {
            let deviceId = (body["deviceId"] as? String) ?? "android-peer"
            let deviceName = (body["deviceName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let battery = (body["battery"] as? Int) ?? 0
            let charging = (body["charging"] as? Bool) ?? false
            let fileBaseUrl = (body["fileBaseUrl"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            sendJSON(connection: connection, status: "200 OK", json: "{\"status\":\"ok\"}")
            let advertisedReceiver = body["receiveBaseUrl"] as? String
            let receiveBaseURL = Self.receiveBaseURL(advertisedReceiver, from: connection.endpoint)
            if advertisedReceiver != nil && receiveBaseURL == nil {
                Logger(subsystem: "com.macbridge.nearspan", category: "Transfer")
                    .notice("Ignored a phone file receiver whose address did not match the status connection.")
            }
            onStatusUpdate?(LiveStatusSignal(deviceId: deviceId, deviceName: deviceName, batteryPercent: battery,
                                             isCharging: charging, fileBaseURL: fileBaseUrl, receiveBaseURL: receiveBaseURL))
        } else if path == "/clipboard" {
            let deviceId = (body["deviceId"] as? String) ?? "android-peer"
            let text = (body["text"] as? String) ?? ""
            sendJSON(connection: connection, status: "200 OK", json: "{\"status\":\"received\"}")
            if !text.isEmpty {
                onClipboardReceive?(LiveClipboardSignal(deviceId: deviceId, text: text))
            }
        } else if path == "/notification/remove" {
            let key = (body["key"] as? String) ?? ""
            sendJSON(connection: connection, status: "200 OK", json: "{\"status\":\"removed\"}")
            if !key.isEmpty {
                onNotificationRemove?(key)
            }
        } else if path == "/notification" {
            let key = (body["key"] as? String) ?? UUID().uuidString
            let pkg = (body["packageName"] as? String) ?? "android"
            let appName = (body["appName"] as? String) ?? pkg
            let title = (body["title"] as? String) ?? ""
            let msgBody = (body["body"] as? String) ?? ""
            let canReply = (body["canReply"] as? Bool) ?? false
            let canDismiss = (body["canDismiss"] as? Bool) ?? true
            let raw = SyncedNotification(
                key: key,
                packageName: pkg,
                appName: appName,
                title: title,
                body: msgBody,
                canReply: canReply,
                canDismiss: canDismiss,
                expiresAt: Date().addingTimeInterval(3_600)
            )
            let sanitized = OTPRedactor.sanitize(raw)
            sendJSON(connection: connection, status: "200 OK", json: "{\"status\":\"ok\"}")
            onNotificationUpsert?(sanitized)
        } else if path == "/photos" {
            let baseUrl = body["photoBaseUrl"] as? String
            let rawList = (body["photos"] as? [[String: Any]]) ?? []
            let items: [LivePhotoItem] = rawList.compactMap { entry in
                guard let id = entry["id"] as? String,
                      let fileName = entry["fileName"] as? String else {
                    return nil
                }
                let b64 = entry["thumbnailBase64"] as? String
                let thumbData = b64.flatMap { Data(base64Encoded: $0) }
                let thumbUrl = baseUrl.map { "\($0)/thumb/\(id)" }
                guard thumbData != nil || thumbUrl != nil else { return nil }
                let mime = (entry["mimeType"] as? String) ?? "image/jpeg"
                let size = (entry["byteSize"] as? NSNumber)?.int64Value ?? 0
                let bucket = (entry["bucketName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Other"
                let orig = baseUrl.map { "\($0)/photo/\(id)" }
                return LivePhotoItem(
                    id: id,
                    fileName: fileName,
                    mimeType: mime,
                    byteSize: size,
                    bucketName: bucket,
                    thumbnailData: thumbData,
                    thumbnailURL: thumbUrl,
                    originalURL: orig
                )
            }
            sendJSON(connection: connection, status: "200 OK", json: "{\"count\":\(items.count)}")
            onPhotosReceive?(items)
        } else if path == "/files/list" {
            let folder = (body["folder"] as? String) ?? "Downloads"
            let baseUrl = body["fileBaseUrl"] as? String
            let rawFiles = (body["files"] as? [[String: Any]]) ?? []
            let items: [LiveRemoteFileItem] = rawFiles.compactMap { entry in
                guard let name = entry["name"] as? String else { return nil }
                let size = (entry["byteSize"] as? NSNumber)?.int64Value ?? 0
                let url = baseUrl.flatMap {
                    liveMediaURL(base: $0, resource: "file", query: [
                        URLQueryItem(name: "folder", value: folder), URLQueryItem(name: "name", value: name)
                    ])?.absoluteString
                }
                return LiveRemoteFileItem(folder: folder, name: name, byteSize: size, downloadURL: url)
            }
            sendJSON(connection: connection, status: "200 OK", json: "{\"count\":\(items.count)}")
            onFilesListReceive?(folder, items)
        } else if path == "/files/upload" {
            guard let rawName = body["fileName"] as? String,
                  let b64 = body["dataBase64"] as? String,
                  let safeName = try? FileNameSanitizer.sanitize(rawName),
                  let fileData = Data(base64Encoded: b64), fileData.count <= 18_000_000 else {
                sendJSON(connection: connection, status: "400 Bad Request", json: "{\"error\":\"invalid_file\"}")
                return
            }
            let targetDir = downloadDirectory
            do {
                try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
                let destURL = try FileNameSanitizer.uniqueDestinationURL(in: targetDir, fileName: safeName)
                try fileData.write(to: destURL, options: [.withoutOverwriting])
                sendJSON(connection: connection, status: "200 OK", json: "{\"status\":\"saved\"}")
                onFileUpload?(LiveUploadedFileSignal(fileName: destURL.lastPathComponent, savedURL: destURL, byteSize: Int64(fileData.count)))
            } catch {
                sendJSON(connection: connection, status: "500 Internal Server Error", json: "{}")
            }
        } else {
            sendJSON(connection: connection, status: "404 Not Found", json: "{}")
        }
    }

    private func sendJSON(connection: NWConnection, status: String, json: String) {
        let httpResponse = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(json.utf8.count)\r\nConnection: close\r\n\r\n\(json)"
        connection.send(content: Data(httpResponse.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    static func receiveBaseURL(_ raw: String?, from endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, _) = endpoint,
              let raw, let url = URLComponents(string: raw), url.scheme == "http",
              let hostname = url.host, let address = IPv4Address(hostname),
              let port = url.port, (1...65535).contains(port),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.hasPrefix("/"), UUID(uuidString: String(url.path.dropFirst())) != nil else { return nil }
        switch host {
        case .ipv4(let remote): return remote == address ? raw : nil
        case .ipv6(let remote):
            let bytes = remote.rawValue
            let mapped = Data(repeating: 0, count: 10) + Data([255, 255])
            return bytes.starts(with: mapped) && bytes.suffix(4).elementsEqual(address.rawValue) ? raw : nil
        case .name(let name, _): return IPv4Address(name) == address ? raw : nil
        @unknown default: return nil
        }
    }

    public static func localWiFiIPv4() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
            let interface = ptr.pointee
            let addrFamily = interface.ifa_addr.pointee.sa_family
            if addrFamily == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        socklen_t(0),
                        NI_NUMERICHOST
                    )
                    if let end = hostname.firstIndex(of: 0) {
                        address = String(decoding: hostname[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    }
                    if name == "en0" { break }
                }
            }
        }
        return address
    }
}

/// Appends a resource without losing the phone's media access prefix.
public func liveMediaURL(base: String, resource: String, query: [URLQueryItem] = []) -> URL? {
    guard var components = URLComponents(string: base), components.scheme == "http", components.host != nil else { return nil }
    components.path += "/" + resource
    if !query.isEmpty {
        components.queryItems = query
        // Android's form query decoder treats a literal plus as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
    return components.url
}
