import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct ToolCallModelTests {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
    private static let now: UInt64 = 1_793_500_010_000
    private static let zone = "Europe/Madrid"

    private func reply(_ file: String, method: String) throws -> [String: Any] {
        let data = try ToolDisplaySamples.data(file)
        let body = try FedManagementClient.decodeReply(body: data, method: method)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private func samplePage() throws -> AgentTranscriptPage {
        AgentTranscriptDecoder.decode(try reply("01-page-with-call-keys.json", method: "session.transcript_page"))
    }

    private func sampleRecords() throws -> ToolCallRecordsReply {
        try ToolDisplaySamples.completedCalls()
    }

    @Test func onlyTheExactToolPartSuppliesItsPagesFiles() throws {
        let url = Self.fixtures.appendingPathComponent("phone-reader-tool-output-v1/05-picture-and-document.json")
        let body = try FedManagementClient.decodeReply(body: Data(contentsOf: url), method: FedOperation.sessionTranscriptPage.rawValue)
        var object = try ToolDisplayWire.object(body)
        let whole = try #require(AgentTranscriptDecoder.decode(object).messages.first?.toolCalls.first)
        #expect(whole.output == "before-media\nafter-media")
        var row = whole
        row.schemaPin = "fixture-pin"
        func files(_ result: AgentToolCall) throws -> [[String: Any]] {
            let input = try #require(ToolCallTemplateInput.page(for: row, wholeCall: result))
            let view = try #require(ToolCallJSON.decode(input.view) as? [String: Any])
            return try #require(view["media"] as? [[String: Any]])
        }
        let media = try files(whole)
        try #require(media.count == 2)
        var keyedRow = row
        keyedRow.callKey = "another-key"
        #expect(whole.files(for: keyedRow).isEmpty)
        var earlier = row
        earlier.messageOrdinal = 8
        #expect(whole.files(for: earlier).isEmpty)
        var otherName = row
        otherName.name = "read"
        #expect(whole.files(for: otherName).isEmpty)
        #expect(NSDictionary(dictionary: media[0]) == ["id": "2bb3f6f7eb60006453f46d1a1f6fb72cb30be54fbe604d29a31a8a41cc0a5fe7",
                                                      "mime": "image/png", "bytes": 4749, "width": 640, "height": 160] as NSDictionary)
        #expect(NSDictionary(dictionary: media[1]) == ["id": "b7442ba422acb7aa7660b99e95858e049e8fac32dbc1b34a19e285b1adc0ae2f",
                                                      "mime": "application/pdf", "bytes": 584] as NSDictionary)
        // Even a summary with an exact copy of the media member cannot supply a file.
        var message = try #require((object["messages"] as? [[String: Any]])?.first)
        var summary = try #require((message["toolCalls"] as? [[String: Any]])?.first)
        let part = try #require((message["parts"] as? [[String: Any]])?.first)
        let originals = try #require(part["media"] as? [[String: Any]])
        var invalid = try #require(originals.first)
        invalid["sha256"] = "not-a-digest"
        #expect(ToolResultFile(invalid) == nil)
        invalid = try #require(originals.first)
        invalid["type"] = "image"
        #expect(ToolResultFile(invalid) == nil)
        invalid["type"] = "file"
        invalid["width"] = true
        invalid["height"] = 1.5
        invalid["byteCount"] = -1
        let unknown = try #require(ToolResultFile(invalid))
        #expect(Set(unknown.templateValue.keys) == ["id", "mime"])
        summary["media"] = part["media"]
        message["toolCalls"] = [summary]
        var unrelated = part
        unrelated["callId"] = "other"
        for (exact, parts) in [(false, [part]), (true, [unrelated]), (true, [part, part])] {
            message["parts"] = parts
            object["messages"] = [message]
            object["fullContent"] = exact
            let other = try #require(AgentTranscriptDecoder.decode(object).messages.first?.toolCalls.first)
            #expect(try files(other).isEmpty)
        }
    }

    /// What a call was given belongs to its tool, so the names in it stay as
    /// the tool wrote them, whether the call comes with the chat or is read whole.
    @Test func anEntryKeepsTheNamesInACallsInput() throws {
        let sample = ChatListSample.call("read", message: 8, input: ["file_path": "a", "nested": ["old_string": "b"]],
                                         ["callId": "c", "schemaPin": "pin",
                                          "inputTruncatedFields": ["/file_path", "/nested/old_string"]])
        let wire = try JSONSerialization.data(withJSONObject: ["entries": [sample.raw]])
        for operation in [FedOperation.sessionChatWatch, .sessionChatRead] {
            let verbatim = FedManagementClient.verbatimReplyOperations.contains(operation.rawValue)
            let body = FedManagementWatch.normalised(wire, verbatim: verbatim)
            let raw = try #require((ToolDisplayWire.object(body)["entries"] as? [[String: Any]])?.first)
            let call = try #require(ChatListEntry(raw)?.message.toolCalls.first)
            #expect(call.input == #"{"file_path":"a","nested":{"old_string":"b"}}"#)
            #expect(call.inputTruncatedFields == ["/file_path", "/nested/old_string"])
            #expect(call.callID == "c" && call.schemaPin == "pin")
        }
    }

    @Test func transcriptNormalizationPreservesOnlyToolInputObjects() throws {
        let input: [String: Any] = ["file_path": "a", "nested": ["old_string": "b"]]
        let wire = try JSONSerialization.data(withJSONObject: ["result": [
            "next_before_ordinal": 4,
            "messages": [[
                "ordinal": 8, "role": "assistant", "message_id": "m",
                "tool_calls": [["name": "read", "call_id": "c"]],
                "parts": [
                    ["type": "tool", "call_id": "c", "part_index": 2, "schema_pin": "pin",
                     "input": input, "input_truncated_fields": ["/file_path", "/nested/old_string"]],
                    ["type": "future", "input": ["file_path": "still normalized"]],
                ],
            ]],
        ]])
        let body = try FedManagementClient.decodeReply(body: wire, method: FedOperation.sessionTranscriptPage.rawValue)
        let unwrapped = try JSONSerialization.jsonObject(with: body)
        // The client performs the same normalization again after its call.
        let object = try #require(TranscriptJSONNormalizer.camelize(unwrapped) as? [String: Any])
        let page = AgentTranscriptDecoder.decode(object)
        let message = try #require(page.messages.first)
        let call = try #require(message.toolCalls.first)
        #expect(page.nextBeforeOrdinal == 4)
        #expect(message.messageID == "m")
        #expect(call.callID == "c" && call.partIndex == 2)
        #expect(call.input == #"{"file_path":"a","nested":{"old_string":"b"}}"#)
        #expect(call.inputTruncatedFields == ["/file_path", "/nested/old_string"])
        let messages = try #require(object["messages"] as? [[String: Any]])
        let parts = try #require(messages[0]["parts"] as? [[String: Any]])
        #expect((parts[1]["input"] as? [String: String]) == ["filePath": "still normalized"])
    }

    @Test func theTransportPreservesSampleCallKeysAndOpaqueDisplayData() throws {
        let records = try reply("05-records.json", method: FedOperation.recordedObjects.rawValue)
        let calls = try #require(records["calls"] as? [String: Any])
        #expect(Set(calls.keys) == ["ck_ls", "ck_edit"])
        #expect(calls["ckLs"] == nil && calls["ckEdit"] == nil)
        for operation in [FedOperation.sessionToolDetail, .displayViews, .displayTemplate] {
            let wire = try JSONSerialization.data(withJSONObject: ["result": [
                "tp1:bash_status:pin:1": ["provider_field": 1],
            ]])
            let decoded = try FedManagementClient.decodeReply(body: wire, method: operation.rawValue)
            let object = try #require(JSONSerialization.jsonObject(with: decoded) as? [String: [String: Int]])
            #expect(object == ["tp1:bash_status:pin:1": ["provider_field": 1]])
        }
    }

    private func decode(_ calls: [[String: Any]], parts: [[String: Any]] = [], ordinal: Int = 8) throws -> AgentTranscriptMessage {
        let wire = try JSONSerialization.data(withJSONObject: ["result": ["messages": [[
            "ordinal": ordinal, "role": "assistant", "blockSummaries": calls.map { $0["name"] as? String ?? "read" },
            "toolCalls": calls, "parts": parts,
        ]]]])
        let body = try FedManagementClient.decodeReply(body: wire, method: "session.transcript_page")
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(AgentTranscriptDecoder.decode(object).messages.first)
    }

    private func expectFixture(_ name: String, _ value: ToolCallTemplateInput) throws {
        // Encode the evaluation's complete inputs, not only view, so the golden
        // bytes also pin projection markers, evaluation time and the device zone.
        let object: [String: Any] = [
            "input": try JSONSerialization.jsonObject(with: Data(value.input.utf8)),
            "inputTruncatedFields": value.inputTruncatedFields,
            "view": try JSONSerialization.jsonObject(with: Data(value.view.utf8)),
            "nowMs": value.nowMs, "zone": value.zone,
        ]
        let actual = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        let expected = try Data(contentsOf: Self.fixtures.appendingPathComponent("tool-call-view-expected/\(name).json"))
        #expect(actual == expected, "\(name): \(String(decoding: actual, as: UTF8.self))")
    }

    @Test func sampleToolPartsDecodeByCallIDAndBuildCanonicalRows() throws {
        let calls = try #require(samplePage().messages.first).toolCalls
        #expect(calls.map(\.index) == [0, 1, 2, 3])
        #expect(calls.map(\.callID) == ["call_ls", "call_edit", "call_read", "call_two"])
        #expect(calls.map(\.callKey) == ["ck_ls", "ck_edit", "ck_read", "ck_two"])
        #expect(calls.map(\.partKey) == ["0", "1", "2", "3"])
        #expect(calls.map(\.partIndex) == [0, 1, 2, 3])
        #expect(calls.allSatisfy { $0.messageOrdinal == 1 && $0.phase == nil && $0.schemaPin != nil })
        #expect(calls.allSatisfy { !$0.isError && $0.resultIsError == nil && $0.output == nil })
        #expect(calls[0].schemaPin == "tp1:bash:\(String(repeating: "b", count: 64)):1")
        #expect(calls[0].inputTruncatedFields == ["/command"])
        #expect(calls.dropFirst().allSatisfy { $0.inputTruncatedFields.isEmpty })
        let flow = ToolChipFlowView()
        flow.configure(names: ["bash", "edit", "read", "twice"], calls: calls, onSelect: { _ in })
        #expect(flow.chips.count == 4)
        #expect(flow.chips.compactMap(\.call) == calls)
        let records = try sampleRecords()
        #expect(records.calls["ck_edit"]?.hasDetail == true)
        #expect(records.calls["ck_ls"]?.hasDetail == false)
        for (call, fixture) in zip(calls, ["bash-row", "edit-row", "read-row", "twice-row"]) {
            let row = try #require(ToolCallTemplateInput.row(for: call, records: records, nowMs: Self.now, zone: Self.zone))
            try expectFixture(fixture, row)
        }
    }

    @Test func samplePageUsesWholeArgumentsAndExistingDetailButNoOutput() throws {
        let calls = try #require(samplePage().messages.first).toolCalls
        let edit = calls[1]
        let detail = ToolCallDetailReply.decode(try reply("06-detail.json", method: "session.tool_detail"), callKey: "ck_edit")
        let page = try #require(ToolCallTemplateInput.page(
            for: edit, wholeCall: edit, records: sampleRecords(), detail: detail, nowMs: Self.now, zone: Self.zone))
        try expectFixture("edit-page", page)
        #expect(ToolCallTemplateInput.page(for: calls[0], wholeCall: calls[0]) == nil)
    }

    @Test func recordingsFillThePageViewOfARunningAndAnEndedCommand() throws {
        let call = try #require(ToolLiveSamples.messages().flatMap(\.toolCalls).first)
        func records(_ file: String) throws -> ToolCallRecordsReply {
            ToolCallRecordsReply.decode(try ToolLiveSamples.reply(file, .recordedObjects))
        }
        func detail(_ file: String) throws -> ToolCallDetailReply {
            ToolCallDetailReply.decode(try ToolLiveSamples.reply(file, .sessionToolDetail), callKey: "ck_test")
        }
        func page(_ records: ToolCallRecordsReply, _ detail: ToolCallDetailReply?) throws -> ToolCallTemplateInput {
            try #require(ToolCallTemplateInput.page(
                for: call, wholeCall: call, records: records, detail: detail, nowMs: Self.now, zone: Self.zone))
        }
        // Templates may name `live`, but it never holds anything.
        let running = try page(records("05-records-running"), nil)
        #expect(try ToolLiveSamples.viewFacts(running) == #"{"completion":null,"detail":null,"live":null,"media":[],"output":null,"reads":null,"record":null,"start":{"description":"Run the module tests"}}"#)
        #expect(try page(records("05-records-running"), detail("07-detail-live")).view == running.view)

        let final = try detail("11-detail")
        let ended = try page(records("09-records-ended"), final)
        #expect(try ToolLiveSamples.viewFacts(ended) == #"{"completion":null,"detail":{"output":"running 12 tests\ntest a ... ok\ntest result: ok. 12 passed\n"},"live":null,"media":[],"output":null,"reads":null,"record":{"description":"Run the module tests","durationMs":61200,"exitCode":0,"outcome":"success"},"start":null}"#)

        // A record wins over a start held beside it.
        var both = try records("09-records-ended")
        both.calls["ck_test"]?.start = #"{"description":"late"}"#
        #expect(try page(both, final).view == ended.view)
        // Another call's detail never reaches this page.
        var other = final
        other.callKey = "ck_other"
        #expect(try page(records("05-records-running"), other).view == running.view)
        let row = try #require(ToolCallTemplateInput.row(
            for: call, records: records("05-records-running"), nowMs: Self.now, zone: Self.zone))
        #expect(try ToolLiveSamples.viewFacts(row) == #"{"completion":null,"record":null,"start":{"description":"Run the module tests"}}"#)
    }

    @Test func anExactReadSuppliesWholePageInputAndOutputWithoutTheRowProjection() throws {
        let rowCall = try #require(samplePage().messages.first?.toolCalls.first)
        let command = "echo " + String(repeating: "z", count: 3000)
        let arguments = try #require(ToolCallJSON.encode(["command": command, "opaque_key": ["n": 1.25]]))
        let whole = try #require(decode([
            ["name": "bash", "callId": "call_ls", "arguments": arguments, "argumentsTruncated": false],
        ], parts: [[
            "type": "tool", "callId": "call_ls", "callKey": "ck_ls",
            "content": "whole output\n", "isError": false,
        ]], ordinal: 1).toolCalls.first)
        let page = try #require(ToolCallTemplateInput.page(
            for: rowCall, wholeCall: whole, records: sampleRecords(), nowMs: Self.now, zone: Self.zone))
        #expect(page.input.utf8.count > 2048)
        #expect(page.inputTruncatedFields.isEmpty)
        try expectFixture("bash-whole-page", page)
        var truncated = whole
        truncated.argumentsTruncated = true
        #expect(ToolCallTemplateInput.page(for: rowCall, wholeCall: truncated) == nil)
        var unkeyed = whole
        unkeyed.callKey = nil
        #expect(ToolCallTemplateInput.page(for: rowCall, wholeCall: unkeyed) != nil)
        unkeyed.messageOrdinal = 99
        #expect(ToolCallTemplateInput.page(for: rowCall, wholeCall: unkeyed) == nil)
    }

    @Test func unknownUnansweredAndMissingTimesAndOutputStayExplicitlyNull() throws {
        let call = try #require(decode([[
            "name": "read", "callId": "u", "schemaPin": "pin", "input": ["path": "README.md"],
            "phase": "unanswered", "unanswered": "a_future_reason", "isError": true,
        ]]).toolCalls.first)
        #expect(call.phase == .unanswered)
        #expect(call.unanswered == "other")
        #expect(call.isError)
        #expect(call.resultIsError == nil)
        let row = try #require(ToolCallTemplateInput.row(for: call, nowMs: Self.now, zone: Self.zone))
        try expectFixture("unknown-unanswered-row", row)
        for reason in ["interrupted", "cancelled", "denied", "not_executed"] {
            let known = try #require(decode([["name": "read", "phase": "unanswered", "unanswered": reason]]).toolCalls.first)
            #expect(known.unanswered == reason)
        }
    }

    @Test func storedToolPhaseUsesTheResultNotTheFinishTime() throws {
        let cases: [([String: Any], String)] = [
            (["unanswered": "interrupted", "outputBytes": 0], "unanswered"),
            (["outputBytes": 0], "answered"),
            (["content": ""], "answered"),
            (["content": "partial", "contentTruncated": true], "answered"),
            (["finishedAtMs": 25], "running"),
            ([:], "running"),
        ]
        for (fields, expected) in cases {
            let call = try storedToolCall(fields)
            #expect(call.phase == nil, "Stored parts do not carry a phase")
            let row = try #require(ToolCallTemplateInput.row(for: call))
            let page = try #require(ToolCallTemplateInput.page(for: call, wholeCall: call))
            #expect(try templatePhase(row) == expected, "Row phase from \(fields)")
            #expect(try templatePhase(page) == expected, "Page phase from \(fields)")
            if fields["contentTruncated"] as? Bool == true {
                #expect(call.output == nil, "The clipped text must not be sent to a template as whole output")
            }
        }
    }

    @Test func liveFramePhaseWinsOverResultEvidence() throws {
        let exact = try storedToolCall(["content": "Output so far.", "outputBytes": 14])
        var live = exact
        live.phase = ToolCallPhase.decode("running", status: nil)
        let row = try #require(ToolCallTemplateInput.row(for: live))
        let page = try #require(ToolCallTemplateInput.page(for: live, wholeCall: exact))
        #expect(try templatePhase(row) == "running")
        #expect(try templatePhase(page) == "running")
    }

    private func storedToolCall(_ fields: [String: Any]) throws -> AgentToolCall {
        let part: [String: Any] = ["type": "tool", "tool": "read", "callId": "c", "callKey": "key",
                                   "schemaPin": "pin", "input": [:]]
        let message = try decode([["name": "read", "callId": "c", "arguments": "{}", "argumentsTruncated": false]],
                                 parts: [part.merging(fields) { _, field in field }])
        return try #require(message.toolCalls.first)
    }

    private func templatePhase(_ input: ToolCallTemplateInput) throws -> String {
        let view = try #require(ToolCallJSON.decode(input.view) as? [String: Any])
        let call = try #require(view["call"] as? [String: Any])
        return try #require(call["phase"] as? String)
    }

    @Test func onlyExplicitBooleanResultFlagsBecomeViewBooleans() throws {
        for (flag, expected): (Any, Bool?) in [
            (true, true), (false, false), (NSNull(), nil), (1, nil), (0, nil), ("true", nil),
        ] {
            let call = try #require(decode([["name": "read", "callId": "c"]], parts: [[
                "type": "tool", "callId": "c", "status": "completed", "isError": flag,
            ]]).toolCalls.first)
            #expect(call.resultIsError == expected)
            #expect(call.isError == (expected == true))
        }
        let running = try #require(decode([["name": "read", "phase": "running", "isError": false]]).toolCalls.first)
        #expect(running.resultIsError == nil)
    }

    @Test func reorderedPartsAndSummaryMembersDoNotShiftDroppedCalls() throws {
        let message = try decode([
            ["name": "read", "callId": "a"], ["callId": "dropped"],
            ["name": "read", "callId": "b", "callKey": "summary-key", "phase": "answered", "isError": false],
        ], parts: [
            ["type": "tool", "callId": "b", "callKey": "part-key", "schemaPin": "second", "input": ["path": "b"]],
            ["type": "reasoning", "callId": "a", "callKey": "wrong-kind"],
            ["type": "tool", "callId": "a", "callKey": "first", "schemaPin": "first", "input": ["path": "a"]],
        ])
        #expect(message.toolCalls.map(\.index) == [0, 2])
        #expect(message.toolCalls.map(\.callKey) == ["first", "summary-key"])
        #expect(message.toolCalls.map(\.schemaPin) == ["first", "second"])
        #expect(message.toolCalls[1].resultIsError == false)
    }

    @Test func recordsAndCompletionsUseCallKeysWhileChipsKeepTheirPositions() throws {
        let first = try decode([
            ["name": "read", "callId": "a", "callKey": "a", "schemaPin": "pin", "input": [:]],
            ["callId": "unnamed"],
            ["name": "read", "callId": "b", "callKey": "b", "schemaPin": "pin", "input": [:]],
        ])
        let second = try decode([
            ["name": "read", "callId": "c", "schemaPin": "pin", "input": [:]],
        ], ordinal: 9)
        let calls = [first, second].flatMap(\.toolCalls)
        #expect(calls.map(\.index) == [0, 2, 0])
        #expect(calls.map(\.callKey) == ["a", "b", nil])
        let records = ToolCallRecordsReply.decode(["calls": [
            "a": ["record": ["outcome": "held"]],
            "b": ["completion": ["outcome": "success"]],
            "3": ["record": ["wrong": true]], "unknown": ["completion": ["wrong": true]],
        ]])
        let views = try calls.map { call in
            let value = try #require(ToolCallTemplateInput.row(for: call, records: records))
            return try #require(ToolCallJSON.decode(value.view) as? [String: Any])
        }
        #expect((views[0]["record"] as? [String: String])?["outcome"] == "held")
        #expect(views[0]["completion"] is NSNull)
        #expect(views[1]["record"] is NSNull)
        #expect((views[1]["completion"] as? [String: String])?["outcome"] == "success")
        #expect(views[2]["record"] is NSNull && views[2]["completion"] is NSNull)
        // A message's chips keep the places of its calls, the unnamed one included.
        let flow = ToolChipFlowView()
        flow.configure(names: ["read", "read", "read"], calls: first.toolCalls, onSelect: { _ in })
        #expect(flow.chips.map { $0.call?.index } == [0, nil, 2])
    }

    @Test func legacyCallsRemainChipsAndMissingProjectionDoesNotBuildARow() throws {
        let message = try decode([["name": "read", "arguments": "{}", "argumentsTruncated": false]])
        let call = try #require(message.toolCalls.first)
        #expect(call.input == nil && call.schemaPin == nil && call.callKey == nil)
        #expect(ToolCallTemplateInput.row(for: call) == nil)
        let flow = ToolChipFlowView()
        flow.configure(names: message.blockSummaries, calls: message.toolCalls, onSelect: { _ in })
        #expect(flow.chips.count == 1 && flow.chips[0].call == call)
        for raw: [String: Any] in [
            ["name": "read", "schemaPin": "pin"], ["name": "read", "input": [:]],
            ["name": "read", "schemaPin": "pin", "input": "not an object"],
        ] {
            let incomplete = try #require(decode([raw]).toolCalls.first)
            #expect(ToolCallTemplateInput.row(for: incomplete) == nil)
        }
    }

    @Test func pageRejectsOtherCallsAndIgnoresOtherKeysDetail() throws {
        let calls = try #require(samplePage().messages.first).toolCalls
        let call = calls[1]
        #expect(ToolCallTemplateInput.page(for: call, wholeCall: calls[2]) == nil)
        let wrongDetail = ToolCallDetailReply.decode(["detail": ["wrong": true]], callKey: "unknown")
        let page = try #require(ToolCallTemplateInput.page(for: call, wholeCall: call, detail: wrongDetail))
        let view = try #require(ToolCallJSON.decode(page.view) as? [String: Any])
        #expect(view["detail"] is NSNull)
        #expect(view["output"] is NSNull)
        #expect(ToolCallDetailReply.decode([:], callKey: "ck_edit").detail == nil)
    }

    @Test func evaluationDefaultsUseTheCurrentTimeAndDeviceZone() throws {
        let call = try #require(samplePage().messages.first?.toolCalls.first)
        let before = UInt64(Date().timeIntervalSince1970 * 1000)
        let row = try #require(ToolCallTemplateInput.row(for: call))
        let after = UInt64(Date().timeIntervalSince1970 * 1000)
        #expect(before <= row.nowMs && row.nowMs <= after)
        #expect(row.zone == TimeZone.current.identifier)
    }
}
