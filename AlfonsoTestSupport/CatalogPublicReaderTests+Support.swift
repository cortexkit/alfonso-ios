import Foundation
import Testing
@testable import Alfonso

// MARK: - Synthetic pages and frozen-file loading

enum CatalogFixtures {
    static func object(_ set: String, _ file: String) throws -> [String: Any] {
        let url = TestFolders.fixtures
            .appendingPathComponent("\(set)/\(file)")
        let data = try Data(contentsOf: url)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func body(_ fixture: [String: Any], key: String) throws -> Data {
        try body(try #require(fixture[key]))
    }

    static func body(_ value: Any) throws -> Data {
        let reply = try #require(value as? [String: Any])
        let body = try #require(reply["body"] as? String)
        return Data(body.utf8)
    }
}

func catalogRow(
    kind: String,
    name: String,
    summary: String? = nil,
    firstParty: Bool? = nil,
    title: Any? = nil
) -> [String: Any] {
    var row: [String: Any] = ["kind": kind, "name": name, "latest_version": "1.0.0"]
    if let summary { row["summary"] = summary }
    if let firstParty { row["first_party"] = firstParty }
    if let title { row["title"] = title }
    return row
}

func catalogPage(
    rows: [[String: Any]],
    cursor: String? = nil,
    schema: String = "ck-catalog-browse/v1"
) -> Data {
    var page: [String: Any] = ["schema": schema, "packages": rows]
    if let cursor { page["cursor"] = cursor }
    return catalogData(page)
}

func catalogData(_ object: [String: Any]) -> Data {
    // Every synthetic object in these tests is a JSON value by construction.
    try! JSONSerialization.data(withJSONObject: object)
}

// MARK: - Serialized, isolated URL loading

/// The request script is shared by the test URL protocol. Only one test at a
/// time can replace the script or inspect its recorded requests.
private final class CatalogNetworkPermit: @unchecked Sendable {
    static let shared = CatalogNetworkPermit()
    private let lock = NSLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        let needsWait = lock.withLock { () -> Bool in
            if !busy { busy = true; return false }
            return true
        }
        guard needsWait else { return }
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock { () -> Bool in
                if !busy { busy = true; return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func release() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            if waiters.isEmpty {
                busy = false
                return nil
            }
            return waiters.removeFirst()
        }
        next?.resume()
    }
}

func withCatalogNetwork<T>(_ operation: @Sendable () async throws -> T) async rethrows -> T {
    await CatalogNetworkPermit.shared.acquire()
    defer { CatalogNetworkPermit.shared.release() }
    return try await operation()
}

/// A request reaches the gate before the test starts another walk or cancels it.
/// The timeout catches a broken request script rather than controlling the order.
final class CatalogReplyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var delivery: (() -> Void)?

    func hold(_ delivery: @escaping () -> Void) {
        lock.withLock { self.delivery = delivery }
    }

    func waitUntilHeld() async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !Task.isCancelled {
            if lock.withLock({ delivery != nil }) { return true }
            guard ContinuousClock.now < deadline else { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    func release() {
        let deliver = lock.withLock { () -> (() -> Void)? in
            defer { delivery = nil }
            return delivery
        }
        deliver?()
    }
}

final class CatalogURLStub: URLProtocol, @unchecked Sendable {
    struct Reply {
        let url: String
        let status: Int
        let headers: [String: String]
        let body: Data
        let gate: CatalogReplyGate?
        /// Whether the session goes where a redirect points, as it does unless its delegate says no.
        let isFollowed: Bool

        init(url: String, status: Int = 200, headers: [String: String] = [:], body: Data,
             gate: CatalogReplyGate? = nil, isFollowed: Bool = false) {
            self.url = url
            self.status = status
            self.headers = headers
            self.body = body
            self.gate = gate
            self.isFollowed = isFollowed
        }
    }

    struct Sent {
        let method: String
        let url: String
        let headers: [String: String]

        func value(forHeader name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [Reply] = []
    nonisolated(unsafe) private static var requests: [Sent] = []
    nonisolated(unsafe) private static var forbidden = 0
    nonisolated(unsafe) private static var unscripted = 0

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CatalogURLStub.self]
        return configuration
    }

    static func client() -> CatalogPublicClient {
        CatalogPublicClient(configuration: configuration())
    }

    static func install(_ newReplies: [Reply]) {
        lock.withLock {
            replies = newReplies
            requests = []
            forbidden = 0
            unscripted = 0
        }
    }

    static func sent() -> [Sent] { lock.withLock { requests } }
    static func forbiddenRequestCount() -> Int { lock.withLock { forbidden } }
    static func unscriptedRequestCount() -> Int { lock.withLock { unscripted } }

    static func browseURL(cursor: String?) -> String {
        var components = URLComponents(string: "https://catalog.cortexkit.io/v1/browse")!
        var query = [URLQueryItem(name: "limit", value: "50")]
        if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
        components.queryItems = query
        return components.url!.absoluteString
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let sent = Sent(
            method: request.httpMethod ?? "GET",
            url: request.url?.absoluteString ?? "",
            headers: request.allHTTPHeaderFields ?? [:])
        let next = Self.lock.withLock { () -> Reply? in
            Self.requests.append(sent)
            if sent.value(forHeader: "Cookie") != nil || sent.value(forHeader: "Authorization") != nil {
                Self.forbidden += 1
            }
            guard let first = Self.replies.first,
                  first.url == sent.url,
                  sent.method == "GET"
            else {
                Self.unscripted += 1
                return nil
            }
            Self.replies.removeFirst()
            return first
        }
        guard let next else {
            reply(status: 599, headers: [:], body: Data("unscripted".utf8))
            return
        }
        if (300..<400).contains(next.status), let location = next.headers["Location"],
           let url = URL(string: location, relativeTo: request.url) {
            let response = HTTPURLResponse(
                url: request.url!, statusCode: next.status, httpVersion: "HTTP/1.1", headerFields: next.headers)!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: url), redirectResponse: response)
            // If the delegate refuses the redirect, URLSession still needs
            // the response from the original protocol to finish its task.
            // After a redirect that it follows, a second end of the same task
            // can come before any response, and Foundation crashes on that.
            if !next.isFollowed { reply(status: next.status, headers: next.headers, body: next.body) }
            return
        }
        if let gate = next.gate {
            gate.hold { [weak self, status = next.status, headers = next.headers, body = next.body] in
                self?.reply(status: status, headers: headers, body: body)
            }
            return
        }
        reply(status: next.status, headers: next.headers, body: next.body)
    }

    override func stopLoading() {}

    private func reply(status: Int, headers: [String: String], body: Data) {
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
