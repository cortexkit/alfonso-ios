import Foundation
import SubcFed

/// Why the connection to Google could not open, or stopped while opening.
/// It carries no address, pass, SDP, header or vendor text, so it is safe in
/// any error report or log: its descriptions are fixed words.
enum GeminiConnectionError: Error, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// The supplied address is not a full HTTPS address. Nothing was posted.
    case invalidAddress
    /// WebRTC could not build the offer or the local description.
    case offerFailed
    /// The offer request failed in transport, or the reply was not HTTP.
    case network
    /// The reply had this status: a redirect, or anything else outside 2xx.
    case vendorRefused(status: Int)
    /// A 2xx reply without one nonempty `answer_sdp` string.
    case unreadableAnswer
    /// WebRTC refused the answer as the remote description.
    case answerRejected
    /// Peer, events channel and `interaction.connected` did not all arrive
    /// within the one open deadline.
    case openTimedOut
    /// The peer failed while opening.
    case peerFailed
    /// Google's events channel closed while opening.
    case eventsChannelClosed
    /// The owner closed the connection, or cancelled the open.
    case closed

    var description: String {
        switch self {
        case .invalidAddress: "Gemini connection: invalid address"
        case .offerFailed: "Gemini connection: offer failed"
        case .network: "Gemini connection: network failure"
        case let .vendorRefused(status): "Gemini connection: refused with status \(status)"
        case .unreadableAnswer: "Gemini connection: unreadable answer"
        case .answerRejected: "Gemini connection: answer rejected"
        case .openTimedOut: "Gemini connection: open timed out"
        case .peerFailed: "Gemini connection: peer failed"
        case .eventsChannelClosed: "Gemini connection: events channel closed"
        case .closed: "Gemini connection: closed"
        }
    }

    var debugDescription: String { description }
}

/// Sends the one offer request. The production poster is
/// `GeminiOfferSession`; tests pass a stand-in that never touches the network.
protocol GeminiOfferPosting: Sendable {
    /// Sends `request` once and returns the reply as received. A redirect is
    /// returned as the redirect reply itself, never followed.
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

/// The SDP exchange with Google: the phone's offer goes out once as JSON
/// `{"offer_sdp": ...}` to the full address the computer supplied, which
/// already carries the pass, and the answer comes back as `answer_sdp`.
struct GeminiOfferExchange: Sendable {
    /// Mirrors the bound the computer's reply reader applies to `connect_url`.
    static let maximumAddressBytes = 2048

    let poster: any GeminiOfferPosting

    static let production = GeminiOfferExchange(poster: GeminiOfferSession())

    /// Posts `offer` once and returns the answer SDP exactly as received.
    func answer(offer: String, url: URL) async throws -> String {
        let request = try Self.request(url: url, offer: offer)
        let reply: (Data, URLResponse)
        do {
            reply = try await poster.send(request)
        } catch {
            // The transport's error can name the address; only the kind leaves.
            throw GeminiConnectionError.network
        }
        return try Self.answerSDP(body: reply.0, response: reply.1)
    }

    /// Refuses anything but a full HTTPS address, before any offer is made.
    static func checkAddress(_ url: URL) throws {
        guard url.absoluteString.utf8.count <= maximumAddressBytes,
              url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.fragment == nil
        else { throw GeminiConnectionError.invalidAddress }
    }

    /// The one request that sets the call up. The address is used unchanged;
    /// nothing is added to it, and no credential travels in a header.
    static func request(url: URL, offer: String) throws -> URLRequest {
        try checkAddress(url)
        let body: Data
        do {
            body = try JSONSerialization.data(withJSONObject: ["offer_sdp": offer], options: [.withoutEscapingSlashes])
        } catch {
            throw GeminiConnectionError.offerFailed
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    /// The answer SDP from a reply, or the reason there is none. Only a 2xx
    /// reply whose body is one JSON object with a nonempty `answer_sdp`
    /// string qualifies. Other members are tolerated unread, but a repeated
    /// or colliding member name is refused rather than guessed between.
    static func answerSDP(body: Data, response: URLResponse) throws -> String {
        guard let http = response as? HTTPURLResponse else { throw GeminiConnectionError.network }
        guard (200..<300).contains(http.statusCode) else {
            throw GeminiConnectionError.vendorRefused(status: http.statusCode)
        }
        guard let scan = try? GeminiTopLevelScanner.scan(body),
              case let .value(.string(answer)) = scan.value("answer_sdp"), !answer.isEmpty
        else { throw GeminiConnectionError.unreadableAnswer }
        return answer
    }
}

/// Posts the offer on an ephemeral session with no cache, cookies or stored
/// credentials, and refuses to follow a redirect, so the pass in the address
/// goes to the supplied host only and nothing about it is written to disk.
struct GeminiOfferSession: GeminiOfferPosting {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let session = Self.ephemeralSession()
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request, delegate: GeminiOfferTaskDelegate())
    }

    static func ephemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }
}

/// The offer task's own delegate: it declines every redirect, so the
/// redirect reply itself comes back and is refused as a non-2xx status, and
/// it answers no credential challenge beyond the system's server-trust check.
/// It holds no state, so sharing it across threads is safe.
final class GeminiOfferTaskDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            return (.performDefaultHandling, nil)
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}
