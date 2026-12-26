import Foundation
import Testing
@testable import Alfonso

struct ChatRowWordsDesktopTests {
    @Test func oneLineOfMarkdownReadsAsItsWords() {
        #expect(ChatRowWords.plainLine("**Back and forward**\n- more") == "Back and forward")
        #expect(ChatRowWords.plainLine("\n\n- **What I checked:** the `r` key") == "What I checked: the r key")
        #expect(ChatRowWords.plainLine("## Rooms and the branch") == "Rooms and the branch")
        #expect(ChatRowWords.plainLine("> quoted words") == "quoted words")
        #expect(ChatRowWords.plainLine("-5 degrees - or less") == "-5 degrees - or less")
        #expect(ChatRowWords.plainLine("#42 is fixed") == "#42 is fixed")
        #expect(ChatRowWords.plainLine("") == "")
    }

    @Test func aSummaryOfTitlesIsItsTitlesOneToALine() {
        #expect(ChatRowWords.plainLines(
            "**Checking group key handling**\n\n**Reviewing choice key routing**\n\n\n**Checking group focus API**\n"
        ) == "Checking group key handling\nReviewing choice key routing\nChecking group focus API")
        #expect(ChatRowWords.plainLines("one\n- two") == "one\ntwo")
        #expect(ChatRowWords.plainLines(" \n") == "")
    }

    @Test func aSingleItemsWordsUseTheWholeStoredDelivery() throws {
        let wake = try ridingWake()
        let item = try #require(wake.items.first)
        let body = "First paragraph.\n\n**Second paragraph.**"
        #expect(ChatRowWords.wakeWords(for: item, in: wake, delivered: body) == .init(text: body))
    }

    @Test func wordsKeepTheWholeBatchAndSeekToTheItemsFirstWords() throws {
        let wake = try batchWake()
        let item = try #require(wake.items.first)
        let text = "Here are the numbers you asked for.\n\nBuild is **green**."
        let words = ChatRowWords.wakeWords(for: item, in: wake, delivered: text)
        #expect(words.text == text)
        #expect(words.seek == "Here are the numbers you asked")
        #expect(words.othersNote == "This arrived together with 39 other things; all of it is shown.")
        #expect(!words.excerpt)
    }

    @Test func oneOtherThingUsesTheSingularBatchNote() throws {
        let wake = SessionWakeRecord(items: try batchWake().items, omittedItems: nil)
        let item = try #require(wake.items.first)
        let words = ChatRowWords.wakeWords(for: item, in: wake, delivered: "Here are the numbers you asked for.")
        #expect(words.othersNote == "This arrived together with 1 other thing; both are shown.")
    }

    @Test func theExcerptIsUsedOnlyWithoutTheDeliveryAndSaysItIsAPreview() throws {
        let wake = try ridingWake()
        let item = try #require(wake.items.first)
        let words = ChatRowWords.wakeWords(for: item, in: wake, delivered: nil)
        #expect(words.text == "Delivered: the flaky test is fixed.")
        #expect(words.cutNote == "This is the start of the notice; the chat holds no more of it.")
        #expect(words.seek == nil)
    }

    @Test func commandWordsKeepTheRecordedCommandStateOutputAndCutFlag() throws {
        let records = try commandRecords()
        func command(_ id: String) throws -> ChatRowWords.Command {
            let record = try #require(records[id])
            return try #require(ChatRowWords.command(record))
        }
        let failed = try command("msg_3")
        #expect(failed.command == "cargo build --release")
        #expect(failed.standing == "Exit 1 · took 3 m")
        #expect(failed.output == "Compiling release…\nerror: build failed\n")
        #expect(failed.cutNote == "The record holds only the end of the output.")
        let completed = try command("msg_2")
        #expect(completed.standing == "Exit 0 · took 22 m")
        #expect(completed.cutNote == nil)
        #expect(try command("msg_4").standing == "Killed after 3 m")
        #expect(try command("msg_5").standing == "Timed out after 30 m")
        #expect(try command("msg_6").standing == "Watch matched · Still running, 1 m so far")

        let calls = try SessionNoticesReply.decode(fixture("phone-reader-notice-records-aft-v6", "03-notices-riding")).calls
        let record = try #require(calls["ck_one"]?.first?.noticeRecord)
        let running = try #require(ChatRowWords.command(record))
        #expect(running.standing == "Still running, 20 m so far")
        #expect(running.output.isEmpty)
    }

    @Test func finishedBackgroundCommandNamesWhatEndedAndKeepsSeconds() throws {
        let records = try commandRecords()
        let completed = try #require(records["msg_2"])
        let arrival = ChatArrival.recorded(NoticeCardSource(record: completed), delivered: nil, at: nil, id: "a")
        #expect(arrival.subject == "Ended")
        #expect(arrival.text == "Upload TestFlight 428 · 22 m 00 s")
        let runningWatch = try #require(records["msg_6"])
        #expect(ChatArrival.recorded(NoticeCardSource(record: runningWatch), delivered: nil, at: nil, id: "b").subject != "Ended")
    }

    private func fixture(_ pack: String, _ name: String) throws -> Data {
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        return try Data(contentsOf: fixtures.appendingPathComponent(pack).appendingPathComponent(name + ".json"))
    }

    private func ridingWake() throws -> SessionWakeRecord {
        let reply = try SessionNoticesReply.decode(fixture("phone-reader-wake-records-v1", "03-notices-riding-wake"))
        return try #require(reply.calls["ck_one"]?.first?.wake)
    }

    private func batchWake() throws -> SessionWakeRecord {
        let reply = try SessionWakeRecordsReply.decode(fixture("phone-reader-wake-records-v1", "02-wake-records"))
        return try #require(reply.messages["msg_3"])
    }

    private func commandRecords() throws -> [String: NoticeRecord] {
        try SessionWakeRecordsReply.decode(fixture("phone-reader-notice-records-aft-v6", "02-wake-records-with-notices")).notices
    }
}
