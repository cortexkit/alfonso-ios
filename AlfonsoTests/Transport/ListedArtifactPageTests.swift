import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An HTML artifact opened from an agent's Artifacts tab as a page:
/// `page.bundle {artifact}`, replayed from prefrontal's `artifacts-list-v1`
/// samples (pinned in `AgentArtifactsVectorTests`), and the lines the reader
/// writes for what that form leaves out or refuses. The samples write values
/// that change between runs as markers; `PageBundleSamples.realized` puts a
/// fixed artifact id in place of each, the same in a reply and its manifest.
@MainActor
@Suite(.serialized)
struct ListedArtifactPageTests {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("artifacts-list-v1")

    static func sample(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("\(name).json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// The artifact id the sample's request names, marker replaced.
    static func artifact(_ name: String) throws -> String {
        let request = try #require(try sample(name)["request"] as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        let marker = try #require(params["artifact"])
        return try #require(PageBundleSamples.realized(marker) as? String)
    }

    /// The sample's reply as the live client hands it over.
    static func replyData(_ name: String) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: PageBundleSamples.realized(try #require(try sample(name)["reply"]))),
            method: FedOperation.pageBundle.rawValue)
    }

    /// A computer that answers `page.bundle` with the sample's reply and
    /// serves its sealed manifest.
    static func computer(_ name: String) throws -> PageArtifactClient {
        let reply = try PageBundleReply.decode(try replyData(name))
        let manifest = try JSONSerialization.data(
            withJSONObject: PageBundleSamples.realized(try #require(try sample(name)["manifest"])))
        let client = PageArtifactClient(artifacts: [reply.bundle: manifest])
        let replyData = try replyData(name)
        client.update { $0.pageBundleResult = .success(replyData) }
        return client
    }

    // MARK: The request

    /// The phone's request is exactly the sampled body, `{artifact}`, and the
    /// live client sends it as built, with none of this device's identity.
    @Test(arguments: ["bundle-entry-alone", "bundle-siblings-collected", "refused-entry-not-html"])
    func theRequestIsExactlyTheSampledBody(name: String) throws {
        let request = try #require(try Self.sample(name)["request"] as? [String: Any])
        #expect(request["method"] as? String == FedOperation.pageBundle.rawValue)
        let rawParams = try #require(request["params"])
        let recorded = try #require(PageBundleSamples.realized(rawParams) as? [String: Any])
        let params = PageBundleRequest.listedArtifact(id: try Self.artifact(name)).params
        #expect(NSDictionary(dictionary: params) == NSDictionary(dictionary: recorded))
        let wire = try FedManagementClient.wireParams(
            params, harness: "opencode", sessionID: "ses_phone", callerDirectory: "/",
            method: FedOperation.pageBundle.rawValue)
        let sent = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])
        #expect(NSDictionary(dictionary: sent) == NSDictionary(dictionary: recorded))
    }

    // MARK: Opening

    /// An artifact whose source file is unchanged opens on its page with the
    /// stylesheet and image collected beside it, and nothing named missing.
    @Test func aListedPageOpensWithItsCollectedFiles() async throws {
        let client = try Self.computer("bundle-siblings-collected")
        let id = try Self.artifact("bundle-siblings-collected")
        let page = PageViewModel(listedArtifact: id, client: client, computerName: "Studio")
        defer { page.close() }
        #expect(page.mode == .page)
        #expect(page.phase == .idle, "nothing is asked for before the reader shows the page")
        #expect(client.calls.isEmpty)
        page.showPage()
        #expect(await pageEventually { page.phase != .preparing })
        #expect(page.phase == .ready)
        let manifest = try #require(page.loader?.manifest)
        #expect(manifest.entry == "index.html")
        #expect(Set(manifest.paths) == ["index.html", "style.css", "img/logo.png"])
        #expect(page.omittedLine == nil)
        let bundleCalls = client.calls.filter { $0.method == FedOperation.pageBundle.rawValue }
        #expect(bundleCalls.count == 1)
        let bundleCall = try #require(bundleCalls.first)
        #expect(NSDictionary(dictionary: bundleCall.params) == ["artifact": id])
    }

    /// An artifact that records no source file is sealed alone, and the line
    /// under the page names its stylesheet in the phone's own words.
    @Test func aListedPageNamesTheFileItsSourceCouldNotGive() async throws {
        let client = try Self.computer("bundle-entry-alone")
        let page = PageViewModel(listedArtifact: try Self.artifact("bundle-entry-alone"), client: client)
        defer { page.close() }
        page.showPage()
        #expect(await pageEventually { page.phase != .preparing })
        #expect(page.phase == .ready)
        #expect(page.loader?.manifest.fileCount == 1)
        #expect(page.omitted == [PageOmission(path: "style.css", reason: .sourceMissing)])
        #expect(page.omittedLine == "style.css was left out: the page's original file can't be found.")
    }

    /// Each reason this form leaves a file out for has its own line, and a
    /// reason this build doesn't know keeps the plain one.
    @Test(arguments: [
        ("source_missing", PageOmission.Reason.sourceMissing,
         "style.css was left out: the page's original file can't be found."),
        ("source_changed", .sourceChanged,
         "style.css was left out: the page's original file has changed since it was saved."),
        ("source_unavailable", .sourceUnavailable,
         "style.css was left out: the Fonso's files can't be read right now."),
        ("source_moved_elsewhere", .other("source_moved_elsewhere"), "style.css was left out: reason unknown."),
    ])
    func eachSourceReasonHasItsOwnLine(code: String, reason: PageOmission.Reason, line: String) throws {
        let omission = try #require(PageOmission(json: ["path": "style.css", "reason": code]))
        #expect(omission.reason == reason)
        #expect(omission.reason.code == code)
        #expect(PageViewModel.omittedLine([omission]) == line)
        #expect(!line.contains(code))
    }

    // MARK: Refusals

    /// The sampled refusal is read by its code through the live client's
    /// reply decoding, and the reader shows the phone's own line for it.
    @Test func theSampledRefusalShowsThePhonesOwnLine() async throws {
        let body = try JSONSerialization.data(withJSONObject: PageBundleSamples.realized(
            try #require(try Self.sample("refused-entry-not-html")["reply"])))
        var thrown: (any Error)?
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.pageBundle.rawValue)
        } catch {
            thrown = error
        }
        let error = try #require(thrown, "the refusal decoded as a reply")
        #expect(error.managementCode == "entry_not_html")
        let client = PageArtifactClient()
        client.update { $0.pageBundleResult = .failure(error) }
        let page = PageViewModel(listedArtifact: try Self.artifact("refused-entry-not-html"), client: client)
        defer { page.close() }
        page.showPage()
        #expect(await pageEventually { page.phase != .preparing })
        #expect(page.phase == .refused("This file isn't a web page."))
    }

    /// Every refusal this form names reads as the phone's own line, naming
    /// the computer when its name is known; a code this build doesn't know
    /// reads as the plain refusal. No line repeats prefrontal's code or message.
    @Test(arguments: [
        ("entry_not_html", "This file isn't a web page."),
        ("artifact_not_found", "Studio doesn't have this file anymore."),
        ("artifact_not_byte_backed", "This is a link, with no page to show."),
        ("entry_too_large", "This page is too large to open on the phone."),
        ("operator_required", "Studio only prepares pages for the phone paired with it."),
        ("operator_carrier_required", "Studio only prepares pages for the phone paired with it."),
        ("a_newer_refusal", "Studio couldn't prepare this page."),
    ])
    func eachRefusalReadsAsThePhonesOwnLine(code: String, line: String) async throws {
        let client = PageArtifactClient()
        client.update {
            $0.pageBundleResult = .failure(FedFailure.moduleError(code: code, message: "prefrontal's words", detail: nil))
        }
        let page = PageViewModel(listedArtifact: "art_0000000000000001", client: client, computerName: "Studio")
        defer { page.close() }
        page.showPage()
        #expect(await pageEventually { page.phase != .preparing })
        #expect(page.phase == .refused(line))
        #expect(!line.contains(code) && !line.contains("prefrontal") && !line.contains("session"))
    }

    // MARK: The reader

    /// A tapped row asks the computer about the artifact before anything opens. One that the computer doesn't confirm opens nothing.
    @Test func aRowOpensOnlyOnceTheComputerConfirmsIt() async throws {
        let id = "art_00000000000000a1"
        let computer = LinkComputer(artifacts: [
            id: ArtifactSummary(id: id, title: "notes.html", kind: "file", mime: "text/html", byteCount: 10, url: nil, isSealed: true),
        ])
        let scope = ChatLinkScope(client: computer, links: ChatLinks())
        var opened: [ChatDocument] = []
        scope.openDocument = { document, _ in opened.append(document) }

        #expect(!(await scope.confirmAndOpen(.artifact(id: "art_00000000000000ff"), from: nil)))
        #expect(opened.isEmpty)

        #expect(await scope.confirmAndOpen(.artifact(id: id), from: nil))
        #expect(await computer.artifactCalls == ["art_00000000000000ff", id])
        guard case let .artifact(summary)? = opened.last else { Issue.record("nothing opened"); return }
        #expect(summary.opensAsPage)
        #expect(summary.ask == nil)
    }

    /// Wherever its link stands, in a chat or in the Artifacts tab, an HTML file that nobody can change any more has a page.
    @Test func whatTheComputerSaysOfAnArtifactDecidesWhetherItHasAPage() async throws {
        for (kind, mime, isSealed, opensAsPage) in [
            ("file", "text/html; charset=utf-8", true, true), ("file", "text/html", false, false), ("file", "image/png", true, false),
            ("link", "text/html", true, false),
        ] {
            let reply = try JSONSerialization.data(withJSONObject: [
                "artifactId": "art_00000000000000a1", "kind": kind, "mime": mime, "sealed": isSealed, "title": "Notes",
            ])
            let summary = try await ReviewTestClient([.data(reply)]).artifactSummary(id: "art_00000000000000a1")
            #expect(summary.opensAsPage == opensAsPage, "\(kind), \(mime), sealed: \(isSealed)")
        }
    }

    /// The reader reads the artifact's source first, through the checked
    /// reads, and only then asks for its page by the artifact's id alone. A
    /// refusal shows the phone's own line.
    @Test func theReaderBundlesAListedPageByItsIdAfterReadingIt() async throws {
        let html = "<p>Notes</p>"
        let data = Data(html.utf8)
        let stat = try JSONSerialization.data(withJSONObject: [
            "size": data.count, "sealed": true, "sha256": PageStandIn.sha256(data), "mime": "text/html",
            "title": "notes.html",
        ])
        let client = ReviewTestClient([
            .data(stat), .data(data),
            .failure(FedFailure.moduleError(code: "artifact_not_found", message: "unrelated", detail: nil)),
        ])
        let scope = ChatLinkScope(client: client, links: ChatLinks())
        scope.computerName = "Studio"
        var summary = ArtifactSummary(id: "art_00000000000000a1", title: "notes.html", kind: "file",
                                      mime: "text/html", byteCount: data.count, url: nil)
        summary.isSealed = true
        let reader = ChatDocumentReaderModel(document: .artifact(summary), scope: scope)
        await reader.load()
        let page = try #require(reader.page)
        defer { page.close() }
        #expect(reader.reading == .source(html, line: nil))
        #expect(page.mode == .page)
        #expect(reader.review == nil, "only a question's attachment takes notes")
        #expect(await pageEventually { page.phase != .preparing })
        #expect(page.phase == .refused("Studio doesn't have this file anymore."))
        let calls = await client.calls
        #expect(calls.map(\.method) == [
            FedOperation.artifactStat.rawValue, FedOperation.artifactReadRange.rawValue,
            FedOperation.pageBundle.rawValue,
        ])
        let bundleCall = try #require(calls.last)
        #expect(NSDictionary(dictionary: bundleCall.params) == ["artifact": "art_00000000000000a1"])
    }

    /// An HTML artifact opened any other way, as from a chat link, still
    /// shows its source only.
    @Test func anHTMLArtifactNotOpenedAsAListedPageShowsItsSource() async throws {
        let html = "<p>Notes</p>"
        let data = Data(html.utf8)
        let stat = try JSONSerialization.data(withJSONObject: [
            "size": data.count, "sealed": true, "sha256": PageStandIn.sha256(data), "mime": "text/html",
            "title": "notes.html",
        ])
        let client = ReviewTestClient([.data(stat), .data(data)])
        let summary = ArtifactSummary(id: "art_00000000000000a1", title: "notes.html", kind: "file",
                                      mime: "text/html", byteCount: data.count, url: nil)
        let reader = ChatDocumentReaderModel(document: .artifact(summary), scope: ChatLinkScope(client: client, links: ChatLinks()))
        await reader.load()
        #expect(reader.reading == .source(html, line: nil))
        #expect(reader.page == nil)
        let calls = await client.calls
        let noBundle = calls.allSatisfy { $0.method != FedOperation.pageBundle.rawValue }
        #expect(noBundle)
    }
}
