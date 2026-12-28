import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// How tools want their calls drawn, kept for all chats.
@MainActor struct ToolDesignCopiesTests {
    private static func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("designs.json")
    }

    private static func view(revision: Int64, row: String) throws -> ToolDisplayView {
        try #require(ToolDisplayView.decode(["templateRevision": revision, "row": row]))
    }

    /// The records belong to the calls of one chat, which brings them itself.
    @Test func aDesignOutlivesTheAppAndARecordDoesNot() async throws {
        let file = Self.file()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var shown = try ToolRowSamples.cache()
        shown.records["ck_ls"] = #"{"kept":true}"#
        ToolDesignCopies(file: file).keep(shown)
        #expect(await ChatScreenSupport.eventually { FileManager.default.fileExists(atPath: file.path) })
        let reopened = ToolDesignCopies(file: file)
        #expect(reopened.held == ToolDisplayCache(views: shown.views, templates: shown.templates))
        #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains("ck_ls"))
        reopened.clear()
        #expect(reopened.held == ToolDisplayCache())
        #expect(ToolDesignCopies(file: file).held == ToolDisplayCache())
    }

    @Test func onlyANewerDesignReplacesAKeptOne() throws {
        let copies = ToolDesignCopies(file: Self.file())
        copies.keep(ToolDisplayCache(views: ["pin": try Self.view(revision: 2, row: "second")]))
        copies.keep(ToolDisplayCache(views: ["pin": try Self.view(revision: 1, row: "first")]))
        #expect(copies.held.views["pin"]?.row == "second")
        copies.keep(ToolDisplayCache(views: ["pin": try Self.view(revision: 3, row: "third")]))
        #expect(copies.held.views["pin"]?.row == "third")
        copies.clear()
    }

    /// A chat opens with its kept rows before the computer answers, and draws
    /// them with what another chat has learned.
    @Test func whatOneChatLearnsIsThereWhenAnotherOpens() async throws {
        let copies = ToolDesignCopies(file: Self.file())
        let call = try #require(ToolRowSamples.message().toolCalls.first)
        let pin = try #require(call.schemaPin)
        let client = ToolDisplayFake()
        let first = ToolDisplayStore(client: client, harness: "opencode", session: "first", designs: copies)
        first.updateShownCalls([call], freshDraw: true)
        first.setOnScreen(true)
        defer { first.setOnScreen(false) }
        try #require(first.view(for: pin) == nil)
        try await client.enqueue("02-views", for: .displayViews)
        try await client.enqueue("04-template", for: .displayTemplate)
        await first.refresh()

        let silent = ToolDisplayFake()
        let second = ToolDisplayStore(client: silent, harness: "opencode", session: "second", designs: copies)
        let digest = try #require(second.view(for: pin)?.row)
        #expect(second.admittedTemplate(for: digest) != nil)
        #expect(await silent.requests.isEmpty)
        copies.clear()
    }

    @Test func theDesignsUsedLongestAgoMakeRoom() throws {
        let copies = ToolDesignCopies(file: Self.file())
        let start = Date(timeIntervalSince1970: 1_797_940_800)
        let old = try Self.view(revision: 1, row: "sha256:old")
        copies.keep(ToolDisplayCache(views: ["old": old], templates: ["sha256:old": "{}"]), now: start)
        let view = try Self.view(revision: 1, row: "sha256:new")
        let many = Dictionary(uniqueKeysWithValues: (0..<ToolDesignCopies.mostViews).map { ("new-\($0)", view) })
        copies.keep(ToolDisplayCache(views: many, templates: ["sha256:new": "{}"]), now: start.addingTimeInterval(60))
        let held = copies.held
        #expect(held.views["old"] == nil && held.templates["sha256:old"] == nil)
        #expect(!held.views.isEmpty && held.views.count < ToolDesignCopies.mostViews)
        #expect(held.templates == ["sha256:new": "{}"])
        copies.clear()
    }

    @Test func aFileThatCannotBeReadIsForgotten() throws {
        let file = Self.file()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unreadable".utf8).write(to: file)
        #expect(ToolDesignCopies(file: file).held == ToolDisplayCache())
    }
}
