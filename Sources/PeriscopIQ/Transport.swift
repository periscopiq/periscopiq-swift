import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A ready-to-send ingest request. Bodies and headers are held in memory.
struct TransportRequest: Sendable, Equatable {
    let url: URL
    let headers: [String: String]
    let body: Data
}

struct TransportResponse: Sendable, Equatable {
    let statusCode: Int
    var retryAfterSeconds: TimeInterval? = nil
}

/// Delivery seam for the in-memory pipeline.
protocol Transport: Sendable {
    func send(_ request: TransportRequest) async throws -> TransportResponse
}

/// Uses a foreground, ephemeral session with no credential, cookie or cache stores.
struct URLSessionTransport: Transport {
    static let maxRetryAfterSeconds: TimeInterval = 86_400

    private final class Delegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            // Never forward the ingest key or payload to a redirect target.
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: Delegate(), delegateQueue: nil)
    }()

    static func urlRequest(_ request: TransportRequest) -> URLRequest {
        var result = URLRequest(url: request.url)
        result.httpMethod = "POST"
        result.httpShouldHandleCookies = false
        result.httpBody = request.body
        for (name, value) in request.headers { result.setValue(value, forHTTPHeaderField: name) }
        return result
    }

    func send(_ request: TransportRequest) async throws -> TransportResponse {
        let (_, response) = try await Self.session.data(for: Self.urlRequest(request))
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return TransportResponse(
            statusCode: http.statusCode,
            retryAfterSeconds: Self.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
        )
    }

    static func parseRetryAfter(_ raw: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if raw.utf8.allSatisfy({ (48...57).contains($0) }) {
            guard let seconds = Double(raw) else { return nil }
            return seconds.isFinite ? min(seconds, maxRetryAfterSeconds) : maxRetryAfterSeconds
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss 'GMT'", "EEEE, dd-MMM-yy HH:mm:ss 'GMT'", "EEE MMM d HH:mm:ss yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                let delay = date.timeIntervalSince(now)
                guard delay.isFinite else { return delay > 0 ? maxRetryAfterSeconds : 0 }
                return min(max(0, delay), maxRetryAfterSeconds)
            }
        }
        return nil
    }
}
