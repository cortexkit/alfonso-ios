import Foundation
import Testing
@testable import Alfonso

/// A message to a chat whose program isn't on its computer, from Chat Views'
/// recorded replies: the occipital repository's tag
/// `phone-reader-harness-not-installed-v1`.
struct SendHarnessMissingTests {
    @Test(arguments: [
        ("01-send-not-installed", "Claude Code isn't installed",
         "This chat needs Claude Code, and studio doesn't have it. Install it there, then send again. Your message stays here."),
        ("02-send-broken", "Claude Code doesn't start",
         "The copy of Claude Code on studio doesn't work. Install it again there, then send again. Your message stays here."),
    ])
    func theCardNamesTheProgramAndTheComputer(sample: String, title: String, explanation: String) async throws {
        let error = try #require(await refusal(try reply(sample)))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "studio")
        #expect(problem.kind == .triesEnded, "the same message can be sent again under its own id")
        #expect(problem.title == title && problem.explanation == explanation && problem.detail == nil)
        #expect(problem.namingAgent("Juniper") == problem)
        #expect(problem.missingProgram == .claudeCode && problem.isHarnessBroken == (sample == "02-send-broken"))
        #expect(error.transientRunnerRefusal(on: .occipital) == nil, "waiting doesn't help")
    }

    @Test func anOlderChatViewsNamesNoProgram() async throws {
        let older = String(decoding: try reply("01-send-not-installed"), as: UTF8.self)
            .replacingOccurrences(of: #""harness":"claude-code""#, with: #""other":true"#)
        let error = try #require(await refusal(Data(older.utf8)))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date())
        #expect(problem.title == "Its program isn't installed")
        #expect(problem.missingProgram == nil)
        #expect(problem.explanation.hasPrefix("This chat needs its program, and the computer doesn't have it."))
    }

    @Test func afterTheInstallTheMessageGoesThrough() async throws {
        #expect(await refusal(try reply("03-send-again-after-install")) == nil)
    }

    private func refusal(_ body: Data) async -> (any Error)? {
        let send = PromptUploadSend(client: RecordedReply(body: body), store: ChatUploadStore(root: scratch()),
                                    sentStore: SentMessageStore(directory: scratch()))
        do {
            let outcome = try await send.send(session: "s", harness: "claude-code", text: "Hello", attachments: [], messageID: "c1")
            #expect(SendProblem.forOutcome(outcome, at: Date()) == nil)
            return nil
        } catch {
            return error
        }
    }

    private func reply(_ sample: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-harness-not-installed-v1/\(sample).json"))
    }

    private func scratch() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("send-harness-missing-\(UUID())")
    }
}

private struct RecordedReply: ManagementClient {
    let body: Data

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == "session.enqueue_user_message")
        return try FedManagementClient.decodeReply(body: body, method: method)
    }
}
