import Foundation
import SubcFed
import Testing
@testable import Alfonso

struct CatalogProjectWireTests {
    fileprivate typealias Wire = CatalogProjectWire
    private static let projectID = "served-project"

    @Test(arguments: ["set-kind", "clear-kind", "set-pack", "clear-pack", "set-previewed-version"])
    func phoneConfirmedWrites(_ name: String) async throws {
        let file = switch name {
        case "set-kind", "clear-kind": "phone-kind"
        case "set-previewed-version": "phone-preview"
        default: "phone-pack"
        }
        let fixture = try Fixture.phone(file, name)
        try await checkWrite(fixture, versionWhenOmitted: name == "set-pack" ? "1.0.0" : nil)
    }

    @Test(arguments: ["preview-pack", "preview-version", "preview-clear-fallback", "preview-clear-unavailable"])
    func phonePreviews(_ name: String) async throws {
        let fixture = try Fixture.phone(name == "preview-pack" ? "phone-pack" : "phone-preview", name)
        let pack = try Self.projectPack()
        switch name {
        case "preview-pack":
            try await checkPreview(fixture, proposed: pack, count: .unavailable(reason: "capability_absent"),
                                   versionWhenOmitted: "1.0.0")
        case "preview-version":
            try await checkPreview(fixture, proposed: pack, count: .affected(3))
        case "preview-clear-fallback":
            let fallback = try Wire.Package(name: "@cortexkit/memory-swe", version: "1.1.0")
            try await checkPreview(fixture, current: pack, count: .affected(1),
                                   chosenDefault: .init(package: fallback, selectedBy: .bundledDefault))
        default:
            try await checkPreview(fixture, current: pack, count: .unavailable(reason: "capability_absent"))
        }
    }

