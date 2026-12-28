import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The commands contract's own samples, copied byte for byte from commons'
/// tag `user-commands-v1` (pinned in project.yml, which checks every file
/// against the tag).
enum UserCommandSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("user-commands-v1")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func json(_ name: String) throws -> Any {
        try JSONSerialization.jsonObject(with: data(name))
    }

    /// One named entry's `body` from a list of `{name, body}` samples.
    static func body(_ file: String, _ name: String) throws -> Data {
        let entries = try #require(json(file) as? [[String: Any]])
        let entry = try #require(entries.first { $0["name"] as? String == name })
        return try JSONSerialization.data(withJSONObject: try #require(entry["body"]))
    }
}

private func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// Checks a held sample set against its manifest, and the manifest against
/// the digest its producer published. `unlisted` names the files the
/// producer's manifest leaves out.
private func checkManifest(_ folder: URL, digest: String, count: Int, unlisted: Set<String> = []) throws {
    let manifest = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
    #expect(sha256(manifest) == digest)
    var listed = Set<String>()
    for line in String(decoding: manifest, as: UTF8.self).split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        let name = String(try #require(parts.count == 2 ? parts[1] : nil)).trimmingCharacters(in: .whitespaces)
        #expect(sha256(try Data(contentsOf: folder.appendingPathComponent(name))) == String(parts[0]), "\(name)")
        listed.insert(name)
    }
    #expect(listed.count == count)
    #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        == listed.union(["SHA256SUMS"]).union(unlisted))
}

@Suite("User commands wire")
struct UserCommandWireTests {
    @Test func heldSampleSetsMatchTheirManifests() throws {
        try checkManifest(UserCommandSamples.folder,
                          digest: "35bef947730911b5036c0a308ca8456fef0615644e55ff88c41565a46ea2867c", count: 9)
        try checkManifest(PhoneCommandSamples.folder,
                          digest: "8f42d95436d6ec2c5277bc84a2377e8ea276c99ecadf06e4a550a6c12a610e12", count: 40,
                          unlisted: ["README.md"])
    }

    // MARK: Decoding

