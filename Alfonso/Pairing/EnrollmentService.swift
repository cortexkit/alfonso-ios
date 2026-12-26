import Foundation

/// The result of an enrollment attempt (Step 1: account binding). Enrollment is
/// cloud-mediated and JWT-authenticated; the wire returns machine codes, but the
/// UI must only ever surface human-readable copy. The raw codes are carried here
/// so the model maps them to messages — and a test can prove the raw code never
/// leaks into the UI.
enum EnrollmentResult: Equatable, Sendable {
    /// The phone is now a device on the account.
    case enrolled
    /// The account JWT was refused because it is not a `class:"human"` personal
    /// account (a service/bot token). Carries the raw wire code the UI hides.
    case notPersonalAccount(rawCode: String)
    /// Any other enrollment failure, with the raw wire code the UI hides.
    case failed(rawCode: String)
}

/// The seam for enrollment (Step 1). A real conformer drives the SubcFed enroll
/// challenge + dual-PoP exchange against the rendezvous service; the fixture
/// scripts success or a refusal per test. Nothing here touches the Keychain or
/// the network yet — those arrive with the SDK.
protocol EnrollmentService: Sendable {
    /// Attempts to enroll this device under the given friendly name. The name
    /// shows in the "device joined" notice every other device receives, so it
    /// must be human-legible.
    func enroll(deviceName: String) async throws -> EnrollmentResult
}

// MARK: - Fixture

/// Scriptable enrollment for UI development and tests.
actor FixtureEnrollmentService: EnrollmentService {
    enum Scenario: Sendable {
        /// Enrollment succeeds.
        case enrolled
        /// Refused: the signed-in account is not a personal (`class:"human"`) one.
        case notPersonalAccount
        /// Refused: a generic transport/server failure.
        case failed
    }

    private let scenario: Scenario

    init(scenario: Scenario = .enrolled) {
        self.scenario = scenario
    }

    func enroll(deviceName: String) async throws -> EnrollmentResult {
        // A small delay keeps the enrolling state honest during UI work.
        try await Task.sleep(for: .milliseconds(150))
        switch scenario {
        case .enrolled:
            return .enrolled
        case .notPersonalAccount:
            // The real wire code for the class:"human" pin. The UI must map this
            // to "this isn't a personal account", never show the code itself.
            return .notPersonalAccount(rawCode: "ENROLL_CLASS_NOT_HUMAN")
        case .failed:
            return .failed(rawCode: "ENROLL_SERVER_UNAVAILABLE")
        }
    }
}
