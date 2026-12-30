import CryptoKit
import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite("Agent project information")
struct AgentProjectInformationTests {
    private static let root = TestFolders.fixtures.appendingPathComponent("project-information-v1")

    private struct Sample: Decodable {
        let agentId: String
        let details: AgentDetailsPage
        let fleet: AgentFleetCoreRow
        let watch: AgentFleetCoreRow
    }

    private static func sample(_ name: String) throws -> Sample {
        try JSONDecoder().decode(Sample.self, from: Data(contentsOf: root.appendingPathComponent(name + ".json")))
    }

    private static func joined(_ sample: Sample, identityProject: [String: Any]? = nil) throws -> AgentFleetRow {
        var identity: [String: Any] = [
            "agentId": sample.agentId, "displayName": "Sample agent", "tag": "sample", "labels": [], "role": "head",
        ]
        identity["project"] = identityProject
        var cache = AgentFleetJoinCache()
        let snapshot = try cache.update(
            identity: .success(JSONSerialization.data(withJSONObject: [
                "incarnation": "projects", "generation": 1, "token": "identity-1", "unchanged": false, "agents": [identity],
            ])),
            residence: .success(JSONEncoder().encode(CoreReply(agents: [sample.fleet]))))
        return try #require(snapshot.rows.first)
    }

    private struct CoreReply: Encodable {
        let token = "core-1"
        let unchanged = false
        let agents: [AgentFleetCoreRow]
    }

    @Test func replayTaggedRowsThroughDetailsFleetAndWatchDecoders() throws {
        let github = ProjectInformation.Repository(host: "github.com", owner: "example-org", name: "example-project")
        let cases: [(String, ProjectInformation?)] = [
            ("github", .init(id: "pj-github", name: "example-project", roots: ["/projects/z-home"], repository: github)),
            ("subgroup", .init(id: "pj-subgroup", name: "Subgroup project", roots: ["/projects/gitlab"],
                repository: .init(host: "gitlab.example.com", owner: "group/subgroup", name: "project"))),
            ("no-remote", .init(id: "pj-no-remote", name: "Local project", roots: ["/projects/no-remote"])),
            ("multi-root", .init(id: "pj-multi-root", name: "Multi-root project",
                roots: ["/projects/a-other", "/projects/z-home"], repository: github)),
            ("workspace", nil),
            ("id-only", .init(id: "pj-id-only")),
        ]
        for (name, expected) in cases {
            let sample = try Self.sample(name)
            #expect(sample.details.project == expected, "details: \(name)")
            #expect(sample.fleet.project?.information == expected, "fleet: \(name)")
            #expect(sample.watch.project?.information == expected, "watch: \(name)")
            let row = try Self.joined(sample)
            #expect(row.projectInformation == expected, "join: \(name)")
            let restored = try JSONDecoder().decode(AgentFleetRow.self, from: JSONEncoder().encode(row))
            #expect(restored.projectInformation == expected, "cache: \(name)")
        }
    }

    @Test func sameIDMergesMembersAndDifferentIDReplacesWholeProject() throws {
        let github = try Self.sample("github")
        let same = try Self.joined(github, identityProject: [
            "id": "pj-github", "name": "Old name", "canonicalRoot": "/identity/root",
            "roots": ["/old/root"], "future": true,
            "repository": ["host": "github.com", "owner": "old", "name": "old"],
        ])
        #expect(same.project?.name == "example-project")
        #expect(same.project?.canonicalRoot == "/identity/root")
        #expect(same.projectInformation == github.details.project)

        let idOnly = try Self.sample("id-only")
        let inherited = try Self.joined(idOnly, identityProject: [
            "id": "pj-id-only", "name": "Identity name", "canonicalRoot": "/identity/root",
        ])
        #expect(inherited.project?.name == "Identity name")
        #expect(inherited.project?.canonicalRoot == "/identity/root")
        let replaced = try Self.joined(idOnly, identityProject: [
            "id": "different-project", "name": "Wrong name", "canonicalRoot": "/wrong/root",
            "repository": ["host": "github.com", "owner": "wrong", "name": "wrong"],
        ])
        #expect(replaced.projectInformation == idOnly.details.project)
        #expect(replaced.project?.canonicalRoot == nil)
    }

