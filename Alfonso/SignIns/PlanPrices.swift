import Foundation

/// Model Catalog's `plan.prices` reply: each plan it prices, by provider and
/// tier, as its served payloads at fusiform `c1b2ff8c` spell them (copied
/// into `AlfonsoTests/Fixtures/fusiform-plan-prices-c1b2ff8c`). Only what the
/// plan sheet reads is kept; quotas and service tiers are left out.
struct PlanPrices: Equatable, Sendable {
    struct Price: Equatable, Sendable {
        let currency: String
        let exponent: Int
        let minorUnits: Int
        let period: String?
    }

    struct Plan: Equatable, Sendable {
        let providerID: String
        let providerName: String?
        /// The vendor's own tier id, which `manage.set_plan` sends as `plan_tier`.
        let tier: String
        /// The vendor's current name for the plan, where Model Catalog keeps one.
        let name: String?
        /// The list price, when it reads as an amount in a currency.
        let price: Price?
        /// Whether the catalog refuses to price the row, as for an API plan
        /// string that names no one vendor tier. Such a row normally has no
        /// `price` member at all, only a `refusal_reason`; a null price is
        /// read the same way.
        var unpriced = false

        /// The name the sheet shows: the vendor's name, or one built from
        /// the provider, the tier and the price.
        var displayName: String { name ?? PlanPrices.unnamedPlan(self) }
    }

    /// The code Model Catalog refuses every read with once the list it holds
    /// is withdrawn. Any other failure is only an outage.
    static let withdrawnCode = "catalog_withdrawn"

    /// The refusals that the same read gets every time: Model Catalog has no
    /// plans for the provider, or can't read the request. Any other refusal,
    /// such as `unavailable` while a new computer loads its first model list,
    /// can pass by itself.
    static let lastingRefusals: Set<String> = ["no_coverage", "bad_request"]

    let plans: [Plan]
    /// The id of the verified list the prices came from. Absent from a Model
    /// Catalog that predates it.
    var trustID: String? = nil

    /// Reads the reply's `prices` row by row; a row this build can't read is
    /// left out on its own. A refusal is thrown with its code, whether it is
    /// the whole body or the body's `error` member.
    static func decode(_ data: Data) throws -> PlanPrices {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let refusal = object?["error"] as? [String: Any] ?? object
        if refusal?["code"] as? String == withdrawnCode {
            throw ManagementCallError(message: "Model Catalog's list was withdrawn.", code: withdrawnCode)
        }
        if let code = refusal?["code"] as? String, object?["prices"] == nil {
            throw ManagementCallError(message: "Model Catalog refused to list its plans.", code: code)
        }
        guard let object, let rows = object["prices"] as? [Any] else {
            throw ManagementCallError(message: "Model Catalog's plans had no prices.", malformedReply: true)
        }
        let trustID = object["trust_id"] as? String
        guard object["trust_id"] == nil || trustID?.isEmpty == false else {
            throw ManagementCallError(message: "Model Catalog's trust id could not be read.", malformedReply: true)
        }
        let plans = rows.compactMap { entry -> Plan? in
            guard let row = entry as? [String: Any], let provider = row["provider_id"] as? String,
                  let tier = row["tier"] as? String else { return nil }
            return Plan(providerID: provider, providerName: row["provider_name"] as? String, tier: tier,
                        name: (row["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }, price: price(row["price"]),
                        unpriced: row["price"] == nil || row["price"] is NSNull)
        }
        return PlanPrices(plans: plans, trustID: trustID)
    }

    private static func price(_ value: Any?) -> Price? {
        guard let price = value as? [String: Any], let currency = price["currency"] as? String,
              let exponent = price["exponent"] as? Int, let minorUnits = price["minor_units"] as? Int else { return nil }
        return Price(currency: currency, exponent: exponent, minorUnits: minorUnits, period: price["period"] as? String)
    }

    /// The plans the sheet offers for `providerID`, in the catalog's order.
    /// A plan its vendor names but gives no price for, such as Enterprise, is
    /// offered by its name. A row with neither names no plan and is left out.
    func choices(for providerID: String) -> [Plan] {
        plans.filter { $0.providerID == providerID && (!$0.unpriced || $0.name != nil) }
    }

    /// The name of a priced plan Model Catalog keeps no vendor name for, such
    /// as OpenAI's `pro_100`, in Desktop's words: "OpenAI, $100 a month".
    /// A row whose price doesn't read as an amount for a period is named by
    /// its tier id; no vendor name is guessed from the tier.
    static func unnamedPlan(_ plan: Plan) -> String {
        guard let price = plan.price, let period = price.period, !period.isEmpty else { return plan.tier }
        return "\(plan.providerName ?? plan.providerID), \(amount(price)) a \(period)"
    }

    /// "$100" for a whole amount in US dollars, "$12.50" otherwise; any
    /// other currency is written by its code before the amount: "EUR 100".
    static func amount(_ price: Price) -> String {
        let scale = Decimal(sign: .plus, exponent: price.exponent, significand: 1)
        let value = Decimal(price.minorUnits) / scale
        let digits = price.minorUnits % NSDecimalNumber(decimal: scale).intValue == 0 ? 0 : price.exponent
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.minimumFractionDigits = digits
        formatter.maximumFractionDigits = digits
        let number = formatter.string(from: NSDecimalNumber(decimal: value)) ?? "\(value)"
        return price.currency == "USD" ? "$\(number)" : "\(price.currency) \(number)"
    }
}

extension SignInsClient {
    /// Model Catalog's plans for one provider, read from the computer whose
    /// list is shown.
    func planPrices(providerID: String) async throws -> PlanPrices {
        let data = try await client.call(method: FedOperation.planPrices.rawValue, params: Self.planPricesParams(providerID))
        return try PlanPrices.decode(data)
    }

    static func planPricesParams(_ providerID: String) -> [String: any Sendable] { ["provider_id": providerID] }

    func offersPlanPrices() async -> Bool {
        await client.isOperationAvailable(FedOperation.planPrices.rawValue)
    }
}
