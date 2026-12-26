import Foundation
import SubcChatAskSupport
import SubcFed
import Testing
@testable import Alfonso

struct CatalogInstalledReaderTests {
    @Test func recordedFleetSettingCannotSettleAStandaloneChangeOrTheReverse() throws {
        let records = try CatalogComputerSamples.records("catalog-auto-updates-v1", "switch")
        func object(_ name: String, _ field: String) throws -> [String: Any] {
            let item = try #require(records.first { $0["case"] as? String == name })
            let text = try #require(item[field] as? String)
            return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        }
        func result(_ name: String) throws -> Data {
            let body = try #require(try object(name, "reply_bytes")["result"] as? [String: Any])
            return try JSONSerialization.data(withJSONObject: JSONKeyNormalizer.camelize(body))
        }
        let standalone = CatalogComputerWire.AutoUpdatesWrite(on: true, expectLogPosition: 8,
                                                               expectFleet: nil, requestKey: "phone-on")
        let off = try CatalogInstalledAnswer.decode(result("phone-fleet-read-off"))
        let displayed = try #require(off.autoUpdates)
        let fleet = CatalogComputerWire.AutoUpdatesWrite(on: true, expectLogPosition: displayed.logPosition,
                                                         expectFleet: displayed.fleet, requestKey: "fleet-on")
        for (prefix, write) in [("phone-", standalone), ("phone-fleet-", fleet)] {
            let request = try object(prefix + "set-on", "request_bytes")
            #expect(request["method"] as? String == write.method)
            let params = try #require(request["params"] as? NSDictionary)
            #expect(params.isEqual(to: write.params))
            let setting = try write.checkedSetting(from: result(prefix + "set-on"))
            let reread = try CatalogInstalledAnswer.decode(result(prefix + "read-on"))
            #expect(setting == reread.autoUpdates)
        }
        let standaloneBody = try result("phone-set-on")
        let sharedBody = try result("phone-fleet-set-on")
        #expect(throws: CatalogComputerWire.ReadError.wrongAutoUpdatesReply) {
            try fleet.checkedSetting(from: standaloneBody)
        }
        let initialStandalone = CatalogComputerWire.AutoUpdatesWrite(on: true, expectLogPosition: 0,
                                                                    expectFleet: nil, requestKey: "new")
        #expect(throws: CatalogComputerWire.ReadError.wrongAutoUpdatesReply) {
            try initialStandalone.checkedSetting(from: sharedBody)
        }
    }

    @Test func aReportedFleetDistinguishesNeverChangedSettings() throws {
        let first = String(repeating: "0f", count: 16)
        let second = String(repeating: "fc", count: 16)
        let standalone = try #require(CatalogAutoUpdates(["on": false, "logPosition": 0]))
        let one = try #require(CatalogAutoUpdates(["on": false, "logPosition": 0, "fleet": first]))
        let two = try #require(CatalogAutoUpdates(["on": false, "logPosition": 0, "fleet": second]))
        #expect(standalone.fleet == nil && one.fleet == first && two.fleet == second)
        #expect(standalone != one && one != two)
    }

    @Test func anUnreadableAutomaticSettingDoesNotImplyOnOrOff() throws {
        let invalid: [Any] = [
            ["on": false, "logPosition": 0, "fleet": NSNull()],
            ["on": false, "logPosition": 0, "fleet": "bad"],
            ["on": false, "logPosition": 0, "fleet": String(repeating: "AF", count: 16)],
            NSNull(), ["on": 0, "logPosition": 0], ["on": true, "logPosition": 0],
            ["on": false, "logPosition": 8], ["on": true, "logPosition": -1],
            ["on": true, "logPosition": 2, "changedAtMs": 5, "changedOn": "short"],
            ["on": false, "logPosition": false], ["on": false, "logPosition": 0, "changedAtMs": 5],
        ]
        for value in invalid {
            let data = try JSONSerialization.data(withJSONObject: ["packages": [], "autoUpdates": value])
            let answer = try CatalogInstalledAnswer.decode(data)
            #expect(answer.autoUpdates == nil)
            #expect(answer.isComplete)
        }
    }

    @Test func unrecognizedReasonsNeverImplyAutomaticEligibilityOrAnotherVersionsHistory() throws {
        for automatic in [nil, true, false] as [Bool?] {
            var update: [String: Any] = ["version": "1.1.0", "manualReason": "future"]
            update["automatic"] = automatic
            let row: [String: Any] = [
                "kind": "skill", "name": "@example/helper", "version": "1.0.0", "update": update,
                "updatedAutomatically": ["version": "1.1.0", "atMs": 500, "computer": String(repeating: "a", count: 32)],
            ]
            let body: [String: Any] = ["packages": [row], "updates": ["complete": true, "checkedAtMs": 800]]
            let answer = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: body))
            let version = try #require(answer.versions.first)
            #expect(version.automaticInstall == nil)
            #expect(version.updatePolicy == .manual(reason: "future", afterMs: nil))
            #expect(version.updateVersion == "1.1.0")
        }
    }

    @Test func installedMemoryProfilesComeFromTheExactManifestOnBothRoutes() async throws {
        let samples = try CatalogComputerSamples.records("catalog-installed-v1.11", "memory-profiles")
        try #require(samples.compactMap { $0["audience"] as? String } == ["app", "phone"])
        for sample in samples {
            let body = try JSONSerialization.data(withJSONObject: try #require(sample["reply"]))
            let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
            let answer = try await reader.installed()
            let rows = answer.versions
            #expect(answer.isComplete)
            try #require(rows.map(\.name) == ["@example/agent-memory", "@example/base", "@example/memory", "@example/not-held"])
            #expect(rows.allSatisfy { $0.pinned == true && $0.version == "1.0.0" })
            #expect(rows.map { $0.memoryProfile?.role } == ["agent", "base", "project", nil])
            #expect(rows[0].memoryProfile?.serves == [])
            #expect(rows[2].memoryProfile?.serves == ["@example/software"])
            #expect(rows[3].memoryProfile == nil, "only a newer manifest is held")
        }
    }

    @Test func absentAndMalformedServesDoNotBecomeAnEmptyListOrBorrowAnotherVersionsProfile() throws {
        func row(_ version: String, _ profile: [String: Any]) -> [String: Any] {
            ["name": "@vendor/memory", "version": version, "kind": "memory-profile", "memoryProfile": profile]
        }
        let rows = [row("1.0.0", ["role": "project"]), row("1.0.1", ["role": "project", "serves": ["research", false]]),
                    row("1.1.0", ["role": "project", "serves": [String]()]), row("2.0.0", ["role": "project", "serves": ["software"]])]
        let answer = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: ["packages": rows]))
        #expect(answer.versions.map { $0.memoryProfile?.serves } == [nil, nil, [], ["software"]])
    }

    @Test func titlesComeFromTheInstalledVersionOnBothRoutes() async throws {
        let samples = try CatalogComputerSamples.records("catalog-installed-v1.11", "titles")
        try #require(samples.compactMap { $0["audience"] as? String } == ["app", "phone"])
        for sample in samples {
            let body = try JSONSerialization.data(withJSONObject: try #require(sample["reply"]))
            let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
            let answer = try await reader.installed()
            #expect(answer.isComplete)
            #expect(answer.versions.map(\.name) == ["@cortexkit/flow", "@example/flow-not-held", "@example/flow-untitled"])
            #expect(answer.versions.map(\.displayTitle) == ["Tidy the board", "@example/flow-not-held", "@example/flow-untitled"])
        }
    }

    @Test func installedTitlesAreSpecificToTheVersionTheComputerRead() throws {
        let rows = [
            ["name": "@vendor/helper", "version": "1.0.0", "kind": "persona"],
            ["name": "@vendor/helper", "version": "2.0.0", "kind": "persona", "title": "Code"],
            ["name": "@cortexkit/helper", "version": "2.0.0", "kind": "persona", "title": "Code"],
        ]
        let answer = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: ["packages": rows]))
        #expect(answer.isComplete)
        #expect(answer.versions.map(\.displayTitle) == ["@vendor/helper", "Code · @vendor", "Code"])
        #expect(answer.versions.map(\.name) == ["@vendor/helper", "@vendor/helper", "@cortexkit/helper"])
        #expect(answer.versions.map(\.isCertified) == [false, false, false])
    }

    @Test func anApprovalDistinguishesComputersEvenAfterRestoringOneFromTheOther() {
        let a = "123456789a" + String(repeating: "0", count: 54)
        let b = "123456789b" + String(repeating: "0", count: 54)
        var names = CatalogUseNames(computers: [a: "Studio", b: " studio ", "c": "Laptop"],
                                    machineIDs: [a: "abcd1234a" + String(repeating: "0", count: 23),
                                                 b: "abcd1234b" + String(repeating: "0", count: 23)])
        #expect(names.computerName("c") == "Laptop")
        #expect(names.computerName(a) == "Studio · abcd1234a")
        #expect(names.computerName(b) == "studio · abcd1234b")
        names.machineIDs[b] = names.machineIDs[a]
        #expect(names.computerName(a) == "Studio · Key 123456789a")
        #expect(names.computerName(b) == "studio · Key 123456789b")
        names.machineIDs[b] = nil
        #expect(names.computerName(a) == "Studio · Key 123456789a")
        #expect(names.computerName(b) == "studio · Key 123456789b")
    }

    @Test func approvalsArePerComputerPerPackageAndPerVersion() async throws {
        let replies = try CatalogComputerSamples.installed("approval-here")
        let expected = [["flow", "persona"], ["flow"], [], ["persona"]]
        try #require(replies.count == expected.count)
        var snapshots: [CatalogInstalledSnapshot] = []
        for (index, body) in replies.enumerated() {
            let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
            let snapshot = CatalogInstalledSnapshot(answer: try await reader.installed(), freshness: .current)
            try #require(snapshot.versions.map(\.kind) == ["flow", "persona"])
            #expect(snapshot.versions[1].version == (index == 3 ? "2.0.0" : "1.0.0"))
            for row in snapshot.versions {
                let needsApproval = expected[index].contains(row.kind)
                #expect(snapshot.readiness(for: row.id) == (needsApproval ? .needsApproval : .unknown))
                #expect(snapshot.selection(for: row.id) == .selected)
            }
            snapshots.append(snapshot)
        }
        let first = snapshots[0].versions[1].id
        let names = CatalogUseNames(computers: ["office": "Studio", "elsewhere": "Laptop"])
        func approval(_ snapshot: CatalogInstalledSnapshot) -> CatalogInstalledVersion.ID? {
            let version = snapshot.versions[0]
            let installation = CatalogPackageRow.Installation(computerKey: "office", snapshot: snapshot, versions: [version])
            return CatalogVersionContent(version: version, installation: installation, names: names).approvalID
        }
        #expect(approval(snapshots[1]) == snapshots[1].versions[0].id)
        #expect(approval(snapshots[2]) == nil)
        #expect(approval(.init(answer: snapshots[1].answer, freshness: .stale)) == nil)
        #expect(snapshots[0].readiness(for: first)?.label == "Needs approval")
        #expect(snapshots[2].readiness(for: first) == .unknown)
        #expect(snapshots[3].readiness(for: first) == nil)
    }

    @Test func aSharedDependencyCanStayActiveBesideItsWaitingUpdate() async throws {
        let replies = try CatalogComputerSamples.installed("structure")
        try #require(replies.count == 4)
        for (index, body) in replies.enumerated() {
            let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
            let answer = try await reader.installed()
            let snapshot = CatalogInstalledSnapshot(answer: answer, freshness: .current)
            #expect(answer.isComplete)
            #expect(snapshot.versions.count == (index < 2 ? 4 : 5))
            let shared = snapshot.versions.filter { $0.name == "@cortexkit/b-shared" }
            let old = try #require(shared.first)
            #expect(snapshot.selectedVersions(for: old.id.package) == [index < 2 ? "1.0.0" : "2.0.0"])
            if index >= 2 {
                try #require(shared.count == 2)
                #expect(snapshot.readiness(for: old.id) == .ready(removalPending: false))
                #expect(snapshot.readiness(for: shared[1].id) == .waiting(services: index == 3 ? ["Automations"] : []))
            }
        }
    }

    @Test func everyRecordedReadinessCaseKeepsIndependentPinsAndReadiness() async throws {
        let expected: [[(String, String, [String], String?)]] = [
            [("Status unknown", "Selected", [], nil)],
            [("Not ready yet", "Selected", ["Automations"], nil)],
            [("Ready to use", "Not selected", [], nil), ("Not ready yet", "Selected", [], nil)],
            [("Ready to use", "Not selected", [], nil), ("Not ready yet", "Selected", ["Automations"], nil)],
            [("Ready to use", "Selected", [], nil), ("Not ready yet", "Selected", ["Automations"], nil)],
            [("Not available", "Selected", [], nil), ("Ready to use", "Selected", [], nil)],
            [("Ready to use", "Not selected", [], "Removal pending")],
        ]
        let replies = try CatalogComputerSamples.installed("readiness")
        try #require(replies.count == expected.count)
        for (index, body) in replies.enumerated() {
            let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
            let snapshot = CatalogInstalledSnapshot(answer: try await reader.installed(), freshness: .current)
            try #require(snapshot.versions.count == expected[index].count)
            for (row, labels) in zip(snapshot.versions, expected[index]) {
                let readiness = try #require(snapshot.readiness(for: row.id))
                #expect(readiness.label == labels.0)
                #expect(snapshot.selection(for: row.id)?.label == labels.1)
                if case .waiting(let services) = readiness { #expect(services == labels.2) }
                #expect(readiness.removalLabel == labels.3)
            }
            if index == 2 || index == 3 {
                #expect(snapshot.versions.map(\.version) == ["1.0.0", "2.0.0"])
                #expect(snapshot.selectedVersions(for: snapshot.versions[0].id.package) == ["2.0.0"])
            }
            if index == 3 {
                #expect(snapshot.versions.map { $0.uses.projects } == [["served-project"], ["served-project"]])
            }
        }
    }

    @Test(arguments: ["mixed", "r4"])
    func oldRowsKeepVersionsAndUsesWithOnlyTheReportedSeal(_ sample: String) async throws {
        let body = try #require(CatalogComputerSamples.installed(sample).first)
        let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
        let snapshot = CatalogInstalledSnapshot(answer: try await reader.installed(), freshness: .current)
        let rows = snapshot.versions
        #expect(rows.map(\.name) == ["@cortexkit/flow", "@example/base", "@example/memory"])
        #expect(rows.map(\.version) == ["1.0.0", "1.0.0", "1.0.0"])
        #expect(rows.flatMap { $0.uses.agents ?? [] } == ["agent_0000000000000002", "agent_0000000000000003"])
        #expect(rows.flatMap { $0.uses.projects ?? [] } == ["another-project", "served-project"])
        #expect(rows.flatMap { $0.uses.computers ?? [] } == ["a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0"])
        #expect(rows.filter(\.isCertified).map(\.name) == (sample == "r4" ? ["@cortexkit/flow"] : []))
        for row in rows {
            #expect(snapshot.readiness(for: row.id)?.label == "Status unknown")
            #expect(snapshot.selection(for: row.id)?.label == "Selection not reported")
            #expect(snapshot.readiness(for: row.id)?.removalLabel == nil)
        }
    }

    @Test func repositorySkillRetainsItsRevisionWithoutInheritingCertification() async throws {
        let body = try #require(CatalogComputerSamples.installed("github-row").first)
        let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
        let answer = try await reader.installed()
        try #require(answer.isComplete && answer.versions.count == 3)
        let skill = try #require(answer.versions.first { $0.name == "github:cortexkit/skills#board-usage" })
        #expect(skill.version == "0123456789abcdef0123456789abcdef01234567")
        #expect(skill.uses.projects == ["served-project"])
        #expect(!skill.isCertified && skill.publisherScope == nil)
    }

    @Test func updateOffersNeverReplaceTheInstalledVersionOrItsApprovalMarker() async throws {
        // A newer package may already be approved even though the installed one is not.
        for (file, sizes, cursorCount) in [("update-available", [8, 8, 8, 8], 4), ("update-check", [1, 1, 2, 2, 5], 2)] {
            let rows = try CatalogComputerSamples.records("catalog-installed-v1.11", file)
            let reads = rows.filter { $0["op"] as? String == FedOperation.catalogInstalled.rawValue }
            try #require(reads.count == sizes.count)
            for (record, count) in zip(reads, sizes) {
                let body = try JSONSerialization.data(withJSONObject: try #require(record["reply"]))
                let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
                let answer = try await reader.installed()
                try #require(answer.isComplete && answer.versions.count == count)
                #expect(answer.versions.allSatisfy { $0.version == "1.0.0" })
                #expect(answer.versions.filter { $0.approvalHere == nil }.map(\.name) == ["@cortexkit/maintained"])
                #expect(answer.versions.filter { $0.approvalHere == "needed" }.count == count - 1)
            }
            let watches = rows.filter { $0["op"] as? String == FedOperation.catalogInstalledWatch.rawValue }
            try #require(watches.count == 1)
            let frames = try #require(watches.first?["frames"] as? [[String: Any]])
            let notices = try frames.map {
                try CatalogComputerWire.InstalledNotice.decode(JSONSerialization.data(withJSONObject: try #require($0["body"])))
            }
            #expect(notices.map(\.cursor.seq) == (0..<cursorCount).map(UInt64.init))
            #expect(notices.allSatisfy { $0.kind == "resync" && $0.cursor.incarnation == "0123456789abcdef" })
        }
    }

    @Test func pendingErrorDoesNotHideInstalledVersions() async throws {
        let samples = try CatalogComputerSamples.records("catalog-installed-v1.11", "pending-error")
        let reads = samples.filter { $0["op"] as? String == FedOperation.catalogInstalled.rawValue }
        try #require(reads.count == 2)
        for (index, record) in reads.enumerated() {
            let body = try JSONSerialization.data(withJSONObject: try #require(record["reply"]))
            let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.catalogInstalled: body]))
            let answer = try await reader.installed()
            #expect(answer.isComplete)
            #expect(answer.versions.map(\.version) == ["1.0.0", "2.0.0"])
            #expect(answer.versions.map(\.here) == ["active", "waiting"])
            #expect(answer.versions.map(\.waitingFor) == [[], index == 0 ? [] : ["basal"]])
        }
    }

    @Test func replayWatchResyncCursors() throws {
        let notices = try CatalogComputerSamples.watchNotices().map(CatalogComputerWire.InstalledNotice.decode)
        #expect(notices.map(\.kind) == ["resync", "resync", "resync"])
        #expect(notices.map(\.cursor.incarnation) == Array(repeating: "0123456789abcdef", count: 3))
        #expect(notices.map(\.cursor.seq) == [0, 1, 2])
    }

    @Test func requestsCarryOnlyTheRecordedFieldsAfterFedEncoding() async throws {
        let projectID = "served-project"
        let host = CatalogReadProbe(replies: [
            .catalogInstalled: try #require(CatalogComputerSamples.installed("empty").first),
            .projectKinds: try CatalogComputerSamples.projectReply("empty", method: .projectKinds),
            .projectGetDomain: try CatalogComputerSamples.projectReply("show-set", method: .projectGetDomain),
        ])
        let reader = CatalogComputerReader(management: host)
        #expect(try await reader.installed().versions.isEmpty)
        #expect(try await reader.projectKinds().isEmpty)
        #expect(try await reader.projectDomain(projectID) == "@cortexkit/domain-software")
        let request = CatalogComputerReader.installedWatchRequest()
        _ = try await host.watch(method: request.method, params: request.params)

        let empty = try FedJSONObject.snapshot([:])
        let project = try FedJSONObject.snapshot(["project_id": projectID])
        let requests = await host.requests
        #expect(requests.map(\.operation) == [.catalogInstalled, .projectKinds, .projectGetDomain, .catalogInstalledWatch])
        #expect(requests.map(\.params) == [empty, empty, project, empty])
    }

    @Test func everyProjectKindsSampleKeepsItsExactDomainsAndDisplayText() async throws {
        let research = "@cortexkit/domain-research", software = "@cortexkit/domain-software", design = "@example/domain-design"
        for (sample, domains) in [("empty", []), ("defaults-only", [research, software]),
                                  ("installed-only", [software, design]), ("both", [research, software, design]),
                                  ("with-display-text", [research, software])] {
            let body = try CatalogComputerSamples.projectReply(sample, method: .projectKinds)
            let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.projectKinds: body]))
            let kinds = try await reader.projectKinds()
            #expect(kinds.map(\.domain) == domains)
            #expect(kinds.compactMap(\.title) == (sample == "with-display-text" ? ["Software engineering"] : []))
            #expect(kinds.compactMap(\.summary) == (sample == "with-display-text" ? ["Project memory for software work."] : []))
        }
    }

    @Test func unsetDomainIsDistinctFromMissingOrMismatchedDomainReply() async throws {
        let body = try CatalogComputerSamples.projectReply("show-unset", method: .projectGetDomain)
        let reader = CatalogComputerReader(management: CatalogReadProbe(replies: [.projectGetDomain: body]))
        #expect(try await reader.projectDomain("served-project") == nil)
        await #expect(throws: CatalogComputerWire.ReadError.wrongProject) {
            try await reader.projectDomain("another-project")
        }
        let missing = Data(#"{"result":{"project_id":"served-project"}}"#.utf8)
        let malformed = CatalogComputerReader(management: CatalogReadProbe(replies: [.projectGetDomain: missing]))
        await #expect(throws: DecodingError.self) { try await malformed.projectDomain("served-project") }
    }

    @Test func packCutoverReadsLocalAndStatusWithoutOverridingThePack() async throws {
        let records = try CatalogComputerSamples.records("memory-pack-v1.6", "cutover")
            .filter { $0["op"] as? String == FedOperation.projectGetPack.rawValue }
        try #require(records.count == 4)
        for (record, local) in zip(records, [false, false, true, false]) {
            let body = try JSONSerialization.data(withJSONObject: try #require(record["reply"]))
            let host = CatalogReadProbe(replies: [.projectGetPack: body])
            let reader = CatalogComputerReader(management: host)
            let pack = try await reader.projectPack("pj-legacy-memory")
            #expect(pack.projectID == "pj-legacy-memory")
            #expect(pack.state == "set")
            #expect(pack.pack?.name == "@example/project-memory")
            #expect(pack.pack?.version == "1.0.0")
            #expect(pack.local == local)
            #expect(pack.status == (local ? .init(state: "available", blocked: false) : nil))
            await #expect(throws: CatalogComputerWire.ReadError.wrongProject) {
                try await reader.projectPack("another-project")
            }
        }
    }

    @Test func absentIdentityFailsOnlyForTheProjectPageReader() async throws {
        let body = Data(#"{"result":{"state":"set","local":"invalid","status":false,"pack":{"name":"@example/pack"}}}"#.utf8)
        let host = CatalogReadProbe(replies: [.projectGetPack: body])
        #expect(try await ConfigurationClient(management: host).projectPack("id").pack?.name == "@example/pack")
        await #expect(throws: CatalogComputerWire.ReadError.wrongProject) {
            try await CatalogComputerReader(management: host).projectPack("id")
        }
    }
}

