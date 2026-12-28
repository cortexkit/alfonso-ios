import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ToolDetailsTests {
    private func reply(_ suffix: String = "") throws -> ToolContextStatesReply {
        try MagicContextReads.contextStates(MagicContextV10Samples.reply(
            "fed-phone-context-states\(suffix).json", method: .contextStates))
    }

    private func call(_ name: String, partKey: String, finish: Int64? = 2_400) -> AgentToolCall {
        AgentToolCall(name: name, argumentsJSON: "{}", argumentsTruncated: false,
                      outputBytes: nil, index: 0, callKey: "not-the-part-key", callID: "not-the-part-id",
                      partKey: partKey, startedAtMs: 1_000, finishedAtMs: finish,
                      phase: finish == nil ? .running : .answered)
    }

    private func message(_ id: String, ordinal: Int64, call: AgentToolCall) -> AgentTranscriptMessage {
        AgentTranscriptMessage(ordinal: ordinal, role: "assistant", messageID: id, text: "",
                               blockSummaries: [call.name], toolCalls: [call])
    }

    @Test func matchesBothRecordedItemsByPartKeyWithinTheirMessage() throws {
        let store = ToolContextDetailsStore()
        let ready = try reply()
        let unchanged = try reply("-unchanged")
        #expect(ready.state == "ready")
        #expect(unchanged.state == "unchanged")
        #expect(unchanged.version == ready.version)
        #expect(unchanged.messages == nil)
        store.apply(ready, requested: ["m1"])
        store.apply(unchanged, requested: ["m1"])
        let read = call("not-the-tool-name", partKey: "call-read")
        let grep = call("read", partKey: "call-grep")
        #expect(store.details(for: read, messageID: "m1") == .init(tokens: 1_500, isStamped: true))
        #expect(store.details(for: grep, messageID: "m1") == .init(tokens: 200, isStamped: false))
        #expect(store.details(for: read, messageID: "elsewhere") == nil)
        #expect(store.details(for: call("read", partKey: "other"), messageID: "m1") == nil)
    }

    @Test func formatsCompletedDurationsAndOmitsRunningOrInvalidTimes() {
        #expect(ToolDetailsView.duration(call("read", partKey: "a"), locale: Locale(identifier: "en_US")) == "1.4 s")
        #expect(ToolDetailsView.duration(call("read", partKey: "a", finish: 13_000)) == "12 s")
        #expect(ToolDetailsView.duration(call("read", partKey: "a", finish: 124_000)) == "2 min 3 s")
        #expect(ToolDetailsView.duration(call("read", partKey: "a", finish: nil)) == nil)
        #expect(ToolDetailsView.duration(call("read", partKey: "a", finish: 20)) == nil)
    }

    @Test func reservesExactlyOneLineAndDoesNotResizeWhenFactsArrive() throws {
        let store = ToolContextDetailsStore()
        let read = call("read", partKey: "call-read")
        let message = message("m1", ordinal: 1, call: read)
        let flow = ToolChipFlowView()
        let width: CGFloat = 340
        flow.configure(names: message.blockSummaries, calls: message.toolCalls, onSelect: nil)
        let off = flow.height(for: width)
        #expect(off == ToolChipView(name: "read", call: read).size(fitting: width).height.rounded(.up))
        #expect(off == ToolChipFlowView.height(names: message.blockSummaries, calls: message.toolCalls, width: width))
        flow.configure(names: message.blockSummaries, calls: message.toolCalls, toolDetails: store,
            messageIDs: [message.messageID], onSelect: nil)
        let reserved = flow.height(for: width)
        #expect(reserved == off + ToolDetailsView.reservedHeight)
        #expect(reserved == ToolChipFlowView.height(names: message.blockSummaries, calls: message.toolCalls,
            width: width, showsToolDetails: true))
        store.apply(try reply(), requested: ["m1"])
        #expect(flow.height(for: width) == reserved)
        flow.configure(names: message.blockSummaries, calls: message.toolCalls, onSelect: nil)
        #expect(flow.height(for: width) == off)
    }

    @Test func doesNotReadWhenDisabledOrOffScreen() async throws {
        let store = ToolContextDetailsStore()
        let ready = try reply()
        var sent: [[String]] = []
        let read: ToolContextDetailsStore.Read = { ids, _ in
            sent.append(ids)
            return ready
        }
        store.update(enabled: false, onScreen: true, page: 1, visibleIDs: ["m1"], read: read)
        store.update(enabled: true, onScreen: false, page: 1, visibleIDs: ["m1"], read: read)
        try await Task.sleep(for: .milliseconds(60))
        #expect(sent.isEmpty)
        store.update(enabled: true, onScreen: true, page: 1, visibleIDs: ["m1"], read: read)
        #expect(await ChatScreenSupport.eventually { sent == [["m1"]] })
    }
}

