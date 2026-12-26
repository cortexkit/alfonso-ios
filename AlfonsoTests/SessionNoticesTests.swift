import Foundation
import UIKit
import Testing
@testable import Alfonso

@MainActor @Suite(.serialized) struct SessionNoticesTests {
    @Test func aNoticeIsNamedForTheModuleThatSentIt() throws {
        let notices = try NoticeSamples.notices()
        #expect(notices["ck_one"]?.first?.senderName == "Context and Memory Manager")
        #expect(notices["ck_two"]?.map(\.senderName) == ["Agent Coordination", "Example notifier"])
        #expect(SessionNotice(sender: "occipital", text: "", deliveredAs: "tool_result").senderName == "Chat Views")
    }
}

private enum NoticeSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/phone-reader-notices-v1")
    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
    }
    static func calls() throws -> [AgentToolCall] {
        let data = try FedManagementClient.decodeReply(body: data("01-page"), method: FedOperation.sessionTranscriptPage.rawValue)
        return AgentTranscriptDecoder.decode(try ToolDisplayWire.object(data)).messages.flatMap(\.toolCalls)
    }
    /// The notices that came with the results of the calls, by call.
    static func notices(_ name: String = "02-notices") throws -> [String: [SessionNotice]] {
        try SessionNoticesReply.decode(data(name)).calls
    }
    @MainActor static func store() throws -> SessionNoticesStore {
        let store = SessionNoticesStore()
        store.receive(try notices(), number: 1)
        return store
    }
}

extension SessionNoticesTests {
    @Test func lateNoticesKeepTheInsertedRowHeightAndOpenPlainSelectableDetails() async throws {
        let store = SessionNoticesStore()
        let calls = try NoticeSamples.calls()
        let page = try FedManagementClient.decodeReply(body: NoticeSamples.data("01-page"), method: FedOperation.sessionTranscriptPage.rawValue)
        let message = try #require(AgentTranscriptDecoder.decode(ToolDisplayWire.object(page)).messages.first)
        var selected: AgentToolCall?
        let flow = ToolChipFlowView()
        flow.configure(names: message.blockSummaries, calls: calls, notices: store) { selected = $0 }
        let widths: [CGFloat] = [90, 170, 340]
        let before = widths.map { flow.height(for: $0) }
        let rowBefore = widths.map { TranscriptRowView.height(entry: .turn(message), width: $0, notices: store) }
        let sizes = flow.chips.map(\.intrinsicContentSize)
        #expect(flow.chips.allSatisfy { !$0.name.contains("notice") })
        store.receive(try NoticeSamples.notices(), number: 1)
        #expect(await ChatScreenSupport.eventually { flow.chips[1].name.hasSuffix(" · 2 notices") })
        #expect(flow.chips[0].name.hasSuffix(" · 1 notice"))
        #expect(!flow.chips[2].name.contains("notice"))
        #expect(flow.chips[1].accessibilityLabel?.hasSuffix(", 2 notices") == true)
        #expect(flow.chips[0].accessibilityLabel?.hasSuffix(", 1 notice") == true)
        #expect(flow.chips.map(\.intrinsicContentSize) == sizes)
        for (index, width) in widths.enumerated() {
            #expect(flow.height(for: width) == before[index])
            #expect(TranscriptRowView.height(entry: .turn(message), width: width, notices: store) == rowBefore[index])
            flow.frame = CGRect(x: 0, y: 0, width: width, height: before[index])
            flow.setNeedsLayout()
            flow.layoutIfNeeded()
            let actual = flow.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            #expect(abs(actual - before[index]) <= 1)
            let mark = try #require(flow.chips[1].subviews.compactMap { $0 as? UILabel }.first { $0.text == " · 2 notices" })
            #expect(mark.frame.width >= mark.intrinsicContentSize.width)
        }
        flow.chips[1].sendActions(for: .touchUpInside)
        #expect(selected?.callKey == "ck_two")
        for call in calls {
            let sheet = ToolCallDetailViewController(call: call, notices: store)
            sheet.loadViewIfNeeded()
            let views = descendants(sheet.view)
            let labels = views.compactMap { ($0 as? UILabel)?.text }
            let values = views.compactMap { $0 as? UITextView }
            let notices = store.notices(for: call)
            #expect(labels.contains("Notices") == !notices.isEmpty)
            for notice in notices {
                #expect(labels.contains(notice.senderName))
                let value = try #require(values.first { $0.text == notice.text })
                #expect(value.isSelectable && !value.isEditable)
                #expect(value.dataDetectorTypes.isEmpty)
                #expect(value.attributedText.attribute(.link, at: 0, effectiveRange: nil) == nil)
            }
            let noticeTexts = values.map(\.text).compactMap { $0 }.filter { text in notices.contains { $0.text == text } }
            #expect(noticeTexts == notices.map(\.text))
        }
        let liveSheet = ToolCallDetailViewController(call: calls[2], notices: store)
        liveSheet.loadViewIfNeeded()
        store.receive(try NoticeSamples.notices().merging(NoticeSamples.notices("05-notices-after-hint")) { $1 }, number: 2)
        #expect(await ChatScreenSupport.eventually { descendants(liveSheet.view).contains { ($0 as? UITextView)?.text == "Context is at 71%. Summaries cover messages up to 40." } })
        #expect(await ChatScreenSupport.eventually { flow.chips[2].name.hasSuffix(" · 1 notice") })
        #expect(widths.map { flow.height(for: $0) } == before)
    }

