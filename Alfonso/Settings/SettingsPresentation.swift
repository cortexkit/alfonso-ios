import Foundation
import Observation
import StoreKit

/// A local read of one computer's session. An ended session never carries
/// the last dial's path, even if the transport has not cleared it yet.
struct ComputerConnectionSnapshot: Equatable, Sendable {
    let isReady: Bool
    let connectedVia: FedManagementClient.ConnectionPath?
    let lanPathUnavailable: Bool

    init(isReady: Bool, connectedVia: FedManagementClient.ConnectionPath? = nil, lanPathUnavailable: Bool = false) {
        self.isReady = isReady
        self.connectedVia = isReady ? connectedVia : nil
        self.lanPathUnavailable = isReady && lanPathUnavailable
    }

    static let disconnected = Self(isReady: false)
}

/// Words for the connection path on a computer's page.
enum ComputerConnectionPresentation {
    static func line(_ snapshot: ComputerConnectionSnapshot) -> String? {
        guard snapshot.isReady else { return nil }
        switch snapshot.connectedVia {
        case .lanDirect: return String(localized: .Settings.viaLocalNetwork)
        case .wanDirect: return String(localized: .Settings.viaDirectInternet)
        case .relay:
            return snapshot.lanPathUnavailable
                ? String(localized: .Settings.viaRelayNoLocal) : String(localized: .Settings.viaRelay)
        case nil: return nil
        }
    }
}

enum SettingsRoute: Hashable {
    case settings
    case diagnostics
    case diagnosticsPage(DiagnosticsRoute)
    case experiments
    case experimentMeasurement
    case licenses
    case license(LicenseNotice)
    case deleteAccount
}

enum ExperimentEligibility {
    enum Build { case debug, release }

    /// Environment cases are only for a verified app transaction.
    enum Receipt: CaseIterable {
        case sandbox, production, xcode, unverified, absent

        var isInconclusive: Bool { self == .absent || self == .unverified }
    }

    static func allowsExperiments(_ build: Build, _ receipt: Receipt) -> Bool {
        build == .debug || receipt == .sandbox
    }

    static func readAppTransaction() async -> Receipt {
        // Read the existing transaction. Do not refresh it or request sign-in.
        guard let result = try? await AppTransaction.shared else { return .absent }
        guard case let .verified(transaction) = result else { return .unverified }
        switch transaction.environment {
        case .sandbox: return .sandbox
        case .production: return .production
        case .xcode: return .xcode
        default: return .absent
        }
    }
}

/// Eligibility and the footer reveal belong to the process, never to defaults.
@MainActor @Observable
final class DiagnosticsVisibility {
    static let shared: DiagnosticsVisibility = {
        #if DEBUG
        let build = ExperimentEligibility.Build.debug
        #else
        let build = ExperimentEligibility.Build.release
        #endif
        return DiagnosticsVisibility(build: build, readReceipt: ExperimentEligibility.readAppTransaction) {
            SendEffectSettings.shared.publishChange()
        }
    }()

    private let build: ExperimentEligibility.Build
    private let readReceipt: @MainActor () async -> ExperimentEligibility.Receipt
    private let publishEligibility: @MainActor () -> Void
    private var receipt: ExperimentEligibility.Receipt = .absent
    @ObservationIgnored private var probe: Task<Void, Never>?
    @ObservationIgnored private var didActivate = false
    @ObservationIgnored private var revealPending = false
    private(set) var experimentsAreShown = false
    @ObservationIgnored private(set) var tapCount = 0

    var isEligible: Bool { ExperimentEligibility.allowsExperiments(build, receipt) }
    var canOpenExperiments: Bool { isEligible && experimentsAreShown }
    var canAttemptReveal: Bool { !experimentsAreShown && (isEligible || receipt.isInconclusive) }

    init(build: ExperimentEligibility.Build,
         readReceipt: @escaping @MainActor () async -> ExperimentEligibility.Receipt = { .absent },
         publishEligibility: @escaping @MainActor () -> Void = {}) {
        self.build = build
        self.readReceipt = readReceipt
        self.publishEligibility = publishEligibility
    }

    @discardableResult
    func foregroundDidActivate(hasSavedActivePreference: @autoclosure () -> Bool) -> Task<Void, Never>? {
        guard !didActivate else { return nil }
        didActivate = true
        guard !isEligible, receipt.isInconclusive, hasSavedActivePreference() else { return nil }
        return checkEligibility(priority: .background)
    }

    @discardableResult
    func refreshForAppleSignInComparison() -> Task<Void, Never>? {
        guard !isEligible, receipt.isInconclusive else { return nil }
        return checkEligibility(priority: .userInitiated)
    }

    @discardableResult
    func tapAbout() -> Task<Void, Never>? {
        guard canAttemptReveal, !revealPending else { return nil }
        tapCount += 1
        guard tapCount == 5 else { return nil }
        tapCount = 0
        if isEligible {
            experimentsAreShown = true
            return nil
        }
        revealPending = true
        return checkEligibility(priority: .userInitiated)
    }

    private func checkEligibility(priority: TaskPriority) -> Task<Void, Never> {
        // A fifth tap can reuse the first-foreground read rather than starting a second one.
        if let probe { return probe }
        let task = Task(priority: priority) { [weak self, readReceipt] in
            let result = await readReceipt()
            guard let self else { return }
            let wasEligible = isEligible
            receipt = result
            if revealPending && isEligible { experimentsAreShown = true }
            revealPending = false
            probe = nil
            if isEligible != wasEligible { publishEligibility() }
        }
        probe = task
        return task
    }
}
