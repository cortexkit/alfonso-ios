import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A clock a test moves by hand.
final class ModelNamesClock: @unchecked Sendable {
    private let lock = NSLock()
    private var milliseconds: Int64

    init(_ start: Int64 = 1_000_000) { milliseconds = start }

    var nowMs: Int64 { lock.withLock { milliseconds } }
    func advance(_ interval: TimeInterval) { lock.withLock { milliseconds += Int64(interval * 1_000) } }
}

@MainActor
@Suite(.serialized)
struct ModelNamesTests {
    static let requested = [
        "anthropic/claude-sonnet-4-5",
        "openai/gpt-6.1-sol:xhigh",
        "anthropic-platform/claude-sonnet-4-5:high",
        "cloudflare-workers-ai/@cf/cloudflare/clef",
        "claude-sonnet-4-5",
        "poe/google/veo-3",
    ]

    static func store(_ client: ModelNamesFakeClient, clock: ModelNamesClock = ModelNamesClock()) -> ModelNamesStore {
        ModelNamesStore(client: client, nowMs: { clock.nowMs })
    }

    // MARK: Samples

    /// Each case the sample set names decodes through the production decoder:
    /// a whole id, an id with an effort, a credential provider, a model id
    /// that holds `/` and has no provider, a bare id and a retired model.
    @Test func theSampleReplyDecodesEveryCase() throws {
        let reply = try ModelNames.decode(try ModelNameSamples.reply("01-names"))
        #expect(reply.models.count == 6)

        let whole = try #require(reply.models["anthropic/claude-sonnet-4-5"])
        #expect(whole == ModelNameAnswer(name: "Claude Sonnet 4.5 (latest)", provider: "Anthropic", variant: nil))

        let effort = try #require(reply.models["openai/gpt-6.1-sol:xhigh"])
        #expect(effort.name == "GPT-6.1 Sol")
        #expect(effort.provider == "OpenAI")
        #expect(effort.variant == "xhigh")

        // A credential's provider is mapped to the catalog's own name, and the
        // effort stays the id's.
        let credential = try #require(reply.models["anthropic-platform/claude-sonnet-4-5:high"])
        #expect(credential.name == "Claude Sonnet 4.5 (latest)")
        #expect(credential.provider == "Anthropic")
        #expect(credential.variant == "high")

        // A model id that itself holds `/` has no provider name to show.
        let slashed = try #require(reply.models["cloudflare-workers-ai/@cf/cloudflare/clef"])
        #expect(slashed == ModelNameAnswer(name: "Clef", provider: nil, variant: nil))

        // A bare id and a retired model are named by nothing: `{}`.
        for id in ["claude-sonnet-4-5", "poe/google/veo-3"] {
            let answer = try #require(reply.models[id])
            #expect(answer == ModelNameAnswer(name: nil, provider: nil, variant: nil))
            #expect(ModelNames.label(id: id, answer: answer) == id)
        }

        // The lines the views draw.
        #expect(credential.line == "Claude Sonnet 4.5 (latest) · Anthropic · high")
        #expect(whole.line == "Claude Sonnet 4.5 (latest) · Anthropic")
        #expect(slashed.line == "Clef")
        #expect(ModelNames.label(id: "openai/gpt-6.1-sol:xhigh", answer: effort) == "GPT-6.1 Sol · OpenAI · xhigh")
    }

    /// The request matches the sample byte for byte, and carries no ambient
    /// identity: the computer refuses any key it didn't ask for.
    @Test func theRequestEqualsTheSampleBytes() throws {
        let expected = try ModelNameSamples.data("01-names.request.json")
        let wire = try FedManagementClient.wireParams(
            ModelNames.params(Self.requested), harness: "ck-app", sessionID: "ambient",
            callerDirectory: "/ambient", method: FedOperation.displayModelNames.rawValue)
        let sent = Data("{\"method\":\"display.model_names\",\"params\":".utf8)
            + (try wire.jsonData()) + Data("}".utf8)
        #expect(sent == expected)
        #expect(FedManagementClient.moduleOverrides[FedOperation.displayModelNames.rawValue] == "occipital")
        #expect(FedManagementClient.identityFreeOperations.contains(FedOperation.displayModelNames.rawValue))
    }

