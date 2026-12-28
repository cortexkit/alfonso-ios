import Foundation
import Testing
import UIKit
@testable import Alfonso
import SubcFed

@MainActor
enum PlanPriceTrustTestsHelpers {
    static let first = String(repeating: "a", count: 32)

    /// A reply with one plan, as Model Catalog spells it.
    static func reply(trust: String?, provider: String = "openai", minorUnits: Int = 2000) throws -> Data {
        var reply: [String: Any] = [
            "charge_basis": [], "plan_charge_basis": [], "resolved_at_ms": 2000, "tier_vocabulary": "", "unit_policy": "",
            "prices": [["provider_id": provider, "provider_name": "Maker of \(provider)", "tier": "pro", "name": "Pro",
                        "price": ["currency": "USD", "exponent": 2, "minor_units": minorUnits, "period": "month"]]],
        ]
        reply["trust_id"] = trust
        return try ManageSamples.json(reply)
    }
}
