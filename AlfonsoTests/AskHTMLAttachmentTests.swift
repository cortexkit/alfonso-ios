import Foundation
import Testing
@testable import Alfonso

@MainActor
struct AskHTMLAttachmentTests {
    @Test(arguments: [AskAttachmentRef.inline(0), .inline(7), .artifact("art_html01")])
    func anHTMLAttachmentOpensOnPageAndUsesItsQuestion(ref: AskAttachmentRef) async throws {
        let client = PageArtifactClient()
        client.update { $0.artifacts["art_manifest01"] = PageStandIn.manifestJSON(network: "yes") }
        let item = OpenAskAttachment(ref: ref, title: "report.html", mime: "text/html", digest: "HTML")
        let page = try #require(item.page(requestID: "ask_report", client: client))
        defer { page.close() }
        #expect(page.mode == .page)
        #expect(page.phase == .idle)
        #expect(page.path == nil && page.session == nil)
        page.showPage()
        #expect(await pageEventually { page.phase == .ready })
        let call = try #require(client.calls.first)
        #expect(call.method == "page.bundle")
        let selector: String
        switch ref {
        case let .inline(index): selector = String(index)
        case let .artifact(id): selector = id
        }
        #expect(call.params as NSDictionary == ["ask": "ask_report", "artifact": selector])
        #expect(page.lockdownLine == .offer)
        #expect(!page.runsFully)
        #expect(page.loader?.manifest.entry == "index.html")
        page.showSource()
        page.showPage()
        #expect(client.calls(.pageBundle) == 1)
    }

