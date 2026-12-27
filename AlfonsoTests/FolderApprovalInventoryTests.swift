import Foundation
import Testing
@testable import Alfonso

struct FolderApprovalInventoryTests {
    @Test(arguments: [
        "/fixture/field notes",
        "C:\\Fixture\\Field Notes",
        "/fixture/東京-é",
        "/fixture/e\u{301}",
        "/fixture/" + String(repeating: "a", count: 500),
    ])
    func safePathsRemainExactAndComplete(_ root: String) throws {
        let path = try #require(FolderApprovalPath(root))
        #expect(path.value == root)
        let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(
            projects: [FolderApprovalInventoryFixtures.project(roots: [root], records: [
                FolderApprovalInventoryFixtures.record(root: root),
            ])]))
        let row = try #require(inventory.projectRows.first)
        #expect(row.displayPath == root)
        #expect(row.displayPath?.utf8.elementsEqual(root.utf8) == true)
        #expect(row.target?.root.utf8.elementsEqual(root.utf8) == true)
        #expect(row.isEligibleForApproval)
    }

    @Test(arguments: [
        "", " \t", "/fixture/\nline", "/fixture/\u{0}zero",
        "/fixture/\u{202E}bidi", "/fixture/\u{200D}joiner",
        "/fixture/\u{2028}line", "/fixture/\u{2029}paragraph",
        "/fixture/\u{E000}private", "/fixture/\u{0378}unassigned",
        "/fixture/\u{FFFD}replacement", "/fixture/\u{034F}ignorable",
    ])
    func unsafeOrBlankPathsAreNeverActionableOrEchoed(_ root: String) throws {
        #expect(FolderApprovalPath(root) == nil)
        let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(
            projects: [FolderApprovalInventoryFixtures.project(roots: [root], records: [
                FolderApprovalInventoryFixtures.record(root: root),
            ])]))
        let row = try #require(inventory.projectRows.first)
        #expect(row.target == nil)
        #expect(row.status == .unverified)
        #expect(row.displayPath == nil)
        #expect(row.verificationMessage == FolderApprovalRow.unverifiedMessage)
        #expect(!row.displayTitle.contains(root) || root.isEmpty)
        #expect(!row.accessibilityDescription.contains(root) || root.isEmpty)
    }

    @Test func unsafeOrMissingNamesFallBackToTheSafePathAlone() throws {
        let root = "/fixture/safe"
        for name in [nil, "Unsafe\u{200D}", " \n"] {
            var project = FolderApprovalInventoryFixtures.project(roots: [root])
            project["name"] = name.map { $0 as Any } ?? NSNull()
            let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [project]))
            let row = try #require(inventory.projectRows.first)
            #expect(row.displayName == nil)
            #expect(row.displayPath == root)
            #expect(row.displayTitle == root)
            #expect(row.accessibilityDescription.contains(root))
            if let name { #expect(!row.accessibilityDescription.contains(name)) }
        }
    }

    @Test func registeredFolderKeepsItsBoundRootAndApproval() throws {
        // The phone lists projects, not folder jobs. Use the root record the
        // computer returns after the job, within the phone's list envelope.
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/project-folder-v1.4/existing-project.json")
        let rows = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        let resolution = rows.filter { $0["op"] as? String == "resolve" }
        try #require(resolution.count == 1)
        let reply = try #require(resolution[0]["reply"] as? [String: Any])
        let project = try #require(reply["result"] as? [String: Any])
        let id = try #require(project["projectId"] as? String)
        let root = try #require(project["matchedRoot"] as? String)
        var records = try #require(project["rootRecords"] as? [[String: Any]])
        try #require(records.count == 1)
        func inventory() throws -> FolderApprovalInventory {
            try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
                ["projectId": id, "roots": [root], "rootRecords": records],
            ]))
        }
        // The recording redacts the epoch. A placeholder cannot prove identity.
        try #require(records[0]["registrationEpoch"] as? String == "<registration epoch>")
        #expect(try inventory().projectRows.first?.status == .unverified)
        let epoch = "00000000000000000000000000000001"
        records[0]["registrationEpoch"] = epoch
        let row = try #require(try inventory().projectRows.first)
        #expect(row.target == .project(projectID: id, root: root, registrationEpoch: epoch))
        #expect(row.status == .approved)
        #expect(!row.isEligibleForApproval)
    }

    @Test func projectRowsRequireTheExactJoinBoundIdentityAndEpoch() throws {
        let valid = "00000000000000000000000000000001"
        let invalidEpochs = ["", "abc", "gggggggggggggggggggggggggggggggg", String(repeating: "0", count: 33)]
        for epoch in invalidEpochs {
            let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
                FolderApprovalInventoryFixtures.project(records: [
                    FolderApprovalInventoryFixtures.record(epoch: epoch),
                ]),
            ]))
            #expect(inventory.projectRows.first?.status == .unverified, "\(epoch)")
        }

        for identity in ["unbound", "", "Bound"] {
            let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
                FolderApprovalInventoryFixtures.project(records: [
                    FolderApprovalInventoryFixtures.record(identity: identity),
                ]),
            ]))
            #expect(inventory.projectRows.first?.status == .unverified)
        }

        let missingRecord = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(records: []),
        ]))
        #expect(missingRecord.projectRows.first?.status == .unverified)
        #expect(!missingRecord.projectsDecodeCompletely)
        #expect(missingRecord.lookup(FolderApprovalInventoryFixtures.projectTarget) == .unverified)

        let byteMismatch = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(
                roots: ["/fixture/é"], records: [FolderApprovalInventoryFixtures.record(root: "/fixture/e\u{301}")]),
        ]))
        #expect(byteMismatch.projectRows.first?.status == .unverified)

        let blankID = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(id: " \n"),
        ]))
        #expect(blankID.projectRows.first?.status == .unverified)

        let approved = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(records: [
                FolderApprovalInventoryFixtures.record(epoch: valid, state: "approved"),
            ]),
        ]))
        #expect(approved.projectRows.first?.status == .approved)
        #expect(approved.projectRows.first?.showsApproved == true)
        #expect(approved.projectRows.first?.isEligibleForApproval == false)
    }

    @Test func workspaceRowsRequireNonblankIdentityAndKnownApprovalState() throws {
        for (id, fileID) in [(" ", "unix:1:1"), ("wk-one", "\t")] {
            let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
                FolderApprovalInventoryFixtures.workspace(id: id, fileID: fileID),
            ]))
            #expect(inventory.workspaceRows.first?.status == .unverified)
        }
        for state in ["unknown", ""] {
            let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
                FolderApprovalInventoryFixtures.workspace(state: state),
            ]))
            #expect(inventory.workspaceRows.first?.status == .unverified)
        }
        let approved = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(state: "approved"),
        ]))
        #expect(approved.workspaceRows.first?.showsApproved == true)
        #expect(approved.workspaceRows.first?.isEligibleForApproval == false)

        var rootless = FolderApprovalInventoryFixtures.workspace(root: NSNull())
        rootless.removeValue(forKey: "fileId")
        rootless.removeValue(forKey: "approval")
        let rootlessRead = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [rootless]))
        #expect(rootlessRead.workspaceRows.isEmpty)
        #expect(rootlessRead.workspacesDecodeCompletely)
    }

    @Test func projectAndWorkspaceAtOnePathRemainSeparateKinds() throws {
        let root = "/fixture/shared"
        let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(
            projects: [FolderApprovalInventoryFixtures.project(roots: [root], records: [
                FolderApprovalInventoryFixtures.record(root: root),
            ])],
            workspaces: [FolderApprovalInventoryFixtures.workspace(root: root)]))
        let project = try #require(inventory.projectRows.first)
        let workspace = try #require(inventory.workspaceRows.first)
        #expect(project.isEligibleForApproval)
        #expect(workspace.isEligibleForApproval)
        #expect(project.kind == .project)
        #expect(workspace.kind == .workspace)
        #expect(project.accessibilityDescription.hasPrefix("Project folder"))
        #expect(workspace.accessibilityDescription.hasPrefix("Workspace folder"))
    }
}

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

