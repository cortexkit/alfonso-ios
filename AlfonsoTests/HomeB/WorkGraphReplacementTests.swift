import UIKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@Suite(.serialized)
struct WorkGraphReplacementTests {
    @Test func interruptedReplacementDoesNotExposeCoreCode() throws {
        let graph = try WorkGraphSamples.graph("replaced-steps-campaign")
        let node = try #require(graph.nodes.first)
        let step = WorkGraphPresentation.step(node, now: Date(timeIntervalSince1970: 1_800_000_200))
        #expect(step.detail == "Replaced")
    }
}

extension WorkGraphReplacementTests {
    @MainActor
    @Test func lightAndDarkReplacementGraphsAndCardAccessibility() async throws {
        let graph = try WorkGraphSamples.graph("replaced-steps-campaign")
        let layout = WorkGraphLayout(nodes: graph.nodes)
        let size = WorkGraphCanvas.size(of: layout)
        let steps = Dictionary(uniqueKeysWithValues: graph.nodes.map {
            ($0.id, WorkGraphPresentation.step($0, now: now))
        })
        let message = "PRIVATE runner diagnostic /internal/run/123"
        let code = "cancel_grace_interrupted_run_superseded"
        let node = try decodeNode(replaced: ["code": code, "message": message],
                                  detail: "replaced: \(code) \(message)")
        let step = WorkGraphPresentation.step(node, now: now)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)

        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let chart = UIView(frame: CGRect(x: 0, y: 0, width: size.width + 40, height: size.height + 104))
            chart.overrideUserInterfaceStyle = style
            chart.backgroundColor = AgentPagePalette.UIColors.paper
            let title = PaperText.label(graph.title)
            title.font = .preferredFont(forTextStyle: .title2)
            title.frame = CGRect(x: 20, y: 20, width: size.width, height: 28)
            let summary = PaperText.label(WorkGraphPresentation.summary(graph, now: now))
            summary.font = .preferredFont(forTextStyle: .caption1)
            summary.frame = CGRect(x: 20, y: 56, width: size.width, height: 18)
            let canvas = WorkGraphCanvas(layout: layout, tint: .neutral, step: { steps[$0] }, open: { _ in nil })
            canvas.frame.origin = CGPoint(x: 20, y: 84)
            chart.addSubview(title)
            chart.addSubview(summary)
            chart.addSubview(canvas)
            chart.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let data = UIGraphicsImageRenderer(bounds: chart.bounds, format: format).pngData { chart.layer.render(in: $0.cgContext) }
            #expect(data.count > 10_000)
            let env = ProcessInfo.processInfo.environment
            if let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty {
                let directory = URL(fileURLWithPath: path)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: directory.appendingPathComponent("replaced-steps-\(name).png"), options: .atomic)
            }

            // Both the plain card and the transcript-opening button must speak
            // the explanation without exposing stored codes or log messages.
            for opensTranscript in [false, true] {
                let card = WorkGraphStepCard(step: step, tint: .neutral, open: opensTranscript ? {} : nil)
                let controller = UIViewController()
                controller.view.backgroundColor = AgentPagePalette.UIColors.paper
                card.frame.origin = CGPoint(x: 20, y: 20)
                controller.view.addSubview(card)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 240, height: 190)
                window.overrideUserInterfaceStyle = style
                window.rootViewController = controller
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                try await Task.sleep(for: .milliseconds(250))
                window.layoutIfNeeded()
                let strings = accessibleStrings(in: controller.view)
                #expect(strings.contains(step.accessibilityLabel))
                for string in strings {
                    #expect(!string.contains(code))
                    #expect(!string.contains("cancel grace"))
                    #expect(!string.contains(message))
                    #expect(!string.contains("replaced:"))
                }
            }
        }
    }

    @MainActor
    private func accessibleStrings(in root: NSObject) -> [String] {
        var visited: Set<ObjectIdentifier> = []
        var strings: [String] = []
        func visit(_ object: NSObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            if let view = object as? UIView {
                guard !view.isHidden, view.alpha > 0 else { return }
                if let label = view as? UILabel, let text = label.text { strings.append(text) }
                if let text = view as? UITextView { strings.append(text.text) }
                view.subviews.forEach(visit)
            }
            if let label = object.accessibilityLabel { strings.append(label) }
            let count = object.accessibilityElementCount()
            if count > 0 && count != NSNotFound {
                for index in 0..<count {
                    if let element = object.accessibilityElement(at: index) as? NSObject { visit(element) }
                }
            }
        }
        visit(root)
        return strings
    }
}

