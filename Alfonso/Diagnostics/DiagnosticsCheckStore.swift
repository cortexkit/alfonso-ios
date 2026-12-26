import Foundation
import Observation

struct DiagnosticsCheckAttempt<Value: Equatable & Sendable>: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case status(DiagnosticsStatus)
        case answered(Value)
    }

    let outcome: Outcome
    let time: Date?

    static var notChecked: Self { .init(outcome: .status(.notChecked), time: nil) }
}

extension AccountClient.WANLegOutcome {
    var diagnosticsStatus: DiagnosticsStatus? {
        switch self {
        case .succeeded: nil
        case .refused: .refused
        case .failed, .cancelled: .couldntCheck
        case .notChecked: .notChecked
        }
    }
}

/// A page owns the tap tasks. Reading the attempt state never starts a check.
@MainActor
@Observable
final class DiagnosticsCheckStore {
    private struct Scope: Equatable {
        let generation: UUID?
        let pin: String
    }

    private struct RunningCheck {
        let id = UUID()
        let scope: Scope
    }

    private let client: AccountClient
    private let now: () -> Date
    private let renewalState: () -> RenewalState?
    private let internetRead: @Sendable (AccountClient) async -> AccountClient.WANPreflightResult
    private let membershipRead: @Sendable (AccountClient) async -> AccountClient.DeviceMembership

    private var scope: Scope?
    private var internet: DiagnosticsCheckAttempt<AccountClient.WANPreflightResult> = .notChecked
    private var account: DiagnosticsCheckAttempt<AccountClient.DeviceMembership> = .notChecked
    @ObservationIgnored private var internetCheck: RunningCheck?
    @ObservationIgnored private var accountCheck: RunningCheck?

    init(client: AccountClient = AccountClient(), now: @escaping () -> Date = Date.init,
         renewalState: @escaping () -> RenewalState? = { RenewalStateStore().load() },
         internetRead: @escaping @Sendable (AccountClient) async -> AccountClient.WANPreflightResult = {
             await $0.wanPreflightResult()
         },
         membershipRead: @escaping @Sendable (AccountClient) async -> AccountClient.DeviceMembership = {
             await $0.checkDeviceMembership()
         }) {
        self.client = client
        self.now = now
        self.renewalState = renewalState
        self.internetRead = internetRead
        self.membershipRead = membershipRead
    }

    var internetAttempt: DiagnosticsCheckAttempt<AccountClient.WANPreflightResult> {
        scope == currentScope ? internet : .notChecked
    }

    var accountAttempt: DiagnosticsCheckAttempt<AccountClient.DeviceMembership> {
        scope == currentScope ? account : .notChecked
    }

    func readAccountFacts() -> DiagnosticsAccountFacts {
        .init(token: client.installedDeviceBearer(), renewal: renewalState())
    }

    func testInternetAccess() async {
        let check = RunningCheck(scope: synchronizeScope())
        guard !Task.isCancelled, internetCheck == nil else { return }
        internetCheck = check
        internet = .init(outcome: .status(.checking), time: now())

        let result = await internetRead(client)

        guard synchronizeScope() == check.scope, internetCheck?.id == check.id else { return }
        internetCheck = nil
        let cancelled = Task.isCancelled || result.https == .cancelled || result.webSocket == .cancelled
        internet = .init(outcome: cancelled ? .status(.couldntCheck) : .answered(result), time: now())
    }

    func checkAccount() async {
        let check = RunningCheck(scope: synchronizeScope())
        guard !Task.isCancelled, accountCheck == nil else { return }
        accountCheck = check
        account = .init(outcome: .status(.checking), time: now())

        let result = await membershipRead(client)

        guard synchronizeScope() == check.scope, accountCheck?.id == check.id else { return }
        accountCheck = nil
        let inconclusive = Task.isCancelled || result == .unconfirmed
        account = .init(outcome: inconclusive ? .status(.couldntCheck) : .answered(result), time: now())
    }

    func cancelInternetCheck() {
        _ = synchronizeScope()
        guard internetCheck != nil else { return }
        internetCheck = nil
        internet = .init(outcome: .status(.couldntCheck), time: now())
    }

    func cancelAccountCheck() {
        _ = synchronizeScope()
        guard accountCheck != nil else { return }
        accountCheck = nil
        account = .init(outcome: .status(.couldntCheck), time: now())
    }

    private var currentScope: Scope {
        Scope(generation: try? client.deletionGate.activeGeneration(), pin: client.pinnedAccountID())
    }

    private func synchronizeScope() -> Scope {
        let current = currentScope
        if scope != current {
            scope = current
            internet = .notChecked
            account = .notChecked
            internetCheck = nil
            accountCheck = nil
        }
        return current
    }
}
