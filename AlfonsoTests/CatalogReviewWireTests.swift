import Foundation
import SubcFed
import Testing
@testable import Alfonso

struct CatalogReviewWireTests {
    private typealias Inventory = CatalogReviewFixtureInventory

    private struct Recording: Decodable, Sendable {
        let name: String
        let request: String
        let reply: String
        let outcome: String

        private enum CodingKeys: String, CodingKey {
            case name = "case", request = "request_bytes", reply = "reply_bytes", outcome
        }

        var method: String {
            get throws { try #require(try CatalogReviewWireTests.object(Data(request.utf8))["method"] as? String) }
        }

        var params: [String: Any] {
            get throws { try #require(try CatalogReviewWireTests.object(Data(request.utf8))["params"] as? [String: Any]) }
        }

        var frame: Data { Data(reply.utf8) }

        func phoneRequest(restoreDigest: Bool = true) throws -> [String: FedJSONValue] {
            let decoder = JSONDecoder()
            var frame = try decoder.decode([String: FedJSONValue].self, from: Data(request.utf8))
            guard case let .object(served) = frame["params"] else { throw Unexpected.recording }
            var params = served.dictionary
            let operation = try FedOperation(rawValue: method)
            // Older captures omit the declaration or name fewer forms. Even when replaying
            // their replies, require the current phone to send all that it reads and match
            // every other parameter.
            if operation == .catalogReviewPrepare || operation == .catalogReviewGet {
                params["accepts"] = .array(["picks.packages", "picks.grant", "flow.growth_text"].map { .string($0) })
            }
            if restoreDigest, params["review_digest"] != nil {
                let encoded = try JSONEncoder().encode(params)
                params = try decoder.decode([String: FedJSONValue].self, from: CatalogReviewFixtureBody.restoringDigest(in: encoded))
            }
            frame["params"] = .object(FedJSONObject(params))
            return frame
        }

        func body() throws -> Data {
            try CatalogReviewFixtureBody.decode(frame, method: method)
        }

        func reviewBody() throws -> Data { try CatalogReviewFixtureBody.restoringDigest(in: body()) }

        func review() throws -> CatalogReview { try CatalogReview.decode(reviewBody()) }

        func refusal() throws -> CatalogReviewRefusal {
            do {
                _ = try body()
            } catch {
                return try #require(CatalogReviewRefusal(error))
            }
            Issue.record("Expected refusal in \(name)")
            throw Unexpected.recording
        }
    }

    private enum Unexpected: Error { case recording }

    private static func cases(in file: String) throws -> [Recording] {
        let data = try Data(contentsOf: Inventory.reviewDirectory.appendingPathComponent(file))
        return try JSONDecoder().decode([Recording].self, from: data)
    }

    private static func recording(_ file: String, _ name: String) throws -> Recording {
        try #require(try cases(in: file).first { $0.name == name })
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private struct RecordedComputer: ManagementClient {
        let recording: Recording

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            let body = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                           callerDirectory: "/unused", method: method).jsonData()
            let sent = try JSONSerialization.data(withJSONObject: ["method": method, "params": object(body)])
            let actual = try JSONDecoder().decode([String: FedJSONValue].self, from: sent)
            let expected = try recording.phoneRequest()
            try #require(actual == expected, "\(recording.name): \(actual)")
            return try CatalogReviewFixtureBody.restoringDigest(in: recording.body())
        }

        func callTracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            try #require(dispatchAllowed?() == true)
            return try await .init(body: call(method: method, params: params), effect: nil)
        }
    }

    private static func replayRead(_ recording: Recording) async throws -> CatalogReview {
        let client = CatalogReviewClient(management: RecordedComputer(recording: recording))
        return try await CatalogReview.decode(client.read(reviewRead(from: recording)))
    }

    /// The computer sends a service's own words only to an app that names them in `accepts`, for the same review.
    @Test func recordedWordsForNewAccessComeOnlyWhenTheyAreAccepted() async throws {
        let cases = try Self.cases(in: "flow-growth-text.json")
        #expect(cases.map(\.name) == ["prepare-with-growth-text", "get-without-growth-text"])
        var reviews: [CatalogReview] = []
        for recording in cases { reviews.append(try await Self.replayRead(recording)) }
        let growth = reviews.map { review in
            review.packages.compactMap { review.flowFact(of: $0.package)?.fields.update?.access }.flatMap(\.growth)
        }
        #expect(growth.map { $0.map(\.text) } == [["Calendar: List calendar events."], [nil]])
        #expect(growth[0].first?.line() == "Can use a new operation (Calendar: List calendar events)")
        #expect(reviews[0].identity.digest == reviews[1].identity.digest)
    }

    @Test func recordedSharedPicksReplayThroughThePhoneClient() async throws {
        let file = "plugin-picks-packages.json"
        let ada = "agent_0000000000000001", grace = "agent_0000000000000002"
        let cases: [(String, [Int], [String: [String]], [String: [String]], Int)] = [
            ("phone-three-new", [3], [:], ["alfonsos": [ada]], 7),
            ("phone-two-updates", [2], ["alfonsos": [grace]], ["alfonsos": [ada]], 8),
            ("phone-shared-and-single", [2, 1], ["alfonsos-2": [ada, grace]], ["alfonsos": [ada], "alfonsos-2": [grace]], 8),
            ("phone-three-new-split", [1, 1, 1], [:], ["alfonsos": [ada], "alfonsos-2": [grace], "alfonsos-3": [ada]], 7),
        ]
        for (name, counts, opening, votes, generation) in cases {
            let prepare = try Self.recording(file, "\(name)-prepare")
            let review = try await Self.replayRead(prepare)
            #expect(review.picks.map { $0.packages.count } == counts, "\(name)")
            #expect(review.openingSelections == opening, "\(name)")
            let plugins = review.packages.filter { $0.kind == .plugin }
            #expect(plugins.map(\.package) == review.picks.flatMap(\.packages), "\(name)")
            for plugin in plugins { #expect(review.picks(for: plugin.package).count == 1, "\(plugin.package.name)") }
            #expect(try await Self.replayRead(Self.recording(file, "\(name)-get")) == review)

            if name != "phone-three-new-split" {
                let refusal = try Self.recording(file, "\(name)-get-without-accepts")
                let error = try await #require(throws: ManagementCallError.self) { try await Self.replayRead(refusal) }
                let failure = try #require(CatalogReviewRefusal(error))
                #expect(failure.kind == .requiresNewerApp)
                #expect(failure.explanation(on: "Studio") == "Update Alfonso on this phone to see this review.")
            }

            let change = try #require((try prepare.params["change"] as? [String: [String: String]])?.keys.first)
            let version = review.subject.package.version, package = review.subject.package.name
            let target = CatalogReview.DirectTarget(
                change: change == "add" ? .add(name: package, version: version) : .update(name: package, version: version),
                kind: .skill, installedVersion: change == "add" ? nil : "1.0.0")
            let decision = try review.decision(for: target, selections: votes, nowMilliseconds: 100)
            let apply = try Self.recording(file, "\(name)-apply")
            let client = CatalogReviewClient(management: RecordedComputer(recording: apply))
            let receipt = try await client.apply(decision, requestKey: name, dispatchAllowed: { true })
            #expect(CatalogReviewOutcome.receipt(receipt.body) == .applied(generation: generation))
        }
    }

    @Test func recordedRemovalUpdatesReplayThroughThePhoneClient() async throws {
        let file = "update-removed-and-github.json"
        for (name, removed) in [("phone-update-removes-package", "@example/flow-remind-at"),
                                ("phone-update-removes-github-skill", "github:cortexkit/skills#release-notes")] {
            let review = try await Self.replayRead(Self.recording(file, name))
            #expect(review.packages.filter { $0.status == .removed }.map(\.package.name) == [removed])
        }
        // The phone does not prepare a direct GitHub update; it can read the reply.
        let github = try Self.recording(file, "phone-update-moves-github-skill").review()
        let target = CatalogReview.DirectTarget(change: .update(name: github.subject.package.name, version: github.subject.package.version),
                                               kind: .skill, installedVersion: "0123456789abcdef0123456789abcdef01234567")
        #expect(throws: CatalogReview.ShapeError.wrongBinding) {
            try github.decision(for: target, selections: [:], nowMilliseconds: 100)
        }
    }

    @Test func sharedPicksRefuseInvalidOwnersShapesAndKeys() throws {
        typealias Object = [String: Any]
        let reply = try Self.recording("plugin-picks-packages.json", "phone-shared-and-single-prepare").reviewBody()
        let original = try Self.object(reply)
        let picks = try #require(original["picks"] as? Object)
        let sections = try #require(picks["sections"] as? [Object])
        let owners = try #require(sections.first?["packages"] as? [Object])
        let first = try #require(owners.first), last = try #require(owners.last)
        func check(_ edit: (inout Object) -> Void, _ name: String, _ path: String = "picks.sections.packages") throws {
            var changed = sections
            edit(&changed[0])
            var body = original
            body["picks"] = ["sections": changed]
            let data = try JSONSerialization.data(withJSONObject: body)
            #expect(throws: CatalogReview.ShapeError.invalid(path), "\(name)") { try CatalogReview.decode(data) }
        }
        #expect(try CatalogReview.decode(reply).picks.count == 2)
        try check({ $0["package"] = first["package"]; $0["version"] = first["version"] }, "both owner forms")
        try check({ $0["packages"] = nil }, "no owner form", "picks.sections.package")
        try check({ $0["packages"] = [first] }, "one owner in a list")
        try check({ $0["packages"] = (1...17).map { ["package": String(format: "@example/plugin-%02d", $0), "version": "1.0.0"] } }, "17 owners")
        try check({ $0["packages"] = [first, ["package": "@example/plugin-unknown", "version": "1.0.0"]] }, "unreviewed plugin", "picks.sections")
        try check({ $0["packages"] = [first, ["package": "@example/plugin-beta", "version": "1.0.1"]] }, "wrong version", "picks.sections")
        try check({ $0["packages"] = [first, first] }, "duplicate owner")
        try check({ $0["packages"] = [last, first] }, "not sorted")
        for key in ["alfonsos-1", "alfonsos-02", "alfonsos-+2"] {
            try check({ $0["key"] = key }, "invalid key: \(key)", "picks.sections.options")
        }
        try check({ $0["key"] = "alfonsos-2" }, "duplicate key", "picks.sections")
    }

    @Test func historicalFlowUpdatePreparesMatchTheRecordedInventory() throws {
        let files = try FileManager.default.contentsOfDirectory(at: Inventory.reviewDirectory, includingPropertiesForKeys: nil)
        var updates: [HistoricalFlowUpdateCase] = []
        for file in files where file.pathExtension == "json" {
            for entry in try Self.cases(in: file.lastPathComponent) where try entry.method == "catalog.review_prepare" {
                let change = try entry.params["change"] as? [String: Any]
                guard let update = change?["update"] as? [String: Any],
                      update["name"] as? String == HistoricalFlowUpdateCase.package else { continue }
                let id = HistoricalFlowUpdateCase(file: file.lastPathComponent, name: entry.name)
                #expect(entry.outcome == "response", "\(id)")
                updates.append(id)
            }
        }
        #expect(updates.count == 10)
        #expect(Set(updates) == Set(HistoricalFlowUpdateCase.all))
    }

