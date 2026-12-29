import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A computer that gives one recorded answer to a search.
private actor RecordedSearch: ManagementClient {
    let answer: Data
    private(set) var asked: [Data] = []

    init(answer: Data) { self.answer = answer }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        asked.append(try ChatSearchSamples.canonical(params))
        let object = try #require(JSONSerialization.jsonObject(with: answer) as? [String: Any])
        // A refusal is thrown by the connection before any reader sees it.
        let body = object["error"] ?? object["result"].map { ["result": $0] } ?? ["result": object]
        return try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: body), method: method)
    }
}

@MainActor
struct ChatHistorySearchTests {
@Test func pinnedSamplesMatchEveryChecksum() throws {
        let digests = [
            "mc-app-read-samples-v2": "255b24df243c38370ec6f845fa9946a035b28c75f901bcf9a9117c3d7f78fb82",
        ]
        for (directory, digest) in digests {
            let sums = try ChatSearchSamples.data("\(directory)/SHA256SUMS")
            #expect(MagicContextSamples.sha256(sums) == digest)
            for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
                let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                let path = String(fields[1]).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "*", with: "")
                #expect(try MagicContextSamples.sha256(ChatSearchSamples.data("\(directory)/\(path)")) == String(fields[0]))
            }
        }
    }

    /// Magic Context's own recording of a search in one chat: what the phone
    /// asks, what it reads, and what it shows for each refusal.
    @Test(arguments: [
        ("search-hits", 3, ChatHistorySearch.State.ready), ("search-markdown", 1, .ready), ("search-page-1", 50, .ready),
        ("search-empty", 0, .ready), ("fed-phone-search-hits", 3, .ready),
        // The database isn't open for a moment: the page offers to try again.
        ("search-store-unavailable", 0, .failed),
        ("search-session-not-found", 0, .unavailable), ("fed-phone-search-session-not-found", 0, .unavailable),
    ])
    func aRecordedSearchReadsAsItWasMeant(name: String, hits: Int, state: ChatHistorySearch.State) async throws {
        let url = ChatSearchSamples.folder.deletingLastPathComponent()
            .appendingPathComponent("mc-app-read-samples-v42/\(name).json")
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let request = try #require(sample["request"] as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        let chat = try #require((params["scope"] as? [String: Any])?["session"] as? [String: String])
        let computer = RecordedSearch(answer: try JSONSerialization.data(withJSONObject: #require(sample["response"])))
        let search = ChatHistorySearch(client: computer, runner: try #require(chat["runner"]), harness: try #require(chat["harness"]),
                                       session: try #require(chat["session"]), availability: ChatSearchAvailability())
        await search.search(try #require(params["query"] as? String))
        #expect(search.state == state)
        #expect(search.hits.count == hits)
        #expect(search.hits.allSatisfy { $0.highlightRanges.count == $0.matchRanges.count && !$0.matchRanges.isEmpty })
        #expect((search.nextCursor != nil) == (name == "search-page-1"))
        #expect(try await computer.asked == [ChatSearchSamples.canonical(params)])
    }

@Test func searchRequestBytesMatchAllPublishedSamples() throws {
        for name in ["hits", "no-hits", "project-lanes-unavailable"] {
            let sample = try ChatSearchSamples.object("mc-app-read-samples-v2/context.search/\(name).json")
            let request = try #require(sample["request"] as? [String: Any])
            let params = try #require(request["params"] as? [String: Any])
            let query = try #require(params["query"] as? String)
            let built = MagicContextReads.searchParams(query: query, runner: "pi", harness: "pi", session: "s", sources: params["sources"] as? [String])
            #expect(try ChatSearchSamples.canonical(built) == ChatSearchSamples.canonical(params))
            let wire = try FedManagementClient.wireParams(built, harness: "ck-app", sessionID: "phone",
                                                          callerDirectory: "/ambient", method: FedOperation.contextSearch.rawValue).jsonData()
            #expect(try ChatSearchSamples.canonical(JSONSerialization.jsonObject(with: wire)) == ChatSearchSamples.canonical(params))
        }
        #expect(FedManagementClient.identityFreeOperations.contains(FedOperation.contextSearch.rawValue))
        #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.contextSearch.rawValue))
        #expect(FedManagementClient.moduleOverrides[FedOperation.contextSearch.rawValue] == "magic-context")
    }

@Test func wrappedSearchPayloadsUseRealTransportThenDecoder() throws {
        for name in ["hits", "no-hits", "project-lanes-unavailable"] {
            let reply = try MagicContextReads.search(ChatSearchSamples.reply("context.search/\(name).json"))
            if name == "hits" {
                #expect(reply.hits.map(\.messageID) == ["m2", "m1", "m3"])
                #expect(reply.hits.first?.highlightRanges.count == 1)
                #expect(reply.hits.last?.author(agentName: "Alfonso") == "You")
            } else { #expect(reply.hits.count == (name == "no-hits" ? 0 : 3)) }
            #expect(reply.nextCursor == nil)
        }
    }

@Test func wrappedExistingReadsUseRealTransportThenDecoder() throws {
        for name in ["provider", "estimate", "unmanaged"] {
            let reply = try MagicContextReads.tokenBreakdown(ChatSearchSamples.reply("session_data.read/token-breakdown-\(name).json"))
            #expect(reply.row?.isManaged == (name != "unmanaged"))
            #expect(reply.row?.contextWindow != nil || name == "unmanaged")
        }
        for name in ["cache-why-views", "cache-why-views-missing"] {
            let reply = try MagicContextReads.cacheWhy(MagicContextV10Samples.reply("\(name).json", method: .contextCacheWhy))
            #expect(reply.state == "ready")
            #expect(reply.decisions.count == (name == "cache-why-views" ? 7 : 0))
        }
        let sample = try ChatSearchSamples.object("mc-app-read-samples-v2/session_data.read/token-breakdown-mode3-unavailable.json")
        let refusal = try #require(sample["refusal"])
        do {
            _ = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["error": refusal]), method: FedOperation.sessionDataRead.rawValue)
            Issue.record("refusal was accepted")
        } catch { #expect(error.managementCode == "app_op_unavailable") }
    }

@Test func visibilityRequiresTwoKnownPositiveAnswers() {
        for offered: Bool? in [nil, false, true] {
            for managed: Bool? in [nil, false, true] {
                #expect(ChatSearchAvailability.isVisible(offered: offered, managed: managed) == (offered == true && managed == true))
            }
        }
    }

@Test func eligibilityReusesTheBreakdownReadOncePerOpening() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.reply(try ChatSearchSamples.reply("session_data.read/token-breakdown-provider.json"))])
        let availability = ChatSearchAvailability()
        await availability.read(client: client, runner: "pi", harness: "pi", session: "s")
        await availability.read(client: client, runner: "pi", harness: "pi", session: "s")
        #expect(availability.isVisible)
        #expect(client.calls(.sessionDataRead).count == 1)
        let unknown = ChatSearchAvailability()
        await unknown.read(client: MagicContextFakeClient(), runner: "pi", harness: "pi", session: "s")
        #expect(!unknown.isVisible)
    }

@Test func highlightsRespectUTF8AndCharacterBoundaries() {
        let hit = ChatHistorySearchTestsHelpers.hit(snippet: "é 🐈 needle", ranges: [[0, 2], [3, 7], [8, 14], [1, 2], [3, 4], [-1, 2], [8, 99], [5], [8, 8]])
        #expect(hit.highlightRanges.map { String(hit.snippet[$0]) } == ["é", "🐈", "needle"])
        let combining = ChatHistorySearchTestsHelpers.hit(snippet: "e\u{301} ok", ranges: [[0, 1], [0, 3]])
        #expect(combining.highlightRanges.map { String(combining.snippet[$0]) } == ["e\u{301}"])
    }

@Test func matchesUseSemiboldTextOnAQuietNeutralTint() {
        let text = ChatSearchResultRow.highlighted(ChatHistorySearchTestsHelpers.hit(snippet: "a needle here", ranges: [[2, 8]]))
        var ranges: [NSRange] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let color = value as? UIColor {
                ranges.append(range)
                for style in [UIUserInterfaceStyle.light, .dark] {
                    let traits = UITraitCollection(userInterfaceStyle: style)
                    #expect(color.resolvedColor(with: traits) == AgentPagePalette.UIColors.ink.resolvedColor(with: traits).withAlphaComponent(0.10))
                }
            }
        }
        #expect(ranges == [NSRange(location: 2, length: 6)])
        #expect(text.attribute(.font, at: 2, effectiveRange: nil) as? UIFont == PaperText.font(.body, category: .large, weight: .semibold))
    }

    /// A stored part of the chat is damaged. The search goes on without it, and says so on every page.
    @Test(arguments: [("hits", 1, false), ("no-hits", 0, false), ("page-1", 50, true), ("page-2", 1, false)])
    func aSearchThatCanNotReachSomeMessagesSaysSo(name: String, hits: Int, hasMore: Bool) async throws {
        let url = TestFolders.fixtures.appendingPathComponent("mc-app-read-search-messages-lost-v1-pretag/\(name).json")
        let sample = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let params = try #require((sample["request"] as? [String: Any])?["params"] as? [String: Any])
        let chat = try #require((params["scope"] as? [String: Any])?["session"] as? [String: String])
        let computer = RecordedSearch(answer: try JSONSerialization.data(withJSONObject: #require(sample["response"])))
        let search = ChatHistorySearch(client: computer, runner: try #require(chat["runner"]), harness: try #require(chat["harness"]),
                                       session: try #require(chat["session"]), availability: ChatSearchAvailability())
        await search.search(try #require(params["query"] as? String))
        #expect(search.state == .ready && search.hits.count == hits && (search.nextCursor != nil) == hasMore)
        #expect(search.gap?.isEmpty == false)
        await search.search("")
        #expect(search.gap == nil)
    }

@Test func pagingCarriesOpaqueCursorAndDeduplicatesByMessageID() async throws {
        let client = MagicContextFakeClient()
        var page = try ChatSearchSamples.object("mc-app-read-samples-v2/context.search/hits.json")["response"] as! [String: Any]
        page["next_cursor"] = "opaque_cursor"
        let first = try JSONSerialization.data(withJSONObject: page)
        page["next_cursor"] = NSNull()
        let second = try JSONSerialization.data(withJSONObject: page)
        client.script(.contextSearch, [.reply(first), .reply(second)])
        let search = ChatHistorySearch(client: client, runner: "pi", harness: "pi", session: "s", availability: ChatSearchAvailability())
        await search.search("needle")
        #expect(search.hits.count == 3)
        await search.more()
        #expect(search.hits.count == 3)
        #expect(search.nextCursor == nil)
        #expect(client.calls(.contextSearch)[1].params["cursor"] as? String == "opaque_cursor")
        #expect(try ChatSearchSamples.canonical(client.calls(.contextSearch)[1].params) == ChatSearchSamples.canonical([
            "query": "needle", "scope": ["session": ["runner": "pi", "harness": "pi", "session": "s"]],
            "sources": ["message"], "cursor": "opaque_cursor",
        ]))
    }

@Test func invalidCursorRestartsSearchOnceAndContinuesPaging() async throws {
        let client = MagicContextFakeClient()
        let method = FedOperation.contextSearch.rawValue
        let sample = try ChatSearchSamples.object("mc-app-read-samples-v2/context.search/hits.json")
        var page = try #require(sample["response"] as? [String: Any])
        let originalHits = try #require(page["hits"] as? [[String: Any]])
        func decodePage(_ page: [String: Any]) throws -> Data {
            try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["result": page]), method: method)
        }
        page["next_cursor"] = "old_cursor"
        let first = try decodePage(page)
        var newHit = try #require(originalHits.first)
        newHit["message_id"] = "new"
        page["hits"] = [originalHits[0], newHit]
        page["next_cursor"] = "new_cursor"
        let restarted = try decodePage(page)
        page["hits"] = [originalHits[1]]
        page["next_cursor"] = NSNull()
        let last = try decodePage(page)
        let refusal: any Error
        do {
            _ = try FedManagementClient.decodeReply(body: Data(#"{"error":{"code":"cursor_invalid","message":"bad cursor"}}"#.utf8), method: method)
            Issue.record("invalid cursor was accepted")
            return
        } catch { refusal = error }
        #expect(refusal.managementCode == "cursor_invalid")
        client.script(.contextSearch, [.reply(first), .refusal(refusal), .reply(restarted), .reply(last)])
        let search = ChatHistorySearch(client: client, runner: "pi", harness: "pi", session: "s", availability: ChatSearchAvailability())
        await search.search("needle")
        await search.more()
        #expect(search.state == .ready)
        #expect(search.hits.map(\.messageID) == ["m2", "m1", "m3", "new"])
        #expect(search.nextCursor == "new_cursor")
        let calls = client.calls(.contextSearch)
        try #require(calls.count == 3)
        #expect(calls[1].params["cursor"] as? String == "old_cursor")
        #expect(try ChatSearchSamples.canonical(calls[2].params) == ChatSearchSamples.canonical(calls[0].params))
        await search.more()
        #expect(client.calls(.contextSearch).last?.params["cursor"] as? String == "new_cursor")
        #expect(search.hits.count == 4 && search.nextCursor == nil)

        client.script(.contextSearch, [.reply(first), .refusal(refusal), .refusal(refusal)])
        let bounded = ChatHistorySearch(client: client, runner: "pi", harness: "pi", session: "s", availability: ChatSearchAvailability())
        let before = client.calls(.contextSearch).count
        await bounded.search("needle")
        await bounded.more()
        #expect(bounded.state == .failed)
        #expect(bounded.hits.count == 3)
        #expect(client.calls(.contextSearch).count == before + 3)
    }

@Test func notFoundHidesWithoutShowingAnErrorAndOtherFailuresRetry() async throws {
        let client = MagicContextFakeClient()
        let availability = ChatSearchAvailability()
        client.script(.sessionDataRead, [.reply(try ChatSearchSamples.reply("session_data.read/token-breakdown-provider.json"))])
        await availability.read(client: client, runner: "pi", harness: "pi", session: "s")
        let search = ChatHistorySearch(client: client, runner: "pi", harness: "pi", session: "s", availability: availability)
        client.script(.contextSearch, [.refusal(ManagementCallError(message: "arbitrary prose", code: "session_not_found"))])
        await search.search("needle")
        #expect(!availability.isVisible)
        #expect(search.state == .unavailable)
        client.script(.contextSearch, [.refusal(ManagementCallError(message: "session_not_found in prose, not code")),
                                       .reply(try ChatSearchSamples.reply("context.search/no-hits.json"))])
        await search.search("new query")
        #expect(search.state == .failed)
        await search.retry()
        #expect(search.state == .ready)
    }

@Test func foreignRunnerCannotEnterThisChatsResults() async throws {
        let client = MagicContextFakeClient()
        let hit = ChatHistorySearchTestsHelpers.hit(snippet: "needle", ranges: [[0, 6]])
        let response: [String: Any] = ["hits": [["session": ["runner": "other-runner", "harness": "pi", "session": "s"],
                                                "message_id": hit.messageID!, "snippet": hit.snippet,
                                                "source": "message", "match_ranges": [[0, 6]]]]]
        client.script(.contextSearch, [.reply(try JSONSerialization.data(withJSONObject: response))])
        let search = ChatHistorySearch(client: client, runner: "pi", harness: "pi", session: "s", availability: ChatSearchAvailability())
        await search.search("needle")
        #expect(search.hits.isEmpty)
    }

@Test func thalamusHitsMustMatchTheSentRunnerAndTheHarness() async throws {
        let client = MagicContextFakeClient()
        let hits = [
            ("right", "thalamus-harness", "opencode2"),
            ("harness-as-runner", "opencode2", "opencode2"),
            ("foreign-harness", "thalamus-harness", "pi"),
        ].map { id, runner, harness in
            ["session": ["runner": runner, "harness": harness, "session": "s"],
             "message_id": id, "snippet": "needle", "source": "message", "match_ranges": [[0, 6]]] as [String: Any]
        }
        client.script(.contextSearch, [.reply(try JSONSerialization.data(withJSONObject: ["hits": hits]))])
        let search = ChatHistorySearch(client: client, runner: "thalamus-harness", harness: "opencode2", session: "s",
                                       availability: ChatSearchAvailability())
        await search.search("needle")
        #expect(search.state == .ready)
        #expect(search.hits.map(\.messageID) == ["right"])
        let scope = try #require(client.calls(.contextSearch).first?.params["scope"] as? [String: Any])
        #expect(scope["session"] as? [String: String] == ["runner": "thalamus-harness", "harness": "opencode2", "session": "s"])
    }

    /// A question, work, and two passages of one answer with a call in between.
    private static let conversation: [ChatListSample] = [
        .person("Can you find the trigger?", message: 1), .call("read", message: 2), .thinking("Checking the path.", message: 3),
        named(.passage("It isn't in the script.", message: 4), "answer"), .call("grep", message: 5),
        named(.passage("It's in the settings.", message: 6), "answer"), .passage(" \n ", message: 7),
        .say("I've changed it.", message: 8), .chat(isWorking: false),
    ]

    private static func named(_ sample: ChatListSample, _ message: String) -> ChatListSample {
        var sample = sample
        sample.raw["message"] = message
        return sample
    }

private func reader(_ computer: ChatListComputer, for message: String?) -> ChatSearchAnchorReader {
        ChatSearchAnchorReader(client: computer, harness: "pi", session: "chat", messageID: message)
    }

private func words(_ reader: ChatSearchAnchorReader) -> [String] { reader.rows.map(\.message.text) }

@Test func aFoundMessageStandsAmongWhatWasSaidAroundIt() async throws {
        let computer = ChatListComputer(Self.conversation)
        let reader = reader(computer, for: "answer")
        await reader.around()
        #expect(!reader.failed && !reader.loading)
        #expect(words(reader) == ["Can you find the trigger?", "It isn't in the script.", "It's in the settings.", "I've changed it."])
        #expect(Set(reader.rows.map(\.id)).count == 4, "one message can say several things, and each is a row")
        #expect(reader.foundRow == reader.rows[1].id)
        #expect(!reader.hasBefore && !reader.hasAfter)
        let asked = try #require(computer.calls.last?.members)
        #expect(asked["around"] == "answer" && asked["view"] == "full" && asked["harness"] == "pi" && asked["session"] == "chat")
    }

@Test func aLongChatIsReadOnInBothDirections() async throws {
        let computer = ChatListComputer((1...20).map { .passage("Line \($0)", message: $0) } + [.chat(isWorking: false)], atOnce: 4)
        let reader = reader(computer, for: "m10")
        await reader.around()
        #expect(words(reader) == (8...11).map { "Line \($0)" } && reader.hasBefore && reader.hasAfter)
        await reader.before()
        #expect(words(reader) == (4...11).map { "Line \($0)" })
        await reader.after()
        #expect(words(reader) == (4...15).map { "Line \($0)" })
        for _ in 0..<2 { await reader.after(); await reader.before() }
        #expect(words(reader) == (1...20).map { "Line \($0)" } && !reader.hasBefore && !reader.hasAfter)
        let reads = computer.calls.count
        await reader.before()
        await reader.after()
        #expect(computer.calls.count == reads, "nothing is above the first message or below the last")
    }

    /// Somebody who asks for earlier messages sees some, not a button that
    /// seems to do nothing.
    @Test func aStretchOfNothingButWorkIsReadThrough() async throws {
        let work = (2...12).map { ChatListSample.call("read", message: $0) }
        let computer = ChatListComputer([.passage("Before the work", message: 1)] + work
            + [.passage("The hit", message: 13), .chat(isWorking: false)], atOnce: 4)
        let reader = reader(computer, for: "m13")
        await reader.around()
        #expect(words(reader) == ["The hit"] && reader.hasBefore)
        await reader.before()
        #expect(words(reader) == ["Before the work", "The hit"] && !reader.hasBefore)
    }

@Test func aMessageThatCannotBeReadCanBeTriedAgain() async throws {
        let computer = ChatListComputer(Self.conversation)
        let gone = reader(computer, for: "unknown")
        await gone.around()
        #expect(gone.failed && gone.rows.isEmpty, "another message never stands in for the one that was found")

        computer.refuse("runner_unavailable")
        let refused = reader(computer, for: "answer")
        await refused.around()
        #expect(refused.failed && refused.rows.isEmpty)
        computer.refuse(nil)
        await refused.retry()
        #expect(!refused.failed && refused.foundRow != nil)
    }

    /// Positions in the list count only as long as its `log` keeps its name.
    @Test func aRewrittenHistoryStartsAgainAtTheNewestMessages() async throws {
        let computer = ChatListComputer((1...20).map { .passage("Line \($0)", message: $0) } + [.chat(isWorking: false)], atOnce: 4)
        let reader = reader(computer, for: "m10")
        await reader.around()
        try #require(reader.hasAfter)
        computer.startNewLog([.passage("New history", message: 1), .chat(isWorking: false)])
        await reader.after()
        #expect(words(reader) == ["New history"] && !reader.failed)
        #expect(reader.messageID == nil && reader.foundRow == nil && !reader.hasBefore && !reader.hasAfter)
    }
}

