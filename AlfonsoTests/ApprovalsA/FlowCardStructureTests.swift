import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct FlowCardStructureTests {
    @Test(arguments: ["update", "install"])
    func productionWatchNoticeRefreshKeepsEveryStructuredRow(_ variant: String) async throws {
        let computer = FlowCardStructureWatchClient(try FlowCardStructureSamples.bytes("\(variant)-phone-list"))
        let watch = ScriptedWatch()
        await computer.setWatch(watch)
        let store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        await store.refresh()
        #expect(store.pending.isEmpty)
        let task = Task { await store.runWatches() }
        let opened = await WatchTestSupport.eventually { await computer.opened }
        #expect(opened)
        await computer.publish()
        watch.send(.notice(try FlowCardStructureSamples.bytes("\(variant)-phone-watch")))
        let refreshed = await WatchTestSupport.eventually { !store.pending.isEmpty }
        #expect(refreshed)
        task.cancel()
        await task.value
        let record = try #require(store.pending.first)
        FlowCardStructureSamples.expectContent(record, variant: variant)
        #expect(await computer.listReads == 2)
        #expect(watch.readerStopped)
    }

    @Test func checksumPinnedCorpusHasExactCoverage() throws {
        let directory = FlowCardStructureSamples.directory
        let manifest = try Data(contentsOf: directory.appendingPathComponent("SHA256SUMS"))
        func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        #expect(digest(manifest) == "060018b9ff8870a448a52033c024a0d64cd848371fecc9057e0d48f9b219c31a")
        var names = Set<String>()
        for line in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            names.insert(name)
            #expect(digest(try Data(contentsOf: directory.appendingPathComponent(name))) == String(parts[0]))
        }
        #expect(names.count == 15)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) == names.union(["SHA256SUMS"]))
    }

    @Test(arguments: ["update", "install"])
    func productionGetAndListKeepEveryStructuredRow(_ variant: String) async throws {
        let getClient = FlowCardStructureReplayClient(try FlowCardStructureSamples.bytes("\(variant)-phone-get"))
        let get = try #require(try await getClient.elicitation(id: "el_1"))
        let listClient = FlowCardStructureReplayClient(try FlowCardStructureSamples.bytes("\(variant)-phone-list"))
        let page = try #require(try await listClient.pendingConsents().page)
        #expect(page.unreadable.isEmpty)
        #expect(page.records.count == 1)
        let list = try #require(page.records.first)
        for record in [get, list] { FlowCardStructureSamples.expectContent(record, variant: variant) }
        #expect(get.facts == list.facts)
        #expect(get.facts.map(\.label) == ["Code hash", "Package", "Version", "Instances per agent", "Instance lifetime", "Runs as"])
        #expect(get.package?.script != nil)
        #expect(list.package?.script == nil)
        #expect(list.package?.manifestJSON == nil)
    }

    @Test func absentAndMalformedMembersKeepTheLegacyCardUnchanged() throws {
        var object = try FlowCardStructureSamples.object()
        object.removeValue(forKey: "warnings")
        object.removeValue(forKey: "comparison")
        let legacy = try ElicitationRecord(wire: object)
        #expect(!legacy.hasStructuredSections)
        #expect(legacy.changes?.text.contains("Only modules that publish") == true)
        #expect(legacy.explanation != nil)
        object["warnings"] = ["Valid warning", NSNull()]
        object["comparison"] = ["against": "version 2", "rows": [["label": "Runs", "change": "changed"]]]
        object["capabilities"] = ["rows": [["label": "Runs", "value": "Daily", "unknown": true]]]
        #expect(try ElicitationRecord(wire: object) == legacy)
    }

    @Test func legacyLayoutAndAllProducerFactsRemainAvailable() throws {
        let root = TestFolders.repository
        let card = try String(contentsOf: root.appendingPathComponent("Alfonso/Approvals/ApprovalPageView.swift"), encoding: .utf8)
        let blocks = try #require(card.range(of: "private func whatBlocks")?.lowerBound)
        let end = try #require(card.range(of: "func labeledBlock")?.lowerBound)
        let details = String(card[blocks..<end])
        let markers = ["if let changes = what.changes", "if let explanation = what.explanation",
                       "if let preview = what.preview", "if let trial = what.dryRun", "if let source = what.source", "foldedFacts(what.facts)"]
        let positions = try markers.map { try #require(details.range(of: $0)?.lowerBound) }
        #expect(positions == positions.sorted())
        let safety = try #require(card.range(of: "blocks += whatBlocks(what, words, isOver:")?.lowerBound)
        let answers = try #require(card.range(of: "?? answerBlocks(page, words)")?.lowerBound)
        #expect(safety < answers)
        #expect(card.contains("facts.map { (draw($0.label), draw($0.value)) }"))
        #expect(card.contains("if let target, let kind = what?.target?.kind"))
        #expect(!card.contains("manifestJSON"), "The phone must not invent an explanation from a manifest")
    }

    @Test(arguments: ["consent", "flow_decision", "secret_use", "config_plan", "future_kind"])
    func otherKindsIgnoreStructuredMembers(_ kind: String) throws {
        var object = try FlowCardStructureSamples.object()
        object["kind"] = kind
        #expect(try !ElicitationRecord(wire: object).hasStructuredSections)
    }

    @Test func flowInstallAlsoReadsStructuredContent() throws {
        var object = try FlowCardStructureSamples.object()
        object["kind"] = "flow_install"
        FlowCardStructureSamples.expectContent(try ElicitationRecord(wire: object), variant: "update")
    }

    @Test func voiceOverDescribesChangesInsteadOfSpeakingMarkers() {
        #expect(FlowCardStructureSamples.comparison.rows.map(\.accessibilityLabel) == [
            "Runs: was Every 15 minutes, now When the chosen module reports new findings, and every 6 hours",
            "Can read: removed Health findings of prefrontal, striatum, basal, synapse, broca and aft",
            "Can read: added Health findings and events of the chosen module",
            "Can be set up for: was prefrontal, striatum, basal, synapse, broca, aft, now synapse",
            "Script: New version. Source shows it."
        ])
    }

    @Test func rowParagraphsPreserveLiteralWordsAndOnlyStrikeOldChangedText() {
        for row in FlowCardStructureSamples.comparison.rows {
            let value = ElicitationComparisonRow(row: row).value
            let words = value.string
            func strike(at index: Int) -> Int? { value.attribute(.strikethroughStyle, at: index, effectiveRange: nil) as? Int }
            switch row.change {
            case "changed":
                #expect(words == [row.before, row.after].compactMap { $0 }.joined(separator: " "))
                if let before = row.before {
                    #expect(words.hasPrefix(before))
                    #expect((0..<before.utf16.count).allSatisfy { strike(at: $0) == NSUnderlineStyle.single.rawValue })
                    #expect((before.utf16.count..<value.length).allSatisfy { strike(at: $0) == nil })
                } else { #expect((0..<value.length).allSatisfy { strike(at: $0) == nil }) }
            case "added": #expect(words == "+ \(row.after ?? "")")
            case "removed":
                #expect(words == "− \(row.before ?? "")")
                #expect((0..<value.length).allSatisfy { strike(at: $0) == nil })
            default: Issue.record("Unexpected known sample change")
            }
        }
        let literal = "**bold** <b>text</b> [link](https://example.test)\n café "
        let row = ElicitationComparison.Row(label: "Scope", change: "future_kind", before: literal, after: "More")
        let value = ElicitationComparisonRow(row: row).value
        #expect(value.string == literal + " More")
        #expect(row.accessibilityLabel == "Scope: \(literal), More")
        #expect((0..<value.length).allSatisfy {
            value.attribute(.strikethroughStyle, at: $0, effectiveRange: nil) == nil
                && value.attribute(.link, at: $0, effectiveRange: nil) == nil
        })
    }
}

private actor FlowCardStructureWatchClient: ManagementClient {
    let listEnvelope: Data
    private var watch: ScriptedWatch?
    private var published = false
    private(set) var opened = false
    private(set) var listReads = 0

    init(_ listEnvelope: Data) { self.listEnvelope = listEnvelope }
    func setWatch(_ watch: ScriptedWatch) { self.watch = watch }
    func publish() { published = true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == "consent.list_pending" else { throw URLError(.unsupportedURL) }
        listReads += 1
        if published { return try FedManagementClient.decodeReply(body: listEnvelope, method: method) }
        return ConsentFixture.data(["records": [], "revision": "before-structured-card"])
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        #expect(method == "consent.watch_pending")
        opened = true
        return try #require(watch)
    }
}