enum CatalogComputerSamples {
    static func records(_ directory: String, _ file: String) throws -> [[String: Any]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(directory)/\(file).json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
    }

    static func installed(_ file: String) throws -> [Data] {
        try records("catalog-installed-v1.11", file).map {
            try JSONSerialization.data(withJSONObject: try #require($0["reply"]))
        }
    }

    static func projectReply(_ file: String, method: FedOperation) throws -> Data {
        let record = try #require(records("project-kinds-v1.1", file).first)
        #expect(record["op"] as? String == method.rawValue)
        return try JSONSerialization.data(withJSONObject: try #require(record["reply"]))
    }

    static func watchNotices() throws -> [Data] {
        let record = try #require(records("catalog-installed-v1.11", "watch").first)
        let frames = try #require(record["frames"] as? [[String: Any]])
        return try frames.map { try JSONSerialization.data(withJSONObject: try #require($0["body"])) }
    }
}

private actor CatalogReadProbe: ManagementClient {
    struct Request: Sendable {
        let operation: FedOperation
        let params: FedJSONObject
    }

    let replies: [FedOperation: Data]
    private(set) var requests: [Request] = []

    init(replies: [FedOperation: Data]) { self.replies = replies }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let op = try record(method, params: params)
        let reply = try #require(replies[op])
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        #expect(try record(method, params: params) == .catalogInstalledWatch)
        return ScriptedWatch()
    }

    private func record(_ method: String, params: [String: any Sendable]) throws -> FedOperation {
        let operation = try #require(FedOperation(rawValue: method))
        let wire = try FedManagementClient.wireParams(params, harness: "ignored-harness", sessionID: "ignored-session",
                                                      callerDirectory: "/ignored", method: method)
        requests.append(Request(operation: operation, params: wire))
        return operation
    }
}