extension ChatHistorySearchTests {
    @Test func v10ManagedBreakdownEnablesSearchAndMatchingHitsSurvive() async throws {
        let client = MagicContextFakeClient()
        client.script(.sessionDataRead, [.reply(try MagicContextV10Samples.reply("token-breakdown.json", method: .sessionDataRead))])
        let searchReply = try MagicContextV10Samples.reply("search.json", method: .contextSearch)
        client.script(.contextSearch, [.reply(searchReply)])
        let availability = ChatSearchAvailability()
        await availability.read(client: client, runner: "thalamus-harness", harness: "opencode2", session: "s")
        #expect(availability.managed == true)
        #expect(availability.isVisible)
        let eligibility = try #require(client.calls(.sessionDataRead).first)
        #expect(try NSDictionary(dictionary: eligibility.params) == MagicContextV10Samples.params("token-breakdown.json"))

        let search = ChatHistorySearch(client: client, runner: "thalamus-harness", harness: "opencode2", session: "s",
                                       availability: availability)
        await search.search("needle")
        #expect(search.state == .ready)
        #expect(search.hits.count == 50)
        #expect(search.hits.map(\.messageID) == (1...50).map { "m\($0)" })
        #expect(search.hits.allSatisfy { $0.session == .init(runner: "thalamus-harness", harness: "opencode2", session: "s") })
        let first = try #require(client.calls(.contextSearch).first)
        #expect(try NSDictionary(dictionary: first.params) == MagicContextV10Samples.params("search.json"))
        let cursor = try #require(search.nextCursor)
        #expect(try cursor == MagicContextReads.search(searchReply).nextCursor)

        await search.more()
        let next = try #require(client.calls(.contextSearch).last)
        var expected = try #require(MagicContextV10Samples.params("search.json") as? [String: Any])
        expected["cursor"] = cursor
        #expect(NSDictionary(dictionary: next.params) == NSDictionary(dictionary: expected))
        #expect(search.hits.count == 50, "replaying the same page must not duplicate its hits")
        #expect(search.nextCursor == nil, "a repeated cursor must not loop")
    }
}
