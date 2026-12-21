import Foundation

public struct PhonePlayback: Decodable, Equatable, Sendable {
    public struct Volume: Decodable, Equatable, Sendable {
        public let level: Int
        public let maximum: Int
        public let absolute: Bool
    }

    public let session: String
    public let title: String
    public let artist: String
    public let album: String?
    public let artworkKey: String?
    public let volume: Volume?
    public let playing: Bool
    public let canPlay: Bool
    public let canPause: Bool
    public let canPrevious: Bool
    public let canNext: Bool
}

public enum PhonePlaybackClient {
    public enum Command: String, Sendable {
        case play, pause, previous, next
    }

    public static func current(at base: String) async throws -> PhonePlayback? {
        guard let url = liveMediaURL(base: base, resource: "playback") else {
            throw URLError(.badURL)
        }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: RejectRedirects())
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try JSONDecoder().decode(PhonePlayback.self, from: data)
        case 204: return nil
        default: throw URLError(.badServerResponse)
        }
    }

    public static func artwork(session: String, key: String, at base: String) async throws -> Data? {
        guard let url = liveMediaURL(
            base: base, resource: "playback/artwork",
            query: [URLQueryItem(name: "session", value: session), URLQueryItem(name: "artwork", value: key)]
        ) else {
            throw URLError(.badURL)
        }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: RejectRedirects())
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200 where response.mimeType == "image/jpeg" && data.count <= 512 * 1024: return data
        case 404: return nil
        default: throw URLError(.badServerResponse)
        }
    }

    public static func send(_ command: Command, session: String, to base: String) async throws {
        try await post(command.rawValue, session: session, to: base)
    }

    public static func setVolume(_ level: Int, session: String, to base: String) async throws {
        try await post("volume", session: session, to: base, query: [URLQueryItem(name: "level", value: String(level))])
    }

    public static func adjustVolume(louder: Bool, session: String, to base: String) async throws {
        try await post(louder ? "volume-up" : "volume-down", session: session, to: base)
    }

    private static func post(
        _ command: String, session: String, to base: String, query: [URLQueryItem] = []
    ) async throws {
        guard let url = liveMediaURL(
            base: base, resource: "playback/\(command)",
            query: [URLQueryItem(name: "session", value: session)] + query
        ) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.httpBody = Data()
        let (_, response) = try await URLSession.shared.data(for: request, delegate: RejectRedirects())
        guard (response as? HTTPURLResponse)?.statusCode == 204 else {
            throw URLError(.badServerResponse)
        }
    }
}
