import Foundation

enum CatalogPublicClientError: Error, Equatable {
    case invalidResponse
    case httpStatus(Int)
}

/// The unauthenticated network boundary for one Catalog session. Only the two
/// public read endpoints are exposed, so package links and directory icons
/// cannot become requests through this client.
final class CatalogPublicClient: @unchecked Sendable {
    static let origin = URL(string: "https://catalog.cortexkit.io")!
    private static let cursorCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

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

    func browsePage(cursor: String? = nil) async throws -> Data {
        var components = URLComponents(
            url: Self.origin.appendingPathComponent("v1/browse"), resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = "limit=\(CatalogBrowseDecoder.pageLimit)"
        if let cursor {
            // A literal plus must survive servers that decode it as a space in query values.
            guard let encoded = cursor.addingPercentEncoding(withAllowedCharacters: Self.cursorCharacters)
            else { throw CatalogPublicClientError.invalidResponse }
            components.percentEncodedQuery?.append("&cursor=\(encoded)")
        }
        guard let url = components.url else { throw CatalogPublicClientError.invalidResponse }
        return try await get(url)
    }

    func directorySnapshot() async throws -> Data {
        try await get(Self.origin.appendingPathComponent("v1/connectors/snapshot"))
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

/// Owns a fresh public client and its readers for one opening of Catalog.
/// Reopening Catalog therefore cannot reuse bytes or in-flight reads from an
/// earlier opening.
final class CatalogSession: Sendable {
    let publicClient: CatalogPublicClient
    let publicReader: CatalogPublicReader
    let directoryReader: CatalogDirectoryReader

    init(publicClient: CatalogPublicClient = CatalogPublicClient()) {
        self.publicClient = publicClient
        self.publicReader = CatalogPublicReader(client: publicClient)
        self.directoryReader = CatalogDirectoryReader(client: publicClient)
    }
}
