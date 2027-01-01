import CryptoKit
import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What the script writes into the folder, and what stands in it.
struct DemoWorldFolderTests {
    @Test func theFolderLoads() throws {
        let world = try StudioWorld.world()
        #expect(world.computers.map(\.name) == ["Studio"])
        #expect(try StudioWorld.fonsos().map(\.name) == ["Juniper", "Cedar", "Maple"])
    }

    /// A test in the simulator can't run the Python script again, so the script leaves the digests of the files
    /// and its own. A mismatch means that the script was changed and not run,
    /// or that somebody changed a file by hand.
    @Test func theFolderIsWhatTheScriptWrites() throws {
        let sums = try String(contentsOf: StudioWorld.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        var named: [String] = []
        for line in sums.split(separator: "\n") {
            let (sum, name) = (String(line.prefix(64)), String(line.dropFirst(66)))
            let data = try Data(contentsOf: StudioWorld.folder.appendingPathComponent(name))
            let its = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(its == sum, "\(name) isn't what demo-world/make-world.py writes. Run it again.")
            named.append(name)
        }
        #expect(named.contains("../make-world.py"))
        #expect(try StudioWorld.files() == (named.filter { $0 != "../make-world.py" } + ["README.md", "SHA256SUMS"]).sorted())
    }

    /// The words of the page that decided what the demo says. Each stands in
    /// the world exactly like this.
    private static let texts = [
        // The Fonsos
        "Juniper", "Cedar", "Maple", "Weekend trips", "Corner bakery", "Letters", "travel", "website", "mail",
        "Two hotels fit. One question about the train is open.",
        "Putting today's breads at the top of the front page.",
        "The email to Rosa is ready to go.",
        // Their boards
        "A weekend in Porto", "The trains are compared.", "Two hotels near the river fit the budget.",
        "The train back on Sunday is chosen.", "A page with the whole plan is ready to print.",
        "The bakery's new website", "The opening hours are on every page.", "The photos load fast on a phone.",
        "The phone number is large and can be tapped.", "The front page shows today's breads first.",
        "The order form for cakes works.", "The thank-you note to the painter is written.", "The email to Rosa is sent.",
        "Reminders", "The bins go out on Tuesday evening: reminder set.", "Two birthdays in the next month have a card.",
        // Juniper's chat
        "Can you plan a weekend in Porto for two? The weekend after next, by train from Lisbon, and nothing too early on Saturday.",
        "evening trains Lisbon to Porto", "late breakfast near the market in Porto",
        """
        Here's a plan that leaves Saturday morning free.

        | | Leaves | Arrives |
        |---|---|---|
        | Friday, there | 17:39 | 20:50 |
        | Sunday, back | 16:52 | 20:05 |
        | Sunday, back (later) | 19:52 | 23:05 |

        **Saturday:** a late breakfast near the market, then down to the river on foot. In the afternoon the boats go every half hour.

        **Sunday:** the gardens above the river are best before noon.

        Shall I look for a hotel, too?
        """,
        "Yes, please. Near the river, up to 140 a night.",
        """
        Two fit, and both have a free room for those nights:

        - **The one by the bridge:** 128 a night, breakfast included, small rooms, a view of the water.
        - **The one in the old street:** 112 a night, larger rooms, ten minutes on foot to the river.

        I'd take the first one for a short stay. Nothing is booked yet. One thing I need to know first, so I've asked you a question about the train back.
        """,
        "Shall I keep the later train on Sunday?", "It decides whether you have Sunday afternoon in Porto.",
        "The later train gets you home at 23:05. With the earlier one you leave Porto at 16:52 and are home by eight.",
        "Keep the later train", "Take the earlier one",
        "The later train it is. That gives you the whole Sunday afternoon, so I've moved the gardens to after lunch. The plan is ready when you want to print it.",
        "The earlier train, then. You're home by eight. I've put the gardens on Sunday morning, before you leave.",
        "Got it. I'll put that into the plan.",
        // Cedar's chat
        "The front page should show today's breads first. And please keep the phone number large, half of our customers only call.",
        "The phone number is large now, and a tap on it calls the bakery. Here's how the front page looks: [the new front page](",
        "The new front page", "555 0142", "Lovely! Can the breads change by themselves every morning?",
        "Yes. You write them on a list the evening before, and the page takes them from there at six. I'm building that now.",
        "Putting today's breads at the top", "Trying the page on a small screen",
        "Done: the page shows today's breads first. If the list is empty, it shows yesterday's with a note, so nobody sees an empty page. Next is the order form for cakes.",
        "Today's breads are on the front page. The order form for cakes is next.",
        // Maple's chat
        "Rosa needs to know where the key for Saturday is. It's with the neighbour on the second floor, from ten o'clock. Can you write to her?",
        "Of course. I've kept it short and friendly, and it waits for your yes. You can read the whole email before it goes.",
        "Send this email?", "rosa@example.com", "The key for Saturday", "Send", "Don't send",
        "Dear Rosa,\n\nthe key for Saturday is with our neighbour on the second floor. You can pick it up from ten o'clock. If nobody answers, ring twice: the bell is quiet.\n\nSee you soon!",
        "It's on its way. I'll remind you on Friday evening to tell the neighbour, too.",
        "Not sent. The text stays here in case you want to change something.",
        // What a new message gets
        "I'd love to, but this is a demo: I'm not really here. On your own computer I'd start looking now, and you'd see every step in this chat.",
        "This is only a demo, so I can't build it. With a computer of your own I'd start right away. You'd see each step here, and I'd show you the page before it goes online.",
        "That's a letter I'd gladly write, but this is a demo. On your own computer I'd write it now and ask you before anything is sent.",
        // True whether or not the question is answered, because an answer can't depend on that.
        "Still a demo, I'm afraid. But tap my name: my board shows how far the plan is.",
        "I'm only a picture of myself here. Have a look at my board: that's where you'd see how far the site is.",
        "In the demo I only know a few sentences, and this is one of them. The email to Rosa shows what I do.",
        "This is as far as the demo goes. \"Leave\" at the top takes you to the start, where you can add your own computer.",
        // The room
        "Opening weekend", "The front page is nearly done. Could somebody read the welcome text? It's two sentences.",
        "Read it. I'd leave out \"warmly\", and then it fits on one line on a phone.", "Agreed, take it out.", "It's out.",
        "Two guests come by train on Saturday. They're at the door at eleven at the earliest.",
        "Then I'll ask the neighbour to keep the key until noon.",
        "Noted. This is a demo, so I only pretend, but on your own computer all three of us would have read it now.",
        "Read. In the demo we can't do more than nod.",
        // The menu's pages
        "Morning note", "The photos load twice as fast now.",
    ]

    @Test func everyDecidedTextStandsInIt() throws {
        let all = try Self.words()
        for text in Self.texts {
            #expect(all.contains { $0.contains(text) }, "\(text)")
        }
    }

    @Test func nothingInItIsRealOrFromAComputer() throws {
        let never = [#"\bck "#, "/Users/", "localhost", "~/", #"(^|[\s"(])/[A-Za-z]+/"#, "(?i)ufuk", "(?i)ckios", "(?i)ckando",
                     "(?i)cortexkit", "(?i)github", "(?i)fixture", "(?i)synthetic", #"\b20[0-9]{2}-[0-9]{2}\b(?!-)"#,
                     #"\w@(?!example\.com)"#]
        for text in try Self.words() {
            for word in never {
                #expect(text.range(of: word, options: .regularExpression) == nil, "\(word) in \(text.prefix(200))")
            }
        }
    }

    /// Every text in the folder, by itself. The names of a page's files and
    /// of the replies aren't among them.
    private static func words() throws -> [String] {
        var words: [String] = []
        func look(_ value: Any) {
            switch value {
            case let text as String: words.append(text)
            case let list as [Any]: list.forEach(look)
            case let object as [String: Any]: object.values.forEach(look)
            default: break
            }
        }
        for name in try StudioWorld.files() where !["README.md", "SHA256SUMS", "index.json"].contains(name) {
            let data = try Data(contentsOf: StudioWorld.folder.appendingPathComponent(name))
            if name.hasSuffix(".json") {
                look(try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
            } else {
                words.append(String(decoding: data, as: UTF8.self))
            }
        }
        return words
    }
}

// MARK: - The app's readers

/// Every body of the world, in each state that the story can bring, goes
/// through the reader that the app has for its operation.
@MainActor
struct DemoWorldReaderTests {
    private struct Body: Hashable { let operation: String; let file: String; let isNotice: Bool }

    private struct Unread: Error { let why: String }

    /// Answers everything with the same body.
    private struct OneBody: ManagementClient {
        let body: Data
        func call(method: String, params: [String: any Sendable]) async throws -> Data { body }
    }

    @Test func theAppReadsEveryBody() async throws {
        let bodies = try Self.bodies()
        #expect(bodies.count > 200)
        var play = DemoPlay(world: try Self.worldOfBodies(Set(bodies.map(\.file))), computer: StudioWorld.computer)
        _ = play.goOn(to: 0)
        // What a person's call can bring along, for the bodies that repeat it.
        let params: [String: FedJSONValue] = [
            "answer": .string("The one at noon"), "text": .string("Hello"), "requestText": .string("Which is cheaper?"),
            "note": .string("Tomorrow"), "sendId": .string("send-1"), "clientMessageId": .string("message-1"),
            "kind": .string("ACK_AGREE"), "seq": .integer(2), "until_ms": .integer(UInt64(StudioWorld.now) + 3_600_000),
        ]
        for one in bodies {
            guard case .body(let raw) = play.answer("body", params.merging(["file": .string(one.file)]) { _, new in new }).0 else {
                Issue.record("\(one.file) isn't served"); continue
            }
            let name = "\(one.operation), \(one.file)"
            do {
                if one.isNotice {
                    try Self.hear(FedOperation(rawValue: one.operation), StudioWorld.heard(raw, one.operation))
                } else {
                    try await Self.read(FedOperation(rawValue: one.operation), StudioWorld.decoded(raw, one.operation))
                }
            } catch {
                Issue.record("\(name): \(error)")
            }
        }
    }

    /// Each file that the index names for an operation, with all that can take
    /// its place.
    private static func bodies() throws -> [Body] {
        let index = try StudioWorld.index()
        let instead = try #require(index["instead"] as? [String: [String: String]])
        var found: Set<Body> = []
        func add(_ call: String, _ file: Any?, isNotice: Bool) {
            guard let file = file as? String else { return }
            let body = Body(operation: DemoWorld.operation(in: call), file: file, isNotice: isNotice)
            guard found.insert(body).inserted else { return }
            for other in (instead[file] ?? [:]).values { add(call, other, isNotice: isNotice) }
        }
        func effects(_ its: [String: Any]) {
            for (call, file) in its["answers"] as? [String: String] ?? [:] { add(call, file, isNotice: false) }
            for member in ["opens", "notices"] {
                for (call, files) in its[member] as? [String: [String]] ?? [:] { files.forEach { add(call, $0, isNotice: true) } }
            }
        }
        for step in try #require(index["steps"] as? [[String: Any]]) { effects(step) }
        for change in try #require(index["changes"] as? [[String: Any]]) {
            add(try #require(change["call"] as? String), change["reply"], isNotice: false)
            effects(change)
            (change["then"] as? [[String: Any]] ?? []).forEach(effects)
        }
        return found.sorted { ($0.operation, $0.file) < ($1.operation, $1.file) }
    }

    /// The same files in a world that gives each of them to whoever names it.
    private static func worldOfBodies(_ files: Set<String>) throws -> DemoWorld {
        var index = try StudioWorld.index()
        index["steps"] = [["at": 0, "computer": StudioWorld.computer, "reachable": true] as [String: Any]]
        index["names"] = ["body": "file"]
        index["instead"] = [String: String]()
        index["moments"] = [String]()
        index["changes"] = files.sorted().map { ["computer": StudioWorld.computer, "call": "body \($0)", "reply": $0] }
        let data = try JSONSerialization.data(withJSONObject: index)
        let names = Set(try StudioWorld.files())
        return try DemoWorld(files: names, clock: StudioWorld.still) {
            $0 == "index.json" ? data : try Data(contentsOf: StudioWorld.folder.appendingPathComponent($0))
        }
    }

    private static func check(_ isRight: Bool, _ why: String) throws { if !isRight { throw Unread(why: why) } }

    private static func read(_ operation: FedOperation?, _ body: Data) async throws {
        let client = OneBody(body: body)
        let raw = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        func decode<Reply: Decodable>(_ type: Reply.Type) throws -> Reply { try JSONDecoder().decode(type, from: body) }
        func thing(_ name: String) throws -> String {
            guard let thing = raw?[name] as? String else { throw Unread(why: "it has no \(name)") }
            return thing
        }
        switch operation {
        case .agentFleetIdentity: try check(decode(AgentFleetIdentityReply.self).agents?.count == 3, "three Fonsos")
        case .fleetStatus: try check(decode(AgentFleetResidenceReply.self).agents?.count == 3, "three Fonsos")
        case .agentWhereMany:
            let ids = try StudioWorld.fonsos().map(\.id)
            try check(await client.agentLocations(ids).map(\.agentId).sorted() == ids.sorted(), "each Fonso's place")
        case .agentAvatarRead:
            let reply = try await client.agentAvatarRead(AgentAvatarReadRequest(agentIds: StudioWorld.fonsos().map(\.id)))
            try check(reply.avatars.count == 3, "three pictures")
        case .agentSessions:
            // The page that reads it keeps its reader to itself, and takes these three.
            let sessions = raw?["sessions"] as? [[String: Any]] ?? []
            try check(sessions.count == 1 && sessions.allSatisfy {
                $0["harness"] is String && $0["session"] is String && !($0["role"] is String)
            }, "one chat")
        case .agentSessionForHarness:
            try check(raw?["runner"] as? String == "broca", "its runner")
        case .agentDetails: _ = try await client.agentDetails(agentId: "a")
        case .boardState:
            guard case .board(let board, _, let version?) = try await client.boardStateRead(agentID: "a") else { throw Unread(why: "no board") }
            try check(!version.isEmpty, "its version")
            try check(!board.laneBlocks.isEmpty && BoardLanePresentation.unreadableCount(board.laneBlocks) == 0, "every lane")
        case .boardVersions: try check(await client.boardVersions(agentIDs: ["a"]).count == 3, "three boards")
        case .artifactListForUser: _ = try await client.artifactListPage(agentID: "a", limit: 20)
        case .reviewList: _ = try await client.reviewListPage(agent: "a", limit: 20)
        case .artifactStat: try await client.artifactStat(.artifact("a")).requireSealed()
        case .artifactReadRange: try check(!body.isEmpty, "bytes")
        case .artifactGet: try check(await client.artifactSummary(id: "a").kind == "file", "a file")
        case .pageBundle: _ = try await client.pageBundle(.listedArtifact(id: "a"))

        case .sessionChatRead: try hear(.sessionChatWatch, body)
        case .sessionDetails: _ = try WorkSessionDetails.decode(body)
        case .sessionEnqueueUserMessage:
            let request = SendingCalls(client: { _ in occipitalTestSender(client).base })
            let params = Data(#"{"session":"s","text":"Hello","clientMessageId":"message-1","harness":"broca","mode":"steer"}"#.utf8)
            let end = await request.run(.init(computer: "studio", service: ChatRouting.readerModule,
                                              operation: FedOperation.sessionEnqueueUserMessage.rawValue, params: params))
            guard case .answered(let reply) = end, let accepted = try JSONSerialization.jsonObject(with: reply) as? [String: Any]
            else { throw Unread(why: "no send answer") }
            try check(accepted["ok"] as? Bool == true && accepted["clientMessageId"] as? String == "message-1", "an accepted message")
        case .sessionTranscriptPage:
            let page = try await client.wholeTranscriptMessage(harness: "broca", session: "s", ordinal: 1)
            try check(!page.fullContentUnavailable && page.messages.allSatisfy {
                $0.toolCalls.count == 1 && $0.toolCalls[0].callKey != nil && $0.toolCalls[0].output?.isEmpty == false
            }, "each step with what it gave back")
        case .sessionRequestContext:
            guard case .plan(let plan) = try await RequestContextReply.read(using: client, harness: "broca", session: "s")
            else { throw Unread(why: "no plan") }
            try check(!plan.tools.isEmpty, "its tools")
        case .displayModelNames: try check(decode(ModelNamesReply.self).models.values.contains { $0.name != nil }, "a model's name")
        case .routeHeadChoices: try check(!HeadChoicesReply.decode(body).models.isEmpty, "its models")
        case .displayViews:
            let views = raw?["views"] as? [String: [String: Any]] ?? [:]
            try check(views.count == 5 && views.values.allSatisfy { ToolDisplayView.decode($0)?.page == nil }, "a view for each tool")

        case .askListPendingForUser:
            let page = try await client.pendingAsks()
            try check(page.unreadable.isEmpty && page.asks.count < 2, "at most one question")
        case .askGet: try check(await client.ask(requestID: thing("requestID")) != nil, "a question")
        case .askPersistAnswer: _ = try await client.persistAnswer(requestID: "a", expectedRevision: 1, answer: "The one at noon")
        case .askResolveUserAskChecked:
            let outcome = try await client.dismissAsk(requestID: "a", askerSessionID: "s", expectedRevision: 1)
            try check(outcome.isSettled, "\(outcome)")
        case .askKeepForLater: _ = try AskReplies.parking(body, requestID: thing("id"))
        case .askRequestClarification: _ = try await client.requestAskClarification(requestID: "a", requestText: "Which is cheaper?")
        case .consentListPending:
            let records = try await client.pendingConsents().page
            try check(records != nil, "a page")
        case .consentGet: try check(await client.elicitation(id: thing("elicitationId")) != nil, "a card")
        case .consentAnswer:
            guard case .settled(let record) = try ElicitationReplyParser.answerOutcome(data: body) else { throw Unread(why: "not settled") }
            try check(record.title == "Send this email?", "its card")

        case .roomsListForUser: try check(await client.roomsList().count == 1, "one room")
        case .roomsReadForUser: try check(await client.roomsRead(roomId: "r", sinceSeq: 0).events.count == 6, "six posts")
        case .roomsMarkRead: _ = try await client.roomsMarkRead(roomId: "r", throughSeq: 6)
        case .roomsPost, .roomsSignal: _ = try await client.roomsPost(roomId: "r", text: "Hello", sendId: "send-1")
        case .noticeList: try check(decode(NoticePage.self).notices.count < 2, "at most one notice")
        case .noticeRead, .noticeDismiss: try check(raw?["id"] as? Int == 1 && raw?["state"] is String, "its state")
        case .noticeMute: _ = try decode(NoticeMute.self)
        case .noticeUnmute: try check(raw?["muteId"] is Int, "its number")
        case .dndSet, .dndClear:
            _ = try AgentQuietWriteReply.decode(body, for: raw?["held"] == nil ? .end(.doNotDisturb) : .end(.sleep))

        case .ownProofRead: _ = try OwnProofReader.decode(body)
        // For Android. The iPhone's demo has no key of its own, and without one the page leaves the devices out.
        case .computerPageRead: break
        case .ownDeclaredOperationsRead: _ = try PhoneOperationsVisit.decode(body)
        case .flowOverview: try check(await client.flowOverview().flows.count == 1, "one automation")
        case .flowDetails: try check(await client.flowDetails(flowID: "f").runs.count == 5, "its last runs")
        case .flowTemplates: _ = try await client.flowTemplates()
        case .usageGet: _ = try await client.quotaReading()
        case .spendLimitsStatus: _ = try await client.budgetStatus()
        case .spendLimitsEvents: _ = try await client.budgetEvents(after: nil)
        case .connectorsList: _ = try await SignInsClient(client: client).list()
        case .connectionsOverview: _ = try decode(ConnectionsWire.Overview.self)
        case .policiesList: try check(decode(ConnectionsWire.PolicyList.self).completeForProof, "rules that the page can show")
        case .auditList: _ = try decode(ConnectionsWire.AuditPage.self)
        case .permissionsListAll:
            let rules = try PermissionRules(start: .init(languages: ["en"], device: .iPhone, check: .screenLock))
            _ = try rules.handle(.computers(computers: [.init(key: "studio", name: "Studio")]))
            let read = try rules.handle(.read(computers: ["studio"]))
            guard let call = read.asks.first else { throw Unread(why: "no permissions read") }
            let reply = try rules.handle(.heard(id: call.id, end: .answer(body: body), now: .init(steady: 0, real: 1_806_298_200_000)))
            let page = try rules.page(steady: 0)
            let modules = raw?["modules"] as? [[String: Any]] ?? []
            let hasCalendar = modules.contains { !($0["grants"] as? [Any] ?? []).isEmpty }
            try check(reply.unexpected.isEmpty && !page.holders.isEmpty == hasCalendar, "the calendar permission")
        case .permissionsRevoke:
            let outcome = try PermissionsReplyParser.revokeOutcome(from: body, of: ("calendar", "calendar"))
            try check(outcome == .revoked, "\(outcome)")
        case .secretHome: _ = try await client.secretHome()
        case .secretList: try check(await client.listSecrets().isEmpty, "no secrets")
        case .secretPhoneKeysRegister: _ = try SecretReply.registrationAnswer(from: body)
        default: throw Unread(why: "no reader is named here")
        }
    }

    private static func hear(_ operation: FedOperation?, _ body: Data) throws {
        func decode<Notice: Decodable>(_ type: Notice.Type) throws -> Notice { try JSONDecoder().decode(type, from: body) }
        switch operation {
        case .sessionChatWatch:
            let entries = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["entries"] as? [[String: Any]]
            guard let entries else { throw Unread(why: "no entries") }
            for raw in entries {
                guard let entry = ChatListEntry(raw) else { throw Unread(why: "\(raw["id"] ?? "") isn't an entry") }
                try check(entry.kind != .other && entry.state != .other, "\(entry.name) is something the app doesn't know")
                if entry.kind == .chat { try check(ChatListState(raw).activity != nil, "whether the Fonso works") }
                if entry.kind == .call { try check(entry.message.toolCalls.first?.callKey != nil, "\(entry.name)'s call") }
            }
        case .fleetStatusWatch:
            var watch = FleetStatusWatch()
            _ = try watch.apply(body)
        case .agentFleetIdentityWatch: _ = try decode(AgentFleetIdentityNotice.self)
        case .agentWhereWatch: _ = try decode(AgentWhereNotice.self)
        case .askWatchPendingForUser, .roomsWatchForUser, .roomsPostsWatch, .boardVersionsWatch:
            try check(decode(CoreListWatchNotice.self).isKnown, "a known kind")
        case .noticeWatch: try check(decode(UserNoticeWatchHint.self).isValid, "a known kind")
        case .consentWatchPending: try check(ConsentWatchNotice.known.contains(decode(ConsentWatchNotice.self).type), "a known kind")
        case .ownDeclaredOperationsWatch: _ = try PhoneOperationsVisit.decode(body)
        default: throw Unread(why: "no reader is named here")
        }
    }

    // MARK: What several replies have to agree on

    @Test func thePicturesAreTheOnesThatTheNamesSpeakOf() async throws {
        var play = DemoPlay(world: try StudioWorld.world(), computer: StudioWorld.computer)
        _ = play.goOn(to: 0)
        let names = try JSONDecoder().decode(AgentFleetIdentityReply.self, from: StudioWorld.answer(&play, .agentFleetIdentity))
        let pictures = try JSONDecoder().decode(AgentAvatarReadReply.self, from: StudioWorld.answer(&play, .agentAvatarRead))
        for row in try #require(names.agents) {
            #expect(row.avatar?.fingerprint == pictures.avatars.first { $0.agentId == row.agentId }?.fingerprint)
        }
        #expect(Set(try #require(names.agents).compactMap(\.avatar?.type)).count == 3)
    }

    /// Cedar's page as the app opens it: the artifact itself, then the list of
    /// the page's files and each of those.
    @Test func theFrontPageOpensAsAPage() async throws {
        let world = try StudioWorld.world()
        let computer = DemoComputer(world: world, computer: try #require(world.computers.first))
        let cedar = try StudioWorld.fonso("Cedar")
        let listed = try await computer.artifactListPage(agentID: cedar.id, limit: 20)
        #expect(listed.items.map(\.title) == ["The new front page"])
        let id = try #require(listed.items.first?.artifactId)
        let file = try await ArtifactRangeReader.read(.artifact(id), client: computer)
        #expect(file.stat.mime == "text/html")
        let words = String(decoding: file.data, as: UTF8.self)
        #expect(words.contains("555 0142"))
        for part in ["<script", "<img", "src=", "http", "tel:"] { #expect(!words.contains(part), "\(part)") }

        let reply = try await computer.pageBundle(.listedArtifact(id: id))
        let manifest = try await PageManifest.load(reply, client: computer)
        #expect(manifest.paths == [reply.entry])
        #expect(manifest.omissionsToShow.isEmpty)
        let entry = try #require(manifest.file(atKey: reply.entry))
        #expect(try await ArtifactRangeReader.read(.artifact(entry.artifact), client: computer).data == file.data)
        #expect(entry.sha256 == file.stat.sha256)
        // The link in Cedar's chat goes to the same artifact.
        var play = DemoPlay(world: world, computer: StudioWorld.computer)
        _ = play.goOn(to: 0)
        let chat = try StudioWorld.answer(&play, .sessionChatRead, ["session": .string(cedar.session)])
        #expect(String(decoding: chat, as: UTF8.self).contains("(\(id))"))
    }

    @Test func eachChatIsRead() async throws {
        let world = try StudioWorld.world()
        let computer = DemoComputer(world: world, computer: try #require(world.computers.first))
        for fonso in try StudioWorld.fonsos() {
            let route = await SessionRouteResolver.lookup(client: computer, agentID: fonso.id, harness: "broca", session: fonso.session)
            #expect(route == .resolved(.occipital, runner: "broca"), "\(fonso.name)")
        }
    }
}

// MARK: - The chats

/// One chat as the phone follows it. The test says how the time goes.
private final class FollowedChat {
    enum Mistake: Error { case notRead(String) }

    let session: String
    let follower: ChatListFollower
    private(set) var play: DemoPlay
    private(set) var now: Int64 = 0
    private(set) var openings = 0
    /// What the rules did that they shouldn't have to in a good world.
    private(set) var mistakes: [String] = []
    /// The words of an entry each time that something came, by its name.
    private(set) var words: [String: [String]] = [:]
    private(set) var worked: Set<Int64> = []
    private var watch: UInt64?
    private var wake: Int64?
    private var versions: [String: (rev: UInt64, content: NSDictionary)] = [:]

    init(session: String, view: ChatListFollower.View = .full) throws {
        self.session = session
        play = DemoPlay(world: try StudioWorld.world(), computer: StudioWorld.computer)
        follower = try ChatListFollower()
        // The app reads the Fonsos' names before it shows a chat.
        try call(.agentFleetIdentity)
        try handle(.shows(view, between: nil))
        try handle(.watch(true))
    }

    @discardableResult
    func call(_ operation: FedOperation, _ params: [String: FedJSONValue] = [:]) throws -> Data {
        try hear(play.goOn(to: now))
        let (answer, news) = play.answer(operation.rawValue, params)
        try hear(news)
        guard case .body(let body) = answer else { throw Mistake.notRead("\(operation.rawValue) isn't offered") }
        return try StudioWorld.decoded(body, operation.rawValue)
    }

    func send(_ number: Int) throws {
        try call(.sessionEnqueueUserMessage, [
            "session": .string(session), "harness": .string("broca"), "text": .string("Message \(number)"),
            "mode": .string("steer"), "clientMessageId": .string("message-\(number)"),
        ])
    }

    func goOn(to end: Int64) throws {
        while let next = [play.nextDue, wake].compactMap(\.self).min(), next <= end {
            now = max(now, next)
            if wake == next {
                wake = nil
                try handle(.tick)
            } else {
                try hear(play.goOn(to: next))
            }
        }
        now = max(now, end)
        try hear(play.goOn(to: end))
    }

    /// Nothing runs on the phone until this moment. Then either the app's
    /// clock or the computer comes first.
    func sleep(until end: Int64, clockFirst: Bool) throws {
        now = end
        if clockFirst {
            wake = nil
            try handle(.tick)
        }
        try hear(play.goOn(to: end))
    }

    /// The entries that the computer would bring now, all of them.
    func served() throws -> [[String: Any]] {
        try hear(play.goOn(to: now))
        let opening = try #require(play.opening(call)?.first)
        return try entries(StudioWorld.heard(opening, FedOperation.sessionChatWatch.rawValue))
    }

    private var call: String { "\(FedOperation.sessionChatWatch.rawValue) \(session)" }

    private func entries(_ body: Data) throws -> [[String: Any]] {
        try #require((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["entries"] as? [[String: Any]])
    }

    private func hear(_ news: [DemoPlay.News]) throws {
        for case let .notice(its, body) in news where its == call { try notice(body) }
    }

    private func notice(_ raw: Data) throws {
        guard let watch else { return }
        let body = StudioWorld.heard(raw, FedOperation.sessionChatWatch.rawValue)
        for entry in try entries(body) { try note(entry) }
        try handle(.notice(watch), body: body)
        for entry in follower.entries where words[entry.name]?.last != entry.words {
            words[entry.name, default: []].append(entry.words)
        }
        if follower.state?.activity == .busy { worked.insert(now) }
    }

    /// An entry that changes without a higher version would be one that some
    /// phones have and others don't.
    private func note(_ entry: [String: Any]) throws {
        var entry = entry
        let id = try #require(entry["id"] as? String)
        let rev = try #require(entry.removeValue(forKey: "rev") as? NSNumber).uint64Value
        if entry["kind"] as? String == "chat", var content = entry["content"] as? [String: Any],
           var activity = content["activity"] as? [String: Any] {
            // A chat at work gets the current time each time its watch is opened.
            activity["atMs"] = nil
            content["activity"] = activity
            entry["content"] = content
        }
        let content = NSDictionary(dictionary: entry)
        if let old = versions[id], rev < old.rev || (rev == old.rev && content != old.content) {
            mistakes.append("\(id) changes from version \(old.rev) to \(rev)")
        }
        versions[id] = (rev, content)
    }

    private func handle(_ event: ChatListFollower.Event, body: Data = Data()) throws {
        let output = try follower.handle(event, body: body, nowMs: UInt64(1_000_000 + now))
        if let watch, output.drop.contains(watch) { self.watch = nil }
        if let at = output.wakeAtMs { wake = max(now + 1, Int64(at) - 1_000_000) }
        mistakes += output.log.filter { !$0.contains("silent") }
        if let trouble = follower.trouble ?? follower.refused { mistakes.append("\(trouble)") }
        for ask in output.asks {
            guard ask.isWatch else {
                mistakes.append("it asks for more: \(ask.members)")
                continue
            }
            // Notices that are due by now belong to the watch that has just ended.
            watch = nil
            _ = play.goOn(to: now)
            openings += 1
            watch = ask.id
            for body in try #require(play.opening(call)) { try notice(body) }
        }
    }
}

struct DemoWorldChatTests {
    enum Act: Sendable {
        case message(Int)
        case answers(String)
        case dismisses
        case approves(String)
        /// Ten minutes in another app.
        case sleeps(clockFirst: Bool)
    }

    struct Story: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let who: String
        var acts: [(at: Int64, act: Act)] = []
    }

    static let stories: [Story] = {
        var stories: [Story] = []
        for who in ["Juniper", "Cedar", "Maple"] {
            for count in [0, 1, 2, 4] {
                let messages = (0..<count).map { (at: Int64(5_000 + 20_000 * $0), act: Act.message($0 + 1)) }
                stories.append(Story(testDescription: "\(who), \(count) messages", who: who, acts: messages))
            }
            stories.append(Story(testDescription: "\(who), three messages at once", who: who,
                                 acts: [(5_000, .message(1)), (5_400, .message(2)), (5_500, .message(3))]))
            for clockFirst in [true, false] {
                // In the middle of a reply that grows, and for Cedar in the middle of a step.
                stories.append(Story(testDescription: "\(who), asleep, \(clockFirst ? "the clock" : "the computer") first", who: who,
                                     acts: [(5_000, .message(1)), (7_500, .sleeps(clockFirst: clockFirst)), (700_000, .message(2))]))
            }
        }
        for answer in ["Keep the later train", "Take the earlier one", "The one at noon"] {
            stories.append(Story(testDescription: "answer: \(answer)", who: "Juniper", acts: [(3_000, .answers(answer))]))
            stories.append(Story(testDescription: "answer into a reply: \(answer)", who: "Juniper",
                                 acts: [(3_000, .message(1)), (4_500, .answers(answer)), (12_000, .message(2))]))
        }
        stories.append(Story(testDescription: "the question is dismissed", who: "Juniper", acts: [(3_000, .dismisses)]))
        for choice in ["approve", "deny"] {
            stories.append(Story(testDescription: "approval: \(choice)", who: "Maple",
                                 acts: [(3_000, .approves(choice)), (6_000, .message(1)), (30_000, .message(2))]))
        }
        return stories
    }()

    @Test(arguments: stories, [ChatListFollower.View.full, .simple])
    func theEndOfAChatIsItsList(_ story: Story, _ view: ChatListFollower.View) throws {
        let chat = try FollowedChat(session: StudioWorld.fonso(story.who).session, view: view)
        for (at, act) in story.acts {
            if case .sleeps = act {} else { try chat.goOn(to: at) }
            switch act {
            case .message(let number): try chat.send(number)
            case .answers(let answer): try Self.answers(answer) { try chat.call($0, $1) }
            case .dismisses: try Self.dismisses { try chat.call($0, $1) }
            case .approves(let choice): try Self.approves(choice) { try chat.call($0, $1) }
            case .sleeps(let clockFirst):
                try chat.goOn(to: at)
                try chat.sleep(until: at + 600_000, clockFirst: clockFirst)
            }
        }
        try chat.goOn(to: (story.acts.last?.at ?? 0) + 900_000)

        let served = try chat.served()
        let wanted = served.filter { view == .full || $0["simple"] as? Bool == true }
        #expect(chat.follower.entries.map(\.name) == wanted.compactMap { $0["id"] as? String })
        #expect(chat.follower.entries == wanted.compactMap(ChatListEntry.init))
        #expect(Set(served.compactMap { $0["id"] as? String }).count == served.count)
        let places = served.compactMap { $0["place"] as? String }
        #expect(places.count == served.count && places == places.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) })
        #expect(served.count < 30)
        #expect(chat.follower.runs.count == 1)
        #expect(chat.follower.state?.activity == .idle)
        #expect(chat.follower.state?.running == nil)
        #expect(chat.mistakes.isEmpty, "\(chat.mistakes.prefix(5))")
    }

    @Test(arguments: ["Juniper", "Cedar", "Maple"]) func theFirstReplyGrows(_ who: String) throws {
        let fonso = try StudioWorld.fonso(who)
        let chat = try FollowedChat(session: fonso.session)
        try chat.goOn(to: 60_000)
        try chat.send(1)
        try chat.goOn(to: 60_500)
        #expect(chat.follower.entries.last?.name == "message-1")
        #expect(chat.follower.state?.activity == .busy)
        try chat.goOn(to: 75_000)
        let grown = try #require(chat.words["\(who.lowercased())-reply-1"])
        #expect(grown.count > 5)
        for (one, next) in zip(grown, grown.dropFirst()) { #expect(next.hasPrefix(one)) }
        let took = try #require(chat.worked.filter { $0 > 60_000 }.max()) - 60_000
        #expect((3_000...6_500).contains(took), "\(took) ms")
        // The third answer and all later ones are the same.
        for number in 2...4 {
            try chat.send(number)
            try chat.goOn(to: 75_000 + Int64(number) * 20_000)
        }
        let said = chat.follower.entries.filter { $0.kind == .passage }.map(\.words)
        #expect(said.suffix(2).allSatisfy { $0.hasPrefix("This is as far as the demo goes.") })
        #expect(chat.follower.entries.filter { $0.kind == .person }.suffix(4).map(\.name) == (1...4).map { "message-\($0)" })
    }

    @Test func cedarGoesOnWhileSomebodyLooks() throws {
        let chat = try FollowedChat(session: StudioWorld.fonso("Cedar").session)
        func step() -> String? { chat.follower.entries.last { $0.kind == .call }?.name }
        try chat.goOn(to: 11_000)
        #expect(step() == "cedar-puts")
        #expect(chat.follower.state?.running != nil)
        try chat.goOn(to: 41_000)
        #expect(step() == "cedar-tries")
        #expect(chat.follower.entries.last { $0.name == "cedar-puts" }?.state == .settled)
        #expect(chat.follower.state?.running != nil)
        try chat.goOn(to: 43_000)
        #expect(chat.follower.state?.activity == .idle)
        #expect(chat.follower.entries.last?.words.hasPrefix("Done: the page shows today's breads first.") == true)
    }

    /// The page of a step asks for the message that the call stands in, and
    /// takes the call with the same key.
    @Test(arguments: ["Juniper", "Cedar"]) func aTappedStepHasItsRecord(_ who: String) throws {
        let chat = try FollowedChat(session: StudioWorld.fonso(who).session)
        for moment: Int64 in [1_000, 13_000, 50_000] {
            try chat.goOn(to: moment)
            let session: [String: FedJSONValue] = ["session": .string(chat.session), "harness": .string("broca")]
            let steps = chat.follower.entries.filter { $0.kind == .call && $0.state == .settled }
            #expect(steps.count >= 4)
            let page = try chat.call(.sessionTranscriptPage, session.merging(["messageOrdinal": .integer(3)]) { _, new in new })
            let object = try #require(TranscriptJSONNormalizer.camelize(JSONSerialization.jsonObject(with: page)) as? [String: Any])
            let whole = AgentTranscriptDecoder.decode(object).messages.flatMap(\.toolCalls)
            for step in steps {
                let call = try #require(step.message.toolCalls.first)
                let key = try #require(call.callKey)
                #expect(call.messageOrdinal != nil, "\(step.name)")
                #expect(whole.filter { $0.callKey == key }.count == 1, "\(step.name)")
                #expect(whole.first { $0.callKey == key }?.output?.isEmpty == false, "\(step.name)")
                #expect(step.callRecord?.record != nil, "\(step.name)")
            }
        }
    }

    /// Without these words, the line over folded steps names the tool: "Called webfetch".
    @Test func everyStepCanBeCountedInWords() throws {
        let chat = try FollowedChat(session: StudioWorld.fonso("Cedar").session)
        let body = try #require(JSONSerialization.jsonObject(with: chat.call(.displayViews)) as? [String: [String: [String: Any]]])
        let views = try #require(body["views"]).values.filter { $0["provider"] as? String == "demo" }
        #expect(views.count == 4)
        for step in views.flatMap({ $0["summary"] as? [[String: Any]] ?? [] }) {
            #expect(step["one"] is String && step["many"] is String, "\(step["verb"] ?? "")")
        }
    }

    // MARK: Answered means gone

    /// The question and the card can still be opened by themselves, and a
    /// Fonso's page lists the question among those it has asked.
    private static let maySayMore: Set<FedOperation> = [.askGet, .consentGet, .agentDetails]

    @Test(arguments: ["Keep the later train", "Take the earlier one", "The one at noon", "dismissed", "approve", "deny"])
    func whatIsAnsweredIsGoneEverywhere(_ how: String) throws {
        let isCard = ["approve", "deny"].contains(how)
        let id = try StudioWorld.onlyThing(of: (isCard ? FedOperation.consentAnswer : .askPersistAnswer).rawValue)
        var play = DemoPlay(world: try StudioWorld.world(), computer: StudioWorld.computer)
        _ = play.goOn(to: 0)
        let title = isCard ? "Send this email?" : "Shall I keep the later train on Sunday?"
        let before = try Self.mentions(id, title, in: &play)
        // A question stands on its Fonso's board, too. The board says the card's matter in words of its own.
        #expect(before.count >= (isCard ? 1 : 2), "\(before)")
        let waiting = try Self.waiting(in: &play)

        var told: Set<String> = []
        let call: (FedOperation, [String: FedJSONValue]) throws -> Void = { operation, params in
            let (answer, news) = play.answer(operation.rawValue, params)
            guard case .body = answer else { throw FedFailure.catalogTargetUnavailable }
            for case let .notice(call, _) in news { told.insert(DemoWorld.operation(in: call)) }
        }
        switch how {
        case "dismissed": try Self.dismisses(call)
        case "approve", "deny": try Self.approves(how, call)
        default: try Self.answers(how, call)
        }
        // Whoever watches hears of it at once.
        let lists: FedOperation = isCard ? .consentWatchPending : .askWatchPendingForUser
        #expect(told.isSuperset(of: [lists.rawValue, FedOperation.fleetStatusWatch.rawValue, FedOperation.boardVersionsWatch.rawValue]))
        for moment: Int64 in [0, 60_000] {
            _ = play.goOn(to: moment)
            #expect(try Self.mentions(id, title, in: &play).isEmpty)
            let now = try Self.waiting(in: &play)
            #expect(now.questions == waiting.questions - (isCard ? 0 : 1))
            #expect(now.onUser == waiting.onUser - 1)
        }
    }

    /// The answers that name it, and what the watches begin with.
    private static func mentions(_ id: String, _ title: String, in play: inout DemoPlay) throws -> [String] {
        let steps = try #require(try StudioWorld.index()["steps"] as? [[String: Any]])
        let answers = Set(steps.flatMap { ($0["answers"] as? [String: Any] ?? [:]).keys })
        let names = try StudioWorld.world().names
        var found: [String] = []
        for call in answers.sorted() {
            let operation = DemoWorld.operation(in: call)
            guard !maySayMore.contains(where: { $0.rawValue == operation }) else { continue }
            let thing = names[operation].map { [$0: FedJSONValue.string(String(call.dropFirst(operation.count + 1)))] } ?? [:]
            guard case .body(let body) = play.answer(operation, thing).0 else { continue }
            let text = String(decoding: body, as: UTF8.self)
            if text.contains(id) || text.contains(title) { found.append(call) }
        }
        return found
    }

    /// How much waits for the person, by the counts of the list and the boards.
    private static func waiting(in play: inout DemoPlay) throws -> (questions: Int, onUser: Int) {
        let fleet = try JSONSerialization.jsonObject(with: StudioWorld.answer(&play, .fleetStatus)) as? [String: Any]
        let rows = try #require(fleet?["agents"] as? [[String: Any]])
        let lanes = rows.flatMap { ($0["board"] as? [String: Any])?["lanes"] as? [[String: Any]] ?? [] }
        let onUser = lanes.reduce(0) { $0 + ($1["onUser"] as? Int ?? 0) }
        var items = 0
        for fonso in try StudioWorld.fonsos() {
            let board = try StudioWorld.answer(&play, .boardState, ["agentId": .string(fonso.id)])
            items += String(decoding: board, as: UTF8.self).components(separatedBy: #""wait""#).count - 1
        }
        #expect(items == onUser)
        return (rows.reduce(0) { $0 + ($1["pendingAskCount"] as? Int ?? 0) }, onUser)
    }

    private typealias Call = (FedOperation, [String: FedJSONValue]) throws -> Void

    private static func answers(_ answer: String, _ call: Call) throws {
        let id = try StudioWorld.onlyThing(of: FedOperation.askPersistAnswer.rawValue)
        try call(.askPersistAnswer, ["requestID": .string(id), "expectedRevision": .integer(1), "answer": .string(answer)])
    }

    private static func dismisses(_ call: Call) throws {
        let id = try StudioWorld.onlyThing(of: FedOperation.askResolveUserAskChecked.rawValue)
        try call(.askResolveUserAskChecked, [
            "requestID": .string(id), "askerSessionID": .string(StudioWorld.fonso("Juniper").session),
            "resolution": .string("dismissed from the phone"), "expectedRevision": .integer(1),
        ])
    }

    private static func approves(_ choice: String, _ call: Call) throws {
        let id = try StudioWorld.onlyThing(of: FedOperation.consentAnswer.rawValue)
        try call(.consentAnswer, ["elicitationId": .string(id), "choiceId": .string(choice)])
    }

    // MARK: The room

    @Test func aPostGetsAnAnswer() throws {
        let room = try StudioWorld.onlyThing(of: FedOperation.roomsPost.rawValue)
        var play = DemoPlay(world: try StudioWorld.world(), computer: StudioWorld.computer)
        _ = play.goOn(to: 0)
        func posts() throws -> RoomsReadResult {
            try JSONDecoder().decode(RoomsReadResult.self, from: StudioWorld.answer(&play, .roomsReadForUser, ["roomId": .string(room)]))
        }
        let before = try posts()
        #expect(before.events.count == 6)
        for number in 1...3 {
            _ = play.answer(FedOperation.roomsPost.rawValue, [
                "roomId": .string(room), "text": .string("Post \(number)"), "sendId": .string("send-\(number)"),
            ])
            _ = play.goOn(to: Int64(number) * 10_000)
        }
        let after = try posts()
        #expect(after.events.compactMap(\.eventId).dropFirst(6).filter { $0.hasPrefix("send-") } == ["send-1", "send-2", "send-3"])
        #expect(after.events.count == 12)
        let numbers = after.events.compactMap(\.seq)
        #expect(numbers == numbers.sorted() && Set(numbers).count == numbers.count)
        #expect(try #require(numbers.last) <= #require(after.servedSeq))
    }
}
