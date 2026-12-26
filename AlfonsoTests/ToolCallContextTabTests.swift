import Testing
import UIKit
@testable import Alfonso

@MainActor
@Suite(.serialized)
struct ToolCallContextTabTests {
    @Test func currentDefinitionWordsItsParametersAndNeverInventsARemovedTool() async throws {
        let client = Client()
        defer { client.finishAll() }
        let page = show(call("read", 1), using: client)
        #expect(page.selectedTab == .view)
        #expect(client.requests.isEmpty)
        try choose(.tool, on: page)
        #expect(lines(page) == ["read", "Reading the tools for this chat…"])
        try await client.reply(0, with: fixture("01-opencode2-in-force"))
        try #require(await wait { lines(page).contains("read from aft") })
        #expect(lines(page) == [
            "read", "from aft · ~71 tokens in every request",
            "This is the tool as it is now. It may not be the tool as it was when the call ran.",
            "What the Fonso is told", "read from aft", "Parameters", "alpha_param · integer", "zeta_param · string",
        ])

        let oldBash = show(call("bash", 2), using: client)
        try choose(.tool, on: oldBash)
        try await client.reply(1, with: fixture("02-opencode2-pending"))
        try #require(await wait { lines(oldBash).contains("bash from aft") })
        hide(oldBash)
        let removed = show(call("bash", 2), using: client)
        try choose(.tool, on: removed)
        try await client.reply(2, with: fixture("03-opencode2-applied"))
        try #require(await wait { status(removed) == "This tool isn't in the chat's tools now." })
        #expect(lines(removed) == ["bash", "This tool isn't in the chat's tools now."])
    }

    @Test func changesWhileReadingCoalesceAndAPlanEndsTheRetry() async throws {
        let client = Client()
        defer { client.finishAll() }
        let page = show(call("read", 1), using: client)
        try choose(.tool, on: page)
        try #require(await wait { client.requests.count == 1 })
        for _ in 0..<4 { page.toolBody.transcriptChanged() }
        await WatchTestSupport.settle()
        #expect(client.requests.count == 1)

        let notReady = try fixture("06-awaiting-plan-applied")
        try await client.reply(0, with: notReady)
        try #require(await wait { client.requests.count == 2 })
        #expect(status(page) == "This chat's tools aren't ready yet.")
        try await client.reply(1, with: notReady)
        await WatchTestSupport.settle()
        #expect(client.requests.count == 2)

        page.toolBody.transcriptChanged()
        try await client.reply(2, with: fixture("03-opencode2-applied"))
        try #require(await wait { lines(page).contains("read from aft") })
        page.toolBody.transcriptChanged()
        await WatchTestSupport.settle()
        #expect(client.requests.count == 3)
    }

    @Test func requiredParametersComeFirstAndEachGroupIsSortedByName() async throws {
        let client = Client()
        defer { client.finishAll() }
        let page = show(call("read", 1), using: client)
        try choose(.tool, on: page)
        let reply = """
            {"result":{"generation":0,"system":{"text":""},"asPlanned":true,"tools":[{"name":"read",
            "provider":"functions","description":"Read a file.","tokens":{"count":208,"exact":false},
            "inputSchema":{"type":"object","required":["zPath","mRoot"],"properties":{
            "endLine":{"type":"integer"},"zPath":{"type":"string"},
            "aLimit":{"type":"integer"},"mRoot":{"type":"string"}}}}]}}
            """
        try await client.reply(0, with: Data(reply.utf8))
        try #require(await wait { lines(page).contains("Parameters") })
        #expect(Array(lines(page).suffix(4)) == [
            "mRoot · string · Required", "zPath · string · Required", "aLimit · integer", "endLine · integer",
        ])
    }

    @Test func anOldNotReadyAfterANewerPlanNeverPaintsTheCurrentCall() async throws {
        let client = Client()
        defer { client.finishAll() }
        let first = call("bash", 1), second = call("read", 2)
        let page = show(first, using: client, history: try history([first, second]))
        try choose(.tool, on: page)
        try #require(await wait { client.requests.count == 1 && button("next", on: page)?.isEnabled == true })
        page.toolBody.transcriptChanged()
        try #require(button("next", on: page)).sendActions(for: .touchUpInside)
        try await client.reply(1, with: fixture("03-opencode2-applied"))
        try #require(await wait { lines(page).contains("read from aft") })

        try await client.reply(0, with: fixture("06-awaiting-plan-applied"))
        try #require(await wait { client.cancelledCompletions == [0] })
        await WatchTestSupport.settle()
        #expect(lines(page).contains("read from aft"))
        #expect(status(page) == nil)
        #expect(client.requests.count == 2)
    }

    @Test func goingBackToACallWaitsForItsCancelledReadToLeave() async throws {
        let client = Client()
        defer { client.finishAll() }
        let first = call("read", 1), second = call("bash", 2)
        let page = show(first, using: client, history: try history([first, second]))
        try choose(.tool, on: page)
        try #require(await wait { client.requests.count == 1 && button("next", on: page)?.isEnabled == true })
        try #require(button("next", on: page)).sendActions(for: .touchUpInside)
        try #require(await wait { client.requests.count == 2 })
        try #require(button("previous", on: page)).sendActions(for: .touchUpInside)
        await WatchTestSupport.settle()
        #expect(client.requests.count == 2)

        try await client.reply(0, with: fixture("06-awaiting-plan-applied"))
        try #require(await wait { client.requests.count == 3 })
        #expect(status(page) == "Reading the tools for this chat…")
        try await client.reply(2, with: fixture("03-opencode2-applied"))
        try #require(await wait { lines(page).contains("read from aft") })
    }

    @Test(arguments: [
        ("05-no-plan", "This chat has no tool list yet."),
        ("10-broca-no-plan", "This chat has no tool list yet."),
        ("07-pi-unsupported", "This Fonso doesn't show its tools."),
        ("12-too-large-runner", "The tool list is too large to show."),
        ("13-too-large-reply", "The tool list is too large to show."),
        ("", "Studio doesn't show the current tools."),
    ])
    func terminalLinesAreLocalAndNeverReadAgainForThisCallInTheSheet(_ vector: String, _ line: String) async throws {
        let client = Client(granted: !vector.isEmpty)
        defer { client.finishAll() }
        let first = call("read", 1), second = call("bash", 2)
        let page = show(first, using: client, history: try history([first, second]))
        try choose(.tool, on: page)
        if !vector.isEmpty { try await client.reply(0, with: fixture(vector)) }
        try #require(await wait { status(page) == line })
        #expect(lines(page) == ["read", line])
        page.toolBody.transcriptChanged()
        try choose(.raw, on: page)
        try choose(.tool, on: page)
        try #require(await wait { button("next", on: page)?.isEnabled == true })
        try #require(button("next", on: page)).sendActions(for: .touchUpInside)
        try #require(await wait { client.probes == 2 })
        try #require(button("previous", on: page)).sendActions(for: .touchUpInside)
        #expect(status(page) == line)
        await WatchTestSupport.settle()
        #expect(client.probes == 2)
        #expect(client.requests.count == (vector.isEmpty ? 0 : 2))
    }

    @Test func notReadyRetriesOnReselectionAndTransportFailureOnlyOnReselection() async throws {
        let client = Client()
        defer { client.finishAll() }
        let page = show(call("read", 1), using: client)
        try choose(.tool, on: page)
        try await client.reply(0, with: fixture("06-awaiting-plan-applied"))
        try #require(await wait { status(page) == "This chat's tools aren't ready yet." })
        try choose(.raw, on: page)
        page.toolBody.transcriptChanged()
        await WatchTestSupport.settle()
        #expect(client.requests.count == 1)
        try choose(.tool, on: page)
        try await client.fail(1)
        try #require(await wait { status(page) == "Couldn't read the current tools." })
        #expect(lines(page) == ["read", "Couldn't read the current tools."])

        page.toolBody.transcriptChanged()
        await WatchTestSupport.settle()
        #expect(client.requests.count == 2)
        try choose(.view, on: page)
        try choose(.tool, on: page)
        try await client.reply(2, with: fixture("08-broca-applied"))
        try #require(await wait { status(page) == nil })
        #expect(client.requests.count == 3)
    }

    @Test func anOpenSheetAsksAgainWhenTheChatChangesAndCloseInvalidatesItsRead() async throws {
        let row = call("read", 1)
        let computer = ChatListComputer(ChatListSample.page(try history([row])) + [.chat(isWorking: false)])
        let client = Client(chat: computer)
        defer { client.finishAll() }
        let screen = try ChatScreenSupport.makeScreen(client: client, session: "ses_tool_watch_\(UUID())")
        defer { close(screen) }
        let chat = screen.controller
        try #require(await wait { !chat.drawnRows.isEmpty })
        let sheet = try await open(row, on: screen)
        #expect(client.requests.isEmpty)
        try choose(.tool, on: sheet)
        try await client.reply(0, with: fixture("06-awaiting-plan-applied"))
        try #require(await wait { status(sheet) == "This chat's tools aren't ready yet." })
        #expect(client.requests == [["session": chat.session, "harness": chat.harness]])

        computer.put(.passage("One moment.", message: 2))
        try #require(await wait { client.requests.count == 2 })
        try #require(button("close", on: sheet)).sendActions(for: .touchUpInside)
        try #require(await wait { chat.presentedViewController == nil })
        try await client.reply(1, with: fixture("03-opencode2-applied"))
        try #require(await wait { client.cancelledCompletions == [1] })
        computer.put(.passage("It is done.", message: 3))
        try #require(await wait { chat.drawnRows.contains { $0.id == "e:passage:m3#0" } })
        await WatchTestSupport.settle()
        #expect(status(sheet) == "This chat's tools aren't ready yet.")
        #expect(client.requests.count == 2)

        let reopened = try await open(row, on: screen)
        try choose(.tool, on: reopened)
        try await client.reply(2, with: fixture("03-opencode2-applied"))
        try #require(await wait { lines(reopened).contains("read from aft") })
    }

    @Test func mountedToolRendersInLightDarkAndLargestTextWithoutLayoutReads() async throws {
        let output = try TestRenders.folder("call-page-tool")
        let client = Client()
        defer { client.finishAll() }
        // The render uses a read tool with descriptions for all three parameters.
        client.immediateContext = Data(Self.pictureReply.utf8)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let sizes = isPad ? [CGSize(width: 820, height: 1180), CGSize(width: 1180, height: 820)]
            : [scene.effectiveGeometry.coordinateSpace.bounds.size]
        var row = call("read", 246, arguments: #"{"path":"Sources/Harbor/HarborPalette.swift","startLine":40,"endLine":90}"#)
        row.startedAtMs = Int64(try #require(Calendar.current.date(bySettingHour: 10, minute: 42, second: 18,
                                                                 of: Date())).timeIntervalSince1970 * 1000)
        row.finishedAtMs = try #require(row.startedAtMs) + 84
        let calls = (1...326).map { $0 == 246 ? row : call("edit", Int64($0)) }
        let messages = try history(calls)
        let key = try #require(row.callKey)
        let details = ToolContextDetailsStore()
        details.apply(.init(state: "ready", version: "fixture", messages: [
            .init(messageID: key, items: [.init(kind: "tool", partRef: .init(partKey: key), state: "stamped", tokens: 816)]),
        ]), requested: [key])
        let page = ToolCallDetailViewController(call: row, author: "CKIOS", contextDetails: details, readContext: {
            try await RequestContextReply.read(using: client, harness: "opencode2", session: "ses_head")
        }, messages: { messages })
        window.frame = CGRect(origin: .zero, size: sizes[0])
        window.rootViewController = page
        window.makeKeyAndVisible()
        let position = try #require(descendants(UILabel.self, in: page.view).first { $0.accessibilityIdentifier == "call-page-position" })
        try #require(await wait { position.text == "246 of 326" })
        try choose(.tool, on: page)
        try #require(await wait { lines(page).contains("path · string · Required") })
        #expect(lines(page).filter { $0.contains(" · string") || $0.contains(" · integer") } == [
            "path · string · Required", "endLine · integer", "startLine · integer",
        ])
        #expect(descendants(UILabel.self, in: page.view).contains {
            $0.text == "10:42:18 · took 84 ms · CKIOS · 816 tokens"
        })
        if output != nil {
            // Capture the settled Tool highlight, not the animation from Raw.
            try await Task.sleep(for: .milliseconds(350))
        }
        for size in sizes {
            window.frame.size = size
            for theme in [UIUserInterfaceStyle.light, .dark] {
                window.overrideUserInterfaceStyle = theme
                for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                    window.traitOverrides.preferredContentSizeCategory = category
                    window.layoutIfNeeded()
                    try #require(await wait { page.traitCollection.userInterfaceStyle == theme
                        && page.traitCollection.preferredContentSizeCategory == category })
                    page.view.setNeedsLayout()
                    page.view.layoutIfNeeded()
                    #expect(window.bounds.size == size)
                    let stem = "\(Int(size.width))x\(Int(size.height))-\(theme == .light ? "light" : "dark")-\(category == .large ? "default" : "axxxl")"
                    let truncations = UIKitComparison.truncations(in: window)
                    #expect(truncations.isEmpty, "\(stem): \(truncations.map(\.description))")
                    if let output {
                        let capture = try UIKitComparison.capture(window)
                        try capture.png.write(to: output.appendingPathComponent("\(stem).png"), options: .atomic)
                        try capture.writeAccessibility(to: output, named: stem)
                    }
                    #expect(client.requests.count == 1)
                }
            }
        }
    }
}