extension WorkGraphReplacementTests {
    private var now: Date { Date(timeIntervalSince1970: 1_800_000_200) }

    private func sampleStep(_ index: Int, code: String, cause: String? = nil,
                            explanation: String) throws {
        let graph = try WorkGraphSamples.graph("replaced-steps-campaign")
        let node = graph.nodes[index]
        #expect(node.replaced?.code == code)
        #expect(node.replaced?.cause == cause)
        let step = WorkGraphPresentation.step(node, now: now)
        #expect(step.detail == "Replaced")
        #expect(step.replacementExplanation == explanation)
        #expect(step.statusLine == "Failed · <1m · Replaced")
        #expect(step.accessibilityLabel == "\(node.label), Failed, \(explanation)")
        #expect(!step.statusLine.contains(code))
        #expect(!step.accessibilityLabel.contains(code))
        #expect(!step.accessibilityLabel.contains("replaced:"))
    }

    @Test func interruptedReplacementExplainsTheRunnerRestart() throws {
        try sampleStep(0, code: "cancel_grace_interrupted_run_superseded",
                       explanation: "Model Runner restarted during this attempt, so it was replaced.")
    }

    @Test func terminalReplacementExplainsTheMissingResult() throws {
        try sampleStep(1, code: "cancel_grace_terminal_without_result_superseded",
                       explanation: "This attempt ended without a usable result, so it was replaced.")
    }

    @Test func missingRunReplacementExplainsTheMissingRecord() throws {
        try sampleStep(2, code: "cancel_grace_missing_run_superseded",
                       explanation: "Model Runner had no record of this attempt's run, so it was replaced.")
    }

    @Test func activeRunReplacementExplainsTheTimeLimit() throws {
        try sampleStep(3, code: "cancel_grace_active_run_superseded",
                       explanation: "This attempt was still running when its time ran out, so it was replaced.")
    }

    @Test func unqueryableRunReplacementExplainsTheUnreachableRunner() throws {
        try sampleStep(4, code: "cancel_grace_unqueryable_run_superseded",
                       explanation: "Agent Coordination couldn't reach Model Runner to check on this attempt, so it was replaced.")
    }

    @Test func activeRunDeadlineReplacementUsesTheSameExplanation() throws {
        try sampleStep(5, code: "cancel_grace_active_run_superseded", cause: "cancelled_at_deadline_while_generating",
                       explanation: "This attempt was still running when its time ran out, so it was replaced.")
    }

    @Test func unknownReplacementDoesNotTurnItsCodeIntoWords() throws {
        try sampleStep(6, code: "cancel_grace_future_reason_superseded",
                       explanation: "Replaced by a new attempt.")
    }