    @Test func htmlSourceKeepsItsLiteralSyntaxAndOtherAttachmentsKeepTheirReader() {
        let html = "<!doctype html>\n<p>**not markdown** &amp; 🐱</p>"
        for mime in ["text/html", "text/html; charset=UTF-8", "application/xhtml+xml"] {
            #expect(DocumentReading.of(mime: mime, title: "report", data: Data(html.utf8), digest: "")
                    == .source(html, line: nil))
        }
        #expect(DocumentReading.of(mime: "text/plain", title: "Report.HTM", data: Data(html.utf8), digest: "")
                == .source(html, line: nil))
        for (mime, title) in [("text/markdown", "a.md"), ("text/plain", "a.txt"),
                              ("image/png", "a.png"), ("video/mp4", "a.mp4"), ("application/pdf", "a.pdf")] {
            let item = OpenAskAttachment(ref: .inline(0), title: title, mime: mime, digest: "")
            #expect(item.page(requestID: "ask_report", client: PageArtifactClient()) == nil)
        }
    }

    @Test func anAskPageRemembersRunFullyOnlyForItsUnchangedBundle() async throws {
        let domain = "AskPageRunFully-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = PageRunFullyStore(defaults: defaults)
        let client = PageArtifactClient()
        client.update { $0.artifacts["art_manifest01"] = PageStandIn.manifestJSON(network: "yes") }
        func open() -> PageViewModel {
            let page = PageViewModel(ask: "ask_report", attachment: .inline(0), client: client,
                                     runFully: store, phoneLockedDown: false)
            page.showPage()
            return page
        }
        let first = open()
        defer { first.close() }
        #expect(await pageEventually { first.phase == .ready })
        #expect(!first.runsFully && first.lockdownLine == .offer)
        first.runFully()
        #expect(first.runsFully)
        let again = open()
        defer { again.close() }
        #expect(await pageEventually { again.phase == .ready })
        #expect(again.runsFully)
        client.update {
            $0.artifacts["art_manifest02"] = PageStandIn.manifestJSON(network: "yes")
            $0.pageBundleResult = .success(Data(String(decoding: PageStandIn.replyJSON, as: UTF8.self)
                .replacingOccurrences(of: "art_manifest01", with: "art_manifest02").utf8))
        }
        let changed = open()
        defer { changed.close() }
        #expect(await pageEventually { changed.phase == .ready })
        #expect(!changed.runsFully && changed.lockdownLine == .offer)
    }

    @Test func aStoredHTMLSourcesNotesKeepTheQuestionAndConfirmedBytes() throws {
        let html = "<!doctype html>\n<p>**not markdown** &amp; 🐱</p>"
        let data = Data(html.utf8)
        let client = ReviewTestClient([])
        let services = ReviewServices(
            drafts: try ReviewDraftStore(url: ReviewVectors.temporaryURL("drafts.json")),
            reads: try ReviewReadStore(url: ReviewVectors.temporaryURL("reads.json")))
        func model(sha: String?, ref: AskAttachmentRef = .artifact("art_html01")) -> ReviewReaderModel? {
            let payload = AskAttachmentPayload(
                requestID: "ask_report", index: nil, artifactID: "art_html01", title: "report.html", mime: "text/html",
                byteCount: data.count, contentB64: data.base64EncodedString(), nextOffset: nil, sha256: sha)
            return ReviewReaderModel.forAttachment(
                payload, ref: ref, requestID: "ask_report", target: AttachmentVectors.target,
                client: client, services: services)
        }
        let sha = PageStandIn.sha256(data)
        let review = try #require(model(sha: sha))
        #expect(review.document == .attachment(artifact: "art_html01", ask: "ask_report"))
        #expect(review.file == html)
        #expect(review.sha256 == sha)
        #expect(model(sha: nil) == nil)
        #expect(model(sha: sha, ref: .inline(0)) == nil)

        let selected = "**not markdown** &amp; 🐱"
        let selection = (html as NSString).range(of: selected)
        let anchor = try #require(ReviewableSourceView.anchor(selection: selection, file: html))
        #expect(anchor.exact == selected)
        let prefix = "<!doctype html>\n<p>"
        let bytes = prefix.utf8.count..<(prefix.utf8.count + selected.utf8.count)
        #expect(ReviewableSourceView.textRange(bytes: bytes, file: html) == selection)
        #expect(ReviewableSourceView.anchor(selection: NSRange(location: 0, length: 0), file: html) == nil)
        #expect(ReviewableSourceView.textRange(bytes: 0..<(data.count + 1), file: html) == nil)
    }

    /// The page and source share the full-screen reader. Notes must remain
    /// outside the web view so selecting HTML never executes it.
    @Test func theAskReaderWiresTheSharedPageAndReviewableSource() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let reader = try String(contentsOf: root.appendingPathComponent("Alfonso/Asks/AskAttachmentReader.swift"), encoding: .utf8)
        let pager = try String(contentsOf: root.appendingPathComponent("Alfonso/Asks/AttachmentPager.swift"), encoding: .utf8)
        #expect(pager.contains("page = item.page(requestID: requestID, client: client)"))
        #expect(pager.contains("owned.review(for: state, target: target, cache: reader.model.attachmentCache)"))
        #expect(pager.contains("if let page = owned.page { show(PageContentController(model: page)) }"))
        #expect(pager.contains("PageModePickerController(model: page)"))
        let disappearing = try #require(reader.range(of: "override func viewDidDisappear("))
        #expect(reader[disappearing.lowerBound...].prefix(650).contains("reader.close()"))
        #expect(pager.contains("page.page?.close()"))
        #expect(pager.contains("show(ReviewReaderSurface(model: review, source: true))"))
        #expect(!reader.contains("UIHostingController") && !pager.contains("UIHostingController"))
    }

    @Test func aQuestionsHTMLArtifactOpenedFromAReviewOffersPageAndSourceNotes() async throws {
        let html = "<p>Literal **HTML**</p>"
        let data = Data(html.utf8)
        let sha = PageStandIn.sha256(data)
        let stat = try JSONSerialization.data(withJSONObject: [
            "size": data.count, "sealed": true, "sha256": sha, "mime": "text/html", "title": "report.html",
        ])
        let client = ReviewTestClient([.data(stat), .data(data)])
        let scope = ChatLinkScope(client: client, links: ChatLinks())
        scope.reviewTarget = AttachmentVectors.target
        let summary = ArtifactSummary(id: "art_html01", title: "report.html", kind: "file", mime: "text/html",
                                      byteCount: data.count, url: nil, ask: "ask_report")
        let reader = ChatDocumentReaderModel(document: .artifact(summary), scope: scope)
        await reader.load()
        defer { reader.page?.close() }
        #expect(reader.reading == .source(html, line: nil))
        #expect(reader.page?.mode == .page)
        #expect(reader.review?.document == .attachment(artifact: "art_html01", ask: "ask_report"))
        #expect(reader.review?.file == html)
        #expect(reader.review?.sha256 == sha)
    }
}
