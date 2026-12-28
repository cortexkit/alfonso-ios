import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The library counts the work done for a chat and never gives any of it back.
/// Once a chat's account is used up, the library refuses every further reply,
/// and the reader sees plain Markdown instead of its components.
extension EngineTests {
    @Suite("Reply accounts")
    @MainActor
    struct ReplyAccountTests {
        private static let width: CGFloat = 393

        /// Prose and a callout, `count` times, with the text up to each
        /// callout's end: the points where the live reveal prepares a reply.
        private static func reply(components count: Int) -> [String] {
            var text = ""
            return (1...count).map { index in
                text += """
                The harbour preview keeps its labels clear in the evening light, and the lighthouse \
                stays readable behind the fog in part \(index).

                <Callout tone="info" title="Part \(index)">
                The labels are readable and there is still detail in the fog.
                </Callout>


                """
                return text
            }
        }

        /// Spends the account until the library refuses a reply.
        private func useUp(_ scope: OccipitalChatScope) async throws {
            let request = OccipitalRequest.reply(
                stamp: #"{"dialect":"1.0"}"#,
                layout: RichComponentMeasure.layoutJSON(width: Self.width, network: .unknown),
                steps: [.finish(tail: Data(String(repeating: "word ", count: 20_000).utf8),
                                records: RichReplyStrings.emptyRecords)])
            for _ in 0..<400 {
                let execution = await OccipitalEngine.shared.prepare(request, in: scope)
                if execution.calls.first?.status == .refused { return }
                try #require(execution.calls.allSatisfy { $0.status == .ok })
            }
            Issue.record("the account never ran out")
        }

        private func withoutDeadlines(_ body: @MainActor () async throws -> Void) async throws {
            try await ComponentSamples.withRichMetrics {
                try await OccipitalEngine.$deadlinesOffForTesting.withValue(true) { try await body() }
            }
        }

        @Test func aReplyWithManyComponentsStaysRichToItsEnd() async throws {
            let stream = RichReplyStream()
            try await withoutDeadlines {
                for (index, text) in Self.reply(components: 40).enumerated() {
                    let display = ReplyStreamingTestsHelpers.display(try ReplyPreparationTestsHelpers.message(text))
                    await stream.prepare(display, width: Self.width)
                    let prepared = try #require(stream.prepared(for: display, width: Self.width), "component \(index + 1)")
                    #expect(!prepared.plainTextOnly)
                }
            }
        }

        @Test func aNewLiveReplyDoesNotPayForTheOnesBeforeIt() async throws {
            let stream = RichReplyStream()
            let text = try #require(Self.reply(components: 1).last)
            try await withoutDeadlines {
                let first = ReplyStreamingTestsHelpers.display(try ReplyPreparationTestsHelpers.message(text, id: "first"))
                await stream.prepare(first, width: Self.width)
                try #require(stream.prepared(for: first, width: Self.width) != nil)
                try await useUp(#require(stream.scopeForTesting))

                let second = ReplyStreamingTestsHelpers.display(try ReplyPreparationTestsHelpers.message(text, id: "second"))
                await stream.prepare(second, width: Self.width)
                let prepared = try #require(stream.prepared(for: second, width: Self.width))
                #expect(!prepared.plainTextOnly)
            }
        }

        @Test func aStoredReplyGetsANewAccountWhenTheChatsIsUsedUp() async throws {
            let store = RichReplyStore()
            let text = try #require(Self.reply(components: 1).last)
            try await withoutDeadlines {
                let first = try ReplyPreparationTestsHelpers.message(text, id: "first")
                _ = await store.prepare([.turn(first)], width: Self.width)
                try #require(store.prepared(for: first, entryID: AlfonChatEntry.turn(first).id, width: Self.width) != nil)
                try await useUp(#require(store.scope))

                let second = try ReplyPreparationTestsHelpers.message(text, id: "second")
                let entry = AlfonChatEntry.turn(second)
                _ = await store.prepare([entry], width: Self.width)
                #expect(store.prepared(for: second, entryID: entry.id, width: Self.width) != nil)
                #expect(!store.isLegacy(entry))
            }
        }
    }
}
