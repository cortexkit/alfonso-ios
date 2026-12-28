import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct ToolCallPageDesktopTests {
    @Test func callStepsKeepTranscriptOrderAndStopAtTheEnds() throws {
        // The phone reader supplies tool summaries with the original part indexes.
        let messages = try decode(#"""
            [{"ordinal":1,"messageId":"a","role":"assistant","parts":[{"type":"tool","tool":"edit"},{"type":"text","text":"Words"},{"type":"tool","tool":"bash"}],"toolCalls":[{"name":"edit","partIndex":0},{"name":"bash","partIndex":2}]},
             {"ordinal":2,"messageId":"b","role":"assistant","parts":[{"type":"reasoning","text":"Thought"},{"type":"tool","tool":"read"}],"toolCalls":[{"name":"read","partIndex":1}]}]
            """#)
        let a = try #require(messages.first?.toolCalls)
        let b = try #require(messages.last?.toolCalls)
        try #require(a.count == 2 && b.count == 1)
        let history = ToolCallPageHistory(messages)
        let first = history.position(of: a[0])
        #expect(first.label == "1 of 3")
        #expect(first.before == nil)
        #expect(first.after?.messageID == "a" && first.after?.call.partIndex == 2)
        let middle = history.position(of: a[1])
        #expect(middle.before?.messageID == "a" && middle.before?.call.partIndex == 0)
        #expect(middle.after?.messageID == "b" && middle.after?.call.partIndex == 1)
        let last = history.position(of: b[0])
        #expect(last.before?.messageID == "a" && last.before?.call.partIndex == 2)
        #expect(last.after == nil)
    }

    /// Every call opens on View, as on the desktop, whether or not it has a
    /// template.
    @Test func everyCallOpensOnView() {
        #expect(ToolCallPageTab.initial == .view)
        let page = ToolCallDetailViewController(call: AgentToolCall(name: "unknown_tool", argumentsJSON: "{}", argumentsTruncated: false,
                                                                          outputBytes: nil, index: 0))
        #expect(page.selectedTab == .view)
    }

    @Test func failedFullReadKeepsTheBoundedInputUntilTheRightCallArrives() async throws {
        let messages = try decode(#"""
            [{"ordinal":1,"messageId":"a","role":"assistant","toolCalls":[{"name":"edit","callKey":"c","input":{"path":"pré…"},"inputTruncatedFields":["/path"],"outputBytes":1024}]}]
            """#)
        let row = try #require(messages.first?.toolCalls.first)
        let fake = ToolDisplayFake()
        let chat = AlfonChatViewController(agentLabel: "Agent", session: "example",
            sender: LiveAlfonChatSender(client: fake, session: "example"), client: fake, harness: "opencode2", levelWiring: .fixture())
        await fake.enqueueBody(#"{"code":"timeout","message":"Occipital didn't answer in time."}"#,
                               for: .sessionTranscriptPage)
        let failed = await chat.wholeCall(for: row)
        #expect(failed == nil)
        let locale = Locale(identifier: "en_US_POSIX")
        let bounded = ToolCallPageRaw(row: row, exact: failed)
        #expect(bounded.shortened)
        #expect(ToolCallPageRaw.size(bounded.inputBytes.map(Int64.init)) == "Not reported")
        #expect(bounded.input == #"{"path":"pré…"}"#)
        #expect(ToolCallPageRaw.size(bounded.outputBytes, locale: locale) == "1.0 KB")
        #expect(bounded.output == nil)

        await fake.enqueueBody(#"""
            {"result":{"messages":[{"ordinal":1,"messageId":"a","role":"assistant","toolCalls":[{"name":"edit","callKey":"other","content":"wrong"},{"name":"edit","callKey":"c","arguments":"{\"path\":\"préface\"}","argumentsTruncated":false,"content":"right"}]}]}}
            """#, for: .sessionTranscriptPage)
        let exact = try #require(await chat.wholeCall(for: row))
        let raw = ToolCallPageRaw(row: row, exact: exact)
        #expect(!raw.shortened)
        #expect(raw.input == #"{"path":"préface"}"#)
        #expect(ToolCallPageRaw.size(raw.inputBytes.map(Int64.init)) == "19 B")
        #expect(raw.output == "right")
        let read = try #require(await fake.requests.last)
        #expect(read.operation == FedOperation.sessionTranscriptPage.rawValue && read.params["messageOrdinal"] as? Int64 == 1)

        // A host that couldn't give the whole message says so; its call
        // isn't whole, so it counts as no read.
        await fake.enqueueBody(#"""
            {"result":{"fullContentUnavailable":"matching tool result not retained or not yet recorded for read","messages":[{"ordinal":1,"messageId":"a","role":"assistant","toolCalls":[{"name":"edit","callKey":"c","arguments":"{\"path\":\"préface\"}","argumentsTruncated":false}]}]}}
            """#, for: .sessionTranscriptPage)
        #expect(await chat.wholeCall(for: row) == nil)
    }

    @Test func aWholeAnswerPrefersTheSelectedKeyOverAnEarlierUnkeyedCall() async throws {
        // A shorter page omitted the first call. Its position in the whole
        // answer isn't the position of the call the person tapped.
        let messages = try decode(#"""
            [{"ordinal":7,"messageId":"m","role":"assistant","toolCalls":[{"name":"read","callKey":"ck_page","callId":"same","partIndex":0}]}]
            """#)
        let selected = try #require(messages.first?.toolCalls.first)
        let fake = ToolDisplayFake()
        let chat = AlfonChatViewController(agentLabel: "Agent", session: "example",
            sender: LiveAlfonChatSender(client: fake, session: "example"), client: fake, harness: "opencode2", levelWiring: .fixture())
        let before = #"{"name":"read","callId":"same","content":"first"}"#
        let whole = #"{"name":"read","callId":"same","callKey":"ck_page","partIndex":1,"content":"selected"}"#
        func read(_ calls: [String]) async -> AgentToolCall? {
            let reply = #"{"result":{"fullContent":true,"messages":[{"ordinal":7,"messageId":"m","role":"assistant","toolCalls":[\#(calls.joined(separator: ","))]}]}}"#
            await fake.enqueueBody(reply, for: .sessionTranscriptPage)
            return await chat.wholeCall(for: selected)
        }
        let exact = try #require(await read([before, whole]))
        #expect(exact.output == "selected" && exact.callKey == selected.callKey)
        #expect(await read([whole, whole]) == nil)
        #expect(await read([before, before]) == nil)
        #expect(await read([before])?.output == "first")
    }

    @Test func rowsSupplyTheTitleAndTheTranscriptSuppliesTheOutcomeAndTime() throws {
        let messages = try decode(#"""
            [{"ordinal":1,"messageId":"a","role":"assistant","toolCalls":[{"name":"edit","status":"error","isError":true,"startedAtMs":1500,"finishedAtMs":2590},{"name":"edit","unanswered":"denied"},{"name":"bash","status":"running","startedAtMs":1},{"name":"edit","status":"completed"}]}]
            """#)
        let calls = try #require(messages.first?.toolCalls)
        try #require(calls.count == 4)
        let header = ToolCallPageHeader(call: calls[0], title: "The row title", subtitle: "src", author: "Agent", now: 3000)
        #expect(header.title == "The row title" && header.subtitle == "src" && header.author == "Agent")
        #expect(header.duration == "1.1 s")
        #expect(header.outcome?.isDanger == true)
        #expect(ToolCallPageHeader.outcome(for: calls[1])?.label == "Refused")
        #expect(ToolCallPageHeader(call: calls[2], title: "", subtitle: "", author: "", now: 60001).elapsed == "1 m 00 s")
        #expect(ToolCallPageHeader.outcome(for: calls[3])?.label == "Done")
    }

    @Test func rawKeepsJSONAndPlainTextUnchanged() {
        let json = #"{"clé":"value","count":3,"ready":false}"#
        var call = AgentToolCall(name: "read", argumentsJSON: json, argumentsTruncated: false, outputBytes: nil, index: 0)
        call.output = "word  \n\n"
        let raw = ToolCallPageRaw(row: call, exact: call)
        #expect(raw.input == json)
        #expect(raw.output == "word  \n\n")
    }

    @Test func displayReadsAddressTheOpenedCallsPinAndDetail() async throws {
        let fake = ToolDisplayFake()
        let store = ToolDisplayStore(client: fake, harness: "opencode2", session: "example")
        let pin = "tp1:edit:\(String(repeating: "e", count: 64)):1"
        let call = AgentToolCall(name: "edit", argumentsJSON: "", argumentsTruncated: true, outputBytes: nil,
                                 index: 0, schemaPin: pin, callKey: "opened")
        store.updateShownCalls([call])
        store.setPageOnScreen(true)
        defer { store.setPageOnScreen(false) }
        try await fake.enqueue("02-views", for: .displayViews)
        await store.refresh()
        _ = await store.detail(for: call)
        let requests = await fake.requests
        let views = try #require(requests.first { $0.operation == FedOperation.displayViews.rawValue })
        #expect(views.params["pins"] as? [String] == [pin])
        let digest = try #require(store.view(for: pin)?.page)
        #expect(requests.contains { $0.operation == FedOperation.displayTemplate.rawValue && $0.params["digest"] as? String == digest })
        let detail = try #require(requests.first { $0.operation == FedOperation.sessionToolDetail.rawValue })
        #expect(detail.params["callKey"] as? String == "opened")
    }

    private func decode(_ messages: String) throws -> [AgentTranscriptMessage] {
        let data = Data("{\"messages\":\(messages)}".utf8)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return AgentTranscriptDecoder.decode(object).messages
    }
}