    /// The producer's sample has no terminal-without-result deadline case. Keep
    /// its envelope and node shape, then replay that cause through both decoders.
    private func decodeNode(replaced: [String: Any], detail: String? = nil) throws -> WorkGraphNode {
        let sample = try WorkGraphSamples.sample("replaced-steps-campaign")
        var reply = try #require(sample["reply"] as? [String: Any])
        var result = try #require(reply["result"] as? [String: Any])
        var nodes = try #require(result["nodes"] as? [[String: Any]])
        nodes[0]["replaced"] = replaced
        if let detail { nodes[0]["detail"] = detail }
        nodes[0]["endedAtMs"] = 1_800_000_205_105 as Int64
        result["nodes"] = nodes
        reply["result"] = result
        let data = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: reply), method: FedOperation.workGraph.rawValue)
        let graph = try JSONDecoder().decode(WorkGraph.self, from: data)
        return try #require(graph.nodes.first)
    }

    @Test func terminalReplacementWithDeadlineExplainsTheTimeLimit() throws {
        let node = try decodeNode(replaced: [
            "code": "cancel_grace_terminal_without_result_superseded", "cause": "cancelled_at_deadline_while_generating",
        ])
        #expect(node.replaced?.cause == "cancelled_at_deadline_while_generating")
        let step = WorkGraphPresentation.step(node, now: now)
        #expect(step.replacementExplanation == "This attempt hit its time limit and was stopped, so it was replaced.")
        #expect(step.statusLine == "Failed · 2m · Replaced")
        #expect(step.accessibilityLabel == "Gather, Failed, This attempt hit its time limit and was stopped, so it was replaced.")
    }

    @Test func deadlineCausesRetainTheirExplanations() throws {
        let terminal = try decodeNode(replaced: [
            "code": "cancel_grace_terminal_without_result_superseded", "cause": "cancelled_at_deadline_while_generating",
        ])
        #expect(WorkGraphPresentation.step(terminal, now: now).replacementExplanation
                == "This attempt hit its time limit and was stopped, so it was replaced.")
    }

    @Test func unknownCausesStayOpenWithoutChangingTheCodeMapping() throws {
        let node = try decodeNode(replaced: [
            "code": "cancel_grace_terminal_without_result_superseded", "cause": "future_cause",
        ])
        #expect(node.replaced?.cause == "future_cause")
        #expect(WorkGraphPresentation.step(node, now: now).replacementExplanation
                == "This attempt ended without a usable result, so it was replaced.")
    }

    @Test func neitherCodesNorLogMessagesEnterPresentationStrings() throws {
        for code in ["cancel_grace_interrupted_run_superseded", "cancel_grace_future_reason_superseded"] {
            let message = "PRIVATE runner diagnostic /internal/run/123"
            let node = try decodeNode(replaced: ["code": code, "cause": "cancelled_at_deadline_while_generating", "message": message],
                                      detail: "replaced: \(code) \(message)")
            let step = WorkGraphPresentation.step(node, now: now)
            let strings = [step.title, step.subtitle, step.duration, step.stateWord, step.detail,
                           step.replacementExplanation, step.statusLine, step.accessibilityLabel].compactMap { $0 }
            for string in strings {
                #expect(!string.contains(code))
                #expect(!string.contains(code.replacingOccurrences(of: "_", with: " ")))
                #expect(!string.contains("cancelled_at_deadline_while_generating"))
                #expect(!string.contains(message))
                #expect(!string.contains("replaced:"))
            }
        }
    }

    @Test func anUnreplacedStepKeepsItsExistingPresentation() throws {
        let graph = try WorkGraphSamples.graph("replaced-steps-campaign")
        let node = try #require(graph.nodes.last)
        #expect(node.replaced == nil)
        let step = WorkGraphPresentation.step(node, now: now)
        #expect(step.detail == nil)
        #expect(step.replacementExplanation == nil)
        #expect(step.accessibilityLabel == "Gather · attempt 8, Done")
        #expect(step.statusLine == "Done · <1m")
        let legacy = try WorkGraphSamples.graph("live-consult")
        #expect(legacy.nodes.allSatisfy { $0.replaced == nil })
    }

    @Test func olderReplacementCodesUseTheSameSafeFallback() throws {
        let graph = try WorkGraphSamples.graph("retried-gather-consult")
        let replaced = graph.nodes.filter { $0.replaced != nil }
        #expect(replaced.count == 2)
        for node in replaced {
            #expect(node.replaced?.code == "provider_timeout")
            let step = WorkGraphPresentation.step(node, now: now)
            #expect(step.detail == "Replaced")
            #expect(step.replacementExplanation == "Replaced by a new attempt.")
            #expect(!step.statusLine.contains("provider timeout"))
        }
    }
}