extension ToolDetailsTests {
    @Test func notSentPartsReadAsNotSentToTheModel() throws {
        // The pinned `states-not-sent.json` sample, decoded through the
        // production `context.states` path like the phone reads it.
        let notSentReply = try MagicContextReads.contextStates(MagicContextV10Samples.reply(
            "states-not-sent.json", method: .contextStates))
        #expect(notSentReply.state == "ready")
        let completed = try #require(notSentReply.messages?.first { $0.messageID == "completed-reply" })
        let sent = try #require(completed.items?.first)
        #expect(sent.notSent == false)
        #expect(sent.tokens == 6)
        let cut = try #require(notSentReply.messages?.first { $0.messageID == "cut-reply" })
        let tool = try #require(cut.items?.first { $0.kind == "tool" })
        #expect(tool.notSent == true)
        #expect(tool.tokens == 0)

        let store = ToolContextDetailsStore()
        store.apply(notSentReply, requested: ["completed-reply", "cut-reply"])
        let finished = call("read", partKey: "never-ran", finish: 2_000)
        #expect(store.details(for: finished, messageID: "cut-reply")
            == .init(tokens: 0, isStamped: false, notSent: true))
        #expect(lineText(call: finished, messageID: "cut-reply", store: store)
            == "1 s \u{00B7} Not sent to the model")
        let running = call("read", partKey: "never-ran", finish: nil)
        #expect(lineText(call: running, messageID: "cut-reply", store: store) == "Not sent to the model")

        let sentStore = ToolContextDetailsStore()
        sentStore.apply(try reply(), requested: ["m1"])
        let grep = call("read", partKey: "call-grep", finish: 13_000)
        #expect(sentStore.details(for: grep, messageID: "m1")
            == .init(tokens: 200, isStamped: false, notSent: false))
        #expect(lineText(call: grep, messageID: "m1", store: sentStore) == "12 s \u{00B7} 200 tokens")
    }

    private func lineText(call: AgentToolCall, messageID: String, store: ToolContextDetailsStore) -> String? {
        let view = ToolDetailsLineView(call: call, messageID: messageID, store: store)
        view.frame = CGRect(x: 0, y: 0, width: 340, height: ToolDetailsLineView.reservedHeight)
        view.layoutIfNeeded()
        return ToolRowSamples.descendants(view, UILabel.self)
            .first { !$0.isHidden && $0.text != "Stamped" }?.text
    }
}

extension ToolDetailsTests {
    @Test func readsNewVisibleIDsInBatchesAndRefreshesOnPageChange() async throws {
        let store = ToolContextDetailsStore()
        let ready = try reply()
        let unchanged = try reply("-unchanged")
        var sent: [(ids: [String], version: String?)] = []
        let read: ToolContextDetailsStore.Read = { ids, version in
            sent.append((ids, version))
            return ids == ["m1"] && version != nil ? unchanged : ready
        }
        let ids = (1...102).map { "m\($0)" }
        store.update(enabled: true, onScreen: true, page: 1, visibleIDs: ids + ["m1"], read: read)
        #expect(await ChatScreenSupport.eventually { sent.count == 2 })
        #expect(sent.map(\.ids) == [Array(ids.prefix(100)), ["m101", "m102"]])
        #expect(sent.map(\.version) == [nil, ready.version])
        store.update(enabled: true, onScreen: true, page: 1, visibleIDs: ["m1", "m103"], read: read)
        #expect(await ChatScreenSupport.eventually { sent.count == 3 })
        #expect(sent.last?.ids == ["m103"])
        store.update(enabled: true, onScreen: true, page: 2, visibleIDs: ["m1"], read: read)
        #expect(await ChatScreenSupport.eventually { sent.count == 4 })
        #expect(sent.last?.ids == ["m1"])
        #expect(sent.last?.version == ready.version)
        #expect(store.details(for: call("read", partKey: "call-read"), messageID: "m1")?.tokens == 1_500)
    }

