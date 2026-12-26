import Foundation
import Testing
import WebKit
@testable import Alfonso

/// An HTML file in the reader: when its page is bundled, what the reader
/// says when it can't be, and how its web view is sandboxed.
@MainActor
struct PageReaderTests {
    private static let session = PageSession(harness: "opencode", session: "ses_a")

    /// A computer that bundles the stand-in page and serves its manifest.
    private func computer(network: String = "unknown") -> PageArtifactClient {
        var artifacts = PageStandIn.artifacts
        artifacts["art_manifest01"] = PageStandIn.manifestJSON(network: network)
        return PageArtifactClient(artifacts: artifacts)
    }

    private func model(_ client: PageArtifactClient) -> PageViewModel {
        PageViewModel(path: "/w/site/index.html", session: Self.session, client: client, computerName: "home-mac")
    }

    // MARK: Bundling

    @Test func htmlIsJudgedByItsExtension() {
        #expect(PageViewModel.isHTML(path: "/w/index.html"))
        #expect(PageViewModel.isHTML(path: "/w/Report.HTM"))
        #expect(!PageViewModel.isHTML(path: "/w/notes.md"))
        #expect(!PageViewModel.isHTML(path: "/w/html"))
    }

    /// Reading the source costs the computer nothing: the page is bundled
    /// only once the reader asks for it, under the link's session.
    @Test func aPageIsBundledOnlyWhenAskedFor() async throws {
        let client = computer()
        let page = model(client)
        #expect(page.mode == .source)
        #expect(client.calls(.pageBundle) == 0)
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        #expect(page.mode == .page)
        let call = try #require(client.calls.first { $0.method == FedOperation.pageBundle.rawValue })
        #expect(call.params["harness"] as? String == "opencode")
        #expect(call.params["session"] as? String == "ses_a")
        #expect(call.params["path"] as? String == "/w/site/index.html")
        let loader = try #require(page.loader)
        #expect(loader.manifest.entry == "index.html")
        #expect(loader.manifest.allowsNetwork)
    }

    /// Switching to the source and back keeps the open page: no second bundle.
    @Test func switchingBackToThePageDoesntBundleAgain() async throws {
        let client = computer()
        let page = model(client)
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        let loader = try #require(page.loader)
        page.showSource()
        page.showPage()
        #expect(page.loader === loader)
        #expect(client.calls(.pageBundle) == 1)
    }

    /// A busy computer, or a file that couldn't be read or kept while the
    /// page was being prepared, can be asked again; every other refusal is
    /// final.
    @Test(arguments: [
        ("busy", true), ("collect_mismatch", true), ("snapshot_unavailable", true),
        ("entry_unreadable", false), ("no_page_provider", false),
    ])
    func refusalsSayWhetherAskingAgainCanHelp(code: String, retryable: Bool) async {
        let client = computer()
        client.update { $0.pageBundleResult = .failure(ManagementCallError(message: "refused", code: code)) }
        let page = model(client)
        page.showPage()
        #expect(await pageEventually { page.phase != .preparing })
        let sentence = PageBundleRefusal(code: code).sentence(computer: "home-mac")
        #expect(sentence.contains("home-mac") || !sentence.contains("computer"))
        #expect(page.phase == (retryable ? .failed(sentence) : .refused(sentence)))
        #expect(page.loader == nil)
    }

    @Test func aCodedPreparationFailureShowsTheTitleWithoutTheComputersWords() async throws {
        let code = "store_busy"
        let words = "COMPUTER WORDS"
        let source = ManagementModuleSource(moduleID: "prefrontal", prefrontalModuleID: "prefrontal")
        let client = computer()
        client.update { $0.pageBundleResult = .failure(ManagementCallError(message: words, code: code, moduleSource: source)) }
        let page = model(client)
        page.showPage()
        try #require(await pageEventually { page.phase != .preparing })

        let controller = PageContentController(model: page)
        let texts = UIKitComparison.visibleTexts(in: controller.view)
        #expect(texts.contains("Couldn't prepare this page."))
        #expect(!texts.contains { $0.contains(words) || $0.contains(code) })
    }

