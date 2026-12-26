import Foundation

/// What a list row says, worked out from the vault's row alone.
struct SignInRowCopy: Equatable {
    let name: String
    /// The account, the key's kind and age, or where a copy is kept.
    let identity: String?
    /// The plan, on the right of a working row.
    let trailing: String?
    let state: String?
    /// Whether the state reads as a problem (amber) rather than a plain fact.
    let stateIsProblem: Bool
    /// Where the fix the phone can't make is made instead.
    let elsewhere: String?
}

/// What a sign-in's own page shows.
struct SignInPageCopy: Equatable {
    struct State: Equatable {
        let line: String
        let isProblem: Bool
        let note: String?
        let elsewhere: String?
        /// The provider's page the problem points to, which leaves the app.
        let link: String?
        let linkURL: URL?
    }

    enum Opens: Equatable { case chooser, cost, plan }

    struct Fact: Equatable {
        let label: String
        let value: String?
        var detail: String? = nil
        var opens: Opens? = nil
    }

    struct Access: Equatable {
        let grantID: String
        let label: String
    }

    enum Action: Equatable {
        case fixCondition(String), turnBackOn, signOut, delete(String)
        /// Keeps the key only on the computer with this name.
        case keepOnly(String)
        case shareWithAll

        var title: String {
            switch self {
            case let .fixCondition(title): title
            case .turnBackOn: SignInsWords.turnBackOn
            case .signOut: SignInsWords.signOut
            case let .delete(name): SignInsWords.delete(name)
            case let .keepOnly(computer): SignInsWords.keepOnlyOn(computer)
            case .shareWithAll: SignInsWords.shareWithAll
            }
        }

        var operation: FedOperation {
            switch self {
            case .fixCondition: .manageClearCondition
            case .turnBackOn: .manageReactivate
            case .signOut: .manageLogout
            case .delete: .manageRemove
            case .keepOnly, .shareWithAll: .manageSetThisComputerOnly
            }
        }
    }

    let name: String
    let subtitle: String?
    let state: State?
    /// "2 versions", when two computers saved different values under the name.
    let versions: String?
    let facts: [Fact]
    /// Access the person gave, each named by the vault's label. A permission
    /// the vault sends without a label isn't listed.
    let access: [Access]
    let actions: [Action]
    /// The one note under a copy's facts.
    let closing: String?
}

/// The cost sheet's three choices, each with the value the vault's samples
/// record for it.
enum SignInCostChoice: CaseIterable, Equatable {
    case useTheDefault, payPerUse, coveredByPlan

    /// The value sent for this choice. "Use the default" sends `null`, which
    /// drops the person's choice so the vault works the basis out again.
    var basis: SignInChargeBasis? {
        switch self {
        case .useTheDefault: nil
        case .payPerUse: .payPerUse
        case .coveredByPlan: .coveredByPlan
        }
    }

    var title: String {
        switch self {
        case .useTheDefault: SignInsWords.useTheDefault
        case .payPerUse: SignInsWords.payPerUse
        case .coveredByPlan: SignInsWords.coveredByPlan
        }
    }

    var detail: String {
        switch self {
        case .useTheDefault: SignInsWords.useTheDefaultDetail
        case .payPerUse: SignInsWords.payPerUseDetail
        case .coveredByPlan: SignInsWords.coveredByPlanDetail
        }
    }

    /// The choice a row's cost shows as chosen: the person's own choice, or
    /// "Use the default" when the vault worked it out. Nil for a choice this
    /// build doesn't know.
    static func current(_ row: SignInRow) -> SignInCostChoice? {
        guard row.chargeBasisIsChosen else { return .useTheDefault }
        return allCases.first { $0.basis != nil && $0.basis == row.chargeBasisValue }
    }

    /// The warning saving this choice gives on `row`: choosing anything but
    /// pay per use drops the free allowance the person set, and going back to
    /// the default while the model list is withdrawn leaves no cost at all.
    func warning(on row: SignInRow, pricesWithdrawn: Bool = false) -> String? {
        var lines: [String] = []
        if self == .useTheDefault, pricesWithdrawn, row.chargeBasisIsChosen { lines.append(SignInsWords.removesCostWhileWithdrawn) }
        if self != .payPerUse, let allowance = row.allowance { lines.append(SignInsWords.removesAllowance(allowance)) }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}

/// Turns the vault's rows into what the pages say.
enum SignInsPresentation {
    /// The rows in Desktop's groups and order, leaving out empty groups;
    /// rows keep the vault's order inside a group.
    static func groups(_ rows: [SignInRow]) -> [(group: SignInGroup, rows: [SignInRow])] {
        SignInGroup.allCases.compactMap { group in
            let members = rows.filter { $0.group == group }
            return members.isEmpty ? nil : (group, members)
        }
    }

    /// The provider a problem line names. Desktop's words.md: "{Provider} is
    /// the provider card's name from Fusiform when the row has one, otherwise
    /// {Name}". `catalogName` is Model Catalog's name for the row's
    /// `fusiform_provider_id` (`SignInsModel.providerName(for:)` reads it
    /// from `plan.prices`); without one it is the row's name, the same name
    /// the page heading shows.
    static func provider(_ row: SignInRow, catalogName: String?) -> String { catalogName ?? row.name }