    @Test(arguments: ["kind-with-default", "kind-without-default", "kind-with-conflicting-defaults", "no-kind", "kind-count-unavailable"])
    func proposedKindUsesItsOwnDefaultAndNeverChangesThePack(_ sample: String) async throws {
        let fixture = try Fixture.phone("kind-preview", "phone-\(sample)")
        let client = ReplayClient(reply: fixture.reply)
        let kind = fixture.request["domain"] as? String
        let result = try await Wire(management: client).previewKind(projectID: Self.projectID, kind: kind)
        try await expectSent(fixture, through: client, tracked: false)
        switch sample {
        case "kind-with-default":
            let pack = try Wire.Package(name: "@example/memory-clear", version: "1.0.0")
            #expect(result == .uses(.init(package: pack, selectedBy: .domainDefault), affected: 3))
        case "no-kind":
            let pack = try Wire.Package(name: "@cortexkit/memory-swe", version: "1.1.0")
            #expect(kind == nil && result == .uses(.init(package: pack, selectedBy: .bundledDefault), affected: 1))
        case "kind-count-unavailable": #expect(result == .unknown)
        default: #expect(result == .stopsSaving)
        }

        // The direct call returns an explicit assignment. It cannot validate
        // the review of a project that was following its default.
        let different = try Fixture.phone("kind-preview", "direct-\(sample)")
        let changed = ReplayClient(reply: different.reply)
        await #expect(throws: Wire.ReplyError.wrongCurrentPack) {
            _ = try await Wire(management: changed).previewKind(projectID: Self.projectID, kind: kind)
        }
        try await expectSent(fixture, through: changed, tracked: false)
    }

    @Test func anOlderComputerCannotTurnAKindPreviewIntoAClear() async throws {
        let fixture = try Fixture.phone("kind-preview", "phone-no-kind")
        // Reuse the refusal fixture's invalid_params reply, not its deliberately invalid request.
        let refusal = try Fixture.phone("kind-preview", "phone-kind-with-pack-name")
        let client = ReplayClient(reply: refusal.reply)
        let result = try await Wire(management: client).previewKind(projectID: Self.projectID, kind: nil)
        #expect(result == .unknown)
        try await expectSent(fixture, through: client, tracked: false)
    }

    @Test(arguments: ["count", "absent", "refusal", "clear", "clear-old-module"])
    func memoryPackPreviews(_ sample: String) async throws {
        let fixture = try Fixture.memory("pack-change-preview-\(sample)")
        let pack = try Self.projectPack()
        switch sample {
        case "count":
            try await checkPreview(fixture, current: pack, proposed: pack, count: .affected(3))
        case "absent":
            try await checkPreview(fixture, current: pack, proposed: pack, count: .unavailable(reason: "capability_absent"))
        case "refusal":
            try await checkPreview(fixture, current: pack, proposed: pack, count: .unavailable(reason: "magic_context_refused"))
        case "clear":
            let fallback = try Wire.Package(name: "@example/memory-clear", version: "1.0.0")
            try await checkPreview(fixture, current: pack, count: .affected(3),
                                   chosenDefault: .init(package: fallback, selectedBy: .domainDefault))
        default:
            try await checkPreview(fixture, current: pack, count: .unavailable(reason: "clear_not_counted"))
        }
    }

    @Test(arguments: ["set-pack-reply", "clear-pack-reply"])
    func memoryPackWrites(_ sample: String) async throws {
        try await checkWrite(Fixture.memory(sample), versionWhenOmitted: sample == "set-pack-reply" ? "1.0.0" : nil)
    }

    @Test func writeRefusalsKeepTheirExactCodesAndAreNotRetried() async throws {
        try await checkWrite(Fixture.phone("phone-refusals", "declined"), refused: "operator_declined")
        try await checkWrite(Fixture.phone("phone-refusals", "claimed-route"),
                             versionWhenOmitted: "1.0.0", refused: "caller_forbidden")
        try await checkWrite(Fixture.phone("phone-preview", "set-stale-version"), refused: "pin_conflict")
        try await checkWrite(Fixture.domain("domain-cancel"), refused: "operator_declined")
        try await checkWrite(Fixture.domain("domain-stale"), refused: "operator_approval_stale")
        try await checkWrite(Fixture.memory("set-pack-blocked-version"), refused: "version_tombstoned")
        try await checkWrite(Fixture.memory("set-pack-not-project-pack"), refused: "not_project_pack")
        try await checkWrite(Fixture.memory("set-pack-unknown-project"),
                             versionWhenOmitted: "1.0.0", refused: "project_unknown")
        try await checkWrite(Fixture.memory("set-pack-untrusted-publisher"), refused: "key_unknown")
    }

    @Test func aRefusedOrLostPreviewIsNotACountUnavailableResult() async throws {
        let fixture = try Fixture.memory("pack-change-preview-unknown-project")
        let pack = try Self.projectPack()
        let client = ReplayClient(reply: fixture.reply)
        let wire = Wire(management: client)
        do {
            _ = try await wire.preview(projectID: "absent", current: nil, proposed: pack)
            Issue.record("A refused preview was presented as a preview")
        } catch {
            #expect(error.managementCode == "project_unknown")
        }
        try await expectSent(fixture, through: client, tracked: false, versionWhenOmitted: "1.0.0")

        let lost = ReplayClient(reply: nil)
        await #expect(throws: ReplayClient.LostReply.self) {
            _ = try await Wire(management: lost).preview(projectID: Self.projectID, current: nil, proposed: pack)
        }
        #expect(await lost.frames.count == 1)
        #expect(await lost.trackedAttempts == 0)
    }
}

