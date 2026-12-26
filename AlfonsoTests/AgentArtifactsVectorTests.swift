import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// Held replies for the two reads behind an agent's Artifacts tab:
/// `review.list` by agent and `artifact.list_for_user`.
///
/// Each reply is decoded through the live client's own path:
/// `FedManagementClient.decodeReply` and then the app's request functions.
@MainActor
struct AgentArtifactsVectorTests {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    /// The fields the live client adds to every call (`wireParams`), which
    /// prefrontal drops before reading an artifact request.
    static let ambientKeys: Set<String> = ["harness", "session", "sessionId", "callerDirectory"]

    static let reviewListDigests = [
        "README.md": "878e5f6eef1dc7c857efc317c13e1ab3e086ccda501fc7229a846d8ca7b9a091",
        "SHA256SUMS": "2a2d74487154d34b1fa86088ddfdac2fb6d003c9062ec34b8f1382d17199b2a2",
        "cursor-filter-refusal.json": "2fe657dac91a33b554055b556e4151299ab237c5d8494b8496968530ccd4a201",
        "diff-row.json": "9287c7586962afb17baa5f0b806196fa10dd5c55b9973634c537fb782c1c00f5",
        "file-row.json": "54e54acef2c77f4189273d9bf88f316feb79ab7c5b953078b03145dcf6e35897",
        "first-page.json": "697452605d89e5243724fc7ccc5ecdc1402d20644a4ee60c634cd96734ab738d",
        "second-page.json": "bcf5a8e7e1dcb02a74db99546b4e8e8c5298f5b4ec5d59c49c29d090baad497b",
    ]

    static let artifactsListDigests = [
        "README.md": "3393e552886e37934cebaacf7e9584ee3a09cacf4c146cbfc35da0a6b6046fcf",
        "SHA256SUMS": "14e505f4cf2eda0d097eb7c5201e5ada3af7101805b534cea4fba082b123ddff",
        "bundle-entry-alone.json": "fbc74c1f98d45204e251abfd48ceb0d96274ec555719d10cb360f2472388162c",
        "bundle-siblings-collected.json": "4bdc5f445be2637ff902b5a19df53d827fbcf5c30fb501dd71a1f87af62d95f6",
        "list-collapsed-first-page.json": "a810ba6831ba00d6fce7590b7264f806a42c4ca7c1c42faa72abb487f72bd399",
        "list-default.json": "94bce42917963e2f7dec9fbc47f4b43ea9c3a95102b1ad551332242730352467",
        "list-include-all.json": "890c6659575998853ba4d11e1d83860cb2575250416d25584914ee53931d6cfc",
        "list-next-page.json": "6fece14d0d65f4dbf1e78fd86c737d1353856c097181169d0cf9f47413e35949",
        "refused-entry-not-html.json": "a32a0f4ec0ac6dfe65379044196f53e55fe76053db6e7ca4f6007db2563c7926",
    ]

    static let contentListDigests = [
        "README.md": "ba98e5aec884ccb7dd80705898b4c431e62a6b370fded6dce87117ba159febba",
        "SHA256SUMS": "0dded284dd0927913a2a14f76e362f1e0328b380f416bd00136b0d0e95930827",
        "artifact-agent-filter.json": "9f3ceac7312da2c58de0e172feff8e48c61e9a1d80f73d10d2480fa0fccfb244",
        "artifact-empty.json": "c9fbf1200a5f817a322f02869f02dd097c92b87fc079811f167a9856d7f29d24",
        "artifact-first-page.json": "90cc23ef9a330e18ff96ca17789a8b43773a41e8869c95f323f89444c1327680",
        "artifact-next-page.json": "7e086d4988109cbd6035716fc550c7835d1139c9adfcde340393a2c15556fe99",
        "artifact-project-filter.json": "28779239f183036761951dc381df6636fcdc54480800f5fc8d899357ab7761d8",
        "artifact-refused-agent.json": "668ab22417a7d9120510b21a90c75eade16931d5961078bfd001b4586970ccf6",
        "artifact-workspace-filter.json": "0af5899e44af857d7872efbf288f08f33b4459a975da46f5481fa64ec3c1bcb3",
        "review-agent-filter.json": "9c404cabd2837effa5c75650565ba80bf0b7e7c403a422b75a9fe7cc0a3854f4",
        "review-empty.json": "0b37f78369c78219eacc047a94ae08bbef36b39fab522d562c0988ffe3140e71",
        "review-first-page.json": "65094d4b5bea693bd6653aac55b0542b559a9691bc947c0c99c983bf0760c0af",
        "review-next-page.json": "fa5fd255d9659b49815f69d03fb141a527b24c66aaae55459f576a5b53f58fa2",
        "review-project-filter.json": "fbce926bb1dec7299532451eda4530943bb949eb8df668e6618aa17ffc2a1555",
        "review-refused-agent.json": "c5e7da129244c5f6a1632bff46228e585a4a46bb78f0537464dcbb25e2d6cc0e",
        "review-workspace-filter.json": "ccf2028d1fbbc67572fce379893a6d287bfb664646ab0158f5602dd901c7f0fd",
    ]

