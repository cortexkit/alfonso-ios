import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct NoticeRecordTests {
    @Test func onlyTheNoticeRecordUsesTheNoticeContext() throws {
        let record = NoticeRecord(sender: "aft", view: "nv1:aft:finished:1", key: nil, data: [:])
        let row = try #require(record.templateInput())
        #expect(row.notice)
        let view = try ToolDisplayWire.object(Data(row.view.utf8))
        #expect(Set(view.keys) == ["call", "record", "completion", "start"] && view["start"] is NSNull)
        for wrong in ["tp2:aft:finished:1", "nv1:other:finished:1"] {
            #expect(NoticeRecord(sender: "aft", view: wrong, key: nil, data: [:]).templateInput() == nil)
        }
        var call = AgentToolCall(name: "bash", argumentsJSON: "{}", argumentsTruncated: false, outputBytes: nil, index: 0)
        call.callKey = "test"
        call.input = "{}"
        call.schemaPin = record.view
        #expect(ToolCallTemplateInput.row(for: call)?.notice == false)
        #expect(ToolCallTemplateInput.page(for: call, wholeCall: call)?.notice == false)
    }

    @Test func theSameTimedRowDrawsForANoticeButNotForACall() async throws {
        let name = "template-notice-row.json"
        let example = try EngineFixtures.vector(name).toolTemplate()
        let control = try EngineFixtures.vector("template-notice-row-as-call.json").toolTemplate()
        try #require(example.source == control.source && example.input == control.input && example.view == control.view)
        let source = ToolRowTemplate(digest: name, source: example.source, dialect: example.executionDialect)
        let payload = try ToolDisplayWire.object(Data(example.input.utf8))
        let bytes = try JSONSerialization.data(withJSONObject: ["view": "nv1:aft:finished:1", "sender": "aft", "data": payload])
        let notice = try JSONDecoder().decode(NoticeRecord.self, from: bytes)
        let input = try #require(notice.templateInput())
        let preparer = ToolRowPreparer.shared
        let size = RichTextStyleTable.contentSizeCategory
        let measured = try #require(await preparer.prepare(template: source, input: input, width: 362, textSize: size))
        let titles = measured.nodes.compactMap { $0.node["p"]?["title"]?.string }
        let lines = measured.nodes.compactMap { $0.node["p"]?["text"]?.string }
        #expect(titles == ["Build the module"])
        #expect(lines == ["Finished in 1m 4s"])
        var call = AgentToolCall(name: "bash", argumentsJSON: control.input, argumentsTruncated: false, outputBytes: nil, index: 0)
        call.schemaPin = notice.view
        call.input = control.input
        call.phase = .answered
        let normal = try #require(ToolCallTemplateInput.row(for: call))
        #expect(await preparer.prepare(template: source, input: normal, width: 362, textSize: size) == nil)
    }

    /// The newest notice of a task stands for the ones before it, so "still
    /// running" goes when the task is finished.
    @Test func aNewerNoticeTakesTheOldersPlace() async throws {
        let set = NoticeSampleSet.modules
        let entries = try set.entries()
        let drawer = set.drawer()
        func arrivals(_ drawing: ChatListDrawer.Drawing) -> [String?] {
            drawing.entries.filter { $0.kind == .arrival && $0.rode == nil }.map(\.message.messageID)
        }
        // The task that msg_5 and msg_6 tell of still runs.
        let end = try #require(entries.firstIndex { $0.id == "msg_6" })
        let running = await ChatListSample.drawing(Array(entries[..<end]), by: drawer)
        #expect(arrivals(running) == ["msg_1", "msg_3", "msg_4", "msg_5"])
        #expect(running.rows.contains { $0.id.contains(":msg_5:") })

        let finished = await ChatListSample.drawing(entries, changedFrom: end, by: drawer)
        #expect(arrivals(finished) == ["msg_1", "msg_3", "msg_4", "msg_6", "msg_7", "msg_8", "msg_9"])
        #expect(!finished.rows.contains { $0.id.contains(":msg_5:") })
        #expect(finished.changedFrom <= (running.rows.firstIndex { $0.id.contains(":msg_5:") } ?? 0))

        // The cards came with their rows, each template once.
        let cards = finished.entries.filter { $0.rode == nil }.compactMap(\.message.wakeResolution?.notice)
        #expect(cards.count == 5 && cards.allSatisfy { $0.row != nil && $0.page != nil })
        #expect(set.computer.calls.filter { $0.method == FedOperation.displayTemplate.rawValue }.count == 6)

        // A notice without a record is told in its own words.
        let words = finished.rows.compactMap { row -> String? in
            if case .fold(let line) = row, line.style == .ride { line.whole } else { nil }
        }
        #expect(words == ["Background command paused.", "Background command finished: make (exit 0)."])
        let hidden = await ChatListSample.drawing(entries, values: ChatTranscriptFixture.values(arrivals: false)).rows
        // A notice that came with a call's result stands with the call.
        #expect(hidden.map(\.id).filter { $0.contains(":arrival:") } == ["e:arrival:rode/m2/0/0"])
    }

    @Test func viewsThatTheComputerRefusesAreNamed() throws {
        let refused = try NoticeSampleSet.modules.reply("05-notice-views", operation: .displayViews)
        var cache = ToolDisplayCache()
        #expect(try cache.mergeViews(refused, requested: ["nv1:aft:paused:1", "nv1:cerebellum:finished:1"])
            == ["nv1:aft:paused:1", "nv1:cerebellum:finished:1"])
    }

    @Test func servedCardsAndPagesRenderAtTheirMeasuredHeight() async throws {
        let set = NoticeSampleSet.modules
        let rows = NoticeRowMeasurements()
        for (id, name, title, pageText, failed) in [
            ("msg_1", "finished", "cargo test", "cargo test exited with 0", false),
            ("msg_3", "failed", "cargo clippy", "cargo clippy exited with 101", true),
            ("msg_4", "watch", "error[E0308]", "build output", false),
            ("msg_5", "still-running", "cargo build --release", "cargo build --release has run for 600 s", false),
            ("msg_6", "replaces-running", "cargo build --release", "cargo build --release exited with 0", false),
            ("msg_7", "moved", "npm test", "npm test exited with 0", false),
        ] {
            var message = try await set.message(id)
            let source = try #require(message.wakeResolution?.notice)
            let entry = AlfonChatEntry.turn(message)
            let width: CGFloat = 402 - 2 * TranscriptRowView.horizontalPadding
            #expect(rows.needsPreparation(entry, width: width))
            await rows.prepare(entry, width: width)
            let measured = try #require(rows.measurement(for: entry))
            #expect(!rows.needsPreparation(entry, width: width))
            #expect(measured.nodes.first?.node["p"]?["title"]?.string == title)
            #expect((measured.nodes.first?.node["p"]?["failed"] == .bool(true)) == failed)
            message.noticeMeasurement = measured
            let view = drawRow(.turn(message))
            let card = try #require(descendants(view).first { $0 is NoticeCardView } as? NoticeCardView)
            #expect(card.bounds.height == NoticeCardView.height(measured))
            #expect(view.convert(card.bounds, from: card).maxY + TranscriptRowView.verticalPadding == view.bounds.height)
            #expect(!descendants(view).contains { $0 is TranscriptNoticeRowView })

            let pageTemplate = try #require(source.page)
            let input = try #require(source.record.templateInput(page: true))
            let context = try ToolDisplayWire.object(Data(input.view.utf8))
            #expect(input.notice)
            #expect(context["start"] is NSNull && context["live"] is NSNull && context["reads"] is NSNull)
            #expect((context["media"] as? [Any])?.isEmpty == true)
            #expect(context["record"] is NSNull && context["completion"] is NSNull)
            #expect(context["detail"] is NSNull && context["output"] is NSNull)
            let call = try #require(context["call"] as? [String: Any])
            #expect(call["phase"] as? String == "answered")
            #expect(["startedAtMs", "finishedAtMs", "isError", "outputBytes", "unanswered"].allSatisfy { call[$0] is NSNull })
            let prepared = await ToolRowPreparer.shared.preparePage(template: pageTemplate, input: input,
                width: 362, textSize: RichTextStyleTable.contentSizeCategory)
            guard case .content(let page)? = prepared else { Issue.record("Missing notice page for \(id)"); continue }
            #expect(page.nodes.first?.node["p"]?["text"]?.string == pageText)
            try render(name: name, height: view.bounds.height) { self.drawRow(.turn(message)) }
            try render(name: name + "-page", height: 325) {
                let reader = ToolPageViewController(notice: source, measurement: page,
                    context: .init(), contentWidth: 362, shells: nil) { _ in nil }
                return reader.view
            }
        }
    }

    /// A template that couldn't be fetched when its row was drawn doesn't
    /// change the row under the reader later.
    @Test func aTemplateThatArrivesLaterDoesNotReplaceADrawnRow() async throws {
        let set = NoticeSampleSet.modules
        let entries = try set.entries().filter { $0.id == "msg_1" }
        let isRefusing = LockedValue(true)
        let drawer = ChatListDrawer(table: ChatLevelsTable.load(), templates: { [display = set.display] records in
            isRefusing.withLock { $0 } ? [:] : await display.noticeTemplates(for: records)
        })
        let first = await ChatListSample.drawing(entries, by: drawer)
        let source = try #require(first.entries.first?.message.wakeResolution?.notice)
        #expect(source.row == nil)

        isRefusing.withLock { $0 = false }
        #expect(await set.display.noticeTemplates(for: [source.record])[source.record.view] != nil)
        let again = await ChatListSample.drawing(entries, by: drawer)
        #expect(again.entries == first.entries && again.rows == first.rows)
    }

    @Test func tappingTheCardPresentsTheNoticePageWithoutAToolCall() async throws {
        let set = NoticeSampleSet.modules
        var message = try await set.message("msg_1")
        let source = try #require(message.wakeResolution?.notice)
        message.noticeMeasurement = try #require(await NoticeCardView.prepare(source,
            width: 402 - 2 * TranscriptRowView.horizontalPadding, textSize: RichTextStyleTable.contentSizeCategory))
        let chat = AlfonChatViewController(agentLabel: "ALE", session: "ses_head", sender: ChatScreenSupport.SilentSender(),
            client: set.computer, harness: "opencode2", levelWiring: .fixture(), isForeground: { true })
        var presentation: ToolPagePresentation?
        chat.toolPagePresent = { presentation = $0 }
        let row = drawRow(.turn(message), linkScope: chat.linkScope)
        let card = try #require(descendants(row).first { $0 is NoticeCardView } as? NoticeCardView)
        #expect(card.accessibilityActivate())
        await chat.toolPageOpenTask?.value
        guard case .page(let page)? = presentation else { Issue.record("Expected a notice page"); return }
        #expect(page.call == nil)
        #expect(page.measurement.nodes.first?.node["p"]?["text"]?.string == "cargo test exited with 0")
    }

    @Test func ridingNoticeUsesItsServedCardInTheToolSheet() async throws {
        let set = NoticeSampleSet.modules
        let entries = await ChatListSample.drawing(try set.entries(), by: set.drawer()).entries
        let call = try #require(entries.flatMap(\.message.toolCalls).first { $0.callKey == "ck_one" })
        let notice = try #require(entries.compactMap(\.rode).first)
        #expect(notice.noticeRecord?.key == "task-bg_2" && notice.cardSource?.row != nil)
        let store = SessionNoticesStore()
        store.receive(["ck_one": [notice]], number: 1)
        let sheet = ToolCallDetailViewController(call: call, notices: store)
        sheet.loadViewIfNeeded()
        sheet.view.frame = CGRect(x: 0, y: 0, width: 402, height: 650)
        sheet.view.layoutIfNeeded()
        try #require(await ChatScreenSupport.eventually { self.descendants(sheet.view).contains { $0 is NoticeCardView } })
        sheet.view.layoutIfNeeded()
        let card = try #require(descendants(sheet.view).first { $0 is NoticeCardView } as? NoticeCardView)
        #expect(card.accessibilityLabel?.contains("cargo build") == true)
        #expect(card.bounds.height == card.intrinsicContentSize.height)
        try render(name: "riding", height: 650) { sheet.view }
    }
}

private extension NoticeRecordTests {
    func drawRow(_ entry: AlfonChatEntry, linkScope: ChatLinkScope? = nil) -> TranscriptRowView {
        let width: CGFloat = 402
        let row = TranscriptRowView()
        let height = TranscriptRowView.height(entry: entry, width: width)
        row.frame = CGRect(x: 0, y: 0, width: width, height: height)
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