    @Test func decodesContractArgumentsWithoutProducerSamples() throws {
        // No pinned producer sample (user-commands-v1, phone-commands-v4) declares these kinds yet,
        // so the bodies below follow the user-commands contract's declaration shapes.
        let body = try CommandSettingsSamples.list(args: #"""
        [{"key":"note","kind":"text","label":"Note","default":""},
         {"key":"pin","kind":"toggle","label":"Pin note","default":false},
         {"key":"owner","kind":"agent","label":"Owner","default":"Alfonso"},
         {"key":"mode","kind":"choice","label":"Mode","default":"keep","options":[{"value":"keep","label":"Keep current"},{"value":"name","label":"Naming"}]},
         {"key":"chat","kind":"session","label":"Chat","default":{"runner":"r","harness":"h","session":"s"}},
         {"key":"future","kind":"future_kind","label":"Future","default":[1,null,{"enabled":true}]}]
        """#)
        let args = try #require(UserCommandList.decode(body).first).args
        try #require(args.count == 6)
        #expect(args.map(\.key) == ["note", "pin", "owner", "mode", "chat", "future"])
        #expect(args.map(\.kind) == ["text", "toggle", "agent", "choice", "session", "future_kind"])
        #expect(args.map(\.isEditable) == [true, true, true, true, false, false])
        #expect(args[0].defaultValue == .string(""))
        #expect(args[1].defaultValue == .toggle(false))
        #expect(args[2].defaultValue == .string("Alfonso"))
        #expect(args[3].defaultValue == .string("keep"))
        #expect(args[3].options == [.init(value: "keep", label: "Keep current"), .init(value: "name", label: "Naming")])
        #expect(args[4].defaultValue == .uneditable(Data(#"{"harness":"h","runner":"r","session":"s"}"#.utf8)))
        #expect(args[5].defaultValue == .uneditable(Data(#"[1,null,{"enabled":true}]"#.utf8)))
    }

    @Test func retainsReadableCommandsAndArgumentsWithUnrecognizedMembers() throws {
        let data = try CommandSettingsSamples.list(args: #"""
        [{"key":"note","kind":"text","label":"This long label must wrap but does not hide the command","hint":{"future":true}}]
        """#, extraCommandMembers: #", "terminal_only": true"#)
        let commands = try UserCommandList.decode(data)
        #expect(commands.count == 1)
        let arg = try #require(commands.first?.args.first)
        #expect(arg.label == "This long label must wrap but does not hide the command")
        #expect(arg.defaultValue == nil)
    }

    @Test(arguments: [
        "null", #"[{"kind":"number","label":"Count"}]"#,
        #"[{"key":"n","label":"Count","default":20}]"#,
        #"[{"key":"n","kind":"number","label":1}]"#,
        #"[{"key":"n","kind":"number","label":"Count","default":true}]"#,
        #"[{"key":"n","kind":"toggle","label":"Toggle","default":1}]"#,
        #"[{"key":"n","kind":"text","label":"Text","default":null}]"#,
        #"[{"key":"n","kind":"agent","label":"Owner","default":{}}]"#,
        #"[{"key":"n","kind":"session","label":"Session"}]"#,
        #"[{"key":"n","kind":"session","label":"Session","default":{"runner":"r","harness":"h"}}]"#,
        #"[{"key":"n","kind":"future","label":"Future"}]"#,
        #"[{"key":"n","kind":"choice","label":"Choice"}]"#,
        #"[{"key":"n","kind":"choice","label":"Choice","options":[{"label":"No value"}]}]"#,
        #"[{"key":"n","kind":"choice","label":"Choice","default":"not_an_option","options":[{"value":"keep","label":"Keep current"}]}]"#,
    ])
    func skipsUnreadableCommandsWithoutHidingOtherCommands(args: String) throws {
        let pinned = try #require(UserCommandSamples.json("list.json") as? [String: Any])
        let entries = try #require(pinned["commands"] as? [[String: Any]])
        let mixed = try CommandSettingsSamples.list(args: args, alongside: entries)
        #expect(try UserCommandList.decode(mixed).map(\.id) == ["example-context/flush", "example-context/status", "example-code-tools/status"])
    }

    @Test func decodesTheMergedListAndItsConfirmations() throws {
        let commands = try UserCommandList.decode(UserCommandSamples.data("list.json"))
        #expect(commands.map(\.id) == ["example-context/flush", "example-context/status", "example-code-tools/status"])
        let flush = commands[0]
        #expect(flush.title == "Flush context")
        #expect(flush.effects == ["reversible", "context_change"])
        #expect(flush.declaresRun)
        #expect(flush.confirmation == .hold)
        #expect(commands[1].confirmation == .previewOnly)
        #expect(commands[2].confirmation == .previewOnly)
    }

    /// Each head's details name its runner as Occipital knows it, which the
    /// phone can't work out for itself: a Pi head's runner is
    /// `thalamus-harness`, not `pi`.
    @Test func detailsNameEachHeadsSubject() throws {
        for (name, runner, harness) in [("01-details-broca", "broca", "broca"),
                                        ("02-details-opencode2", "thalamus-harness", "opencode2"),
                                        ("03-details-pi", "thalamus-harness", "pi")] {
            let subject = try #require(UserCommandSubject.fromDetails(
                PhoneCommandSamples.reply(name, method: .sessionDetails)), "\(name)")
            #expect(subject.runner == runner, "\(name)")
            #expect(subject.harness == harness, "\(name)")
            #expect(subject.members.count == 3)
        }
        // An OpenCode 1 head's details are refused, so it has no subject.
        #expect(throws: (any Error).self) {
            try PhoneCommandSamples.reply("04-details-opencode1", method: .sessionDetails)
        }
        do {
            _ = try PhoneCommandSamples.reply("04-details-opencode1", method: .sessionDetails)
        } catch {
            #expect(error.managementCode == "invalid_request")
        }
    }

    @Test func decodesTheRecordedListAndAFlushThatCannotRunYet() throws {
        let commands = try UserCommandList.decode(PhoneCommandSamples.reply("05-list-opencode2", method: .commandsList))
        #expect(commands.map(\.title) == ["Flush context", "Context status"])
        #expect(commands.map(\.module) == ["magic-context", "magic-context"])
        #expect(commands.map(\.confirmation) == [.hold, .previewOnly])

        let flush = try PhoneCommandSamples.preview("13-preview-flush-unavailable")
        #expect(!flush.available)
        #expect(flush.reason == "queued_in_recent_tail")
        #expect(CommandWording.unavailable(flush.reason, module: "magic-context")
            == "Everything marked to be dropped is from the Fonso's latest work, so nothing can be taken out yet.")
    }

    @Test func anApproximateZeroReadsNone() throws {
        let fact = try #require(CommandFact(object: [
            "label": "Queued tokens", "value": 0.0, "unit": "tokens", "approx": true] as [String: Any]))
        #expect(CommandFactLine(fact).text == "none")
    }

    @Test func decodesTheRecordedRunsAndRefusals() throws {
        let scheduled = try UserCommandRunReply.decode(
            PhoneCommandSamples.reply("11-run-flush-scheduled", method: .commandsRun))
        #expect(scheduled.outcome == "scheduled")
        #expect(scheduled.open == nil)
        #expect(scheduled.facts.map(CommandFactLine.init).map(\.text) == [
            "97 parts", "about 72k tokens", "about 234k tokens",
        ])
        // A repeat under the same request id is answered from the module's
        // stored reply, byte for byte.
        #expect(try PhoneCommandSamples.data("12-run-flush-repeat.json")
            == PhoneCommandSamples.data("11-run-flush-scheduled.json"))
        #expect(try PhoneCommandSamples.params("12-run-flush-repeat", method: .commandsRun)
            == PhoneCommandSamples.params("11-run-flush-scheduled", method: .commandsRun))

        let stale = try UserCommandRunReply.decode(PhoneCommandSamples.reply("08-run-flush-stale", method: .commandsRun))
        #expect(stale.outcome == "preview_stale")

        do {
            _ = try PhoneCommandSamples.reply("09-unknown-module", method: .commandsPreview)
            Issue.record("unknown_command was not a refusal")
        } catch {
            #expect(error.managementCode == "unknown_command")
        }
    }

    @Test func decodesEveryCommonsPreview() throws {
        let flush = try UserCommandPreview.decode(UserCommandSamples.body("previews.json", "flush_available"))
        #expect(flush.available)
        #expect(flush.effect == "Lands queued drops and cleanup in one rebuild")
        let facts = flush.facts.map(CommandFactLine.init)
        #expect(facts.map(\.label) == ["Queued drops", "Removes", "Cleanup", "Rewrites once"])
        #expect(facts[1].text == "about 18k tokens")
        let figure = CommandFactLine.figure(try #require(flush.figure))
        #expect(figure.label == "Context after")
        #expect(figure.text == "61% (was 78%)")

        for (name, reason) in [("flush_nothing_to_land", "nothing_to_land"), ("flush_thinking_hold", "thinking_hold"),
                               ("flush_not_managed", "not_managed"), ("flush_summary_running", "summary_running"),
                               ("code_not_bound", "not_bound"), ("code_paused_low_disk", "paused_low_disk")] {
            let preview = try UserCommandPreview.decode(UserCommandSamples.body("previews.json", name))
            #expect(!preview.available)
            #expect(preview.reason == reason)
            let sentence = CommandWording.unavailable(preview.reason, module: "magic-context")
            #expect(!sentence.contains(reason), "\(name) shows its raw code")
        }
        // AFT knows this reason; it doesn't describe Magic Context's queued
        // drops, so that module still gets the generic line for not_bound.
        #expect(CommandWording.unavailable("not_bound", module: "aft") == "Agent Foundational Toolkit isn't working in this chat yet.")
        #expect(CommandWording.unavailable("not_bound", module: "magic-context") == "This command can't run right now.")
        #expect(CommandWording.unavailable("future_reason", module: "aft") == "This command can't run right now.")
        #expect(CommandWording.unavailable("queued_in_recent_tail", module: "magic-context")
            != CommandWording.unavailable("not_bound", module: "magic-context"))

        let code = try UserCommandPreview.decode(UserCommandSamples.body("previews.json", "code_status"))
        let table = try #require(code.table)
        #expect(table.columns == ["State", "Files"])
        let tests = table.rows[1]
        #expect(CommandFactLine.cell(tests.cells[0], row: tests.label).text == "Building, 40%")
        #expect(CommandFactLine.cell(tests.cells[1], row: tests.label).text == "200")

        // A null table is no table.
        let nullTable = try UserCommandPreview.decode(Data(#"{"version":"v","available":true,"table":null}"#.utf8))
        #expect(nullTable.table == nil)
    }

    @Test func decodesEveryCommonsRunReply() throws {
        let scheduled = try UserCommandRunReply.decode(UserCommandSamples.body("run-replies.json", "flush_scheduled"))
        #expect(scheduled.outcome == "scheduled")
        #expect(scheduled.facts.count == 4)
        #expect(CommandWording.outcome("scheduled") == "Takes effect on the Fonso's next request.")
        #expect(CommandWording.outcome("applied") == "Done.")

        let module = try UserCommandRunReply.decode(UserCommandSamples.body("run-replies.json", "module_outcome"))
        #expect(module.open == UserCommandRunReply.Open(kind: "artifact", id: "example-artifact"))
        // An outcome this app doesn't know may mean nothing ran: its line
        // claims neither a run nor success, and it doesn't get the tick.
        #expect(CommandWording.outcome(module.outcome) == "It ended with an answer this app doesn't know.")
        #expect(!CommandWording.succeeded(module.outcome))
        #expect(CommandWording.succeeded("applied") && CommandWording.succeeded("scheduled"))

        for name in ["declined", "expired"] {
            let reply = try UserCommandRunReply.decode(UserCommandSamples.body("run-replies.json", name))
            #expect(CommandWording.outcome(reply.outcome).contains("nothing ran"))
            #expect(!CommandWording.succeeded(reply.outcome))
        }
    }

    /// A command whose approval couldn't be asked for, or had to wait behind
    /// another, ran nothing: it doesn't read as a finished command.
    @Test func anApprovalThatCouldNotBeAskedIsNotAFinishedCommand() {
        #expect(CommandWording.outcome("approval_unavailable") == "The computer couldn't ask, or nobody answered. Nothing ran.")
        #expect(CommandWording.outcome("approval_busy")
                    == "Another approval is waiting, or one was just declined. Nothing ran. Try again in a minute.")
        for outcome in ["approval_unavailable", "approval_busy"] {
            #expect(!CommandWording.succeeded(outcome), "\(outcome) counted as done")
        }
    }

    /// Agent Coordination's own exchanges for stopping everything and for Do not disturb. Each reason and each outcome has a sentence of
    /// its own, and only what was done counts as done.
    @Test func stoppingEverythingAndDoNotDisturbHaveTheirOwnWords() throws {
        let file = TestFolders.fixtures.appendingPathComponent("chat-commands-v1-pretag/exchanges.json")
        let recorded = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: Any]])
        let offered = try #require((recorded["describe"]?["reply"] as? [String: Any])?["commands"] as? [[String: Any]])
        let commands = offered.compactMap { UserCommandList.decodeCommand($0, module: "prefrontal-core") }
        #expect(commands.map(\.commandID) == ["stop_everything", "do_not_disturb"] && commands.map(\.confirmation) == [.hold, .tap])
        var reasons: [String: String] = [:], outcomes: [String: String] = [:]
        for (name, exchange) in recorded where name.hasPrefix("preview-") || name.hasPrefix("run-") {
            let reply = try JSONSerialization.data(withJSONObject: try #require(exchange["reply"]))
            if name.hasPrefix("run-") {
                let answer = try UserCommandRunReply.decode(reply)
                outcomes[answer.outcome] = CommandWording.outcome(answer.outcome)
                #expect(CommandWording.succeeded(answer.outcome) == (answer.outcome == "applied"), "\(name)")
                #expect(answer.facts.map(CommandFactLine.init).allSatisfy { !$0.refused }, "\(name)")
            } else {
                let preview = try UserCommandPreview.decode(reply)
                #expect(preview.available == (preview.reason == nil), "\(name)")
                if let reason = preview.reason { reasons[reason] = CommandWording.unavailable(reason, module: "prefrontal-core") }
                #expect(preview.facts.map(CommandFactLine.init).allSatisfy { !$0.refused }, "\(name)")
            }
        }
        #expect(reasons == [
            "nothing_running": "Nothing is running in this chat.", "already_on": "This is already on.", "already_off": "This is already off.",
            "program_not_answering": "The program that runs this chat isn't answering. Try again in a moment.",
            "not_supported_here": "The program that runs this chat can't do this yet.",
        ])
        #expect(outcomes == [
            "applied": "Done.", "not_applied": "Nothing was changed.",
            "stop_incomplete": "Stopped, but something may still be running.", "stop_all_turn_not_ended": "The reply hasn't ended yet. Run it again.",
            "outcome_unknown": CommandWording.uncertain, "preview_stale": "Things changed since the preview. Check it and run again.",
            "request_conflict": "Nothing ran: the computer has seen this request before, with other settings.",
        ])
    }

    /// Magic Context's "Run dreamer now" answers `started`: the run began.
    @Test func runDreamerNowStartedIsADoneCommand() throws {
        let fixtures = TestFolders.fixtures
            .appendingPathComponent("mc-user-commands-samples-v8")
        let reply = try UserCommandRunReply.decode(
            Data(contentsOf: fixtures.appendingPathComponent("dreamer-run-now-run.json")))
        #expect(reply.outcome == "started")
        #expect(CommandWording.outcome(reply.outcome) == "Started.")
        #expect(CommandWording.succeeded(reply.outcome))
    }

    /// Magic Context's Summarize history answers `not_ready` when it hasn't
    /// read the chat yet: nothing started, and the person tries again. It
    /// isn't a finished command.
    @Test func summarizeHistoryNotReadyIsNotAFinishedCommand() throws {
        let fixtures = TestFolders.fixtures
            .appendingPathComponent("mc-user-commands-samples-v8")
        let reply = try UserCommandRunReply.decode(
            Data(contentsOf: fixtures.appendingPathComponent("wrapup-run-not-ready.json")))
        #expect(reply.outcome == "not_ready")
        #expect(CommandWording.outcome(reply.outcome) == "Not ready yet. Try again in a moment.")
        #expect(!CommandWording.succeeded(reply.outcome))
    }

    @Test func factsAreWordedByTheSharedLibraryAndRefusalsKeepTheirLabel() throws {
        let entries = try #require(UserCommandSamples.json("facts.json") as? [[String: Any]])
        #expect(entries.count == 32)
        for entry in entries {
            let name = try #require(entry["name"] as? String)
            let body = try #require(entry["body"])
            let fact = try #require(CommandFact(object: body))
            let line = CommandFactLine(fact)
            if entry["valid"] as? Bool == true {
                #expect(!line.refused, "\(name) was refused")
                #expect(line.text != CommandFactLine.placeholder)
            } else {
                #expect(line.refused, "\(name) was accepted")
                #expect(line.text == CommandFactLine.placeholder)
                #expect(line.tone == .neutral)
                let label = (entry["body"] as? [String: Any])?["label"] as? String
                #expect(line.label == (label ?? ""), "\(name)")
            }
        }
        #expect(try FactFormatting.format(#"{"label":"State","state":"ready","approx":false}"#)
                == .refused(label: "State", code: "fact_conflict"))
    }

    // MARK: Requests

    /// The bodies equal the recorded ones. The relay refuses unknown fields, so
    /// no identity field may ride along. The run is the recorded scheduled
    /// flush, on the head whose context was flushed.
    @Test func listPreviewAndRunBodiesEqualTheRecordings() throws {
        let subject = try PhoneCommandSamples.subject
        let commands = try UserCommandList.decode(PhoneCommandSamples.reply("05-list-opencode2", method: .commandsList))
        func object(_ params: [String: any Sendable], _ method: FedOperation) throws -> NSDictionary {
            let wire = try FedManagementClient.wireParams(
                params, harness: "ck-app", sessionID: "ckios-ambient", callerDirectory: "/ambient",
                method: method.rawValue).jsonData()
            return try #require(JSONSerialization.jsonObject(with: wire) as? NSDictionary)
        }
        #expect(try object(UserCommandRequests.list(subject: subject), .commandsList)
            == PhoneCommandSamples.params("05-list-opencode2", method: .commandsList))
        #expect(try object(UserCommandRequests.preview(commands[0], subject: subject), .commandsPreview)
            == PhoneCommandSamples.params("06-preview-flush", method: .commandsPreview))
        #expect(try object(UserCommandRequests.preview(commands[1], subject: subject), .commandsPreview)
            == PhoneCommandSamples.params("07-preview-status", method: .commandsPreview))
        let recordedRun = try PhoneCommandSamples.params("11-run-flush-scheduled", method: .commandsRun)
        let runSubject = try #require((recordedRun["subject"] as? [String: Any])?["session"] as? [String: Any])
        let flushedHead = try #require(UserCommandSubject(json: runSubject))
        #expect(try object(UserCommandRequests.run(
            commands[0], subject: flushedHead,
            previewVersion: "3dd0c2a179159231107b9768dc8aa6b35013e5e807e2831cfdd7307e6beebb6a",
            requestID: "sample-flush-v2"), .commandsRun) == recordedRun)
    }

    /// The caller's folder and session ID that the encoder is given stay out of
    /// the request, which is the recorded one plus the two chat options added
    /// since that recording.
    @MainActor @Test func detailsRequestCarriesTheCommandSubjectFlagAndKeepsTheHarness() throws {
        let recorded = try PhoneCommandSamples.params("02-details-opencode2", method: .sessionDetails)
        let session = try #require(recorded["session"] as? String)
        let harness = try #require(recorded["harness"] as? String)
        let wire = try FedManagementClient.wireParams(
            SessionStop.detailsParams(session: session, harness: harness),
            harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient",
            method: FedOperation.sessionDetails.rawValue).jsonData()
        let expected = NSMutableDictionary(dictionary: recorded)
        expected["attachmentLimits"] = true
        expected["messageTool"] = true
        #expect(try JSONSerialization.jsonObject(with: wire) as? NSDictionary == expected)
        let built = try JSONSerialization.jsonObject(with: FedJSONObject.snapshot(
            SessionStop.detailsParams(session: session, harness: harness)).jsonData()) as? NSDictionary
        #expect(built == expected)
    }

    @Test func commonsRequestShapesMatch() throws {
        let requests = try #require(UserCommandSamples.json("requests.json") as? [String: Any])
        let listSubject = try #require((requests["list"] as? [String: Any])?["subject"] as? [String: Any])
        let session = try #require(listSubject["session"] as? [String: Any])
        let subject = try #require(UserCommandSubject(json: session))
        let command = try UserCommandList.decode(UserCommandSamples.data("list.json"))[0]
        func object(_ params: [String: any Sendable]) throws -> NSDictionary {
            try #require(JSONSerialization.jsonObject(with: FedJSONObject.snapshot(params).jsonData()) as? NSDictionary)
        }
        #expect(try object(UserCommandRequests.list(subject: subject)) == requests["list"] as? NSDictionary)
        #expect(try object(UserCommandRequests.preview(command, subject: subject)) == requests["app_preview"] as? NSDictionary)
        #expect(try object(UserCommandRequests.run(
            command, subject: subject, previewVersion: "view42-queue7-summary3", requestID: "Example_1-retry"))
            == requests["app_run"] as? NSDictionary)
        // A fresh id is 1–64 characters of [A-Za-z0-9_-].
        let id = UserCommandRequests.makeRequestID()
        #expect(id.wholeMatch(of: #/[A-Za-z0-9_-]{1,64}/#) != nil)
        #expect(id != UserCommandRequests.makeRequestID())
    }

    @Test func commandOperationsGoOutWithoutIdentityAndRouteToOccipital() {
        for operation in [FedOperation.commandsList, .commandsPreview, .commandsRun] {
            #expect(FedManagementClient.identityFreeOperations.contains(operation.rawValue))
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
            #expect(ModuleRoutedClient.commandOperations.contains(operation.rawValue))
        }
    }

    // MARK: Confirmation

    @Test(arguments: [
        (["read"], false, CommandConfirmation.previewOnly),
        (["read"], true, .previewOnly),
        (["reversible"], false, .previewOnly),
        (["reversible"], true, .tap),
        (["reversible", "context_change"], true, .hold),
        (["context_change"], true, .hold),
        (["narrow"], true, .hold),
        (["ends"], true, .hold),
        (["writes_files"], true, .hold),
        (["spend"], true, .holdThenBiometric),
        (["destroys"], true, .holdThenBiometric),
        (["widen"], true, .biometric),
        (["widen", "reversible"], true, .biometric),
        (["widen", "ends"], true, .holdThenBiometric),
        (["future_effect"], true, .previewOnly),
        (["reversible", "future_effect"], true, .previewOnly),
        ([], true, .previewOnly),
    ])
    func effectsDecideTheConfirmation(effects: [String], declaresRun: Bool, expected: CommandConfirmation) {
        #expect(CommandConfirmation(effects: effects, declaresRun: declaresRun) == expected)
    }

    @Test func aReadCommandThatDeclaresRunStillOffersNoRun() throws {
        let invalid = try #require(UserCommandSamples.json("invalid.json") as? [[String: Any]])
        let body = try #require(invalid.first { $0["name"] as? String == "read_with_run" }?["body"] as? [String: Any])
        let command = try #require(UserCommandList.decodeCommand(body, module: "example"))
        #expect(command.declaresRun)
        #expect(command.confirmation == .previewOnly)
    }

    // MARK: Subjects

    @Test func detailsWithoutASubjectOfferNoCommands() throws {
        #expect(UserCommandSubject.fromDetails(Data(#"{"sender":{"interrupt":true}}"#.utf8)) == nil)
        #expect(UserCommandSubject.fromDetails(Data(#"{"subject":{"runner":"r","session":"s"}}"#.utf8)) == nil)
        #expect(UserCommandSubject.fromDetails(Data(#"{"subject":{"runner":"","harness":"h","session":"s"}}"#.utf8)) == nil)
        #expect(try UserCommandList.decode(Data(#"{"commands":[]}"#.utf8)).isEmpty)
    }
}