extension CatalogProjectWireTests {
    @Test func zeroIsCountedAndTheDefaultIsNeverAnExplicitChoice() throws {
        let current = try Self.projectPack()
        let request = Wire.PreviewRequest(projectID: Self.projectID, current: current, proposed: nil)
        var result: [String: Any] = [
            "project_id": Self.projectID, "current_pack": Self.packFields, "target_pack": NSNull(), "affected": 0,
        ]
        let fallback = try Wire.Package(name: "@example/default", version: "2.0.0")
        let chosen: [String: Any] = ["state": "chosen", "selected_by": "domain_default",
                                     "name": fallback.name, "version": fallback.version]
        result["default"] = chosen
        let preview = try request.checkedPreview(from: Self.body(result, method: request.method))
        #expect(preview.count == .affected(0))
        #expect(preview.chosenDefault?.package == fallback)
        #expect(preview.replacement == fallback)
        #expect(preview.proposed == nil)
        #expect(preview.current.explicitPack == current)

        result.removeValue(forKey: "affected")
        result["count_unavailable"] = ["reason": "clear_not_counted"]
        for state in ["unresolved", "conflict"] {
            result["default"] = chosen.merging(["state": state]) { _, new in new }
            let unavailable = try request.checkedPreview(from: Self.body(result, method: request.method))
            #expect(unavailable.count == .unavailable(reason: "clear_not_counted"))
            #expect(unavailable.defaultSelection?.state == state)
            #expect(unavailable.defaultSelection?.name == fallback.name)
            #expect(unavailable.defaultSelection?.version == fallback.version)
            #expect(unavailable.defaultSelection?.selectedBy == "domain_default")
            #expect(unavailable.replacement == nil)
        }
        for fields in [chosen.filter { $0.key != "version" }, chosen.merging(["selected_by": "unknown"]) { _, new in new }] {
            result["default"] = fields
            let body = try Self.body(result, method: request.method)
            let checked = try request.checkedPreview(from: body)
            #expect(checked.defaultSelection?.state == "chosen")
            #expect(checked.replacement == nil)
        }
    }