// MARK: - Duplicate rules

extension FolderApprovalInventoryTests {
    @Test func repeatedProjectRootsAndRecordsAmbiguateOnlyTheirTargets() throws {
        let other = "/fixture/other"
        let repeatedRoots = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(
                roots: [FolderApprovalInventoryFixtures.root, FolderApprovalInventoryFixtures.root, other],
                records: [
                    FolderApprovalInventoryFixtures.record(),
                    FolderApprovalInventoryFixtures.record(root: other),
                ]),
        ]))
        #expect(repeatedRoots.projectRows.map(\.status) == [.unverified, .unverified, .unapproved])
        #expect(!repeatedRoots.isCompleteRead(for: FolderApprovalInventoryFixtures.projectTarget))
        #expect(repeatedRoots.isCompleteRead(for: .project(
            projectID: "pj-one", root: other, registrationEpoch: FolderApprovalInventoryFixtures.epoch)))

        let repeatedRecords = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(records: [
                FolderApprovalInventoryFixtures.record(),
                FolderApprovalInventoryFixtures.record(state: "approved"),
            ]),
        ]))
        #expect(repeatedRecords.projectRows.first?.status == .unverified)
        #expect(repeatedRecords.projectRows.first?.showsApproved == false)
        #expect(!repeatedRecords.isCompleteRead(for: FolderApprovalInventoryFixtures.projectTarget))
    }

    @Test func projectPathsRepeatedAcrossOwnersAndDuplicateProjectIDsAreAmbiguous() throws {
        let shared = "/fixture/shared"
        let other = "/fixture/other"
        let acrossOwners = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(id: "pj-one", roots: [shared], records: [
                FolderApprovalInventoryFixtures.record(root: shared),
            ]),
            FolderApprovalInventoryFixtures.project(id: "pj-two", roots: [shared], records: [
                FolderApprovalInventoryFixtures.record(root: shared),
            ]),
            FolderApprovalInventoryFixtures.project(id: "pj-three", roots: [other], records: [
                FolderApprovalInventoryFixtures.record(root: other),
            ]),
        ]))
        #expect(acrossOwners.projectRows.map(\.status) == [.unverified, .unverified, .unapproved])

        let duplicateIDs = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(id: "pj-same", roots: ["/fixture/a"], records: [
                FolderApprovalInventoryFixtures.record(root: "/fixture/a"),
            ]),
            FolderApprovalInventoryFixtures.project(id: "pj-same", roots: ["/fixture/b"], records: [
                FolderApprovalInventoryFixtures.record(root: "/fixture/b"),
            ]),
            FolderApprovalInventoryFixtures.project(),
        ]))
        #expect(duplicateIDs.projectRows.map(\.status) == [.unverified, .unverified, .unapproved])
        #expect(!duplicateIDs.isCompleteRead(for: .project(
            projectID: "pj-same", root: "/fixture/a", registrationEpoch: FolderApprovalInventoryFixtures.epoch)))
    }

    @Test func byteDistinctRootsEqualAsSwiftStringsAreDuplicatesWithinEachKind() throws {
        let precomposed = "/fixture/é"
        let decomposed = "/fixture/e\u{301}"
        #expect(precomposed == decomposed)
        #expect(Data(precomposed.utf8) != Data(decomposed.utf8))
        let projects = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(id: "pj-one", roots: [precomposed], records: [
                FolderApprovalInventoryFixtures.record(root: precomposed),
            ]),
            FolderApprovalInventoryFixtures.project(id: "pj-two", roots: [decomposed], records: [
                FolderApprovalInventoryFixtures.record(root: decomposed),
            ]),
            FolderApprovalInventoryFixtures.project(id: "pj-three", roots: ["/fixture/other"], records: [
                FolderApprovalInventoryFixtures.record(root: "/fixture/other"),
            ]),
        ]))
        #expect(projects.projectRows.map(\.status) == [.unverified, .unverified, .unapproved])

        let workspaces = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(id: "wk-one", root: precomposed),
            FolderApprovalInventoryFixtures.workspace(id: "wk-two", root: decomposed),
            FolderApprovalInventoryFixtures.workspace(id: "wk-three", root: "/fixture/other"),
        ]))
        #expect(workspaces.workspaceRows.map(\.status) == [.unverified, .unverified, .unapproved])
        #expect(!workspaces.isCompleteRead(for: .workspace(
            workspaceID: "wk-one", fileID: "unix:1:1", root: precomposed)))
    }

    @Test func repeatedWorkspaceRootsAndIDsIncludeRootlessEntries() throws {
        let shared = "/fixture/shared"
        let repeatedRoots = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(id: "wk-one", root: shared),
            FolderApprovalInventoryFixtures.workspace(id: "wk-two", root: shared),
            FolderApprovalInventoryFixtures.workspace(id: "wk-three"),
        ]))
        #expect(repeatedRoots.workspaceRows.map(\.status) == [.unverified, .unverified, .unapproved])

        var rootless = FolderApprovalInventoryFixtures.workspace(id: "wk-one", root: NSNull())
        rootless.removeValue(forKey: "fileId")
        rootless.removeValue(forKey: "approval")
        let mixed = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(id: "wk-one"),
            rootless,
            FolderApprovalInventoryFixtures.workspace(id: "wk-two", root: "/fixture/other"),
        ]))
        // The rootless entry has no row, but its repeated ID still invalidates the
        // rooted entry. An unrelated valid workspace remains eligible.
        #expect(mixed.workspaceRows.count == 2)
        #expect(mixed.workspaceRows.map(\.status) == [.unverified, .unapproved])
        #expect(mixed.workspacesDecodeCompletely)
        #expect(!mixed.isCompleteRead(for: FolderApprovalInventoryFixtures.workspaceTarget))
        #expect(mixed.isCompleteRead(for: .workspace(
            workspaceID: "wk-two", fileID: "unix:1:1", root: "/fixture/other")))
    }

    @Test func validRootSharedWithAMalformedNonRenderedRecordIsNotActionableOrAbsent() throws {
        let shared = "/fixture/shared"
        var missingEpoch = FolderApprovalInventoryFixtures.record(root: shared)
        missingEpoch.removeValue(forKey: "registrationEpoch")
        let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(id: "pj-one", roots: [shared], records: [
                FolderApprovalInventoryFixtures.record(root: shared),
            ]),
            FolderApprovalInventoryFixtures.project(id: "pj-two", roots: [], records: [missingEpoch]),
            FolderApprovalInventoryFixtures.project(id: "pj-three", roots: ["/fixture/other"], records: [
                FolderApprovalInventoryFixtures.record(root: "/fixture/other"),
            ]),
        ]))
        #expect(inventory.projectRows.map(\.status) == [.unverified, .unapproved])
        #expect(!inventory.projectsDecodeCompletely)
        #expect(!inventory.isCompleteRead(for: .project(
            projectID: "pj-one", root: shared, registrationEpoch: FolderApprovalInventoryFixtures.epoch)))
        // The unrelated row survives for presentation, while the incomplete
        // project read cannot prove absence or a changed identity for either target.
        #expect(inventory.projectRows.last?.isEligibleForApproval == true)
        #expect(!inventory.isCompleteRead(for: .project(
            projectID: "pj-three", root: "/fixture/other", registrationEpoch: FolderApprovalInventoryFixtures.epoch)))
    }
}