    @Test func recordedRequestsMatchProductionBuilders() throws {
        let entries = Inventory.entries.filter {
            ($0.classification == .encoderReproducible || $0.classification == .desktopApplyParameters)
                && $0.owner != .sharedPicks && $0.owner != .updateRemovals
        }
        try #require(entries.filter { $0.classification == .encoderReproducible }.count == 155)
        try #require(entries.filter { $0.classification == .desktopApplyParameters }.count == 13)
        for (file, cases) in Dictionary(grouping: entries, by: \.id.file) {
            let recordings = try Self.cases(in: file)
            for entry in cases {
                let recording = try #require(recordings.first { $0.name == entry.id.name })
                let desktop = entry.classification == .desktopApplyParameters
                let (method, params) = try Self.buildRequest(from: recording, desktopApply: desktop)
                let body = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                               callerDirectory: "/unused", method: method).jsonData()
                let sent = try JSONSerialization.data(withJSONObject: ["method": method, "params": Self.object(body)])
                let decoder = JSONDecoder()
                var expected = try recording.phoneRequest(restoreDigest: false)
                if desktop {
                    #expect(expected["method"] == .string("catalog.review_apply"))
                    #expect(method == "catalog.review_apply_checked")
                    expected["method"] = .string(method)
                }
                let actual = try decoder.decode([String: FedJSONValue].self, from: sent)
                #expect(actual == expected, "\(entry.id)")
                #expect(FedManagementClient.moduleOverrides[method] == "entorhinal", "\(entry.id)")
                #expect(params["confirm"] == nil, "\(entry.id)")
            }
        }
    }

    @Test func incompleteReviewDecodes() throws {
        let cases = Inventory.entries.filter { $0.owner == .incompleteReviews }
        let codes = [
            "prepare-capability-missing": ["capability_missing"],
            "prepare-consumer-unavailable": ["consumer_unavailable"],
            "prepare-catalog-unavailable": Array(repeating: "consumer_unavailable", count: 3),
            "prepare-without-flow-consumer": ["no_consumer"],
        ]
        try #require(cases.count == 5)
        for entry in cases {
            let recording = try Self.recording(entry.id.file, entry.id.name)
            if entry.classification == .reviewBody {
                let review = try recording.review()
                #expect(!review.complete)
                #expect(review.incomplete.map(\.code) == codes[recording.name])
            } else {
                let refusal = try recording.refusal()
                #expect(refusal.kind == .incomplete)
                #expect(refusal.incompleteChecks.map(\.code) == ["capability_missing"])
                #expect(refusal.incompleteChecks.map(\.moduleID) == ["basal"])
            }
        }
    }

    @Test func completeReviewCannotCarryAnIncompleteList() throws {
        var body = try Self.object(Self.recording("states.json", "prepare-without-flow-consumer").reviewBody())
        body["complete"] = true
        #expect(throws: CatalogReview.ShapeError.invalid("review.incomplete")) {
            try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
        }
    }

    @Test func picksNoteFollowsTheSectionLabelRules() throws {
        var body = try Self.object(Self.recording("plugin-update-picks-note.json", "phone-plugin-update-picks-note-prepare").reviewBody())
        let review = try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
        #expect(review.picks.first?.note == "Fonsos that already use it keep their access.")
        var picks = try #require(body["picks"] as? [String: Any])
        var sections = try #require(picks["sections"] as? [[String: Any]])
        for invalid: Any in [" \n", NSNull(), 5] {
            sections[0]["note"] = invalid
            picks["sections"] = sections
            body["picks"] = picks
            #expect(throws: CatalogReview.ShapeError.invalid("picks.sections.note")) {
                try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
            }
        }
    }

    @Test func aWrongPreselectionMakesTheReviewUnreadable() throws {
        var body = try Self.object(Self.recording("plugin-update-picks-note.json", "phone-plugin-update-picks-note-prepare").reviewBody())
        var picks = try #require(body["picks"] as? [String: Any])
        var sections = try #require(picks["sections"] as? [[String: Any]])
        func review(_ preselected: Any) throws -> CatalogReview {
            sections[0]["preselected"] = preselected
            picks["sections"] = sections
            body["picks"] = picks
            return try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
        }
        #expect(try CatalogReview.decode(JSONSerialization.data(withJSONObject: body)).openingSelections.isEmpty)
        #expect(try review(["agent_0000000000000001"]).openingSelections == ["alfonsos": ["agent_0000000000000001"]])
        #expect(try review([String]()).openingSelections.isEmpty)
        for invalid: Any in [["agent_unknown"], ["agent_0000000000000001", "agent_0000000000000001"], "agent_0000000000000001", NSNull()] {
            #expect(throws: CatalogReview.ShapeError.invalid("picks.sections.preselected")) { try review(invalid) }
        }
    }

    @Test func recordedPreselectionsOpenTicked() throws {
        let ticked = ["one_of_three": ["agent_0000000000000002"], "not_accepted": [],
                      "all_three": ["agent_0000000000000002", "agent_0000000000000001", "agent_0000000000000003"]]
        for (name, expected) in ticked {
            for read in ["prepare", "get"] {
                let review = try Self.recording("plugin-update-picks-preselected.json", "phone-plugin-update-picks-preselected-\(name)-\(read)").review()
                #expect((review.openingSelections["alfonsos"] ?? []) == expected, "\(name) \(read)")
                #expect(review.picks.first?.options.count == 3, "\(name) \(read)")
            }
        }
    }

    @Test func recordedPicksNoteStandInsDecode() throws {
        let cases = Inventory.entries.filter { $0.owner == .picksNoteStandIns }
        try #require(cases.count == 2)
        for entry in cases {
            let recording = try Self.recording(entry.id.file, entry.id.name)
            let reply = try Self.object(recording.body())
            switch try recording.method {
            case "catalog.card_status":
                #expect(reply["state"] as? String == "approved")
                let selections = try #require(reply["selections"] as? [String: [String: [String]]])
                #expect(selections["plexus"]?["alfonsos"] == ["agent_0000000000000001"])
            case "catalog_consumer.check":
                #expect(reply["ok"] as? Bool == true)
                let picks = try #require(reply["cardPicks"] as? [String: Any])
                let sections = try #require(picks["sections"] as? [[String: Any]])
                #expect(sections.first?["note"] as? String == "Fonsos that already use it keep their access.")
            default: Issue.record("Unexpected stand-in operation in \(entry.id)")
            }
        }
    }

    private static func reviewRead(from recording: Recording) throws -> CatalogReviewRequest.Read {
        let params = try recording.params
        switch try FedOperation(rawValue: recording.method) {
        case .catalogReviewPrepare:
            let raw = try #require(params["change"] as? [String: [String: String]])
            let kind = try #require(raw.keys.first)
            let name = try #require(raw[kind]?["name"])
            let version = try #require(raw[kind]?["version"])
            let change: CatalogReviewRequest.Change
            switch kind {
            case "add": change = .add(name: name, version: version)
            case "update": change = .update(name: name, version: version)
            case "approve_here": change = .approveHere(name: name, version: version)
            default: throw Unexpected.recording
            }
            return CatalogReviewRequest.prepare(change, replacing: params["replaces"] as? String)
        case .catalogReviewGet:
            return try CatalogReviewRequest.get(#require(params["review_id"] as? String))
        default: throw Unexpected.recording
        }
    }

    private static func buildRequest(from recording: Recording, desktopApply: Bool = false) throws -> (String, [String: any Sendable]) {
        let params = try recording.params
        func string(_ key: String) throws -> String { try #require(params[key] as? String) }
        let request: CatalogReviewRequest.Read
        let method = try recording.method
        if desktopApply { try #require(method == "catalog.review_apply") }
        switch desktopApply ? .catalogReviewApplyChecked : FedOperation(rawValue: method) {
        case .catalogReviewPrepare, .catalogReviewGet:
            request = try reviewRead(from: recording)
        case .catalogReviewSource:
            let offset = try #require(params["offset"] as? Int)
            request = try CatalogReviewRequest.source(reviewID: string("review_id"), sourceRef: string("source_ref"), offset: offset)
        case .catalogReviewCompare:
            request = try CatalogReviewRequest.compare(reviewID: string("review_id"), package: string("package"))
        case .catalogReviewStatus:
            if let key = params["request_key"] as? String {
                request = CatalogReviewRequest.status(.requestKey(key))
            } else {
                request = try CatalogReviewRequest.status(.reviewID(string("review_id")))
            }
        case .catalogReviewApplyChecked:
            let key = try string("request_key")
            var generated = 0
            let apply = try CatalogReviewRequest.Apply(reviewID: string("review_id"), digest: string("review_digest"),
                                                        selections: (params["selections"] as? [String: [String]]) ?? [:]) {
                generated += 1
                return key
            }
            #expect(generated == 1)
            return (apply.method, apply.params)
        case .catalogInstalled:
            return CatalogComputerReader.installedRequest()
        default:
            Issue.record("No Catalog encoder for \(recording.name)")
            throw Unexpected.recording
        }
        return (request.method, request.params)
    }

    @Test func disallowedRecordedOperationsAreNotExposed() throws {
        let entries = Inventory.entries.filter { $0.owner == .disallowedOperations }
        try #require(entries.count == 15)
        var removalReviews: Set<String> = []
        var removalApplies: Set<String> = []
        var multiUpdateReviews: Set<String> = []
        var multiUpdateApplies: Set<String> = []
        for entry in entries {
            let recording = try Self.recording(entry.id.file, entry.id.name)
            let method = try recording.method
            switch entry.id.name {
            case "create-wrong-requester", "old-client-after-cutover":
                #expect(method == "agent.create")
                #expect(FedOperation(rawValue: method) == nil)
                let refusal = try recording.refusal()
                #expect(refusal.kind == (entry.id.file == "old-client.json" ? .reviewRequired : .invalidRequest))
            case "hire-prepare", "hire-prepare-workspace", "create-with-review", "create-workspace-head-with-review":
                #expect(method == (entry.id.name.hasPrefix("hire-prepare") ? "catalog.hire_prepare" : "agent.create"))
                #expect(FedOperation(rawValue: method) == nil)
                #expect(recording.outcome == "response")
            case "prepare-remove-retained-root", "prepare-remove-last-root":
                #expect(method == FedOperation.catalogReviewPrepare.rawValue)
                let body = try recording.reviewBody()
                #expect(throws: CatalogReview.ShapeError.unsupportedChange) { try CatalogReview.decode(body) }
                let id = try #require(try Self.object(body)["review_id"] as? String)
                removalReviews.insert(id)
            case "apply-remove-retained-root", "apply-remove-last-root":
                #expect(method == "catalog.review_apply")
                #expect(FedOperation(rawValue: method) == nil)
                let id = try #require(try recording.params["review_id"] as? String)
                removalApplies.insert(id)
                #expect(recording.outcome == "response")
            case "prepare", "get":
                // One review over several packages: the phone's change has a
                // single name and version, so it refuses this review's shape.
                let isDirect = entry.id.file == "multi-update-direct.json"
                #expect(isDirect || entry.id.file == "multi-update-flows.json")
                let body = try recording.reviewBody()
                #expect(throws: CatalogReview.ShapeError.invalid("change.update")) { try CatalogReview.decode(body) }
                let review = try Self.object(body)
                let change = try #require(review["change"] as? [String: Any])
                #expect((change["update"] as? [Any])?.count == (isDirect ? 4 : 2))
                if entry.id.name == "get" {
                    #expect(method == FedOperation.catalogReviewGet.rawValue)
                } else {
                    #expect(method == FedOperation.catalogReviewPrepare.rawValue)
                    let requested = try #require(try recording.params["change"] as? [String: Any])
                    #expect(NSDictionary(dictionary: requested) == NSDictionary(dictionary: change))
                }
                if isDirect { multiUpdateReviews.insert(try #require(review["review_id"] as? String)) }
            case "apply", "apply-replay":
                #expect(entry.id.file == "multi-update-direct.json")
                #expect(method == "catalog.review_apply")
                #expect(FedOperation(rawValue: method) == nil)
                let id = try #require(try recording.params["review_id"] as? String)
                multiUpdateApplies.insert(id)
                #expect(recording.outcome == "response")
            default: Issue.record("Unexpected disallowed recording: \(entry.id)")
            }
        }
        try #require(removalReviews.count == 2)
        #expect(removalApplies == removalReviews)
        try #require(multiUpdateReviews.count == 1)
        #expect(multiUpdateApplies == multiUpdateReviews)
    }
}

extension CatalogReviewWireTests {
    @Test func recordedApprovalsBindOnlyTheMarkedReleases() throws {
        let file = "approve-here.json"
        let dependency = "@example/flow-board-tidy"
        let roots = ["@example/persona-cto", "@example/persona-second-root"]
        let entries = Inventory.entries.filter { $0.owner == .pairedApprovals }
        try #require(entries.count == 24)
        for entry in entries {
            let recording = try Self.recording(file, entry.id.name)
            let method = try recording.method
            switch entry.id.name {
            case "unpaired-prepare", "unpaired-apply":
                #expect(method == (entry.id.name.hasSuffix("prepare") ? "catalog.review_prepare" : "catalog.review_apply"))
                let refusal = try recording.refusal()
                #expect(refusal.code == "caller_forbidden")
                let same = entry.id.name == "unpaired-prepare" ? "phone-prepare" : "phone-legacy-apply-refused"
                #expect(try recording.request == Self.recording(file, same).request)
            case "phone-legacy-apply-refused":
                #expect(method == "catalog.review_apply")
                #expect(try recording.refusal().code == "use_review_apply_checked")
                #expect(try recording.params as? [String: String] == Self.recording(file, "phone-apply").params as? [String: String])
            case "already-approved", "first-party", "not-selected":
                #expect(method == "catalog.review_prepare")
                #expect(try recording.refusal().code == "approval_not_needed")
            case "selection-changed-during-prompt", "phone-apply-after-release-change":
                #expect(method == (entry.id.name == "phone-apply-after-release-change" ? "catalog.review_apply_checked" : "catalog.review_apply"))
                let refusal = try recording.refusal()
                #expect(refusal.kind == .changed)
                #expect(refusal.detail == .object(["name": .string("@example/hello-skill"), "version": .string("1.0.0")]))
                let prepare = entry.id.name == "selection-changed-during-prompt"
                    ? "prepare-before-selection-change" : "phone-prepare-before-release-change"
                try Self.expectApprovalApply(recording, bindsTo: prepare)
            case "phone-prepare", "prepare-second-approved-root", "prepare-before-selection-change", "remote-desktop-prepare",
                 "prepare-dependency-only", "phone-prepare-before-release-change", "phone-prepare-on-target":
                #expect(method == "catalog.review_prepare")
                let review = try recording.review()
                let fields = try Self.object(recording.body())
                let changes = try #require(fields["change"] as? [String: [String: String]])
                #expect(try recording.params["change"] as? [String: [String: String]] == changes)
                let target = switch entry.id.name {
                case "phone-prepare": roots[0]
                case "prepare-second-approved-root": roots[1]
                case "prepare-dependency-only": dependency
                default: "@example/hello-skill"
                }
                #expect(changes == ["approve_here": ["name": target, "version": "1.0.0"]])
                let rows = try #require(fields["packages"] as? [[String: Any]])
                let needsApproval = rows.filter { $0["approval_here"] as? String == "needed" }
                let expectedPackage = target == "@example/hello-skill" ? target : dependency
                #expect(review.packages.filter(\.needsApprovalHere).map(\.package.name) == [expectedPackage])
                let change = CatalogReviewRequest.Change.approveHere(name: target, version: "1.0.0")
                let prepared = CatalogReviewRequest.prepare(change)
                #expect(prepared.method == method)
                #expect(prepared.params["change"] as? [String: [String: String]] == changes)
                #expect(prepared.params["review"] as? String == "v2")
                #expect(prepared.params["accepts"] as? [String] == ["picks.packages", "picks.grant", "flow.growth_text"])
                #expect(Set(prepared.params.keys) == ["accepts", "change", "review"])
                let binding = CatalogReview.DirectTarget(change: change, kind: review.subject.kind, installedVersion: "1.0.0")
                let decision = try review.decision(for: binding, selections: [:], nowMilliseconds: 1)
                let apply = decision.applyRequest(makeRequestKey: { "only-this-request" })
                #expect(Set(apply.params.keys) == ["review_id", "review_digest", "request_key"])
                #expect(apply.params["review_id"] as? String == review.identity.id)
                #expect(apply.params["review_digest"] as? String == review.identity.digest)
                #expect(apply.params["request_key"] as? String == "only-this-request")
                for version in [nil, "2.0.0"] as [String?] {
                    let stale = CatalogReview.DirectTarget(change: change, kind: binding.kind, installedVersion: version)
                    #expect(throws: CatalogReview.ShapeError.wrongBinding) {
                        try review.decision(for: stale, selections: [:], nowMilliseconds: 1)
                    }
                }
                #expect(needsApproval.compactMap { $0["name"] as? String } == [expectedPackage])
                if expectedPackage == dependency {
                    #expect(needsApproval.first?["parents"] as? [String] == roots)
                }
                if target == dependency {
                    #expect(rows.count == 1)
                    #expect(rows.first?["status"] as? String == "present")
                }
            case "phone-apply", "remote-desktop-apply", "apply-retry", "apply-dependency-only", "target-apply-reply-lost":
                let fromPhone = entry.id.name == "phone-apply" || entry.id.name == "target-apply-reply-lost"
                #expect(method == (fromPhone ? "catalog.review_apply_checked" : "catalog.review_apply"))
                let (prepare, generation) = switch entry.id.name {
                case "apply-dependency-only": ("prepare-dependency-only", 8)
                case "remote-desktop-apply": ("remote-desktop-prepare", 10)
                case "target-apply-reply-lost": ("phone-prepare-on-target", 7)
                default: ("phone-prepare", 10)
                }
                try Self.expectApprovalApply(recording, bindsTo: prepare)
                #expect(try CatalogReviewOutcome.receipt(recording.body()) == .applied(generation: generation))
                if entry.id.name == "apply-retry" {
                    let original = try Self.recording(file, "phone-apply")
                    #expect(try recording.params as? [String: String] == original.params as? [String: String])
                    #expect(try recording.request == Self.recording(file, "phone-legacy-apply-refused").request)
                    #expect(recording.reply == original.reply)
                }
            case "phone-check-lost-apply":
                #expect(method == "catalog.review_status")
                let lost = try Self.recording(file, "target-apply-reply-lost")
                let key = try #require(try lost.params["request_key"] as? String)
                #expect(try recording.params as? [String: String] == ["request_key": key])
                #expect(try CatalogReviewOutcome.status(recording.body()) == .applied(generation: 7))
            case "other-computer-already-approved", "target-computer-still-needs-approval", "target-computer-now-approved":
                #expect(method == "catalog.installed")
                let list = try CatalogInstalledAnswer.decode(recording.body())
                try #require(list.isComplete && list.versions.count == 1)
                let skill = try #require(list.versions.first)
                #expect(skill.name == "@example/hello-skill" && skill.version == "1.0.0")
                #expect(skill.approvalHere == (entry.id.name == "target-computer-still-needs-approval" ? "needed" : nil))
            default: Issue.record("Unhandled paired approval case: \(entry.id)")
            }
        }

        for name in ["second-root-after-shared-approval", "inventory-after-dependency-only-approval"] {
            let inventory = try CatalogInstalledAnswer.decode(Self.recording(file, name).body())
            #expect(inventory.isComplete)
            let closure = inventory.versions.filter { ([dependency] + roots).contains($0.name) }
            #expect(closure.map(\.name).sorted() == ([dependency] + roots).sorted())
            #expect(closure.allSatisfy { $0.version == "1.0.0" && $0.approvalHere == nil })
            let stillUnapproved = inventory.versions.filter { $0.approvalHere == "needed" }.map(\.name)
            #expect(stillUnapproved == (name == "second-root-after-shared-approval" ? ["@example/hello-skill"] : []))
        }
    }

    @Test func approvalCannotInstallChangePicksOrOmitTheFlowReview() throws {
        let recording = try Self.recording("approve-here.json", "prepare-dependency-only")
        let body = try Self.object(recording.reviewBody())
        let review = try recording.review()
        let flow = "@example/flow-board-tidy"
        let add = CatalogReview.DirectTarget(change: .add(name: flow, version: "1.0.0"), kind: .flow, installedVersion: nil)
        #expect(throws: CatalogReview.ShapeError.wrongBinding) {
            try review.decision(for: add, selections: [:], nowMilliseconds: 1)
        }
        try Self.reject(body, path: ["packages", "0", "approval_here"], value: nil)
        try Self.reject(body, path: ["packages", "0", "approval_here"], value: "future")
        try Self.reject(body, path: ["packages", "0", "status"], value: "added")
        try Self.reject(body, path: ["needs"], value: [])
        try Self.reject(body, path: ["picks"], value: ["sections": []])
        try Self.reject(body, path: ["sections", "0", "facts", "0", "status"], value: "added")
        var noFlow = body
        noFlow["sections"] = []
        noFlow["sources"] = []
        #expect(throws: CatalogReview.ShapeError.invalid("sections.packages")) {
            try CatalogReview.decode(JSONSerialization.data(withJSONObject: noFlow))
        }
        let install = try Self.recording("sections.json", "phone-install-with-picks")
        try Self.reject(Self.object(install.reviewBody()), path: ["packages", "0", "approval_here"], value: "needed")
    }

    private static func expectApprovalApply(_ apply: Recording, bindsTo prepare: String) throws {
        let body = try object(recording("approve-here.json", prepare).body())
        let params = try apply.params
        #expect(params["review_id"] as? String == body["review_id"] as? String)
        #expect(params["review_digest"] as? String == body["review_digest"] as? String)
    }

    @Test func onlyCheckedPhoneAppliesCanCommit() throws {
        let file = "phone-checked.json"
        let rows = try Self.cases(in: file)
        let owned = Inventory.entries.filter { $0.owner == .checkedPhone }.map(\.id.name)
        try #require(rows.count == 18 && Set(rows.map(\.name)) == Set(owned))
        let checked = "catalog.review_apply_checked"
        let unchecked = "catalog.review_apply"
        #expect(FedOperation(rawValue: unchecked) == nil)
        func row(_ name: String) throws -> Recording { try #require(rows.first { $0.name == name }) }
        func params(_ record: Recording) throws -> [String: String] {
            try #require(try record.params as? [String: String])
        }
        let install = try row("phone-install").review()
        let name = install.subject.package.name
        let kind = install.subject.kind
        try #require(name == "@example/hello-skill" && kind == .skill)
        let cases: [(String, CatalogReviewRequest.Change, String?, Int)] = [
            ("phone-install", .add(name: name, version: "1.0.0"), nil, 7),
            ("phone-update", .update(name: name, version: "2.0.0"), "1.0.0", 8),
            ("phone-approve-here", .approveHere(name: name, version: "2.0.0"), "2.0.0", 8),
        ]
        for (prefix, change, installed, generation) in cases {
            let prepare = try row(prefix)
            let review = try prepare.review()
            let target = CatalogReview.DirectTarget(change: change, kind: kind, installedVersion: installed)
            let decision = try review.decision(for: target, selections: [:], nowMilliseconds: 1)
            let apply = try row(prefix + "-apply")
            let original = try Self.recordedResult(prepare)
            let request = try params(apply)
            let key = try #require(request["request_key"])
            let sent = decision.applyRequest(makeRequestKey: { key })
            #expect(try apply.method == checked)
            #expect(sent.method == checked)
            #expect(request["review_digest"] == original["review_digest"] as? String)
            #expect(sent.params as? [String: String] == ["review_id": review.identity.id,
                "review_digest": review.identity.digest, "request_key": key])
            #expect(request["review_id"] == review.identity.id)
            #expect(try CatalogReviewOutcome.receipt(apply.body()) == .applied(generation: generation))
            let refused = try row(prefix + "-legacy-apply-refused")
            #expect(try refused.method == unchecked)
            #expect(try params(refused) == request)
            #expect(try refused.refusal().code == "use_review_apply_checked")
        }

        let removal = try row("phone-prepare-remove")
        let body = try removal.reviewBody()
        #expect(throws: CatalogReview.ShapeError.unsupportedChange) { try CatalogReview.decode(body) }
        let first = try row("phone-apply-remove-refused")
        let second = try row("phone-checked-refuses-remove")
        #expect(try first.method == unchecked)
        #expect(try second.method == checked)
        #expect(try first.refusal().code == "use_review_apply_checked")
        let failure = try second.refusal()
        #expect(failure.code == "invalid_params" && failure.detail == .object(["field": .string("review_id")]))
        let blocked = try params(first)
        #expect(try params(second) == blocked)
        #expect(try blocked["review_id"] == Self.recordedResult(removal)["review_id"] as? String)
        // Both refusals precede the update, which can still use this key.
        let update = try params(row("phone-update-apply"))
        #expect(blocked["request_key"] == update["request_key"])
        #expect(blocked["review_id"] != update["review_id"])

        let accepted = try row("phone-approve-here-apply")
        let replay = try row("phone-approve-here-replay")
        #expect(replay.request == accepted.request && replay.reply == accepted.reply)
        let previous = try row("phone-approve-here-legacy-apply-refused")
        let denied = try row("phone-legacy-replay-refused")
        #expect(denied.request == previous.request)
        #expect(try denied.refusal().code == "use_review_apply_checked")
        for (purged, original) in [("phone-legacy-purged-review", previous), ("phone-checked-purged-review", accepted)] {
            let missing = try row(purged)
            #expect(missing.request == original.request)
            #expect(try missing.refusal().code == "review_unknown")
        }
        let key = try #require(try params(accepted)["request_key"])
        for name in ["phone-approve-here-status", "phone-purged-review-status"] {
            let status = try row(name)
            #expect(try status.method == "catalog.review_status")
            #expect(try params(status) == ["request_key": key])
            #expect(try CatalogReviewOutcome.status(status.body()) == .applied(generation: 8))
        }
    }

    @Test func recordedPersonHireOperationsStayOnTheRelay() throws {
        let entries = Inventory.entries.filter { $0.owner == .relayedHires }
        try #require(entries.count == 10)
        let requester = ["agent_id": "agent_5f00000000000009"]
        for entry in entries {
            let recording = try Self.recording(entry.id.file, entry.id.name)
            let method = try recording.method
            #expect(FedOperation(rawValue: method) == nil)
            let params = try recording.params
            let workspace = entry.id.file == "hire-person-workspace.json"
            #expect(params["workspace_id"] as? String == (workspace ? "W" : nil))
            if entry.id.name.hasPrefix("prepare-") {
                #expect(method == "catalog.hire_prepare")
                #expect(params["review"] as? String == "v2")
                #expect(params["requested_by"] as? [String: String] == (entry.id.name == "prepare-proposed" ? requester : nil))
                let review = try Self.recordedResult(recording)
                #expect(review["state"] as? String == "review")
                #expect(review["requested_by"] as? [String: String] == params["requested_by"] as? [String: String])
                let picks = review["picks"] as? [String: Any]
                #expect((picks?["sections"] as? [[String: Any]] ?? []).count == (entry.id.name == "prepare-person-with-picks" ? 2 : 0))
                continue
            }
            #expect(method == "agent.create")
            #expect(params["role"] as? String == (workspace ? "workspace_head" : "hiree"))
            let install = try #require(params["install"] as? [String: Any])
            let hasRequester = entry.id.name == "add-requester"
            let hasPicks = entry.id.name.hasSuffix("with-picks")
            var installKeys: Set<String> = ["review_id", "review_digest"]
            if hasRequester { installKeys.insert("requested_by") }
            if hasPicks { installKeys.insert("selections") }
            #expect(Set(install.keys) == installKeys)
            #expect(install["requested_by"] as? [String: String] == (hasRequester ? requester : nil))
            let prepareName = switch entry.id.name {
            case "omit-requester": "prepare-proposed"
            case "add-requester", "create-person": "prepare-person"
            case "decline-person-with-picks", "create-person-with-picks": "prepare-person-with-picks"
            case "create-person-workspace": "prepare-person-workspace"
            default: throw Unexpected.recording
            }
            let review = try Self.recordedResult(Self.recording(entry.id.file, prepareName))
            #expect(install["review_id"] as? String == review["review_id"] as? String)
            #expect(install["review_digest"] as? String == review["review_digest"] as? String)
            if prepareName == "prepare-person-with-picks" {
                #expect(install["selections"] as? [String: [String]] == [
                    "calendar": ["cal-personal", "also-bound"], "digest": ["room-updates"],
                ])
            }
            switch entry.id.name {
            case "omit-requester", "add-requester":
                #expect(try recording.refusal().kind == .invalidRequest)
            case "decline-person-with-picks":
                #expect(try recording.refusal().code == "operator_declined")
                let approved = try Self.recording(entry.id.file, "create-person-with-picks")
                #expect(recording.request == approved.request)
            default:
                let result = try Self.recordedResult(recording)
                let agent = try #require(result["agent"] as? [String: Any])
                let installed = try #require(result["install"] as? [String: Any])
                #expect(agent["role"] as? String == params["role"] as? String)
                #expect(agent["workspace_id"] as? String == params["workspace_id"] as? String)
                #expect(installed["state"] as? String == "installed")
                #expect(installed["package"] as? String == "@cortexkit/hire-persona")
            }
        }
    }

    private static func recordedResult(_ recording: Recording) throws -> [String: Any] {
        try #require(try object(recording.frame)["result"] as? [String: Any])
    }

    @Test func recordedPhoneKeyProviderFramesStayBound() throws {
        let file = "phone-key-provider.json"
        let entries = Inventory.entries.filter { $0.owner == .keyProviderFrames }
        try #require(entries.count == 6)
        for (caseName, package, consumer, provider, ref, id) in [
            ("plugin-api-key", "@cortexkit/plugin-api-key", "plexus", "exa", "<connect-ref-1>", "<review-1>"),
            ("flow-watch", "@example/flow-watch", "basal", "openai", "<connect-ref-2>", "<review-2>"),
        ] {
            let prepare = try Self.recording(file, "phone-prepare-\(caseName)")
            let get = try Self.recording(file, "phone-get-\(caseName)")
            #expect(try get.params["review_id"] as? String == id)
            let expectedNeed = ["provider": provider, "consumer": consumer, "connect_ref": ref,
                                "package": package, "version": "1.0.0"]
            let decoder = JSONDecoder()
            for entry in [prepare, get] {
                #expect(entries.contains { $0.id == .init(file: file, name: entry.name) })
                let frame = try decoder.decode([String: FedJSONValue].self, from: entry.frame)
                let body = try entry.body()
                #expect(try decoder.decode(FedJSONValue.self, from: body) == frame["result"])
                let fields = try Self.object(body)
                #expect(fields["review_id"] as? String == id)
                #expect(fields["needs"] as? [[String: String]] == [expectedNeed])
            }
            #expect(try decoder.decode(FedJSONValue.self, from: prepare.body())
                    == decoder.decode(FedJSONValue.self, from: get.body()))
        }
        let prepare = try Self.recording(file, "phone-prepare-persona-keyed-flows")
        let get = try Self.recording(file, "phone-get-persona-keyed-flows")
        #expect(try get.params["review_id"] as? String == "<review-3>")
        let prepared = try prepare.review()
        #expect(try get.review() == prepared)
        for entry in [prepare, get] {
            #expect(entries.contains { $0.id == .init(file: file, name: entry.name) })
            let frame = try JSONDecoder().decode([String: FedJSONValue].self, from: entry.frame)
            #expect(try JSONDecoder().decode(FedJSONValue.self, from: entry.body()) == frame["result"])
            #expect(try Self.object(entry.body())["review_id"] as? String == "<review-3>")
        }
    }

    @Test(arguments: [
        "phone-prepare-plugin-api-key", "phone-get-plugin-api-key",
        "phone-prepare-flow-watch", "phone-get-flow-watch",
    ])
    func phoneReaderAcceptsRecordedKeyProviderReview(_ name: String) throws {
        let plugin = name.hasSuffix("plugin-api-key")
        let package = plugin ? "@cortexkit/plugin-api-key" : "@example/flow-watch"
        let review = try Self.recording("phone-key-provider.json", name).review()
        #expect(review.complete && review.origin == .direct)
        #expect(review.subject.kind == (plugin ? .plugin : .flow))
        #expect(review.subject.package.name == package)
        #expect(review.subject.package.version == "1.0.0")
        try #require(review.connections.count == 1)
        let connection = review.connections[0]
        #expect(connection.package == review.subject.package)
        #expect(connection.consumer == (plugin ? "plexus" : "basal"))
        #expect(connection.need.provider == (plugin ? "exa" : "openai"))
        #expect(connection.need.resource == nil)
        #expect(connection.ref == (plugin ? "<connect-ref-1>" : "<connect-ref-2>"))
    }

    @Test func flowSourcesAreBoundOneToOneToExactPackageVersions() throws {
        let recording = try Self.recording("phone.json", "phone-prepare-cto")
        let review = try recording.review()
        let body = try Self.object(recording.reviewBody())
        let sources = try #require(body["sources"] as? [[String: Any]])
        try #require(sources.count == 2)
        #expect(review.sources.map(\.descriptor.ref) == ["<source-1>", "<source-2>"])

        let sourcePath = ["sections", "0", "facts", "0", "flow", "source"]
        // Derived: reject file members, inline text and inconsistent associations.
        try Self.reject(body, path: sourcePath + ["member"], value: "flow.js")
        try Self.reject(body, path: sourcePath + ["text"], value: "inline")
        try Self.reject(body, path: sourcePath + ["sha256"], value: String(repeating: "0", count: 64))
        try Self.reject(body, path: ["sources", "0", "version"], value: "3.0.0")
        try Self.reject(body, path: ["sources", "1", "source_ref"], value: sources[0]["source_ref"])
        var orphan = sources[0]
        orphan["source_ref"] = "orphan"
        try Self.reject(body, path: ["sources"], value: sources + [orphan])

        // Derived: a flow cannot use a text or mixed decision payload.
        try Self.reject(body, path: ["sections", "0", "module_id"], value: "prefrontal")
        try Self.reject(body, path: ["sections", "0", "text"], value: "mixed")
        let sections = try #require(body["sections"] as? [[String: Any]])
        try #require(sections.count == 2)
        try Self.reject(body, path: ["sections"], value: [sections[1]])
    }

    @Test func automationsInputsDecodeSharedTypedFieldsWithoutAReviewFrame() throws {
        func flows(_ file: String) throws -> [CatalogReview.FlowFields] {
            let data = try Data(contentsOf: Inventory.flowViewDirectory.appendingPathComponent(file))
            let rows = try #require(try Self.object(data)["flows"] as? [[String: Any]])
            return try rows.map {
                try CatalogReview.FlowFields(#require($0["flow"]))
            }
        }
        let added = try flows("cto-added.json")
        try #require(added.count == 2)
        #expect(added[0].extra.map(\.label) == ["Notifies"])
        #expect(added[0].extra.map(\.value) == ["Wakes an Alfonso in its audience"])
        #expect(added[1].extra.map(\.label) == ["Notifies", "Settings", "Settings"])
        #expect(added[1].extra.map(\.value) == [
            "Wakes this Alfonso", "When: A time at most 365 days ahead", "Note: Text up to 4096 bytes",
        ])
        let updated = try flows("update-changed.json")
        try #require(updated.count == 1)
        let update = try #require(updated[0].update)
        #expect(update.changes == "Move to the new endpoint and allow the new writes.")
        #expect(update.fromRevision == 1)
        #expect(update.rows.map(\.label) == ["Runs", "Can change", "Reaches the web", "Reaches the web", "Script"])
        #expect(update.rows.map(\.change) == [.changed, .added, .removed, .added, .changed])
        #expect(update.rows.map(\.before) == ["Every minute", nil, "old.example (GET)", nil, nil])
        #expect(update.rows.map(\.after) == [
            "Every 5 minutes", "Web requests to new.example (POST)", nil, "new.example (GET, POST)", "New version. The source view shows it.",
        ])
    }

    @Test func compactFlowProviderNeedRetainsTypedFields() throws {
        let url = Inventory.flowViewDirectory.appendingPathComponent("added-provider-need.json")
        let compact = try Self.object(Data(contentsOf: url))
        #expect(compact["needs"] as? [[String: String]] == [
            ["package": "@example/flow-watch", "version": "1.0.0", "provider": "openai"],
        ])
        let rows = try #require(compact["flows"] as? [[String: Any]])
        try #require(rows.count == 1)
        #expect(rows[0]["name"] as? String == "@example/flow-watch")
        #expect(rows[0]["version"] as? String == "1.0.0")
        #expect(rows[0]["status"] as? String == "added")
        let fields = try CatalogReview.FlowFields(#require(rows[0]["flow"]))
        #expect(fields.canRead == ["api.openai.com (GET)"])
        #expect(fields.canChange.isEmpty)
        #expect(fields.extra.map(\.label) == ["Uses secrets"])
        #expect(fields.extra.map(\.value) == ["openai provider for api.openai.com"])
        #expect(fields.update == nil)
    }

    @Test func twoFlowsKeepTheirOwnProviderRequestsEvenWhenTheirTitlesMatch() throws {
        let url = Inventory.flowViewDirectory.appendingPathComponent("added-two-keyed-flows.json")
        let compact = try Self.object(Data(contentsOf: url))
        let rows = try #require(compact["flows"] as? [[String: Any]])
        try #require(rows.count == 2)
        let fields = try rows.map { try CatalogReview.FlowFields(#require($0["flow"])) }
        #expect(fields.map(\.title) == ["Catalog fixture", "Catalog fixture"])
        #expect(fields.map(\.canRead) == [["api.openai.com (GET)"], ["api.github.com (GET)", "api.openai.com (GET)"]])
        let needs = try #require(compact["needs"] as? [[String: String]])
        try #require(needs.count == 3)
        // The automation titles match and Automations lists the flows in the opposite
        // order. Compare each need with the package and version Catalog served.
        let review = try Self.recording("phone-key-provider.json", "phone-prepare-persona-keyed-flows").review()
        try #require(review.complete && review.origin == .direct && review.subject.kind == .persona)
        #expect(review.subject.package.name == "@example/persona-keyed-flows")
        let connections = review.connections
        try #require(connections.count == 3)
        #expect(connections.allSatisfy { $0.ref == "<connect-ref-3>" && $0.consumer == "basal" })
        #expect(connections.map { ["package": $0.package.name, "version": $0.package.version, "provider": $0.need.provider] } == needs)
        #expect(connections.allSatisfy { $0.need.resource == nil })
        let groups = review.connectionGroups
        try #require(groups.count == 2)
        #expect(groups[0].need.provider == "github" && groups[0].packages.map(\.name) == ["@example/flow-note"])
        #expect(groups[1].need.provider == "openai" && groups[1].packages.map(\.name) == ["@example/flow-note", "@example/flow-watch"])
        let requests = CatalogSignIns.Request.batches([], providers: connections.map(\.need.provider))
        #expect(requests.map(\.providers) == [["github", "openai"]])
        for (index, package) in ["@example/flow-watch", "@example/flow-note"].enumerated() {
            #expect(rows[index]["name"] as? String == package)
            #expect(rows[index]["version"] as? String == "1.0.0")
            let requests = connections.filter { $0.package.name == package && $0.package.version == "1.0.0" }
            #expect(requests.map(\.need.provider) == (index == 0 ? ["openai"] : ["github", "openai"]))
        }
    }

    @Test func recordedPhoneUpdateBindsTheBeforeAndAfterArchives() throws {
        let review = try Self.recording("phone.json", "phone-prepare-board-tidy-update").review()
        let tag = CatalogReviewReadTag(accountID: "test", computerKey: "computer", reviewID: review.identity.id, pageID: UUID())
        let reader = try CatalogReviewCompareReader(tag: tag, review: review, package: "@example/flow-board-tidy", nowMilliseconds: 100)
        let archives = reader.request.archives
        #expect(archives.from.version == "1.0.0")
        #expect(archives.from.sha256 == "479772ff4088b68f389913091c0cf6afb86ac8845b6463281dc647741537e975")
        #expect(archives.to.version == "2.0.0")
        #expect(archives.to.sha256 == "8a66a45d75fb77b1cf9cb4258a2278f8d203dc9d991fb4b320a7c91ed8af3df5")
        let body = try Self.recording("phone.json", "phone-compare-board-tidy-update").body()
        guard case .value(let comparison) = reader.receive(.success(body), for: reader.request, pageIsOpen: true, nowMilliseconds: 100) else {
            Issue.record("Expected the bound phone comparison")
            return
        }
        #expect(comparison.completeness == .verified)
        #expect(comparison.files.map(\.path) == ["README.md", "ck.json"])
        #expect(comparison.files.map(\.kind) == [.added, .changed])
        #expect(comparison.files.map { $0.oldFile?.size } == [nil, 565])
        #expect(comparison.files.map { $0.newFile?.size } == [37, 673])
    }

    @Test func anAlfonsoListBelongsOnlyToTheReviewedPluginAndSendsOnlyOfferedIDs() throws {
        // Add an Alfonso picker to a recorded connector. Its choices come
        // from the pick section, not from the connector's descriptive facts.
        let plugin = try Self.recording("sections.json", "phone-plugin-from-server")
        var body = try Self.object(plugin.reviewBody())
        let name = "@cortexkit/plugin-server-listed"
        let options = [["id": "agent_first", "label": "Scout"], ["id": "agent_second", "label": "Editor"]]
        let section: [String: Any] = ["kind": "alfonso", "key": "alfonsos", "label": "Alfonsos",
            "package": name, "version": "2.3.4", "options": options, "min": 0, "max": 2]
        body["picks"] = ["sections": [section]]
        let review = try Self.decode(frame: ["result": body], method: .catalogReviewPrepare)
        let target = CatalogReview.DirectTarget(change: .add(name: name, version: "2.3.4"), kind: .plugin, installedVersion: nil)
        let empty = try review.decision(for: target, selections: [:], nowMilliseconds: 100)
        #expect(empty.applyRequest().params["selections"] as? [String: [String]] == ["alfonsos": []])
        let noPicker = try plugin.review().decision(for: target, selections: [:], nowMilliseconds: 100)
        #expect(noPicker.applyRequest().params["selections"] == nil)
        let votes = ["alfonsos": ["agent_second", "agent_first"]]
        let apply = try review.decision(for: target, selections: votes, nowMilliseconds: 100).applyRequest()
        #expect(apply.params["selections"] as? [String: [String]] == votes)
        #expect(Set(apply.params.keys) == ["review_id", "review_digest", "request_key", "selections"])
        for invalid in [["alfonsos": ["Editor"]], ["alfonsos": ["other"]], ["alfonsos": ["agent_first", "agent_first"]],
                        ["alfonsos": ["agent_second", "agent_first", "other"]], ["agents": ["agent_first"]]] {
            #expect(throws: CatalogReview.ShapeError.invalidSelections) { try review.checkedSelections(invalid) }
        }
        let path = ["picks", "sections", "0"]
        try Self.reject(body, path: path + ["provider_module"], value: "plexus")
        try Self.reject(body, path: path + ["kind"], value: "destination")
        try Self.reject(body, path: path + ["version"], value: "2.3.5")
        try Self.reject(body, path: path + ["key"], value: "another")
        try Self.reject(body, path: path + ["min"], value: 1)
        try Self.reject(body, path: path + ["max"], value: 1)
        try Self.reject(body, path: path + ["options", "1", "id"], value: "agent_first")
        try Self.reject(body, path: path + ["options", "1", "label"], value: "Scout")
        var emptySection = section
        emptySection["max"] = 0
        emptySection["options"] = [] as [[String: String]]
        try Self.reject(body, path: path, value: emptySection)
        var partial = body
        partial["complete"] = false
        partial["needs"] = nil
        partial["sections"] = [] as [[String: Any]]
        #expect(throws: CatalogReview.ShapeError.self) { try CatalogReview.decode(JSONSerialization.data(withJSONObject: partial)) }
        var flow = try Self.object(Self.recording("sections.json", "phone-install-with-picks").reviewBody())
        var wrongOwner = section
        wrongOwner["package"] = "@example/flow-board-tidy"
        wrongOwner["version"] = "1.0.0"
        flow["picks"] = ["sections": [wrongOwner]]
        #expect(throws: CatalogReview.ShapeError.self) { try CatalogReview.decode(JSONSerialization.data(withJSONObject: flow)) }
    }

    @Test func onlyAnExplicitNullConnectorCanDescribeAPluginWithNoService() throws {
        // Derive the skills-only case from a review with no connection needs.
        var body = try Self.object(Self.recording("sections.json", "phone-plugin-reviewed-zero").reviewBody())
        let path = ["sections", "0", "facts", "0"]
        body = try #require(try Self.replacing(body, at: path + ["connector"], with: NSNull()))
        let review = try Self.decode(frame: ["result": body], method: .catalogReviewPrepare)
        #expect(review.connections.isEmpty && review.picks.isEmpty)
        let name = review.subject.package.name, version = review.subject.package.version
        let target = CatalogReview.DirectTarget(change: .add(name: name, version: version), kind: .plugin, installedVersion: nil)
        let decision = try review.decision(for: target, selections: [:], nowMilliseconds: 100)
        #expect(decision.applyRequest().params["selections"] == nil)
        #expect(throws: CatalogReview.ShapeError.invalidSelections) { try review.checkedSelections(["alfonsos": []]) }
        try Self.reject(body, path: path + ["connector"], value: nil)
        try Self.reject(body, path: path + ["connector"], value: [String: String]())
        try Self.reject(body, path: path + ["needs"], value: [["provider": "example"]])
        try Self.reject(body, path: ["needs"], value: [["provider": "example", "consumer": "plexus", "connect_ref": "test",
                                                      "package": name, "version": version]])
        let picker: [String: Any] = ["kind": "alfonso", "key": "alfonsos", "label": "Alfonsos", "package": name,
                                     "version": version, "options": [["id": "agent_first", "label": "Scout"]], "min": 0, "max": 1]
        body["picks"] = ["sections": [picker]]
        for complete in [true, false] {
            body["complete"] = complete
            #expect(throws: CatalogReview.ShapeError.invalid("picks.sections")) {
                try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
            }
        }
    }

    /// Keep the provider's facts intact. The surrounding Catalog review is
    /// derived from a recorded reply to the phone. No approval is submitted.
    static func providerReview(_ example: String, fixtureSet: String = "plugin-review-v2") throws -> [String: Any] {
        typealias Object = [String: Any]
        let url = Inventory.fixturesDirectory.appendingPathComponent("\(fixtureSet)/\(example).json")
        let reply = try object(Data(contentsOf: url))
        let result = try #require(reply["result"] as? Object)
        let facts = try #require(result["facts"] as? [Object])
        try #require(facts.count == 1)
        let fact = facts[0]
        let name = try #require(fact["package"] as? String)
        let version = try #require(fact["version"] as? String)
        let update = fact["update"] as? Object
        let template = update == nil ? "phone-plugin-reviewed-zero" : "phone-plugin-update-url"
        var body = try object(recording("sections.json", template).reviewBody())
        var packages = try #require(body["packages"] as? [Object])
        var subject = try #require(body["subject"] as? Object)
        var sections = try #require(body["sections"] as? [Object])
        try #require(packages.count == 1 && sections.count == 1)
        let title = (fact["connector"] as? Object)?["name"] as? String ?? "Google Mail"
        subject["name"] = name
        subject["title"] = title
        subject["version"] = version
        subject["summary"] = ""
        packages[0]["name"] = name
        packages[0]["version"] = version
        packages[0]["summary"] = ""
        if let fromVersion = update?["from_version"] { packages[0]["from_version"] = fromVersion }
        sections[0]["facts"] = facts
        body["packages"] = packages
        body["subject"] = subject
        body["sections"] = sections
        body["change"] = [update == nil ? "add" : "update": ["name": name, "version": version]]
        if let update {
            var detail = try #require(body["update"] as? Object)
            var rows = try #require(detail["rows"] as? [Object])
            try #require(rows.count == 1)
            let fromVersion = try #require(update["from_version"] as? String)
            var from = try #require(rows[0]["from"] as? Object)
            from["version"] = fromVersion
            var to = try #require(rows[0]["to"] as? Object)
            to["version"] = version
            rows[0]["package"] = name
            rows[0]["from"] = from
            rows[0]["to"] = to
            detail["rows"] = rows
            detail["package"] = name
            body["update"] = detail
        }
        let needs = try #require(fact["needs"] as? [Object])
        if !needs.isEmpty {
            body["needs"] = needs.map { $0.merging(["package": name, "version": version, "consumer": "plexus",
                                                     "connect_ref": "test-connection"]) { original, _ in original } }
        }
        return body
    }

    @Test func aPluginRequestDoesNotGrantAnyOfItsAccountPermissions() throws {
        let cases = ["scopes-first-install", "scopes-widened", "scopes-narrowed", "scopes-dropped",
                     "scopes-connector-dropped", "slack-first-install"]
        for example in cases {
            let body = try Self.providerReview(example)
            let review = try Self.decode(frame: ["result": body], method: .catalogReviewPrepare)
            let package = review.subject.package
            let install = example.hasSuffix("first-install")
            let change: CatalogReviewRequest.Change = install ? .add(name: package.name, version: package.version)
                : .update(name: package.name, version: package.version)
            let target = CatalogReview.DirectTarget(change: change, kind: .plugin, installedVersion: install ? nil : "1.0.0")
            let decision = try review.decision(for: target, selections: [:], nowMilliseconds: 100)
            let request = decision.applyRequest().params
            #expect(Set(request.keys) == ["review_id", "review_digest", "request_key"])
            #expect(request["review_digest"] as? String == review.identity.digest)
            #expect(review.connections.count == (example == "scopes-connector-dropped" ? 0 : 1))
        }
    }

    @Test func incompleteOrContradictoryPluginPermissionsStopReview() throws {
        let body = try Self.providerReview("scopes-widened")
        _ = try Self.decode(frame: ["result": body], method: .catalogReviewPrepare)
        let path = ["sections", "0", "facts", "0"]
        let scopes = path + ["connector", "scopes"]
        let update = path + ["update"]
        for key in ["added_scopes", "removed_scopes"] {
            try Self.reject(body, path: update + [key], value: nil)
            try Self.reject(body, path: update + [key], value: NSNull())
        }
        try Self.reject(body, path: update + ["keeps_access"], value: true)
        try Self.reject(body, path: update + ["added_scopes"], value: [])
        try Self.reject(body, path: update + ["added_scopes", "0", "label"], value: "A different label")
        try Self.reject(body, path: update + ["added_scopes", "0", "scope"], value: "unlisted")
        let overlap = [["scope": "mail.example/metadata", "label": NSNull()]] as [[String: Any]]
        try Self.reject(body, path: update + ["removed_scopes"], value: overlap)
        let first = try Self.providerReview("scopes-first-install")
        try Self.reject(first, path: scopes, value: [])
        try Self.reject(first, path: scopes, value: NSNull())
        try Self.reject(first, path: scopes, value: (0...64).map { ["scope": String(format: "%03d", $0), "label": "Title"] })
        try Self.reject(first, path: scopes + ["1", "label"], value: nil)
        try Self.reject(first, path: scopes + ["1", "label"], value: " ")
        try Self.rejectAddedMember(on: first, path: scopes + ["1", "new_member"])
        for invalid in ["", "a b", "a\"b", "a\\b", "a\nb", "été", String(repeating: "a", count: 257), "mail.example/metadata", "z"] {
            try Self.reject(first, path: scopes + ["0", "scope"], value: invalid)
        }
        let dropped = try Self.providerReview("scopes-connector-dropped")
        try Self.reject(dropped, path: update + ["rows"], value: [])
        try Self.reject(dropped, path: update + ["keeps_access"], value: true)
        try Self.reject(dropped, path: update + ["rows", "0", "before", "url"], value: nil)
        try Self.reject(dropped, path: update + ["rows", "1", "after"], value: NSNull())
        try Self.reject(dropped, path: update + ["rows", "1", "before", "provider"], value: nil)
    }

    @Test func recordedPluginAccessMatchesTheSavedReview() throws {
        let files = Dictionary(grouping: Inventory.entries.filter { $0.owner == .pluginAccess }, by: \.id.file)
        try #require(files.count == 10)
        for (file, entries) in files {
            let rows = try Self.cases(in: file)
            try #require(Set(rows.map(\.name)) == Set(entries.map(\.id.name)))
            let prepare = try #require(rows.first { $0.name.hasSuffix("-prepare") })
            let apply = try #require(rows.first { $0.name.hasSuffix("-apply") })
            let record = try #require(rows.first { $0.name.hasSuffix("-plexus-card-status") })
            let install = file.hasPrefix("plugin-install-")
            let submitted = try apply.params
            let body = try Self.recordedResult(prepare)
            let sections = try #require(body["sections"] as? [[String: Any]])
            let facts = try #require(sections.first { $0["module_id"] as? String == "plexus" }?["facts"] as? [[String: Any]])
            try #require(facts.count == 1)
            let fact = facts[0]
            let name = try #require(fact["package"] as? String)
            let version = try #require(fact["version"] as? String)
            #expect(try record.method == "catalog.card_status")
            #expect(try FedOperation(rawValue: record.method) == nil)
            let saved = try Self.recordedResult(record)
            #expect(saved["state"] as? String == "approved")
            #expect(saved["subject"] as? [String: String] == ["name": name, "version": version])
            #expect(saved["selections"] == nil)
            let stored = try #require(saved["facts"] as? [String: [String: [String: Any]]])
            let savedFact = try #require(stored["plexus"]?[name])
            #expect(NSDictionary(dictionary: savedFact).isEqual(to: fact))
            let key = try #require(submitted["request_key"] as? String)
            let id = try #require(body["review_id"] as? String)
            let digest = try #require(body["review_digest"] as? String)
            #expect(submitted["review_id"] as? String == id)
            #expect(submitted["review_digest"] as? String == digest)
            #expect(Set(submitted.keys) == ["review_id", "review_digest", "request_key"])
            #expect(try CatalogReviewOutcome.receipt(apply.body()) == .applied(generation: install ? 7 : 8))
            if install {
                let status = try #require(rows.first { $0.name.hasSuffix("-status") && !$0.name.hasSuffix("-card-status") })
                #expect(try status.params["request_key"] as? String == key)
                #expect(try CatalogReviewOutcome.status(status.body()) == .applied(generation: 7))
            }

            let review = try prepare.review()
            // These updates have matching Service Connections examples. The
            // Catalog must preserve every change shown in the provider review.
            if !install && file != "plugin-update-connector-dropped.json" {
                let scenario = String(file.dropFirst("plugin-".count).dropLast(".json".count))
                let provider = try Self.decode(frame: ["result": Self.providerReview(scenario)], method: .catalogReviewPrepare)
                let expectedUpdate = try Self.actions(provider)
                #expect(try Self.actions(review) == expectedUpdate, "\(file): changed plugin facts")
            }
            let change: CatalogReviewRequest.Change = install ? .add(name: name, version: version) : .update(name: name, version: version)
            let target = CatalogReview.DirectTarget(change: change, kind: .plugin, installedVersion: install ? nil : "1.0.0")
            let decision = try review.decision(for: target, selections: [:], nowMilliseconds: 1)
            let expected = try JSONSerialization.data(withJSONObject: submitted)
            let restored = try Self.object(CatalogReviewFixtureBody.restoringDigest(in: expected))
            #expect(NSDictionary(dictionary: decision.applyRequest(makeRequestKey: { key }).params).isEqual(to: restored))
        }
    }

    static func actionValue(_ risk: String, asksFirst: Bool, targets: [String] = [], title: String? = nil) -> [String: Any] {
        var value: [String: Any] = ["risk": risk, "ask_first": asksFirst, "targets": targets]
        if let title { value["title"] = title }
        return value
    }

    private static func actions(_ review: CatalogReview) throws -> CatalogReview.PluginFact.Update {
        guard case .plugins(let facts) = try #require(review.sections.first).content else { throw Unexpected.recording }
        return try #require(facts.first?.update)
    }

    private static func approvable(_ review: CatalogReview) throws {
        let package = review.subject.package
        let target = CatalogReview.DirectTarget(change: .update(name: package.name, version: package.version), kind: .plugin,
                                                installedVersion: "1.0.0")
        let request = try review.decision(for: target, selections: [:], nowMilliseconds: 100).applyRequest().params
        #expect(Set(request.keys) == ["review_id", "review_digest", "request_key"])
    }

    @Test func publishedActionRowsDecodeInReplyOrderAndCanBeApproved() throws {
        let rows = try Self.decode(frame: ["result": Self.providerReview("update-action-rows")], method: .catalogReviewPrepare)
        let update = try Self.actions(rows)
        #expect(!update.keepsAccess && update.rows.isEmpty)
        #expect(update.actions.map(\.name) == ["get_issue", "search_issues", "send_email"])
        #expect(update.actions.map(\.change) == [.removed, .changed, .added])
        // A changed row's heading is its new wording; the old side has none here.
        #expect(update.actions.map(\.title) == ["Read an issue", "Send issue searches", "Send mail"])
        let before = try #require(update.actions[1].before), after = try #require(update.actions[1].after)
        #expect(before.risk == .read && !before.asksFirst && before.targets.isEmpty && before.title == nil)
        #expect(after.risk == .write && after.asksFirst && after.targets == [.webHost] && after.title == "Send issue searches")
        #expect(update.actions[0].after == nil && update.actions[2].before == nil)
        #expect(update.actions[2].after?.risk == .destructive && update.actions[2].after?.targets == [.email])
        try Self.approvable(rows)

        let narrower = try Self.decode(frame: ["result": Self.providerReview("update-action-rows-keeps-access")],
                                       method: .catalogReviewPrepare)
        let kept = try Self.actions(narrower)
        #expect(kept.keepsAccess && kept.actions.map(\.name) == ["get_issue"])
        #expect(kept.actions.first?.change == .removed && kept.actions.first?.title == "Read an issue")
        try Self.approvable(narrower)

        // Without reviewed wording, an action has no title.
        let untitled = try Self.decode(frame: ["result": Self.providerReview("update-keeps-access")], method: .catalogReviewPrepare)
        let removal = try #require(try Self.actions(untitled).actions.first)
        #expect(try Self.actions(untitled).actions.count == 1)
        #expect(removal.name == "update_issue_status" && removal.change == .removed && removal.title == nil && removal.after == nil)
        #expect(removal.before?.risk == .write && removal.before?.asksFirst == false && removal.before?.targets == [])
        try Self.approvable(untitled)

        let url = try Self.actions(Self.decode(frame: ["result": Self.providerReview("update-url")], method: .catalogReviewPrepare))
        #expect(!url.keepsAccess && url.actions.isEmpty)
        #expect(url.rows.map(\.label) == ["url"])
        #expect(url.rows.first?.change == .changed)
        #expect(url.rows.first?.before == "https://mcp.linear.app/mcp")
        #expect(url.rows.first?.after == "https://New.example.com/Team/mcp")
    }

    @Test func publishedConnectionRowsDecodeAndMustAgreeWithTheNeeds() throws {
        typealias Change = CatalogReview.PluginFact.Update.ConnectionChange
        func update(_ example: String) throws -> (CatalogReview, CatalogReview.PluginFact.Update) {
            let review = try Self.decode(frame: ["result": Self.providerReview(example)], method: .catalogReviewPrepare)
            return (review, try Self.actions(review))
        }
        func describe(_ change: Change) -> String {
            switch change {
            case .connectorAdded(let connector): "connector \(connector.name) \(connector.url) \(connector.tools == .fromServer)"
            case .signIn(let kind, let before, let after):
                "sign_in \(kind) \(before.map { "\($0.provider) \($0.resource ?? "-")" } ?? "none") \(after.provider) \(after.resource ?? "-")"
            }
        }
        let address = "https://mcp.linear.app/mcp"
        let (changedReview, changed) = try update("update-sign-in-changed")
        #expect(changed.connectionChanges.map(describe) == ["sign_in changed linear - mcp \(address)"])
        #expect(changed.rows.isEmpty && changed.actions.isEmpty && changed.removedSignIn == nil)
        try Self.approvable(changedReview)
        let (addedReview, added) = try update("update-sign-in-added")
        #expect(added.connectionChanges.map(describe) == ["sign_in added none linear -"])
        try Self.approvable(addedReview)
        let (connectorReview, connector) = try update("update-connector-added")
        #expect(connector.connectionChanges.map(describe) == ["connector Linear \(address) true", "sign_in added none mcp \(address)"])
        #expect(connector.removedConnector == nil && connector.removedSignIn == nil)
        try Self.approvable(connectorReview)
        let (toolsReview, tools) = try update("update-tools-changed")
        #expect(tools.rows.map(\.label) == ["tools"] && tools.rows.first?.before == "reviewed" && tools.rows.first?.after == "from_server")
        #expect(tools.actions.map(\.name) == ["comment_issue", "create_issue", "get_issue", "search_issues", "update_issue_status"])
        #expect(tools.actions.allSatisfy { $0.change == .removed && $0.title == nil })
        try Self.approvable(toolsReview)

        // Synthetic edits: a sign-in row must name the sign-in this version needs.
        let rows = ["sections", "0", "facts", "0", "update", "rows"]
        let signIn = try Self.providerReview("update-sign-in-changed")
        try Self.reject(signIn, path: rows + ["0", "after", "resource"], value: "https://mcp.example.com/mcp")
        try Self.reject(signIn, path: rows + ["0", "after"], value: ["provider": "linear"])
        try Self.reject(signIn, path: rows + ["0", "before"], value: nil)
        try Self.reject(signIn, path: rows + ["0", "change"], value: "added")
        try Self.rejectAddedMember(on: signIn, path: rows + ["0", "after", "new_member"])
        let first = try Self.providerReview("update-sign-in-added")
        try Self.reject(first, path: rows + ["0", "after", "provider"], value: "slack")
        try Self.reject(first, path: rows + ["0", "before"], value: ["provider": "slack"])
        try Self.reject(first, path: rows + ["0", "change"], value: "changed")
        let gained = try Self.providerReview("update-connector-added")
        try Self.reject(gained, path: rows + ["0", "after", "url"], value: "https://mcp.example.com/mcp")
        try Self.reject(gained, path: rows + ["0", "after", "name"], value: "Other")
        try Self.reject(gained, path: rows + ["0", "before"], value: ["name": "Linear", "tools": "from_server", "url": address])
        try Self.reject(gained, path: rows + ["0", "change"], value: "changed")
        // Duplicate labels stay invalid for every kind of row.
        let sections = try #require(gained["sections"] as? [[String: Any]])
        let facts = try #require(sections.first?["facts"] as? [[String: Any]])
        let published = try #require((facts.first?["update"] as? [String: Any])?["rows"] as? [[String: Any]])
        try Self.reject(gained, path: rows, value: published + [published[1]])
        try Self.reject(gained, path: rows, value: published + [published[0]])
        let switched = try #require(((((signIn["sections"] as? [[String: Any]])?.first?["facts"] as? [[String: Any]])?.first?["update"]
            as? [String: Any])?["rows"] as? [[String: Any]]))
        try Self.reject(signIn, path: rows, value: switched + switched)
    }

    // Change only the action rows of a complete review so a refusal can't be
    // explained by a missing connector, package version or install target.
    static func changeExample(_ rows: [[String: Any]]) throws -> [String: Any] {
        let body = try providerReview("update-action-rows")
        return try #require(try replacing(body, at: ["sections", "0", "facts", "0", "update", "rows"], with: rows))
    }

    static func sameProviderChange() throws -> [String: Any] {
        let review = try providerReview("update-sign-in-changed")
        return try #require(try replacing(review, at: ["sections", "0", "facts", "0", "update", "rows", "0", "before"],
                                          with: ["provider": "mcp", "resource": "https://mcp.linear.app/mcp"]))
    }

    @Test func emailActionsCannotClaimGeneralTargetsOrBypassReview() throws {
        for risk in ["write", "destructive"] {
            var action = Self.actionValue(risk, asksFirst: true)
            action["email_send"] = true
            let body = try Self.changeExample([["change": "added", "label": "send", "after": action]])
            try Self.approvable(CatalogReview.decode(JSONSerialization.data(withJSONObject: body)))
            let path = ["sections", "0", "facts", "0", "update", "rows", "0", "after"]
            try Self.reject(body, path: path + ["risk"], value: "read")
            try Self.reject(body, path: path + ["ask_first"], value: false)
            try Self.reject(body, path: path + ["targets"], value: ["email"])
            try Self.reject(body, path: path + ["unavailable"], value: true)
        }
    }

    @Test func anUnexplainedIdenticalActionCannotReachApproval() throws {
        let value = Self.actionValue("read", asksFirst: false)
        let row: [String: Any] = ["change": "changed", "label": "read", "before": value, "after": value]
        let raw = try JSONSerialization.data(withJSONObject: Self.changeExample([row]))
        #expect(throws: CatalogReview.ShapeError.invalid("plexus.update.rows.also_changed")) {
            try CatalogReview.decode(raw)
        }
    }

    @Test func aSkillsOnlyUpdateMayKeepAccessWithoutAConnector() throws {
        let path = ["sections", "0", "facts", "0"]
        let body = try Self.changeExample([])
        let skills = try #require(try Self.replacing(body, at: path + ["connector"], with: NSNull()))
        let valid = try #require(try Self.replacing(skills, at: path + ["update", "keeps_access"], with: true))
        let review = try CatalogReview.decode(JSONSerialization.data(withJSONObject: valid))
        try Self.approvable(review)
        let update = try Self.actions(review)
        #expect(update.keepsAccess && update.removedConnector == nil && update.actions.isEmpty)
        try Self.reject(valid, path: path + ["update", "keeps_access"], value: false)
        let row: [String: Any] = ["change": "removed", "label": "read", "before": Self.actionValue("read", asksFirst: false)]
        try Self.reject(valid, path: path + ["update", "rows"], value: [row])
    }

    @Test func changeReasonsAndActionFlagsAreClosedAndTyped() throws {
        let value = Self.actionValue("read", asksFirst: true)
        let row: [String: Any] = ["change": "changed", "label": "read", "before": value, "after": value,
                                  "also_changed": ["inputs", "other"]]
        let raw = try Self.changeExample([row])
        let review = try CatalogReview.decode(JSONSerialization.data(withJSONObject: raw))
        try Self.approvable(review)
        #expect(try Self.actions(review).actions.first?.alsoChanged == [.inputs, .other])
        let rows = ["sections", "0", "facts", "0", "update", "rows"]
        for reasons: Any in [[], ["other", "inputs"], ["other", "other"], ["inputs", "unknown"], "inputs", NSNull()] as [Any] {
            try Self.reject(raw, path: rows + ["0", "also_changed"], value: reasons)
        }
        for side in ["before", "after"] {
            for key in ["email_send", "unavailable", "returns_credentials", "limited_inputs"] {
                for invalid in [false, 1, "true", NSNull()] as [Any] {
                    try Self.reject(raw, path: rows + ["0", side, key], value: invalid)
                }
            }
        }
        let actions = try Self.providerReview("update-action-rows")
        for index in ["0", "2"] {
            try Self.reject(actions, path: rows + [index, "also_changed"], value: ["inputs"])
        }
        for example in ["update-url", "update-tools-changed", "update-sign-in-changed", "update-connector-added"] {
            let service = try Self.providerReview(example)
            _ = try CatalogReview.decode(JSONSerialization.data(withJSONObject: service))
            try Self.reject(service, path: rows + ["0", "also_changed"], value: ["other"])
        }
    }

    @Test func losingAccessRequiresADisclosedChange() throws {
        let body = try Self.providerReview("update-action-rows")
        let path = ["sections", "0", "facts", "0", "update", "rows"]
        let missing = try #require(try Self.replacing(body, at: path, with: []))
        #expect(throws: CatalogReview.ShapeError.invalid("plexus.update.rows")) {
            try Self.decode(frame: ["result": missing], method: .catalogReviewPrepare)
        }

        // The scope list alone can explain a loss of access.
        let scope = try Self.providerReview("scopes-widened")
        let review = try Self.decode(frame: ["result": scope], method: .catalogReviewPrepare)
        let update = try Self.actions(review)
        #expect(!update.keepsAccess && update.added.count == 1 && update.rows.isEmpty && update.actions.isEmpty)
        try Self.approvable(review)
    }

    /// Synthetic edits of the published `update-action-rows` reply, for the
    /// cases Service Connections has no sample of.
    @Test func syntheticActionRowsFailClosedWhenTheyCannotBeDescribed() throws {
        let body = try Self.providerReview("update-action-rows")
        let rows = ["sections", "0", "facts", "0", "update", "rows"]
        let sections = try #require(body["sections"] as? [[String: Any]])
        let facts = try #require(sections.first?["facts"] as? [[String: Any]])
        let update = try #require(facts.first?["update"] as? [String: Any])
        let published = try #require(update["rows"] as? [[String: Any]])
        try #require(published.count == 3)

        // A target kind this app doesn't know is still reviewable, without its code.
        let unknown = try #require(try Self.replacing(body, at: rows + ["2", "after", "targets"], with: ["email", "sms.number", "email"]))
        let other = try Self.actions(Self.decode(frame: ["result": unknown], method: .catalogReviewPrepare))
        #expect(other.actions[2].after?.targets == [.email, .other, .email])
        #expect(CatalogReviewContent.targetLine([.email, .other, .email]) == "Targets: Email address, Other target")
        #expect(CatalogReviewContent.targetLine([.webHost]) == "Target: Website")
        #expect(CatalogReviewContent.targetLine([]) == nil)

        var duplicate = published
        duplicate[2]["label"] = "get_issue"
        try Self.reject(body, path: rows, value: duplicate)
        try Self.reject(body, path: rows, value: published + [["change": "changed", "label": "url",
            "before": "https://mcp.linear.app/mcp", "after": "https://mcp.linear.app/mcp/v2"], published[0]])
        // A new or changed action always needs fresh permission.
        let flag = ["sections", "0", "facts", "0", "update", "keeps_access"]
        try Self.reject(body, path: flag, value: true)
        let added = try #require(try Self.replacing(body, at: rows, with: [published[2]]))
        try Self.reject(added, path: flag, value: true)
        let changed = try #require(try Self.replacing(body, at: rows, with: [published[1]]))
        try Self.reject(changed, path: flag, value: true)
        try Self.reject(body, path: rows + ["0", "before", "risk"], value: "admin")
        try Self.reject(body, path: rows + ["2", "after", "risk"], value: "Write")
        // Each side is present exactly when the change has it.
        try Self.reject(body, path: rows + ["0", "after"], value: Self.actionValue("read", asksFirst: false))
        try Self.reject(body, path: rows + ["1", "before"], value: nil)
        try Self.reject(body, path: rows + ["2", "before"], value: Self.actionValue("read", asksFirst: false))
        try Self.reject(body, path: rows + ["0", "change"], value: "renamed")
        try Self.reject(body, path: rows + ["1", "after", "ask_first"], value: nil)
        try Self.reject(body, path: rows + ["1", "after", "targets"], value: "web.host")
        try Self.reject(body, path: rows + ["1", "after", "title"], value: " ")
        try Self.rejectAddedMember(on: body, path: rows + ["1", "after", "new_member"])
    }

    @Test func recordedPluginSkillsStayWithTheirPublisherOnPrepareAndReopen() throws {
        let linear = ["issue-triage", "linear-guide"]
        for (example, skills, firstParty) in [
            ("server", linear, true), ("skills-only", ["meeting-notes"], true),
            ("third-party", linear, false), ("third-party-dependency", linear, false),
            ("present-dependency", ["a-b", "a"] + linear, false),
        ] {
            let records = try Self.cases(in: "agent-plugin-\(example).json")
            try #require(records.count == 2)
            #expect(try records.map { try $0.method } == [FedOperation.catalogReviewPrepare.rawValue,
                                                          FedOperation.catalogReviewGet.rawValue])
            for record in records {
                let review = try record.review()
                let plugins = review.packages.filter { $0.kind == .plugin }
                try #require(plugins.count == 1)
                let plugin = plugins[0]
                #expect(plugin.bundledSkills == skills)
                #expect(plugin.publisher?.firstParty == firstParty)
                #expect(plugin.status == (example == "present-dependency" ? .present : .added))
                #expect(review.packages.flatMap(\.bundledSkills) == skills)
            }
        }
    }

    @Test func bundledSkillsRequireExactArchivePathsOnThePlugin() throws {
        let body = try Self.providerReview("scopes-first-install")
        let path = ["packages", "0", "bundled_skills"]
        func skill(_ name: String) -> [String: String] { ["name": name, "path": "skills/\(name)/SKILL.md"] }
        let valid = (0..<64).map { skill(String(format: "guide-%02d", $0)) }
        let full = try #require(try Self.replacing(body, at: path, with: valid))
        let decoded = try CatalogReview.decode(JSONSerialization.data(withJSONObject: full))
        #expect(decoded.packages.first?.bundledSkills == valid.compactMap { $0["name"] })
        let invalid: [Any] = [NSNull(), [String](), valid + [skill("last")], [skill("z"), skill("a")],
                              [skill("guide"), skill("guide")], [skill("Guide"), skill("guide")],
                              [skill(".")], [skill("..")], [skill("a/b")], [skill("a\\b")],
                              [skill(String(repeating: "a", count: 149))],
                              [["name": "a", "path": "skills/b/SKILL.md"]], [["name": "a"]],
                              [["name": "a", "path": "skills/a/SKILL.md", "extra": "text"]]]
        for value in invalid { try Self.reject(body, path: path, value: value) }
        let other = try Self.object(Self.recording("outside-publisher.json", "prepare").reviewBody())
        try Self.reject(other, path: path, value: [skill("guide")])
    }

    @Test func recordedPluginDecisionsMatchTheOfferedSections() throws {
        let first = "agent_0000000000000001", second = "agent_0000000000000002"
        let scenarios: [(String, String, [String]?)] = [
            ("plugin-connectorless.json", "phone-connectorless", nil),
            ("plugin-picks-empty.json", "phone-picks-empty", []),
            ("plugin-picks.json", "published-linear-with-picks", [first, second]),
            ("plugin-picks.json", "linear-with-picks", [first]),
        ]
        var visited = Set<Inventory.CaseID>()
        for (file, prefix, selected) in scenarios {
            func frame(_ suffix: String) throws -> Recording {
                let name = prefix + "-" + suffix
                visited.insert(.init(file: file, name: name))
                return try Self.recording(file, name)
            }
            let prepared = try frame("prepare").review()
            let package = selected == nil ? "@cortexkit/plugin-skills-only" : "@cortexkit/plugin-linear"
            let target = CatalogReview.DirectTarget(change: .add(name: package, version: "1.0.0"), kind: .plugin, installedVersion: nil)
            #expect(prepared.picks.map(\.key) == (selected == nil ? [] : ["alfonsos"]))
            let choices = selected.map { ["alfonsos": $0] }
            // No tapped rows is the same user input with or without a picker,
            // but only the offered picker needs an explicit empty answer.
            let input = choices?.filter { !$0.value.isEmpty } ?? [:]
            let decision = try prepared.decision(for: target, selections: input, nowMilliseconds: 1)
            let apply = try frame("apply")
            let key = try #require(try apply.params["request_key"] as? String)
            let params = decision.applyRequest(makeRequestKey: { key }).params
            #expect(try NSDictionary(dictionary: params).isEqual(to: apply.params))
            #expect(params["selections"] as? [String: [String]] == choices)
            #expect(try CatalogReviewOutcome.receipt(apply.body()) == .applied(generation: 7))

            // The provider checks the saved choices. The phone must not read its operation.
            let check = try frame("plexus-card-status")
            #expect(try check.method == "catalog.card_status")
            #expect(try FedOperation(rawValue: check.method) == nil)
            let saved = try Self.recordedResult(check)
            #expect(saved["state"] as? String == "approved")
            #expect(saved["subject"] as? [String: String] == ["name": package, "version": "1.0.0"])
            if let choices {
                #expect(saved["selections"] as? [String: [String: [String]]] == ["plexus": choices])
            } else {
                #expect(saved["selections"] == nil)
            }

            let refused: [String] = switch prefix {
            case "phone-connectorless": ["apply-empty-selections"]
            case "phone-picks-empty": ["apply-empty-object", "apply-omitted"]
            case "published-linear-with-picks": ["apply-invalid"]
            default: []
            }
            for name in refused {
                let rejected = try frame(name)
                #expect(try rejected.refusal().code == "pick_invalid")
                let rejectedParams = try rejected.params
                #expect(rejectedParams["review_digest"] as? String == prepared.identity.digest)
                #expect(rejectedParams["review_id"] as? String == prepared.identity.id)
                switch name {
                case "apply-omitted": #expect(rejectedParams["selections"] == nil)
                case "apply-empty-selections", "apply-empty-object":
                    #expect(rejectedParams["selections"] as? [String: [String]] == [:])
                case "apply-invalid":
                    let wrong = try #require(rejectedParams["selections"] as? [String: [String]])
                    #expect(wrong == ["alfonsos": ["agent_000000000000ffff"]])
                    #expect(throws: CatalogReview.ShapeError.invalidSelections) { try prepared.checkedSelections(wrong) }
                default: throw Unexpected.recording
                }
            }
        }
        #expect(visited.count == 16)
        #expect(visited == Set(Inventory.entries.filter { $0.owner == .pluginChoices }.map(\.id)))
    }

    @Test func picksBindBothSectionsAndPreserveVoteOrder() throws {
        let recording = try Self.recording("sections.json", "phone-install-with-picks")
        let review = try recording.review()
        let apply = try Self.recording("sections.json", "phone-apply-with-selections")
        let votes = try #require(try apply.params["selections"] as? [String: [String]])
        let target = CatalogReview.DirectTarget(change: .add(name: "@example/flow-board-tidy", version: "1.0.0"),
                                                kind: .flow, installedVersion: nil)
        let decision = try review.decision(for: target, selections: votes, nowMilliseconds: 100)
        #expect(decision.selections == ["calendar": ["cal-personal", "also-bound"], "digest": ["room-updates"]])
        #expect(try review.checkedSelections(votes) == votes)
        for invalid in [
            ["digest": ["room-updates"]],
            ["calendar": ["cal-personal", "cal-personal"], "digest": ["room-updates"]],
            ["calendar": ["Personal (iCloud)"], "digest": ["room-updates"]],
            ["calendar": ["not-offered"], "digest": ["room-updates"]],
            ["calendar": ["cal-personal"], "digest": ["room-updates", "room-planning"]],
            ["calendar": ["cal-personal"], "digest": ["room-updates"], "extra": []],
        ] {
            #expect(throws: CatalogReview.ShapeError.invalidSelections) { try review.checkedSelections(invalid) }
        }

        // Derived: duplicate keys, wrong packages/versions and unsupported providers cannot be reviewed.
        let body = try Self.object(recording.reviewBody())
        let first = ["picks", "sections", "0"]
        try Self.reject(body, path: ["picks", "sections", "1", "key"], value: "calendar")
        try Self.reject(body, path: first + ["provider_module"], value: "basal")
        try Self.reject(body, path: first + ["provider_module"], value: nil)
        try Self.reject(body, path: first + ["kind"], value: "new_kind")
        try Self.reject(body, path: first + ["version"], value: "3.0.0")
        try Self.reject(body, path: first + ["max"], value: 4)
        try Self.reject(body, path: first + ["options", "1", "id"], value: "also-bound")

        let optional = try #require(try Self.replacing(body, at: first + ["min"], with: 0))
        let optionalReview = try Self.decode(frame: ["result": optional], method: .catalogReviewPrepare)
        let selections = try optionalReview.checkedSelections(["calendar": [], "digest": ["room-updates"]])
        #expect(selections == ["calendar": [], "digest": ["room-updates"]])
        let oneAnswer = try optionalReview.decision(for: target, selections: ["digest": ["room-updates"]], nowMilliseconds: 100)
        #expect(oneAnswer.applyRequest().params["selections"] as? [String: [String]] == selections)

        let plugin = try Self.recording("sections.json", "phone-plugin-from-server")
        try Self.reject(Self.object(plugin.reviewBody()), path: ["sections", "0", "facts", "0", "choices"], value: ["unknown_grant"])
    }

    @Test func publisherUsageAndUpdatedDependencyRowsAreChecked() throws {
        let outside = try Self.recording("outside-publisher.json", "prepare").review()
        let outsiders = outside.packages.filter { $0.publisher?.firstParty == false }
        #expect(outsiders.map(\.publisher?.scope) == ["@example"])
        #expect(outside.packages.filter { $0.publisher?.firstParty == true }.map(\.publisher?.scope) == ["@cortexkit"])

        let recorded = try Self.recording("phone.json", "phone-prepare-board-tidy-update")
        let review = try recorded.review()
        #expect(review.packages.first?.parents == ["@example/persona-cto"])
        #expect(review.packages.count == 1)
        let target = CatalogReview.DirectTarget(change: .update(name: "@example/flow-board-tidy", version: "2.0.0"),
                                                kind: .flow, installedVersion: "1.0.0")
        #expect(throws: CatalogReview.ShapeError.invalid("flow.update.access")) {
            try review.decision(for: target, selections: [:], nowMilliseconds: 600_099)
        }
        let checked = try CatalogReview.decode(CatalogReviewFixtureBody.withUnchangedFlowAccess(recorded.reviewBody()))
        #expect(try checked.decision(for: target, selections: [:], nowMilliseconds: 600_099).target == target)
        #expect(throws: CatalogReview.ShapeError.expired) {
            try review.decision(for: target, selections: [:], nowMilliseconds: 600_100)
        }
        let mismatched = CatalogReview.DirectTarget(change: target.change, kind: .flow, installedVersion: "1.5.0")
        #expect(throws: CatalogReview.ShapeError.wrongBinding) {
            try review.decision(for: mismatched, selections: [:], nowMilliseconds: 100)
        }
        let newer = CatalogReview.DirectTarget(change: .update(name: "@example/flow-board-tidy", version: "2.1.0"),
                                               kind: .flow, installedVersion: "1.0.0")
        #expect(throws: CatalogReview.ShapeError.wrongBinding) {
            try review.decision(for: newer, selections: [:], nowMilliseconds: 100)
        }

        let two = try Self.recording("in-use.json", "phone-prepare-two-users")
        let clipped = try Self.recording("in-use.json", "phone-prepare-clipped-users")
        let both = try #require(try two.review().update?.usage)
        #expect(both.entries.map(\.user.id) == ["agent_0000000000000001", "agent_0000000000000002"])
        #expect(both.total == 2 && !both.isPartial)
        let clippedUsage = try #require(try clipped.review().update?.usage)
        #expect(clippedUsage.entries.count == 256 && clippedUsage.total == 257 && clippedUsage.isPartial)
        let body = try Self.object(two.reviewBody())
        // Derived: malformed usage is different from zero or unreported usage.
        for value in [nil, -1, 1.5, 1, 3, true] as [Any?] {
            try Self.reject(body, path: ["update", "used_by_total"], value: value)
        }
        try Self.reject(body, path: ["update", "used_by"], value: nil)
        try Self.reject(body, path: ["update", "used_by", "0", "owner"], value: "plexus")
        try Self.reject(body, path: ["update", "used_by", "0", "package"], value: "@example/other")
        try Self.reject(body, path: ["update", "truncated"], value: true)
        try Self.checkDerivedDependencyUpdate()
    }

    private static func checkDerivedDependencyUpdate() throws {
        let base = try recording("compare.json", "prepare-update")
        let body = try object(base.reviewBody())
        let packages = try #require(body["packages"] as? [[String: Any]])
        let sections = try #require(body["sections"] as? [[String: Any]])
        let update = try #require(body["update"] as? [String: Any])
        let rows = try #require(update["rows"] as? [[String: Any]])
        let associations = try #require(sections.first?["packages"] as? [[String: Any]])
        var dependency = try #require(packages.first)
        var dependencyRow = try #require(rows.first)
        var dependencyAssociation = try #require(associations.first)
        let dependencyName = "@example/skill-dependency"
        dependency["name"] = dependencyName
        dependencyRow["package"] = dependencyName
        dependencyAssociation["package"] = dependencyName

        // Derived positive: one text section and two matching update rows cover both packages.
        var derived = body
        derived["packages"] = packages + [dependency]
        derived = try #require(try replacing(derived, at: ["update", "rows"], with: rows + [dependencyRow]))
        derived = try #require(try replacing(derived, at: ["sections", "0", "packages"], with: associations + [dependencyAssociation]))
        let decoded = try decode(frame: ["result": derived], method: .catalogReviewPrepare)
        #expect(decoded.complete && decoded.update?.truncated == false)
        #expect(decoded.update?.rows.count == 2)

        // Derived negative: remove only the dependency's archive pair.
        try reject(derived, path: ["update", "rows"], value: rows)
    }

    @Test func recordedReviewBodiesKeepTheirExactKeysAndDecode() throws {
        var reviewCount = 0
        let entries = Inventory.entries.filter { [.requestBuilders, .incompleteReviews, .picksNote].contains($0.owner) }
        for (file, cases) in Dictionary(grouping: entries, by: \.id.file) {
            let names = Set(cases.map(\.id.name))
            for recording in try Self.cases(in: file) where recording.outcome == "response" && names.contains(recording.name) {
                let method = try recording.method
                let body = try recording.body()
                if method == FedOperation.catalogInstalled.rawValue {
                    _ = try CatalogInstalledAnswer.decode(body)
                    continue
                }
                let decoder = JSONDecoder()
                let frame = try decoder.decode([String: FedJSONValue].self, from: recording.frame)
                let result = try decoder.decode(FedJSONValue.self, from: body)
                #expect(result == frame["result"], "\(file):\(recording.name)")
                if case .object(let fields) = result, fields["state"] == .string("review") {
                    _ = try CatalogReview.decode(CatalogReviewFixtureBody.restoringDigest(in: body))
                    reviewCount += 1
                }
            }
        }
        #expect(reviewCount == 53)
    }

    @Test func reviewChangedRetainsStructuredDetailOnBothErrorSeams() throws {
        let recording = try Self.recording("refusals.json", "apply-changed")
        let framed = try recording.refusal()
        let original = try JSONDecoder().decode([String: FedJSONValue].self, from: recording.frame)
        #expect(framed.kind == .changed)
        #expect(framed.detail == original["detail"])
        let injected = FedFailure.moduleError(code: "review_changed", message: "Unrelated wording", detail: original["detail"])
        let tracked = ManagementTrackedCallError(effect: "effect", underlying: injected)
        let refusal = try #require(CatalogReviewRefusal(tracked))
        #expect(refusal == framed)
        let successor = try framed.successor()
        #expect(try refusal.successor() == successor)
        #expect(successor.identity.id == "<review-2>")
        #expect(successor.origin == .direct)
        #expect(CatalogReviewRefusal(ManagementCallError(message: "review_changed")) == nil)
    }

    @Test func reviewChangedWithoutStructuredDetailHasNoSuccessor() throws {
        let recording = try Self.recording("refusals.json", "apply-changed")
        var frame = try Self.object(recording.frame)
        let removedDetail = frame.removeValue(forKey: "detail")
        let detail = try #require(removedDetail)
        // Derived: even if the message looks exactly like a successor, it cannot replace structured detail.
        let misleadingMessage = String(decoding: try JSONSerialization.data(withJSONObject: detail), as: UTF8.self)
        frame["message"] = misleadingMessage
        let framed = try Self.refusal(frame: frame, method: recording.method)
        let injected = FedFailure.moduleError(code: "review_changed", message: misleadingMessage, detail: nil)
        let retained = try #require(CatalogReviewRefusal(injected))
        let source = ManagementModuleSource(moduleID: "entorhinal", prefrontalModuleID: "prefrontal")
        let attributed = try #require(CatalogReviewRefusal(source.attributing(injected)))
        for refusal in [framed, retained, attributed] {
            #expect(refusal.code == "review_changed")
            #expect(refusal.kind == .changed)
            #expect(refusal.detail == nil)
            #expect(throws: CatalogReview.ShapeError.invalid("review_changed.detail")) { try refusal.successor() }
        }
    }

    @Test func frameMetadataIsIgnoredButUnknownReviewMembersAreRejected() throws {
        let original = try Self.recording("phone.json", "phone-prepare-cto")
        // Derived: the same new member is harmless in the frame and forbidden in the review.
        var frame = try Self.object(original.frame)
        frame["new_member"] = true
        let rawBody = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: frame), method: original.method)
        let body = try CatalogReviewFixtureBody.restoringDigest(in: rawBody)
        let expected = try original.review()
        #expect(try CatalogReview.decode(body) == expected)
        let review = try Self.object(body)
        let variants = [
            ["new_member"], ["sections", "0", "new_member"], ["sections", "0", "facts", "0", "new_member"],
            ["sections", "0", "facts", "0", "flow", "new_member"], ["packages", "0", "publisher", "new_member"],
        ]
        for path in variants { try Self.rejectAddedMember(on: review, path: path) }

        let picks = try Self.recording("sections.json", "phone-install-with-picks")
        try Self.rejectAddedMember(on: Self.object(picks.reviewBody()), path: ["picks", "sections", "0", "new_member"])
        let connection = try Self.recording("sections.json", "phone-plugin-from-server")
        try Self.rejectAddedMember(on: Self.object(connection.reviewBody()), path: ["needs", "0", "new_member"])
        let usage = try Self.recording("in-use.json", "phone-prepare-two-users")
        try Self.rejectAddedMember(on: Self.object(usage.reviewBody()), path: ["update", "used_by", "0", "new_member"])
        try Self.rejectAddedMember(on: Self.object(usage.reviewBody()), path: ["update", "new_member"])

        let changed = try Self.recording("refusals.json", "apply-changed")
        let changedFrame = try Self.object(changed.frame)
        let mutatedFrame = try #require(try Self.replacing(changedFrame, at: ["detail", "new_member"], with: true))
        let refusal = try Self.refusal(frame: mutatedFrame, method: changed.method)
        #expect(throws: CatalogReview.ShapeError.unknownMember("review.new_member")) { try refusal.successor() }
    }

    @Test func proposalIsReadableButNeverAuthorizesDirectApply() throws {
        let original = try Self.recording("hire.json", "app-reads-proposal-review")
        let proposal = try original.review()
        #expect(proposal.origin == .proposal(requestedBy: "agent_5f00000000000009"))
        #expect(proposal.change == .add(name: "@example/persona-cto", version: nil))
        #expect(proposal.subject.package.version == "1.0.0")
        #expect(proposal.packages.count == 3)
        #expect(proposal.sources.count == 2)
        let target = CatalogReview.DirectTarget(change: .add(name: "@example/persona-cto", version: "1.0.0"),
                                                kind: .persona, installedVersion: nil)

        // Derived: exercise the common gate with both requested versions on each response path.
        let body = try Self.object(original.body())
        let changed = try Self.recording("refusals.json", "apply-changed")
        let changedFrame = try Self.object(changed.frame)
        for version in [NSNull() as Any, "1.0.0" as Any] {
            let variant = try #require(try Self.replacing(body, at: ["change", "add", "version"], with: version))
            let replacement = try #require(try Self.replacing(variant, at: ["review_id"], with: "replacement"))
            let successor = try #require(try Self.replacing(changedFrame, at: ["detail"], with: replacement))
            let decoded = try [
                Self.decode(frame: ["result": variant], method: .catalogReviewPrepare),
                Self.decode(frame: ["result": replacement], method: .catalogReviewPrepare),
                Self.decode(frame: ["result": variant], method: .catalogReviewGet),
                Self.refusal(frame: successor, method: changed.method).successor(),
            ]
            for review in decoded {
                #expect(review.origin == proposal.origin)
                #expect(throws: CatalogReview.ShapeError.proposalBound) {
                    try review.decision(for: target, selections: [:], nowMilliseconds: 100)
                }
            }
        }
        try Self.reject(body, path: ["requested_by"], value: NSNull())
        try Self.reject(body, path: ["requested_by", "agent_id"], value: "")
        let directWithNull = try #require(try Self.replacing(body, at: ["requested_by"], with: nil))
        #expect(throws: CatalogReview.ShapeError.self) { try CatalogReview.decode(JSONSerialization.data(withJSONObject: directWithNull)) }
    }

    private static func decode(frame: [String: Any], method: FedOperation) throws -> CatalogReview {
        let body = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: frame), method: method.rawValue)
        return try CatalogReview.decode(body)
    }

    private static func refusal(frame: [String: Any], method: String) throws -> CatalogReviewRefusal {
        let data = try JSONSerialization.data(withJSONObject: frame)
        do {
            _ = try CatalogReviewFixtureBody.decode(data, method: method)
        } catch {
            return try #require(CatalogReviewRefusal(error))
        }
        Issue.record("Expected derived refusal")
        throw Unexpected.recording
    }

    /// Walks a known fixture path only. A stale test path fails before decoding.
    private static func replacing(_ raw: Any, at path: [String], with value: Any?) throws -> [String: Any]? {
        func edit(_ raw: Any?, _ path: ArraySlice<String>) throws -> Any? {
            guard let key = path.first else { return value }
            if var object = raw as? [String: Any] {
                if value == nil && path.count == 1 { try #require(object[key] != nil) }
                object[key] = try edit(object[key], path.dropFirst())
                return object
            }
            if var array = raw as? [Any], let index = Int(key), array.indices.contains(index) {
                array[index] = try #require(try edit(array[index], path.dropFirst()))
                return array
            }
            Issue.record("Missing derived fixture path: \(path)")
            throw Unexpected.recording
        }
        return try edit(raw, path[...]) as? [String: Any]
    }

    private static func reject(_ body: [String: Any], path: [String], value: Any?) throws {
        let invalid = try #require(try Self.replacing(body, at: path, with: value))
        let data = try JSONSerialization.data(withJSONObject: invalid)
        #expect(throws: CatalogReview.ShapeError.self) { try CatalogReview.decode(data) }
    }

    private static func rejectAddedMember(on body: [String: Any], path: [String]) throws {
        let invalid = try #require(try Self.replacing(body, at: path, with: true))
        let data = try JSONSerialization.data(withJSONObject: invalid)
        do {
            _ = try CatalogReview.decode(data)
            Issue.record("Accepted unknown review member at \(path)")
        } catch CatalogReview.ShapeError.unknownMember(let field) {
            #expect(field.hasSuffix(".new_member"))
        }
    }
}

