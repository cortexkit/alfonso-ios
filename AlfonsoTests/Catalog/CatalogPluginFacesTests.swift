import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor struct CatalogPluginFacesTests {
    private let hash = "f68d581ed440b1aae9ecccd7e7696c3d3157c81fae0e39e9eccd073af648c73e"
    private let first = "https://catalog.cortexkit.io/v1/browse?limit=50"
    private let cursor = "next+/page"

    @Test func aWholeRegistryWalkReadsNamesAndLogosAcrossPagesAndKeepsThemForTheNextLaunch() async throws {
        try await withCatalogNetwork { @MainActor in
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("faces-\(UUID()).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let more = first + "&cursor=next%2B%2Fpage"
            let linear = "@cortexkit/plugin-linear", notes = "@cortexkit/plugin-notes"
            let firstPage = catalogPage(rows: [try plugin(linear, title: "Linear", logo: true)], cursor: cursor)
            let secondPage = catalogPage(rows: [try plugin(notes, title: "Notes", logo: false),
                                                catalogRow(kind: "skill", name: "@cortexkit/skill-sample")])
            let pages = [CatalogURLStub.Reply(url: first, body: firstPage), .init(url: more, body: secondPage)]
            CatalogURLStub.install(pages + pages)
            let client = CatalogURLStub.client()
            var now = ContinuousClock.now
            let faces = CatalogPluginFaces(read: { await CatalogPluginFaces.found(at: client) }, file: file, now: { now })
            #expect(faces[linear] == nil && faces[nil] == nil)
            await faces.refresh()?.value
            #expect(faces[linear] == .init(title: "Linear", logo: hash))
            #expect(faces[notes] == .init(title: "Notes", logo: nil))
            #expect(faces.faces.count == 2)
            let sent = CatalogURLStub.sent().map(\.url)
            #expect(sent == [first, more])
            #expect(URLComponents(string: try #require(sent.last))?.queryItems?.first { $0.name == "cursor" }?.value == cursor)
            #expect(faces.refresh() == nil)
            now += CatalogPluginFaces.readGap
            await faces.refresh()?.value
            #expect(CatalogURLStub.sent().map(\.url) == [first, more, first, more])
            #expect(CatalogPluginFaces(read: nil, file: file, now: { now }).faces == faces.faces)
            #expect(CatalogURLStub.unscriptedRequestCount() == 0)
        }
    }

    @Test func anIncompleteRegistryWalkAddsItsFacesAndDoesNotRemoveThePreviousOnes() async throws {
        try await withCatalogNetwork { @MainActor in
            let linear = "@cortexkit/plugin-linear", notes = "@cortexkit/plugin-notes"
            let complete = catalogPage(rows: [try plugin(linear, title: "Linear", logo: true)])
            let partial = catalogPage(rows: [try plugin(notes, title: "Notes", logo: false)], cursor: cursor)
            let more = first + "&cursor=next%2B%2Fpage"
            CatalogURLStub.install([.init(url: first, body: complete), .init(url: first, body: partial),
                                    .init(url: more, status: 503, body: Data()), .init(url: first, body: partial),
                                    .init(url: more, body: catalogPage(rows: []))])
            let client = CatalogURLStub.client()
            var now = ContinuousClock.now
            let faces = CatalogPluginFaces(read: { await CatalogPluginFaces.found(at: client) }, file: nil, now: { now })
            await faces.refresh()?.value
            #expect(faces[linear]?.logo == hash && faces[notes] == nil)
            now += CatalogPluginFaces.readGap
            await faces.refresh()?.value
            #expect(faces[linear]?.logo == hash && faces[notes]?.title == "Notes")
            let retry = try #require(faces.refresh(), "A partial walk is not throttled")
            await retry.value
            #expect(faces[linear] == nil && faces[notes]?.title == "Notes")
        }
    }

    private func plugin(_ name: String, title: String, logo: Bool) throws -> [String: Any] {
        let fixture = try CatalogFixtures.object("catalog-browse-category-v1", "browse-icon.json")
        let body = try PretendCatalog.object(CatalogFixtures.body(fixture, key: "complete"))
        let rows = try #require(body["packages"] as? [[String: Any]])
        var row = rows[logo ? 0 : 1]
        row["kind"] = "plugin"
        row["name"] = name
        row["title"] = title
        return row
    }
}
