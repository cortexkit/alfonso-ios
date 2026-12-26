import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized) struct AFTNoticeRecordTests {
    @Test func actualCardsAndPages() async throws {
        let set = NoticeSampleSet.commands
        let chat = AlfonChatViewController(agentLabel: "ALF", session: "ses_aft_notice_samples",
            sender: ChatScreenSupport.SilentSender(), client: set.computer, harness: "opencode2",
            levelWiring: .fixture(), isForeground: { true })
        let cases: [(String, String, String, Bool)] = [
            ("msg_2", "finished", "Upload TestFlight 428", false),
            ("msg_3", "failed", "Build the release", true),
            ("msg_4", "stopped", "Run UI smoke tests", true),
            ("msg_5", "timed-out", "cargo test --workspace", true),
            ("msg_6", "watch-match", "Watch the build log", false),
            ("msg_7", "watch-exit", "Upload TestFlight 428", false),
        ]
        for (id, name, title, failed) in cases {
            var message = try await set.message(id)
            let source = try #require(message.wakeResolution?.notice)
            let measurements = NoticeRowMeasurements()
            let entry = AlfonChatEntry.turn(message)
            let width: CGFloat = 402 - 2 * TranscriptRowView.horizontalPadding
            await measurements.prepare(entry, width: width)
            let measured = try #require(measurements.measurement(for: entry))
            #expect(measured.nodes.first?.node["p"]?["title"]?.string == title)
            #expect((measured.nodes.first?.node["p"]?["failed"] == .bool(true)) == failed)
            message.noticeMeasurement = measured
            var presentation: ToolPagePresentation?
            chat.toolPagePresent = { presentation = $0 }
            let row = drawRow(.turn(message), linkScope: chat.linkScope)
            let card = try #require(descendants(row).first { $0 is NoticeCardView } as? NoticeCardView)
            let header = try #require(descendants(card).first { $0 is ToolHeaderView })
            let icon = try #require(descendants(header).first { $0 is UIImageView } as? UIImageView)
            #expect(!icon.isHidden)
            #expect(icon.tintColor == (failed ? RichTone.danger.ink : AgentPagePalette.UIColors.inkSoft))
            #expect(card.bounds.height == NoticeCardView.height(measured))
            #expect(row.convert(card.bounds, from: card).maxY + TranscriptRowView.verticalPadding == row.bounds.height)
            #expect(card.accessibilityActivate())
            await chat.toolPageOpenTask?.value
            guard case .page(let page)? = presentation else { Issue.record("Missing page for \(id)"); continue }
            #expect(page.call == nil)
            try render(name: name, height: row.bounds.height) { drawRow(.turn(message)) }
            if name == "finished" || name == "failed" {
                try render(name: name + "-page", height: 650) {
                    ToolPageViewController(notice: source, measurement: page.measurement,
                        context: .init(), contentWidth: 362, shells: nil) { _ in nil }.view
                }
            }
        }
    }

    /// What a background command's notice says in the chat, and the page that
    /// a tap on it opens.
    @Test func aCommandsNoticeSaysHowItEnded() async throws {
        let set = NoticeSampleSet.commands
        let drawing = await ChatListSample.drawing(try set.entries(), by: set.drawer())
        let arrivals = drawing.rows.compactMap { row -> ChatArrival? in
            if case .fold(let line) = row { line.arrival } else { nil }
        }
        try #require(arrivals.count == 6)
        #expect(arrivals.prefix(3).map(\.text) == ["Upload TestFlight 428 \u{b7} 22 m 00 s", "Build the release \u{b7} 3 m 00 s",
                                                   "Run UI smoke tests \u{b7} 3 m 00 s"])
        #expect(arrivals.prefix(3).map(\.ended?.text) == ["Exit 0", "Exit 1", nil])
        #expect(arrivals.allSatisfy { if case .notice(let source)? = $0.opens { source.page != nil } else { false } })
    }

    @Test func aNoticeThatCameWithAResultHasItsCardOnTheCallsPage() async throws {
        let set = NoticeSampleSet.commands
        let entries = await ChatListSample.drawing(try set.entries().filter { $0.raw["message"] as? String == "msg_1" },
                                                   by: set.drawer()).entries
        let call = try #require(entries.flatMap(\.message.toolCalls).first { $0.callKey == "ck_one" })
        let notice = try #require(entries.compactMap(\.rode).first)
        let riding = try #require(notice.cardSource)
        let store = SessionNoticesStore()
        store.receive(["ck_one": [notice]], number: 1)
        let sheet = ToolCallDetailViewController(call: call, notices: store)
        var opened: NoticeCardSource?
        sheet.openNoticePage = { source, _ in opened = source }
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x: 0, y: 0, width: 402, height: 650)
        sheet.view.layoutIfNeeded()
        try #require(await ChatScreenSupport.eventually { self.descendants(sheet.view).contains { $0 is NoticeCardView } })
        sheet.view.layoutIfNeeded()
        let card = try #require(descendants(sheet.view).first { $0 is NoticeCardView } as? NoticeCardView)
        #expect(card.bounds.height == card.intrinsicContentSize.height)
        #expect(card.accessibilityActivate())
        #expect(opened?.record == riding.record)
        let measured = try #require(await NoticeCardView.prepare(riding, width: 362, textSize: RichTextStyleTable.contentSizeCategory))
        #expect(measured.nodes.first?.node["p"]?["title"]?.string == "Upload TestFlight 428")
        #expect(measured.nodes.first?.node["p"]?["failed"] != .bool(true))
        try render(name: "running", height: NoticeCardView.height(measured)) {
            NoticeCardView(measurement: measured)
        }
        let pageInput = try #require(riding.record.templateInput(page: true))
        let pageTemplate = try #require(riding.page)
        guard case .content = await ToolRowPreparer.shared.preparePage(template: pageTemplate, input: pageInput,
            width: 362, textSize: RichTextStyleTable.contentSizeCategory) else { Issue.record("Missing riding page"); return }

        // The notice that the command is over takes the place of this one.
        let all = await ChatListSample.drawing(try set.entries(), by: set.drawer())
        let finished = try #require(all.entries.first { $0.message.messageID == "msg_2" }?.message.wakeResolution?.notice)
        #expect(riding.record.foldKey == finished.record.foldKey)
        #expect(!all.entries.contains { $0.rode != nil })
    }

    /// Prefrontal wakes the Fonso for a module's notice, and the module's own
    /// record comes with it. It gives the wake a card only when the wake names
    /// its module as the writer and tells of nothing else.
    @Test func aModulesCardStandsOnlyForAWakeOfItsOwn() async throws {
        let served = try await cards()
        #expect(served == ["msg_2": "nv1:aft:bash_finished:1", "msg_5": "nv1:aft:bash_watch:1"])
        let unrelated = try await cards { id, content in
            if id == "msg_2" { content.merge(["noticeRecord": ["sender": "unrelated"]]) { Self.merged($0, $1) } }
        }
        #expect(Set(unrelated.keys) == ["msg_5"])
        let item: [String: Any] = ["at": 1_793_800_000_000, "excerpt": "Browser task finished.", "kind": "notice",
                                   "refs": ["family": "worker_notice", "title": "Browser task finished"]]
        let batched = try await cards { id, content in
            var wake = content["wake"] as? [String: Any] ?? [:]
            if id == "msg_2" { wake["items"] = (wake["items"] as? [Any] ?? []) + [item] }
            if id == "msg_5" { wake["omittedItems"] = 1 }
            content["wake"] = wake
        }
        #expect(batched.isEmpty)
        // A module that sent the notice itself speaks for all of it.
        let own = try await cards { id, content in
            guard id == "msg_2" else { return }
            var wake = content["wake"] as? [String: Any] ?? [:]
            wake["items"] = (wake["items"] as? [Any] ?? []) + [item]
            content["wake"] = wake
            content["notice"] = ["sender": "aft", "deliveredAs": "idle_start"]
        }
        #expect(own["msg_2"] == "nv1:aft:bash_finished:1")
    }

    /// The view of the card of each arrival that has one.
    private func cards(_ change: (String, inout [String: Any]) -> Void = { _, _ in }) async throws -> [String: String] {
        let set = NoticeSampleSet.wakes
        let entries = try set.entries().map { entry in
            var entry = entry
            change(entry.id, &entry.content)
            return entry
        }
        return Dictionary(uniqueKeysWithValues:
            await ChatListSample.drawing(entries, by: set.drawer()).entries.compactMap { entry in
            entry.rode != nil ? nil : entry.message.wakeResolution?.notice.map { (entry.name, $0.record.view) }
        })
    }

    private static func merged(_ old: Any, _ new: Any) -> Any {
        (old as? [String: Any] ?? [:]).merging(new as? [String: Any] ?? [:]) { $1 }
    }

    @Test func aWakeWithTwoThingsShowsBoth() async throws {
        let set = NoticeSampleSet.wakes
        let rows = await ChatListSample.drawing(try set.entries().filter { $0.id == "msg_7" }, by: set.drawer()).rows
        let texts = rows.compactMap { row -> String? in if case .fold(let line) = row { line.arrival?.text } else { nil } }
        #expect(texts == ["Background command stopped.", "The review worker is waiting for an answer."])
    }

    /// The page of a call shows the card of a notice that came with its
    /// result, and only the notice's words when the card isn't its module's.
    @Test(arguments: [true, false])
    func aRidingWakeHasItsCardOnlyFromItsOwnModule(isOwn: Bool) async throws {
        let set = NoticeSampleSet.wakes
        let entries = try set.entries().filter { $0.raw["message"] as? String == "msg_1" }.map { entry in
            var entry = entry
            if !isOwn, entry.content["rode"] != nil {
                entry.content.merge(["noticeRecord": ["sender": "unrelated"]]) { Self.merged($0, $1) } }
            return entry
        }
        let drawn = await ChatListSample.drawing(entries, by: set.drawer()).entries
        let call = try #require(drawn.flatMap(\.message.toolCalls).first)
        let notice = try #require(drawn.compactMap(\.rode).first)
        #expect(notice.sender == "prefrontal" && notice.deliveredAs == "tool_result")
        #expect(notice.wake?.items.map(\.excerpt) == ["Watched command exited."])
        #expect(notice.wake?.noticeRecord?.writer == "aft")

        let store = SessionNoticesStore()
        store.receive([try #require(call.callKey): [notice]], number: 1)
        let sheet = ToolCallDetailViewController(call: call, notices: store)
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x: 0, y: 0, width: 402, height: 650)
        sheet.view.layoutIfNeeded()
        guard isOwn else {
            #expect(notice.cardSource == nil && notice.noticeRecord == nil)
            #expect(!descendants(sheet.view).contains { $0 is NoticeCardView })
            #expect(descendants(sheet.view).contains { ($0 as? UITextView)?.text == "Watched command exited." })
            return
        }
        let source = try #require(notice.cardSource, "A riding wake takes the card from its pointer's writer")
        #expect(source.record.sender == "aft" && source.record.view == "nv1:aft:bash_watch:1")
        #expect(source.record.data["watch_match"] == .string("exited (exit 0)"))
        try #require(await ChatScreenSupport.eventually { self.descendants(sheet.view).contains { $0 is NoticeCardView } })
        sheet.view.layoutIfNeeded()
        let cards = descendants(sheet.view).compactMap { $0 as? NoticeCardView }
        #expect(cards.count == 1)
        let card = try #require(cards.first)
        #expect(card.accessibilityLabel?.contains("Upload TestFlight 428") == true)
        let measured = try #require(await NoticeCardView.prepare(source, width: card.bounds.width,
            textSize: RichTextStyleTable.contentSizeCategory))
        #expect(card.bounds.height == NoticeCardView.height(measured))
    }
}

