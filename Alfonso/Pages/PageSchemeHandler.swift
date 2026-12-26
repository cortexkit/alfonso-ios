import Foundation
import WebKit

/// The web view's handler for a page's custom scheme: a thin adapter that
/// forwards each request WebKit makes to the page's `PageResourceLoader`, which
/// decides everything.
@MainActor
final class PageSchemeHandler: NSObject, WKURLSchemeHandler {
    let loader: PageResourceLoader
    private var requests: [ObjectIdentifier: WebKitPageRequest] = [:]

    init(loader: PageResourceLoader) {
        self.loader = loader
    }

    /// Registers this handler for the page scheme on a web view's
    /// configuration, before the web view is made.
    func install(in configuration: WKWebViewConfiguration) {
        configuration.setURLSchemeHandler(self, forURLScheme: PageResourceLoader.scheme)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        let request = WebKitPageRequest(urlSchemeTask) { [weak self] in self?.requests[key] = nil }
        requests[key] = request
        loader.start(request)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        guard let request = requests.removeValue(forKey: ObjectIdentifier(urlSchemeTask)) else { return }
        request.markStopped()
        loader.stop(request)
    }
}

/// One WebKit scheme task as a `PageResourceRequest`. It refuses to touch the
/// task once stopped or answered, because WebKit raises an exception on a
/// stopped task.
@MainActor
private final class WebKitPageRequest: PageResourceRequest {
    private let task: any WKURLSchemeTask
    private let onDone: () -> Void
    private var isDone = false

    init(_ task: any WKURLSchemeTask, onDone: @escaping () -> Void) {
        self.task = task
        self.onDone = onDone
    }

    var url: URL? { task.request.url }

    func markStopped() { isDone = true }

    func respond(_ response: PageResourceResponse) {
        guard !isDone else { return }
        isDone = true
        onDone()
        // The response URL is the page's own scheme URL, never any other.
        guard let url = task.request.url,
              let http = HTTPURLResponse(
                url: url, statusCode: response.statusCode, httpVersion: "HTTP/1.1",
                headerFields: response.headers)
        else {
            task.didFailWithError(URLError(.badURL))
            return
        }
        task.didReceive(http)
        if !response.body.isEmpty { task.didReceive(response.body) }
        task.didFinish()
    }

    func fail(_ error: any Error) {
        guard !isDone else { return }
        isDone = true
        onDone()
        task.didFailWithError(error)
    }
}

extension PageNavigationRequest {
    /// Reads what `PageNavigationPolicy` needs from WebKit's navigation
    /// action. A navigation with no target frame is a new window, never the
    /// main frame.
    @MainActor
    init(action: WKNavigationAction) {
        self.init(
            url: action.request.url,
            isMainFrame: action.targetFrame?.isMainFrame == true,
            isLinkActivation: action.navigationType == .linkActivated,
            canJumpWithinPage: [.linkActivated, .other].contains(action.navigationType),
            shouldPerformDownload: action.shouldPerformDownload)
    }
}
