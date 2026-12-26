import Foundation

struct DiagnosticsAccountFacts: Equatable, Sendable {
    let expiry: DiagnosticsMeasurement<Date>
    let lastRenewal: DiagnosticsMeasurement<Date>

    init(token: String?, renewal: RenewalState?) {
        guard let token, case let .expiry(date) = DeviceTokenExpiry.decode(token) else {
            expiry = .notRecorded
            lastRenewal = .notRecorded
            return
        }
        expiry = .recorded(date)
        if let renewal, let claims = try? RenewalTokenClaims.decode(token),
           renewal.tokenID == claims.tokenID, case let .renewed(time)? = renewal.outcome {
            lastRenewal = .recorded(time)
        } else {
            lastRenewal = .notRecorded
        }
    }
}
