import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A computer with recorded sign-ins, whose Model Catalog gives the reply set last.
private actor RecordedPrices: ManagementClient {
    private let list: Data
    private var prices: Data
    private(set) var reads = 0

    init(prices: Data) throws {
        list = try ManageSamples.listBody()
        self.prices = prices
    }

    func serve(_ prices: Data) { self.prices = prices }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.connectorsList.rawValue { return list }
        guard method == FedOperation.planPrices.rawValue else { throw ManagementCallError(message: "not served by this fixture: \(method)") }
        reads += 1
        return try FedManagementClient.decodeReply(body: prices, method: method)
    }
}

/// What Model Catalog recorded for phones: every plan, none, and its refusals.
@MainActor
struct PlanPricesPhoneSamplesTests {
    private static let samples = ServedSampleFolder(name: "plan-prices-phone-v1",
                                                    manifest: "08572a8e3d073df7d3237c236a063f7965541b702bcc81f183a056fca7911b49")

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    private static func body(_ file: String) throws -> Data {
        try ServedSampleFolder.bytes(samples.object(file, ["response"]))
    }

    private static func prices(_ file: String) throws -> PlanPrices {
        try PlanPrices.decode(FedManagementClient.decodeReply(body: body(file), method: FedOperation.planPrices.rawValue))
    }

    @Test func everyPlanIsRead() throws {
        let rows = try #require(try Self.samples.object("every-plan", ["response", "result"])["prices"] as? [Any])
        let prices = try Self.prices("every-plan")
        #expect(prices.plans.count == rows.count && rows.count == 57 && prices.trustID != nil)
        #expect(prices.choices(for: "openai").map(\.displayName) == [
            "Business Premium", "Business Standard", "Edu", "Enterprise", "Free", "Go", "Plus", "OpenAI, $100 a month",
            "OpenAI, $200 a month", "OpenAI, $500 a month", "Teachers",
        ])
        #expect(prices.choices(for: "anthropic").map(\.displayName) == ["Enterprise", "Ultra", "Max", "Pro", "Team Premium", "Team Standard"])
        // Every other row has a name, so none is lost.
        for provider in Set(prices.plans.map(\.providerID)).subtracting(["openai"]) {
            #expect(prices.choices(for: provider).count == prices.plans.filter { $0.providerID == provider }.count, "\(provider)")
        }

        let none = try Self.prices("no-plans-at-that-time")
        #expect(none.plans.isEmpty && none.trustID == "00112233445566778899aabbccddeeff")
    }

    /// The page asks again a minute later only when the refusal's code says
    /// that the answer can change. Each keeps the prices that are shown.
    @Test func aRefusalIsToldByItsCode() async throws {
        let cases = try #require(try Self.samples.object("refusals")["cases"] as? [[String: Any]])
        #expect(cases.count == 4)
        var asksAgain: [String: Bool] = [:]
        for sample in cases {
            let error = try #require(sample["error"] as? [String: String])
            let code = try #require(error["code"])
            let client = try RecordedPrices(prices: Self.body("every-plan"))
            let model = SignInsModel(computer: SignInsPagesTestsHelpers.work, paired: [], client: client)
            await model.load()
            let row = try #require(model.row("apikey:openai:manage-fixture"))
            await model.loadPlans(for: row)
            let shown = model.planChoices(for: row)
            #expect(shown.count == 11)

            await client.serve(try ServedSampleFolder.bytes(["error": error]))
            await model.loadPlans(for: row)
            #expect(await client.reads == 2)
            #expect(model.planChoices(for: row) == shown && !model.pricesWithdrawn(for: row), "\(code)")
            await model.loadPlans(for: row)
            asksAgain[code] = await client.reads == 3
        }
        #expect(asksAgain == ["unavailable": true, "no_coverage": false, "bad_request": false])
    }
}
