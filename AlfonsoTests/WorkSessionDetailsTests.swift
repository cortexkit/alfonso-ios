import Foundation
import Testing
@testable import Alfonso

/// A worker session's details as the work card reads them: the model and the
/// token counts Occipital serves (`session.details`).
struct WorkSessionDetailsTests {
    /// The details Thalamus served for a real Broca worker, recorded on the
    /// paired simulator and pinned in `phone-reader-broca-completion-v1`.
    private static func recorded() throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone-reader-broca-completion-v1/01-old-session-details.json")
        return try FedManagementClient.decodeReply(
            body: Data(contentsOf: url), method: FedOperation.sessionDetails.rawValue)
    }

    @Test func aRecordedReplyDecodesItsModelAndCounts() throws {
        let details = try WorkSessionDetails.decode(Self.recorded())
        #expect(details.model == WorkSessionDetails.Model(
            provider: "openai", model: "gpt-6.1-sol", variant: "xhigh"))
        #expect(details.usage == WorkSessionDetails.Usage(
            inputTokens: 19_282, cachedInputTokens: 54_272, cacheWriteTokens: 0,
            outputTokens: 1_135, reasoningTokens: 429, steps: 4, unreportedSteps: 0))
    }

    /// A count the reply leaves out, or one that isn't a whole number, is
    /// unknown rather than zero, and the card says so.
    @Test func aMissingCountReadsAsNotReported() throws {
        let reply = Data(#"{"usage":{"input_tokens":12,"output_tokens":true,"steps":-1}}"#.utf8)
        let usage = try #require(try WorkSessionDetails.decode(reply).usage)
        #expect(usage.inputTokens == 12)
        #expect(usage.outputTokens == nil)
        #expect(usage.steps == nil)
        let rows = Dictionary(uniqueKeysWithValues: AgentHistoryPresentation.tokenRows(usage))
        #expect(rows["New input"] == 12.formatted(.number))
        #expect(rows["Output"] == "Not reported")
        #expect(rows["Read from cache"] == "Not reported")
    }

    /// Before the session's first counted run there is no usage at all, so
    /// the card shows no token counts.
    @Test func noUsageMeansNoCounts() throws {
        let details = try WorkSessionDetails.decode(Data(#"{"model":{"model":"m"}}"#.utf8))
        #expect(details.usage == nil)
        #expect(details.model?.model == "m")
    }

    /// Steps that reported nothing get their own row, only when there are any.
    @Test func stepsWithoutCountsShowOnlyWhenThereAreSome() {
        func names(_ unreported: Int?) -> [String] {
            AgentHistoryPresentation.tokenRows(WorkSessionDetails.Usage(
                inputTokens: 1, cachedInputTokens: 1, cacheWriteTokens: 1, outputTokens: 1,
                reasoningTokens: 1, steps: 3, unreportedSteps: unreported)).map(\.0)
        }
        #expect(!names(0).contains("Steps without counts"))
        #expect(!names(nil).contains("Steps without counts"))
        #expect(names(2).contains("Steps without counts"))
    }

    /// The reader asks for exactly the session the card belongs to.
    @Test func theReadNamesTheWorkersSession() async throws {
        let client = RecordingClient()
        _ = try await client.workSessionDetails(harness: "broca", session: "alfonso:bg_1")
        #expect(await client.calls == [
            .init(method: "session.details", session: "alfonso:bg_1", harness: "broca"),
        ])
    }

    private actor RecordingClient: ManagementClient {
        struct Call: Equatable {
            let method: String
            let session: String?
            let harness: String?
        }
        private(set) var calls: [Call] = []

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            calls.append(Call(
                method: method, session: params["session"] as? String, harness: params["harness"] as? String))
            return Data("{}".utf8)
        }
    }
}
