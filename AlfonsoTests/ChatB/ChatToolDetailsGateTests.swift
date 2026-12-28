import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ChatToolDetailsGateTests {
    @Test func aVisibleFoldReadsOnlyWithTokensOrSealAndCancelsWhenBothAreOff() async throws {
        let client = GateClient()
        let table = try #require(ChatLevelsTable.load())
        let domain = "ChatToolDetailsGate.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: scratch)
        }
        ChatLevelStore(defaults: defaults, table: table).pick("activity", for: "agent")
        let wiring = ChatLevelWiring(agentID: "agent", profile: UserProfileStore(computers: { [] }),
            stores: .init(table: table, defaults: defaults, tuningFile: scratch.appendingPathComponent("tuning")))
        let chat = AlfonChatViewController(agentLabel: "Harbour", session: domain,
            sender: LiveAlfonChatSender(client: client, session: domain), client: client, harness: "pi",
            levelWiring: wiring, store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
            copies: ChatListCopies(directory: scratch.appendingPathComponent("chat")),
            isForeground: { true }, readOnly: true, sessionRunner: "runner")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = chat
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            Task { await client.release() }
        }
        let sheet = try #require(wiring.makeSheet(agentName: "Harbour"))
        sheet.loadViewIfNeeded()
        func pick(_ level: String) throws {
            let button = try #require(ToolRowSamples.descendants(sheet.view, UIButton.self).first {
                $0.accessibilityIdentifier == "chat-detail.level.\(level)"
            })
            button.sendActions(for: .touchUpInside)
        }
        try #require(await ChatScreenSupport.eventually {
            window.layoutIfNeeded()
            return chat.toolDetailsPageVisible && chat.drawnRows.contains {
                if case .fold(let row) = $0 { row.expanded == false } else { false }
            }
        })
        let stretch = try #require(chat.drawnRows.compactMap { entry -> ChatFoldLine? in
            if case .fold(let row) = entry, row.expanded == false { row } else { nil }
        }.first)
        chat.toggleChatStretch(stretch.id, open: true)
        try #require(await ChatScreenSupport.eventually {
            window.layoutIfNeeded()
            return chat.collectionController.drawnEntriesForTesting.contains {
                if case .fold(let row) = $0 { row.call?.partKey == "actual-part" } else { false }
            }
        })
        chat.updateToolDetailsVisibility()
        await WatchTestSupport.settle()
        #expect(await client.requests.isEmpty)

        try pick("work")
        #expect(wiring.values?.tokens == false && wiring.values?.seal == true)
        try #require(await WatchTestSupport.eventually { await client.requests == [["answer"]] })
        try pick("activity")
        try #require(await WatchTestSupport.eventually { await client.cancelled == 1 })
        await client.release()
        await WatchTestSupport.settle()
        #expect(await client.requests == [["answer"]])
        let call = AgentToolCall(name: "read", argumentsJSON: "{}", argumentsTruncated: false,
                                 index: 0, partKey: "actual-part")
        #expect(chat.toolContextDetails.details(for: call, messageID: "answer") == nil)

        try pick("everything")
        try #require(await ChatScreenSupport.eventually {
            window.layoutIfNeeded()
            return chat.toolContextDetails.details(for: call, messageID: "answer")?.tokens == 1_234
        })
        #expect(await client.requests == [["answer"], ["answer"]])
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func aHundredResultsFillOnlyMatchingReservedSlots(size: UIContentSizeCategory) async throws {
        let store = ToolContextDetailsStore()
        let width: CGFloat = 352
        let ids = (0..<100).map { "m\($0)" }
        let rows = try ids.map { id in
            let call = AgentToolCall(name: "read", argumentsJSON: "{}", argumentsTruncated: false,
                                     index: 0, callKey: "wrong", partKey: "p")
            let entry = AlfonChatEntry.fold(.init(id: id, style: .call, title: "harbour.md", details: ["Notes"],
                symbol: "doc.text", call: call,
                facts: .init(messageID: id, showsTime: true, duration: "43 ms", showsTokens: true, showsSeal: true)))
            let height = TranscriptRowView.height(entry: entry, width: width, showsToolDetails: true, runOutcomeSize: size)
            let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height))
            row.traitOverrides.preferredContentSizeCategory = size
            row.render(entry: entry, toolDetails: store) { _ in }
            row.layoutIfNeeded()
            // Time stands over what the result costs, each in its own label.
            let label = try #require(ToolRowSamples.descendants(row, UILabel.self).first {
                $0.accessibilityIdentifier == "chat-fold-call-facts"
            })
            let time = try #require(ToolRowSamples.descendants(row, UILabel.self).first {
                $0.accessibilityIdentifier == "chat-fold-call-time"
            })
            let control = try #require(ToolRowSamples.descendants(row, UIControl.self).first {
                $0.accessibilityIdentifier == "chat-fold-call"
            })
            #expect(time.text == "43 ms" && label.text?.isEmpty != false)
            #expect(time.bounds.width > 0 && time.bounds.height > 0)
            return (row: row, label: label, control: control, lineBounds: label.bounds, rowBounds: control.bounds)
        }
        let messages: [[String: Any]] = ids.enumerated().map { index, id in
            let ignored: [String: Any] = ["kind": "text", "part_ref": ["part_key": "p"], "state": "stamped", "tokens": 777]
            let wrongPart: [String: Any] = ["kind": "tool", "part_ref": ["part_key": "wrong"], "state": "stamped", "tokens": 888]
            var part: [String: Any] = ["kind": "tool", "part_ref": ["part_key": "p"], "state": "stamped", "tokens": 1_234]
            switch index {
            case 1: part["tokens"] = nil; part["state"] = "live"
            case 2: part["not_sent"] = true; part["tokens"] = 0
            case 3: part["state"] = "dropped"; part["tokens"] = nil
            case 4: part["source"] = "estimate"; part["tokens"] = Int64.max
            default: break
            }
            return ["message_id": id, "items": [part, ignored, wrongPart]]
        }
        let reply = try MagicContextReads.contextStates(JSONSerialization.data(withJSONObject: [
            "state": "ready", "version": "v1", "messages": messages,
        ]))
        store.apply(reply, requested: ids)
        try #require(await ChatScreenSupport.eventually { rows.last?.label.text == "1,234 tok" })

        for (index, row) in rows.enumerated() {
            row.row.layoutIfNeeded()
            switch index {
            case 1: #expect(row.label.text?.isEmpty != false)
            // As on the desktop: a result never sent says so where its cost
            // would be, and keeps the seal its stamp gives it.
            case 2: #expect(row.label.text == "not sent")
            case 3: #expect(row.label.text == "dropped")
            case 4: #expect(row.label.text == "~9,223,372,036,854,775,807 tok")
            default: #expect(row.label.text == "1,234 tok")
            }
            #expect((row.control.accessibilityLabel?.contains("Stamped: to be dropped") == true) == ![1, 3].contains(index))
            #expect(row.control.bounds == row.rowBounds)
            #expect(row.label.bounds == row.lineBounds)
        }
        store.update(enabled: true, onScreen: true, page: 1, visibleIDs: ids) { _, _ in
            throw ManagementCallError(message: "Unavailable", code: "unknown_method")
        }
        try #require(await ChatScreenSupport.eventually { rows.allSatisfy { $0.label.text?.isEmpty != false } })
        for row in rows {
            row.row.layoutIfNeeded()
            #expect(row.label.bounds == row.lineBounds)
            #expect(row.control.bounds == row.rowBounds)
            #expect(row.control.accessibilityLabel?.contains("Stamped: to be dropped") == false)
        }
    }

    @Test(.enabled(if: TestRenders.isEnabled))
    func renderMountedContextFacts() async throws {
        let output = try #require(try TestRenders.folder("context-facts"))
        let table = try #require(ChatLevelsTable.load())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for level in ["everything", "work"] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    let domain = "ChatToolFactsRender.\(UUID())"
                    let defaults = try #require(UserDefaults(suiteName: domain))
                    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
                    defer {
                        defaults.removePersistentDomain(forName: domain)
                        try? FileManager.default.removeItem(at: scratch)
                    }
                    ChatLevelStore(defaults: defaults, table: table).pick(level, for: "render")
                    let client = GateClient(chat: try Self.renderChat(), contextReply: Self.renderContext)
                    let screen = ConversationScreenController(label: "CORAL", session: domain,
                        sender: LiveAlfonChatSender(client: client, session: domain), client: client, harness: "pi",
                        store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
                        copies: ChatListCopies(directory: scratch.appendingPathComponent("chat")),
                        levelWiring: ChatLevelWiring(agentID: nil, profile: UserProfileStore(computers: { [] }),
                            stores: .init(table: table, defaults: defaults, tuningFile: scratch.appendingPathComponent("tuning"))))
                    let chat = screen.chat
                    chat.levelWiring.resolveAgentID("render")
                    chat.sessionRunner = "render-runner"
                    let window = UIWindow(windowScene: scene)
                    window.overrideUserInterfaceStyle = style
                    window.rootViewController = UINavigationController(rootViewController: screen)
                    window.rootViewController?.traitOverrides.preferredContentSizeCategory = size
                    window.makeKeyAndVisible()
                    defer { window.isHidden = true }
                    let stampedCall = AgentToolCall(name: "edit", argumentsJSON: "{}", argumentsTruncated: false,
                                                    index: 0, partKey: "edit")
                    try #require(await ChatScreenSupport.eventually {
                        window.layoutIfNeeded()
                        let standing = chat.drawnRows.contains { entry in
                            if case .fold(let row) = entry { return row.call?.callKey == "c6" }
                            return false
                        }
                        return standing && chat.toolContextDetails.details(for: stampedCall, messageID: "calls")?.isStamped == true
                    })
                    let styleName = style == .light ? "light" : "dark"
                    let sizeName = size == .large ? "default" : "axxxl"
                    let prefix = "\(level)-\(styleName)-\(sizeName)"
                    var actual = Set<String>()
                    var drewSeal = false
                    func visibleCalls() -> [UIControl] {
                        chat.collectionView.visibleCells.flatMap { ToolRowSamples.descendants($0, UIControl.self) }
                            .filter { $0.accessibilityIdentifier == "chat-fold-call" }
                    }
                    func capture(_ name: String) throws {
                        window.layoutIfNeeded()
                        let views = visibleCalls()
                        actual.formUnion(views.compactMap(\.accessibilityLabel))
                        for label in views.flatMap({ ToolRowSamples.descendants($0, UILabel.self) })
                            where label.text == "HarborPalette.swift" || label.text == "HarborPaletteTests.swift" {
                            #expect(label.numberOfLines == 1)
                        }
                        for view in views {
                            let images = ToolRowSamples.descendants(view, UIImageView.self)
                                .filter { !$0.isHidden && $0.image != nil }
                            #expect(images.contains { $0.frame.midX < view.bounds.midX }, "a call's row begins with its tool's icon")
                            guard view.accessibilityLabel?.contains("Stamped: to be dropped") == true else { continue }
                            drewSeal = drewSeal || images.contains { $0.frame.midX > view.bounds.midX }
                        }
                        let shot = try UIKitComparison.capture(window)
                        try shot.png.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
                        try shot.writeAccessibility(to: output, named: name)
                    }
                    let collection = try #require(chat.collectionView)
                    collection.sticksToBottom = false
                    let top = -collection.adjustedContentInset.top
                    let bottom = max(top, collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom)
                    collection.setContentOffset(CGPoint(x: 0, y: top), animated: false)
                    try #require(await ChatScreenSupport.eventually {
                        window.layoutIfNeeded()
                        return visibleCalls().contains { $0.accessibilityLabel?.contains("Stamped: to be dropped") == true }
                    })
                    let expectedFacts = level == "everything"
                        ? ["43 ms, 196 tok", "162 ms, 381 tok", "70 ms, ~1,234 tok", "38 ms, dropped", "3.2 s, 187 tok"] : []
                    try capture(prefix)
                    if bottom - top > 1 {
                        collection.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
                        // Calls that come into view ask for their facts then,
                        // and the answer lands a moment later.
                        try #require(await ChatScreenSupport.eventually {
                            window.layoutIfNeeded()
                            let labels = actual.union(visibleCalls().compactMap(\.accessibilityLabel))
                            return expectedFacts.allSatisfy { facts in labels.contains { $0.contains(facts) } }
                        })
                        try capture(prefix + "-tail")
                    }
                    #expect(actual.count == 6)
                    #expect(actual.filter { $0.contains("Stamped: to be dropped") }.count == 1)
                    #expect(drewSeal, "The stamped call draws its seal at the row's end")
                    if level == "everything" {
                        for facts in expectedFacts {
                            #expect(actual.contains { $0.contains(facts) })
                        }
                        #expect(actual.contains { $0.contains("not-read.md") && $0.contains("18 ms") && !$0.contains("tok") })
                    } else {
                        #expect(actual.allSatisfy { !$0.contains(" tok") && !$0.contains(", dropped") })
                    }
                }
            }
        }
    }

    /// The chat of the render: a question, six calls and the answer. The
    /// command among them has a record that says how long it took.
    private static func renderChat() throws -> ChatListComputer {
        let messages = AgentTranscriptDecoder.decode(try ToolDisplayWire.object(Data(#"""
    {"messages":[
      {"ordinal":1,"messageId":"ask","role":"user","text":"Can you warm up the evening harbor preview? Keep the lighthouse beam readable."},
      {"ordinal":2,"messageId":"calls","role":"assistant","text":"","toolCalls":[
        {"name":"read","callKey":"c1","partKey":"read","startedAtMs":1000,"finishedAtMs":1043,"input":{"path":"Notes/harbor-review.md","startLine":1,"endLine":18}},
        {"name":"edit","callKey":"c2","partKey":"edit","startedAtMs":2000,"finishedAtMs":2162,"input":{"path":"Sources/Harbor/HarborPalette.swift"}},
        {"name":"read","callKey":"c3","partKey":"estimate","startedAtMs":3000,"finishedAtMs":3070,"input":{"path":"Tests/HarborTests/HarborPaletteTests.swift","startLine":40,"endLine":90}},
        {"name":"read","callKey":"c4","partKey":"drop","startedAtMs":4000,"finishedAtMs":4038,"input":{"path":"Notes/harbor-old.md","startLine":1,"endLine":28}},
        {"name":"read","callKey":"c5","partKey":"not-sent","startedAtMs":5000,"finishedAtMs":5018,"input":{"path":"Notes/not-read.md"}},
        {"name":"bash","callKey":"c6","schemaPin":"fixture:bash","partKey":"command","startedAtMs":6000,"finishedAtMs":9200,"input":{"command":"swift run preview --scene harbor"},"content":"Wrote harbor-comparison.png"}
      ]},
      {"ordinal":3,"messageId":"done","role":"assistant","text":"The amber preview is ready. The lighthouse still stands out."}
    ]}
    """#.utf8))).messages
        let samples = ChatListSample.page(messages).map { sample -> ChatListSample in
            guard sample.raw["part"] as? String == "command" else { return sample }
            return sample.with(["completion": ["exitCode": 0, "durationMs": 3_200, "outcome": "success"]])
        }
        return ChatListComputer(samples + [.chat(isWorking: false)])
    }

    private static let renderContext = Data(#"""
    {"state":"ready","version":"facts-render-v1","messages":[{"message_id":"calls","items":[
      {"kind":"tool","part_ref":{"part_key":"read"},"state":"live","tokens":196},
      {"kind":"tool","part_ref":{"part_key":"edit"},"state":"stamped","tokens":381},
      {"kind":"tool","part_ref":{"part_key":"estimate"},"state":"live","tokens":1234,"source":"estimate"},
      {"kind":"tool","part_ref":{"part_key":"drop"},"state":"dropped"},
      {"kind":"tool","part_ref":{"part_key":"not-sent"},"state":"live","tokens":0,"not_sent":true},
      {"kind":"tool","part_ref":{"part_key":"command"},"state":"live","tokens":187}
    ]}]}
    """#.utf8)

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ALFONSO_CONTEXT_STATES_PROFILE"] == "1"))
    func profileMountedReplyApply() async throws {
        let count = 10_000
        let messageIDs = (0..<count).map { "profile-\($0)" }
        let samples = messageIDs.enumerated().map { index, id -> ChatListSample in
            var sample = ChatListSample.call("read", message: index + 1, input: ["path": "Notes/harbour.md"],
                                             ["callKey": "call-\(index)", "startedAtMs": 1_000, "finishedAtMs": 1_043])
            sample.raw["message"] = id
            sample.raw["part"] = "read-part"
            return sample
        }
        let newIDs = Array(messageIDs.suffix(ToolContextDetailsStore.maxMessages))
        func reply(tokens: Int, state: String) throws -> ToolContextStatesReply {
            try MagicContextReads.contextStates(JSONSerialization.data(withJSONObject: [
                "state": "ready", "messages": newIDs.map { id in
                    ["message_id": id, "items": [["kind": "tool", "state": state, "tokens": tokens,
                        "part_ref": ["part_key": "read-part"]]]]
                },
            ]))
        }
        let replies = [try reply(tokens: 1_234, state: "stamped"), try reply(tokens: 5_678, state: "live")]
        let client = GateClient(chat: ChatListComputer(samples, atOnce: count))
        let table = try #require(ChatLevelsTable.load())
        let domain = "ChatToolDetailsProfile.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(domain)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: scratch)
        }
        ChatLevelStore(defaults: defaults, table: table).pick("everything", for: "agent")
        let wiring = ChatLevelWiring(agentID: "agent", profile: UserProfileStore(computers: { [] }),
            stores: .init(table: table, defaults: defaults, tuningFile: scratch.appendingPathComponent("tuning")))
        let chat = AlfonChatViewController(agentLabel: "Harbour", session: domain,
            sender: LiveAlfonChatSender(client: client, session: domain), client: client, harness: "pi",
            levelWiring: wiring, store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
            copies: ChatListCopies(directory: scratch.appendingPathComponent("chat")),
            isForeground: { true }, readOnly: true)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = chat
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try #require(await ChatScreenSupport.eventually {
            window.layoutIfNeeded()
            return chat.heldMessages.count == count
                && !chat.collectionView.visibleCells.isEmpty
        })
        let labels = chat.collectionView.visibleCells.flatMap { ToolRowSamples.descendants($0, UILabel.self) }
            .filter { $0.accessibilityIdentifier == "chat-fold-call-facts" }
        // A call row shows its time in its own label; this one holds tokens.
        try #require(!labels.isEmpty && labels.allSatisfy { $0.text?.isEmpty != false })

        var readings: [Double] = []
        for sample in 0..<101 {
            let expected = sample.isMultiple(of: 2) ? "1,234 tok" : "5,678 tok"
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            chat.toolContextDetails.apply(replies[sample % replies.count], requested: newIDs)
            for _ in 0..<100 {
                if labels.allSatisfy({ $0.text == expected }) { break }
                await Task.yield()
            }
            window.layoutIfNeeded()
            for label in labels { label.layer.displayIfNeeded() }
            let end = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            try #require(labels.allSatisfy { $0.text == expected })
            readings.append(Double(end - start) / 1e6)
        }
        let sorted = readings.sorted()
        let p99 = sorted[Int(ceil(Double(sorted.count) * 0.99)) - 1]
        print(String(format: "CONTEXT_STATES_PROFILE rows=%d batch=%d visible=%d samples=%d p50_ms=%.3f p99_ms=%.3f worst_ms=%.3f first_ms=%.3f",
                     count, newIDs.count, labels.count, sorted.count, sorted[sorted.count / 2], p99, sorted[sorted.count - 1], readings[0]))
    }
}

private actor GateClient: ManagementClient {
    private let chat: ChatListComputer
    private let contextReply: Data?
    private(set) var requests: [[String]] = []
    private(set) var cancelled = 0
    private var held: CheckedContinuation<Void, Never>?

    init(chat: ChatListComputer? = nil, contextReply: Data? = nil) {
        var call = ChatListSample.call("read", message: 2, input: ["path": "Notes/harbour.md"], ["callKey": "not-the-part-key"])
        call.raw["message"] = "answer"
        call.raw["part"] = "actual-part"
        self.chat = chat ?? ChatListComputer([.person("Check the harbour.", message: 1), call, .chat(isWorking: false)])
        self.contextReply = contextReply
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        try await chat.watch(method: method, params: params)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.sessionChatRead.rawValue:
            return try await chat.call(method: method, params: params)
        case FedOperation.contextStates.rawValue:
            requests.append(params["message_ids"] as? [String] ?? [])
            if let contextReply { return contextReply }
            if requests.count == 1 {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { held = $0 }
                } onCancel: { Task { await self.recordCancellation() } }
            }
            return Data(#"""
            {"state":"ready","version":"v1","messages":[{"message_id":"answer","items":[
                {"kind":"tool","part_ref":{"part_key":"actual-part"},"state":"stamped","tokens":1234}]}]}
            """#.utf8)
        default:
            return Data("{}".utf8)
        }
    }

    private func recordCancellation() { cancelled += 1 }

    func release() {
        held?.resume()
        held = nil
    }
}