struct HistoricalFlowUpdateCase: Hashable, Sendable, CustomStringConvertible {
    let file: String
    let name: String

    var description: String { "\(file):\(name)" }

    static let package = "@example/flow-board-tidy"
    static let all: [Self] = [
        .init(file: "dependency-flow-update.json", name: "prepare-flow-patch"),
        .init(file: "in-use.json", name: "app-prepare-two-users"),
        .init(file: "in-use.json", name: "phone-prepare-two-users"),
        .init(file: "in-use.json", name: "app-prepare-clipped-users"),
        .init(file: "in-use.json", name: "phone-prepare-clipped-users"),
        .init(file: "phone.json", name: "phone-prepare-board-tidy-update"),
        .init(file: "sections.json", name: "app-update-with-picks"),
        .init(file: "sections.json", name: "phone-update-with-picks"),
        .init(file: "states.json", name: "prepare-update"),
        .init(file: "states.json", name: "replace-update"),
    ]
}

enum CatalogReviewFixtureBody {
    /// Old flow update recordings have no access comparison. Tests of later
    /// approval steps can supply a comparison in memory without editing the recording.
    static func withUnchangedFlowAccess(_ body: Data) throws -> Data {
        try replacingFlowAccess(in: body, with: ["wider": false, "growth": [], "clears_values": false])
    }