// MARK: - Complete reads and model read states

extension FolderApprovalInventoryTests {
    @Test func malformedEnvelopeOrListIsUnreadableRatherThanEmpty() throws {
        let bodies = [
            Data("{".utf8),
            Data(#"{"workspaces":[]}"#.utf8),
            Data(#"{"projects":[]}"#.utf8),
            Data(#"{"projects":"malformed","workspaces":[]}"#.utf8),
            Data(#"{"projects":[],"workspaces":null}"#.utf8),
        ]
        for body in bodies {
            #expect(throws: FolderApprovalInventory.ReadError.unreadableEnvelope) {
                _ = try FolderApprovalInventory.decode(body)
            }
        }
    }

    @Test func completeEmptyReadCanProveAbsenceButMalformedEntriesCannot() throws {
        let empty = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data())
        #expect(empty.rows.isEmpty)
        #expect(empty.isCompleteRead(for: FolderApprovalInventoryFixtures.projectTarget))
        #expect(empty.isCompleteRead(for: FolderApprovalInventoryFixtures.workspaceTarget))
        #expect(empty.lookup(FolderApprovalInventoryFixtures.projectTarget) == .absent)
        #expect(empty.lookup(FolderApprovalInventoryFixtures.workspaceTarget) == .absent)

        let malformedProject = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(
            projects: [FolderApprovalInventoryFixtures.project(), 1]))
        #expect(malformedProject.projectRows.first?.isEligibleForApproval == true)
        #expect(!malformedProject.projectsDecodeCompletely)
        #expect(!malformedProject.isCompleteRead(for: FolderApprovalInventoryFixtures.projectTarget))
        #expect(malformedProject.lookup(FolderApprovalInventoryFixtures.projectTarget) == .unverified)
        #expect(malformedProject.isCompleteRead(for: FolderApprovalInventoryFixtures.workspaceTarget))

        let malformedWorkspace = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(
            workspaces: [FolderApprovalInventoryFixtures.workspace(), "malformed"]))
        #expect(malformedWorkspace.workspaceRows.first?.isEligibleForApproval == true)
        #expect(!malformedWorkspace.workspacesDecodeCompletely)
        #expect(!malformedWorkspace.isCompleteRead(for: FolderApprovalInventoryFixtures.workspaceTarget))
        #expect(malformedWorkspace.lookup(FolderApprovalInventoryFixtures.workspaceTarget) == .unverified)
        #expect(malformedWorkspace.isCompleteRead(for: FolderApprovalInventoryFixtures.projectTarget))
    }

