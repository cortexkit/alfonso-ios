import Foundation
import SignedKit

enum CatalogPublicClientError: Error, Equatable {
    case invalidResponse
    case httpStatus(Int)
}

/// The unauthenticated network boundary for one Catalog session. Only the two
/// public read endpoints are exposed, so package links and directory icons
/// cannot become requests through this client.
final class CatalogPublicClient: @unchecked Sendable {
    static let origin = URL(string: "https://catalog.cortexkit.io")!

    private let session: URLSession

    convenience init(configuration: URLSessionConfiguration = .ephemeral) {
        self.init(session: Self.makeSession(configuration: configuration))
    }

    private init(session: URLSession) {
        self.session = session
    }

    static func makeSession(configuration: URLSessionConfiguration) -> URLSession {
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(
            configuration: configuration,
            delegate: CatalogPublicSessionDelegate(),
            delegateQueue: nil)
    }

    var configuration: URLSessionConfiguration { session.configuration }

    func directorySnapshot() async throws -> Data {
        try await get(Self.origin.appendingPathComponent("v1/connectors/snapshot"))
    }

    /// Asks for this path and its query at the registry, and nowhere else. Every status is an answer, also that of a redirect, which isn't
    /// followed.
    func answer(to path: String, within time: Duration) async -> CatalogRules.FetchEnd {
        guard path.hasPrefix("/"), let url = URL(string: Self.origin.absoluteString + path), url.host() == Self.origin.host() else { return .noAnswer }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: max(1, time / .seconds(1)))
        guard let (data, response) = try? await session.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else { return .noAnswer }
        return .answer(status: UInt16(clamping: status), body: data)
    }

    private func get(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw CatalogPublicClientError.invalidResponse
        }
        guard response.statusCode == 200 else {
            throw CatalogPublicClientError.httpStatus(response.statusCode)
        }
        return data
    }

    deinit {
        session.invalidateAndCancel()
    }
}

private final class CatalogPublicSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Returning no request leaves the original 3xx response for the client,
        // which rejects its status. No redirect target is ever contacted.
        completionHandler(nil)
    }
}
