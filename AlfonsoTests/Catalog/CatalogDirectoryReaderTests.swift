import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("catalog directory reader")
struct CatalogDirectoryReaderTests {
    @Test("the frozen snapshot decodes without following next cursor")
    func frozenSnapshot() async throws {
        try await withCatalogNetwork {
            let fixture = try CatalogFixtures.object("connectors-directory-vectors-v1.1", "replies.json")
            let body = try CatalogFixtures.body(fixture, key: "snapshot")
            let decoded = try CatalogDirectoryDecoder.decode(body)
            #expect(decoded.count == 1)
            #expect(decoded[0].id == "paper")
            #expect(decoded[0].name == "Synthetic Paper")
            #expect(decoded[0].category == "documents")
            #expect(decoded[0].plugin == "@cortexkit/plugin-synthetic-paper")
            #expect(decoded[0].platforms == ["macos", "windows", "linux"])
            #expect(decoded[0].authMethod == "oauth")

            CatalogURLStub.install([CatalogURLStub.Reply(
                url: "https://catalog.cortexkit.io/v1/connectors/snapshot", body: body)])
            let state = await CatalogDirectoryReader(client: CatalogURLStub.client()).refresh()
            #expect(state == .loaded(decoded))
            #expect(CatalogURLStub.sent().map(\.url)
                    == ["https://catalog.cortexkit.io/v1/connectors/snapshot"])
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }

    @Test("only active listed entries survive")
    func entryEligibility() throws {
        let entries: [[String: Any]] = [
            directoryEntry(id: "shown", status: "active", state: "listed"),
            directoryEntry(id: "deleted", status: "deleted", state: "listed"),
            directoryEntry(id: "unlisted", status: "active", state: "unlisted"),
            directoryEntry(id: "unknown", status: "future-status", state: "listed"),
            ["id": "missing-status", "state": "listed"],
        ]
        let decoded = try CatalogDirectoryDecoder.decode(catalogData([
            "entries": entries, "next_cursor": "not-a-request",
        ]))
        #expect(decoded.map(\.id) == ["shown"])
        #expect(decoded[0].authMethod == "none")
        #expect(decoded[0].name == "Directory shown")
    }

    @Test("optional directory fields tolerate malformed values")
    func malformedOptionalFields() throws {
        var entry = directoryEntry(id: "shown", status: "active", state: "listed")
        entry["name"] = 42
        entry["connect"] = ["auth": ["method": 9], "platforms": ["macos", false]]
        let decoded = try CatalogDirectoryDecoder.decode(catalogData(["entries": [entry]]))
        #expect(decoded.count == 1)
        #expect(decoded[0].name == nil)
        #expect(decoded[0].authMethod == nil)
        #expect(decoded[0].platforms == nil)
    }

    @Test("a refused snapshot gives the failed directory state")
    func refusedSnapshot() async throws {
        try await withCatalogNetwork {
            let fixture = try CatalogFixtures.object("connectors-directory-vectors-v1.1", "replies.json")
            let body = try CatalogFixtures.body(fixture, key: "not_found")
            CatalogURLStub.install([CatalogURLStub.Reply(
                url: "https://catalog.cortexkit.io/v1/connectors/snapshot", status: 404, body: body)])
            let state = await CatalogDirectoryReader(client: CatalogURLStub.client()).refresh()
            #expect(state == .failed)
            #expect(CatalogURLStub.sent().count == 1)
        }
    }

    @Test("malformed and entries-less snapshots fail without entries")
    func malformedSnapshots() async {
        await withCatalogNetwork {
            let bodies = [
                Data("not-json".utf8),
                catalogData(["next_cursor": "ignored"]),
                catalogData(["entries": "not-an-array"]),
            ]
            for body in bodies {
                CatalogURLStub.install([CatalogURLStub.Reply(
                    url: "https://catalog.cortexkit.io/v1/connectors/snapshot", body: body)])
                let state = await CatalogDirectoryReader(client: CatalogURLStub.client()).refresh()
                #expect(state == .failed)
                #expect(CatalogURLStub.sent().count == 1)
            }
        }
    }

    @Test("same-origin, icon and cross-origin redirects have zero follow-up requests")
    func redirectsAreRefused() async {
        await withCatalogNetwork {
            let snapshotURL = "https://catalog.cortexkit.io/v1/connectors/snapshot"
            let redirects = [
                (CatalogURLStub.browseURL(cursor: nil), snapshotURL),
                (snapshotURL, "https://catalog.cortexkit.io/v1/connectors/icons/test-icon"),
                (snapshotURL, "https://example.com/v1/connectors/snapshot"),
            ]
            for (source, target) in redirects {
                CatalogURLStub.install([
                    CatalogURLStub.Reply(url: source, status: 302, headers: ["Location": target], body: Data()),
                    CatalogURLStub.Reply(url: target, body: catalogData(["entries": []])),
                ])
                let client = CatalogURLStub.client()
                if source == snapshotURL {
                    #expect(await CatalogDirectoryReader(client: client).refresh() == .failed)
                } else {
                    let result = await client.answer(to: "/v1/browse?limit=50", within: .seconds(30))
                    if case let .answer(status, _) = result { #expect(status == 302) }
                    else { Issue.record("The original redirect status did not reach the caller") }
                }
                #expect(CatalogURLStub.sent().map(\.url) == [source])
                #expect(CatalogURLStub.unscriptedRequestCount() == 0)
                #expect(CatalogURLStub.forbiddenRequestCount() == 0)
            }
        }
    }

    /// Without the Catalog delegate, the test protocol must let URLSession
    /// follow a redirect. Otherwise a single request would prove nothing.
    @Test func theStubActuallyFollowsRedirectsByDefault() async throws {
        try await withCatalogNetwork {
            let source = CatalogURLStub.browseURL(cursor: nil)
            let target = "https://catalog.cortexkit.io/v1/connectors/snapshot"
            CatalogURLStub.install([
                .init(url: source, status: 302, headers: ["Location": target], body: Data(), isFollowed: true),
                .init(url: target, body: Data("followed".utf8)),
            ])
            let session = URLSession(configuration: CatalogURLStub.configuration())
            defer { session.invalidateAndCancel() }
            let (body, _) = try await session.data(from: #require(URL(string: source)))
            #expect(body == Data("followed".utf8))
            #expect(CatalogURLStub.sent().map(\.url) == [source, target])
        }
    }

    @Test("reset discards loaded entries and returns to off")
    func resetEndsDirectory() async {
        await withCatalogNetwork {
            CatalogURLStub.install([CatalogURLStub.Reply(
                url: "https://catalog.cortexkit.io/v1/connectors/snapshot",
                body: catalogData(["entries": [directoryEntry(
                    id: "shown", status: "active", state: "listed")], "next_cursor": "ignored"]))])
            let reader = CatalogDirectoryReader(client: CatalogURLStub.client())
            #expect(await reader.refresh() != .off)
            await reader.reset()
            #expect(await reader.state == .off)
            #expect(CatalogURLStub.sent().count == 1)
        }
    }
}

private func directoryEntry(id: String, status: String, state: String) -> [String: Any] {
    [
        "id": id,
        "status": status,
        "state": state,
        "name": "Directory \(id)",
        "category": "documents",
        "connect": [
            "auth": ["method": "none"],
            "platforms": ["macos", "windows", "linux"],
            "url": "https://must-not-be-requested.example/mcp",
        ],
        "icon": ["url": "https://must-not-be-requested.example/icon.png"],
        "links": ["homepage": "https://must-not-be-requested.example/"],
    ]
}
