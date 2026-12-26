import AuthenticationServices
import Foundation
import UIKit

@MainActor
final class GitHubLoginPrompt: PhoneLoginPrompt {
    typealias Perform = @MainActor (URL, ASWebAuthenticationSession.Callback, UIWindow) async throws -> URL

    /// iOS opens a page that returns to this address only for an app whose
    /// associated domains name it as `webcredentials`.
    static let returnHost = "account.cortexkit.io"
    private static let returnPath = "/v1/login/app-return"
    private static let oauthCallback = "https://account.cortexkit.io/v1/login/github/app/callback"
    private weak var anchor: UIWindow?
    private let perform: Perform

    init(anchor: UIWindow, perform: @escaping Perform = { url, callback, anchor in
        try await GitHubBrowserSession(anchor: anchor).run(url, callback: callback)
    }) {
        self.anchor = anchor
        self.perform = perform
    }

    func run(_ start: PhoneLogin.GitHubStart) async throws -> URL {
        try Task.checkCancellation()
        guard let anchor else { throw PhoneLogin.Failure.refused }
        try Self.checkAuthorizeURL(start.authorizeURL, handle: start.loginHandle)
        let callback = ASWebAuthenticationSession.Callback.https(host: Self.returnHost, path: Self.returnPath)
        let url = try await perform(start.authorizeURL, callback, anchor)
        try Task.checkCancellation()
        try Self.checkReturnURL(url, handle: start.loginHandle)
        return url
    }

    private static func checkAuthorizeURL(_ url: URL, handle: String) throws {
        guard let items = queryItems(in: url, host: "github.com", path: "/login/oauth/authorize"),
              items.count == 3, items["state"] == handle,
              let client = items["client_id"], isBase64URL(client),
              items["redirect_uri"]?.removingPercentEncoding == oauthCallback else {
            throw PhoneLogin.Failure.malformedReply
        }
    }

    private static func checkReturnURL(_ url: URL, handle: String) throws {
        guard let items = queryItems(in: url, host: returnHost, path: returnPath),
              items.count == 2, items["login_handle"] == handle else {
            throw PhoneLogin.Failure.invalidReturn
        }
        if let code = items["code"], code.utf8.count == 43, isBase64URL(code) { return }
        if let error = items["error"], ["cancelled", "expired", "refused"].contains(error) { return }
        throw PhoneLogin.Failure.invalidReturn
    }

    private static func queryItems(in url: URL, host: String, path: String) -> [String: String]? {
        guard url.baseURL == nil, url.absoluteString.hasPrefix("https://\(host)\(path)?"),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.fragment == nil, let items = parts.percentEncodedQueryItems else { return nil }
        // The handle and return code use only the URL-safe alphabet. Accept one
        // spelling for those fields, not percent-encoded aliases or duplicates.
        var values: [String: String] = [:]
        for item in items {
            guard let value = item.value, values.updateValue(value, forKey: item.name) == nil else { return nil }
        }
        return values
    }

    private static func isBase64URL(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy {
            switch $0 {
            case 65...90, 97...122, 48...57, 45, 95: true
            default: false
            }
        }
    }
}

extension SystemLoginSession where Output == URL {
    // The browser callback has no main-queue guarantee. Only finishing the
    // presentation, not receiving the callback, belongs to the main actor.
    nonisolated func browserReturned(_ url: URL?, _ error: (any Error)?) {
        Task { @MainActor in
            if let error {
                // iOS reports its own refusal to open the page with the code of a
                // person's cancel, too. Only the refusal gives a reason.
                let isCancel = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    && (error as NSError).localizedFailureReason == nil
                finish(isCancel ? .failure(CancellationError()) : .failure(PhoneLogin.Failure.refused))
            } else if let url {
                finish(.success(url))
            } else {
                finish(.failure(PhoneLogin.Failure.invalidReturn))
            }
        }
    }
}

@MainActor
private final class GitHubBrowserSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: UIWindow

    init(anchor: UIWindow) { self.anchor = anchor }

    func run(_ url: URL, callback: ASWebAuthenticationSession.Callback) async throws -> URL {
        let result = SystemLoginSession<URL>()
        let session = ASWebAuthenticationSession(url: url, callback: callback, completionHandler: result.browserReturned)
        session.presentationContextProvider = self
        defer { withExtendedLifetime(self) {} }
        return try await result.run(start: session.start, cancel: { session.cancel() })
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
}
