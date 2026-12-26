import SubcFed
import UIKit

extension CatalogUseNames {
    func reviewRecoveryComputerName(_ key: String?) -> String {
        guard let key, CatalogJSON.requiredString(computers[key]) != nil else { return HiringWords.unnamedComputer }
        return computerName(key)
    }
}

enum CatalogReviewIncompleteWarning {
    static let title = "Some packages couldn’t be checked."

    static func lines(_ checks: [CatalogReview.IncompleteCheck], subject: CatalogReview.Subject?, computer: String) -> [String] {
        let limit = 5
        var lines = checks.prefix(limit).map { line($0, subject: subject, computer: computer) }
        if checks.count > limit { lines.append("and \(checks.count - limit) more") }
        return lines
    }

    private static func line(_ check: CatalogReview.IncompleteCheck, subject: CatalogReview.Subject?, computer: String) -> String {
        let title = subject?.package == check.package ? subject?.title : nil
        let name = check.package.name
        let package = "\(title ?? CatalogPackageLabel.reviewed(name)) \(CatalogPackageLabel.reviewed(version: check.package.version, of: name))"
        let module = check.moduleID.map { ModuleNames.name(for: $0) }
        return switch (check.code, module) {
        case ("capability_missing", .some(let name)):
            "\(name) on \(computer) is too old to check \(package). Update \(name), then review again."
        case ("consumer_unavailable", .some(let name)):
            "\(name) didn’t answer about \(package). Review again in a moment."
        case ("module_off", .some(let name)):
            "\(name) is turned off on \(computer), so \(package) couldn’t be checked."
        case ("capability_missing", nil), ("consumer_unavailable", nil), ("module_off", nil):
            "\(package) couldn’t be checked on \(computer)."
        case ("no_consumer", _): "No module on \(computer) can run \(package)."
        case ("dependent_skipped", _): "\(package) wasn’t checked because a package it needs couldn’t be."
        case ("role_not_provided", _): "No module on \(computer) provides what \(package) needs."
        default: "\(package) couldn’t be checked."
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

    func explanation(on computer: String) -> String {
        switch self {
        case .invalid(let shape):
            switch shape {
            case .incomplete: CatalogReviewIncompleteWarning.title
            case .proposalBound: "This review belongs to a proposal."
            case .expired: "The review expired. Check the packages again."
            case .wrongBinding: "The review doesn’t match the selected package versions."
            default: "Couldn’t check. The computer returned review information this app can’t use."
            }
        case .incomplete: CatalogReviewIncompleteWarning.title
        case .refused(let refusal): refusal.explanation(on: computer)
        case .read(let failure):
            switch failure {
            case .expired: "The review expired. Check the packages again."
            case .invalidContent: "This file doesn’t match the review. Check the packages again."
            case .refused(let refusal): refusal.explanation(on: computer)
            case .unavailable: "Couldn’t check the review."
            }
        case .unavailable: "Couldn’t check on \(computer)."
        case .notSent: "The decision wasn’t sent. Check the packages again."
        case .baselineChanged: "The installed versions changed. Check the packages again."
        }
    }
}

extension CatalogReviewRefusal {
    func explanation(on computer: String) -> String {
        switch kind {
        case .incomplete: CatalogReviewIncompleteWarning.title
        case .proposalBound: "This review belongs to a proposal."
        case .reviewRequired: "This request needs a checked review."
        case .requiresNewerApp: "Update Alfonso on this phone to see this review."
        case .approvalNotNeeded: "This version no longer needs approval on \(computer)."
        case .expired: "The review expired. Check the packages again."
        case .sourceMismatch: "This file doesn’t match the review. Check the packages again."
        case .replaced, .replaceMismatch, .changed, .containersMismatch: "The review changed. Check the packages again."
        default: "Couldn’t check."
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
        case .tryAgain: [capsule("Try again", primary: true, perform: checkAgain), capsule("Cancel", perform: close)]
        case .checkAgain: [capsule("Check again", primary: true, perform: checkAgain), capsule("Cancel", perform: close)]
        case .closeOnly: [capsule("Close", perform: close)]
        }
    }
}
