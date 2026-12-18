import Foundation

public enum PhoneFileSender {
    public static let maximumBytes = 18_000_000

    public enum Failure: LocalizedError {
        case invalidFile
        case fileTooLarge
        case phoneUnavailable
        case saveFailed

        public var errorDescription: String? {
            switch self {
            case .invalidFile: return "Choose a regular file with a valid filename."
            case .fileTooLarge: return "Choose a file up to 18 MB."
            case .phoneUnavailable: return "Keep MagicBridge open on your phone and try again."
            case .saveFailed: return "The phone couldn’t save the file. Check its available storage and try again."
            }
        }
    }

    public static func send(file: URL, to base: String) async throws {
        let name: String
        do {
            name = try FileNameSanitizer.sanitize(file.lastPathComponent)
        } catch {
            throw Failure.invalidFile
        }
        guard name.utf8.count <= 255,
              let properties = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              properties.isRegularFile == true, let size = properties.fileSize else {
            throw Failure.invalidFile
        }
        guard size <= maximumBytes else { throw Failure.fileTooLarge }
        guard let url = liveMediaURL(base: base, resource: "receive", query: [URLQueryItem(name: "name", value: name)]) else {
            throw Failure.phoneUnavailable
        }

        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(size), forHTTPHeaderField: "Content-Length")
        let (_, response) = try await URLSession.shared.upload(for: request, fromFile: file, delegate: RejectRedirects())
        switch (response as? HTTPURLResponse)?.statusCode {
        case 201: return
        case 400: throw Failure.invalidFile
        case 413: throw Failure.fileTooLarge
        case 500: throw Failure.saveFailed
        default: throw Failure.phoneUnavailable
        }
    }
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