    /// The computer lists a folder that is gone without its registration, and one that was replaced as such.
    @Test(arguments: ["unverifiable", "replaced"])
    func anotherFoldersTroubleDoesntHideAnApproval(_ identity: String) throws {
        let gone = "/fixture/gone"
        var record = FolderApprovalInventoryFixtures.record(root: gone, identity: identity)
        record.removeValue(forKey: "registrationEpoch")
        var goneWorkspace = FolderApprovalInventoryFixtures.workspace(id: "wk-gone", root: gone)
        goneWorkspace.removeValue(forKey: "fileId")
        func inventory(_ state: String) throws -> FolderApprovalInventory {
            try .decode(FolderApprovalInventoryFixtures.data(
                projects: [
                    FolderApprovalInventoryFixtures.project(records: [FolderApprovalInventoryFixtures.record(state: state)]),
                    FolderApprovalInventoryFixtures.project(id: "pj-gone", roots: [gone], records: [record]),
                ],
                workspaces: [FolderApprovalInventoryFixtures.workspace(state: state), goneWorkspace]))
        }
        for target in [FolderApprovalInventoryFixtures.projectTarget, FolderApprovalInventoryFixtures.workspaceTarget] {
            #expect(try inventory("approved").lookup(target) == .unchanged(.approved))
            #expect(try inventory("unapproved").lookup(target) == .unverified, "a yes that didn't arrive isn't proved by an incomplete list")
        }
        // Another place with the same path makes the row ambiguous.
        let twice = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(records: [FolderApprovalInventoryFixtures.record(state: "approved")]),
            FolderApprovalInventoryFixtures.project(id: "pj-two"),
        ]))
        #expect(twice.lookup(FolderApprovalInventoryFixtures.projectTarget) == .unverified)
    }

    @Test func missingFieldsAndUnknownStatesNeverConferApproval() throws {
        for missing in ["identity", "registrationEpoch", "approval"] {
            var record = FolderApprovalInventoryFixtures.record(state: "approved")
            record.removeValue(forKey: missing)
            let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
                FolderApprovalInventoryFixtures.project(records: [record]),
            ]))
            #expect(inventory.projectRows.first?.status == .unverified, "\(missing)")
            #expect(inventory.projectRows.first?.showsApproved == false, "\(missing)")
            #expect(!inventory.projectsDecodeCompletely)
        }

        var missingFile = FolderApprovalInventoryFixtures.workspace(state: "approved")
        missingFile.removeValue(forKey: "fileId")
        let workspace = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [missingFile]))
        #expect(workspace.workspaceRows.first?.status == .unverified)
        #expect(workspace.workspaceRows.first?.showsApproved == false)
        #expect(!workspace.workspacesDecodeCompletely)

        let unknown = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(records: [
                FolderApprovalInventoryFixtures.record(state: "future-state"),
            ]),
        ]))
        #expect(unknown.projectRows.first?.status == .unverified)
        #expect(unknown.projectsDecodeCompletely)
        #expect(unknown.isCompleteRead(for: FolderApprovalInventoryFixtures.projectTarget))
        #expect(unknown.lookup(FolderApprovalInventoryFixtures.projectTarget) == .unverified)
    }

    @MainActor @Test func modelDistinguishesUnreadableFromACompleteEmptyInventory() async throws {
        let emptyClient = FolderApprovalTestClient(inventory: try FolderApprovalInventoryFixtures.data())
        let emptyModel = FolderApprovalModel(client: emptyClient, offerCheck: { _, _ in true })
        await emptyModel.refresh()
        #expect(emptyModel.state == .loaded)
        #expect(emptyModel.emptyMessage == FolderApprovalModel.emptyMessage)
        #expect(emptyModel.unreadableMessage == nil)
        #expect(await emptyClient.writes.isEmpty)

        let badClient = FolderApprovalTestClient(inventory: Data("{".utf8))
        let badModel = FolderApprovalModel(client: badClient, offerCheck: { _, _ in true })
        await badModel.refresh()
        #expect(badModel.state == .unreadable)
        #expect(badModel.unreadableMessage == FolderApprovalModel.unreadableMessage)
        #expect(badModel.emptyMessage == nil)
        #expect(badModel.rows.isEmpty)
        #expect(await badClient.writes.isEmpty)
    }
}