    @Test func previewRejectsMissingOrChangedIdentitiesAndMalformedCounts() throws {
        let pack = try Self.projectPack()
        let request = Wire.PreviewRequest(projectID: Self.projectID, current: nil, proposed: pack)
        let valid: [String: Any] = [
            "project_id": Self.projectID, "current_pack": NSNull(), "target_pack": Self.packFields, "affected": 3,
        ]
        let changes: [(String, Any?)] = [
            ("project_id", nil), ("project_id", "another-project"),
            ("current_pack", nil), ("current_pack", Self.packFields),
            ("target_pack", nil), ("target_pack", NSNull()),
            ("target_pack", ["name": pack.name]),
            ("target_pack", ["name": "@example/another", "version": pack.version]),
            ("target_pack", ["name": pack.name, "version": "0.9.0"]),
            ("affected", nil), ("affected", -1), ("affected", "3"), ("affected", true),
            ("count_unavailable", ["reason": "capability_absent"]),
        ]
        for (field, value) in changes {
            var changed = valid
            changed[field] = value
            let body = try Self.body(changed, method: request.method)
            #expect(throws: (any Error).self, "\(field): \(String(describing: value))") {
                try request.checkedPreview(from: body)
            }
        }
        let body = try Self.body(valid, method: request.method)
        #expect(throws: Wire.ReplyError.wrongTargetPack) {
            try Wire.PreviewRequest(projectID: Self.projectID, current: nil, proposed: nil).checkedPreview(from: body)
        }
    }

    @Test func sameProjectIDOnTwoClientsDoesNotMakeTheirAssignmentsInterchangeable() async throws {
        let first = try Self.projectPack()
        let second = try Wire.Package(name: first.name, version: "2.0.0")
        func reply(_ current: Wire.Package) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["result": [
                "project_id": Self.projectID, "current_pack": ["name": current.name, "version": current.version],
                "target_pack": Self.packFields, "affected": 0,
            ]])
        }
        let firstWire = try Wire(management: ReplayClient(reply: reply(first)))
        let secondReply = try reply(second)
        let secondClient = ReplayClient(replies: [secondReply, secondReply])
        let secondWire = Wire(management: secondClient)
        let firstPreview = try await firstWire.preview(projectID: Self.projectID, current: first, proposed: first)
        let secondPreview = try await secondWire.preview(projectID: Self.projectID, current: second, proposed: first)
        #expect(firstPreview.current.explicitPack == first)
        #expect(secondPreview.current.explicitPack == second)
        await #expect(throws: Wire.ReplyError.wrongCurrentPack) {
            _ = try await secondWire.preview(projectID: Self.projectID, current: first, proposed: first)
        }
        #expect(await secondClient.frames.count == 2)
        #expect(await secondClient.trackedAttempts == 0)
    }

    @Test func returningAfterClearPreviewsTheFormerExplicitPackRatherThanTheFallback() async throws {
        let clearPreview = try Fixture.phone("phone-preview", "preview-clear-fallback")
        let clearPack = try Fixture.phone("phone-pack", "clear-pack")
        let returnPreview = try Fixture.phone("phone-preview", "preview-version")
        let client = ReplayClient(replies: [clearPreview.reply, clearPack.reply, returnPreview.reply])
        let wire = Wire(management: client)
        let previous = try Self.projectPack()
        let followDefault = try await wire.preview(projectID: Self.projectID, current: previous, proposed: nil)
        #expect(followDefault.replacement?.name == "@cortexkit/memory-swe")
        let clear = try clearPack.write()
        let tracked = try await wire.confirm(clear, dispatchAllowed: { true })
        #expect(try clear.checkedReceipt(from: tracked.body).change == .clearPack)
        let review = try await wire.preview(projectID: Self.projectID, current: nil, proposed: previous)
        #expect(review.current.explicitPack == nil)
        #expect(review.proposed == previous)
        let frames = await client.frames
        #expect(frames.map(\.method) == [clearPreview.method, clearPack.method, returnPreview.method])
        let last = try #require(frames.last)
        let sent = try #require(JSONSerialization.jsonObject(with: last.params) as? NSDictionary)
        #expect(sent == returnPreview.request as NSDictionary)
        #expect(await client.trackedAttempts == 1)
    }

    @Test func receiptsRequireIdentityAndPreserveNoop() throws {
        let pack = try Self.projectPack()
        let write = Wire.Write(projectID: Self.projectID, change: .setPack(pack), requestKey: "decision")
        let valid: [String: Any] = ["project_id": Self.projectID, "state": "set", "pack": Self.packFields, "noop": true]
        let receipt = try write.checkedReceipt(from: Self.body(valid, method: write.method))
        #expect(receipt.noop)
        let changes: [(String, Any?)] = [
            ("project_id", nil), ("project_id", "other"), ("state", "unset"),
            ("pack", nil), ("pack", ["name": pack.name]),
            ("pack", ["name": pack.name, "version": "0.9.0"]),
            ("pack", ["name": "@example/other", "version": pack.version]),
            ("noop", nil), ("noop", "false"),
        ]
        for (key, value) in changes {
            var changed = valid
            changed[key] = value
            let body = try Self.body(changed, method: write.method)
            #expect(throws: (any Error).self, "\(key)") { try write.checkedReceipt(from: body) }
        }

        let unset = Wire.Write(projectID: Self.projectID, change: .setDomain(nil), requestKey: "unset-kind")
        let missingDomain = try Self.body(["project_id": Self.projectID, "noop": false], method: unset.method)
        #expect(throws: Wire.ReplyError.wrongReceipt) { try unset.checkedReceipt(from: missingDomain) }
        let wrongDomain = try Self.body(["project_id": Self.projectID, "domain": "@example/other", "noop": true], method: unset.method)
        #expect(throws: Wire.ReplyError.wrongReceipt) { try unset.checkedReceipt(from: wrongDomain) }
        let clear = Wire.Write(projectID: Self.projectID, change: .clearPack, requestKey: "clear")
        let stillSet = try Self.body(valid.merging(["state": "unset"]) { _, new in new }, method: clear.method)
        #expect(throws: Wire.ReplyError.wrongReceipt) { try clear.checkedReceipt(from: stillSet) }
    }

    @Test func dispatchVetoDoesNotExecuteAnyOfTheWrites() async throws {
        let pack = try Self.projectPack()
        for change in [Wire.Change.setDomain(nil), .setPack(pack), .clearPack] {
            let client = ReplayClient(reply: nil)
            let write = Wire.Write(projectID: Self.projectID, change: change, requestKey: "cancelled")
            do {
                _ = try await Wire(management: client).confirm(write, dispatchAllowed: { false })
                Issue.record("A vetoed write returned a tracked reply")
            } catch {
                let tracked = try #require(error as? ManagementTrackedCallError)
                #expect(tracked.effect == nil)
                #expect(tracked.underlying is UndispatchedCallError)
            }
            #expect(await client.trackedAttempts == 1)
            #expect(await client.frames.isEmpty)
        }
    }

    @Test func lostWriteReplyCanBeCheckedFromRetainedBytesWithoutDispatchingAgain() async throws {
        let fixture = try Fixture.phone("phone-preview", "set-previewed-version")
        let write = try fixture.write()
        let expected = try Self.projectPack()
        let client = ReplayClient(reply: nil, retained: fixture.reply)
        let wire = Wire(management: client)
        do {
            _ = try await wire.confirm(write, dispatchAllowed: { true })
            Issue.record("The lost write reply unexpectedly arrived")
        } catch {
            let tracked = try #require(error as? ManagementTrackedCallError)
            let effect = try #require(tracked.lostReplyEffect)
            let retained = try await client.settledOutcome(ofEffect: effect, method: write.method, timeout: .zero)
            let receipt = try write.checkedReceipt(from: retained)
            #expect(receipt.change == .setPack(expected))
            let different = Wire.Write(projectID: Self.projectID, change: .clearPack, requestKey: write.requestKey)
            #expect(throws: Wire.ReplyError.wrongReceipt) { try different.checkedReceipt(from: retained) }
        }
        try await expectSent(fixture, through: client, tracked: true)
    }
}