    /// The client's own request, through the store, is the sample's bytes too,
    /// and the sample's ids arrive named.
    @Test func theStoreSendsTheSampleRequestAndShowsTheNames() async throws {
        let client = ModelNamesFakeClient()
        client.answer(.reply(try ModelNameSamples.reply("01-names")))
        let store = Self.store(client)
        await store.load(Self.requested)

        let sent = try #require(client.calls.first)
        #expect(sent.bytes == (try ModelNameSamples.data("01-names.request.json")))
        #expect(store.label(for: "openai/gpt-6.1-sol:xhigh") == "GPT-6.1 Sol · OpenAI · xhigh", "the catalog's name, provider and effort")
        #expect(store.answer(for: "poe/google/veo-3") == ModelNameAnswer(name: nil, provider: nil, variant: nil))
        #expect(store.label(for: "poe/google/veo-3") == "poe/google/veo-3",
                "an empty catalog answer shows the raw id")
    }

    // MARK: Too many ids

    /// Sixty-five ids are refused, and the store never asks for that many.
    @Test func moreThanSixtyFourIDsIsRefusedAndNeverSent() async throws {
        let refusal = try ModelNameSamples.refusal("02-too-many-ids")
        #expect(refusal.managementCode == "invalid_params")

        let client = ModelNamesFakeClient()
        let over = try ModelNameSamples.requestedIDs("02-too-many-ids")
        #expect(over.count == 65)
        await #expect(throws: (any Error).self) { _ = try await client.modelNames(over) }
        #expect(client.readCount == 0, "an oversized direct read is refused without truncating or sending it")
        client.script([.reply(Data(#"{"models":{}}"#.utf8)), .reply(Data(#"{"models":{}}"#.utf8))])

        let store = Self.store(client)
        await store.load(over)
        #expect(client.calls.allSatisfy { $0.ids.count <= ModelNames.maxIDsPerRead },
                "the store split the ids, so the computer's limit was never reached")
        #expect(client.calls.map(\.ids.count) == [64, 1])
        #expect(client.calls.flatMap(\.ids) == over)
    }

    /// A hundred and thirty ids leave in batches of at most sixty-four, each id
    /// asked once even though it appears twice.
    @Test func idsAreBatchedAndRepeatsAreAskedOnce() async throws {
        let client = ModelNamesFakeClient()
        let ids = (0..<130).map { "anthropic/model-\($0)" }
        client.script((0..<3).map { _ in
            .reply(ModelNameSamples.served(#"{"models":{"anthropic/model-0":{"name":"Model 0","provider":"Anthropic"}}}"#))
        })
        let store = Self.store(client)
        await store.load(ids + ids)

        #expect(client.readCount == 3)
        #expect(client.calls.map(\.ids.count) == [64, 64, 2])
        let asked = client.calls.flatMap(\.ids)
        #expect(asked.count == Set(asked).count, "every id is asked for once")
        #expect(Set(asked) == Set(ids))
        #expect(store.label(for: "anthropic/model-0") == "Model 0 · Anthropic")
    }

    // MARK: Caching and expiry

    /// An answer is held, so a second appearance asks nothing, and it is asked
    /// again once it is thirty minutes old.
    @Test func answersAreHeldThirtyMinutesAndThenAskedAgain() async throws {
        let client = ModelNamesFakeClient()
        let first = try ModelNameSamples.reply("01-names")
        let second = ModelNameSamples.served(#"{"models":{"anthropic/claude-sonnet-4-5":{"name":"Claude Sonnet 4.5","provider":"Anthropic"}}}"#)
        client.script([.reply(first), .reply(second)])
        let clock = ModelNamesClock()
        let store = Self.store(client, clock: clock)
        await store.load(["anthropic/claude-sonnet-4-5"])
        #expect(client.readCount == 1)
        #expect(store.label(for: "anthropic/claude-sonnet-4-5") == "Claude Sonnet 4.5 (latest) · Anthropic")

        clock.advance(29 * 60)
        await store.load(["anthropic/claude-sonnet-4-5"])
        #expect(client.readCount == 1, "an answer less than thirty minutes old is not asked for again")
        #expect(store.label(for: "anthropic/claude-sonnet-4-5") == "Claude Sonnet 4.5 (latest) · Anthropic")

        clock.advance(60)
        // At thirty minutes the local formatting replaces the expired answer.
        #expect(store.answer(for: "anthropic/claude-sonnet-4-5") == nil)
        #expect(store.label(for: "anthropic/claude-sonnet-4-5") == "Sonnet 4.5 · Anthropic")
        await store.load(["anthropic/claude-sonnet-4-5"])
        #expect(client.readCount == 2)
        #expect(store.label(for: "anthropic/claude-sonnet-4-5") == "Claude Sonnet 4.5 · Anthropic")
    }

    // MARK: Refusals

    /// A retryable refusal keeps this phone's own words: the same appearance
    /// asks nothing more, a redraw asks nothing more, and only a fresh
    /// appearance asks once again.
    @Test func aRetryableRefusalShowsThePhonesWordsAndWaitsForTheNextAppearance() async throws {
        let client = ModelNamesFakeClient()
        let refused = FedFailure.moduleError(
            code: "provider_unavailable", message: "the catalog is not ready",
            detail: .object(["retryable": .bool(true)]))
        client.answer(.refusal(refused))
        let store = Self.store(client)
        await store.load(["anthropic/claude-sonnet-4-5"])
        #expect(client.readCount == 1)
        #expect(store.label(for: "anthropic/claude-sonnet-4-5") == "Sonnet 4.5 · Anthropic")

        // The same ids asked for again ask nothing more.
        await store.load(["anthropic/claude-sonnet-4-5"])
        try await ModelNamesTestsHelpers.drain()
        #expect(client.readCount == 1, "a refusal is never retried on its own")

        // Only a fresh appearance, marked as the next one, asks again, and an
        // answer then shows.
        client.answering { .reply(ModelNameSamples.served(#"{"models":{"anthropic/claude-sonnet-4-5":{"name":"Claude Sonnet 4.5 (latest)","provider":"Anthropic"}}}"#)) }
        store.noteAppeared("anthropic/claude-sonnet-4-5")
        try await ModelNamesTestsHelpers.drain()
        #expect(client.readCount == 2)
        #expect(store.label(for: "anthropic/claude-sonnet-4-5") == "Claude Sonnet 4.5 (latest) · Anthropic")

        // Once answered, the refusal is forgotten and nothing more is asked.
        await store.load(["anthropic/claude-sonnet-4-5"])
        #expect(client.readCount == 2)
    }

    /// Only `provider_unavailable` with `retryable: true` asks again. The same
    /// code without that detail, another code that carries it, and a plain
    /// error are not mistaken for that particular catalog refusal.
    @Test func onlyARetryableProviderRefusalAsksAgain() {
        let retryable = FedFailure.moduleError(
            code: "provider_unavailable", message: "later", detail: .object(["retryable": .bool(true)]))
        #expect(retryable.modelNamesRetryable)
        let notMarked = FedFailure.moduleError(code: "provider_unavailable", message: "later")
        #expect(!notMarked.modelNamesRetryable, "the detail is what says retryable, never the code alone")
        let otherCode = FedFailure.moduleError(
            code: "invalid_params", message: "ids", detail: .object(["retryable": .bool(true)]))
        #expect(!otherCode.modelNamesRetryable)
        #expect(!ManagementCallError(message: "boom", code: "something_else").modelNamesRetryable)
        #expect(!ManagementCallError(message: "boom").modelNamesRetryable)
    }

    /// A computer whose catalog doesn't offer the read answers nothing, and
    /// its rows keep this phone's own words.
    @Test func aComputerWithoutTheOperationKeepsThePhonesWords() async throws {
        let client = ModelNamesFakeClient()
        client.unoffer()
        let store = Self.store(client)
        await store.load(["anthropic/claude-sonnet-4-5"])
        #expect(client.readCount == 0)
        #expect(store.label(for: "anthropic/claude-sonnet-4-5") == "Sonnet 4.5 · Anthropic")
        #expect(store.offered == false)
    }

    // MARK: The details line

    /// The Details model line shows this phone's words, then the
    /// catalog's once the computer answers.
    @Test func theChatDetailsLineShowsThePhonesWordsThenTheAnswer() async throws {
        let client = ModelNamesFakeClient()
        client.answer(.reply(try ModelNameSamples.reply("01-names")))
        let store = Self.store(client)
        let id = "anthropic-platform/claude-sonnet-4-5:high"

        // Before any answer: today's line, formed from the id alone. A store
        // holding no answer for it shows exactly the same words.
        #expect(ModelNames.detailsLabel(model: "claude-sonnet-4-5:high", provider: "anthropic-platform", answer: nil)
                == SessionDiagnosticsPresentation.modelLine(model: "claude-sonnet-4-5:high", provider: "anthropic-platform"))
        #expect(ModelNames.detailsLabel(model: "claude-sonnet-4-5:high", provider: "anthropic-platform", answer: store.answer(for: id))
                == SessionDiagnosticsPresentation.modelLine(model: "claude-sonnet-4-5:high", provider: "anthropic-platform"))

        await store.load([id])
        #expect(ModelNames.detailsLabel(model: "claude-sonnet-4-5:high", provider: "anthropic-platform", answer: store.answer(for: id))
                == "Claude Sonnet 4.5 (latest) · Anthropic · high")
        #expect(ModelNames.detailsLabel(model: "claude-sonnet-4-5", provider: nil,
                                       answer: ModelNameAnswer(name: nil, provider: nil, variant: nil)) == "claude-sonnet-4-5")
        #expect(client.calls.first?.ids == [id])
    }

    /// A line built from a provider and a model id names the same id the
    /// header does, and one with no provider names the model alone.
    @Test func theLineFallsBackToTheSameWordsTheHeaderUsed() {
        #expect(ModelNamesStore.label(for: "anthropic/claude-opus-5-5", store: nil) == "Opus 5.5 · Anthropic")
        #expect(ModelNamesStore.label(for: "gpt-6.1-sol", store: nil)
                == SessionDiagnosticsPresentation.modelLine(model: "gpt-6.1-sol", provider: nil))
    }
}

@MainActor
extension ModelNamesTests {
    @Test func opaqueModelIDsSurviveTheTransportDecoder() throws {
        let body = Data(#"{"result":{"models":{"provider/model_with_underscores":{"name":"Catalog name"}}}}"#.utf8)
        let reply = try ModelNames.decode(FedManagementClient.decodeReply(body: body, method: FedOperation.displayModelNames.rawValue))
        #expect(reply.models["provider/model_with_underscores"]?.name == "Catalog name")
        #expect(reply.models.count == 1)
    }

    @Test func siblingAppearancesAreBatchedAndShareRepeatedIDs() async {
        let client = ModelNamesFakeClient()
        client.script(Array(repeating: .reply(Data(#"{"models":{}}"#.utf8)), count: 3))
        let store = Self.store(client)
        for index in 0..<130 {
            store.noteAppeared("provider/model-\(index)")
            store.noteAppeared("provider/model-\(index)")
        }
        await store.load([])
        #expect(client.calls.map(\.ids.count) == [64, 64, 2])
        #expect(Set(client.calls.flatMap(\.ids)).count == 130)
    }

    @Test func aDroppedConnectionWaitsForAnotherAppearance() async {
        let client = ModelNamesFakeClient()
        client.answer(.refusal(ManagementCallError(message: "connection dropped")))
        let store = Self.store(client)
        await store.load(["anthropic/claude-opus-5-5"])
        await store.load(["anthropic/claude-opus-5-5"])
        #expect(client.readCount == 1)
        #expect(store.label(for: "anthropic/claude-opus-5-5") == "Opus 5.5 · Anthropic")
        client.answer(.reply(Data(#"{"models":{"anthropic/claude-opus-5-5":{"name":"Claude Opus 5.5","provider":"Anthropic"}}}"#.utf8)))
        await store.appear(["anthropic/claude-opus-5-5"])
        #expect(client.readCount == 2)
        #expect(store.label(for: "anthropic/claude-opus-5-5") == "Claude Opus 5.5 · Anthropic")
    }

    @Test func anOperationOfferedLaterCanBeReadOnAppearance() async {
        let client = ModelNamesFakeClient()
        client.unoffer()
        let store = Self.store(client)
        await store.load(["bare-id"])
        #expect(client.readCount == 0)
        client.offer()
        client.answer(.reply(Data(#"{"models":{"bare-id":{}}}"#.utf8)))
        await store.appear(["bare-id"])
        #expect(client.readCount == 1)
        #expect(store.label(for: "bare-id") == "bare-id")
    }

    @Test func anEmptyAnswerExpiresAndANewStoreStartsEmpty() async {
        let client = ModelNamesFakeClient()
        client.answer(.reply(Data(#"{"models":{"bare-id":{}}}"#.utf8)))
        let clock = ModelNamesClock()
        let store = Self.store(client, clock: clock)
        await store.load(["bare-id"])
        #expect(store.answer(for: "bare-id") != nil)
        #expect(Self.store(client).answer(for: "bare-id") == nil)
        clock.advance(30 * 60)
        #expect(store.answer(for: "bare-id") == nil)
    }

    @Test func surfacesShareNamesOnlyWithinOneComputer() {
        let first = ModelNamesFakeClient(computerID: "model-names-shared-a")
        let sameComputer = ModelNamesFakeClient(computerID: "model-names-shared-a")
        let otherComputer = ModelNamesFakeClient(computerID: "model-names-shared-b")
        #expect(ModelNamesStore.shared(client: first) === ModelNamesStore.shared(client: sameComputer))
        #expect(ModelNamesStore.shared(client: first) !== ModelNamesStore.shared(client: otherComputer))
        #expect(ToolComponentContext(client: sameComputer).modelNames === ModelNamesStore.shared(client: first))
    }
}

@MainActor
extension ModelNamesTests {
    @Test func theHeldSamplesMatchTheirPinnedDigests() throws {
        let sums = try ModelNameSamples.data("SHA256SUMS")
        #expect(ModelNameSamples.sha256(sums) == ModelNameSamples.expectedSumsDigest)
        let lines = try #require(String(data: sums, encoding: .utf8)).split(whereSeparator: \.isNewline)
        #expect(lines.count == 4)
        for line in lines {
            let fields = line.split(whereSeparator: \.isWhitespace)
            let digest = try #require(fields.first)
            let name = try #require(fields.last)
            #expect(ModelNameSamples.sha256(try ModelNameSamples.data(String(name))) == String(digest))
        }
    }

}