    static func digests(of set: String) -> [String: String] {
        switch set {
        case "review-list-v1": reviewListDigests
        case "artifacts-list-v1": artifactsListDigests
        default: contentListDigests
        }
    }

    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func object(_ set: String, _ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: fixtures.appendingPathComponent("\(set)/\(name).json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func params(_ sample: [String: Any]) throws -> [String: Any] {
        let request = try #require(sample["request"] as? [String: Any])
        return request["params"] as? [String: Any] ?? [:]
    }

    /// A `review.list` sample's reply or error, as the transport hands it
    /// to `decodeReply`: inside its `result` or `error` envelope.
    static func reviewBody(_ name: String) throws -> Data {
        let sample = try object("review-list-v1", name)
        let envelope: [String: Any] = sample["reply"].map { ["result": $0] } ?? ["error": sample["error"] as Any]
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    /// An `artifact.list_for_user` sample's served reply, as the transport
    /// hands it to `decodeReply`: a `result` or `error` envelope.
    static func listBody(_ set: String, _ name: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: try #require(try object(set, name)["reply"]))
    }

    /// A list sample's reply after the live client's reply decoding.
    static func listPage(_ set: String, _ name: String) throws -> AgentArtifactPage {
        try JSONDecoder().decode(AgentArtifactPage.self, from: FedManagementClient.decodeReply(
            body: try listBody(set, name), method: FedOperation.artifactListForUser.rawValue))
    }

    // MARK: Provenance

    @Test(arguments: ["review-list-v1", "artifacts-list-v1", "content-list-for-user-v1"])
    func everySampleMatchesItsPinnedDigestAndManifest(set: String) throws {
        let digests = Self.digests(of: set)
        let folder = Self.fixtures.appendingPathComponent(set)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == Set(digests.keys),
                "\(set) holds a file that isn't pinned, or lacks one that is")
        for (name, expected) in digests {
            let data = try Data(contentsOf: folder.appendingPathComponent(name))
            #expect(Self.hex(data) == expected, "\(set)/\(name) changed")
        }
        let manifest = try String(contentsOf: folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        var listed: Set<String> = []
        for line in manifest.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            #expect(fields.count == 2)
            let name = String(try #require(fields.last))
            listed.insert(name)
            #expect(digests[name] == String(fields[0]), "\(set)/\(name) doesn't match SHA256SUMS")
        }
        // Every sample is listed; some producers also list their README.
        #expect(listed.subtracting(["README.md"]) == Set(digests.keys).subtracting(["README.md", "SHA256SUMS"]))
    }

    // MARK: review.list

    /// The first page and its continuation decode, and the app's requests
    /// carry the sample's agent, limit and cursor. The samples also filter
    /// by `open`, which the tab never sends: it lists every review.
    @Test func reviewPagesDecodeAndContinueWithTheReturnedCursor() async throws {
        let client = SampleComputer([try Self.reviewBody("first-page"), try Self.reviewBody("second-page")])
        let firstParams = try Self.params(try Self.object("review-list-v1", "first-page"))
        let agent = try #require(firstParams["agent"] as? String)
        let first = try await client.reviewListPage(agent: agent, limit: 1)
        #expect(first.reviews.map(\.id) == ["rv_documents_newer"])
        #expect(first.reviews[0].title == "plan.md")
        #expect(first.reviews[0].openNotes == 1 && first.reviews[0].notes == 1)
        #expect(first.reviews[0].lastAgentReplyAtMs == nil)
        let cursor = try #require(first.nextCursor)

        let second = try await client.reviewListPage(agent: agent, limit: 1, cursor: cursor)
        #expect(second.reviews.map(\.id) == ["rv_documents_file"])
        #expect(second.reviews[0].agentReplies == 1)
        #expect(second.reviews[0].lastAgentReplyAtMs == .milliseconds(1_700_000_000_002))
        #expect(second.nextCursor == nil)

        let secondParams = try Self.params(try Self.object("review-list-v1", "second-page"))
        let requests = await client.requests
        #expect(requests.map(\.method) == [FedOperation.reviewList.rawValue, FedOperation.reviewList.rawValue])
        var expectedFirst = firstParams
        expectedFirst["open"] = nil
        var expectedSecond = secondParams
        expectedSecond["open"] = nil
        #expect(NSDictionary(dictionary: requests[0].params) == NSDictionary(dictionary: expectedFirst))
        #expect(NSDictionary(dictionary: requests[1].params) == NSDictionary(dictionary: expectedSecond))
        #expect(requests[1].params["cursor"] as? String == secondParams["cursor"] as? String)
    }

    @Test func fileAndDiffRowsBecomeArtifactRows() throws {
        let file = try JSONDecoder().decode(ReviewListPage.self, from: FedManagementClient.decodeReply(
            body: try Self.reviewBody("file-row"), method: FedOperation.reviewList.rawValue))
        let diff = try JSONDecoder().decode(ReviewListPage.self, from: FedManagementClient.decodeReply(
            body: try Self.reviewBody("diff-row"), method: FedOperation.reviewList.rawValue))
        let replied = try #require(file.reviews.first { $0.id == "rv_documents_file" })
        let fileRow = AgentArtifactMerge.row(for: replied, artifact: nil, lastOpenedAtMs: nil)
        #expect(fileRow.title == "plan.md")
        #expect(fileRow.kind == .markdown)
        #expect(fileRow.detail == "1 open note")
        #expect(fileRow.opening == .file(path: "/documents/plan.md"))
        #expect(fileRow.hasNewReply, "an agent reply in a review never opened here isn't new")
        #expect(fileRow.activity == Date(timeIntervalSince1970: 1_700_000_000.002))

        let diffRow = AgentArtifactMerge.row(for: try #require(diff.reviews.first), artifact: nil, lastOpenedAtMs: nil)
        #expect(diffRow.title == "repository ed8aa69..1a202a3")
        #expect(diffRow.kind == .codeChange)
        #expect(diffRow.opening == .diffReview(reviewID: "rv_documents_diff"))
        #expect(!diffRow.hasNewReply)
    }

    @Test func aCursorUnderAnotherFilterIsRefusedAsStale() throws {
        do {
            _ = try FedManagementClient.decodeReply(
                body: try Self.reviewBody("cursor-filter-refusal"), method: FedOperation.reviewList.rawValue)
            Issue.record("the refusal decoded as a page")
        } catch {
            #expect(error.managementCode == "invalid_cursor")
            #expect(AgentArtifactsModel.isStaleCursor(error))
            #expect(!AgentArtifactsModel.isUnsupported(error))
        }
    }

    // MARK: artifact.list_for_user

    /// The default list one row at a time: the first page is the collapsed
    /// row, two copies of one file on two asks, and the second page, read
    /// with the first page's cursor, is the published file. Both decode
    /// through the live client's path, and the app's requests carry the
    /// samples' `limit` and `cursor` with the tab's agent filter added.
    @Test func theCollapsedListPagesDecodeAndContinueWithTheirCursor() async throws {
        let set = "artifacts-list-v1"
        let firstParams = try Self.params(try Self.object(set, "list-collapsed-first-page"))
        let secondParams = try Self.params(try Self.object(set, "list-next-page"))
        let client = SampleComputer([
            try Self.listBody(set, "list-collapsed-first-page"), try Self.listBody(set, "list-next-page"),
        ])
        let limit = try #require(firstParams["limit"] as? Int)

        let first = try await client.artifactListPage(agentID: "<owner-agent>", limit: limit)
        let row = try #require(first.items.first)
        #expect(first.items.count == 1)
        #expect(row.artifactId == "art_00000000000000a3")
        #expect(row.title == "report.html")
        #expect(row.kind == "file" && row.mime == "text/html" && row.sealed == true)
        #expect(row.byteCount == 10 && row.createdAt == 3000)
        #expect(row.ownerAgentId == "<owner-agent>")
        #expect(row.originKind == .askAttachment)
        #expect(row.copies == [
            AgentArtifactCopy(artifactId: "art_00000000000000a3", askId: "<ask:second>"),
            AgentArtifactCopy(artifactId: "art_00000000000000a2", askId: "<ask:first>"),
        ])
        let cursor = try #require(first.nextCursor)
        #expect(cursor == secondParams["cursor"] as? String)

        let second = try await client.artifactListPage(agentID: "<owner-agent>", limit: limit, cursor: cursor)
        #expect(second.items.map(\.artifactId) == ["art_00000000000000a1"])
        #expect(second.items.first?.originKind == .published)
        #expect(second.items.first?.copies == [AgentArtifactCopy(artifactId: "art_00000000000000a1")])
        #expect(second.nextCursor == nil, "the last page carries no cursor")

        let requests = await client.requests
        let method = FedOperation.artifactListForUser.rawValue
        #expect(requests.map(\.method) == [method, method])
        var expectedFirst = firstParams
        expectedFirst["agentId"] = "<owner-agent>"
        var expectedSecond = secondParams
        expectedSecond["agentId"] = "<owner-agent>"
        #expect(NSDictionary(dictionary: requests[0].params) == NSDictionary(dictionary: expectedFirst))
        #expect(NSDictionary(dictionary: requests[1].params) == NSDictionary(dictionary: expectedSecond))
        let defaultList = requests.allSatisfy { $0.params["include"] == nil }
        #expect(defaultList, "the tab asks for the default list")
    }

    /// The agent filter goes out under the sample's own key, `agentId`, with
    /// the same value; prefrontal answers with that agent's rows only.
    @Test func theAgentFilterIsTheSamplesKey() async throws {
        let set = "content-list-for-user-v1"
        let sampleParams = try Self.params(try Self.object(set, "artifact-agent-filter"))
        let agent = try #require(sampleParams["agentId"] as? String)
        let client = SampleComputer([try Self.listBody(set, "artifact-agent-filter")])
        let page = try await client.artifactListPage(agentID: agent, limit: AgentArtifactsModel.pageSize)
        #expect(page.items.map(\.artifactId) == ["art_0000000000000002"])
        let onlyTheAgent = page.items.allSatisfy { $0.ownerAgentId == agent }
        #expect(onlyTheAgent)
        let sent = try #require(await client.requests.first)
        var expected = sampleParams
        expected["limit"] = AgentArtifactsModel.pageSize
        #expect(NSDictionary(dictionary: sent.params) == NSDictionary(dictionary: expected))

        // What the live client puts on the wire: exactly those keys.
        // Prefrontal refuses any other key with `invalid_request`, so the
        // phone's identity fields stay off, on the first page and the next.
        for cursor in [nil, "cur_next"] as [String?] {
            var built: [String: any Sendable] = ["agentId": agent, "limit": AgentArtifactsModel.pageSize]
            if let cursor { built["cursor"] = cursor }
            let wire = try FedManagementClient.wireParams(
                built, harness: "opencode", sessionID: "ses_phone", callerDirectory: "/",
                method: FedOperation.artifactListForUser.rawValue)
            let onWire = try #require(try JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: Any])
            #expect(Set(onWire.keys) == Set(built.keys))
            #expect(onWire["agentId"] as? String == agent)
            #expect(onWire["limit"] as? Int == AgentArtifactsModel.pageSize)
        }
    }

    /// Every origin decodes, as a string kept as sent, and one this build
    /// doesn't know counts as published.
    @Test func everyOriginDecodesAndAnUnknownOneIsPublished() throws {
        let page = try Self.listPage("artifacts-list-v1", "list-include-all")
        #expect(page.items.map(\.originKind) == [.pageBundle, .bundleMember, .reviewSnapshot, .askAttachment, .published])
        #expect(page.items.map(\.origin) == ["page_bundle", "bundle_member", "review_snapshot", "ask_attachment", "published"])
        #expect(AgentArtifactOrigin("a_newer_origin") == .published)
        #expect(AgentArtifactOrigin(nil) == .published)
    }

    /// The default list shows each file once: the two copies on two asks
    /// are one row, and the phone filters and collapses nothing itself.
    @Test func theDefaultListIsOneRowPerFile() throws {
        let page = try Self.listPage("artifacts-list-v1", "list-default")
        let rows = AgentArtifactMerge.rows(reviews: [], artifacts: page.items, pendingAskIDs: [],
                                           lastOpenedAtMs: { _ in nil })
        #expect(rows.map(\.id) == ["artifact:art_00000000000000a3", "artifact:art_00000000000000a1"])
        #expect(rows.map(\.title) == ["report.html", "notes.html"])
        #expect(rows.map(\.detail) == ["HTML · 10 bytes", "HTML · 10 bytes"])
        let allPages = rows.allSatisfy { $0.opensAsPage }
        #expect(allPages, "both are sealed HTML files")
        #expect(rows.map(\.opening) == [
            .artifact(id: "art_00000000000000a3", askID: nil), .artifact(id: "art_00000000000000a1", askID: nil),
        ])
        // Every origin the phone is given is a row; it hides nothing itself.
        let all = try Self.listPage("artifacts-list-v1", "list-include-all")
        #expect(AgentArtifactMerge.rows(reviews: [], artifacts: all.items, pendingAskIDs: [],
                                        lastOpenedAtMs: { _ in nil }).count == all.items.count)
    }

    /// The refusal the samples show, an agent's route asking for the list,
    /// means this phone can't have the list, so the tab is unsupported.
    /// Decided by code, never by message.
    @Test func theListRefusalMakesTheTabUnsupported() throws {
        do {
            _ = try FedManagementClient.decodeReply(
                body: try Self.listBody("content-list-for-user-v1", "artifact-refused-agent"),
                method: FedOperation.artifactListForUser.rawValue)
            Issue.record("the refusal decoded as a page")
        } catch {
            #expect(error.managementCode == "operator_required")
            #expect(AgentArtifactsModel.isUnsupported(error))
        }
    }

    /// The sample's link artifact, as its row: a link, with its host, which
    /// opens as it always has rather than as a page.
    @Test func theSampleLinkArtifactShowsItsHost() throws {
        let page = try Self.listPage("content-list-for-user-v1", "artifact-agent-filter")
        let row = AgentArtifactMerge.row(for: try #require(page.items.first))
        #expect(row.kind == .link)
        #expect(row.detail == "example.com")
        #expect(row.title == "Document 2")
        #expect(row.opening == .artifact(id: "art_0000000000000002", askID: nil))
        #expect(!row.opensAsPage, "a link has no page")
        #expect(row.activity == Date(timeIntervalSince1970: 0.2))
    }
}

/// Answers each call with the next sample, through the live client's reply
/// decoding, and records each call.
actor SampleComputer: ManagementClient {
    struct Request: @unchecked Sendable {
        let method: String
        let params: [String: Any]
    }

    /// Reply bodies as the transport hands them over.
    private var replies: [Data]
    private(set) var requests: [Request] = []

    init(_ replies: [Data]) {
        self.replies = replies
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        requests.append(Request(method: method, params: params))
        guard !replies.isEmpty else { throw ManagementCallError(message: "no sample reply left") }
        return try FedManagementClient.decodeReply(body: replies.removeFirst(), method: method)
    }
}