    @Test func aRefusalHidesDetailsAndDoesNotRetryUntilThePageChanges() async throws {
        let store = ToolContextDetailsStore()
        let ready = try reply()
        let readCall = call("read", partKey: "call-read")
        store.apply(ready, requested: ["m1"])
        var sent: [[String]] = []
        let read: ToolContextDetailsStore.Read = { ids, _ in
            sent.append(ids)
            if sent.count == 1 { throw ManagementCallError(message: "Not enabled", code: "unknown_method") }
            return ready
        }
        store.update(enabled: true, onScreen: true, page: 1, visibleIDs: ["m1"], read: read)
        #expect(await ChatScreenSupport.eventually { store.details(for: readCall, messageID: "m1") == nil })
        store.update(enabled: true, onScreen: true, page: 1, visibleIDs: ["m2"], read: read)
        try await Task.sleep(for: .milliseconds(60))
        #expect(sent == [["m1"]])
        store.update(enabled: false, onScreen: true, page: 1, visibleIDs: ["m1"], read: read)
        store.update(enabled: true, onScreen: true, page: 1, visibleIDs: ["m1"], read: read)
        try await Task.sleep(for: .milliseconds(60))
        #expect(sent == [["m1"]])
        store.update(enabled: true, onScreen: true, page: 2, visibleIDs: ["m1"], read: read)
        #expect(await ChatScreenSupport.eventually { store.details(for: readCall, messageID: "m1")?.tokens == 1_500 })
        #expect(sent == [["m1"], ["m1"]])
    }
}

extension ToolDetailsTests {
    @Test func rendersChatWithToolDetailsInBothAppearances() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["TOOL_DETAILS_RENDER_DIR"] ?? environment["TEST_RUNNER_TOOL_DETAILS_RENDER_DIR"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let store = ToolContextDetailsStore()
        store.apply(try reply(), requested: ["m1"])
        let width: CGFloat = 402
        let user = AgentTranscriptMessage(ordinal: 1, role: "user", text: "Can you check where this file is used?", blockSummaries: [])
        let response = AgentTranscriptMessage(ordinal: 2, role: "assistant", text: "I’ll check the file and search for references.", blockSummaries: [])
        let stillRunning = message("m2", ordinal: 5, call: call("bash", partKey: "call-bash", finish: nil))
        let read = call("read", partKey: "call-read")
        var grep = call("grep", partKey: "call-grep", finish: 13_000)
        grep.index = 1
        var tools = message("m1", ordinal: 3, call: read)
        tools.blockSummaries.append(grep.name)
        tools.toolCalls.append(grep)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 760)
            window.overrideUserInterfaceStyle = style
            defer { window.isHidden = true }
            let chat = UIViewController()
            chat.title = "Chat"
            chat.view.backgroundColor = AgentPagePalette.UIColors.paper
            let rows = UIStackView()
            rows.axis = .vertical
            rows.translatesAutoresizingMaskIntoConstraints = false
            chat.view.addSubview(rows)
            NSLayoutConstraint.activate([
                rows.topAnchor.constraint(equalTo: chat.view.safeAreaLayoutGuide.topAnchor, constant: 24),
                rows.leadingAnchor.constraint(equalTo: chat.view.leadingAnchor),
                rows.trailingAnchor.constraint(equalTo: chat.view.trailingAnchor),
            ])
            let entries = ChatTranscriptFixture.foldedRows(of: [user, response, tools, stillRunning])
            for entry in entries {
                let row = TranscriptRowView()
                row.render(entry: entry, toolDetails: store) { _ in }
                row.heightAnchor.constraint(equalToConstant: TranscriptRowView.height(
                    entry: entry, width: width, showsToolDetails: true)).isActive = true
                rows.addArrangedSubview(row)
            }
            let appearance = style == .dark ? "dark" : "light"
            try render(UINavigationController(rootViewController: chat), in: window,
                       to: folder.appendingPathComponent("chat-\(appearance).png"))
        }
    }

    private func render(_ controller: UIViewController, in window: UIWindow, to path: URL) throws {
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try image.write(to: path, options: .atomic)
        #expect(image.count > 10_000)
        print("Tool details render: \(path.path)")
    }
}

extension ToolDetailsTests {
    @Test func countsOnlyTheVisibleChipsInsideAGroupedRow() {
        let store = ToolContextDetailsStore()
        let run = ToolChipFlowView()
        let messages = (1...3).map { id in
            message("m\(id)", ordinal: Int64(id), call: call("read", partKey: "call-\(id)"))
        }
        run.configure(names: messages.flatMap(\.blockSummaries),
            calls: ChatTranscriptFixture.positioned(messages.flatMap(\.toolCalls)), toolDetails: store,
            messageIDs: messages.map(\.messageID), onSelect: nil)
        let width = ToolDetailsView.minimumWidth
        let height = run.height(for: width)
        run.frame = CGRect(x: 0, y: 0, width: width, height: height)
        run.layoutIfNeeded()
        run.layoutIfNeeded()
        #expect(run.visibleToolMessageIDs(in: CGRect(x: 0, y: 0, width: width, height: 20), relativeTo: run) == ["m1"])
        #expect(run.visibleToolMessageIDs(in: CGRect(x: 0, y: height - 20, width: width, height: 20), relativeTo: run) == ["m3"])
    }
}