private extension AFTNoticeRecordTests {
    func drawRow(_ entry: AlfonChatEntry, linkScope: ChatLinkScope? = nil) -> TranscriptRowView {
        let row = TranscriptRowView()
        row.frame = CGRect(x: 0, y: 0, width: 402, height: TranscriptRowView.height(entry: entry, width: 402))
        row.render(entry: entry, linkScope: linkScope, onSelectCall: { _ in })
        row.layoutIfNeeded()
        return row
    }

    func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    func render(name: String, height: CGFloat, makeView: () -> UIView) throws {
        guard let directory = ProcessInfo.processInfo.environment["MOCK_RENDER_DIR"] else { return }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (style, suffix) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let bounds = CGRect(x: 0, y: 0, width: 402, height: height)
            let window = UIWindow(windowScene: scene)
            window.frame = bounds
            window.overrideUserInterfaceStyle = style
            let controller = UIViewController()
            window.rootViewController = controller
            defer { window.isHidden = true; window.rootViewController = nil }
            window.isHidden = false
            controller.view.frame = bounds
            controller.view.backgroundColor = AgentPagePalette.UIColors.paper
            let content = makeView()
            controller.view.addSubview(content)
            content.frame = bounds
            controller.view.layoutIfNeeded()
            content.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let png = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { context in
                controller.view.layer.render(in: context.cgContext)
            }
            try png.write(to: folder.appendingPathComponent("\(name)-\(suffix).png"), options: .atomic)
        }
    }
}

