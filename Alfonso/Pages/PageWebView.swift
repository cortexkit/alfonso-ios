import UIKit
import WebKit

/// One open page's web view, made fresh for each bundle and never reused.
///
/// The page is sandboxed as the rich UI design sets out for agent HTML:
/// - its own non-persistent website data store, so it keeps no cookies or
///   storage past this view and shares none with another page;
/// - Lockdown Mode, which closes WebRTC (measured
///   on iOS 26) and turns off WebGL, WebAssembly and the faster script
///   compiler, unless the reader chose to run the page fully;
/// - no script message handlers or user scripts, so nothing in the page can
///   call into the app;
/// - the page's own files only from its sealed bundle, through
///   `PageSchemeHandler`; a page whose session has network may also load
///   from the web, as the network note below says;
/// - no navigation after the first load except to a part of the page itself,
///   no new windows, downloads, media capture, dialogs or link menus
///   (`PageNavigationPolicy`). A tapped web link goes to the address sheet
///   instead.
/// Scripts run only when the bundle's session has network ("yes" or
/// "unknown"). Without network the page is static, and a content rule list
/// blocks every load that isn't from the bundle.
@MainActor
struct PageWebView {
    private let browser: Browser
    var view: WKWebView { browser }

    /// The rules for a page without network: block every load, then let the
    /// bundle's own scheme through. They alone also keep WebKit from asking
    /// for the names in `<link rel="dns-prefetch">` and connecting for
    /// `<link rel="preconnect">`, which it does even without scripts.
    static let offlineRules = """
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},\
        {"trigger":{"url-filter":"^alfonso-page:"},"action":{"type":"ignore-previous-rules"}}]
        """

    init(loader: PageResourceLoader, allowsScripts: Bool, lockdown: Bool,
         offerAddress: @escaping (PageAddressTarget) -> Void, stopped: @escaping () -> Void) {
        let coordinator = Coordinator(loader: loader, offerAddress: offerAddress, stopped: stopped)
        let configuration = Self.configuration(allowsScripts: allowsScripts, lockdown: lockdown)
        coordinator.handler.install(in: configuration)
        let webView = Browser(configuration: configuration, coordinator: coordinator)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        browser = webView
        coordinator.load(in: webView, offline: !allowsScripts)
    }

    func stop() {
        browser.coordinator.retire()
        browser.stopLoading()
    }

    /// WebKit's delegate slots are weak. The browser keeps its coordinator
    /// while UIKit may still be holding the view during removal or replacement.
    private final class Browser: WKWebView {
        let coordinator: Coordinator

        init(configuration: WKWebViewConfiguration, coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init(frame: .zero, configuration: configuration)
        }

        required init?(coder: NSCoder) { nil }
    }

    /// The configuration every page starts from. Built fresh per page so no
    /// two pages share a data store or settings.
    ///
    /// A page run fully leaves Lockdown Mode at the phone's own setting rather
    /// than setting it to false: WebKit lets only an app that is allowed to be
    /// the default browser (the `com.apple.developer.web-browser` entitlement,
    /// which this app doesn't have) turn it off. A phone in Lockdown Mode
    /// therefore keeps every page locked down.
    static func configuration(allowsScripts: Bool, lockdown: Bool) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if lockdown || !allowsScripts {
            configuration.defaultWebpagePreferences.isLockdownModeEnabled = true
        }
        configuration.defaultWebpagePreferences.allowsContentJavaScript = allowsScripts
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.allowsPictureInPictureMediaPlayback = false
        configuration.dataDetectorTypes = []
        return configuration
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let handler: PageSchemeHandler
        private var policy: PageNavigationPolicy?
        private var isRetired = false
        private let offerAddress: (PageAddressTarget) -> Void
        private let stopped: () -> Void

        init(loader: PageResourceLoader, offerAddress: @escaping (PageAddressTarget) -> Void,
             stopped: @escaping () -> Void) {
            handler = PageSchemeHandler(loader: loader)
            policy = loader.entryURL.map(PageNavigationPolicy.init(entryURL:))
            self.offerAddress = offerAddress
            self.stopped = stopped
        }

        func retire() {
            isRetired = true
            policy = nil
        }

        /// Loads the page's entry, first installing the offline rules when the
        /// page has no network. A page whose rules can't be installed isn't
        /// loaded at all.
        func load(in webView: WKWebView, offline: Bool) {
            guard let entry = policy?.entryURL else { return }
            guard offline else {
                webView.load(URLRequest(url: entry))
                return
            }
            WKContentRuleListStore.default()?.compileContentRuleList(
                forIdentifier: "alfonso-page-offline", encodedContentRuleList: PageWebView.offlineRules
            ) { [weak self, weak webView] list, _ in
                MainActor.assumeIsolated {
                    guard self?.isRetired == false, let webView, let list else { return }
                    webView.configuration.userContentController.add(list)
                    webView.load(URLRequest(url: entry))
                }
            }
        }

        private func act(on decision: PageNavigationDecision) -> Bool {
            guard !isRetired else { return false }
            switch decision {
            case .allow:
                return true
            case .refuse:
                return false
            case let .offerAddressSheet(target):
                offerAddress(target)
                return false
            }
        }

        // MARK: Navigation

        func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard var policy else { return decisionHandler(.cancel) }
            let decision = policy.decide(PageNavigationRequest(action: navigationAction))
            self.policy = policy
            decisionHandler(act(on: decision) ? .allow : .cancel)
        }

        func webView(
            _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
        ) {
            let decision = policy?.decideResponse(
                url: navigationResponse.response.url, isMainFrame: navigationResponse.isForMainFrame,
                canShowMIMEType: navigationResponse.canShowMIMEType) ?? .refuse
            decisionHandler(decision == .allow ? .allow : .cancel)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard !isRetired else { return }
            stopped()
        }

        // MARK: Interface

        func webView(
            _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let policy { _ = act(on: policy.decideNewWindow(PageNavigationRequest(action: navigationAction))) }
            return nil
        }

        func webView(
            _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
            decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
        ) {
            decisionHandler(.deny)
        }

        func webView(
            _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void
        ) {
            completionHandler()
        }

        func webView(
            _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void
        ) {
            completionHandler(false)
        }

        func webView(
            _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?, initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor (String?) -> Void
        ) {
            completionHandler(nil)
        }

        /// No long-press menu: its "Open" and "Open in Safari" would leave the
        /// page without the address sheet.
        func webView(
            _ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
            completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