private extension CatalogProjectWireTests {
    static let packFields = ["name": "@example/project-memory", "version": "1.0.0"]

    static func projectPack() throws -> Wire.Package {
        try Wire.Package(name: "@example/project-memory", version: "1.0.0")
    }

    static func body(_ result: [String: Any], method: String) throws -> Data {
        try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: ["result": result]), method: method)
    }

    func checkPreview(_ fixture: Fixture, current: Wire.Package? = nil, proposed: Wire.Package? = nil,
                      count: Wire.Preview.Count, chosenDefault: Wire.Preview.ChosenDefault? = nil,
                      versionWhenOmitted: String? = nil) async throws {
        let client = ReplayClient(reply: fixture.reply)
        let preview = try await Wire(management: client).preview(projectID: Self.projectID, current: current, proposed: proposed)
        #expect(preview.current.projectID == Self.projectID)
        #expect(preview.current.explicitPack == current)
        #expect(preview.proposed == proposed)
        #expect(preview.chosenDefault == chosenDefault)
        #expect(preview.count == count)
        #expect(preview.replacement == (proposed ?? chosenDefault?.package))
        try await expectSent(fixture, through: client, tracked: false, versionWhenOmitted: versionWhenOmitted)
    }

    func checkWrite(_ fixture: Fixture, versionWhenOmitted: String? = nil, refused: String? = nil) async throws {
        let client = ReplayClient(reply: fixture.reply)
        let write = try fixture.write(versionWhenOmitted: versionWhenOmitted)
        let wire = Wire(management: client)
        if let refused {
            do {
                _ = try await wire.confirm(write, dispatchAllowed: { true })
                Issue.record("Decoded \(refused) as a successful write")
            } catch {
                let tracked = try #require(error as? ManagementTrackedCallError)
                #expect(tracked.underlying.managementCode == refused)
                #expect(tracked.lostReplyEffect == nil)
            }
        } else {
            let tracked = try await wire.confirm(write, dispatchAllowed: { true })
            #expect(tracked.effect == ReplayClient.effect)
            let receipt = try write.checkedReceipt(from: tracked.body)
            #expect(receipt.projectID == write.projectID)
            #expect(receipt.change == write.change)
            #expect(!receipt.noop)
        }
        try await expectSent(fixture, through: client, tracked: true, versionWhenOmitted: versionWhenOmitted)
    }

    func expectSent(_ fixture: Fixture, through client: ReplayClient, tracked: Bool,
                    versionWhenOmitted: String? = nil) async throws {
        let frames = await client.frames
        #expect(frames.count == 1)
        #expect(await client.trackedAttempts == (tracked ? 1 : 0))
        let frame = try #require(frames.first)
        #expect(frame.method == fixture.method)
        #expect(frame.module == "entorhinal")
        var expected = fixture.request
        if let versionWhenOmitted {
            // Some older recordings omitted the version; the phone pins it for preview and confirmation.
            #expect(expected["version"] == nil)
            expected["version"] = versionWhenOmitted
        }
        let sent = try #require(JSONSerialization.jsonObject(with: frame.params) as? NSDictionary)
        #expect(sent == expected as NSDictionary)
    }

    struct Fixture {
        let method: String
        let request: [String: Any]
        let reply: Data

        private init(_ record: [String: Any]) throws {
            let request = try #require(record["request"] as? [String: Any])
            method = try #require(record["method"] as? String ?? record["op"] as? String ?? request["method"] as? String)
            self.request = request["params"] as? [String: Any] ?? request
            reply = try JSONSerialization.data(withJSONObject: #require(record["reply"]))
        }

        static func phone(_ file: String, _ name: String) throws -> Self {
            try .init(record("project-pack-v1.3/\(file)", named: name))
        }

        static func memory(_ file: String) throws -> Self {
            try .init(record("memory-pack-v1.6/\(file)"))
        }

        static func domain(_ name: String) throws -> Self {
            try .init(record("projects-place-v1.13/domain-writes", named: name))
        }

        private static func record(_ file: String, named name: String? = nil) throws -> [String: Any] {
            let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
            let data = try Data(contentsOf: fixtures.appendingPathComponent("\(file).json"))
            let records = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            if let name { return try #require(records.first { $0["case"] as? String == name }) }
            try #require(records.count == 1)
            return try #require(records.first)
        }

        func write(versionWhenOmitted: String? = nil) throws -> Wire.Write {
            let projectID = try #require(request["project_id"] as? String)
            let requestKey = try #require(request["request_key"] as? String)
            let change: Wire.Change
            switch FedOperation(rawValue: method) {
            case .projectSetDomain:
                let domain = try #require(request["domain"])
                if domain is NSNull { change = .setDomain(nil) }
                else { change = .setDomain(try #require(domain as? String)) }
            case .projectSetPack:
                let name = try #require(request["name"] as? String)
                let version = try #require(request["version"] as? String ?? versionWhenOmitted)
                change = .setPack(try .init(name: name, version: version))
            case .projectClearPack:
                change = .clearPack
            default:
                throw ReplayClient.UnexpectedCall()
            }
            return Wire.Write(projectID: projectID, change: change, requestKey: requestKey)
        }
    }
}

private actor ReplayClient: ManagementClient {
    struct LostReply: Error {}
    struct UnexpectedCall: Error {}
    struct Frame: Sendable { let method: String; let module: String; let params: Data }

    static let effect = "fixture-effect"
    private var replies: [Data]
    let retained: Data?
    private(set) var frames: [Frame] = []
    private(set) var trackedAttempts = 0

    init(reply: Data?, retained: Data? = nil) {
        replies = reply.map { [$0] } ?? []
        self.retained = retained
    }

    init(replies: [Data]) {
        self.replies = replies
        retained = nil
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try execute(method: method, params: params)
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        trackedAttempts += 1
        guard let dispatchAllowed, dispatchAllowed() else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        do {
            let body = try execute(method: method, params: params)
            return .init(body: body, effect: Self.effect)
        } catch {
            throw ManagementTrackedCallError(effect: Self.effect, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        guard effect == Self.effect, let retained else { throw UnexpectedCall() }
        return try FedManagementClient.decodeReply(body: retained, method: method)
    }

    private func execute(method: String, params: [String: any Sendable]) throws -> Data {
        let module = FedManagementClient.moduleOverrides[method] ?? FedManagementClient.moduleID
        let params = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                        callerDirectory: "/unused", method: method).jsonData()
        frames.append(.init(method: method, module: module, params: params))
        guard !replies.isEmpty else { throw LostReply() }
        return try FedManagementClient.decodeReply(body: replies.removeFirst(), method: method)
    }
}