// MARK: - Coordinator lookup and incomplete emptiness

extension FolderApprovalInventoryTests {
    @Test func lookupSeparatesUnchangedAbsentChangedAndUnverifiedProjectTargets() throws {
        let target = FolderApprovalInventoryFixtures.projectTarget
        let unchanged = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(),
        ]))
        #expect(unchanged.lookup(target) == .unchanged(.unapproved))

        let approved = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(records: [
                FolderApprovalInventoryFixtures.record(state: "approved"),
            ]),
        ]))
        #expect(approved.lookup(target) == .unchanged(.approved))

        let newEpoch = "00000000000000000000000000000002"
        let changed = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(records: [
                FolderApprovalInventoryFixtures.record(epoch: newEpoch),
            ]),
        ]))
        #expect(changed.lookup(target) == .changed)

        let unknownChange = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(records: [
                FolderApprovalInventoryFixtures.record(epoch: newEpoch, state: "future-state"),
            ]),
        ]))
        #expect(unknownChange.lookup(target) == .unverified)

        let changedOwner = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(id: "pj-two"),
        ]))
        #expect(changedOwner.lookup(target) == .changed)

        let absent = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(roots: [], records: []),
        ]))
        #expect(absent.lookup(target) == .absent)

        for epoch in ["bad", "0000000000000000000000000000000g"] {
            let invalid = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
                FolderApprovalInventoryFixtures.project(records: [
                    FolderApprovalInventoryFixtures.record(epoch: epoch),
                ]),
            ]))
            #expect(invalid.lookup(target) == .unverified)
            #expect(!invalid.isCompleteRead(for: target))
        }
    }

    @Test func lookupSeparatesWorkspaceIdentityChangesFromAbsenceAndUnknownState() throws {
        let target = FolderApprovalInventoryFixtures.workspaceTarget
        let unchanged = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(),
        ]))
        #expect(unchanged.lookup(target) == .unchanged(.unapproved))

        let changedFile = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(fileID: "unix:2:2"),
        ]))
        #expect(changedFile.lookup(target) == .changed)

        let unknownChange = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(fileID: "unix:2:2", state: "future-state"),
        ]))
        #expect(unknownChange.lookup(target) == .unverified)

        let changedRoot = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(root: "/fixture/new"),
        ]))
        #expect(changedRoot.lookup(target) == .changed)

        var rootless = FolderApprovalInventoryFixtures.workspace(root: NSNull())
        rootless.removeValue(forKey: "fileId")
        rootless.removeValue(forKey: "approval")
        let removedRoot = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [rootless]))
        #expect(removedRoot.lookup(target) == .changed)

        let changedID = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(id: "wk-two"),
        ]))
        #expect(changedID.lookup(target) == .changed)

        let absent = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(id: "wk-two", root: "/fixture/other"),
        ]))
        #expect(absent.lookup(target) == .absent)

        let unknown = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(workspaces: [
            FolderApprovalInventoryFixtures.workspace(state: "future-state"),
        ]))
        #expect(unknown.workspacesDecodeCompletely)
        #expect(unknown.lookup(target) == .unverified)
    }

    @MainActor @Test func realUnavailableProjectShapeIsVisibleButNeverCompleteOrActionable() async throws {
        let root = "/fixture/unavailable"
        var record = FolderApprovalInventoryFixtures.record(root: root)
        record["identity"] = "unverifiable"
        record["registrationEpoch"] = NSNull()
        record["fileId"] = "unix:1:old"
        let inventory = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(roots: [root], records: [record]),
        ]))
        let row = try #require(inventory.projectRows.first)
        #expect(row.displayPath == root)
        #expect(row.status == .unverified)
        #expect(!row.isEligibleForApproval)
        #expect(!inventory.projectsDecodeCompletely)
        #expect(inventory.lookup(.project(
            projectID: "pj-one", root: root,
            registrationEpoch: FolderApprovalInventoryFixtures.epoch)) == .unverified)

        let model = FolderApprovalModel(
            client: FolderApprovalTestClient(inventory: try FolderApprovalInventoryFixtures.data(projects: [
                FolderApprovalInventoryFixtures.project(roots: [root], records: [record]),
            ])), offerCheck: { _, _ in true })
        await model.refresh()
        #expect(model.state == .loaded)
        #expect(model.rows.count == 1)
        #expect(model.emptyMessage == nil)
        #expect(model.action(for: row) == .unverified)

        var unverifiableReplacement = FolderApprovalInventoryFixtures.record(
            root: root, epoch: "00000000000000000000000000000002")
        unverifiableReplacement["identity"] = "unverifiable"
        let replacementRead = try FolderApprovalInventory.decode(FolderApprovalInventoryFixtures.data(projects: [
            FolderApprovalInventoryFixtures.project(roots: [root], records: [unverifiableReplacement]),
        ]))
        #expect(replacementRead.lookup(.project(
            projectID: "pj-one", root: root,
            registrationEpoch: FolderApprovalInventoryFixtures.epoch)) == .unverified)
    }

    @MainActor @Test func incompleteProjectAndWorkspaceOnlyReadsAreUnreadableNotEmpty() async throws {
        let orphanProject = FolderApprovalInventoryFixtures.project(
            roots: [], records: [FolderApprovalInventoryFixtures.record(root: "/fixture/orphan")])
        let cases = try [
            FolderApprovalInventoryFixtures.data(projects: [1]),
            FolderApprovalInventoryFixtures.data(projects: [orphanProject]),
            FolderApprovalInventoryFixtures.data(workspaces: [1]),
        ]
        for body in cases {
            let inventory = try FolderApprovalInventory.decode(body)
            #expect(inventory.rows.isEmpty)
            #expect(!inventory.canProveNoFolders)
            let client = FolderApprovalTestClient(inventory: body)
            let model = FolderApprovalModel(client: client, offerCheck: { _, _ in true })
            await model.refresh()
            #expect(model.state == .unreadable)
            #expect(model.emptyMessage == nil)
            #expect(model.unreadableMessage == FolderApprovalModel.unreadableMessage)
            #expect(await client.writes.isEmpty)
        }
    }

    @MainActor @Test func validUnrelatedRowsRemainVisibleWhenAnotherEntryIsUnreadable() async throws {
        let body = try FolderApprovalInventoryFixtures.data(
            projects: [FolderApprovalInventoryFixtures.project(), 1])
        let client = FolderApprovalTestClient(inventory: body)
        let model = FolderApprovalModel(client: client, offerCheck: { _, _ in true })
        await model.refresh()
        #expect(model.state == .loaded)
        let row = try #require(model.projectRows.first)
        #expect(row.isEligibleForApproval)
        #expect(model.action(for: row) == .approve(try #require(row.target)))
        #expect(model.emptyMessage == nil)
    }

    @MainActor @Test func workspaceReadFailureIsUnreadableWithoutAnEmptyMessage() async throws {
        let client = FolderApprovalTestClient(inventory: nil)
        let model = FolderApprovalModel(client: client, offerCheck: { _, _ in true })
        await model.refresh()
        #expect(model.state == .unreadable)
        #expect(model.emptyMessage == nil)
        #expect(model.unreadableMessage == FolderApprovalModel.unreadableMessage)
        #expect(await client.writes.isEmpty)
    }
}