    static func identity(_ row: SignInRow, home: String?) -> String? {
        if row.isCopy { return SignInsWords.copyLine(computer: home) }
        switch row.kindValue {
        case .apiKey:
            return SignInsWords.keyLine(label: row.label, added: row.addedAtMs.map(SignInsDates.date(ms:)))
        case .account, .other:
            return row.label
        }
    }

    static func row(_ row: SignInRow, computer: String, home: String?, providerName: String? = nil) -> SignInRowCopy {
        let state = row.stateValue
        var line = SignInsWords.stateLine(state)
        var problem = state != .signedOut && state != .ok
        if state == .ok, let reason = row.conditionReason {
            line = SignInsWords.conditionLine(reason, provider: provider(row, catalogName: providerName), name: row.name)
            problem = true
        }
        let plan = state == .ok && row.condition == nil && !row.isCopy ? row.plan.flatMap { $0.name ?? $0.tier } : nil
        return SignInRowCopy(name: row.name, identity: identity(row, home: home), trailing: plan, state: line,
                             stateIsProblem: problem,
                             elsewhere: row.isCopy ? nil : SignInsWords.elsewhere(state, computer: computer))
    }

    /// A sign-in's page. `offered` is the set of changes the computer offers;
    /// a copy and a read-only computer get no actions. `planChoices` are
    /// Model Catalog's plans for the row's provider; with none, the plan
    /// shows as written and opens no sheet. `providerName` is Model Catalog's
    /// name for the row's provider, when read. While `pricesWithdrawn`, a cost
    /// the vault worked out itself reads as unknown; one the person chose stays.
    /// `isOldCopy` says that another computer has just been asked to keep this
    /// key alone and this one hasn't heard of it (`KeptOnOneComputer`).
    static func page(_ row: SignInRow, computer: String, home: String?, offered: Set<FedOperation>,
                     planChoices: [PlanPrices.Plan] = [], providerName: String? = nil,
                     pricesWithdrawn: Bool = false, isOldCopy: Bool = false) -> SignInPageCopy {
        let state = row.stateValue
        if row.isCopy {
            let facts = [SignInPageCopy.Fact(label: SignInsWords.keptOn, value: SignInsWords.keptOn(home),
                                             detail: SignInsWords.homeCheck(row.homeCheck))]
            return SignInPageCopy(name: row.name, subtitle: identity(row, home: home), state: nil, versions: nil,
                                  facts: facts, access: [], actions: [], closing: SignInsWords.changesHappen(on: home))
        }
        var shownState: SignInPageCopy.State?
        if state == .ok, let reason = row.conditionReason {
            let url = row.condition?.actionURL.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
            let named = provider(row, catalogName: providerName)
            shownState = .init(line: SignInsWords.conditionLine(reason, provider: named, name: row.name), isProblem: true,
                               note: SignInsWords.conditionNote(reason, provider: named), elsewhere: nil,
                               link: url.map { _ in SignInsWords.conditionLink(reason, provider: named) }, linkURL: url)
        } else if let line = SignInsWords.stateLine(state) {
            shownState = .init(line: line, isProblem: state != .signedOut, note: SignInsWords.stateNote(state),
                               elsewhere: SignInsWords.elsewhere(state, computer: computer), link: nil, linkURL: nil)
        }
        var facts: [SignInPageCopy.Fact] = []
        if row.kindValue == .account, let label = row.label, !label.isEmpty {
            facts.append(.init(label: SignInsWords.signedInAs, value: label))
        }
        let planOpens = offered.contains(.manageSetPlan) && !planChoices.isEmpty
        let planValue = row.plan.flatMap(SignInsWords.plan)
        if planValue != nil || planOpens {
            facts.append(.init(label: SignInsWords.plan, value: planValue, opens: planOpens ? .plan : nil))
        }
        let costOpens = offered.contains(.manageSetChargeBasis)
        let basis = pricesWithdrawn && !row.chargeBasisIsChosen ? nil : row.chargeBasisValue
        facts.append(.init(label: SignInsWords.cost, value: SignInsWords.cost(basis, chosen: row.chargeBasisIsChosen),
                           opens: costOpens ? .cost : nil))
        let versions = row.conflict.flatMap { $0.count > 1 ? SignInsWords.versions($0.count) : nil }
        let access = row.permissions.compactMap { permission in
            permission.label.map { SignInPageCopy.Access(grantID: permission.id, label: $0) }
        }
        var actions: [SignInPageCopy.Action] = []
        if state == .ok, let reason = row.conditionReason { actions.append(.fixCondition(SignInsWords.conditionFix(reason))) }
        if state == .signedOut { actions.append(.turnBackOn) } else { actions.append(.signOut) }
        if !isOldCopy {
            if row.changeComputers != nil { actions.append(row.isKeptOnOneComputer ? .shareWithAll : .keepOnly(computer)) }
            actions.append(.delete(row.name))
        }
        return SignInPageCopy(name: row.name, subtitle: identity(row, home: home), state: shownState, versions: versions,
                              facts: facts, access: access, actions: actions.filter { offered.contains($0.operation) },
                              closing: nil)
    }
}
