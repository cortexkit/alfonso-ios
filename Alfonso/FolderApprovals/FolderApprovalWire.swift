import Foundation

/// One exact folder identity read from the selected computer's inventory.
///
/// Strings remain in their served form. Equality and hashing use their UTF-8
/// bytes because canonically equivalent Swift strings can still name different
/// served identities.
enum FolderApprovalTarget: Sendable, Hashable {
    case project(projectID: String, root: String, registrationEpoch: String)
    case workspace(workspaceID: String, fileID: String, root: String)

    var kind: FolderApprovalKind {
        switch self {
        case .project: .project
        case .workspace: .workspace
        }
    }

    var root: String {
        switch self {
        case let .project(_, root, _): root
        case let .workspace(_, _, root): root
        }
    }

    var operation: FedOperation {
        switch self {
        case .project: .projectApproveRootConfirmed
        case .workspace: .workspaceApproveRootConfirmed
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.project(lp, lr, le), .project(rp, rr, re)):
            return bytesEqual(lp, rp) && bytesEqual(lr, rr) && bytesEqual(le, re)
        case let (.workspace(lw, lf, lr), .workspace(rw, rf, rr)):
            return bytesEqual(lw, rw) && bytesEqual(lf, rf) && bytesEqual(lr, rr)
        default:
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        switch self {
        case let .project(projectID, root, registrationEpoch):
            hasher.combine(Data(projectID.utf8))
            hasher.combine(Data(root.utf8))
            hasher.combine(Data(registrationEpoch.utf8))
        case let .workspace(workspaceID, fileID, root):
            hasher.combine(Data(workspaceID.utf8))
            hasher.combine(Data(fileID.utf8))
            hasher.combine(Data(root.utf8))
        }
    }

    fileprivate static func bytesEqual(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }
}

enum FolderApprovalKind: String, Sendable, Hashable {
    case project
    case workspace
}

struct FolderApprovalRequest: Sendable {
    let method: String
    let params: [String: any Sendable]
}

enum FolderApprovalWire {
    static func request(for target: FolderApprovalTarget) -> FolderApprovalRequest {
        let method: String
        let params: [String: any Sendable]
        switch target {
        case let .project(_, root, registrationEpoch):
            method = FedOperation.projectApproveRootConfirmed.rawValue
            params = ["root": root, "expected_registration_epoch": registrationEpoch]
        case let .workspace(workspaceID, fileID, root):
            method = FedOperation.workspaceApproveRootConfirmed.rawValue
            // A renamed folder keeps its file ID, and the person said yes to the path on the page. Agents and Projects before
            // 0.1.177 doesn't know the path here and refuses the whole request.
            params = ["workspaceId": workspaceID, "expected_file_id": fileID, "expected_root": root]
        }
        return FolderApprovalRequest(method: method, params: params)
    }

    struct ProjectReceipt: Decodable, Equatable, Sendable {
        let canonicalRoot: String
        let generation: UInt64
        let noop: Bool
        let registrationEpoch: String
    }

    struct WorkspaceReceipt: Decodable, Equatable, Sendable {
        struct Approval: Decodable, Equatable, Sendable {
            let state: String
        }

        let approval: Approval
        let generation: UInt64
        let noop: Bool
        let root: String
        let workspaceId: String
    }

    enum ReceiptError: Error, Equatable {
        case wrongTargetKind
        case rootChanged
        case registrationChanged
        case workspaceChanged
        case fileRootChanged
        case notApproved
    }

    /// Validates the answer against the exact target that was displayed and sent.
    /// A valid answer is evidence about that answer only; current inventory alone
    /// determines whether a row is labelled approved.
    static func projectReceipt(_ body: Data, for target: FolderApprovalTarget) throws -> ProjectReceipt {
        guard case let .project(_, root, registrationEpoch) = target else {
            throw ReceiptError.wrongTargetKind
        }
        let receipt = try JSONDecoder().decode(ProjectReceipt.self, from: body)
        guard receipt.canonicalRoot.utf8.elementsEqual(root.utf8) else { throw ReceiptError.rootChanged }
        guard receipt.registrationEpoch.utf8.elementsEqual(registrationEpoch.utf8) else {
            throw ReceiptError.registrationChanged
        }
        return receipt
    }

    static func workspaceReceipt(_ body: Data, for target: FolderApprovalTarget) throws -> WorkspaceReceipt {
        guard case let .workspace(workspaceID, _, root) = target else {
            throw ReceiptError.wrongTargetKind
        }
        let receipt = try JSONDecoder().decode(WorkspaceReceipt.self, from: body)
        guard receipt.workspaceId.utf8.elementsEqual(workspaceID.utf8) else { throw ReceiptError.workspaceChanged }
        guard receipt.root.utf8.elementsEqual(root.utf8) else { throw ReceiptError.fileRootChanged }
        guard receipt.approval.state == "approved" else { throw ReceiptError.notApproved }
        return receipt
    }
}

/// Fixed, content-free presentation for the outcome of a confirmed approval.
enum FolderApprovalRefusal {
    static let stale = "The folder changed. Check it again."
    static let declined = "The folder approval was declined or expired."
    static let confirmationUnavailable = "Confirmation isn’t available right now."
    static let refused = "The computer refused the folder approval."
    static let outdated = "The computer needs a newer CortexKit for this. Update it there, then try again."
    static let unconfirmed = "Couldn’t confirm the folder approval."

    static func message(for error: any Error) -> String {
        let cause = (error as? ManagementTrackedCallError)?.underlying ?? error
        guard let code = cause.managementCode else { return unconfirmed }
        return switch code {
        case "operator_approval_stale": stale
        case "operator_declined": declined
        case "operator_presence_unavailable", "operator_confirmation_busy": confirmationUnavailable
        case "invalid_params": outdated
        default: refused
        }
    }
}