private extension ToolCallContextTabTests {
    @MainActor
    final class Client: ManagementClient {
        private let granted: Bool
        private(set) var probes = 0
        private(set) var requests: [[String: String]] = []
        private(set) var cancelledCompletions: [Int] = []
        private var pending: [Int: CheckedContinuation<Data, any Error>] = [:]
        var immediateContext: Data?
        /// Serves the chat behind the sheet.
        private let chat: ChatListComputer?

        init(granted: Bool = true, chat: ChatListComputer? = nil) {
            self.granted = granted
            self.chat = chat
        }

        func isOperationAvailable(_ method: String) async -> Bool {
            guard method == FedOperation.sessionRequestContext.rawValue else { return false }
            probes += 1
            return granted
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            switch method {
            case FedOperation.sessionRequestContext.rawValue:
                let index = requests.count
                requests.append(params.compactMapValues { $0 as? String })
                if let immediateContext { return try FedManagementClient.decodeReply(body: immediateContext, method: method) }
                // Deliberately allow an answer to arrive after cancellation.
                let body = try await withCheckedThrowingContinuation { pending[index] = $0 }
                if Task.isCancelled { cancelledCompletions.append(index) }
                return try FedManagementClient.decodeReply(body: body, method: method)
            case FedOperation.sessionChatRead.rawValue:
                guard let chat else { throw ManagementCallError(message: "No chat in this fixture") }
                return try await chat.call(method: method, params: params)
            default:
                throw ManagementCallError(message: "Unexpected fixture operation: \(method)")
            }
        }