// MARK: - Latest-read-wins refreshes

extension FolderApprovalInventoryTests {
    @MainActor @Test func newestEmptyReadWinsWhenOlderActionableReadCompletesLate() async throws {
        let old = try FolderApprovalInventoryFixtures.data(projects: [FolderApprovalInventoryFixtures.project()])
        let empty = try FolderApprovalInventoryFixtures.data()
        let client = FolderApprovalControlledClient()
        let model = FolderApprovalModel(client: client, offerCheck: { _, _ in true })

        let first = Task { await model.refresh() }
        await client.waitForStarts(1)
        let second = Task { await model.refresh() }
        await client.waitForStarts(2)
        try await client.succeed(1, with: empty)
        await second.value
        #expect(model.state == .loaded)
        #expect(model.rows.isEmpty)

        try await client.succeed(0, with: old)
        await first.value
        #expect(model.state == .loaded)
        #expect(model.rows.isEmpty)
        #expect(model.emptyMessage == FolderApprovalModel.emptyMessage)
        #expect(await client.writes == 0)
    }

    @MainActor @Test func lateFailureAndCancellationCannotOverwriteTheLatestRead() async throws {
        let old = try FolderApprovalInventoryFixtures.data(projects: [FolderApprovalInventoryFixtures.project()])
        let empty = try FolderApprovalInventoryFixtures.data()
        for failure in [FolderApprovalControlledClient.Failure.read, .cancelled] {
            let client = FolderApprovalControlledClient()
            let model = FolderApprovalModel(client: client, offerCheck: { _, _ in true })
            let first = Task { await model.refresh() }
            await client.waitForStarts(1)
            let second = Task { await model.refresh() }
            await client.waitForStarts(2)
            try await client.succeed(1, with: empty)
            await second.value
            #expect(model.state == .loaded)

            if failure == .cancelled { first.cancel() }
            try await client.fail(0, with: failure)
            await first.value
            #expect(model.state == .loaded)
            #expect(model.rows.isEmpty)
            #expect(model.emptyMessage == FolderApprovalModel.emptyMessage)
        }

        let latestFailureClient = FolderApprovalControlledClient()
        let latestFailureModel = FolderApprovalModel(client: latestFailureClient, offerCheck: { _, _ in true })
        let oldRead = Task { await latestFailureModel.refresh() }
        await latestFailureClient.waitForStarts(1)
        let failedRead = Task { await latestFailureModel.refresh() }
        await latestFailureClient.waitForStarts(2)
        try await latestFailureClient.fail(1, with: .read)
        await failedRead.value
        #expect(latestFailureModel.state == .unreadable)
        try await latestFailureClient.succeed(0, with: old)
        await oldRead.value
        #expect(latestFailureModel.state == .unreadable)
        #expect(latestFailureModel.rows.isEmpty)

        let latestCancelClient = FolderApprovalControlledClient()
        let latestCancelModel = FolderApprovalModel(client: latestCancelClient, offerCheck: { _, _ in true })
        let previousRead = Task { await latestCancelModel.refresh() }
        await latestCancelClient.waitForStarts(1)
        let cancelledRead = Task { await latestCancelModel.refresh() }
        await latestCancelClient.waitForStarts(2)
        cancelledRead.cancel()
        try await latestCancelClient.fail(1, with: .cancelled)
        await cancelledRead.value
        #expect(latestCancelModel.state == .idle)
        try await latestCancelClient.succeed(0, with: old)
        await previousRead.value
        #expect(latestCancelModel.state == .idle)
        #expect(latestCancelModel.rows.isEmpty)
    }