    @Test func taggedSampleBytesAndInventoryMatch() throws {
        let manifest = try Data(contentsOf: Self.root.appendingPathComponent("SHA256SUMS"))
        #expect(Self.hash(manifest) == "28ae01f1e5721cf91d0c232fcc2d4f2f7d8a529c762a8d7dc888729fe7abe766")
        var listed = Set<String>()
        for line in String(decoding: manifest, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            let bytes = try Data(contentsOf: Self.root.appendingPathComponent(name))
            #expect(Self.hash(bytes) == String(parts[0]), "\(name)")
            #expect(listed.insert(name).inserted)
        }
        #expect(listed == Set(["github.json", "id-only.json", "multi-root.json", "no-remote.json", "subgroup.json", "workspace.json"]))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: Self.root.path))
            == listed.union(["README.md", "SHA256SUMS"]))
    }

    @Test func projectRequiresIDAndIgnoresUnknownMembers() throws {
        let decoder = JSONDecoder()
        let json = #"{"id":"project-1","future":{"format":2},"repository":{"host":"gitlab.example","owner":"group/team","name":"engine","future":true}}"#
        let project = try decoder.decode(ProjectInformation.self, from: Data(json.utf8))
        #expect(project.id == "project-1")
        #expect(project.name == nil)
        #expect(project.roots == nil)
        #expect(project.repository == .init(host: "gitlab.example", owner: "group/team", name: "engine"))
        #expect(throws: DecodingError.self) {
            try decoder.decode(ProjectInformation.self, from: Data(#"{"name":"missing-id"}"#.utf8))
        }
    }

    @MainActor private static func directory() throws -> AgentCreatureDirectory {
        let directory = AgentCreatureDirectory()
        directory.update([
            .init(agentID: "agent_project_00", name: "Agent", harness: "broca", session: "ses_project_00",
                creature: nil, projectInformation: try sample("github").details.project),
            .init(agentID: "other", name: "Other", harness: "broca", session: "ses_other",
                creature: nil, projectInformation: try sample("subgroup").details.project),
        ])
        return directory
    }

    @MainActor @Test func chatChoosesTheConversationAgent() async throws {
        let directory = try Self.directory()
        let screen = withIsolatedChatStores {
            ConversationScreenController(label: "Agent", session: "ses_project_00",
                client: LinkComputer(), harness: "broca",
                levelWiring: .fixture(), referenceDirectory: directory)
        }
        #expect(screen.referenceProject == (try Self.sample("github").details.project))
        #expect(screen.referenceProject != directory.projectsByAgentID["other"])
        #expect(screen.chat.linkScope.projectInformation == screen.referenceProject)
        directory.update([])
        #expect(screen.referenceProject == nil)
        #expect(await WatchTestSupport.eventually { screen.chat.linkScope.projectInformation == nil })
    }

    @MainActor @Test func askChoosesTheAskingAgentRatherThanItsSurroundings() throws {
        let directory = try Self.directory()
        let ask = try JSONDecoder().decode(AskRequest.self, from: Data(
            #"{"requestID":"ask-project","question":"Ship PR #12?","askerAgentID":"agent_project_00","askerSessionID":"ses_other","askedAt":1}"#.utf8))
        var screen = AskDetailView(model: AskListViewModel(client: LinkComputer()), ask: ask)
        screen.referenceDirectory = directory
        #expect(screen.referenceProject == (try Self.sample("github").details.project))
        var legacy = ask
        legacy.askerAgentID = nil
        var legacyScreen = AskDetailView(model: AskListViewModel(client: LinkComputer()), ask: legacy)
        legacyScreen.referenceDirectory = directory
        #expect(legacyScreen.referenceProject == (try Self.sample("subgroup").details.project))
    }

    @MainActor @Test func noticeChoosesItsSenderAndSystemGetsNoProject() throws {
        let directory = try Self.directory()
        // A sender can stop running while its notices remain on the phone.
        directory.update([], projects: ["ada": try #require(Self.sample("github").details.project)])
        let notice = try NoticeTestData.row()
        let model = AttentionModel()
        var card = NoticeCard(row: .init(id: .init(computer: "fixture", noticeID: notice.id), notice: notice),
            model: model, now: .now)
        card.referenceDirectory = directory
        #expect(card.referenceProject == (try Self.sample("github").details.project))
        let system = try NoticeTestData.row(system: true)
        var systemCard = NoticeCard(row: .init(id: .init(computer: "fixture", noticeID: system.id), notice: system),
            model: model, now: .now)
        systemCard.referenceDirectory = directory
        #expect(systemCard.referenceProject == nil)
    }

    @MainActor @Test func boardChoosesItsOwningAgent() throws {
        let row = try Self.joined(Self.sample("github"))
        let source = AgentPageSource(row: row, client: LinkComputer())
        #expect(source.linkScope.projectInformation == row.projectInformation)
        #expect(source.linkScope.projectInformation != (try Self.sample("subgroup").details.project))
        source.update(row: row, needsYou: nil, creature: nil, client: LinkComputer())
        #expect(source.linkScope.projectInformation == row.projectInformation)
    }

    @MainActor @Test func roomChoosesThePostAuthorAndPersonGetsNoProject() throws {
        let directory = try Self.directory()
        let model = RoomsViewModel(client: LinkComputer(), creatures: directory)
        let view = RoomTranscriptController(model: model, roomId: "room", clearance: RoomComposerClearance())
        let author = EventAuthor(kind: "member", harness: "broca", sessionId: "ses_project_00")
        #expect(view.referenceProject(author: author, isPerson: false) == (try Self.sample("github").details.project))
        let other = EventAuthor(kind: "member", harness: "broca", sessionId: "ses_other")
        #expect(view.referenceProject(author: other, isPerson: false) == (try Self.sample("subgroup").details.project))
        #expect(view.referenceProject(author: author, isPerson: true) == nil)
        #expect(view.referenceProject(author: .init(kind: "system", harness: nil, sessionId: nil), isPerson: false) == nil)
    }

    @MainActor @Test func fleetProjectProducesARealReplyLink() throws {
        let row = try Self.joined(Self.sample("github"))
        let message = AgentTranscriptMessage(ordinal: 0, role: "assistant", messageID: "project-reply",
            text: "Review PR #12.", blockSummaries: [], createdAtMs: 1)
        let scope = ChatLinkScope(client: LinkComputer())
        scope.projectInformation = row.projectInformation
        let height = TranscriptRowView.height(entry: .turn(message), width: 393, project: row.projectInformation)
        let view = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 393, height: height))
        view.render(entry: .turn(message), linkScope: scope) { _ in }
        view.layoutIfNeeded()
        let targets = Self.textViews(in: view).flatMap { ChatLinks.targets(in: $0.attributedText) }
        #expect(targets.contains(.web(try #require(URL(string: "https://github.com/example-org/example-project/issues/12")))))
        #expect(message.text == "Review PR #12.")
    }

    @MainActor private static func textViews(in view: UIView) -> [SelectableMarkdownTextView] {
        (view as? SelectableMarkdownTextView).map { [$0] } ?? view.subviews.flatMap { textViews(in: $0) }
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
