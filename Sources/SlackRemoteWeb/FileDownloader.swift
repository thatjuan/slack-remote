import Foundation
import SlackRemoteCore

/// Streams a Slack file download into an open descriptor passed from the CLI.
public enum FileDownloader {
    private static let chunkSize = 256 * 1024

    public static func get(from url: URL, into file: FileHandle, maxSize: Int64,
                           expectedMimetype: String? = nil, deadline: Date,
                           cookies: [HTTPCookie]) async throws -> Int64 {
        let validatedURL = try validateURL(url)
        try Task.checkCancellation()
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { throw RemoteError.timeout }

        var request = URLRequest(url: validatedURL, timeoutInterval: remaining)
        request.httpMethod = "GET"
        request.allHTTPHeaderFields = HTTPCookie.requestHeaderFields(with: cookies)
        request.setValue(SafariUserAgent.current, forHTTPHeaderField: "User-Agent")

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = remaining
        configuration.timeoutIntervalForResource = remaining
        let network = URLSession(configuration: configuration, delegate: SlackRedirectDelegate(), delegateQueue: nil)
        defer { network.invalidateAndCancel() }

        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await network.bytes(for: request)
        } catch {
            throw mapTransferError(error, deadline: deadline)
        }

        guard let http = response as? HTTPURLResponse else { throw RemoteError.networkUnavailable }
        switch http.statusCode {
        case 200..<300: break
        case 404: throw RemoteError.fileNotFound
        default: throw RemoteError.slackAPI(method: "download", error: "http_\(http.statusCode)")
        }

        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType
        if isUnexpectedHTMLResponse(contentType: contentType, expectedMimetype: expectedMimetype) {
            throw RemoteError.sessionUnavailable
        }

        var buffer = [UInt8]()
        buffer.reserveCapacity(chunkSize)
        var total: Int64 = 0
        do {
            var iterator = bytes.makeAsyncIterator()
            while let byte = try await iterator.next() {
                total += 1
                if total > maxSize {
                    throw RemoteError.fileRejected(reason: "too_large")
                }
                buffer.append(byte)
                if buffer.count >= chunkSize {
                    try Task.checkCancellation()
                    guard Date() < deadline else { throw RemoteError.timeout }
                    try writeChunk(buffer, to: file)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try Task.checkCancellation()
            guard Date() < deadline else { throw RemoteError.timeout }
            if !buffer.isEmpty {
                try writeChunk(buffer, to: file)
            }
            return total
        } catch let error as RemoteError {
            throw error
        } catch {
            throw mapTransferError(error, deadline: deadline)
        }
    }

    /// Accepts only HTTPS URLs on Slack's domains with no embedded userinfo.
    static func validateURL(_ url: URL) throws -> URL {
        guard let validated = slackHTTPSURL(url.absoluteString) else {
            throw RemoteError.slackAPI(method: "files.info", error: "invalid_download_url")
        }
        return validated
    }

    /// Follows redirects only to Slack HTTPS hosts and strips cookies whenever the host changes.
    static func redirectRequest(from currentURL: URL?, to proposed: URLRequest) -> URLRequest? {
        guard let target = proposed.url, slackHTTPSURL(target.absoluteString) != nil else {
            return nil
        }
        var next = proposed
        let currentHost = currentURL?.host?.lowercased()
        let targetHost = target.host?.lowercased()
        if currentHost == nil || currentHost != targetHost {
            next.setValue(nil, forHTTPHeaderField: "Cookie")
            if let headers = next.allHTTPHeaderFields {
                for key in headers.keys where key.caseInsensitiveCompare("Cookie") == .orderedSame {
                    next.setValue(nil, forHTTPHeaderField: key)
                }
            }
        }
        return next
    }

    /// Detects Slack's HTML sign-in fallback when a non-HTML file was requested.
    static func isUnexpectedHTMLResponse(contentType: String?, expectedMimetype: String?) -> Bool {
        guard normalizedMediaType(contentType) == "text/html" else { return false }
        return normalizedMediaType(expectedMimetype) != "text/html"
    }

    private static func normalizedMediaType(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let mediaType = raw.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return mediaType?.isEmpty == false ? mediaType : nil
    }

    private static func writeChunk(_ bytes: [UInt8], to file: FileHandle) throws {
        do {
            try file.write(contentsOf: bytes)
        } catch {
            throw RemoteError.fileRejected(reason: "unwritable")
        }
    }

    private static func mapTransferError(_ error: Error, deadline: Date) -> RemoteError {
        if Task.isCancelled || error is CancellationError { return .interrupted }
        if let remote = error as? RemoteError { return remote }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled {
                return Task.isCancelled ? .interrupted : .networkUnavailable
            }
            if urlError.code == .timedOut || Date() >= deadline {
                return .timeout
            }
            return .networkUnavailable
        }
        if Date() >= deadline { return .timeout }
        return .networkUnavailable
    }
}

private final class SlackRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        FileDownloader.redirectRequest(from: response.url ?? task.currentRequest?.url, to: request)
    }
}