    static func replacingFlowAccess(in body: Data, with access: [String: Any]) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        var sections = try #require(object["sections"] as? [[String: Any]])
        let index = try #require(sections.firstIndex { $0["module_id"] as? String == "basal" })
        var facts = try #require(sections[index]["facts"] as? [[String: Any]])
        try #require(facts.count == 1)
        var flow = try #require(facts[0]["flow"] as? [String: Any])
        var update = try #require(flow["update"] as? [String: Any])
        update["access"] = access
        flow["update"] = update
        facts[0]["flow"] = flow
        sections[index]["facts"] = facts
        object["sections"] = sections
        return try JSONSerialization.data(withJSONObject: object)
    }

    // Desktop apply recordings exercise the same receipt format. Decode their
    // replies as the phone receives them, without registering a Desktop route.
    static func decode(_ frame: Data, method: String) throws -> Data {
        let reader = method == "catalog.review_apply" ? FedOperation.catalogReviewApplyChecked.rawValue : method
        return try FedManagementClient.decodeReply(body: frame, method: reader)
    }

    /// The recorder replaced some digests with markers. For model tests only,
    /// derive a valid digest from each marker without altering a pinned frame.
    static func restoringDigest(in body: Data) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let prefix = "<review-digest-"
        guard let marker = object["review_digest"] as? String, marker.hasPrefix(prefix), marker.hasSuffix(">"),
              let index = UInt64(marker.dropFirst(prefix.count).dropLast()), marker == "\(prefix)\(index)>"
        else { return body }
        let hex = String(index, radix: 16)
        object["review_digest"] = String(repeating: "0", count: 64 - hex.count) + hex
        return try JSONSerialization.data(withJSONObject: object)
    }
}

