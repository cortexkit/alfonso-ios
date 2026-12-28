import CryptoKit
import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Exercises the Broca tool-call page fixture against the production transcript decoder.
struct BrocaToolCallsVectorTests {
    @Test func brocaVectorDigestMatches() throws {
        let corpus = try requireCorpus()
        #expect(corpus.sha256 == BrocaToolCallsVectorCorpus.expectedSHA256)
    }

    @Test func chipsAreToolNamesOnly() throws {
        let corpus = try requireCorpus()
        let page = AgentTranscriptDecoder.decode(corpus.reply)
        let assistant = try #require(page.messages.first { $0.ordinal == 21 })
        #expect(assistant.blockSummaries == ["read", "bash"])
        #expect(assistant.blockSummaries == assistant.toolCalls.map(\.name))

        for message in page.messages {
            for summary in message.blockSummaries {
                #expect(!summary.contains("ok:"))
                #expect(!summary.contains("error"))
            }
        }
    }

    @Test func argumentsReachableFromToolCallDetail() throws {
        let corpus = try requireCorpus()
        let page = AgentTranscriptDecoder.decode(corpus.reply)
        let assistant = try #require(page.messages.first { $0.ordinal == 21 })

        let readCall = try #require(assistant.toolCalls.first { $0.name == "read" })
        #expect(readCall.argumentsJSON == "{\"filePath\":\"README.md\"}")
        #expect(!readCall.argumentsTruncated)
        #expect(readCall.outputBytes == 56)

        let bashCall = try #require(assistant.toolCalls.first { $0.name == "bash" })
        #expect(bashCall.argumentsJSON == "{\"command\":\"ls -la café\"}")
        #expect(!bashCall.argumentsTruncated)
        #expect(bashCall.outputBytes == 71)

        let flattened = page.messages.flatMap(\.toolCalls)
        #expect(flattened.count == 2)
        #expect(flattened[0].name == "read" && flattened[0].argumentsJSON == "{\"filePath\":\"README.md\"}")
        #expect(flattened[1].name == "bash" && flattened[1].argumentsJSON == "{\"command\":\"ls -la café\"}")
    }

    @Test func callPartWithIsErrorDecodesWithoutError() throws {
        let corpus = try requireCorpus()
        let page = AgentTranscriptDecoder.decode(corpus.reply)
        let assistant = try #require(page.messages.first { $0.ordinal == 21 })
        #expect(assistant.role == "assistant")
        #expect(assistant.text == "Looking.")
        #expect(assistant.toolCalls.count == 2)
    }

    @Test func forbiddenBodiesExcluded() throws {
        let corpus = try requireCorpus()
        let page = AgentTranscriptDecoder.decode(corpus.reply)
        #expect(corpus.resultBodiesThatMustNotAppear.count == 2)

        for forbidden in corpus.resultBodiesThatMustNotAppear {
            #expect(!forbidden.isEmpty)
            for message in page.messages {
                #expect(!message.text.contains(forbidden))
                #expect(!message.blockSummaries.contains(where: { $0.contains(forbidden) }))
                #expect(!message.reasoning.contains(where: { $0.contains(forbidden) }))
                #expect(!message.toolCalls.contains(where: {
                    $0.name.contains(forbidden) || $0.argumentsJSON.contains(forbidden)
                }))
                #expect(!message.files.contains(where: { ($0.filename ?? "").contains(forbidden) }))
            }
        }
    }

    private func requireCorpus() throws -> BrocaToolCallsVectorCorpus.Corpus {
        switch try BrocaToolCallsVectorCorpus.load() {
        case .absent:
            return try #require(
                nil,
                "held contract copy missing at \(BrocaToolCallsVectorCorpus.heldURL.path)")
        case .valid(let corpus):
            return corpus
        }
    }
}
