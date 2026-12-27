import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct TheirConversationTests: AsyncPredicateTestWaits {
    enum TapCase: String, CaseIterable {
        case running, stoppedWithTemplate, stoppedWithoutTemplate, truncated, unidentifiedChat, nonPeerTemplate
    }

    @Test(arguments: TapCase.allCases)
    func sentRowResolvesTheRecipientOrOpensItsCallPage(_ scenario: TapCase) async throws {
        let client = ToolDisplayFake()
        let ownID = scenario == .unidentifiedChat ? nil : Self.a
        let chat = try makeChat(client: client, ownID: ownID)
        let directory = directory(runningB: [.running, .truncated, .unidentifiedChat].contains(scenario))
        chat.toolPageDirectory = directory
        chat.linkScope.reviewTarget = ReviewTarget(agentID: Self.c, agentName: "Wrong sender")
        var routes: [PeerThreadRoute] = []
        var sheets: [ToolCallDetailViewController] = []
        chat.pushPeerThread = { routes.append($0) }
        chat.toolPagePresent = {
            switch $0 {
            case .route(_, let action): action()
            case .sheet(let sheet): sheets.append(sheet)
            case .page: Issue.record("A sent row opened a standalone tool page")
            }
        }

        let whole = sentCall(to: "b", ordinal: 1)
        var row = whole
        if scenario == .truncated {
            // The row projection can be valid JSON and still omit the recipient.
            row.argumentsJSON = #"{"message":"Short projection"}"#
            row.argumentsTruncated = true
            row.input = row.argumentsJSON
        }
        switch scenario {
        case .running, .unidentifiedChat:
            try installPage(id: "peer:\(Self.c)", for: row, in: chat)
        case .stoppedWithTemplate:
            try installPage(id: "peer:\(Self.b)", for: row, in: chat)
        case .nonPeerTemplate:
            try installPage(id: "wi_1234abcd", for: row, in: chat)
            chat.linkScope.openWakeWorkItem = { _ in Issue.record("A sent row opened an unrelated work item") }
        default: break
        }
        await client.enqueueBody(try transcript([whole]), for: .sessionTranscriptPage)

        chat.loadViewIfNeeded()
        let view = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 340, height: 100))
        view.render(entry: sentRow(row), onSelectCall: try #require(chat.collectionController.onSelectCall))
        let button = try #require(callButtons(in: view).first)
        #expect(button.accessibilityTraits.contains(.button))
        button.sendActions(for: .touchUpInside)
        await chat.toolPageOpenTask?.value

        switch scenario {
        case .running, .stoppedWithTemplate, .truncated:
            #expect(sheets.isEmpty)
            let route = try #require(routes.first)
            #expect(routes.count == 1)
            #expect(route == PeerThreadRoute(computerKey: client.computerID, agentID: Self.a, otherAgentID: Self.b,
                agentName: "CKIOS", otherName: scenario == .stoppedWithTemplate ? "Another Fonso" : "ALF"))
        case .stoppedWithoutTemplate, .unidentifiedChat, .nonPeerTemplate:
            #expect(routes.isEmpty)
            #expect(sheets.count == 1)
            #expect(sheets.first?.call == row)
        }

        let messageReads = await client.requests.filter {
            $0.operation == FedOperation.sessionTranscriptPage.rawValue && $0.params["messageOrdinal"] != nil
        }
        if scenario == .truncated {
            #expect(messageReads.count == 1)
            #expect(messageReads.first?.params["messageOrdinal"] as? Int64 == whole.messageOrdinal)
        } else if [.running, .stoppedWithoutTemplate].contains(scenario) {
            #expect(messageReads.isEmpty)
        }
    }

    enum Addressed: String, CaseIterable { case fleetName, agentID, unknownName, outsideSession }

    /// The fleet's `peer_send` names the recipient by its fleet name or agent
    /// id, not by a session; a tap on such a call opens the conversation.
    @Test(arguments: Addressed.allCases)
    func sentRowAddressedByNameOrIDOpensTheConversation(_ addressed: Addressed) async throws {
        let client = ToolDisplayFake()
        let chat = try makeChat(client: client, ownID: Self.a)
        chat.toolPageDirectory = directory()
        var routes: [PeerThreadRoute] = []
        var sheets: [ToolCallDetailViewController] = []
        chat.pushPeerThread = { routes.append($0) }
        chat.toolPagePresent = {
            switch $0 {
            case .route(_, let action): action()
            case .sheet(let sheet): sheets.append(sheet)
            case .page: Issue.record("A sent row opened a standalone tool page")
            }
        }
        let arguments = switch addressed {
        case .fleetName: #"{"agent":"alf","urgency":"low","message":"Read the preview"}"#
        case .agentID: #"{"agent_id":"\#(Self.b)","message":"Read the preview"}"#
        case .unknownName: #"{"agent":"NOBODY","message":"Read the preview"}"#
        case .outsideSession: #"{"external":{"session_id":"elsewhere"},"message":"Read the preview"}"#
        }
        let call = AgentToolCall(name: "peer_send", argumentsJSON: arguments, argumentsTruncated: false,
            outputBytes: nil, index: 0, schemaPin: "send-1", input: arguments, callKey: "send-1", partKey: "send-1",
            messageOrdinal: 1)
        await client.enqueueBody(try transcript([call]), for: .sessionTranscriptPage)

        chat.loadViewIfNeeded()
        let view = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 340, height: 100))
        view.render(entry: sentRow(call), onSelectCall: try #require(chat.collectionController.onSelectCall))
        try #require(callButtons(in: view).first).sendActions(for: .touchUpInside)
        await chat.toolPageOpenTask?.value

        switch addressed {
        case .fleetName, .agentID:
            #expect(sheets.isEmpty)
            #expect(routes == [PeerThreadRoute(computerKey: client.computerID, agentID: Self.a, otherAgentID: Self.b,
                agentName: "CKIOS", otherName: "ALF")])
        case .unknownName, .outsideSession:
            #expect(routes.isEmpty)
            #expect(sheets.first?.call == call)
        }
    }

    /// There is no earlier message to look up: only the record of this call names
    /// the recipient. The picture and a tap must use the same Alfonso.
    @Test func aReplyFindsItsRecipientOutsideTheLoadedHistory() async throws {
        let set = "phone-reader-peer-send-record-v3"
        func sample(_ name: String) throws -> Data {
            try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/\(set)/\(name).json"))
        }
        let page = try FedManagementClient.decodeReply(body: sample("01-page"),
            method: FedOperation.sessionTranscriptPage.rawValue)
        let turns = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(page)).messages
        try #require(turns.count == 1)
        let call = try #require(turns.first?.toolCalls.first)
        let key = try #require(call.callKey)
        #expect(key == "ck_peer")
        let arguments = ChatToolKinds.input(for: call)
        #expect(arguments["agent"] == nil)
        let id = "agent_a1a1a1a1a1a1a1a1"
        let client = ToolDisplayFake()
        let records = try ToolDisplayWire.object(FedManagementClient.decodeReply(
            body: sample("05-records"), method: FedOperation.recordedObjects.rawValue))
        let facts = try #require((records["calls"] as? [String: [String: Any]])?[key])
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: id, name: "Finch", harness: "broca", session: "b", creature: nil)])
        let names = directory.namesByAgentID
        func sent(_ facts: [String: Any]) async throws -> ChatFoldLine {
            let entry = ChatListSample.call("peer_send", message: 1, input: arguments, facts.merging(["callKey": key]) { $1 })
            let rows = await ChatListSample.drawing([entry], settings: { $0.agentNames = names })
                .rows.compactMap { entry -> ChatFoldLine? in
                if case .fold(let row) = entry, row.style == .arrival { return row }
                return nil
            }
            try #require(rows.count == 1)
            return rows[0]
        }
        let before = try await sent([:])
        #expect(before.arrival?.to == .alfonso(name: "Unknown", id: nil))
        let after = try await sent(facts)
        #expect(after.arrival?.to == .alfonso(name: "Finch", id: id))
        #expect(after.id == before.id)
        #expect(ChatArrivalLineView.height(for: after, width: 340, size: .large)
            == ChatArrivalLineView.height(for: before, width: 340, size: .large))

        let chat = try makeChat(client: client, ownID: Self.a)
        chat.toolPageDirectory = directory
        var routes: [PeerThreadRoute] = []
        chat.pushPeerThread = { routes.append($0) }
        chat.toolPagePresent = { if case .route(_, let action) = $0 { action() } }
        await client.enqueueBody(String(decoding: try sample("01-page"), as: UTF8.self), for: .sessionTranscriptPage)
        chat.loadViewIfNeeded()
        chat.toolDisplay.receive(records: [key: ToolCallRecord(facts)])
        let view = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: 340, height: 100))
        view.render(entry: .fold(after), onSelectCall: try #require(chat.collectionController.onSelectCall))
        try #require(callButtons(in: view).first).sendActions(for: .touchUpInside)
        await chat.toolPageOpenTask?.value
        #expect(routes == [PeerThreadRoute(computerKey: client.computerID, agentID: Self.a, otherAgentID: id,
                                           agentName: "CKIOS", otherName: "Finch")])

        // Another Alfonso took the name on the row after it was drawn.
        directory.update([.init(agentID: Self.c, name: "Finch", harness: "broca", session: "c", creature: nil),
                          .init(agentID: id, name: "Wren", harness: "broca", session: "b", creature: nil)])
        try #require(callButtons(in: view).first).sendActions(for: .touchUpInside)
        await chat.toolPageOpenTask?.value
        #expect(routes.count == 2)
        #expect(routes.last == PeerThreadRoute(computerKey: client.computerID, agentID: Self.a, otherAgentID: id,
                                              agentName: "CKIOS", otherName: "Wren"))
    }

    @Test func theProducerNamesOnlyRecipientsInTheFleet() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/tool-views-peer-send-v1")
        let cases: [(String, String?)] = [
            ("direct-send", "agent_0000000000000041"),
            ("reply-to-registry-sender", "agent_0000000000000042"),
            ("held-elsewhere", "agent_0000000000000043"),
            ("reply-to-outside-session", nil),
            ("refused-unknown-recipient", nil),
        ]
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".json") }
        #expect(Set(files) == Set(cases.map { $0.0 + ".json" }))
        for (file, id) in cases {
            let data = try Data(contentsOf: root.appendingPathComponent(file + ".json"))
            let sample = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            func json(_ field: String) throws -> String {
                let object = try #require(sample[field] as? [String: Any])
                return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
            }
            let call = AgentToolCall(name: "peer_send", argumentsJSON: try json("input"), argumentsTruncated: false,
                                     index: 0, callKey: "send")
            let recipient = PeerSendRecipient.recorded(for: call, in: ["send": try json("record")]) { _ in nil }
            #expect(recipient?.agentID == id, "\(file)")
        }
    }

    @Test func onlyARecordedSendToAnAlfonsoCanNameTheRecipient() {
        var call = AgentToolCall(name: "peer_send", argumentsJSON: "{}", argumentsTruncated: false,
                                 index: 0, callKey: "send")
        func recipient(_ record: String) -> PeerSendRecipient? {
            PeerSendRecipient.recorded(for: call, in: ["send": record]) { _ in nil }
        }
        let held = #"{"outcome":"success","state":"held","toAgent":"agent_other"}"#
        #expect(recipient(held)?.agentID == "agent_other")
        #expect(recipient(held)?.name == "Another Fonso")
        #expect(recipient(#"{"outcome":"success","state":"sent"}"#) == nil)
        #expect(recipient(#"{"outcome":"success","state":"sent","toAgent":" "}"#) == nil)
        #expect(recipient(#"{"outcome":"success","state":"other","toAgent":"agent_other"}"#) == nil)
        #expect(recipient(#"{"outcome":"error","state":"sent","toAgent":"agent_other"}"#) == nil)
        call.isError = true
        #expect(recipient(held) == nil)
    }

    /// A reply names the message it answers; its sender is the recipient.
    @Test func replyFindsItsRecipientFromTheAnsweredMessage() throws {
        let directory = directory()
        let item = try JSONDecoder().decode(SessionWakeRecord.Item.self, from: Data(#"""
            {"kind": "peer_message", "refs": {"id": "pm_1"}, "from": {"agent_id": "\#(Self.b)", "display_name": "ALF"},
             "to": {"agent_id": "\#(Self.a)"}, "at": 1764000000000, "excerpt": "Can you check?"}
            """#.utf8))
        let wake = AgentTranscriptMessage(ordinal: 1, role: "user", messageID: "w1",
            notice: .init(sender: "prefrontal", deliveredAs: "idle_start"),
            wakeResolution: .init(record: .init(items: [item], omittedItems: 0)), text: "", blockSummaries: [])
        func reply(to pmid: String) -> AgentToolCall {
            let arguments = #"{"reply_to_pmid":"\#(pmid)","message":"Done."}"#
            return AgentToolCall(name: "peer_send", argumentsJSON: arguments, argumentsTruncated: false,
                outputBytes: nil, index: 0)
        }
        let sender = { (pmid: String) in PeerSendRecipient.sender(ofPeerMessage: pmid, in: [wake]) }
        let found = try #require(PeerSendRecipient.of(reply(to: "pm_1"), directory: directory, replySender: sender))
        #expect(found.agentID == Self.b && found.name == "ALF")
        #expect(PeerSendRecipient.of(reply(to: "pm_gone"), directory: directory, replySender: sender) == nil)
    }

    /// The chat names a recipient given by agent id from this map.
    @Test func directoryNamesAgentsByTheirIDs() {
        let names = directory().namesByAgentID
        #expect(names[Self.b] == "ALF" && names[Self.a] == "CKIOS")
        #expect(directory().agentID(named: "alf") == Self.b)
    }

    enum ChatMount: String, CaseIterable { case home, pushed }

    @Test(arguments: ChatMount.allCases)
    func tappingBAndRealBackReturnsToTheSameChat(_ mount: ChatMount) async throws {
        let client = try conversationComputer(["b", "c"].enumerated().map { index, peer in
            .call("peer_send", message: index + 1,
                  input: ["session_id": peer, "agent": "Message to \(peer)", "message": "Read the preview"],
                      ["callKey": "send-\(index + 1)"])
        })
        let navigation = RootNavigationController()
        let profile = UserProfileStore(computers: { [] })
        let table = try ChatLevelTestSupport.table()
        let domain = "TheirConversationTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        ChatLevelStore(defaults: defaults, table: table).pick("everything", for: Self.a)
        let stores = ChatLevelWiring.Stores(table: table, defaults: defaults)
        let directory = directory()
        var routes: [PeerThreadRoute] = []
        let push: (PeerThreadRoute) -> Void = { [weak navigation] route in
            routes.append(route)
            let navigator = ScreenNavigator(open: { _ in }, close: { [weak navigation] in
                navigation?.popViewController(animated: true)
            })
            navigation?.pushViewController(PeerThreadPage(route: route, client: client, navigator: navigator, openAgent: {}), animated: true)
        }

        let host: UIViewController
        let chat: AlfonChatViewController
        var pages: HomePages?
        switch mount {
        case .home:
            chat = AlfonChatViewController(agentLabel: "CKIOS", session: "a", sender: ReadOnlyChatSender(), client: client,
                harness: "opencode2", levelWiring: ChatLevelWiring(agentID: Self.a, profile: profile, stores: stores),
                copies: .scratch, isForeground: { true }, readOnly: true)
            chat.pushPeerThread = push
            let provider = HomePages(chat: chat)
            pages = provider
            let home = HomeViewController(pageProvider: provider)
            home.setFleet([DockItem(agentID: Self.a, displayName: "CKIOS", avatar: nil, waitingCount: 0, isBlocking: false)],
                focusedID: Self.a, mainAgentID: Self.a)
            host = home
            navigation.setViewControllers([home], animated: false)
        case .pushed:
            let screen = ConversationScreenController(label: "CKIOS", session: "a", sender: ReadOnlyChatSender(), client: client,
                harness: "opencode2", copies: .scratch, readOnly: true,
                levelWiring: ChatLevelWiring(agentID: nil, profile: profile, stores: stores),
                referenceDirectory: directory, pushPeerThread: push)
            chat = screen.chat
            host = screen
            navigation.setViewControllers([UIViewController(), screen], animated: false)
        }
        chat.toolPageDirectory = directory
        let mounted = try await Window(root: navigation)
        defer { mounted.close(); withExtendedLifetime(pages) {} }
        if let home = host as? HomeViewController {
            home.restoreSelection(.init(agentID: Self.a, section: .alfonsos, pane: .chat))
        }
        try #require(chat.levelWiring.agentID == Self.a)

        let window = mounted.window
        func button(to peer: String) -> UIControl? {
            callButtons(in: chat.view).first { $0.accessibilityLabel?.contains(" to \(peer),") == true }
        }
        try #require(await eventually {
            window.layoutIfNeeded()
            return button(to: "b") != nil && button(to: "c") != nil
        }, "Mounted rows: \(callButtons(in: chat.view).compactMap(\.accessibilityLabel))")
        let toB = try #require(button(to: "b"))
        try tap(toB, in: window)
        await chat.toolPageOpenTask?.value
        let page = try #require(navigation.topViewController as? PeerThreadPage)
        try #require(await eventually { page.didPlaceInitial && navigation.transitionCoordinator == nil })
        #expect(routes == [PeerThreadRoute(computerKey: client.computerID, agentID: Self.a, otherAgentID: Self.b,
            agentName: "CKIOS", otherName: "ALF")])
        #expect(client.calls.filter { $0.method == FedOperation.peerThread.rawValue }
            .map { [$0.members["agent_a"], $0.members["agent_b"]] } == [[Self.a, Self.b]])
        #expect(page.focus.isEmpty)
        #expect(chat.presentedViewController == nil)
        let heading = try #require(page.bar?.accessibilityElements?[1] as? UILabel)
        #expect(heading.text == "CKIOS ⇄ ALF")
        let title = UIKitComparison.accessibility(in: window).first { $0.readingOrder == 1 }
        #expect(title?.label == "CKIOS and ALF")
        let back = try #require(chatLevelControls(in: page.view).first { $0.accessibilityLabel == "Back" })
        try tap(back, in: window)
        try #require(await eventually {
            navigation.topViewController === host && navigation.transitionCoordinator == nil && button(to: "b") != nil
        })
        #expect(chat.view.window === window)
        #expect(button(to: "c") != nil)
    }

    @Test func wakeCardThreadTitlePutsTheCardOwnerFirst() throws {
        let wake = ReceivedPeerMessage(id: "wake-message", sender: .init(id: Self.b, displayName: "ALF"),
            recipient: .init(id: Self.a, displayName: "CKIOS"), arrivedAt: 1_000, excerpt: "Try the amber preview.")
        let route = PeerThreadRoute(message: wake, computerKey: nil, agentName: "Fallback")
        let page = PeerThreadPage(route: route, client: nil, openAgent: {})
        page.loadViewIfNeeded()
        let heading = try #require(page.bar?.accessibilityElements?[1] as? UILabel)
        #expect(heading.text == "CKIOS ⇄ ALF")
        #expect(heading.accessibilityLabel == "CKIOS and ALF")
        #expect(page.focus == "wake-message")
    }

    @Test func mountedPeerThreadRendersInLightDarkAndLargestText() async throws {
        let client = try conversationComputer([])
        let folder = try TestRenders.folder("their-conversation")
        let geometries: [CGSize?] = UIDevice.current.userInterfaceIdiom == .pad
            ? [CGSize(width: 820, height: 1180), CGSize(width: 1180, height: 820)] : [nil]
        for geometry in geometries {
            for style in [UIUserInterfaceStyle.light, .dark] {
                for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    let route = PeerThreadRoute(computerKey: client.computerID, agentID: Self.a, otherAgentID: Self.b,
                        agentName: "CKIOS", otherName: "ALF")
                    let page = PeerThreadPage(route: route, client: client, openAgent: {})
                    let mounted = try await Window(root: page, style: style, category: category, geometry: geometry)
                    defer { mounted.close() }
                    let window = mounted.window
                    try #require(await eventually {
                        window.layoutIfNeeded()
                        return page.didPlaceInitial && !page.isMeasuringRows && page.list.numberOfItems(inSection: 0) == 4
                    })
                    let ax = UIKitComparison.accessibility(in: window)
                    let title = try #require(ax.first { $0.label == "CKIOS and ALF" })
                    let subtitle = try #require(ax.first { $0.label == "Their conversation" })
                    #expect(subtitle.readingOrder == title.readingOrder + 1)
                    let subtitleFrame = try #require(subtitle.frame)
                    let titleFrame = try #require(title.frame)
                    #expect(subtitleFrame.minY >= titleFrame.maxY)
                    let stem = "\(Int(window.bounds.width))x\(Int(window.bounds.height))-\(style == .light ? "light" : "dark")-\(category == .large ? "default" : "axxxl")"
                    let cuts = UIKitComparison.truncations(in: window)
                    #expect(cuts.isEmpty, "\(stem): \(cuts.map(\.description))")
                    if let folder {
                        let capture = try UIKitComparison.capture(window)
                        try capture.png.write(to: folder.appendingPathComponent("\(stem).png"), options: .atomic)
                        try capture.writeAccessibility(to: folder, named: stem)
                    }
                }
            }
        }
    }
}

private extension TheirConversationTests {
    nonisolated static let a = "agent_conversation_a"
    nonisolated static let b = "agent_conversation_b"
    nonisolated static let c = "agent_conversation_c"

    func makeChat(client: any ManagementClient, ownID: String?) throws -> AlfonChatViewController {
        let profile = UserProfileStore(computers: { [] })
        let stores = ChatLevelWiring.Stores(table: try ChatLevelTestSupport.table())
        return AlfonChatViewController(agentLabel: "CKIOS", session: "a", sender: ReadOnlyChatSender(), client: client,
            harness: "opencode2", levelWiring: ChatLevelWiring(agentID: ownID, profile: profile, stores: stores),
            copies: .scratch, isForeground: { false }, readOnly: true)
    }

    func directory(runningB: Bool = true) -> AgentCreatureDirectory {
        let directory = AgentCreatureDirectory()
        var agents: [AgentCreatureDirectory.Agent] = [
            .init(agentID: Self.a, name: "CKIOS", harness: "opencode2", session: "a", creature: nil),
            .init(agentID: Self.c, name: "Other", harness: "broca", session: "c", creature: nil),
        ]
        if runningB {
            agents.append(.init(agentID: Self.b, name: "ALF", harness: "pi", session: "b", creature: nil))
        }
        directory.update(agents)
        return directory
    }

    func sentCall(to recipient: String, ordinal: Int64) -> AgentToolCall {
        let key = "send-\(ordinal)"
        let arguments = """
            {"session_id":"\(recipient)","agent":"Message to \(recipient)","message":"Read the preview"}
            """
        return AgentToolCall(name: "peer_send", argumentsJSON: arguments, argumentsTruncated: false, outputBytes: nil,
            index: 0, schemaPin: key, input: arguments, callKey: key, partKey: key, messageOrdinal: ordinal)
    }

    func sentRow(_ call: AgentToolCall) -> AlfonChatEntry {
        .fold(.init(id: call.callKey ?? call.name, style: .call, title: "Message to \(call.messageOrdinal ?? 0)",
                    symbol: "bubble.left", call: call))
    }

    /// The one message that holds `calls`, as the read of a whole message brings it.
    func transcript(_ calls: [AgentToolCall]) throws -> String {
        let messages: [[String: Any]] = calls.map { call in
            let summary: [String: Any] = ["name": call.name, "arguments": call.argumentsJSON,
                "argumentsTruncated": call.argumentsTruncated, "schemaPin": call.schemaPin ?? "",
                "callKey": call.callKey ?? "", "partKey": call.partKey ?? "",
                "input": ToolCallJSON.decode(call.input ?? "{}") as? [String: Any] ?? [:]]
            return ["ordinal": call.messageOrdinal ?? 0, "messageId": call.callKey ?? "", "role": "assistant",
                    "toolCalls": [summary]]
        }
        return try #require(ToolCallJSON.encode(["result": ["messages": messages, "version": "their-conversation",
            "diagnostics": ["deltaRead": "scan", "identity": "durable", "invalidation": "none"]]]))
    }

    func installPage(id: String, for call: AgentToolCall, in chat: AlfonChatViewController) throws {
        let version = try #require(PushAppDelegate.richUIVersion)
        let catalog = try #require(version.toolCatalog)
        let json = try #require(ToolCallJSON.encode([
            "schema": "occipital.template/1", "profile": "tool_page", "executionDialect": version.executionDialect,
            "catalog": ["version": catalog.version, "digest": "sha256:\(catalog.digest)"], "reads": [],
            "source": #"<AppPage id="\#(id)" />"#,
        ]))
        let digest = ToolDisplayCache.digest(json)
        let view = ToolDisplayView(json: try #require(ToolCallJSON.encode(["page": digest])), revision: 0)
        let pin = try #require(call.schemaPin)
        chat.toolDisplay.restore(ToolDisplayCache(views: [pin: view], templates: [digest: json]))
    }

    /// The rows of calls, and of messages to other Alfonsos, which draw as
    /// arrival rows the other way.
    func callButtons(in view: UIView) -> [UIControl] {
        chatLevelControls(in: view).filter { ["chat-fold-call", "chat-arrival"].contains($0.accessibilityIdentifier) }
    }

    func tap(_ control: UIControl, in window: UIWindow) throws {
        window.layoutIfNeeded()
        let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = window.hitTest(point, with: nil)
        try #require(control.isEnabled && (hit === control || hit?.isDescendant(of: control) == true),
                     "\(control.accessibilityLabel ?? "The control") did not receive a tap at \(point)")
        control.sendActions(for: .touchUpInside)
    }

    final class HomePages: HomePageProviding {
        let chat: AlfonChatViewController
        init(chat: AlfonChatViewController) { self.chat = chat }
        func boardController(for agentID: String) -> UIViewController { UIViewController() }
        func chatController(for agentID: String) -> UIViewController { chat }
    }

    @MainActor final class Window {
        let window: UIWindow
        private weak var previous: UIWindow?

        init(root: UIViewController, style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
             geometry: CGSize? = nil) async throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            previous = scene.keyWindow
            window = UIWindow(windowScene: scene)
            window.frame = scene.effectiveGeometry.coordinateSpace.bounds
            if let geometry { window.frame.size = geometry }
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            do {
                try await AppearanceProbe().show(root, in: window)
            } catch {
                close()
                throw error
            }
        }

        func close() {
            window.isHidden = true
            previous?.makeKey()
        }
    }

    /// A computer with this chat, and with a conversation between two Fonsos.
    func conversationComputer(_ entries: [ChatListSample]) throws -> ChatListComputer {
        let texts = [
            "Can you compare the amber and blue previews? I’m most interested in whether we lose the lighthouse beam in the fog.",
            "Amber is warmer and the beam still reads clearly. The blue version keeps a little more detail around the pier.",
            "I’ll keep amber and leave the path markers cool. Any of the labels hard to read?",
            "All eight are clear in the new preview. The smaller labels on the pier hold up, too.",
        ]
        let time = try #require(Calendar.current.date(bySettingHour: 11, minute: 50, second: 0, of: Date()))
        let messages: [[String: Any]] = texts.enumerated().map { index, text in
            let outgoing = index.isMultiple(of: 2)
            return ["id": "preview-\(index)", "fromAgentId": outgoing ? Self.a : Self.b, "toAgentId": outgoing ? Self.b : Self.a,
                "body": text, "sentAt": Int64(time.timeIntervalSince1970 + Double(index * 60)) * 1_000, "read": true]
        }
        let computer = ChatListComputer(entries + [.chat(isWorking: false)])
        computer.answer(.peerThread, try #require(ToolCallJSON.encode(["messages": Array(messages.reversed())])))
        return computer
    }
}