struct CatalogReviewFieldGrammarTests {
    private struct Recording: Decodable {
        let name: String
        let reply: String

        private enum CodingKeys: String, CodingKey { case name = "case", reply = "reply_bytes" }
    }

    private static func pinnedBody(_ file: String, _ name: String) throws -> [String: Any] {
        let url = CatalogReviewFixtureInventory.reviewDirectory.appendingPathComponent(file)
        let recordings = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: url))
        let recording = try #require(recordings.first { $0.name == name })
        let frame = try #require(try JSONSerialization.jsonObject(with: Data(recording.reply.utf8)) as? [String: Any])
        let body = try #require(frame["result"] as? [String: Any])
        let data = try CatalogReviewFixtureBody.restoringDigest(in: JSONSerialization.data(withJSONObject: body))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func decode(_ body: [String: Any]) throws -> CatalogReview {
        try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
    }

    @Test func reviewDigestRejectsAnythingOtherThanLowercaseSHA256Hex() throws {
        var body = try Self.pinnedBody("subject-titles.json", "titled")
        let original = try Self.decode(body)
        #expect(original.identity.digest == "5cb8f1243184c282f87a98ea28b80b39edf7dd49c775da9dfd2c3bd28ee49d55")
        // Derived: reject incorrect lengths, uppercase, non-hex and redaction markers.
        for invalid in [String(repeating: "a", count: 63), String(repeating: "a", count: 65),
                        String(repeating: "A", count: 64), String(repeating: "g", count: 64), "<review-digest-1>"] {
            body["review_digest"] = invalid
            #expect(throws: CatalogReview.ShapeError.invalid("review.review_digest")) { try Self.decode(body) }
        }
    }

    @Test func archiveDigestMustBeValidOnEachSideOfAnUpdate() throws {
        let body = try Self.pinnedBody("compare.json", "prepare-update")
        let review = try Self.decode(body)
        try #require(review.update?.rows.count == 1)
        // Derived: corrupt only one side at a time; the other archive still matches the recording.
        for side in ["from", "to"] {
            var variant = body
            var update = try #require(body["update"] as? [String: Any])
            var rows = try #require(update["rows"] as? [[String: Any]])
            try #require(rows.count == 1)
            var archive = try #require(rows[0][side] as? [String: Any])
            archive["archive_sha256"] = String(repeating: "G", count: 64)
            rows[0][side] = archive
            update["rows"] = rows
            variant["update"] = update
            #expect(throws: CatalogReview.ShapeError.invalid("update.rows.\(side).archive_sha256")) { try Self.decode(variant) }
        }
    }

    @Test func matchingMalformedSourceDigestsCannotEstablishAnAssociation() throws {
        var body = try Self.pinnedBody("phone.json", "phone-prepare-cto")
        let review = try Self.decode(body)
        try #require(review.sources.count == 2)
        var sections = try #require(body["sections"] as? [[String: Any]])
        try #require(!sections.isEmpty)
        var facts = try #require(sections[0]["facts"] as? [[String: Any]])
        try #require(!facts.isEmpty)
        var flow = try #require(facts[0]["flow"] as? [String: Any])
        var descriptor = try #require(flow["source"] as? [String: Any])
        var sources = try #require(body["sources"] as? [[String: Any]])
        let ref = try #require(descriptor["source_ref"] as? String)
        let index = try #require(sources.firstIndex { ($0["source_ref"] as? String) == ref })

        // Derived: both descriptors agree, but a matching pair of malformed hashes is still invalid.
        let invalid = String(repeating: "q", count: 64)
        descriptor["sha256"] = invalid
        flow["source"] = descriptor
        facts[0]["flow"] = flow
        sections[0]["facts"] = facts
        body["sections"] = sections
        sources[index]["sha256"] = invalid
        body["sources"] = sources
        #expect(throws: CatalogReview.ShapeError.invalid("flow.source.sha256")) { try Self.decode(body) }
    }

    @Test func providerNeedsCannotMoveToAnotherPackageVersionOrConsumer() throws {
        for plugin in [false, true] {
            let name = plugin ? "phone-prepare-plugin-api-key" : "phone-prepare-flow-watch"
            var body = try Self.pinnedBody("phone-key-provider.json", name)
            let need = try #require((body["needs"] as? [[String: String]])?.first)
            try #require(try Self.decode(body).connections.count == 1)
            for (key, value) in [("package", "@example/different"), ("version", "1.0.1"),
                                 ("consumer", plugin ? "basal" : "plexus"), ("consumer", "unknown"),
                                 ("provider", "mcp"), ("provider", "UPPER"), ("provider", String(repeating: "a", count: 65)),
                                 ("resource", "https://example.test/mcp")] {
                var invalid = need
                invalid[key] = value
                body["needs"] = [invalid]
                #expect(throws: CatalogReview.ShapeError.self) { try Self.decode(body) }
            }
            body["needs"] = [need, need]
            #expect(throws: CatalogReview.ShapeError.invalid("needs")) { try Self.decode(body) }
            if plugin {
                body["needs"] = []
                #expect(throws: CatalogReview.ShapeError.invalid("needs")) { try Self.decode(body) }
                var different = need
                different["provider"] = "other"
                body["needs"] = [different]
                #expect(throws: CatalogReview.ShapeError.invalid("needs")) { try Self.decode(body) }
            }
        }
    }

    @Test func aFlowCanNeedSeveralProvidersButOnlyOneReviewReference() throws {
        var body = try Self.pinnedBody("phone-key-provider.json", "phone-prepare-flow-watch")
        let original = try #require((body["needs"] as? [[String: String]])?.first)
        var needs = (0..<16).map { index in
            var need = original
            need["provider"] = "provider.\(index)"
            return need
        }
        body["needs"] = needs
        #expect(try Self.decode(body).connectionGroups.count == 16)
        body["needs"] = needs + [original]
        #expect(throws: CatalogReview.ShapeError.invalid("needs")) { try Self.decode(body) }
        needs[0]["connect_ref"] = "different-install"
        body["needs"] = needs
        #expect(throws: CatalogReview.ShapeError.invalid("needs")) { try Self.decode(body) }
    }

    @Test func bothConsumersShareOneConnectionWithoutLosingTheirPackageBindings() throws {
        typealias Rows = [[String: Any]]
        var body = try Self.pinnedBody("phone-key-provider.json", "phone-prepare-plugin-api-key")
        let flow = try Self.pinnedBody("phone-key-provider.json", "phone-prepare-flow-watch")
        for key in ["packages", "sections", "sources", "needs"] {
            let pluginRows = try #require(body[key] as? Rows)
            let flowRows = try #require(flow[key] as? Rows)
            body[key] = pluginRows + flowRows
        }
        var needs = try #require(body["needs"] as? Rows)
        try #require(needs.count == 2)
        needs[1]["connect_ref"] = needs[0]["connect_ref"]
        needs[1]["provider"] = needs[0]["provider"]
        body["needs"] = needs
        let review = try Self.decode(body)
        #expect(review.connections.map(\.consumer) == ["plexus", "basal"])
        try #require(review.connectionGroups.count == 1)
        #expect(review.connectionGroups[0].packages.map(\.name) == ["@cortexkit/plugin-api-key", "@example/flow-watch"])
    }

    @Test func aBrowserSignInNamesExactlyTheReviewedServer() throws {
        typealias Object = [String: Any]
        let body = try Self.pinnedBody("sections.json", "phone-plugin-from-server")
        let review = try Self.decode(body)
        let address = "https://Mcp.example.com/Team-A/mcp"
        try #require(review.connections.map(\.need.resource) == [address])
        let sections = try #require(body["sections"] as? [Object])
        let facts = try #require(sections.first?["facts"] as? [Object])
        let connector = try #require(facts.first?["connector"] as? Object)
        try #require(connector["url"] as? String == address)
        // The two copies of the need still agree. Neither may name a
        // different address than the connector on the review page.
        for changed in [address + "/", "https://Mcp.example.com/Team-B/mcp", "https://mcp.example.com/Team-A/mcp"] {
            var copy = body, edited = sections, plugins = facts, server = connector
            server["url"] = changed
            plugins[0]["connector"] = server
            edited[0]["facts"] = plugins
            copy["sections"] = edited
            #expect(throws: CatalogReview.ShapeError.invalid("plexus.fact.needs")) { try Self.decode(copy) }
        }
        // A review can also disagree at the join between the plugin's
        // section and the connection handle on the enclosing review.
        var top = try #require(body["needs"] as? [Object])
        var inner = try #require(facts[0]["needs"] as? [Object])
        var copy = body, edited = sections, plugins = facts, server = connector
        let composed = address + "/caf\u{e9}"
        server["url"] = composed
        inner[0]["resource"] = composed
        plugins[0]["connector"] = server
        plugins[0]["needs"] = inner
        edited[0]["facts"] = plugins
        copy["sections"] = edited
        top[0]["resource"] = composed
        copy["needs"] = top
        #expect(try Self.decode(copy).connections.count == 1)
        top[0]["resource"] = address + "/cafe\u{301}"
        copy["needs"] = top
        #expect(throws: CatalogReview.ShapeError.invalid("needs")) { try Self.decode(copy) }
    }

    @Test func subjectTitleUsesTheCatalogGrammarAndMayBeOmitted() throws {
        var body = try Self.pinnedBody("subject-titles.json", "titled")
        #expect(try Self.decode(body).subject.title == "Alpha")
        let untitled = try Self.pinnedBody("subject-titles.json", "untitled")
        #expect(try Self.decode(untitled).subject.title == nil)
        var subject = try #require(body["subject"] as? [String: Any])
        // Derived: the size limit counts UTF-8 bytes, not characters.
        let limit = String(repeating: "é", count: 32)
        subject["title"] = limit
        body["subject"] = subject
        #expect(try Self.decode(body).subject.title == limit)
        let malformed: [Any] = ["", " Alpha", "Alpha ", "Al\npha", "Al\u{202E}pha", "Al\u{2028}pha",
                                String(repeating: "é", count: 33), NSNull(), 17]
        for title in malformed {
            subject["title"] = title
            body["subject"] = subject
            #expect(throws: CatalogReview.ShapeError.invalid("subject.title")) { try Self.decode(body) }
        }
    }
}

