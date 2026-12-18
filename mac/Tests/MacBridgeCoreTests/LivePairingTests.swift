import Foundation
import Network
import Testing
@testable import MacBridgeCore

@Suite("Live Android to Mac requests")
struct LivePairingTests {
    @Test func authorizesRequestsAndRevokesCredentials() async throws {
        let suite = "nearspan-tests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = LocalPairingServer(defaults: defaults, downloadDirectory: folder)
        let readiness = AsyncStream<Int>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let statuses = AsyncStream<LiveStatusSignal>.makeStream(bufferingPolicy: .bufferingNewest(1))
        server.start(preferredPort: 0, serviceName: suite, onReady: { _, port in
            readiness.continuation.yield(port)
            readiness.continuation.finish()
        }, onPair: { _ in }, onStatus: { statuses.continuation.yield($0) })
        defer { server.stop() }
        let port = try await withThrowingTaskGroup(of: Int.self) { group in
            group.addTask {
                var it = readiness.stream.makeAsyncIterator()
                return try #require(await it.next())
            }
            group.addTask {
                try await Task.sleep(for: .seconds(5))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try #require(await group.next())
        }

        func post(_ path: String, _ payload: [String: String] = [:], token: String? = nil) async throws -> (Int, Data) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!, timeoutInterval: 5)
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
            let (data, response) = try await URLSession.shared.data(for: request)
            return (try #require(response as? HTTPURLResponse).statusCode, data)
        }

        #expect(try await post("/status").0 == 401)
        let expired = await server.makeInvitation(endpoint: "127.0.0.1", port: port, now: .distantPast)
        #expect(try await post("/pair", ["token": expired.token]).0 == 403)
        let superseded = await server.makeInvitation(endpoint: "127.0.0.1", port: port)
        let invitation = await server.makeInvitation(endpoint: "127.0.0.1", port: port)
        #expect(try await post("/pair", ["token": superseded.token]).0 == 403)
        let (paired, reply) = try await post("/pair", ["token": invitation.token, "deviceName": "Test Android"])
        #expect(paired == 200)
        let json = try #require(JSONSerialization.jsonObject(with: reply) as? [String: String])
        let session = try #require(json["session"])
        #expect(try await post("/pair", ["token": invitation.token]).0 == 403)
        #expect(try await post("/status", token: invitation.token).0 == 401)
        var statusEvents = statuses.stream.makeAsyncIterator()
        let key = UUID()
        let phone = "http://127.0.0.1:5678/\(key)"
        #expect(try await post("/status", ["receiveBaseUrl": phone], token: session).0 == 200)
        let validStatus = await statusEvents.next()
        #expect(validStatus?.receiveBaseURL == phone)
        #expect(validStatus?.fileBaseURL == nil)
        #expect(try await post("/status", ["receiveBaseUrl": "http://192.0.2.1:5678/\(key)"], token: session).0 == 200)
        let invalidStatus = await statusEvents.next()
        #expect(invalidStatus?.receiveBaseURL == nil)
        #expect(try await post("/status-extra", token: session).0 == 404)

        let file = ["fileName": "example.txt", "dataBase64": "cGF5bG9hZA=="]
        #expect(try await post("/files/upload", file, token: session).0 == 200)
        #expect(try Data(contentsOf: folder.appendingPathComponent("example.txt")) == Data("payload".utf8))
        try FileManager.default.removeItem(at: folder)
        try Data("blocked".utf8).write(to: folder)
        #expect(try await post("/files/upload", file, token: session).0 == 500)

        #expect(try await post("/unpair", token: session).0 == 200)
        #expect(try await post("/status", token: session).0 == 401)
        #expect(defaults.string(forKey: "nearspan.session") == nil)
    }

    @Test func acceptsIPv4MappedPhoneButRejectsADifferentEndpoint() throws {
        let endpoint = NWEndpoint.hostPort(host: .ipv6(try #require(IPv6Address("::ffff:192.168.1.10"))), port: 8443)
        let capability = UUID()
        let receiver = "http://192.168.1.10:5678/\(capability)"
        #expect(LocalPairingServer.receiveBaseURL(receiver, from: endpoint) == receiver)
        #expect(LocalPairingServer.receiveBaseURL("http://192.168.1.11:5678/\(capability)", from: endpoint) == nil)
    }

    @Test func mediaPathsPreserveCapabilityAndEscapeFilenames() throws {
        let url = try #require(liveMediaURL(
            base: "http://192.168.1.10:8080/capability", resource: "file",
            query: [URLQueryItem(name: "path", value: "Pictures/A + B & C #1.jpg")]
        ))
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.path == "/capability/file")
        #expect(parts.queryItems == [URLQueryItem(name: "path", value: "Pictures/A + B & C #1.jpg")])
        #expect(parts.percentEncodedQuery?.contains("%2B") == true)
    }
}