/// A recorded set of notices with the records and cards that belong to them,
/// as a chat holds them.
@MainActor struct NoticeSampleSet {
    /// Notices of a made-up module.
    static var modules: Self {
        .init(folder: "phone-reader-notice-records-v6", records: "02-wake-records-with-notices", riding: "04-notices-riding",
              views: "phone-reader-notice-records-v6/05-notice-views")
    }

    /// Notices of background commands, by the module that runs them.
    static var commands: Self {
        .init(folder: "phone-reader-notice-records-aft-v6", records: "02-wake-records-with-notices", riding: "03-notices-riding",
              views: "phone-reader-notice-records-aft-v6/04-notice-views")
    }

    /// The same, where Prefrontal wakes the Fonso for them.
    static var wakes: Self {
        .init(folder: "phone-reader-wake-notice-record-v2", records: "02-wake-records", riding: "04-notices-riding",
              views: "phone-reader-notice-records-aft-v6/04-notice-views")
    }

    let folder: String
    let records: String
    let riding: String
    /// Serves the cards of the set.
    let computer = ChatListComputer()
    let display: ToolDisplayStore

    private nonisolated static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().appendingPathComponent("Fixtures")

    private init(folder: String, records: String, riding: String, views: String) {
        self.folder = folder
        self.records = records
        self.riding = riding
        display = ToolDisplayStore(client: computer, harness: "opencode2", session: UUID().uuidString)
        computer.answer(.displayViews) { _ in
            try FedManagementClient.decodeReply(body: Data(contentsOf: Self.fixtures.appendingPathComponent(views + ".json")),
                                                method: FedOperation.displayViews.rawValue)
        }
        let templates = Self.fixtures.appendingPathComponent(views).deletingLastPathComponent()
        computer.answer(.displayTemplate) { params in
            let asked = try #require(ToolCallJSON.encode(params))
            for name in try FileManager.default.contentsOfDirectory(atPath: templates.path)
            where name.contains("-template-") && name.hasSuffix(".request.json") {
                let request = try ToolDisplayWire.object(Data(contentsOf: templates.appendingPathComponent(name)))
                guard ToolCallJSON.encode(try #require(request["params"])) == asked else { continue }
                let reply = templates.appendingPathComponent(name.replacingOccurrences(of: ".request", with: ""))
                return try FedManagementClient.decodeReply(body: Data(contentsOf: reply),
                    method: FedOperation.displayTemplate.rawValue)
            }
            throw ManagementCallError(message: "Not a template of the set", code: "not_found")
        }
    }

    func reply(_ name: String, operation: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(
            body: Data(contentsOf: Self.fixtures.appendingPathComponent("\(folder)/\(name).json")),
                                            method: operation.rawValue)
    }

    func drawer() -> ChatListDrawer {
        ChatListDrawer(table: ChatLevelsTable.load(), templates: { [display] in await display.noticeTemplates(for: $0) })
    }

    /// One arrival of the set by itself, with its card.
    func message(_ id: String) async throws -> AgentTranscriptMessage {
        let drawing = await ChatListSample.drawing(try entries().filter { $0.id == id }, by: drawer())
        return try #require(drawing.entries.first?.message)
    }

    /// The rows of the set's page, each with what is known of it.
    func entries() throws -> [ChatListSample] {
        let page = try ToolDisplayWire.object(reply("01-page", operation: .sessionTranscriptPage))
        let known = try ToolDisplayWire.object(reply(records, operation: .recordedObjects))
        let calls = try ToolDisplayWire.object(reply(riding, operation: .recordedObjects))["calls"] as? [String: [[String: Any]]]
        let wakes = known["messages"] as? [String: [String: Any]], notices = known["notices"] as? [String: [String: Any]]
        return try #require(page["messages"] as? [[String: Any]]).flatMap { row -> [ChatListSample] in
            let id = try #require(row["messageId"] as? String), text = try #require(row["text"] as? String)
            let number = try #require(row["ordinal"] as? Int)
            func named(_ sample: ChatListSample) -> ChatListSample {
                var sample = sample
                sample.raw["message"] = id
                return sample
            }
            guard row["role"] as? String == "assistant" else {
                var facts: [String: Any] = ["notice": try #require(row["notice"])]
                facts["noticeRecord"] = notices?[id]
                var arrival = named(.arrival(text, message: number, wake: wakes?[id], facts))
                arrival.raw["id"] = id
                return [arrival]
            }
            let tool = try #require((row["parts"] as? [[String: Any]])?.first { $0["type"] as? String == "tool" })
            let key = try #require(tool["callKey"] as? String)
            return [named(.call(try #require(tool["tool"] as? String), message: number,
                input: ["path": "README.md"], ["callKey": key]))]
                + (calls?[key] ?? []).enumerated().map { named(.rode($1, message: number, number: $0)) }
                + [named(.passage(text, message: number, part: 1))]
        }
    }
}
