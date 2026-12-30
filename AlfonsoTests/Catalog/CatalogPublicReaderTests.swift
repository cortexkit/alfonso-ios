import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("catalog public reader")
struct CatalogPublicReaderTests {
    @Test("every frozen browse page decodes")
    func frozenBrowsePages() throws {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse.json")
        for key in ["complete", "filtered", "plugins", "searched"] {
            let page = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: key))
            #expect(!page.packages.isEmpty)
            #expect(page.cursor == nil)
        }

        let complete = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "complete"))
        #expect(complete.packages.count == 7)
        #expect(complete.packages[0].name == "@cortexkit/memory-swe")
        #expect(complete.packages[0].memory?.role == "project")
        #expect(complete.packages[0].memory?.serves == ["@cortexkit/domain-software"])
        #expect(complete.packages[1].plugin?.reads == 2)
        #expect(complete.packages[1].plugin?.writes == 0)

        let walk = try #require(fixture["cursor_walk"] as? [Any])
        let pages = try walk.map { try CatalogBrowseDecoder.decode(CatalogFixtures.body($0)) }
        #expect(pages.map(\.packages.count) == [1, 2, 4])
        #expect(pages[0].cursor != nil && pages[1].cursor != nil && pages[2].cursor == nil)
        #expect(pages.flatMap(\.packages).map(\.name) == complete.packages.map(\.name))

        let searched = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "searched"))
        #expect(searched.packages.map(\.name) == ["@cortexkit/memory-swe"])
    }

    @Test("frozen refused pages are not valid envelopes")
    func frozenRefusals() throws {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse.json")
        let refusals = try #require(fixture["refusals"] as? [Any])
        #expect(refusals.count == 12)
        for refusal in refusals {
            let reply = try #require(refusal as? [String: Any])
            #expect(reply["status"] as? Int == 400)
            #expect(throws: (any Error).self) {
                try CatalogBrowseDecoder.decode(try CatalogFixtures.body(refusal))
            }
        }
    }

    @Test("ability namespace and platforms are independent optional fields")
    func frozenAbilities() throws {
        let fixture = try CatalogFixtures.object(
            "catalog-browse-category-v1", "browse-ability.json")
        for key in ["filtered", "mixed"] {
            _ = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: key))
        }
        let page = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "filtered"))
        #expect(page.packages.count == 2)
        #expect(page.packages[0].ability?.namespace == "calendar")
        #expect(page.packages[0].ability?.platforms == ["macos", "linux", "windows"])
        #expect(page.packages[0].ability?.reads == 2)
        #expect(page.packages[0].ability?.acts == 1)
        #expect(page.packages[1].ability?.namespace == nil)
        #expect(page.packages[1].ability?.platforms == ["macos"])
        #expect(page.packages[1].firstParty == false)
    }

    @Test("all three frozen plugin metadata modes decode")
    func frozenPluginMetadata() throws {
        let fixture = try CatalogFixtures.object(
            "catalog-browse-category-v1", "browse-plugin-tools.json")
        let page = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "filtered"))
        #expect(page.packages.count == 3)
        #expect(page.packages[0].plugin?.reads == 2)
        #expect(page.packages[0].plugin?.writes == 0)
        #expect(page.packages[0].plugin?.toolsFromServer == false)
        #expect(page.packages[1].plugin?.toolsFromServer == true)
        #expect(page.packages[2].plugin == nil)
    }

    @Test("unknown kinds and title fields stay literal and harmless")
    func syntheticKindsAndTitles() throws {
        let page = try CatalogBrowseDecoder.decode(catalogPage(rows: [
            catalogRow(kind: "flow", name: "@vendor/Flow_Exact", title: "Invented title"),
            catalogRow(kind: "persona", name: "@vendor/persona"),
            catalogRow(kind: "widget", name: "@vendor/Unknown", title: 42),
        ]))
        #expect(page.packages.map(\.kind) == ["flow", "persona", "widget"])
        #expect(page.packages.map(\.name) == ["@vendor/Flow_Exact", "@vendor/persona", "@vendor/Unknown"])
        #expect(page.packages.map(\.displayTitle) == ["Invented title · @vendor", "@vendor/persona", "@vendor/Unknown"])
        let result = CatalogBrowseResult(packages: page.packages, state: .complete, isStale: false)
        #expect(CatalogPublicSearch.packages(in: result, query: "invented").map(\.name) == ["@vendor/Flow_Exact"])
        #expect(CatalogPublicSearch.packages(in: result, query: "Exact").map(\.name) == ["@vendor/Flow_Exact"])
        #expect(CatalogPublicSearch.packages(in: result, filter: .all).count == 3)
        #expect(CatalogPublicSearch.packages(in: result, filter: .flows).map(\.kind) == ["flow"])
        #expect(CatalogPublicSearch.packages(in: result, filter: .personas).map(\.kind) == ["persona"])
        for filter in CatalogFilter.allCases where filter != .all && filter != .flows && filter != .personas {
            #expect(CatalogPublicSearch.packages(in: result, filter: filter).isEmpty)
        }
    }

    @Test func recordedTitlesKeepPublisherAndPackageIdentityInSearch() throws {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse-title.json")
        let page = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "complete"))
        #expect(!page.droppedRow && page.cursor == nil)
        #expect(page.packages.map(\.displayTitle) == ["Code and web", "Board tidy · @vendor", "@vendor/skill-title-untitled"])
        #expect(page.packages.map(\.firstParty) == [true, false, false])
        #expect(page.packages.map(\.name) == ["@cortexkit/skill-title-first-party", "@vendor/skill-title-third-party",
                                             "@vendor/skill-title-untitled"])
        let result = CatalogBrowseResult(packages: page.packages, state: .complete, isStale: false)
        #expect(CatalogPublicSearch.packages(in: result, query: "TIDY").map(\.name) == ["@vendor/skill-title-third-party"])
    }

    @Test func repeatedTitlesDoNotHideThePublisherOrChangeIdentity() throws {
        let page = try CatalogBrowseDecoder.decode(catalogPage(rows: [
            catalogRow(kind: "persona", name: "@cortexkit/one", title: "Code"),
            catalogRow(kind: "persona", name: "@cortexkit-extra/two", title: "Code"),
            catalogRow(kind: "persona", name: "@vendor/three", title: "@vendor/three"),
        ]))
        #expect(page.packages.map(\.displayTitle) == ["Code", "Code · @cortexkit-extra", "@vendor/three"])
        #expect(page.packages.allSatisfy { $0.firstParty == nil })
        let result = CatalogBrowseResult(packages: page.packages, state: .complete, isStale: false)
        #expect(CatalogPublicSearch.packages(in: result, query: "Code").map(\.name) == ["@cortexkit/one", "@cortexkit-extra/two"])
    }

    @Test func invalidDisplayTitlesFallBackToTheExactPackageName() throws {
        let limit = String(repeating: "é", count: 32)
        #expect(CatalogJSON.title(limit) == limit)
        for title in ["", " Name", "Name\u{a0}", "a\nb", "a\u{0085}b", "a\u{2028}b", "a\u{2029}b", "a\u{202e}b", "a\u{2069}b", limit + "!"] {
            let page = try CatalogBrowseDecoder.decode(catalogPage(rows: [catalogRow(kind: "flow", name: "@vendor/one", title: title)]))
            let row = try #require(page.packages.first)
            #expect(row.title == nil && row.displayTitle == "@vendor/one" && !page.droppedRow)
        }
    }

    @Test("empty pages and malformed optional fields remain usable")
    func emptyAndMalformedOptionals() throws {
        let empty = try CatalogBrowseDecoder.decode(catalogPage(rows: []))
        #expect(empty.packages.isEmpty && !empty.droppedRow)

        var row = catalogRow(kind: "memory-profile", name: "@vendor/memory-no-role")
        row["summary"] = 7
        row["first_party"] = "yes"
        row["memory"] = ["role": 9]
        row["ability"] = ["platforms": ["macos", 4], "reads": true]
        let page = try CatalogBrowseDecoder.decode(catalogPage(rows: [row]))
        #expect(page.packages.count == 1)
        #expect(page.packages[0].summary == nil)
        #expect(page.packages[0].firstParty == nil)
        #expect(page.packages[0].memory == nil)
        #expect(page.packages[0].ability == nil)
        #expect(!page.droppedRow)
    }

    @Test("local search matches the frozen server result")
    func searchMatchesFrozenServerResult() throws {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse.json")
        let walk = try #require(fixture["cursor_walk"] as? [Any])
        let packages = try walk.flatMap { try CatalogBrowseDecoder.decode(CatalogFixtures.body($0)).packages }
        let expected = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "searched"))
        let result = CatalogBrowseResult(packages: packages, state: .complete, isStale: false)
        #expect(CatalogPublicSearch.packages(in: result, query: "SOFTWARE") == expected.packages)
    }

    @Test("search is case and diacritic insensitive and treats wildcard characters literally")
    func literalSearch() throws {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse.json")
        let complete = try CatalogBrowseDecoder.decode(CatalogFixtures.body(fixture, key: "complete"))
        let result = CatalogBrowseResult(packages: complete.packages, state: .complete, isStale: false)
        #expect(CatalogPublicSearch.packages(in: result, query: "%_!").map(\.name)
                == ["@vendor/skill-tool"])
        #expect(CatalogPublicSearch.packages(in: result, query: "%").map(\.name)
                == ["@vendor/skill-tool"])
        #expect(CatalogPublicSearch.packages(in: result, query: "a.").map(\.name)
                == ["@vendor/skill-tool"])
        #expect(CatalogPublicSearch.packages(in: result, filter: .plugins, query: "SOFTWARE").isEmpty)
    }

    @Test("each Catalog session owns a different sanitized client")
    func sessionClientsAreEphemeralAndIndependent() {
        let first = CatalogSession()
        let second = CatalogSession()
        #expect(first.publicClient !== second.publicClient)
        let configuration = first.publicClient.configuration
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }
}

