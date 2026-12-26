import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Later relay recordings stay separate from the frozen first set. Each reply
/// travels through the same envelope decoder as a live management call.
struct PhoneCommandRecording {
    static let v2 = Self(set: "phone-commands-v2")
    static let v3 = Self(set: "phone-commands-v3")
    let set: String

    var folder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/" + set)
    }

    func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    func request(_ name: String, method: FedOperation) throws -> [String: Any] {
        let request = try #require(JSONSerialization.jsonObject(with: data(name + ".request.json")) as? [String: Any])
        #expect(request["method"] as? String == method.rawValue)
        return try #require(request["params"] as? [String: Any])
    }

    func reply(_ name: String, method: FedOperation) throws -> Data {
        _ = try request(name, method: method)
        return try FedManagementClient.decodeReply(body: data(name + ".json"), method: method.rawValue)
    }

    func preview(_ name: String) throws -> UserCommandPreview {
        try UserCommandPreview.decode(reply(name, method: .commandsPreview))
    }
}

extension UserCommandWireTests {
    @MainActor @Test func stateFactsDrawTheirSharedLibraryColours() throws {
        let unavailable = CommandFactLine(try #require(CommandFact(object: ["label": "Errors", "state": "unavailable"])))
        let failed = CommandFactLine(try #require(CommandFact(object: ["label": "Index", "state": "failed"])))
        #expect(unavailable.text == "Unavailable")
        #expect(unavailable.tone == .neutral)
        #expect(!unavailable.refused)
        #expect(failed.text == "Failed")
        #expect(failed.tone == .danger)
        #expect(!failed.refused)
        let grid = CommandFactGridView(facts: [unavailable, failed], cardWidth: 393)
        let labels = commandDescendants(grid).compactMap { $0 as? UILabel }
        let unavailableValue = try #require(labels.first { $0.text == "Unavailable" })
        let failedValue = try #require(labels.first { $0.text == "Failed" })
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            #expect(unavailableValue.textColor.resolvedColor(with: traits)
                    == AgentPagePalette.UIColors.ink.resolvedColor(with: traits))
            #expect(failedValue.textColor.resolvedColor(with: traits)
                    == AgentPagePalette.UIColors.brick.resolvedColor(with: traits))
        }
    }

    @MainActor @Test func everyV2AndV3RequestUsesTheProductionShape() throws {
        for samples in [PhoneCommandRecording.v2, .v3] {
            let names = try FileManager.default.contentsOfDirectory(atPath: samples.folder.path)
                .filter { $0.hasSuffix(".request.json") }.sorted()
            #expect(names.count == (samples.set == "phone-commands-v2" ? 12 : 7))
            for file in names {
                let raw = try #require(JSONSerialization.jsonObject(with: samples.data(file)) as? [String: Any])
                let method = try #require(raw["method"] as? String)
                let params = try #require(raw["params"] as? [String: Any])
                var expected = params
                let built: [String: any Sendable]
                if method == FedOperation.sessionDetails.rawValue {
                    var details = SessionStop.detailsParams(
                        session: try #require(params["session"] as? String),
                        harness: try #require(params["harness"] as? String))
                    // The recordings did not opt into attachment limits or the
                    // message tool.
                    details.removeValue(forKey: "attachmentLimits")
                    details.removeValue(forKey: "messageTool")
                    built = details
                } else {
                    let subjectObject = try #require(params["subject"] as? [String: Any])
                    #expect(subjectObject["kind"] as? String == "session")
                    let session = try #require(subjectObject["session"] as? [String: Any])
                    let subject = try #require(UserCommandSubject(json: session))
                    if method == FedOperation.commandsList.rawValue {
                        built = UserCommandRequests.list(subject: subject)
                    } else {
                        let module = try #require(params["module"] as? String)
                        let id = try #require(params["id"] as? String)
                        let command = UserCommand(module: module, commandID: id, title: id, summary: "",
                                                  subjectKind: "session", args: [], effects: ["read"], declaresRun: false)
                        if id == "wrapup", module == "magic-context" {
                            // The recorder sent the declared default explicitly;
                            // the phone leaves all defaulted arguments to the module.
                            #expect(params["args"] as? NSDictionary == ["messages_to_keep": 20] as NSDictionary)
                            expected["args"] = [String: String]()
                        }
                        if method == FedOperation.commandsPreview.rawValue {
                            built = UserCommandRequests.preview(command, subject: subject)
                        } else {
                            #expect(method == FedOperation.commandsRun.rawValue)
                            built = UserCommandRequests.run(
                                command, subject: subject,
                                previewVersion: try #require(params["preview_version"] as? String),
                                requestID: try #require(params["request_id"] as? String))
                        }
                    }
                }
                // Both details and commands must match the recorded request
                // even when the phone supplies its own identity to the encoder.
                let wire = try FedManagementClient.wireParams(
                    built, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method).jsonData()
                #expect(try JSONSerialization.jsonObject(with: wire) as? NSDictionary == expected as NSDictionary, "\(file)")
            }
        }
    }

    @MainActor @Test func recordedV3CardsKeepEveryFactAndTheFullEffect() async throws {
        let samples = PhoneCommandRecording.v3
        for (name, id, count) in [("03-preview-aft-status-opencode2", "aft/status", 5),
                                  ("04-preview-aft-status-broca", "aft/status", 5),
                                  ("06-preview-wrapup-opencode2", "magic-context/wrapup", 4)] {
            let preview = try samples.preview(name)
            let host = try CommandHost(list: samples.reply("01-list-opencode2", method: .commandsList),
                                       previews: [samples.reply(name, method: .commandsPreview)])
            let palette = CommandPalette(client: host, computerName: "Studio")
            palette.setSubject(try PhoneCommandSamples.subject)
            await palette.listLoaded()
            palette.pick(try #require(palette.commands.first { $0.id == id }))
            await palette.previewLoaded()
            palette.tableExpanded = true
            let content = CommandOverlayLayout.content(of: palette)
            guard case .preview(let card) = content,
                  case .available(_, let facts, _, _) = card.body else {
                Issue.record("\(name) did not become a preview card")
                continue
            }
            #expect(facts.count == count, "\(name) lost a fact")
            for width: CGFloat in [320, 393] {
                let height = CommandOverlayLayout.height(of: content, width: width)
                let view = CommandOverlayView(frame: CGRect(x: 0, y: 0, width: width, height: height))
                view.show(content, width: width)
                view.layoutIfNeeded()
                let labels = commandDescendants(view).compactMap { $0 as? UILabel }
                for fact in preview.facts.map(CommandFactLine.init) {
                    #expect(labels.contains { $0.text == fact.label }, "\(name) hid \(fact.label)")
                    #expect(labels.contains { $0.text == fact.text }, "\(name) hid \(fact.text)")
                }
                let effect = try #require(labels.first { $0.text == preview.effect })
                if preview.table != nil {
                    let tableView = try #require(commandDescendants(view).first { $0 is CommandTableView })
                    for label in commandDescendants(tableView).compactMap({ $0 as? UILabel }) {
                        let needed = ceil(label.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                                   height: CGFloat.greatestFiniteMagnitude)).width)
                        #expect(label.bounds.width >= needed, "\(name) cuts \(label.text ?? "") at width \(width)")
                    }
                }
                #expect(effect.numberOfLines == 0)
                #expect(effect.bounds.height >= ceil(effect.sizeThatFits(
                    CGSize(width: effect.bounds.width, height: .greatestFiniteMagnitude)).height))
                let scroll = try #require(commandDescendants(view).compactMap { $0 as? UIScrollView }
                    .first { $0.accessibilityIdentifier == "command-card-scroll" })
                #expect(abs(scroll.contentSize.height - CommandOverlayLayout.contentHeight(of: content, width: width)) < 1)
                #expect(height <= CommandOverlayMetrics.maximumCardHeight)
            }
            palette.setSubject(nil)
        }
    }

    @MainActor @Test func longPreviewScrollsWithoutGrowingPastTheCardLimit() throws {
        let command = try #require(UserCommandList.decode(
            PhoneCommandRecording.v3.reply("01-list-opencode2", method: .commandsList)).first)
        let facts = (0..<40).map { CommandFactLine(label: "Fact \($0)", text: "Ready", tone: .neutral, refused: false) }
        let content = CommandOverlayContent.preview(CommandPreviewCard(
            command: command, body: .available(effect: "Search is ready.", facts: facts, figure: nil, table: nil),
            waitingForApproval: false, notice: nil, tableExpanded: false))
        let width: CGFloat = 320
        let height = CommandOverlayLayout.height(of: content, width: width)
        #expect(height == CommandOverlayMetrics.maximumCardHeight)
        let view = CommandOverlayView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        view.show(content, width: width)
        view.layoutIfNeeded()
        let scroll = try #require(commandDescendants(view).compactMap { $0 as? UIScrollView }.first)
        #expect(scroll.contentSize.height > height)
        #expect(abs(scroll.contentSize.height - CommandOverlayLayout.contentHeight(of: content, width: width)) < 1)
        scroll.contentOffset.y = scroll.contentSize.height - scroll.bounds.height
        view.layoutIfNeeded()
        let last = try #require(commandDescendants(view).compactMap { $0 as? UILabel }.first { $0.text == "Fact 39" })
        #expect(scroll.bounds.contains(last.convert(last.bounds, to: scroll)))
    }

    @Test func replaysV2DetailsListsAndRefusals() throws {
        let samples = PhoneCommandRecording.v2
        for (name, runner, harness) in [("01-details-broca", "broca", "broca"),
                                        ("02-details-opencode2", "thalamus-harness", "opencode2"),
                                        ("03-details-pi", "thalamus-harness", "pi")] {
            let subject = try #require(UserCommandSubject.fromDetails(samples.reply(name, method: .sessionDetails)))
            #expect(subject.runner == runner)
            #expect(subject.harness == harness)
            #expect(subject.members.count == 3)
        }
        for (name, method, code) in [("04-details-opencode1", FedOperation.sessionDetails, "invalid_request"),
                                      ("09-unknown-module", .commandsPreview, "unknown_command")] {
            do {
                _ = try samples.reply(name, method: method)
                Issue.record("\(name) did not refuse")
            } catch {
                #expect(error.managementCode == code)
            }
        }
        let commands = try UserCommandList.decode(samples.reply("05-list-opencode2", method: .commandsList))
        #expect(commands.map(\.id) == ["magic-context/flush", "magic-context/status"])
        #expect(commands.map(\.title) == ["Flush context", "Context status"])
        #expect(commands.map(\.confirmation) == [.hold, .previewOnly])
    }

    @Test func replaysV2PreviewsAndConfirmedFlush() throws {
        let samples = PhoneCommandRecording.v2
        for (name, texts, figure) in [
            ("06-preview-flush", ["105 parts", "about 95k tokens", "about 7.7k tokens", "about 185k tokens"],
             "35% (was 46%)"),
            ("10-preview-flush-available", ["97 parts", "about 63k tokens", "about 8.4k tokens", "about 127k tokens"],
             "27% (was 35%)"),
        ] {
            let preview = try samples.preview(name)
            #expect(preview.available)
            #expect(preview.effect == "Lands queued drops and cleanup in one rebuild")
            let facts = preview.facts.map(CommandFactLine.init)
            #expect(facts.map(\.label) == ["Queued drops", "Drops remove", "Cleanup removes", "Rewrites once"])
            #expect(facts.map(\.text) == texts)
            #expect(facts.allSatisfy { !$0.refused })
            #expect(CommandFactLine.figure(try #require(preview.figure)).text == figure)
        }
        let status = try samples.preview("07-preview-status")
        #expect(status.available)
        #expect(status.effect == "Summaries are idle")
        #expect(status.facts.map(CommandFactLine.init).map(\.text) == ["46%", "75%", "105 parts", "181 messages"])
        let table = try #require(status.table)
        #expect(table.columns == ["Now"])
        #expect(table.rows.map(\.label) == [
            "Context now", "Queued tokens", "Held in recent tail", "History", "Summaries", "Applied view", "Project memories",
        ])
        let cells = table.rows.flatMap { row in row.cells.map { CommandFactLine.cell($0, row: row.label) } }
        #expect(cells.allSatisfy { !$0.refused })
        #expect(cells.map(\.text) == [
            "about 404k tokens", "about 95k tokens", "62 parts", "440 summaries", "Ready", "28 views", "475 memories",
        ])
        let preview = try samples.preview("10-preview-flush-available")
        let request = try samples.request("11-run-flush-scheduled", method: .commandsRun)
        #expect(request["preview_version"] as? String == preview.version)
        for name in ["11-run-flush-scheduled", "12-run-flush-repeat"] {
            let reply = try UserCommandRunReply.decode(samples.reply(name, method: .commandsRun))
            #expect(reply.outcome == "scheduled")
            #expect(CommandWording.outcome(reply.outcome) == "Takes effect on the Fonso's next request.")
            #expect(reply.facts.map(CommandFactLine.init).map(\.text) == [
                "97 parts", "about 72k tokens", "about 234k tokens",
            ])
        }
        #expect(try samples.data("11-run-flush-scheduled.json") == samples.data("12-run-flush-repeat.json"))
        #expect(try samples.request("11-run-flush-scheduled", method: .commandsRun) as NSDictionary
            == samples.request("12-run-flush-repeat", method: .commandsRun) as NSDictionary)
        let stale = try UserCommandRunReply.decode(samples.reply("08-run-flush-stale", method: .commandsRun))
        #expect(stale.outcome == "preview_stale")
        #expect(CommandWording.outcome(stale.outcome) == "Things changed since the preview. Check it and run again.")
    }

    @Test func replaysBothV3ListsAndEveryAFTStatusValue() throws {
        let samples = PhoneCommandRecording.v3
        for name in ["01-list-opencode2", "02-list-broca"] {
            let commands = try UserCommandList.decode(samples.reply(name, method: .commandsList))
            #expect(commands.map(\.id) == ["aft/status", "magic-context/flush", "magic-context/status", "magic-context/wrapup"])
            #expect(commands.map(\.title) == ["AFT status", "Flush context", "Context status", "Summarize history"])
            #expect(commands.map(\.confirmation) == [.previewOnly, .hold, .previewOnly, .hold])
            #expect(commands.prefix(3).allSatisfy { $0.args.isEmpty })
            #expect(commands[3].args == [.init(key: "messages_to_keep", kind: "number",
                                              label: "Keep the newest N messages", defaultValue: .number(20), options: [])])
        }
        for (name, shells, files) in [("03-preview-aft-status-opencode2", "1", "3,492"),
                                       ("04-preview-aft-status-broca", "0", "649")] {
            let status = try samples.preview(name)
            #expect(status.available)
            #expect(status.effect == "Search ready; code map ready")
            let facts = status.facts.map(CommandFactLine.init)
            #expect(facts.map(\.label) == ["Text search", "Code map", "Errors", "Warnings", "Shells running"])
            #expect(facts.map(\.text) == ["Ready", "Ready", "Unavailable", "Unavailable", shells])
            #expect(facts[2].tone == .neutral)
            #expect(facts[3].tone == .neutral)
            #expect(facts.allSatisfy { !$0.refused })
            let table = try #require(status.table)
            #expect(table.columns == ["State", "Files"])
            #expect(table.rows.map(\.label) == ["Text search", "Code map", "Meaning search"])
            #expect(table.rows.map { $0.cells.count } == [2, 2, 2])
            let cells = table.rows.flatMap { row in row.cells.map { CommandFactLine.cell($0, row: row.label) } }
            #expect(cells.allSatisfy { !$0.refused })
            #expect(cells.map(\.text) == ["Ready", files, "Ready", "Unavailable", "Off", "Unavailable"])
            #expect(cells[3].tone == .neutral)
            #expect(cells[5].tone == .neutral)
        }
    }

    @Test func replaysV3WrapupAndModuleSpecificRefusals() throws {
        let samples = PhoneCommandRecording.v3
        let wrapup = try samples.preview("06-preview-wrapup-opencode2")
        #expect(wrapup.available)
        #expect(wrapup.effect == "Older messages become summaries over one or more model runs; they leave the prompt at the next rebuild or with flush.")
        let facts = wrapup.facts.map(CommandFactLine.init)
        #expect(facts.map(\.label) == ["To summarize", "Raw history", "Stay raw", "Summarizer"])
        #expect(facts.map(\.text) == ["1,199 messages", "about 1.2M tokens", "20 messages", "Ready"])
        #expect(facts.allSatisfy { !$0.refused })
        for (name, module, reason, sentence) in [
            ("05-preview-aft-status-not-bound", "aft", "not_bound", "Agent Foundational Toolkit isn't working in this chat yet."),
            ("07-preview-wrapup-not-managed", "magic-context", "not_managed", "Context and Memory Manager doesn't manage this chat."),
        ] {
            let preview = try samples.preview(name)
            #expect(!preview.available)
            #expect(preview.reason == reason)
            #expect(CommandWording.unavailable(preview.reason, module: module) == sentence)
        }
        #expect(CommandWording.unavailable("not_bound", module: "magic-context") == "This command can't run right now.")
    }
}

@MainActor
private func commandDescendants(_ view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap(commandDescendants)
}
