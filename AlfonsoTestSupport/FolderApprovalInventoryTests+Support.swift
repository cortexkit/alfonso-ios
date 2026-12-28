import Foundation
import Testing
@testable import Alfonso

// MARK: - Synthetic inventory builders

enum FolderApprovalInventoryFixtures {
    static let root = "/fixture/project"
    static let workspaceRoot = "/fixture/workspace"
    static let epoch = "00000000000000000000000000000001"
    static let projectTarget = FolderApprovalTarget.project(projectID: "pj-one", root: root, registrationEpoch: epoch)
    static let workspaceTarget = FolderApprovalTarget.workspace(
        workspaceID: "wk-one", fileID: "unix:1:1", root: workspaceRoot)

    static func record(
        root: String = root, identity: String = "bound", epoch: String = epoch, state: String = "unapproved"
    ) -> [String: Any] {
        [
            "root": root,
            "identity": identity,
            "registrationEpoch": epoch,
            "approval": ["state": state, "journalSeq": NSNull()],
        ]
    }

    static func project(
        id: String = "pj-one", roots: [Any] = [root], records: [Any]? = nil
    ) -> [String: Any] {
        let defaultRecords: [Any] = roots.isEmpty ? [] : [record(root: roots.first as? String ?? root)]
        return [
            "name": "Project",
            "projectId": id,
            "roots": roots,
            "rootRecords": records ?? defaultRecords,
        ]
    }

    static func workspace(
        id: String = "wk-one", root: Any = workspaceRoot,
        fileID: String = "unix:1:1", state: String = "unapproved"
    ) -> [String: Any] {
        [
            "name": "Workspace",
            "workspaceId": id,
            "root": root,
            "fileId": fileID,
            "approval": ["state": state, "journalSeq": NSNull()],
        ]
    }

    static func data(projects: [Any] = [], workspaces: [Any] = []) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["projects": projects, "workspaces": workspaces])
    }
}