    /// A page that only the phone's own limit refuses is as plainly too large as one that the computer refuses.
    @Test func aPageOverThePhonesLimitSaysThatItsTooLarge() async {
        var artifacts = PageStandIn.artifacts
        artifacts["art_manifest01"] = Data(#"""
        {"entry": "index.html", "files": {"index.html": {"artifact": "art_index01", "sha256": "\#(String(repeating: "a", count: 64))",
         "size": 8388609, "mime": "text/html"}}, "omitted": [], "network": "no", "agent": "a", "session": {"harness": "h", "session": "s"},
         "created_at_ms": 1, "version": 1}
        """#.utf8)
        let page = model(PageArtifactClient(artifacts: artifacts))
        page.showPage()
        #expect(await pageEventually { page.phase != .preparing })
        #expect(page.phase == .refused("This page is too large to open on the phone."))
    }

    /// A bundle the phone's own checks refuse is never shown.
    @Test func aBundleThatFailsThePhonesChecksIsRefused() async {
        var artifacts = PageStandIn.artifacts
        artifacts["art_manifest01"] = Data(#"{"entry": "index.html"}"#.utf8)
        let page = model(PageArtifactClient(artifacts: artifacts))
        page.showPage()
        #expect(await pageEventually { page.phase != .preparing })
        #expect(page.phase == .refused("The page home-mac sent didn't pass the phone's checks."))
        #expect(page.loader == nil)
    }

    /// When WebKit ends the page, it isn't reloaded until the reader asks,
    /// and asking bundles it again with a new loader.
    @Test func aStoppedPageIsShownAgainOnlyWhenAsked() async throws {
        let client = computer()
        let page = model(client)
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        let first = try #require(page.loader)
        page.webContentStopped()
        #expect(page.phase == .stopped)
        #expect(page.loader == nil)
        #expect(first.isClosed)
        #expect(client.calls(.pageBundle) == 1)
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        #expect(page.loader !== first)
        #expect(client.calls(.pageBundle) == 2)
    }

    @Test func closingTheReaderClosesThePagesLoader() async throws {
        let page = model(computer())
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        let loader = try #require(page.loader)
        page.close()
        #expect(loader.isClosed)
    }

    @Test func theLineUnderThePageNamesWhatWasLeftOut() {
        #expect(PageViewModel.omittedLine([]) == nil)
        #expect(PageViewModel.omittedLine([PageOmission(path: "style.css", reason: .denied)])
            == "style.css was left out: the Fonso isn't allowed to read it.")
        let four = ["a.js", "b.css", "c.png", "d.svg"].map { PageOmission(path: $0, reason: .missing) }
        #expect(PageViewModel.omittedLine(four)
            == "4 files were left out: a.js (not found), b.css (not found), c.png (not found), and 1 more.")
    }

    // MARK: The reader

    @Test func anHTMLFileLinkedFromAnAgentOffersItsPage() async throws {
        let computer = LinkComputer(contents: ["/w/r.html": Data("<p>hi</p>".utf8)])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        scope.pageSession = Self.session
        let model = ChatDocumentReaderModel(document: .file(path: "/w/r.html", line: nil, size: 9), scope: scope)
        await model.load()
        #expect(model.reading == .source("<p>hi</p>", line: nil))
        let page = try #require(model.page)
        #expect(page.path == "/w/r.html")
        #expect(page.session == Self.session)
        #expect(page.mode == .page)
        #expect(page.phase != .idle)
    }

    /// A link that names a line points into the source, so the reader opens
    /// that file on its source and asks the computer for no page.
    @Test func anHTMLLinkWithALineOpensOnItsSource() async throws {
        let computer = LinkComputer(contents: ["/w/r.html": Data("<p>hi</p>".utf8)])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        scope.pageSession = Self.session
        let model = ChatDocumentReaderModel(document: .file(path: "/w/r.html", line: 1, size: 9), scope: scope)
        await model.load()
        let page = try #require(model.page)
        #expect(page.mode == .source)
        #expect(page.phase == .idle)
    }

    @Test func withoutASessionAnHTMLFileShowsOnlyItsSource() async {
        let computer = LinkComputer(contents: ["/w/r.html": Data("<p>hi</p>".utf8)])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        let model = ChatDocumentReaderModel(document: .file(path: "/w/r.html", line: nil, size: 9), scope: scope)
        await model.load()
        #expect(model.page == nil)
    }

    @Test func otherTextFilesHaveNoPage() async {
        let computer = LinkComputer(contents: ["/w/a.swift": Data("let a = 1".utf8)])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        scope.pageSession = Self.session
        let model = ChatDocumentReaderModel(document: .file(path: "/w/a.swift", line: nil, size: 9), scope: scope)
        await model.load()
        #expect(model.page == nil)
    }

    // MARK: The web view

    @Test(arguments: [true, false])
    func eachPageGetsItsOwnSandboxedConfiguration(allowsScripts: Bool) {
        let configuration = PageWebView.configuration(allowsScripts: allowsScripts, lockdown: true)
        #expect(!configuration.websiteDataStore.isPersistent)
        #expect(configuration.defaultWebpagePreferences.isLockdownModeEnabled)
        #expect(configuration.defaultWebpagePreferences.allowsContentJavaScript == allowsScripts)
        #expect(!configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        #expect(configuration.userContentController.userScripts.isEmpty)
        let other = PageWebView.configuration(allowsScripts: allowsScripts, lockdown: true)
        #expect(configuration.websiteDataStore !== other.websiteDataStore)
    }

    /// A page run fully keeps Lockdown Mode at the phone's own setting, off
    /// unless the phone is locked down. A page without network stays locked
    /// down whatever it's asked, since its scripts don't run.
    @Test func runningFullyLeavesLockdownToThePhone() {
        let full = PageWebView.configuration(allowsScripts: true, lockdown: false)
        #expect(full.defaultWebpagePreferences.isLockdownModeEnabled == WKWebpagePreferences().isLockdownModeEnabled)
        #expect(full.defaultWebpagePreferences.allowsContentJavaScript)
        #expect(!full.websiteDataStore.isPersistent)
        let offline = PageWebView.configuration(allowsScripts: false, lockdown: false)
        #expect(offline.defaultWebpagePreferences.isLockdownModeEnabled)
    }

    // MARK: Running fully

    /// A store on its own preferences domain, so tests never touch the
    /// app's; `clear` deletes the domain.
    private static func runFullyStore() -> (store: PageRunFullyStore, clear: () -> Void) {
        let name = "PageRunFully-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (PageRunFullyStore(defaults: defaults), { defaults.removePersistentDomain(forName: name) })
    }

    /// On a phone that isn't in Lockdown Mode, a page whose scripts run opens
    /// in Lockdown Mode and offers to run fully. Running it fully is remembered for its bundle, so the same
    /// page opens fully next time; a changed page, which comes back as a new
    /// bundle, opens locked down again.
    @Test func runningFullyIsRememberedForAnUnchangedPage() async throws {
        let (store, clear) = Self.runFullyStore()
        defer { clear() }
        let client = computer(network: "yes")
        let page = PageViewModel(path: "/w/site/index.html", session: Self.session, client: client,
                                 computerName: "home-mac", runFully: store, phoneLockedDown: false)
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        #expect(page.lockdownLine == .offer)
        #expect(!page.runsFully)
        page.runFully()
        #expect(page.runsFully)
        #expect(page.lockdownLine == nil)

        let again = PageViewModel(path: "/w/site/index.html", session: Self.session, client: client,
                                  computerName: "home-mac", runFully: store, phoneLockedDown: false)
        again.showPage()
        #expect(await pageEventually { again.phase == .ready })
        #expect(again.runsFully, "an unchanged page didn't open fully")

        let changed = computer(network: "yes")
        changed.update { state in
            state.artifacts["art_manifest02"] = PageStandIn.manifestJSON(network: "yes")
            state.pageBundleResult = .success(Data(
                String(decoding: PageStandIn.replyJSON, as: UTF8.self)
                    .replacingOccurrences(of: "art_manifest01", with: "art_manifest02").utf8))
        }
        let edited = PageViewModel(path: "/w/site/index.html", session: Self.session, client: changed,
                                   computerName: "home-mac", runFully: store, phoneLockedDown: false)
        edited.showPage()
        #expect(await pageEventually { edited.phase == .ready })
        #expect(!edited.runsFully, "a changed page opened fully")
        #expect(edited.lockdownLine == .offer)
    }

    /// A page without network runs no scripts, so it has nothing to run
    /// fully and shows no line.
    @Test func aPageWithoutNetworkOffersNothing() async throws {
        let (store, clear) = Self.runFullyStore()
        defer { clear() }
        let page = PageViewModel(path: "/w/site/index.html", session: Self.session, client: computer(network: "no"),
                                 computerName: "home-mac", runFully: store, phoneLockedDown: false)
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        #expect(page.lockdownLine == nil)
        page.runFully()
        #expect(!page.runsFully)
    }

    /// A phone in Lockdown Mode keeps every page locked down, even one
    /// remembered as run fully, and says why.
    @Test func aPhoneInLockdownModeKeepsThePageLockedDown() async throws {
        let (store, clear) = Self.runFullyStore()
        defer { clear() }
        store.remember(PageRunFullyStore.pageKey(computer: nil, bundle: "art_manifest01"))
        let page = PageViewModel(path: "/w/site/index.html", session: Self.session, client: computer(network: "yes"),
                                 computerName: "home-mac", runFully: store, phoneLockedDown: true)
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        #expect(!page.runsFully)
        #expect(page.lockdownLine == .phoneLockedDown)
        page.runFully()
        #expect(!page.runsFully)
    }

    /// The store keeps the newest choices, dropping the oldest past its cap.
    @Test func theStoreDropsTheOldestChoice() {
        let (store, clear) = Self.runFullyStore()
        defer { clear() }
        for index in 0...PageRunFullyStore.maximumPages { store.remember("page-\(index)") }
        #expect(!store.contains("page-0"))
        #expect(store.contains("page-1"))
        #expect(store.contains("page-\(PageRunFullyStore.maximumPages)"))
    }

    /// The offline rules block every load and let only the bundle's scheme
    /// through.
    @Test func thePagesWithoutNetworkBlockEveryOtherLoad() throws {
        let rules = try #require(
            try JSONSerialization.jsonObject(with: Data(PageWebView.offlineRules.utf8)) as? [[String: [String: String]]])
        #expect(rules.count == 2)
        #expect(rules[0]["trigger"]?["url-filter"] == ".*")
        #expect(rules[0]["action"]?["type"] == "block")
        #expect(rules[1]["trigger"]?["url-filter"] == "^\(PageResourceLoader.scheme):")
        #expect(rules[1]["action"]?["type"] == "ignore-previous-rules")
    }

    /// The web view's delegate can't be driven without WebKit's own objects,
    /// so this test checks that PageWebView.swift still contains each line
    /// that makes one of its refusals.
    @Test func theWebViewRefusesWhatThePolicyDoesntAllow() throws {
        let source = try String(contentsOf: Self.sourceURL("Alfonso/Pages/PageWebView.swift"), encoding: .utf8)
        for line in [
            "webView.allowsLinkPreview = false",
            "decisionHandler(.deny)",
            "completionHandler(false)",
            "completionHandler(nil)",
            "decisionHandler(act(on: decision) ? .allow : .cancel)",
            "decisionHandler(decision == .allow ? .allow : .cancel)",
            "configuration.websiteDataStore = .nonPersistent()",
            "configuration.defaultWebpagePreferences.isLockdownModeEnabled = true",
        ] {
            #expect(source.contains(line), "PageWebView.swift no longer has: \(line)")
        }
        #expect(!source.contains("addScriptMessageHandler"))
        #expect(!source.contains("WKUserScript("))
        #expect(!source.contains(".reload("))
    }

    /// A chat and an agent's board each name the session their HTML links
    /// are bundled under.
    @Test func chatsAndBoardsNameTheirPageSession() throws {
        let host = try String(contentsOf: Self.sourceURL("Alfonso/Home/HomeShellLiveHost.swift"), encoding: .utf8)
        #expect(host.contains(
            "controller.linkScope.pageSession = PageSession(harness: residence.harness, session: session)"))
        let page = try String(contentsOf: Self.sourceURL("Alfonso/Home/AgentPageSource.swift"), encoding: .utf8)
        #expect(page.contains("scope.pageSession = PageSession(residence: row.residence)"))
        #expect(page.contains("if linkScope.pageSession != session { linkScope.pageSession = session }"))
    }

    private static func sourceURL(_ path: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
    }
}