    @Test func lightAndDarkChipAndOpenSheetRenders() async throws {
        let store = try NoticeSamples.store()
        let call = try #require(NoticeSamples.calls().first { $0.callKey == "ck_two" })
        for style in [UIUserInterfaceStyle.light, .dark] {
            let chip = ToolChipView(name: call.name, call: call, notices: store)
            #expect(chip.name.hasSuffix(" · 2 notices"))
            let holder = UIViewController()
            holder.view.backgroundColor = AgentPagePalette.UIColors.paper
            holder.view.addSubview(chip)
            chip.frame = CGRect(origin: CGPoint(x: 24, y: 50), size: chip.size(fitting: 342))
            try render(holder, name: "chip-2", style: style, height: 140)
            let sheet = UINavigationController(rootViewController: ToolCallDetailViewController(call: call, notices: store))
            try render(sheet, name: "sheet-2", style: style, height: 844)
        }
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func render(_ controller: UIViewController, name: String, style: UIUserInterfaceStyle, height: CGFloat) throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: height))
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { context in
            window.layer.render(in: context.cgContext)
        }
        let bytes = try #require(image.pngData())
        if let directory = try TestRenders.folder("notice-renders") {
            try bytes.write(to: directory.appendingPathComponent("\(name)-\(style == .light ? "light" : "dark").png"))
        }
    }
}

extension SessionNoticesTests {
    /// What came with a call's result stands under the call, and on the page
    /// that a tap on the call opens.
    @Test func theCallsPageShowsWhatCameWithItsResult() async throws {
        let raw = try #require(ToolDisplayWire.object(NoticeSamples.data("02-notices"))["result"] as? [String: Any])
        let notices = try #require(raw["calls"] as? [String: [[String: Any]]])
        let entries = ["ck_one", "ck_two", "ck_three"].enumerated().flatMap { part, key -> [ChatListSample] in
            [.call("bash", message: 1, part: part, input: ["command": "make \(part)"], ["callKey": key])]
                + (notices[key] ?? []).enumerated().map { .rode($1, message: 1, part: part, number: $0) }
        }
        let computer = ChatListComputer(entries + [.passage("Done.", message: 2), .chat(isWorking: false)])
        let screen = try ChatScreenSupport.makeScreen(client: computer)
        let (window, controller) = (screen.window, screen.controller)
        defer { controller.invalidateSessionRoute(); window.isHidden = true }
        func callIndex() -> Int? {
            controller.collectionController.drawnEntriesForTesting.firstIndex { entry in
                if case .fold(let row) = entry { return row.call?.callKey == "ck_two" }
                return false
            }
        }
        try #require(await ChatScreenSupport.eventually { callIndex() != nil })
        let index = try #require(callIndex())
        let callID = controller.collectionController.drawnEntriesForTesting[index].id
        // Everything shows each as a quiet line under the call.
        let under = controller.collectionController.drawnEntriesForTesting
            .dropFirst(index + 1).prefix(2).map { entry -> String? in
            if case .fold(let row) = entry, row.style == .ride { row.title } else { nil }
        }
        #expect(under == ["Agent Coordination", "Example notifier"])
        controller.collectionView.layoutIfNeeded()
        let drawnIndex = try #require(controller.collectionController.drawnEntriesForTesting.firstIndex { $0.id == callID })
        let cell = try #require(controller.collectionView.cellForItem(at: IndexPath(item: drawnIndex, section: 0)))
        let call = try #require(descendants(cell).compactMap { $0 as? ChatCallLineView }
            .first { $0.accessibilityIdentifier == "chat-fold-call" })
        call.sendActions(for: .touchUpInside)
        #expect(await ChatScreenSupport.eventually {
            guard let presented = controller.presentedViewController else { return false }
            return descendants(presented.view).contains { ($0 as? UILabel)?.text == "Example notifier" }
        })
        let sheet = try #require(controller.presentedViewController)
        #expect(descendants(sheet.view).contains { ($0 as? UILabel)?.text == "Notices" })
        sheet.dismiss(animated: false)
    }
}