        func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
            guard let chat else { throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported) }
            return try await chat.watch(method: method, params: params)
        }

        func reply(_ index: Int, with body: Data) async throws {
            try #require(await WatchTestSupport.eventually(seconds: 5) { self.pending[index] != nil })
            let continuation = pending.removeValue(forKey: index)
            try #require(continuation).resume(returning: body)
        }

        func fail(_ index: Int) async throws {
            try #require(await WatchTestSupport.eventually(seconds: 5) { self.pending[index] != nil })
            let continuation = pending.removeValue(forKey: index)
            try #require(continuation).resume(throwing: ManagementCallError(message: "Fixture transport dropped"))
        }

        func finishAll() {
            for continuation in pending.values { continuation.resume(throwing: CancellationError()) }
            pending.removeAll()
        }
    }

    func wait(_ condition: @MainActor () -> Bool) async -> Bool {
        await ChatScreenSupport.eventually(seconds: 8, condition)
    }

    func fixture(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-request-context-v2/\(name).json")
        return try Data(contentsOf: url)
    }

    func call(_ name: String, _ ordinal: Int64, arguments: String = "{}") -> AgentToolCall {
        AgentToolCall(name: name, argumentsJSON: arguments, argumentsTruncated: false, outputBytes: nil, index: 0,
                      input: arguments, callKey: "tool-\(ordinal)", partKey: "tool-\(ordinal)", messageOrdinal: ordinal)
    }

    func turn(_ call: AgentToolCall) -> [String: Any] {
        let summary: [String: Any] = ["name": call.name, "arguments": call.argumentsJSON,
            "argumentsTruncated": call.argumentsTruncated, "callKey": call.callKey ?? "", "partKey": call.partKey ?? "",
            "startedAtMs": call.startedAtMs as Any? ?? NSNull(), "finishedAtMs": call.finishedAtMs as Any? ?? NSNull()]
        return ["ordinal": call.messageOrdinal ?? 0, "messageId": call.callKey ?? "", "role": "assistant", "toolCalls": [summary]]
    }

    func history(_ calls: [AgentToolCall]) throws -> [AgentTranscriptMessage] {
        let messages = AgentTranscriptDecoder.decode(["messages": calls.map(turn)]).messages
        try #require(messages.count == calls.count)
        return messages
    }

    func open(_ call: AgentToolCall, on screen: ChatScreenSupport.Screen) async throws -> ToolCallDetailViewController {
        await screen.controller.openToolCall(call)
        let navigation = try #require(screen.controller.presentedViewController as? UINavigationController)
        let page = try #require(navigation.topViewController as? ToolCallDetailViewController)
        try #require(await wait { page.view.window === screen.window && !navigation.isBeingPresented })
        return page
    }

    func close(_ screen: ChatScreenSupport.Screen) {
        screen.controller.dismiss(animated: false)
        screen.window.isHidden = true
        screen.window.rootViewController = nil
    }

    func show(_ call: AgentToolCall, using client: Client, history: [AgentTranscriptMessage] = []) -> ToolCallDetailViewController {
        let page = ToolCallDetailViewController(call: call, computerName: "Studio", readContext: {
            try await RequestContextReply.read(using: client, harness: "opencode2", session: "ses_head")
        }, messages: { history })
        page.loadViewIfNeeded()
        page.beginAppearanceTransition(true, animated: false)
        page.endAppearanceTransition()
        return page
    }

    func hide(_ page: ToolCallDetailViewController) {
        page.beginAppearanceTransition(false, animated: false)
        page.endAppearanceTransition()
    }

    func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(type, in: $0) }
    }

    func lines(_ page: ToolCallDetailViewController) -> [String] {
        descendants(UILabel.self, in: page.toolBody).compactMap(\.text)
    }

    func status(_ page: ToolCallDetailViewController) -> String? {
        descendants(UILabel.self, in: page.toolBody).first { $0.accessibilityIdentifier == "call-page-tool-status" }?.text
    }

    func button(_ identifier: String, on page: ToolCallDetailViewController) -> UIButton? {
        descendants(UIButton.self, in: page.view).first { $0.accessibilityIdentifier == "call-page-\(identifier)" }
    }

    func choose(_ tab: ToolCallPageTab, on page: ToolCallDetailViewController) throws {
        let control = try #require(descendants(UISegmentedControl.self, in: page.view).first)
        control.selectedSegmentIndex = tab.rawValue
        control.sendActions(for: .valueChanged)
        #expect(page.selectedTab == tab)
        #expect(page.toolBody.isHidden == (tab != .tool))
    }

    static let pictureReply = """
        {"result":{"generation":0,"system":{"text":""},"asPlanned":true,"tools":[{"name":"read",
        "provider":"functions","tokens":{"count":208,"exact":false},
        "description":"Read file contents or list directory entries. Use line numbers to read just the part you need.",
        "inputSchema":{"type":"object","required":["path"],"properties":{
        "path":{"type":"string","description":"The file or directory to read."},
        "startLine":{"type":"integer","description":"First line to read."},
        "endLine":{"type":"integer","description":"Last line to read, inclusive."}}}}]}}
        """
}