extension CatalogReviewWireTests {
    @Test func addingAConnectorCarriesTheSelectedIDsAndRefusalsStayDistinct() throws {
        let rows = try Self.cases(in: "plugin-update-connector-added.json")
        try #require(rows.count == 3)
        let review = try rows[0].review()
        let target = CatalogReview.DirectTarget(change: .update(name: "@cortexkit/plugin-linear", version: "2.0.0"),
                                                kind: .plugin, installedVersion: "1.0.0")
        let changes = try Self.actions(review)
        #expect(!changes.keepsAccess && changes.connectionChanges.count == 2)
        #expect(review.connections.map(\.need.resource) == ["https://mcp.linear.app/mcp"])
        #expect(review.picks.map(\.key) == ["alfonsos"])
        let picks = ["alfonsos": ["agent_0000000000000001"]]
        let decision = try review.decision(for: target, selections: picks, nowMilliseconds: 1)
        let submitted = try rows[1].params
        let key = try #require(submitted["request_key"] as? String)
        let expected = try Self.object(CatalogReviewFixtureBody.restoringDigest(in: JSONSerialization.data(withJSONObject: submitted)))
        #expect(NSDictionary(dictionary: decision.applyRequest(makeRequestKey: { key }).params).isEqual(to: expected))
        #expect(try CatalogReviewOutcome.receipt(rows[1].body()) == .applied(generation: 8))
        #expect(try rows[2].method == "catalog.card_status")
        #expect(try FedOperation(rawValue: rows[2].method) == nil)
        #expect(try Self.recordedResult(rows[2])["selections"] as? [String: [String: [String]]] == ["plexus": picks])
        for (scenario, code) in [("replaces-mismatch", "consumer_refused"), ("replaced-unreadable", "consumer_unavailable")] {
            let frames = try Self.cases(in: "plugin-update-\(scenario).json")
            try #require(frames.count == 1)
            let refusal = try frames[0].refusal()
            #expect(refusal.code == code)
            guard case .object(let fields)? = refusal.detail else { Issue.record("Missing refusal detail"); return }
            #expect((fields["retryable"] == .bool(true)) == (code == "consumer_unavailable"))
        }
    }

}

