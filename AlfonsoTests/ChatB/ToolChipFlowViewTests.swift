import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The UIKit chip run, realised in a view hierarchy.
///
/// A unit test cannot watch a view lay itself out, but it CAN host one and
/// inspect what UIKit ends up drawing — which is what the reader sees. These
/// realise the flow the way a row does and assert on the realised frames.
@MainActor
struct ToolChipFlowViewTests {

    /// Keeps the realised hierarchy alive for the duration of a test: views are
    /// only materialised while their window exists.
    private static var window: UIWindow?

    /// Realises a view in a window at a fixed size, the way a row is drawn.
    ///
    /// Built against a scene rather than a bare frame: a windowless UIKit
    /// hierarchy has no trait environment, and these tests exist to inspect what
    /// a REALISED hierarchy does.
    @discardableResult
    private func realise(_ view: UIView, width: CGFloat, height: CGFloat) -> UIView {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            fatalError("no window scene: a realised hierarchy cannot be inspected without one")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: max(height, 400))
        let controller = UIViewController()
        controller.view.addSubview(view)
        window.rootViewController = controller
        window.isHidden = false
        Self.window = window
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        // A second pass: the flow builds its row stacks on the first layout at a
        // new width, and the stacks settle on the pass after that.
        view.layoutIfNeeded()
        return view
    }

    /// The height promised before insertion is the height the realised flow
    /// renders.
    ///
    /// The transcript chooses each row's height ahead of insertion and forbids
    /// the cell to revise it, so the two measurements are asserted to agree: a
    /// shortfall would draw this row over the message below it.
    @Test func thePromisedHeightMatchesTheRealisedFlow() {
        let flow = ToolChipFlowView()
        flow.configure(
            names: ["bash", "read", "grep", "edit", "write", "apply_patch", "ls"],
            calls: [], onSelect: nil)
        let width: CGFloat = 200

        let promised = flow.height(for: width)
        #expect(promised > 0, "the flow measured no height for its chips")

        realise(flow, width: width, height: promised)
        let realised = flow.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel)

        print("chip flow height: promised \(promised)pt, realised \(realised.height)pt at \(width)pt wide")
        #expect(abs(realised.height - promised) <= 0.5, """
            the flow promised \(promised)pt but the realised view wants \
            \(realised.height)pt at the same width — rows would overlap
            """)
    }

    /// Chips keep their names and wrap onto a second line rather than shrinking.
    ///
    /// The SwiftUI original shipped a defect where every chip squeezed to one
    /// width and lost its name; the UIKit flow must not bring it back. Asserted
    /// on the realised frames: every chip keeps its natural width, every label
    /// keeps its text, and the chips occupy at least two distinct rows.
    @Test func chipsKeepTheirTextAndWrapOntoASecondLine() {
        let names = ["bash", "read", "grep", "apply_patch", "web_search"]
        let flow = ToolChipFlowView()
        flow.configure(names: names, calls: [], onSelect: nil)
        let width: CGFloat = 150

        realise(flow, width: width, height: flow.height(for: width))

        #expect(flow.chips.map(\.name) == names, """
            a chip lost its name: \(flow.chips.map(\.name))
            """)

        // Chip frames live in their row stack's space; the row's own position
        // is read in the flow's space.
        let rows = Set(flow.chips.map { chip in
            chip.convert(chip.bounds, to: flow).minY.rounded()
        })
        #expect(rows.count >= 2, """
            \(names.count) chips at \(width)pt wide fitted on one line — they \
            shrank instead of wrapping
            """)

        for chip in flow.chips {
            let natural = chip.intrinsicContentSize
            #expect(chip.bounds.width >= natural.width - 0.5, """
                a chip was squeezed to \(chip.bounds.width)pt from its natural \
                \(natural.width)pt — the name cannot survive a squeeze
                """)
            let inFlow = chip.convert(chip.bounds, to: flow)
            #expect(inFlow.maxY <= flow.bounds.height + 0.5, """
                a chip overflows the flow's promised height
                """)
        }
    }

    /// A tap reports the call recorded at the chip's own position.
    ///
    /// The middle summary has no call — what a rejected decode leaves behind —
    /// so position-in-array matching would hand that chip the NEXT call and
    /// tapping it would open a command the reader never touched.
    @Test func aTapReportsTheCallRecordedAtTheChipPosition() {
        let calls = [
            AgentToolCall(
                name: "bash", argumentsJSON: "{\"command\":\"first\"}",
                argumentsTruncated: false, outputBytes: nil, index: 0),
            AgentToolCall(
                name: "grep", argumentsJSON: "{\"pattern\":\"third\"}",
                argumentsTruncated: false, outputBytes: nil, index: 2),
        ]
        var tapped: [AgentToolCall] = []
        let flow = ToolChipFlowView()
        flow.configure(
            names: ["bash", "read", "grep"], calls: calls,
            onSelect: { tapped.append($0) })

        #expect(flow.chips[0].call?.argumentsJSON.contains("first") == true)
        #expect(flow.chips[1].call == nil, """
            the chip without a recorded call resolved to somebody else's call
            """)
        #expect(flow.chips[1].isUserInteractionEnabled == false, """
            a chip with no call to open still invites the tap
            """)

        flow.chips[2].sendActions(for: .touchUpInside)
        #expect(tapped.count == 1)
        #expect(tapped.first?.argumentsJSON.contains("third") == true, """
            tapping the third chip opened \(tapped.first?.argumentsJSON ?? "nothing") \
            rather than the call recorded at its position
            """)
    }

    /// An empty flow measures nothing, so a row holding one occupies no height.
    @Test func anEmptyFlowMeasuresZero() {
        let flow = ToolChipFlowView()
        flow.configure(names: [], calls: [], onSelect: nil)

        #expect(flow.height(for: 300) == 0)
    }
}

/// The UIKit run of grouped tool activity.
@MainActor
struct ToolRunChipsViewTests {

    /// A tap on a chip from a LATER message opens that message's call.
    ///
    /// Each message numbers its own calls from zero, so without renumbering the
    /// flattened list every chip after the first message resolves to the wrong
    /// call — the defect this test exists to catch.
    @Test func aChipFromALaterMessageOpensThatMessagesCall() {
        func toolMessage(_ ordinal: Int64, _ tool: String, _ arguments: String) -> AgentTranscriptMessage {
            AgentTranscriptMessage(
                ordinal: ordinal, role: "assistant", text: "", blockSummaries: [tool],
                toolCalls: [AgentToolCall(
                    name: tool, argumentsJSON: arguments,
                    argumentsTruncated: false, outputBytes: nil, index: 0)])
        }
        var tapped: [AgentToolCall] = []
        let rows = ChatTranscriptFixture.foldedRows(of: [
                toolMessage(1, "bash", "{\"command\":\"first\"}"),
                toolMessage(2, "read", "{\"filePath\":\"second\"}"),
                toolMessage(3, "grep", "{\"pattern\":\"third\"}"),
            ])
        let calls = ChatTranscriptFixture.positioned(ChatTranscriptFixture.calls(in: rows))
        let flow = ToolChipFlowView()
        flow.configure(names: calls.map(\.name), calls: calls, onSelect: { tapped.append($0) })

        let chips = flow.chips
        #expect(chips.count == 3)
        #expect(chips.map(\.call?.index) == [0, 1, 2], """
            calls kept their per-message positions: \(chips.map(\.call?.index))
            """)

        chips[2].sendActions(for: .touchUpInside)
        #expect(tapped.first?.argumentsJSON.contains("third") == true)
    }

    /// The run promises the same height as the flow it wraps.
    @Test func theRunPromisesItsFlowHeight() {
        let run = ToolChipFlowView()
        run.configure(names: ["bash", "read"], calls: [], onSelect: nil)

        #expect(run.height(for: 300) > 0)
        #expect(run.height(for: 300) == ToolChipFlowView.height(names: ["bash", "read"], calls: [], width: 300))
    }
}

@MainActor
struct ToolChipPresentationTests {
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func measuringMakesNoChipsAndMatchesTheDrawnRows(category: UIContentSizeCategory) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let host = controller.view!
        host.traitOverrides.preferredContentSizeCategory = category
        let names = ["read", "bash", "search"]
        let calls = [
            AgentToolCall(name: "read", argumentsJSON: #"{"filePath":"café/README.md"}"#,
                          argumentsTruncated: false, outputBytes: nil, index: 0),
            AgentToolCall(name: "bash", argumentsJSON: #"{"command":"echo 🎉"}"#,
                          argumentsTruncated: false, outputBytes: nil, index: 1),
        ]
        var creations = 0
        ToolChipView.didCreateForTesting = { creations += 1 }
        defer { ToolChipView.didCreateForTesting = nil }
        for (width, expectedLines) in [(CGFloat(600), 1), (100, 3)] {
            let before = creations
            var promised: CGFloat = 0
            host.traitCollection.performAsCurrent {
                promised = ToolChipFlowView.height(names: names, calls: calls, width: width)
            }
            #expect(creations == before)
            let flow = ToolChipFlowView(frame: CGRect(x: 0, y: 0, width: width, height: promised))
            host.addSubview(flow)
            host.traitCollection.performAsCurrent { flow.configure(names: names, calls: calls, onSelect: nil) }
            flow.layoutIfNeeded()
            flow.layoutIfNeeded()
            #expect(creations == before + names.count)
            let stack = try #require(flow.subviews.first as? UIStackView)
            #expect(stack.arrangedSubviews.count == expectedLines)
            let drawn = flow.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            #expect(ceil(drawn.height) == promised)

            // Width and height must still match the original single-line UILabel footprint,
            // since a one-point difference in width can move the next chip to a new line.
            for chip in flow.chips {
                let label = UILabel()
                label.text = chip.name
                label.font = .systemFont(ofSize: 11)
                label.numberOfLines = 1
                label.lineBreakMode = .byTruncatingTail
                let icon = try #require(UIImage(systemName: "wrench.and.screwdriver",
                                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 11)))
                let size = label.intrinsicContentSize
                #expect(chip.intrinsicContentSize == CGSize(
                    width: 2 * ToolChipView.horizontalPadding + icon.size.width + ToolChipView.innerSpacing + size.width,
                    height: 2 * ToolChipView.verticalPadding + max(icon.size.height, size.height)))
            }
            flow.removeFromSuperview()
        }
    }

    @Test func keyArgumentsReachChipsEvenWithoutATapHandlerAndMeasurementsMatch() {
        let calls = [
            AgentToolCall(name: "read", argumentsJSON: #"{"filePath":"README.md"}"#, argumentsTruncated: false, outputBytes: nil, index: 0),
            AgentToolCall(name: "bash", argumentsJSON: #"{"command":"ls -la café"}"#, argumentsTruncated: false, outputBytes: nil, index: 1),
        ]
        let flow = ToolChipFlowView()
        flow.configure(names: ["read", "bash"], calls: calls, onSelect: nil)
        #expect(flow.chips.map(\.name) == ["read · README.md", "bash · ls -la café"])
        #expect(flow.chips.last?.accessibilityLabel == "bash · ls -la café")
        #expect(flow.chips.allSatisfy { !$0.isUserInteractionEnabled })
        for width: CGFloat in [160, 280, 500] {
            #expect(ToolChipFlowView.height(names: ["read", "bash"], calls: calls, width: width) == flow.height(for: width))
            flow.frame = CGRect(x: 0, y: 0, width: width, height: flow.height(for: width))
            flow.layoutIfNeeded()
            #expect(flow.chips.allSatisfy { $0.frame.maxY <= flow.bounds.height })
        }
    }

    @Test func keyArgumentsShareTheDetailSummaryAndStayOnOneBoundedLine() {
        let command = AgentToolCall(name: "bash", argumentsJSON: #"{"command":"echo hello\nworld","description":"not the key"}"#, argumentsTruncated: false, outputBytes: nil, index: 0)
        #expect(ToolChipPresentation.text(name: "bash", call: command) == "bash · echo hello world")
        #expect(ToolChipPresentation.text(name: "read", call: nil) == "read")
        let long = AgentToolCall(name: "future", argumentsJSON: String(repeating: "x", count: 100), argumentsTruncated: true, outputBytes: nil, index: 0)
        #expect(ToolChipPresentation.text(name: "future", call: long) == "future · " + String(repeating: "x", count: 80) + "…")
        let chip = ToolChipView(name: "future", call: long)
        #expect(chip.size(fitting: 150).width == 150)
        #expect(chip.size(fitting: 150).height == chip.intrinsicContentSize.height)
        chip.frame = CGRect(origin: .zero, size: chip.size(fitting: 150))
        chip.layoutIfNeeded()
        let label = chip.subviews.compactMap { $0 as? UILabel }.first
        #expect(label?.numberOfLines == 1)
        #expect(label?.lineBreakMode == .byTruncatingTail)
        #expect(label?.frame.maxX ?? .infinity <= chip.bounds.width)
    }
}

@MainActor
struct OpenCodeToolRunPageTests {
    // Calls repeat their arguments and IDs on typed parts, with per-part timing.
    // Each model step is a separate message; reasoning must not shift call indexes.
    private func page(withReasoning: Bool) throws -> AgentTranscriptPage {
        let steps: [[(String, String)]] = [
            [("read", #"{"path":"crates/reader/module.rs"}"#),
             ("read", #"{"path":"crates/reader/lib.rs"}"#)],
            [("glob", #"{"pattern":"**/trigger.rs"}"#)],
            [("search", #"{"query":"trigger"}"#)],
            [("outline", #"{"target":"crates/reader"}"#)],
            [("read", #"{"path":"crates/reader/trigger.rs"}"#)],
            [("peer_send", #"{"message":"ok"}"#)],
        ]
        var messages: [[String: Any]] = try steps.enumerated().map { step, tools in
            let ordinal = 17 + step
            let createdAt = Int64(1_793_500_000_000 + step * 1_000)
            let calls: [[String: Any]] = tools.enumerated().map { index, tool in
                ["name": tool.0, "arguments": tool.1, "argumentsTruncated": false,
                 "callId": "call_\(ordinal)_\(index)", "outputBytes": 10]
            }
            var parts: [[String: Any]] = withReasoning
                ? [["type": "reasoning", "text": "Inspect the next source file.",
                    "partIndex": 0, "partKey": "0"]] : []
            for (index, tool) in tools.enumerated() {
                let partIndex = parts.count
                parts.append([
                    "type": "tool", "tool": tool.0, "arguments": tool.1,
                    "argumentsTruncated": false, "callId": "call_\(ordinal)_\(index)",
                    "callKey": "key_\(ordinal)_\(index)", "schemaPin": "aft-tools-v1",
                    "input": try JSONSerialization.jsonObject(with: Data(tool.1.utf8)),
                    "partIndex": partIndex, "partKey": String(partIndex),
                    "startedAtMs": createdAt + 100, "finishedAtMs": createdAt + 400,
                    "outputBytes": 10,
                ])
            }
            return [
                "ordinal": ordinal, "role": "assistant", "messageId": "msg_\(ordinal)",
                "network": "unknown", "createdAtMs": createdAt, "completedAtMs": createdAt + 500,
                "text": "", "blockSummaries": tools.map(\.0), "toolCalls": calls, "parts": parts,
            ]
        }
        let reply = "§32§ I have read the source files."
        messages.append([
            "ordinal": 23, "role": "assistant", "messageId": "msg_23", "network": "unknown",
            "createdAtMs": 1_793_500_006_000, "completedAtMs": 1_793_500_006_500,
            "text": reply, "blockSummaries": [],
            "parts": [["type": "text", "text": reply, "partIndex": 0, "partKey": "0"]],
        ])
        let wire = try JSONSerialization.data(withJSONObject: ["result": [
            "acceptedModalities": ["image", "pdf"], "acceptsAttachments": true,
            "activityToken": "tool-run-activity", "historyVersion": 7,
            "diagnostics": ["deltaRead": "native", "identity": "durable", "invalidation": "none"],
            "messages": messages, "reachedStart": true, "version": "history:7:incarnation:tool-run",
        ]])
        let envelope = try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])
        let body = try #require(envelope["result"] as? [String: Any])
        let normalized = try #require(TranscriptJSONNormalizer.camelize(body) as? [String: Any])
        return AgentTranscriptDecoder.decode(normalized)
    }

    private func assertRun(_ messages: [AgentTranscriptMessage]) throws {
        #expect(messages.map(\.ordinal) == [17, 18, 19, 20, 21, 22, 23])
        #expect(messages.map { $0.toolCalls.count } == [2, 1, 1, 1, 1, 1, 0])
        #expect(messages.first?.toolCalls.map(\.index) == [0, 1])
        #expect(messages[1].toolCalls.first?.index == 0)
        #expect(messages.first?.toolCalls.first?.callID == "call_17_0")
        #expect(messages.first?.toolCalls.first?.callKey == "key_17_0")
        #expect(messages.first?.toolCalls.first?.startedAtMs == 1_793_500_000_100)
        #expect(messages.first?.toolCalls.first?.finishedAtMs == 1_793_500_000_400)

        var selection = ChatTranscriptFixture.everything
        selection.kinds["thinking"]?.show = false
        let timeline = ChatTranscriptFixture.foldedRows(of: messages, values: selection)
        let calls = ChatTranscriptFixture.calls(in: timeline)
        #expect(calls.count == 7)
        #expect(ChatTranscriptFixture.calls(in: Array(timeline.dropLast())) == calls,
            "all seven calls must precede the prose reply")
        #expect(calls == messages.flatMap(\.toolCalls))
        let flowCalls = ChatTranscriptFixture.positioned(calls)
        let expected = [
            "read · crates/reader/module.rs", "read · crates/reader/lib.rs",
            "glob · **/trigger.rs", "search · trigger", "outline · crates/reader",
            "read · crates/reader/trigger.rs", "peer_send · ok",
        ]
        for interactive in [false, true] {
            var tapped: [AgentToolCall] = []
            let flow = ToolChipFlowView()
            flow.configure(names: calls.map(\.name), calls: flowCalls, onSelect: interactive ? { tapped.append($0) } : nil)
            let run = flow
            #expect(flow.chips.map(\.name) == expected)
            #expect(flow.chips.map(\.accessibilityLabel) == expected.map(Optional.some))
            #expect(flow.chips.map(\.call?.callID) == [
                "call_17_0", "call_17_1", "call_18_0", "call_19_0", "call_20_0", "call_21_0", "call_22_0",
            ].map(Optional.some))

            let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            let controller = UIViewController()
            window.rootViewController = controller
            controller.view.addSubview(run)
            window.isHidden = false
            defer { window.isHidden = true }
            for width: CGFloat in [160, 280, 500] {
                let promised = ToolChipFlowView.height(names: calls.map(\.name), calls: flowCalls, width: width)
                #expect(promised == run.height(for: width))
                run.frame = CGRect(x: 0, y: 0, width: width, height: promised)
                run.setNeedsLayout()
                run.layoutIfNeeded()
                run.layoutIfNeeded()
                let fitted = run.systemLayoutSizeFitting(
                    CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                    withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
                #expect(abs(fitted.height - promised) <= 0.5)
                for (chip, label) in zip(flow.chips, expected) {
                    let textWidth = (label as NSString).size(withAttributes: [
                        .font: UIFont.systemFont(ofSize: 11),
                    ]).width
                    #expect(chip.intrinsicContentSize.width > textWidth)
                    #expect(abs(chip.bounds.width - min(chip.intrinsicContentSize.width, width)) <= 0.5)
                    #expect(chip.convert(chip.bounds, to: run).maxY <= promised + 0.5)
                }
            }
            if interactive {
                for chip in flow.chips { chip.sendActions(for: .touchUpInside) }
                #expect(tapped.map(\.callID) == flow.chips.map(\.call?.callID))
            }
        }
    }

    @Test(arguments: [false, true])
    func sevenModelStepsKeepArgumentsInGroupedChips(withReasoning: Bool) throws {
        try assertRun(page(withReasoning: withReasoning).messages)
    }

    @Test func chipSummariesUseProjectedInputOnlyWhenWholeArgumentsAreAbsent() {
        var call = AgentToolCall(
            name: "read", argumentsJSON: #"{"path":"whole.rs"}"#,
            argumentsTruncated: false, outputBytes: nil, index: 0,
            schemaPin: "aft-tools-v1", input: #"{"path":"projected.rs"}"#)
        #expect(ToolChipPresentation.text(name: "read", call: call) == "read · whole.rs")
        call.argumentsJSON = ""
        call.argumentsTruncated = true
        #expect(ToolChipPresentation.text(name: "read", call: call) == "read · projected.rs")
        call.input = nil
        #expect(ToolChipPresentation.text(name: "read", call: call) == "read")
        call.input = #"{"unknown":"projected"}"#
        call.name = "future"
        #expect(ToolChipPresentation.text(name: "future", call: call) == #"future · {"unknown":"projected"}"#)
        #expect(ToolCallDetailViewController.fieldOrder(for: "search")
                == ToolCallDetailViewController.fieldOrder(for: "aft_search"))
        #expect(ToolCallDetailViewController.fieldOrder(for: "outline")
                == ToolCallDetailViewController.fieldOrder(for: "aft_outline"))
        for name in ["zoom", "callgraph"] {
            let fields = ToolCallDetailViewController.fieldOrder(for: name)
            #expect(fields.contains("path"))
            #expect(fields == ToolCallDetailViewController.fieldOrder(for: "aft_" + name))
        }
    }
}