    @MainActor @Test func suspendedOfferFromAnOldReadCannotRestoreStaleRowsOrActions() async throws {
        let old = try FolderApprovalInventoryFixtures.data(projects: [FolderApprovalInventoryFixtures.project()])
        let staleRow = try #require(FolderApprovalInventory.decode(old).projectRows.first)
        let empty = try FolderApprovalInventoryFixtures.data()
        let client = FolderApprovalControlledClient()
        let offers = FolderApprovalOfferGate()
        let model = FolderApprovalModel(client: client, offerCheck: { _, _ in await offers.answer() })

        let first = Task { await model.refresh() }
        await client.waitForStarts(1)
        try await client.succeed(0, with: old)
        await offers.waitForFirst()
        let second = Task { await model.refresh() }
        await client.waitForStarts(2)
        try await client.succeed(1, with: empty)
        await second.value
        #expect(model.state == .loaded)
        #expect(model.rows.isEmpty)
        #expect(model.action(for: staleRow) == .unverified)

        await offers.releaseFirst()
        await first.value
        #expect(model.state == .loaded)
        #expect(model.rows.isEmpty)
        #expect(model.action(for: staleRow) == .unverified)
    }

    @MainActor @Test func invalidationDuringASuspendedOfferDropsRowsAndApprovalActions() async throws {
        let old = try FolderApprovalInventoryFixtures.data(projects: [FolderApprovalInventoryFixtures.project()])
        let staleRow = try #require(FolderApprovalInventory.decode(old).projectRows.first)
        let client = FolderApprovalControlledClient()
        let offers = FolderApprovalOfferGate()
        let model = FolderApprovalModel(client: client, offerCheck: { _, _ in await offers.answer() })
        let read = Task { await model.refresh() }
        await client.waitForStarts(1)
        try await client.succeed(0, with: old)
        await offers.waitForFirst()

        model.invalidate()
        #expect(model.state == .idle)
        #expect(model.rows.isEmpty)
        #expect(model.offered.isEmpty)
        #expect(model.action(for: staleRow) == .unverified)
        await offers.releaseFirst()
        await read.value
        #expect(model.state == .idle)
        #expect(model.rows.isEmpty)
        #expect(model.action(for: staleRow) == .unverified)
        #expect(await client.writes == 0)
    }
}