/// A paired phone reviewing the Linear plugin update. These examples
/// name the installed package the reviewed version replaces.
extension CatalogReviewWireTests {
    private static let consumerReplacesDirectory = Inventory.fixturesDirectory
        .appendingPathComponent("catalog-consumer-replaces-v1.1", isDirectory: true)

    private static func consumerReplaces(_ file: String) throws -> [Recording] {
        let data = try Data(contentsOf: consumerReplacesDirectory.appendingPathComponent(file))
        return try JSONDecoder().decode([Recording].self, from: data)
    }

    /// Rebuilds a recorded request with the phone's own request builders and
    /// compares it with the recorded bytes as JSON values.
    private static func expectPhoneSends(_ recording: Recording, in file: String) throws {
        let (method, params) = try buildRequest(from: recording)
        let body = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                       callerDirectory: "/unused", method: method).jsonData()
        let sent = try JSONSerialization.data(withJSONObject: ["method": method, "params": object(body)])
        let decoder = JSONDecoder()
        // Recorded before a phone could say with `accepts` all the newer forms of a review that it reads now.
        var recorded = try object(Data(recording.request.utf8))
        if var params = recorded["params"] as? [String: Any],
           [FedOperation.catalogReviewPrepare.rawValue, FedOperation.catalogReviewGet.rawValue].contains(method) {
            #expect(Set(params["accepts"] as? [String] ?? []).isSubset(of: CatalogReviewRequest.acceptedFeatures), "\(file):\(recording.name)")
            params["accepts"] = CatalogReviewRequest.acceptedFeatures
            recorded["params"] = params
        }
        let expected = try decoder.decode(FedJSONValue.self, from: JSONSerialization.data(withJSONObject: recorded))
        #expect(try decoder.decode(FedJSONValue.self, from: sent) == expected, "\(file):\(recording.name)")
        #expect(FedManagementClient.moduleOverrides[method] == "entorhinal", "\(file):\(recording.name)")
    }

    /// Checks the recorded Linear 1.0.0 to 2.0.0 review: the server address
    /// moves from the SSE endpoint to the MCP endpoint, so both the `url` row
    /// and the `mcp` sign-in change, and the review needs the new sign-in.
    private static func expectLinearUpdate(_ review: CatalogReview) throws {
        let mcp = "https://mcp.linear.app/mcp", sse = "https://mcp.linear.app/sse"
        #expect(review.subject.package.name == "@cortexkit/plugin-linear" && review.subject.package.version == "2.0.0")
        guard case .plugins(let facts) = try #require(review.sections.first).content else {
            Issue.record("Expected the Service Connections plugin section")
            return
        }
        let fact = try #require(facts.first)
        #expect(facts.count == 1)
        let update = try #require(fact.update)
        #expect(update.fromVersion == "1.0.0" && !update.keepsAccess && update.actions.isEmpty)
        #expect(update.rows.map(\.label) == ["url"])
        #expect(update.rows.first?.change == .changed)
        #expect(update.rows.first?.before == sse && update.rows.first?.after == mcp)
        #expect(update.connectionChanges.count == 1)
        guard case .signIn(let kind, let before, let after)? = update.connectionChanges.first else {
            Issue.record("Expected a changed sign-in row")
            return
        }
        #expect(kind == .changed)
        #expect(before?.provider == "mcp" && before?.resource == sse)
        #expect(after.provider == "mcp" && after.resource == mcp)
        #expect(fact.needs == [after])
        #expect(review.connections.map(\.need) == [after])
        #expect(review.connections.map(\.consumer) == ["plexus"])
        #expect(fact.connector?.url == mcp)
        try approvable(review)
    }

    @Test func recordedConsumerReplacesUpdateIsApprovableAndApplies() throws {
        let file = "phone-update.json"
        let recordings = try Self.consumerReplaces(file)
        try #require(recordings.map(\.name) == ["phone-prepare", "phone-apply", "phone-status"])
        for recording in recordings {
            #expect(recording.outcome == "response")
            try Self.expectPhoneSends(recording, in: file)
        }
        let prepare = recordings[0], apply = recordings[1], status = recordings[2]
        let review = try prepare.review()
        try Self.expectLinearUpdate(review)

        // The apply names the prepared review, and the status read asks after
        // the same request key.
        let prepared = try Self.object(prepare.body())
        let applyParams = try apply.params
        #expect(applyParams["review_id"] as? String == prepared["review_id"] as? String)
        #expect(applyParams["review_digest"] as? String == prepared["review_digest"] as? String)
        let key = try #require(applyParams["request_key"] as? String)
        let target = CatalogReview.DirectTarget(change: .update(name: "@cortexkit/plugin-linear", version: "2.0.0"),
                                                kind: .plugin, installedVersion: "1.0.0")
        let decision = try review.decision(for: target, selections: [:], nowMilliseconds: 100)
        let sent = decision.applyRequest(makeRequestKey: { key })
        #expect(sent.params["review_id"] as? String == review.identity.id)
        #expect(sent.params["request_key"] as? String == key)
        #expect(try CatalogReviewOutcome.receipt(apply.body()) == .applied(generation: 8))
        #expect(try status.params as? [String: String] == ["request_key": key])
        #expect(try CatalogReviewOutcome.status(status.body()) == .applied(generation: 8))
    }

    @MainActor @Test func recordedConsumerReplacesRefusalsUseTheExistingOutcomes() throws {
        typealias Recovery = CatalogReviewDecisionModel.Recovery
        let nullUpdate = try Self.consumerReplaces("phone-null-update.json")
        #expect(nullUpdate.map(\.name) == ["phone-prepare-refused"])
        let violation = try #require(nullUpdate.first)
        try Self.expectPhoneSends(violation, in: "phone-null-update.json")
        #expect(violation.outcome == "error")
        let contract = try violation.refusal()
        #expect(contract.kind == .consumerContractViolation)
        #expect(Recovery(refusal: contract, otherwise: .checkAgain) == .tryAgain)
        #expect(contract.explanation(on: "Studio") == "Couldn’t check.")

        let mismatchFile = "phone-replaces-mismatch.json"
        let mismatch = try Self.consumerReplaces(mismatchFile)
        try #require(mismatch.map(\.name) == ["phone-prepare-refused"])
        try Self.expectPhoneSends(mismatch[0], in: mismatchFile)
        #expect(mismatch[0].outcome == "error")
        let refused = try mismatch[0].refusal()
        #expect(refused.code == "consumer_refused")
        guard case .object(let fields)? = refused.detail else {
            Issue.record("Missing reason for the refused plugin update")
            return
        }
        // This refusal carries a list of package-specific reasons, not the
        // retryable refusal's top-level reason. Preserve the list verbatim.
        let reply = try Self.object(Data(mismatch[0].reply.utf8))
        let detail = try #require(reply["detail"] as? [String: Any])
        let reasons = try #require(detail["refusals"] as? [[String: String]])
        #expect(reasons.map { $0["package"] } == ["@cortexkit/plugin-linear"])
        let bytes = try JSONSerialization.data(withJSONObject: reasons)
        #expect(try fields["refusals"] == JSONDecoder().decode(FedJSONValue.self, from: bytes))
        #expect(refused.replacementID == nil)
        #expect(refused.explanation(on: "Studio") == "Couldn’t check.")

        let file = "phone-replaced-package-unavailable.json"
        let recordings = try Self.consumerReplaces(file)
        #expect(recordings.count == 13)
        var reviewed: [String: CatalogReview] = [:]
        for recording in recordings {
            try Self.expectPhoneSends(recording, in: file)
            switch (FedOperation(rawValue: try recording.method), recording.outcome) {
            case (.catalogReviewPrepare, "response"):
                let review = try recording.review()
                try Self.expectLinearUpdate(review)
                let id = try #require(try Self.object(recording.body())["review_id"] as? String)
                reviewed[id] = review
            case (.catalogReviewPrepare, "error"), (.catalogReviewApplyChecked, "error"):
                // A retryable refusal on prepare or apply offers to try again.
                let refusal = try recording.refusal()
                #expect(refusal.kind == .consumerUnavailable, "\(recording.name)")
                #expect(Recovery(refusal: refusal, otherwise: .checkAgain) == .tryAgain, "\(recording.name)")
                guard case .object(let detail)? = refusal.detail else {
                    Issue.record("Expected refusal detail in \(recording.name)")
                    continue
                }
                #expect(detail["retryable"] == .bool(true), "\(recording.name)")
                #expect(detail["reason"] == .string("replaced_package_unavailable"), "\(recording.name)")
            case (.catalogReviewApplyChecked, "response"):
                #expect(try CatalogReviewOutcome.receipt(recording.body()) == .applied(generation: 8), "\(recording.name)")
            case (.catalogReviewStatus, "response"):
                let expected: CatalogReviewOutcome = recording.name.hasSuffix("-refused")
                    ? .refused(code: "consumer_unavailable") : .applied(generation: 8)
                #expect(try CatalogReviewOutcome.status(recording.body()) == expected, "\(recording.name)")
            default:
                Issue.record("Unexpected recording \(recording.name)")
            }
        }
        #expect(reviewed.count == 4)

        // Each apply names a review prepared earlier in the same file, and each
        // status read asks after a key an apply sent.
        let applies = try recordings.filter { try $0.method == FedOperation.catalogReviewApplyChecked.rawValue }
        let keys = try applies.map { try #require($0.params["request_key"] as? String) }
        #expect(Set(keys).count == 4)
        for apply in applies {
            let id = try #require(try apply.params["review_id"] as? String)
            #expect(reviewed[id] != nil, "\(apply.name)")
        }
        let statuses = try recordings.filter { try $0.method == FedOperation.catalogReviewStatus.rawValue }
        #expect(try Set(statuses.map { try #require($0.params["request_key"] as? String) }) == Set(keys))
        // The recovery after the refused key replaces the refused review.
        let replacement = try #require(recordings.first { $0.name == "phone-replacement-prepare-after-refusal" })
        #expect(try replacement.params["replaces"] as? String == "<review-1>")
    }
}
