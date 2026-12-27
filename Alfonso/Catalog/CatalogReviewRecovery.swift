import SubcFed
import UIKit

extension CatalogUseNames {
    /// Nil for a computer without a name.
    func reviewRecoveryComputerName(_ key: String?) -> String? {
        guard let key, CatalogJSON.requiredString(computers[key]) != nil else { return nil }
        return computerName(key)
    }
}

enum CatalogReviewIncompleteWarning {
    static let title = String(localized: .Catalog.pkgIncompleteTitle)

    static func lines(_ checks: [CatalogReview.IncompleteCheck], subject: CatalogReview.Subject?, computer: String?) -> [String] {
        let limit = 5
        var lines = checks.prefix(limit).map { line($0, subject: subject, computer: computer) }
        if checks.count > limit { lines.append(String(localized: .Catalog.pkgAndMore(count: String(checks.count - limit)))) }
        return lines
    }

    private static func line(_ check: CatalogReview.IncompleteCheck, subject: CatalogReview.Subject?, computer: String?) -> String {
        let title = subject?.package == check.package ? subject?.title : nil
        let name = check.package.name
        let package = "\(title ?? CatalogPackageLabel.reviewed(name)) \(CatalogPackageLabel.reviewed(version: check.package.version, of: name))"
        let module = check.moduleID.map { ModuleNames.name(for: $0) }
        return switch (check.code, module) {
        case ("capability_missing", .some(let name)):
            String(localized: .Catalog.pkgUncheckedTooOld(module: name, computer: computer, package: package, again: name))
        case ("consumer_unavailable", .some(let name)):
            String(localized: .Catalog.pkgUncheckedNoAnswer(module: name, package: package))
        case ("module_off", .some(let name)):
            String(localized: .Catalog.pkgUncheckedOff(module: name, computer: computer, package: package))
        case ("capability_missing", nil), ("consumer_unavailable", nil), ("module_off", nil):
            String(localized: .Catalog.pkgUncheckedOn(package: package, computer: computer))
        case ("no_consumer", _): String(localized: .Catalog.pkgUncheckedNoModule(computer: computer, package: package))
        case ("dependent_skipped", _): String(localized: .Catalog.pkgUncheckedDependency(package: package))
        case ("role_not_provided", _): String(localized: .Catalog.pkgUncheckedNoRole(computer: computer, package: package))
        default: String(localized: .Catalog.pkgUnchecked(package: package))
        }
    }
}

extension CatalogReviewDecisionModel.Failure {
    var needsAppUpdate: Bool {
        switch self {
        case .refused(let refusal), .read(.refused(let refusal)): refusal.kind == .requiresNewerApp
        default: false
        }
    }

    func explanation(on computer: String?) -> String {
        switch self {
        case .invalid(let shape):
            switch shape {
            case .incomplete: CatalogReviewIncompleteWarning.title
            case .proposalBound: String(localized: .Catalog.pkgForProposal)
            case .expired: String(localized: .Catalog.pkgRefusalOver)
            case .wrongBinding: String(localized: .Catalog.pkgReviewMismatch)
            default: String(localized: .Catalog.pkgReviewUnreadable)
            }
        case .incomplete: CatalogReviewIncompleteWarning.title
        case .refused(let refusal): refusal.explanation(on: computer)
        case .read(let failure):
            switch failure {
            case .expired: String(localized: .Catalog.pkgRefusalOver)
            case .invalidContent: String(localized: .Catalog.pkgFileMismatch)
            case .refused(let refusal): refusal.explanation(on: computer)
            case .unavailable: String(localized: .Catalog.pkgReviewFailed)
            }
        case .unavailable: String(localized: .Catalog.pkgFailureNoAnswer(computer: computer))
        case .notSent: String(localized: .Catalog.pkgDecisionNotSent)
        case .baselineChanged: String(localized: .Catalog.pkgBaselineChanged)
        }
    }
}

extension CatalogReviewRefusal {
    func explanation(on computer: String?) -> String {
        switch kind {
        case .incomplete: CatalogReviewIncompleteWarning.title
        case .proposalBound: String(localized: .Catalog.pkgForProposal)
        case .reviewRequired: String(localized: .Catalog.pkgNeedsReview)
        case .requiresNewerApp: String(localized: .Catalog.pkgNeedsNewerApp)
        case .approvalNotNeeded: String(localized: .Catalog.pkgRefusalNotNeeded(computer: computer))
        case .expired: String(localized: .Catalog.pkgRefusalOver)
        case .sourceMismatch: String(localized: .Catalog.pkgFileMismatch)
        case .replaced, .replaceMismatch, .changed, .containersMismatch: String(localized: .Catalog.pkgRefusalChanged)
        default: String(localized: .Catalog.pkgCheckFailed)
        }
    }

    var oversizedPackages: [String] {
        guard kind == .tooLarge, case .object(let fields)? = detail, case .array(let rows)? = fields["packages"] else { return [] }
        return rows.compactMap { row in
            guard case .object(let fields) = row, case .string(let name)? = fields["package"],
                  case .string(let version)? = fields["version"] else { return nil }
            return "\(CatalogPackageLabel.reviewed(name)) · \(CatalogPackageLabel.reviewed(version: version, of: name))"
        }
    }
}

extension CatalogReviewContent {
    func recovery(_ recovery: CatalogReviewDecisionModel.Recovery, checkAgain: @escaping () -> Void,
                  close: @escaping () -> Void) -> [MenuBox] {
        switch recovery {
        case .tryAgain: [capsule(String(localized: .Catalog.tryAgain), primary: true, perform: checkAgain), capsule(String(localized: .Catalog.pkgCancel), perform: close)]
        case .checkAgain: [capsule(String(localized: .Catalog.pkgCheckAgain), primary: true, perform: checkAgain), capsule(String(localized: .Catalog.pkgCancel), perform: close)]
        case .closeOnly: [capsule(String(localized: .Catalog.pkgClose), perform: close)]
        }
    }
}
