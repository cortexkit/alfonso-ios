import Foundation
import Testing
@testable import AlfonsoTestSupport
@testable import SignedKit

struct AllComputersTests {
    private let fixtures = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/all_computers")

    private func recording() throws -> Data {
        try Data(contentsOf: fixtures.appendingPathComponent("replies.json"))
    }

    @Test func recordedReplyDecodesAndMatchesTheLivePages() throws {
        let expected = try Bridge.decoder().decode(AllComputers.Pages.self, from: recording())
        let core = try AllComputers()
        let computers: [AllComputers.Computer] = [
            .init(id: "willow", name: "Willow", main: false, reach: .off(sinceMs: 1_798_737_600_000)),
            .init(id: "oak-server", name: "Oak server", main: false, reach: .connected),
            .init(id: "birch", name: "Birch", main: false, reach: .connected),
        ]
        for computer in computers {
            let file = fixtures.appendingPathComponent("ck-computer-v1/invented-\(computer.id).json")
            let body = try String(contentsOf: file, encoding: .utf8)
            let reading = try core.answer(id: computer.id, body: "{\"computer\":\(body)}")
            #expect(reading.isReadable)
            #expect(reading.readAtMs != nil)
        }
        let notes = try core.notes(body: #"""
        {"notes":{"part":"subc","to":"0.25.80","changelog":{"earlier_missing":true,"entries":[
          {"version":"0.25.80","published_at":"2026-12-29T14:00:00Z","notes":"### New\n\n- One"},
          {"version":"0.25.79","notes":"Old.","truncated":true}
        ]}}}
        """#)
        #expect(notes.isReadable && notes.part == "core")
        let page = try core.pages(languages: ["en"], computers: computers, notesRefused: [:])
        #expect(page == expected)
        #expect(page.updates.computers.map(\.id) == ["willow", "oak-server", "birch"])
        let willow = try #require(page.computers["willow"])
        #expect(willow.parts.line?.pieces.contains(.time(at: 1_798_737_600_000, form: .moment)) == true)
        let trouble = try #require(page.computers["birch"]?.parts.groups.first?.rows.first)
        #expect(trouble.needsAttention && trouble.quotes == ["The backup disk can’t be reached."])
        #expect(!String(reflecting: trouble).contains("backup disk"))
        #expect(!String(reflecting: computers).contains("Oak server"))
        let release = try #require(page.updates.parts.first?.notes)
        #expect(release.versions.last?.isCut == true)
        #expect(release.versions.first?.text == "### New\n\n- One")
    }

    @Test func unknownToneKeepsItsSentenceAndTheRestOfThePage() throws {
        let data = try recording()
        let expected = try Bridge.decoder().decode(AllComputers.Pages.self, from: data)
        var wire = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var computers = try #require(wire["computers"] as? [String: Any])
        var birch = try #require(computers["birch"] as? [String: Any])
        var brief = try #require(birch["brief"] as? [String: Any])
        brief["tone"] = "future_tone"
        birch["brief"] = brief
        computers["birch"] = birch
        wire["computers"] = computers
        let changed = try Bridge.decoder().decode(AllComputers.Pages.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(changed.computers["birch"]?.brief?.tone == .other("future_tone"))
        #expect(changed.computers["birch"]?.brief?.says == expected.computers["birch"]?.brief?.says)
        #expect(changed.computers["birch"]?.parts == expected.computers["birch"]?.parts)
        #expect(changed.row == expected.row)
        #expect(changed.updates == expected.updates)
    }
}
