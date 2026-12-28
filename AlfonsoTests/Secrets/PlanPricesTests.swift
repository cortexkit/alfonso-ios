import CryptoKit
import Foundation
import Testing
@testable import Alfonso
import SubcFed
@testable import AlfonsoTestSupport

/// Model Catalog's `plan.prices` replies, from the served payloads at
/// fusiform `c1b2ff8c` (`crates/fusiform-module/fixtures/served-payloads.json`),
/// copied into `Fixtures/fusiform-plan-prices-c1b2ff8c` with a `SHA256SUMS`
/// of our copy. Only the sentences that say where a value comes from
/// (such as `basis` and `source_ref`) are shorter than there: Model Catalog
/// shortened them in its later samples because they described real accounts. Each case's response object goes
/// through `PlanPrices.decode`, the reader a live reply takes.
@Suite struct PlanPricesTests {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("fusiform-plan-prices-c1b2ff8c")

    static func cases() throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: folder.appendingPathComponent("served-payloads.json"))
        let all = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var cases: [String: [String: Any]] = [:]
        for (name, value) in all where name.hasPrefix("plan.prices") {
            cases[name] = try #require(value as? [String: Any])
        }
        return cases
    }

    static func response(_ name: String) throws -> (object: [String: Any], bytes: Data) {
        let recorded = try #require(try cases()[name])
        let object = try #require(recorded["response"] as? [String: Any])
        return (object, try JSONSerialization.data(withJSONObject: object))
    }

    @Test func theCopyMatchesItsSum() throws {
        let sums = try String(contentsOf: Self.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let parts = sums.split(whereSeparator: \.isWhitespace)
        try #require(parts.count == 2)
        let data = try Data(contentsOf: Self.folder.appendingPathComponent(String(parts[1])))
        #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == String(parts[0]))
    }

    @Test func everyRecordedReplyReadsEveryRow() throws {
        let cases = try Self.cases()
        #expect(cases.count == 11)
        for (name, recorded) in cases {
            let request = try #require(recorded["request"] as? [String: Any])
            #expect(request["name"] as? String == FedOperation.planPrices.rawValue, "\(name)")
            let response = try Self.response(name)
            let rows = try #require(response.object["prices"] as? [Any])
            #expect(try PlanPrices.decode(response.bytes).plans.count == rows.count, "\(name)")
        }
    }

    @Test func theSheetOffersEveryPricedPlanInTheCatalogsOrder() throws {
        let prices = try PlanPrices.decode(Self.response("plan.prices — current model speed tiers").bytes)
        // OpenAI's `pro` is an API plan string the catalog won't price.
        #expect(prices.plans.map(\.tier) == ["plus", "pro", "pro_100", "pro_200", "pro_500"])
        let choices = prices.choices(for: "openai")
        #expect(choices.map(\.tier) == ["plus", "pro_100", "pro_200", "pro_500"])
        #expect(choices.map(\.displayName) == ["Plus", "OpenAI, $100 a month", "OpenAI, $200 a month",
                                               "OpenAI, $500 a month"])

        let every = try PlanPrices.decode(Self.response("plan.prices — every curated row").bytes)
        #expect(every.choices(for: "anthropic").map(\.displayName) == ["Ultra", "Max", "Pro"])
        #expect(every.choices(for: "deepseek").isEmpty)
    }

    /// The row the catalog won't price (OpenAI's `pro`) leaves `price` out
    /// and carries a `refusal_reason`; that's the contract, never a null.
    @Test func aRowTheCatalogWontPriceIsLeftOut() throws {
        var response = try Self.response("plan.prices — current model speed tiers").object
        let rows = try #require(response["prices"] as? [[String: Any]])
        let refused = try #require(rows.first { $0["tier"] as? String == "pro" })
        #expect(refused["price"] == nil && refused["refusal_reason"] is String)
        let prices = try PlanPrices.decode(Self.response("plan.prices — current model speed tiers").bytes)
        #expect(prices.plans.first { $0.tier == "pro" }?.unpriced == true)
        #expect(!prices.choices(for: "openai").map(\.tier).contains("pro"))

        // Synthetic: with a vendor's name the same row is a plan people hold.
        var enterprise = refused
        enterprise["tier"] = "enterprise"
        enterprise["name"] = "Enterprise"
        response["prices"] = [enterprise, refused]
        let named = try PlanPrices.decode(JSONSerialization.data(withJSONObject: response))
        #expect(named.choices(for: "openai").map(\.displayName) == ["Enterprise"])

        // Synthetic: a price in a shape this build can't read keeps the row
        // on offer, named by its tier id.
        var odd = try #require(rows.first { $0["tier"] as? String == "plus" })
        odd["name"] = nil
        odd["price"] = ["amount": "twenty"]
        odd["refusal_reason"] = nil
        response["prices"] = [odd]
        let unreadable = try PlanPrices.decode(JSONSerialization.data(withJSONObject: response))
        #expect(unreadable.choices(for: "openai").map(\.displayName) == ["plus"])
    }

    @Test func amountsAreWrittenAsListPrices() {
        #expect(PlanPrices.amount(.init(currency: "USD", exponent: 2, minorUnits: 2000, period: "month")) == "$20")
        #expect(PlanPrices.amount(.init(currency: "USD", exponent: 2, minorUnits: 1250, period: "month")) == "$12.50")
        #expect(PlanPrices.amount(.init(currency: "EUR", exponent: 2, minorUnits: 100000, period: nil)) == "EUR 1,000")
        let euro = PlanPrices.Plan(providerID: "mistral", providerName: "Mistral", tier: "pro", name: nil,
                                   price: .init(currency: "EUR", exponent: 2, minorUnits: 10000, period: "month"))
        #expect(euro.displayName == "Mistral, EUR 100 a month")
        // A price that doesn't name its period reads as the tier id.
        let unread = PlanPrices.Plan(providerID: "openai", providerName: "OpenAI", tier: "pro_100", name: nil,
                                     price: .init(currency: "USD", exponent: 2, minorUnits: 10000, period: nil))
        #expect(unread.displayName == "pro_100")
    }

    @Test func theReadNamesOnlyTheProvider() throws {
        let body = try FedManagementClient.wireParams(SignInsClient.planPricesParams("openai"), harness: "h", sessionID: "s",
                                                      callerDirectory: "/", method: FedOperation.planPrices.rawValue).jsonData()
        #expect(try JSONSerialization.jsonObject(with: body) as? NSDictionary == ["provider_id": "openai"])
        #expect(FedManagementClient.moduleOverrides[FedOperation.planPrices.rawValue] == "fusiform")
    }

    @Test func thePlanRowOpensTheSheetOnlyWithPlansToOffer() throws {
        let row = try ManageSamples.row("apikey:openai:manage-fixture")
        let choices = try PlanPrices.decode(Self.response("plan.prices — current model speed tiers").bytes)
            .choices(for: "openai")
        let offered = Set(SignInsWire.changes)
        let open = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: offered, planChoices: choices)
        #expect(open.facts.first == .init(label: "Plan", value: "Plus", opens: .plan))
        let plain = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: offered)
        #expect(plain.facts.first == .init(label: "Plan", value: "Plus"))
        let readOnly = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: [], planChoices: choices)
        #expect(readOnly.facts.first?.opens == nil)
    }

    @MainActor
    @Test func aProblemLineNamesTheProviderModelCatalogNames() async throws {
        // Synthetic: the recorded held row is Google's, and no recorded Google
        // plan carries a provider name, so this gives it OpenAI's id,
        // whose plans Model Catalog names "OpenAI".
        var root = try #require(try JSONSerialization.jsonObject(with: ManageSamples.listBody()) as? [String: Any])
        var rows = try #require(root["rows"] as? [[String: Any]])
        let index = try #require(rows.firstIndex { $0["id"] as? String == "antigravity:google:manage-condition" })
        rows[index]["fusiform_provider_id"] = "openai"
        root["rows"] = rows
        let list = try JSONSerialization.data(withJSONObject: root)
        let prices = try Self.response("plan.prices — current model speed tiers").bytes
        let model = SignInsModel(computer: SignInsPagesTestsHelpers.work, paired: [],
                                 client: RecordedVault(list: list, replies: [FedOperation.planPrices.rawValue: prices]))
        await model.load()
        let row = try #require(model.row("antigravity:google:manage-condition"))
        // Before Model Catalog answers, the line names the row, as its heading does.
        #expect(model.providerName(for: row) == "Antigravity")
        await model.loadProviderNames()
        #expect(model.providerName(for: row) == "OpenAI")
        let page = SignInsPresentation.page(row, computer: "Work MacBook", home: nil, offered: model.offered,
                                            providerName: model.providerName(for: row))
        #expect(page.state?.line == "OpenAI wants you to confirm this account")
        #expect(SignInsPresentation.row(row, computer: "Work MacBook", home: nil,
                                        providerName: model.providerName(for: row)).state
            == "OpenAI wants you to confirm this account")
    }

    @MainActor
    @Test func thePlansAreReadOnlyWhenTheCatalogOffersThem() async throws {
        let list = try ManageSamples.listBody()
        let prices = try Self.response("plan.prices — current model speed tiers").bytes
        let offering = RecordedVault(list: list, replies: [FedOperation.planPrices.rawValue: prices])
        let model = SignInsModel(computer: SignInsPagesTestsHelpers.work, paired: [], client: offering)
        await model.load()
        let row = try #require(model.row("apikey:openai:manage-fixture"))
        await model.loadPlans(for: row)
        #expect(model.planChoices(for: row).count == 4)
        let sent = await offering.sent
        #expect(sent.last?.method == FedOperation.planPrices.rawValue)
        #expect(sent.last?.params == ["provider_id": "openai"])

        let silent = RecordedVault(list: list, replies: [FedOperation.planPrices.rawValue: prices], offered: false)
        let readOnly = SignInsModel(computer: SignInsPagesTestsHelpers.work, paired: [], client: silent)
        await readOnly.load()
        await readOnly.loadPlans(for: row)
        #expect(readOnly.planChoices(for: row).isEmpty)
        #expect(await silent.sent.map(\.method) == [FedOperation.connectorsList.rawValue])
    }
}