extension SessionNoticesTests {
    @Test func aShortCallReservesItsCountSpaceBeforeInsertion() async throws {
        let store = SessionNoticesStore()
        let call = AgentToolCall(name: "x", argumentsJSON: "", argumentsTruncated: false,
                                 outputBytes: nil, index: 0, callKey: "ck_one")
        let flow = ToolChipFlowView()
        flow.configure(names: ["x"], calls: [call], notices: store, onSelect: nil)
        let width: CGFloat = 340
        let promised = ToolChipFlowView.height(names: ["x"], calls: [call], width: width, notices: store)
        #expect(promised == flow.height(for: width))
        let size = try #require(flow.chips.first).intrinsicContentSize
        let legacy = ToolChipView(name: "x", call: call)
        #expect(size.width > legacy.intrinsicContentSize.width)
        store.receive(try NoticeSamples.notices(), number: 1)
        #expect(await ChatScreenSupport.eventually { flow.chips[0].name == "x · 1 notice" })
        #expect(flow.height(for: width) == promised)
        #expect(flow.chips[0].intrinsicContentSize == size)
        flow.frame = CGRect(x: 0, y: 0, width: width, height: promised)
        flow.layoutIfNeeded()
        let label = try #require(flow.chips[0].subviews.compactMap { $0 as? UILabel }.first { $0.text == " · 1 notice" })
        #expect(label.bounds.width >= label.intrinsicContentSize.width)
        let actual = flow.systemLayoutSizeFitting(CGSize(width: width, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        #expect(abs(actual - promised) <= 1)
    }
}

extension SessionNoticesTests {
    @Test func chipDrawsFullArgumentAtRenderWidthAndKeepsNameAndCountWhenNarrow() async throws {
        let store = SessionNoticesStore()
        var call = try #require(NoticeSamples.calls().first { $0.callKey == "ck_two" })
        call.index = 0
        let flow = ToolChipFlowView()
        flow.configure(names: [call.name], calls: [call], notices: store, onSelect: nil)
        let chip = try #require(flow.chips.first)
        let widths: [CGFloat] = [342, 130]
        let heights = widths.map { flow.height(for: $0) }
        let initialSize = chip.intrinsicContentSize
        store.receive(try NoticeSamples.notices(), number: 1)
        #expect(await ChatScreenSupport.eventually { chip.name.hasSuffix(" · 2 notices") })
        #expect(chip.intrinsicContentSize == initialSize)
        #expect(widths.map { flow.height(for: $0) } == heights)

        chip.frame = CGRect(origin: .zero, size: chip.size(fitting: 342))
        chip.layoutIfNeeded()
        let wideLabels = chip.subviews.compactMap { $0 as? UILabel }
            .filter { !$0.isHidden && !($0.text ?? "").isEmpty && $0.frame.width > 0 }
            .sorted { $0.frame.minX < $1.frame.minX }
        #expect(wideLabels.compactMap(\.text).joined() == "bash · cargo test · 2 notices")
        for label in wideLabels {
            #expect(label.frame.width >= label.intrinsicContentSize.width,
                    "The 342-point render offers room for the entire title: \(label.text ?? "")")
        }

        chip.frame = CGRect(origin: .zero, size: chip.size(fitting: 130))
        chip.setNeedsLayout()
        chip.layoutIfNeeded()
        let narrowLabels = chip.subviews.compactMap { $0 as? UILabel }
        let name = try #require(narrowLabels.first { $0.text == "bash" })
        let count = try #require(narrowLabels.first { $0.text == " · 2 notices" })
        #expect(name.frame.width >= name.intrinsicContentSize.width)
        #expect(count.frame.width >= count.intrinsicContentSize.width)
        let argument = try #require(narrowLabels.first { $0.text == " · cargo test" })
        #expect(argument.frame.width < argument.intrinsicContentSize.width)
        #expect(widths.map { flow.height(for: $0) } == heights)
    }

    @Test func noticeProseUsesSelectableSystemBodyWhileCommandStaysMonospaced() async throws {
        let store = try NoticeSamples.store()
        let call = try #require(NoticeSamples.calls().first { $0.callKey == "ck_two" })
        let sheet = ToolCallDetailViewController(call: call, notices: store)
        sheet.loadViewIfNeeded()
        let tabs = try #require(descendants(sheet.view).compactMap { $0 as? UISegmentedControl }.first)
        tabs.selectedSegmentIndex = ToolCallPageTab.view.rawValue
        tabs.sendActions(for: .valueChanged)
        let values = descendants(sheet.view).compactMap { $0 as? UITextView }
        for notice in store.notices(for: call) {
            let value = try #require(values.first { $0.text == notice.text })
            let font = try #require(value.font)
            #expect(font == UIFont.preferredFont(forTextStyle: .body))
            #expect(!font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
            #expect(value.isSelectable && !value.isEditable)
            #expect(value.dataDetectorTypes.isEmpty)
            #expect(value.attributedText.attribute(.link, at: 0, effectiveRange: nil) == nil)
        }
        let command = try #require(values.first { $0.text == "cargo test" })
        #expect(command.font?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true)
    }
}