actor FolderApprovalControlledClient: ManagementClient {
    enum Failure: Sendable, Equatable {
        case read
        case cancelled
    }

    private struct StartWaiter {
        let count: Int
        let continuation: CheckedContinuation<Void, Never>
    }

    private var starts = 0
    private var pending: [Int: CheckedContinuation<Data, any Error>] = [:]
    private var startWaiters: [StartWaiter] = []
    private(set) var writes = 0

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        guard method == FedOperation.userScopeInventory.rawValue, params.isEmpty else {
            throw ManagementCallError(message: "Unexpected read")
        }
        let id = starts
        starts += 1
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            let ready = startWaiters.filter { $0.count <= starts }
            startWaiters.removeAll { $0.count <= starts }
            for waiter in ready { waiter.continuation.resume() }
        }
    }

    func waitForStarts(_ count: Int) async {
        if starts >= count { return }
        await withCheckedContinuation { continuation in
            startWaiters.append(StartWaiter(count: count, continuation: continuation))
        }
    }

    func succeed(_ id: Int, with body: Data) throws {
        guard let continuation = pending.removeValue(forKey: id) else {
            throw FolderApprovalSampleError.malformedRecord
        }
        continuation.resume(returning: body)
    }

    func fail(_ id: Int, with failure: Failure) throws {
        guard let continuation = pending.removeValue(forKey: id) else {
            throw FolderApprovalSampleError.malformedRecord
        }
        switch failure {
        case .read:
            continuation.resume(throwing: ManagementCallError(message: "Synthetic read failure"))
        case .cancelled:
            continuation.resume(throwing: CancellationError())
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        writes += 1
        throw ManagementCallError(message: "Unexpected write")
    }

    func callTracked(
        method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?
    ) async throws -> ManagementTrackedReply {
        writes += 1
        throw ManagementCallError(message: "Unexpected write")
    }
}

actor FolderApprovalOfferGate {
    private var answers = 0
    private var first: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    func answer() async -> Bool {
        answers += 1
        if answers == 1 {
            await withCheckedContinuation { continuation in
                first = continuation
                waiter?.resume()
                waiter = nil
            }
        }
        return true
    }

    func waitForFirst() async {
        if answers > 0 { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func releaseFirst() {
        first?.resume()
        first = nil
    }
}