extension CatalogPublicReaderTests {
    @Test("the walk starts with limit fifty and search adds no requests")
    func initialAndCursorRequests() async throws {
        try await withCatalogNetwork {
            let cursor = "opaque +/%?&=#"
            let replies = [
                CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/browse?limit=50",
                    body: catalogPage(rows: [catalogRow(kind: "skill", name: "@vendor/A")], cursor: cursor)),
                CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/browse?limit=50&cursor=opaque%20%2B%2F%25%3F%26%3D%23",
                    body: catalogPage(rows: [catalogRow(kind: "skill", name: "@vendor/B")])),
            ]
            CatalogURLStub.install(replies)
            let reader = CatalogPublicReader(client: CatalogURLStub.client())
            let result = await reader.refresh()
            #expect(result.state == .complete)
            #expect(result.packages.map(\.name) == ["@vendor/A", "@vendor/B"])

            for query in ["A", "SOFTWARE", "%_!", "a private project name"] {
                _ = CatalogPublicSearch.packages(in: result, query: query)
            }
            _ = CatalogPublicSearch.packages(in: result, filter: .skills)
            let sent = CatalogURLStub.sent()
            #expect(sent.count == 2)
            #expect(sent[0].url == "https://catalog.cortexkit.io/v1/browse?limit=50")
            #expect(sent.allSatisfy { $0.method == "GET" })
            let continuation = try #require(URLComponents(string: sent[1].url))
            #expect(continuation.queryItems?.contains(URLQueryItem(name: "limit", value: "50")) == true)
            #expect(continuation.queryItems?.contains(URLQueryItem(name: "cursor", value: cursor)) == true)
            #expect(continuation.queryItems?.contains { $0.name == "kind" || $0.name == "q" } == false)
            #expect(CatalogURLStub.forbiddenRequestCount() == 0)
        }
    }

    @Test("invalid envelopes fail before the first good page")
    func invalidEnvelopes() async {
        await withCatalogNetwork {
            let overLimit = (0...50).map { catalogRow(kind: "skill", name: "@vendor/row-\($0)") }
            let envelopes = [
                catalogPage(rows: [], schema: "wrong/schema"),
                catalogData(["schema": "ck-catalog-browse/v1", "packages": "not-an-array"]),
                catalogPage(rows: overLimit),
                catalogData(["schema": "ck-catalog-browse/v1", "packages": [], "cursor": 9]),
            ]
            for envelope in envelopes {
                CatalogURLStub.install([CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/browse?limit=50", body: envelope)])
                let reader = CatalogPublicReader(client: CatalogURLStub.client())
                let result = await reader.refresh()
                #expect(result.state == .failed)
                #expect(result.packages.isEmpty && !result.isStale)
                #expect(CatalogURLStub.sent().count == 1)
            }
        }
    }

    @Test("one malformed row is dropped while the cursor continues")
    func malformedRowDoesNotDropPage() async {
        await withCatalogNetwork {
            let firstRows = [
                catalogRow(kind: "skill", name: "@vendor/A"),
                ["kind": "skill", "latest_version": "1.0.0"],
                catalogRow(kind: "skill", name: "@vendor/B"),
            ]
            CatalogURLStub.install([
                CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/browse?limit=50",
                    body: catalogPage(rows: firstRows, cursor: "next")),
                CatalogURLStub.Reply(
                    url: CatalogURLStub.browseURL(cursor: "next"), body: catalogPage(rows: [])),
            ])
            let result = await CatalogPublicReader(client: CatalogURLStub.client()).refresh()
            #expect(result.state == .incomplete)
            #expect(result.packages.map(\.name) == ["@vendor/A", "@vendor/B"])
            #expect(result.isPartial && !result.isStale)
            #expect(CatalogURLStub.sent().count == 2)
        }
    }

    @Test("a valid page whose only row is malformed ends incomplete")
    func onlyMalformedRow() async {
        await withCatalogNetwork {
            let row = ["kind": "skill", "name": "   ", "latest_version": "1.0.0"]
            CatalogURLStub.install([CatalogURLStub.Reply(
                url: "https://catalog.cortexkit.io/v1/browse?limit=50",
                body: catalogPage(rows: [row]))])
            let result = await CatalogPublicReader(client: CatalogURLStub.client()).refresh()
            #expect(result.state == .incomplete)
            #expect(result.packages.isEmpty)
            #expect(CatalogURLStub.sent().count == 1)
        }
    }

    @Test("a repeated cursor is never requested twice")
    func repeatedCursor() async {
        await withCatalogNetwork {
            let body = catalogPage(
                rows: [catalogRow(kind: "skill", name: "@vendor/A")], cursor: "repeat")
            CatalogURLStub.install([
                CatalogURLStub.Reply(url: "https://catalog.cortexkit.io/v1/browse?limit=50", body: body),
                CatalogURLStub.Reply(url: CatalogURLStub.browseURL(cursor: "repeat"), body: body),
            ])
            let result = await CatalogPublicReader(client: CatalogURLStub.client()).refresh()
            #expect(result.state == .incomplete)
            #expect(result.packages.count == 1)
            #expect(CatalogURLStub.sent().count == 2)
        }
    }

    @Test("a terminal fortieth page is complete")
    func terminalFortiethPage() async {
        await withCatalogNetwork {
            CatalogURLStub.install(catalogFortyPageReplies(terminal: true))
            let result = await CatalogPublicReader(client: CatalogURLStub.client()).refresh()
            #expect(result.state == .complete)
            #expect(result.packages.count == 2_000)
            #expect(CatalogURLStub.sent().count == 40)
        }
    }

    @Test("a cursor after the fortieth page stops incomplete")
    func fortyPageBound() async {
        await withCatalogNetwork {
            CatalogURLStub.install(catalogFortyPageReplies(terminal: false))
            let result = await CatalogPublicReader(client: CatalogURLStub.client()).refresh()
            #expect(result.state == .incomplete)
            #expect(CatalogURLStub.sent().count == 40)
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }

    @Test("a refused cursor after a good page is incomplete with rows")
    func refusedCursor() async throws {
        try await withCatalogNetwork {
            let fixture = try CatalogFixtures.object(
                "catalog-browse-category-v1", "browse.json")
            let refusals = try #require(fixture["refusals"] as? [Any])
            let refusedBody = try CatalogFixtures.body(refusals[4])
            CatalogURLStub.install([
                CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/browse?limit=50",
                    body: catalogPage(rows: [catalogRow(kind: "skill", name: "@vendor/A")], cursor: "refused")),
                CatalogURLStub.Reply(
                    url: CatalogURLStub.browseURL(cursor: "refused"), status: 400, body: refusedBody),
            ])
            let result = await CatalogPublicReader(client: CatalogURLStub.client()).refresh()
            #expect(result.state == .incomplete)
            #expect(result.packages.map(\.name) == ["@vendor/A"])
            #expect(CatalogURLStub.sent().count == 2)
        }
    }

    @Test("a changed repeat replaces the whole row and identical repeats collapse")
    func laterRepeatWinsEntirely() async {
        await withCatalogNetwork {
            let original = catalogRow(
                kind: "ability", name: "@vendor/same", summary: "old", firstParty: true)
            var replacement = catalogRow(kind: "ability", name: "@vendor/same", summary: "new")
            replacement["unknown_future_field"] = ["replacement": true]
            CatalogURLStub.install([
                CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/browse?limit=50",
                    body: catalogPage(rows: [original, original], cursor: "next")),
                CatalogURLStub.Reply(
                    url: CatalogURLStub.browseURL(cursor: "next"),
                    body: catalogPage(rows: [replacement])),
            ])
            let result = await CatalogPublicReader(client: CatalogURLStub.client()).refresh()
            #expect(result.state == .complete)
            #expect(result.packages.count == 1)
            #expect(result.packages[0].summary == "new")
            #expect(result.packages[0].firstParty == nil, "the earlier affirmative mark must not carry over")
            #expect(result.packages[0].latestVersion == "1.0.0")
        }
    }

    @Test("deduplication keeps case, exact name spelling and kind distinct")
    func repeatsUseExactKindAndName() async {
        await withCatalogNetwork {
            let names = ["@vendor/Café", "@vendor/Cafe\u{301}", "@vendor/café", "@vendor/Café"]
            let kinds = ["skill", "skill", "skill", "flow"]
            let rows = zip(kinds, names).map { catalogRow(kind: $0.0, name: $0.1) }
            CatalogURLStub.install([CatalogURLStub.Reply(
                url: CatalogURLStub.browseURL(cursor: nil), body: catalogPage(rows: rows))])
            let result = await CatalogPublicReader(client: CatalogURLStub.client()).refresh()
            #expect(result.state == .complete)
            #expect(result.packages.map { Data($0.name.utf8) } == names.map { Data($0.utf8) })
            #expect(result.packages.map(\.kind) == kinds)
        }
    }

    @Test("retry and reopen use fresh unconditional GETs and failure keeps stale rows")
    func staleRetryAndReopen() async {
        await withCatalogNetwork {
            let initialURL = "https://catalog.cortexkit.io/v1/browse?limit=50"
            let oldRow = catalogRow(kind: "skill", name: "@vendor/old", summary: "old")
            let newRow = catalogRow(kind: "skill", name: "@vendor/new", summary: "new")
            CatalogURLStub.install([
                CatalogURLStub.Reply(url: initialURL, body: catalogPage(rows: [oldRow])),
                CatalogURLStub.Reply(url: initialURL, status: 503, body: Data()),
                CatalogURLStub.Reply(url: initialURL, body: catalogPage(rows: [newRow])),
                CatalogURLStub.Reply(url: initialURL, body: catalogPage(rows: [])),
            ])
            let client = CatalogURLStub.client()
            let reader = CatalogPublicReader(client: client)
            let first = await reader.refresh()
            #expect(first.state == .complete)
            let failed = await reader.refresh()
            #expect(failed.state == .failed && failed.isStale)
            #expect(failed.packages.map(\.name) == ["@vendor/old"])
            let retry = await reader.refresh()
            #expect(retry.state == .complete && !retry.isStale)
            #expect(retry.packages.map(\.name) == ["@vendor/new"])

            let reopened = CatalogSession(publicClient: CatalogURLStub.client())
            let reopenedResult = await reopened.publicReader.refresh()
            #expect(reopenedResult.state == .complete && reopenedResult.packages.isEmpty)
            #expect(CatalogURLStub.sent().count == 4)
            #expect(CatalogURLStub.sent().allSatisfy {
                $0.method == "GET" && $0.value(forHeader: "If-None-Match") == nil
            })
        }
    }

    @Test("a superseded walk cannot replace newer rows or request another page", arguments: [false, true])
    func supersededWalkKeepsNewerResult(latePageFails: Bool) async throws {
        try await withCatalogNetwork {
            let held = CatalogReplyGate()
            let firstURL = CatalogURLStub.browseURL(cursor: nil)
            let lateURL = CatalogURLStub.browseURL(cursor: "older-second-page")
            let older = catalogRow(kind: "skill", name: "@vendor/older")
            let newer = catalogRow(kind: "skill", name: "@vendor/newer")
            CatalogURLStub.install([
                .init(url: firstURL, body: catalogPage(rows: [older], cursor: "older-second-page")),
                .init(url: lateURL, status: latePageFails ? 503 : 200,
                      body: catalogPage(rows: [], cursor: "must-not-continue"), gate: held),
                .init(url: firstURL, body: catalogPage(rows: [newer])),
                .init(url: firstURL, status: 503, body: Data()),
            ])

            let reader = CatalogPublicReader(client: CatalogURLStub.client())
            let first = Task { await reader.refresh() }
            defer { first.cancel() }
            try #require(await held.waitUntilHeld())
            let latest = await reader.refresh()
            #expect(latest.state == .complete)
            #expect(latest.packages.map(\.name) == ["@vendor/newer"])

            held.release()
            #expect(await first.value == latest)
            let failed = await reader.refresh()
            #expect(failed.state == .failed && failed.isStale)
            #expect(failed.packages.map(\.name) == ["@vendor/newer"])
            #expect(CatalogURLStub.sent().map(\.url) == [firstURL, lateURL, firstURL, firstURL])
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }

    @Test("cancelling a walk after a good page keeps only the last published rows")
    func cancelledWalkKeepsPublishedResult() async throws {
        try await withCatalogNetwork {
            let held = CatalogReplyGate()
            let firstURL = CatalogURLStub.browseURL(cursor: nil)
            let cancelledURL = CatalogURLStub.browseURL(cursor: "cancelled-second-page")
            let published = catalogRow(kind: "skill", name: "@vendor/published")
            let discarded = catalogRow(kind: "skill", name: "@vendor/discarded")
            CatalogURLStub.install([
                .init(url: firstURL, body: catalogPage(rows: [published])),
                .init(url: firstURL, body: catalogPage(rows: [discarded], cursor: "cancelled-second-page")),
                .init(url: cancelledURL, body: catalogPage(rows: []), gate: held),
                .init(url: firstURL, status: 503, body: Data()),
            ])

            let reader = CatalogPublicReader(client: CatalogURLStub.client())
            let latest = await reader.refresh()
            #expect(latest.state == .complete)
            #expect(latest.packages.map(\.name) == ["@vendor/published"])

            let cancelled = Task { await reader.refresh() }
            defer { cancelled.cancel() }
            try #require(await held.waitUntilHeld())
            cancelled.cancel()
            #expect(await cancelled.value == latest)

            let failed = await reader.refresh()
            #expect(failed.state == .failed && failed.isStale)
            #expect(failed.packages.map(\.name) == ["@vendor/published"])
            #expect(CatalogURLStub.sent().map(\.url) == [firstURL, firstURL, cancelledURL, firstURL])
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }

    @Test("seeded cookies and credentials never reach page two or the snapshot")
    func forbiddenRequests() async throws {
        try await withCatalogNetwork {
            let configuration = CatalogURLStub.configuration()
            let cookieStorage = try #require(configuration.httpCookieStorage)
            let credentialStorage = try #require(configuration.urlCredentialStorage)
            let cookie = try #require(HTTPCookie(properties: [
                .name: "catalog_session", .value: "must-not-leak",
                .domain: "catalog.cortexkit.io", .path: "/",
            ]))
            cookieStorage.setCookie(cookie)
            let space = URLProtectionSpace(
                host: "catalog.cortexkit.io", port: 443, protocol: "https", realm: "catalog",
                authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            credentialStorage.setDefaultCredential(
                URLCredential(user: "private-user", password: "private-password", persistence: .forSession),
                for: space)

            #expect(cookieStorage.cookies?.contains(cookie) == true)
            #expect(credentialStorage.defaultCredential(for: space)?.user == "private-user")
            let client = CatalogPublicClient(configuration: configuration)
            #expect(client.configuration.httpCookieStorage == nil)
            #expect(client.configuration.urlCredentialStorage == nil)

            CatalogURLStub.install([
                CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/browse?limit=50",
                    headers: ["Set-Cookie": "another=secret; Path=/"],
                    body: catalogPage(rows: [catalogRow(kind: "skill", name: "@vendor/A")], cursor: "two")),
                CatalogURLStub.Reply(
                    url: CatalogURLStub.browseURL(cursor: "two"), body: catalogPage(rows: [])),
                CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/connectors/snapshot",
                    body: catalogData(["entries": [], "next_cursor": "ignored"])),
            ])
            let session = CatalogSession(publicClient: client)
            let browse = await session.publicReader.refresh()
            #expect(browse.state == .complete)
            let directory = await session.directoryReader.refresh()
            #expect(directory == .loaded([]))

            let sent = CatalogURLStub.sent()
            #expect(sent.count == 3)
            for request in sent.dropFirst() {
                #expect(request.value(forHeader: "Cookie") == nil)
                #expect(request.value(forHeader: "Authorization") == nil)
            }
            #expect(CatalogURLStub.forbiddenRequestCount() == 0)
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }
}

func catalogFortyPageReplies(terminal: Bool) -> [CatalogURLStub.Reply] {
    (0..<40).map { index in
        let cursor = index == 0 ? nil : "cursor-\(index)"
        let next = index == 39 && terminal ? nil : "cursor-\(index + 1)"
        let rows = (0..<50).map { catalogRow(kind: "skill", name: "@vendor/page-\(index)-row-\($0)") }
        return CatalogURLStub.Reply(
            url: CatalogURLStub.browseURL(cursor: cursor),
            body: catalogPage(rows: rows, cursor: next))
    }
}
