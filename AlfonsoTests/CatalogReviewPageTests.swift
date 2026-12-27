import AvatarKit
import Foundation
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized) struct CatalogReviewPageTests {
    private struct Recording: Decodable {
        let name: String
        let request: String
        let reply: String

        private enum CodingKeys: String, CodingKey { case name = "case", request = "request_bytes", reply = "reply_bytes" }

        func body() throws -> Data {
            let frame = try #require(JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any])
            let method = try #require(frame["method"] as? String)
            return try CatalogReviewFixtureBody.decode(Data(reply.utf8), method: method)
        }

        func reviewBody() throws -> Data { try CatalogReviewFixtureBody.restoringDigest(in: body()) }

        func refusal() throws -> ManagementCallError {
            try #require(throws: ManagementCallError.self) { try body() }
        }
    }

    private static let flow = ("refusals.json", "prepare-flow")
    private static let picks = ("sections.json", "phone-install-with-picks")
    private static let ability = ("sections.json", "phone-ability")
    private static let cto = ("phone.json", "phone-prepare-cto")
    private static let sharedPicks = ("plugin-picks-packages.json", "phone-shared-and-single-prepare")

    private static func recording(_ ref: (String, String)) throws -> Recording {
        let file = CatalogReviewFixtureInventory.reviewDirectory.appendingPathComponent(ref.0)
        let recordings = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: file))
        return try #require(recordings.first { $0.name == ref.1 })
    }

    nonisolated private static let flowAccessCases = ["unchanged", "unchanged-get", "wider", "wider-get", "clear", "clear-get",
                                                      "unchecked", "unchecked-get", "prepare-with-asks", "get-with-asks",
                                                      "prepare-without-asks", "get-without-asks"]

    private static let flowAccessDirectory = CatalogReviewFixtureInventory.fixturesDirectory
        .appendingPathComponent("catalog-flow-asks-v1.1", isDirectory: true)
    private static let dataLoss = "This automation will erase its saved data the first time it runs after the update."
    private static let unchecked = "We couldn’t check what access changes in this version."
    private static let unknownGrowth = "This automation requests additional access that Alfonso can’t describe."

    private static func flowAccessRecording(_ name: String) throws -> Recording {
        let file = name.hasSuffix("-asks") ? "update-empty.json" : "access.json"
        let rows = try JSONDecoder().decode([Recording].self, from: Data(contentsOf: flowAccessDirectory.appendingPathComponent(file)))
        return try #require(rows.first { $0.name == name })
    }

    @Test(arguments: CatalogReviewPageTests.flowAccessCases)
    func flowUpdateAccessRecordingsDrawAndGateTheDecision(_ name: String) async throws {
        let recording = try Self.flowAccessRecording(name)
        let body = try recording.reviewBody()
        let review = try CatalogReview.decode(body)
        let isGet = name.hasSuffix("-get") || name.hasPrefix("get-")
        let fixture: Fixture
        if isGet {
            let refusal = ManagementModuleSource(moduleID: "entorhinal", prefrontalModuleID: "prefrontal").attributing(
                FedFailure.moduleError(code: "review_replaced", message: "Review replaced",
                    detail: .object(["review_id": .string(review.identity.id)])))
            fixture = try Fixture(reference: body, prepare: .failure(refusal), installedVersion: "1.0.0")
            await fixture.computer.setGetReply(body)
        } else {
            fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: "1.0.0")
        }
        try await fixture.open()
        defer { fixture.model.close() }
        if isGet {
            try await readTestProgress("The replacement review was not read") {
                if case .ready = fixture.model.state { return true }
                return false
            }
        }
        guard case .ready(let ready) = fixture.model.state else {
            Issue.record("Expected a readable flow update")
            return
        }
        #expect(ready.review == review)
        #expect(await fixture.computer.methods == (isGet ? ["catalog.review_prepare", "catalog.review_get"] : ["catalog.review_prepare"]))

        let clears = name.hasPrefix("clear")
        let wider = name.hasPrefix("wider")
        let unchecked = name.hasPrefix("unchecked")
        let enabled = !wider && !clears && !unchecked
        let expected = if wider { Self.recordedWiderLines }
            else if unchecked { [Self.unchecked] }
            else if clears { [Self.dataLoss, "No additional access."] }
            else { ["No additional access."] }
        guard case .flows(let facts) = try #require(review.sections.first).content else {
            Issue.record("Expected the Automations section")
            return
        }
        let update = try #require(facts.first?.fields.update)
        #expect(update.access?.wider == (unchecked ? nil : wider))
        #expect(update.access?.clearsValues == (unchecked ? nil : clears))
        #expect(update.access?.growth.count == (unchecked ? nil : wider ? 27 : 0))
        #expect(Self.labels(Self.content().flowUpdateAccess(update.access)) == expected)

        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let boxes = page.boxes(Self.content().layout)
        let labels = Self.labels([boxes.content])
        let start = try #require(labels.firstIndex(of: expected[0]))
        #expect(Array(labels[start...].prefix(expected.count)) == expected)
        let updateControl = try #require(Self.buttons([boxes.footer]).first { $0.accessibilityLabel == "Update, then verify it’s you" })
        #expect(updateControl.isEnabled == enabled)
        #expect(fixture.model.canApprove == enabled)
        if enabled {
            let target = fixture.offer.target
            #expect(try review.decision(for: target, selections: [:], nowMilliseconds: fixture.clock.now).target == target)
        }
        if !enabled {
            #expect(fixture.model.approve(displayed: fixture.model.displayID) == nil)
            #expect(!(await fixture.computer.methods.contains("catalog.review_apply_checked")))
        }
    }

    @Test(arguments: HistoricalFlowUpdateCase.all)
    func historicalFlowUpdateIsReadableButCannotBeApproved(_ sample: HistoricalFlowUpdateCase) async throws {
        let body = try Self.recording((sample.file, sample.name)).reviewBody()
        let review = try CatalogReview.decode(body)
        let package = try #require(review.packages.first { $0.package == review.subject.package })
        let baseline = try #require(package.fromVersion)
        #expect(package.package.name == HistoricalFlowUpdateCase.package)
        #expect(package.status == .updated)
        if sample.file == "dependency-flow-update.json" {
            #expect(package.parents == ["@example/persona-cto"])
        }

        let flowFacts = review.sections.flatMap { section -> [CatalogReview.FlowFact] in
            guard case .flows(let facts) = section.content else { return [] }
            return facts
        }
        let flow = try #require(flowFacts.first { $0.package == package.package })
        let update = try #require(flow.fields.update)
        #expect(update.access == nil)

        let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: baseline)
        try await fixture.open()
        defer { fixture.model.close() }
        guard case .ready(let ready) = fixture.model.state else {
            Issue.record("Expected the recorded review to open: \(sample)")
            return
        }
        #expect(ready.review == review)

        // Fill required picks so missing selections cannot explain the refusal.
        let selections = Dictionary(uniqueKeysWithValues: review.picks.map { pick in
            (pick.key, pick.options.prefix(pick.min).map(\.id))
        })
        #expect(try review.checkedSelections(selections) == selections)
        fixture.model.setSelections(selections, displayed: fixture.model.displayID)

        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let boxes = page.boxes(Self.content().layout)
        let labels = Self.labels([boxes.content])
        #expect(labels.contains(flow.fields.title))
        #expect(labels.contains(Self.unchecked))
        let button = try #require(Self.buttons([boxes.footer]).first { $0.accessibilityLabel == "Update, then verify it’s you" })
        #expect(!button.isEnabled)
        #expect(!fixture.model.canApprove)
        #expect(throws: CatalogReview.ShapeError.invalid("flow.update.access")) {
            try review.decision(for: fixture.offer.target, selections: selections, nowMilliseconds: fixture.clock.now)
        }

        let approval = fixture.model.approve(displayed: fixture.model.displayID)
        #expect(approval == nil)
        await approval?.value
        #expect(await fixture.computer.methods == ["catalog.review_prepare"])
    }

    private static let recordedWiderLines = [
        "New access",
        unknownGrowth,
        "Can wake example during Do not disturb.",
        "Can use example on behalf of another Fonso.",
        "Can start when example reports an event.",
        "Can read facts about Fonsos.",
        "Can read facts about example.",
        "Can read the private text of facts.",
        unknownGrowth, unknownGrowth,
        "Can mark notices as needing attention.",
        "Can send notices to the owner.",
        "Can use a new operation: example",
        "Can spend money on model calls with example",
        "Can now change data with example",
        "Can send private content to another model provider: example",
        "Can mention additional Fonsos in example.",
        "Can access an additional folder: example",
        "Has more access to this folder: example",
        "Can now write to this folder: example",
        "Can use an additional key.",
        "Can use a key for more types of requests.",
        unknownGrowth, unknownGrowth, unknownGrowth, unknownGrowth,
        "Can contact another site: example",
        unknownGrowth,
    ]

    @Test func legacyKeeperRepliesAreNotCatalogV2Reviews() throws {
        struct LegacyRecording: Decodable {
            let name: String
            let reply: String
            enum CodingKeys: String, CodingKey { case name = "case", reply = "reply_bytes" }
        }
        let file = Self.flowAccessDirectory.appendingPathComponent("keeper-v2-changed.json")
        let rows = try JSONDecoder().decode([LegacyRecording].self, from: Data(contentsOf: file))
        #expect(rows.map(\.name) == ["with-asks", "without-asks"])
        for row in rows {
            let object = try Self.object(Data(row.reply.utf8))
            let result = try #require(object["result"] as? [String: Any])
            let body = try JSONSerialization.data(withJSONObject: result)
            #expect(throws: CatalogReview.ShapeError.unknownMember("review.presence")) { try CatalogReview.decode(body) }
        }
    }

    @Test func flowInstallsAndPluginUpdatesDoNotNeedAFlowAccessComparison() async throws {
        let flow = try Self.recording(Self.flow).reviewBody()
        let plugin = try JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview("update-action-rows"))
        for (body, baseline, action) in [(flow, nil, "Install"), (plugin, "1.0.0", "Update")] as [(Data, String?, String)] {
            let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: baseline)
            try await fixture.open()
            defer { fixture.model.close() }
            #expect(fixture.model.canApprove)
            let sheet = fixture.sheet()
            let page = try #require(sheet.topViewController as? CatalogReviewPage)
            let boxes = page.boxes(Self.content().layout)
            #expect(!Self.labels([boxes.content]).contains(Self.unchecked))
            let button = try #require(Self.buttons([boxes.footer]).first { $0.accessibilityLabel == "\(action), then verify it’s you" })
            #expect(button.isEnabled)
        }
    }

    enum MalformedFlowAccess: CaseIterable {
        case widerWithNoGrowth, notWiderWithGrowth, emptyItem, duplicatePair, unsortedPairs
    }

    @Test(arguments: MalformedFlowAccess.allCases)
    func malformedFlowUpdateAccessCannotReachTheDecision(_ mutation: MalformedFlowAccess) async throws {
        let row = ["kind": "root_added", "item": "~/Work/one"]
        let (wider, growth, key): (Bool, [[String: String]], String) = switch mutation {
        case .widerWithNoGrowth: (true, [], "wider")
        case .notWiderWithGrowth: (false, [row], "wider")
        case .emptyItem: (true, [["kind": "root_added", "item": ""]], "growth.item")
        case .duplicatePair: (true, [row, row], "growth")
        case .unsortedPairs: (true, [["kind": "root_added", "item": "~/Work/two"], row], "growth")
        }
        let reference = try Self.flowAccessRecording("unchanged").reviewBody()
        let changed = try CatalogReviewFixtureBody.replacingFlowAccess(in: reference,
            with: ["wider": wider, "growth": growth, "clears_values": false])
        let error = CatalogReview.ShapeError.invalid("flow.update.access.\(key)")
        #expect(throws: error) { try CatalogReview.decode(changed) }
        let fixture = try Fixture(reference: reference, prepare: .success(changed), installedVersion: "1.0.0")
        try await fixture.open()
        defer { fixture.model.close() }
        #expect(fixture.model.state == .failed(.invalid(error), .checkAgain))
        #expect(!fixture.model.canApprove)
        #expect(fixture.model.approve(displayed: fixture.model.displayID) == nil)
        #expect(await fixture.computer.methods == ["catalog.review_prepare"])
    }

    @Test func hostedFlowUpdateShowsAccessAndDataLossEvenWhenDisabled() async throws {
        let unchanged = try Self.flowAccessRecording("unchanged").reviewBody()
        let clear = try Self.flowAccessRecording("clear").reviewBody()
        let changes = [
            ["kind": "claims_added", "item": #"{"agent":"$self","source_kind":"task"}"#],
            ["kind": "digest_louder", "item": "wake"],
            ["kind": "root_added", "item": "~/Work/Reports"],
            ["kind": "web_method_added", "item": "api.example.com POST"],
        ]
        let wider = try CatalogReviewFixtureBody.replacingFlowAccess(in: unchanged,
            with: ["wider": true, "growth": changes, "clears_values": false])
        let widerAndClears = try CatalogReviewFixtureBody.replacingFlowAccess(in: clear,
            with: ["wider": true, "growth": changes, "clears_values": true])
        let unknown = try CatalogReviewFixtureBody.replacingFlowAccess(in: unchanged,
            with: ["wider": true, "growth": [["kind": "future_kind", "item": "example"]], "clears_values": false])
        let growth = [
            "New access",
            "Requests a claim for task for the Fonso running this automation. Agent Coordination does not act on this claim.",
            "Can wake a Fonso to deliver a summary.", "Can access an additional folder: ~/Work/Reports",
            "Can now use POST on api.example.com",
        ]
        let cases = [
            ("flow-update-safe", unchanged, true, ["No additional access."]),
            ("flow-update-wider", wider, false, ["Catalog fixture can do more after this update"] + growth.dropFirst()
                + ["Allow more access for Catalog fixture"]),
            ("flow-update-reset", clear, false, [Self.dataLoss, "No additional access."]),
            ("flow-update-wider-reset", widerAndClears, false, [Self.dataLoss] + growth),
            ("flow-update-absent", try Self.flowAccessRecording("unchecked").reviewBody(), false, [Self.unchecked]),
            ("flow-update-unknown", unknown, false, ["New access", Self.unknownGrowth]),
        ]
        for (name, body, enabled, expected) in cases {
            let review = try CatalogReview.decode(body)
            let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: "1.0.0")
            let target = fixture.offer.target
            if enabled {
                #expect(try review.decision(for: target, selections: [:], nowMilliseconds: 100).target == target)
            } else {
                #expect(throws: CatalogReview.ShapeError.invalid("flow.update.access")) {
                    try review.decision(for: target, selections: [:], nowMilliseconds: 100)
                }
            }
            try await fixture.open()
            defer { fixture.model.close() }
            let title = "Update, then verify it’s you"
            try await Self.withHostedSheet(fixture, category: .large, button: title) { window, _, page in
                let labels = Self.text(in: page)
                let start = try #require(labels.firstIndex(of: expected[0]))
                #expect(Array(labels[start...].prefix(expected.count)) == expected)
                #expect(try Self.control(title, in: page).isEnabled == enabled)
                await WatchTestSupport.settle()
                try Self.capture(window, name, category: .large)
            }
            #expect(await fixture.computer.methods == ["catalog.review_prepare"])
        }
    }

    /// More access for an automation has its own tick. An update needs every such tick, and another review starts without them.
    @Test func newAccessOfAnUpdatedFlowNeedsItsTick() async throws {
        let access: [String: Any] = ["wider": true, "growth": [["kind": "op_added", "item": "plexus.github_read"]], "clears_values": false]
        let body = try CatalogReviewFixtureBody.replacingFlowAccess(in: Self.flowAccessRecording("unchanged").reviewBody(), with: access)
        let review = try CatalogReview.decode(body)
        let flow = try #require(review.flowsGainingAccess?.first)
        let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: "1.0.0")
        try await fixture.open()
        defer { fixture.model.close() }
        let page = try #require(fixture.sheet().topViewController as? CatalogReviewPage)
        func drawn() throws -> (labels: [String], tick: UIControl, update: UIControl, note: Bool) {
            let boxes = page.boxes(Self.content().layout)
            let controls = Self.buttons([boxes.content, boxes.footer])
            return (Self.labels([boxes.content]), try #require(controls.first { $0.accessibilityLabel == "Allow more access for Catalog fixture" }),
                    try #require(controls.first { $0.accessibilityLabel == "Update, then verify it’s you" }),
                    Self.labels([boxes.footer]).contains("Allow the new access above first."))
        }
        let before = try drawn()
        #expect(before.labels.contains("Can use a new operation of Service Connections: github read"))
        #expect(!before.labels.contains("No additional access.") && !before.labels.contains("New access"))
        #expect(!before.update.isEnabled && before.note && !before.tick.accessibilityTraits.contains(.selected))
        #expect(fixture.model.approve(displayed: fixture.model.displayID) == nil)
        #expect(throws: CatalogReview.ShapeError.invalid("flow.update.access")) {
            try review.decision(for: fixture.offer.target, selections: [:], nowMilliseconds: 100)
        }

        let other = try CatalogReview.decode(Self.recording(Self.cto).reviewBody()).subject.package
        fixture.model.setFlowAccess(true, of: other, displayed: fixture.model.displayID)
        #expect(fixture.model.flowAccess.isEmpty, "only the flows of this review have a tick")
        let stale = fixture.model.displayID
        fixture.model.setFlowAccess(true, of: flow, displayed: stale)
        let after = try drawn()
        #expect(after.update.isEnabled && !after.note && after.tick.accessibilityTraits.contains(.selected))
        #expect(try review.decision(for: fixture.offer.target, selections: [:], flowAccess: [flow], nowMilliseconds: 100).target == fixture.offer.target)
        fixture.model.setFlowAccess(false, of: flow, displayed: stale)
        #expect(fixture.model.canApprove, "a press on the page of before doesn't count")
        fixture.model.setFlowAccess(false, of: flow, displayed: fixture.model.displayID)
        #expect(!fixture.model.canApprove)

        fixture.model.setFlowAccess(true, of: flow, displayed: fixture.model.displayID)
        await fixture.model.approve(displayed: fixture.model.displayID)?.value
        #expect(await fixture.computer.methods.contains("catalog.review_apply_checked"))
    }

    /// What the service says about an operation stands in the sentence, with the operation's exact name below it.
    @Test func aServicesOwnWordsStandAboveTheOperationsName() throws {
        let says = "Service Connections: Read issues, pull requests, comments and test results on GitHub."
        func review(_ growth: [String: Any]) throws -> CatalogReview {
            try CatalogReview.decode(CatalogReviewFixtureBody.replacingFlowAccess(in: Self.flowAccessRecording("unchanged").reviewBody(),
                with: ["wider": true, "growth": [growth], "clears_values": false]))
        }
        let lines = ["op_added": "Can use a new operation (\(says.dropLast()))", "op_mutate": "Can now change data with \(says)",
                     "op_model_spend": "Can spend money on model calls with \(says)", "delegate_added": "Can use this on behalf of another Fonso: \(says)"]
        for (kind, line) in lines {
            let review = try review(["kind": kind, "item": "plexus.github_read", "text": says])
            let labels = Self.labels(Self.content().rows(review, allowFlowAccess: { _, _ in }))
            let start = try #require(labels.firstIndex(of: line))
            #expect(labels[start + 1] == "plexus.github_read")
        }
        let long = String(repeating: "a", count: 201)
        for (kind, text) in [("root_added", says), ("op_added", " "), ("op_added", "Two\nlines"), ("op_added", "Turned \u{202E}round"), ("op_added", long)] {
            #expect(throws: CatalogReview.ShapeError.invalid("flow.update.access.growth.text")) {
                try review(["kind": kind, "item": "plexus.github_read", "text": text])
            }
        }
    }

    /// Lost data can't be allowed, and neither can access that the app has no words for.
    @Test func whatNobodyCanAllowHasNoTick() throws {
        let known = ["kind": "op_added", "item": "plexus.github_read"], unknown = ["kind": "future_kind", "item": "example"]
        for (name, growth, clears) in [("clear", [known], true), ("unchanged", [known, unknown].sorted { $0["kind"]! < $1["kind"]! }, false)] {
            let body = try CatalogReviewFixtureBody.replacingFlowAccess(in: Self.flowAccessRecording(name).reviewBody(),
                with: ["wider": true, "growth": growth, "clears_values": clears])
            let review = try CatalogReview.decode(body)
            #expect(review.flowsGainingAccess == nil)
            let every = Set(review.packages.map(\.package))
            #expect(!review.allowsFlowAccess(ticked: every))
            let labels = Self.labels(Self.content().rows(review, allowFlowAccess: { _, _ in }))
            #expect(labels.contains("New access") && !labels.contains { $0.hasPrefix("Allow more access") })
        }
    }

    @Test(arguments: [false, true], [false, true])
    func mixedPackageReviewsGateUpdatedFlowDependencies(_ updatingSkill: Bool, _ clearsFlowData: Bool) async throws {
        typealias Rows = [[String: Any]]
        let flow = try Self.object(Self.flowAccessRecording(clearsFlowData ? "clear" : "unchanged").reviewBody())
        var mixed = try Self.object(Self.recording(("compare.json", "prepare-update")).reviewBody())
        var packages = try #require(mixed["packages"] as? Rows)
        var update = try #require(mixed["update"] as? [String: Any])
        let flowUpdate = try #require(flow["update"] as? [String: Any])
        let flowRows = try #require(flowUpdate["rows"] as? Rows)
        let skillRows = try #require(update["rows"] as? Rows)
        if !updatingSkill {
            mixed["change"] = ["add": ["name": "@example/hello-skill", "version": "2.0.0"]]
            packages[0]["status"] = "added"
            packages[0]["from_version"] = nil
        }
        mixed["packages"] = packages + (try #require(flow["packages"] as? Rows))
        mixed["sections"] = (try #require(mixed["sections"] as? Rows)) + (try #require(flow["sections"] as? Rows))
        mixed["sources"] = flow["sources"]
        update["rows"] = (updatingSkill ? skillRows : []) + flowRows
        mixed["update"] = update

        let body = try JSONSerialization.data(withJSONObject: mixed)
        let review = try CatalogReview.decode(body)
        let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: updatingSkill ? "1.0.0" : nil)
        let target = fixture.offer.target
        if clearsFlowData {
            #expect(throws: CatalogReview.ShapeError.invalid("flow.update.access")) {
                try review.decision(for: target, selections: [:], nowMilliseconds: 100)
            }
        } else {
            #expect(try review.decision(for: target, selections: [:], nowMilliseconds: 100).target == target)
        }
        try await fixture.open()
        defer { fixture.model.close() }
        #expect(fixture.model.canApprove == !clearsFlowData)
        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let boxes = page.boxes(Self.content().layout)
        let action = updatingSkill ? "Update" : "Install"
        let button = try #require(Self.buttons([boxes.footer]).first { $0.accessibilityLabel == "\(action), then verify it’s you" })
        #expect(button.isEnabled == !clearsFlowData)
        #expect(Self.labels([boxes.content]).contains(clearsFlowData ? Self.dataLoss : "No additional access."))
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private static func views(_ boxes: [MenuBox]) -> [UIView] { boxes.flatMap { descendants($0.make()) } }
    private static func labels(_ boxes: [MenuBox]) -> [String] { views(boxes).compactMap { ($0 as? UILabel)?.text } }
    private static func buttons(_ boxes: [MenuBox]) -> [UIControl] { views(boxes).compactMap { $0 as? UIControl } }

    private static func content(width: CGFloat = 350, category: UIContentSizeCategory = .large,
                                names: CatalogUseNames = .init()) -> CatalogReviewContent {
        .init(layout: .init(width: width, category: category, scale: 2), names: names)
    }

    static func checkDecisionControl(for body: Data, title: String, installedVersion: String? = nil) async throws {
        let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: installedVersion)
        try #require(await fixture.computer.isOperationAvailable(FedOperation.catalogReviewApplyChecked.rawValue))
        try await fixture.open()
        defer { fixture.model.close() }

        #expect(fixture.model.canApprove)
        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let footer = page.boxes(content().layout).footer
        let control = try #require(buttons([footer]).first { $0.accessibilityLabel == title })
        #expect(control.isEnabled)
    }

    @Test func thePersonaDoesNotCountAsAnotherApprovalOfItsFlow() throws {
        let body = try Self.recording(("approve-here.json", "prepare-second-approved-root")).reviewBody()
        let review = try CatalogReview.decode(body)
        let rows = Self.content(width: 290, category: .accessibilityExtraExtraExtraLarge).rows(review, approvalComputer: "Studio")
        let labels = Self.labels(rows)
        let kept = try #require(labels.firstIndex(of: "No approval needed on Studio"))
        let needed = try #require(labels.firstIndex(of: "Needs approval on Studio"))
        try #require(kept < needed)
        #expect(labels[kept..<needed].contains("@example/persona-second-root · 1.0.0"))
        #expect(!labels[kept..<needed].contains("@example/flow-board-tidy"))
        #expect(labels[needed...].contains("@example/flow-board-tidy"))
        #expect(!labels.contains("Will install"))
        #expect(!labels.contains("Will update"))
    }

    @Test func includedSkillsStayWithTheirPluginAndChangeWithTheReview() throws {
        let original = try Self.recording(("plugin-connectorless.json", "phone-connectorless-prepare")).reviewBody()
        let before = try CatalogReview.decode(original)
        var body = try Self.object(original)
        var packages = try #require(body["packages"] as? [[String: Any]])
        try #require(packages.count == 1)
        packages[0]["bundled_skills"] = [["name": "meeting-notes", "path": "skills/meeting-notes/SKILL.md"]]
        body["packages"] = packages
        let review = try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
        #expect(review.packages.first?.bundledSkills == ["meeting-notes"])
        #expect(review.picks.isEmpty && review.connections.isEmpty)
        let content = Self.content(width: 280, category: .accessibilityExtraExtraExtraLarge)
        let labels = Self.labels(content.rows(review))
        let start = try #require(labels.firstIndex(of: "Included skills"))
        #expect(labels.dropFirst(start + 1).first == "meeting-notes")
        #expect(!Self.labels(content.rows(before)).contains("Included skills"))
        let changes = Self.labels(content.changes(from: before, to: review))
        #expect(changes.contains("Included skills") && changes.contains("meeting-notes"))
    }

    @Test func theServiceNamesThePublisherEvenWhenThePluginUsesAFamiliarName() throws {
        let original = try Self.recording(("plugin-install-scopes-google.json", "phone-plugin-install-scopes-google-prepare")).reviewBody()
        let content = Self.content(width: 280, category: .accessibilityExtraExtraExtraLarge)
        func check(_ body: Data, publisher: String) throws {
            let labels = Self.labels(content.rows(try CatalogReview.decode(body)))
            let start = try #require(labels.firstIndex(of: "Service connection"))
            #expect(Array(labels.dropFirst(start + 1).prefix(2)) == [publisher, "https://gmailmcp.googleapis.com/mcp"])
        }
        try check(original, publisher: "Publisher: @cortexkit · CortexKit")
        // Change just the package identity and publisher. The service address
        // and display name are identical, so neither can vouch for the plugin.
        let renamed = String(decoding: original, as: UTF8.self).replacingOccurrences(of: "@cortexkit", with: "@example")
        var outside = try Self.object(Data(renamed.utf8))
        var packages = try #require(outside["packages"] as? [[String: Any]])
        let sample = try Self.object(Self.recording(("outside-publisher.json", "prepare")).reviewBody())
        let examples = try #require(sample["packages"] as? [[String: Any]])
        let publisher = try #require(examples.compactMap { $0["publisher"] as? [String: Any] }.first { $0["scope"] as? String == "@example" })
        try #require(packages.count == 1)
        packages[0]["publisher"] = publisher
        outside["packages"] = packages
        try check(JSONSerialization.data(withJSONObject: outside), publisher: "Publisher: @example · Not from CortexKit")
        // Even the CortexKit spelling does not prove which key signed it.
        var uncertified = publisher
        uncertified["scope"] = "@cortexkit"
        var unverified = try Self.object(original)
        var sameName = try #require(unverified["packages"] as? [[String: Any]])
        try #require(sameName.count == 1)
        sameName[0]["publisher"] = uncertified
        unverified["packages"] = sameName
        try check(JSONSerialization.data(withJSONObject: unverified), publisher: "Publisher: @cortexkit · Not from CortexKit")
    }

    @Test func serverListedPluginsIdentifyThePublisherAtBothTheURLAndSignIn() throws {
        let body = try Self.recording(("sections.json", "phone-plugin-from-server")).reviewBody()
        let labels = Self.labels(Self.content().rows(try CatalogReview.decode(body)))
        let publisher = "Publisher: @cortexkit · CortexKit"
        let url = "https://Mcp.example.com/Team-A/mcp"
        let server = try #require(labels.firstIndex(of: "URL"))
        try #require(server > 0)
        #expect(Array(labels.dropFirst(server - 1).prefix(3)) == [publisher, "URL", url])
        let signIn = try #require(labels.firstIndex(of: "Connect what it needs"))
        let address = try #require(labels[signIn...].firstIndex(of: url))
        #expect(labels[address - 1] == publisher)
    }

    @Test func aSignInNeverClaimsToCoverTheRequestedAccountPermissions() throws {
        let body = try JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview("scopes-widened"))
        let review = try CatalogReview.decode(body)
        let request = try #require(CatalogSignIns.Request.batches([], providers: ["google-workspace"]).first)
        let content = Self.content(width: 280, category: .accessibilityExtraExtraExtraLarge)
        let examples: [(Bool?, String)] = [
            (nil, "Couldn’t check the sign-in."), (false, "Not signed in here. Finish on the computer."),
            (true, "Signed in. You may still need to allow the requested access."),
        ]
        for (connected, caption) in examples {
            var report = CatalogSignIns()
            if let connected {
                let google: [String: Any] = ["display_name": "Google Workspace", "mode": "browser", "connected": connected]
                try report.receive(JSONSerialization.data(withJSONObject: ["providers": ["google-workspace": google]]), for: request)
            }
            let labels = Self.labels(content.rows(review, signIns: report))
            #expect(labels.contains(caption))
            #expect(!labels.contains("Connected"))
            #expect(!labels.contains("Connect what it needs"))
            #expect(labels.contains("Updating the plugin doesn’t grant it the new permission."))
            #expect(labels.contains("Fonsos will need permission to use this plugin again after the update."))
            let start = try #require(labels.firstIndex(of: "Changes to sign-in access"))
            let end = try #require(labels.firstIndex(of: "Updating the plugin doesn’t grant it the new permission."))
            try #require(end > start)
            #expect(Array(labels[(start + 1)..<end]) == ["New", "Manage your drafts and send email", "Kept", "Read your email",
                                                       "Kept", "mail.example/metadata"])
        }
        #expect(Self.labels(content.rows(review, signIns: nil)).contains("Checking sign-in…"))
    }

    @Test func theReviewRetainsRemovedAccessAndThePreviousServer() throws {
        let content = Self.content()
        func review(_ example: String) throws -> CatalogReview {
            try CatalogReview.decode(JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview(example)))
        }
        let widened = try review("scopes-widened")
        for example in ["scopes-narrowed", "scopes-dropped", "scopes-connector-dropped"] {
            let updated = try review(example)
            let labels = Self.labels(content.rows(updated))
            #expect(labels.contains("Removed"))
            #expect(labels.contains("mail.example/metadata"))
            #expect(labels.contains("Read your email"))
            #expect(labels.contains("Kept") == (example == "scopes-narrowed"))
            #expect(!labels.contains("New"))
            if example == "scopes-connector-dropped" {
                #expect(labels.contains("Removed connection"))
                #expect(labels.contains("Sign-in: Google Workspace"))
                #expect(labels.contains("https://gmailmcp.googleapis.com/mcp"))
                #expect(labels.contains("Fonsos lose access to this service through the plugin."))
                #expect(labels.contains("This version removes the connection. Your Google sign-in and its permissions stay in place."))
                #expect(!labels.contains("Service connection") && !labels.contains("Adds no service connection."))
            } else {
                #expect(labels.contains("The plugin requests less access. This update doesn’t revoke permissions in your Google account."))
                #expect(labels.contains("Fonsos who can use this plugin now will still be able to use it after the update."))
            }
            let difference = Self.labels(content.changes(from: widened, to: updated))
            #expect(difference.contains { $0.contains("Removed: mail.example/metadata") })
        }
    }

    @Test(arguments: ["scopes-first-install", "scopes-widened", "scopes-narrowed", "scopes-dropped", "scopes-connector-dropped", "slack-first-install"])
    func hostedSignInReviewKeepsAccountAndFonsoAccessSeparate(_ example: String) async throws {
        let body = try JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview(example))
        let install = example.hasSuffix("first-install")
        let removes = example == "scopes-connector-dropped"
        let slack = example == "slack-first-install"
        let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: install ? nil : "1.0.0")
        let service: [String: Any] = ["display_name": slack ? "Slack" : "Google Workspace", "mode": "browser", "connected": true]
        let reply = try JSONSerialization.data(withJSONObject: ["providers": [slack ? "slack" : "google-workspace": service]])
        await fixture.computer.setConnectionReply(reply)
        try await fixture.open()
        defer { fixture.model.close() }
        let button = install ? "Install, then verify it’s you" : "Update, then verify it’s you"
        try await Self.withHostedSheet(fixture, category: .large, button: button) { window, _, page in
            let caption = switch example {
            case "scopes-connector-dropped": "Sign-in: Google Workspace"
            case "scopes-dropped": "Signed in."
            default: "Signed in. You may still need to allow the requested access."
            }
            try await readTestProgress("The reviewed sign-in was not displayed") {
                page.view.layoutIfNeeded()
                return Self.text(in: page).contains(caption)
            }
            let labels = Self.text(in: page)
            #expect(labels.contains(install ? "Requested sign-in access" : "Changes to sign-in access"))
            #expect(labels.contains("Compare files") == !install)
            #expect(!labels.contains("Connected"))
            #expect(try Self.control(button, in: page).isEnabled)
            try Self.capture(window, example, category: .large)
            if slack {
                let first = try #require(labels.firstIndex(of: "Read canvases you can access"))
                let last = "See email addresses of people in your workspace"
                let end = try #require(labels.firstIndex(of: last))
                #expect(end - first + 1 == 34)
                let line = try #require(Self.descendants(page.view).compactMap { $0 as? UILabel }.first { $0.text == last })
                page.reveal(line)
                try await readTestProgress("The last requested permission was not reachable") {
                    let frame = line.convert(line.bounds, to: window)
                    let footer = Self.mountedControl(button, in: page)
                    guard let footer else { return false }
                    return frame.minY > 0 && frame.maxY < footer.convert(footer.bounds, to: window).minY
                }
                try Self.capture(window, "slack-last-permission", category: .large)
            }
            let methods = await fixture.computer.methods
            try #require(methods.first == "catalog.review_prepare")
            if removes { #expect(methods.count == 1) }
            else {
                #expect(methods.count >= 2)
                #expect(methods.dropFirst().allSatisfy { $0 == FedOperation.connectDescribe.rawValue })
            }
        }
    }

    @Test func changedActionWarningsAreVisibleOnBothSidesAndWhenTheReviewChanges() throws {
        typealias Wire = CatalogReviewWireTests
        let mail = Wire.actionValue("write", asksFirst: true, targets: ["email"])
        var blocked = mail
        for key in ["unavailable", "returns_credentials", "limited_inputs"] { blocked[key] = true }
        var blockedMail = Wire.actionValue("write", asksFirst: true)
        for key in ["email_send", "returns_credentials", "limited_inputs"] { blockedMail[key] = true }
        let read = Wire.actionValue("read", asksFirst: false)
        let reasons = ["destinations", "inputs", "other", "preview", "risk_source", "wording"]
        let body = try Wire.changeExample([
            ["change": "changed", "label": "send", "before": mail, "after": blocked],
            ["change": "changed", "label": "resume", "before": blockedMail, "after": mail],
            ["change": "changed", "label": "list", "before": read, "after": read, "also_changed": reasons],
            ["change": "changed", "label": "read", "before": Wire.actionValue("read", asksFirst: false, title: "First title"),
             "after": Wire.actionValue("read", asksFirst: false, title: "Second title")],
        ])
        let review = try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
        let prior = try CatalogReview.decode(JSONSerialization.data(withJSONObject: Wire.providerReview("update-action-rows")))
        let warnings = ["Change · Asks first · Blocked", "Target: Email address", "Not available in this version.",
                        "Blocked because it can return credentials.", "The plugin sets or limits some inputs."]
        let mailWarnings = ["Change · Blocked", "Sends email. Requires Send once or a matching email rule.",
                            "Blocked because it can return credentials.", "The plugin sets or limits some inputs."]
        let ordinary = ["Change · Asks first", "Target: Email address"]
        let explanations = ["The fields used to identify destinations changed.", "Input requirements changed.", "Other details changed.",
                            "Approval preview changed.", "The source of the risk rating changed.", "Approval wording changed."]
        var expected = ["Changed", "send", "Before"] + ordinary + ["After"] + warnings
        expected += ["Changed", "resume", "Before"] + mailWarnings + ["After"] + ordinary
        expected += ["Changed", "list", "Read · Does not ask first"] + explanations
        expected += ["Changed", "Second title", "read", "Before", "Read · Does not ask first", "First title",
                     "After", "Read · Does not ask first", "Second title"]
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let content = Self.content(category: category)
            let labels = Self.labels(content.rows(review))
            let start = try #require(labels.firstIndex(of: "Changes to plugin actions")) + 1
            #expect(Array(labels[start...].prefix(expected.count)) == expected)
            let changed = Self.labels(content.changes(from: prior, to: review)).joined(separator: "\n")
            for line in warnings + mailWarnings + explanations { #expect(changed.contains(line)) }
        }
    }

    @Test func actionChangesListEachActionInReplyOrderWithItsBeforeAndAfter() throws {
        func review(_ example: String) throws -> CatalogReview {
            try CatalogReview.decode(JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview(example)))
        }
        let published = try review("update-action-rows")
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let labels = Self.labels(Self.content(category: category).rows(published))
            let start = try #require(labels.firstIndex(of: "Changes to plugin actions"))
            #expect(Array(labels[(start + 1)...].prefix(19)) == [
                "Removed", "Read an issue", "get_issue", "Before", "Read · Does not ask first",
                "Changed", "Send issue searches", "search_issues", "Before", "Read · Does not ask first",
                "After", "Change · Asks first", "Target: Website",
                "Added", "Send mail", "send_email", "After", "Destructive · Asks first", "Target: Email address",
            ])
            #expect(labels.contains("Fonsos will need permission to use this plugin again after the update."))
            #expect(!labels.contains("Keeps access"))
        }
        let narrower = Self.labels(Self.content().rows(try review("update-action-rows-keeps-access")))
        let first = try #require(narrower.firstIndex(of: "Changes to plugin actions"))
        #expect(Array(narrower[(first + 1)...].prefix(5)) == ["Removed", "Read an issue", "get_issue", "Before", "Read · Does not ask first"])
        #expect(narrower.contains("Fonsos who can use this plugin now will still be able to use it after the update."))

        // Without reviewed wording, the action name is the heading and appears once.
        let labels = Self.labels(Self.content().rows(try review("update-keeps-access")))
        let start = try #require(labels.firstIndex(of: "Changes to plugin actions"))
        #expect(Array(labels[(start + 1)...].prefix(4)) == ["Removed", "update_issue_status", "Before", "Change · Does not ask first"])
        #expect(labels.filter { $0 == "update_issue_status" }.count == 1)
        #expect(labels.contains("Fonsos who can use this plugin now will still be able to use it after the update."))

        // Synthetic: a target kind this app doesn't know gets a neutral word, never its code.
        var body = try CatalogReviewWireTests.providerReview("update-action-rows")
        var sections = try #require(body["sections"] as? [[String: Any]])
        var facts = try #require(sections[0]["facts"] as? [[String: Any]])
        var update = try #require(facts[0]["update"] as? [String: Any])
        var rows = try #require(update["rows"] as? [[String: Any]])
        var added = try #require(rows[2]["after"] as? [String: Any])
        try #require(added["targets"] as? [String] == ["email"])
        added["targets"] = ["sms.number"]
        rows[2]["after"] = added
        update["rows"] = rows
        facts[0]["update"] = update
        sections[0]["facts"] = facts
        body["sections"] = sections
        let words = Self.labels(Self.content().rows(try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))))
        #expect(words.contains("Target: Other target"))
        #expect(!words.contains { $0.contains("sms.number") })
    }

    @Test func aDifferentSignInMethodAtTheSameServiceIsExplainedOnce() throws {
        let body = try CatalogReviewWireTests.sameProviderChange()
        let review = try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
        let previous = try CatalogReview.decode(JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview("update-sign-in-changed")))
        let content = Self.content()
        let labels = Self.labels(content.rows(review))
        #expect(labels.filter { $0 == "Sign-in method changed." }.count == 1)
        // The sign-in row draws no Before and After sides.
        let service = try #require(labels.firstIndex(of: "Service connection"))
        let end = try #require(labels.firstIndex { $0.hasPrefix("Used by") })
        try #require(service < end)
        let section = labels[service..<end]
        #expect(section.contains("Sign-in method changed."))
        #expect(!section.contains("Before") && !section.contains("After"))
        let changes = Self.labels(content.changes(from: previous, to: review)).joined(separator: "\n")
        #expect(changes.contains("Sign-in method changed."))
    }

    @Test func connectionChangesUseTheSameRowsInTheServiceSection() throws {
        func labels(_ example: String, signIns: CatalogSignIns = CatalogSignIns()) throws -> [String] {
            let body = try JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview(example))
            return Self.labels(Self.content().rows(try CatalogReview.decode(body), signIns: signIns))
        }
        func rows(_ labels: [String], from first: String, count: Int) throws -> [String] {
            let section = try #require(labels.firstIndex(of: "Service connection"))
            let start = try #require(labels[section...].firstIndex(of: first))
            return Array(labels[start...].prefix(count))
        }
        let address = "https://mcp.linear.app/mcp"
        // A general MCP sign-in is shown by its exact server address. Without a
        // sign-in report, the plugin's own provider takes its service's name,
        // never the raw provider code.
        #expect(try rows(labels("update-sign-in-changed"), from: "Changed", count: 6)
            == ["Changed", "Sign-in", "Before", "Linear", "After", address])
        // Other providers use the name the computer reports for connection needs.
        var report = CatalogSignIns()
        let request = try #require(CatalogSignIns.Request.batches([], providers: ["linear"]).first)
        let linear: [String: Any] = ["display_name": "Linear", "mode": "browser", "connected": false]
        try report.receive(JSONSerialization.data(withJSONObject: ["providers": ["linear": linear]]), for: request)
        #expect(try rows(labels("update-sign-in-added", signIns: report), from: "Added", count: 4) == ["Added", "Sign-in", "After", "Linear"])
        #expect(try rows(labels("update-connector-added"), from: "Added", count: 8)
            == ["Added", "Linear", "After", address, "Added", "Sign-in", "After", address])

        // Moving to server-listed tools keeps the existing tools row and removes each reviewed action.
        let tools = try labels("update-tools-changed")
        let actions = try #require(tools.firstIndex(of: "Changes to plugin actions"))
        let removed = tools[actions...].prefix(21).enumerated().filter { $0.offset % 4 == 2 }.map(\.element)
        #expect(removed == ["comment_issue", "create_issue", "get_issue", "search_issues", "update_issue_status"])
        #expect(tools.contains("tools") && tools.contains("from_server") && tools.contains("reviewed"))
    }

    @Test func anUpdatedPluginThatNeedsAKeySaysSoAndIsListedForAddingIt() throws {
        let body = try JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview("update-sign-in-added"))
        var report = CatalogSignIns()
        let request = try #require(CatalogSignIns.Request.batches([], providers: ["linear"]).first)
        let linear: [String: Any] = ["display_name": "Linear", "mode": "key", "connected": false]
        try report.receive(JSONSerialization.data(withJSONObject: ["providers": ["linear": linear]]), for: request)
        let labels = Self.labels(Self.content().rows(try CatalogReview.decode(body), signIns: report))
        #expect(labels.filter { $0 == "Needs a key" }.count == 2, "beside the changes, and where the key is added")
        #expect(labels.contains("Connect what it needs"))
        #expect(!labels.contains("Couldn’t check the sign-in."))
    }

    /// The action-row samples are the approved pictures. The sign-in and
    /// connector samples use the same row layout and are captured for review.
    @Test(arguments: ["update-action-rows", "update-action-rows-keeps-access", "update-sign-in-changed", "update-connector-added"])
    func hostedUpdateChangeRowsFitEveryTextSizeAndStyle(_ example: String) async throws {
        let keepsAccess = example.hasSuffix("keeps-access")
        let body = try JSONSerialization.data(withJSONObject: CatalogReviewWireTests.providerReview(example))
        let note = keepsAccess ? "Fonsos who can use this plugin now will still be able to use it after the update."
            : "Fonsos will need permission to use this plugin again after the update."
        let first = example.hasPrefix("update-action-rows") ? "Changes to plugin actions" : "Service connection"
        let last = switch example {
        case "update-action-rows": "Target: Email address"
        case "update-action-rows-keeps-access": "Read · Does not ask first"
        default: "https://mcp.linear.app/mcp"
        }
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let fixture = try Fixture(reference: body, prepare: .success(body), installedVersion: "1.0.0")
                try await fixture.open()
                defer { fixture.model.close() }
                try await Self.withHostedSheet(fixture, category: category, style: style, button: "Update, then verify it’s you") { window, _, page in
                    // A sign-in check redraws the page when it finishes; measure the settled page.
                    try await readTestProgress("The sign-in check did not finish") {
                        page.view.layoutIfNeeded()
                        return !Self.text(in: page).contains("Checking sign-in…")
                    }
                    await WatchTestSupport.settle()
                    page.view.layoutIfNeeded()
                    let labels = Self.text(in: page)
                    #expect(labels.contains(first))
                    #expect(labels.contains(note))
                    #expect(try Self.control("Update, then verify it’s you", in: page).isEnabled)
                    // Every line of a change row is drawn at its full height and width.
                    let start = try #require(labels.firstIndex(of: first))
                    let end = try #require(labels.lastIndex(of: last))
                    let rowText = Set(labels[start...end])
                    let drawn = Self.descendants(page.view).compactMap { $0 as? UILabel }.filter { rowText.contains($0.text ?? "") }
                    for label in drawn {
                        let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                        #expect(needed.height <= label.bounds.height + 1, "Clipped: \(label.text ?? "")")
                    }
                    // Capture the start of the rows, their last line, and the access note. Look each
                    // label up again: a redraw replaces the views.
                    var shots: [(text: String, last: Bool, name: String)] = [(last, true, example), (note, false, "\(example)-note")]
                    if category.isAccessibilityCategory { shots.insert((first, false, "\(example)-top"), at: 0) }
                    for shot in shots {
                        try await readTestProgress("\(shot.text) was not scrolled into view") {
                            page.view.layoutIfNeeded()
                            let matches = Self.descendants(page.view).compactMap { $0 as? UILabel }.filter { $0.text == shot.text }
                            guard let label = shot.last ? matches.last : matches.first, label.window === window,
                                  let footer = Self.mountedControl("Update, then verify it’s you", in: page) else { return false }
                            let frame = label.convert(label.bounds, to: window)
                            if frame.minY > 0 && frame.maxY < footer.convert(footer.bounds, to: window).minY { return true }
                            page.reveal(label)
                            return false
                        }
                        await WatchTestSupport.settle()
                        // reveal() scrolls with animation; the capture draws what is on screen.
                        try await Task.sleep(for: .milliseconds(600))
                        try Self.capture(window, shot.name, category: category)
                    }
                }
                #expect(await fixture.computer.methods.first == "catalog.review_prepare")
                #expect(!(await fixture.computer.methods.contains("catalog.review_apply_checked")))
            }
        }
    }

    @Test func aPluginWithNoConnectorOffersNoSignInOrAccess() async throws {
        typealias Rows = [[String: Any]]
        let source = try Self.recording(("sections.json", "phone-plugin-reviewed-zero")).reviewBody()
        var body = try Self.object(source)
        var sections = try #require(body["sections"] as? Rows)
        var facts = try #require(sections.first?["facts"] as? Rows)
        try #require(facts.count == 1)
        facts[0]["connector"] = NSNull()
        sections[0]["facts"] = facts
        body["sections"] = sections
        let without = try JSONSerialization.data(withJSONObject: body)
        let review = try CatalogReview.decode(without)
        let fixture = try Fixture(reference: without, prepare: .success(without))
        // The computer offers sign-in checks. This package must not use them.
        await fixture.computer.setConnectionReply(Data(#"{"providers":{},"resources":{}}"#.utf8))
        try await fixture.open()
        defer { fixture.model.close() }
        _ = await fixture.model.signIns(displayed: fixture.model.displayID)
        #expect(await fixture.computer.methods == ["catalog.review_prepare"])
        #expect(fixture.model.canApprove)
        let labels = Self.labels(Self.content().rows(review))
        #expect(labels.contains("Adds no service connection."))
        #expect(!labels.contains("URL") && !labels.contains("Connect what it needs"))
        #expect(!labels.contains("Alfonsos") && !labels.contains("Fonsos"))
        let previous = try CatalogReview.decode(source)
        let differences = Self.labels(Self.content().changes(from: previous, to: review))
        #expect(differences.contains("Access") && differences.contains("Adds no service connection."))
    }

    @Test func browserStatusUsesTheReviewComputerAndNeverBlocksTheDecision() async throws {
        let method = FedOperation.connectDescribe.rawValue
        #expect(FedOperation.connectDescribe.schedulesAsRead)
        #expect(FedManagementClient.moduleOverrides[method] == "claustrum")
        let source = try Self.recording(("sections.json", "phone-plugin-from-server")).reviewBody()
        let fixture = try Fixture(reference: source, prepare: .success(source))
        try await fixture.open()
        let displayed = fixture.model.displayID
        let address = "https://Mcp.example.com/Team-A/mcp"
        let body: [String: Any] = ["providers":["mcp":["mode":"browser"]], "resources":[address:["connected":true]]]
        let frame = try JSONSerialization.data(withJSONObject: ["result":body])
        let answer = try FedManagementClient.decodeReply(body: frame, method: method)
        let hidden = await fixture.model.signIns(displayed: displayed)
        #expect(hidden?.status(at: address) == .unknown)
        #expect(fixture.model.canApprove)
        #expect(await fixture.computer.methods == ["catalog.review_prepare"])
        await fixture.computer.setConnectionReply(answer)
        let report = try #require(await fixture.model.signIns(displayed: displayed))
        #expect(report.status(at: address) == .connected)
        let params = try #require(await fixture.computer.connectionParams)
        let sent = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                     callerDirectory: "/unused", method: method).jsonData()
        let expected = ["providers":["mcp"], "resources":[address]]
        #expect(try Self.object(sent) as NSDictionary == expected as NSDictionary)
        let review = try CatalogReview.decode(source)
        let labels = Self.labels(Self.content().rows(review, signIns: report))
        #expect(labels.contains("Connected"))
        #expect(labels.contains(address))
        #expect(!Self.labels(Self.content().rows(review, signIns: .init())).contains("Connected"))
        #expect(fixture.model.canApprove)
        fixture.model.close()
        #expect(await fixture.model.signIns(displayed: displayed) == nil)
        #expect(await fixture.computer.methods == ["catalog.review_prepare", method])
    }

    @Test func aKeyedFlowChecksOnlyItsProviderOnTheReviewComputer() async throws {
        let body = try Self.recording(("phone-key-provider.json", "phone-prepare-flow-watch")).reviewBody()
        let fixture = try Fixture(reference: body, prepare: .success(body))
        try await fixture.open()
        let file = CatalogReviewFixtureInventory.fixturesDirectory.appendingPathComponent("connect-flow-v1/connect-describe.json")
        let cases = try #require(Self.object(Data(contentsOf: file))["cases"] as? [String: [String: Any]])
        let frame = try JSONSerialization.data(withJSONObject: #require(cases["phone_connected"]?["body"]))
        let method = FedOperation.connectDescribe.rawValue
        let answer = try FedManagementClient.decodeReply(body: frame, method: method)
        await fixture.computer.setConnectionReply(answer)
        let report = try #require(await fixture.model.signIns(displayed: fixture.model.displayID))
        let params = try #require(await fixture.computer.connectionParams)
        let sent = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                     callerDirectory: "/unused", method: method).jsonData()
        #expect(try Self.object(sent) as NSDictionary == ["providers": ["openai"]] as NSDictionary)
        let labels = Self.labels(Self.content().rows(try CatalogReview.decode(body), signIns: report))
        #expect(labels.contains("OpenAI (API Key)"))
        #expect(labels.contains("Connected"))
        #expect(!labels.contains("App Store Connect"))
        #expect(fixture.model.canApprove)
        #expect(await fixture.computer.methods == ["catalog.review_prepare", method])
    }

    @Test func addKeyReturnsToTheSameChoicesAndReopensTheRetainedSaveWithoutSignIns() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open(twoFlows: true, collidingTitles: true, withSelection: true)
        await fixture.client.loseDepositReply()
        try await fixture.host(category: .accessibilityExtraExtraLarge, style: .dark) { _, sheet, parent in
            try await readTestProgress("The Add key action did not appear on the checked row") {
                KeyUI.mountedControl("Add key", in: parent) != nil
            }
            try KeyUI.control("First option", in: parent).sendActions(for: .touchUpInside)
            let selections = fixture.model.selections
            #expect(selections == ["target": ["one"]])
            try await readTestProgress("The Add key action did not return after selecting an option") {
                KeyUI.mountedControl("Add key", in: parent) != nil
            }
            let oldInstall = try KeyUI.control("Install, then verify it’s you", in: parent)
            #expect(oldInstall.isEnabled)
            let scroll = try #require(parent.bodyView.superview as? UIScrollView)
            scroll.setContentOffset(CGPoint(x: 0, y: 120), animated: false)
            let previousOffset = scroll.contentOffset.y
            #expect(previousOffset > 0)
            try KeyUI.control("Add key", in: parent).sendActions(for: .touchUpInside)
            let child = try await KeyUI.child(in: sheet)
            let texts = KeyUI.text(in: child)
            #expect(texts.contains("Studio (paired)"))
            let origins = try #require(texts.first { $0.contains("must wrap") })
            #expect(origins.contains("(@example/flow-note · 1.0.0)") && origins.contains("(@example/flow-watch · 1.0.0)"))
            let originLabel = try #require(KeyUI.descendants(child.view).compactMap { $0 as? UILabel }.first { $0.text == origins })
            #expect(originLabel.bounds.height > originLabel.font.lineHeight * 2)
            oldInstall.sendActions(for: .touchUpInside)
            let apiKey = try KeyUI.field("API key", in: child)
            apiKey.text = "invented"
            apiKey.sendActions(for: .editingChanged)
            let saveButton = try KeyUI.control("Verify it’s you to save", in: child)
            #expect(saveButton.isEnabled)
            saveButton.sendActions(for: .touchUpInside)
            saveButton.sendActions(for: .touchUpInside)
            let editorCleared = (apiKey.text ?? "").isEmpty && apiKey.undoManager == nil
            #expect(editorCleared)
            try await readTestProgress("The originating form did not show the checkable outcome") {
                KeyUI.mountedControl("Check status", in: child) != nil
            }
            #expect(await fixture.client.count(.deposit) == 1 && fixture.deviceChecks == 1)
            #expect(await fixture.client.count(.lookup) == 0)
            await fixture.client.hideDescription()
            try KeyUI.control("Back to review", in: child).sendActions(for: .touchUpInside)
            try await readTestProgress("Back did not restore the checked row's retained outcome") {
                guard sheet.topViewController === parent, sheet.transitionCoordinator == nil,
                      KeyUI.mountedControl("See whether the key was saved", in: parent) != nil else { return false }
                let statuses = KeyUI.text(in: parent)
                return statuses.contains("Couldn’t check what’s connected.") && !statuses.contains("Needs a key")
            }
            #expect(fixture.model.selections == selections)
            #expect(abs(scroll.contentOffset.y - previousOffset) < 1)
            #expect(try KeyUI.control("First option", in: parent).accessibilityTraits.contains(.selected))
            #expect(KeyUI.mountedControl("Add key", in: parent) == nil)
            oldInstall.sendActions(for: .touchUpInside)
            #expect(await fixture.client.count(.install) == 0)

            try KeyUI.control("See whether the key was saved", in: parent).sendActions(for: .touchUpInside)
            let retained = try await KeyUI.child(in: sheet)
            #expect(retained !== child)
            #expect(KeyUI.mountedControl("Verify it’s you to save", in: retained) == nil)
            #expect(await fixture.client.count(.lookup) == 0)
            try await readTestProgress("The reopened save should offer a deliberate status check") {
                KeyUI.mountedControl("Check status", in: retained) != nil
            }
            let check = try KeyUI.control("Check status", in: retained)
            check.sendActions(for: .touchUpInside)
            check.sendActions(for: .touchUpInside)
            try await readTestProgress("The lookup's receipt was not shown") { KeyUI.text(in: retained).contains("Key saved") }
            #expect(KeyUI.text(in: retained).contains("invented-receipt"))
            #expect(await fixture.client.count(.lookup) == 1 && fixture.deviceChecks == 1)
            #expect(await fixture.client.count(.deposit) == 1)
        }
    }

    @Test(arguments: [true, false])
    func backFromConnectingOffersANewBlankFormOnlyWhenAvailable(formAvailable: Bool) async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open()
        await fixture.client.pauseBeforeDeposit()
        defer { Task { await fixture.client.resumeDeposit() } }
        try await fixture.host { _, sheet, parent in
            try await readTestProgress("The first Add key action did not mount") { KeyUI.mountedControl("Add key", in: parent) != nil }
            let initialAdd = try KeyUI.control("Add key", in: parent)
            let initialInstall = try KeyUI.control("Install, then verify it’s you", in: parent)
            #expect(initialInstall.isEnabled)
            initialAdd.sendActions(for: .touchUpInside)
            let first = try await KeyUI.child(in: sheet)
            let input = try KeyUI.field("API key", in: first)
            let label = try KeyUI.field("Label (optional)", in: first)
            input.text = "Invented first key"
            // A key label is a wire token (letters, digits, `.`, `_` and `-`);
            // a label with spaces is refused before the deposit is sealed.
            label.text = "invented-first-label"
            input.sendActions(for: .editingChanged)
            let initialSave = try KeyUI.control("Verify it’s you to save", in: first)
            #expect(initialSave.isEnabled)
            initialSave.sendActions(for: .touchUpInside)
            try await readTestProgress("The first save did not reach transport preparation") { await fixture.client.depositIsPaused() }
            try await readTestProgress("The key page did not show an in-progress save") {
                KeyUI.text(in: first).contains("Saving the key…")
            }
            #expect(await fixture.client.count(.deposit) == 0)
            if !formAvailable { await fixture.client.hideDescription() }
            try KeyUI.control("Back to review", in: first).sendActions(for: .touchUpInside)
            try await readTestProgress("The unsettled save did not return to a read-only action") {
                sheet.topViewController === parent && sheet.transitionCoordinator == nil &&
                    KeyUI.mountedControl("See whether the key was saved", in: parent) != nil
            }
            #expect(KeyUI.mountedControl("Add key", in: parent) == nil)
            #expect(!KeyUI.text(in: parent).contains("The key wasn’t sent."))
            await fixture.client.resumeDeposit()

            if !formAvailable {
                try await readTestProgress("The review did not lose the advertised form") {
                    KeyUI.text(in: parent).contains("Couldn’t check what’s connected.")
                }
                #expect(KeyUI.mountedControl("Add key", in: parent) == nil)
                try KeyUI.control("See whether the key was saved", in: parent).sendActions(for: .touchUpInside)
                let result = try await KeyUI.child(in: sheet)
                try await readTestProgress("The read-only result did not show that the key was never sent") {
                    KeyUI.text(in: result).contains("The key wasn’t sent")
                }
                #expect(KeyUI.mountedControl("Verify it’s you to save", in: result) == nil)
                #expect(KeyUI.mountedControl("Check status", in: result) == nil)
                #expect(await fixture.client.count(.deposit) == 0)
                #expect(await fixture.client.count(.install) == 0)
                return
            }

            try await readTestProgress("The review did not offer Add key for the proven-unsent request") {
                KeyUI.text(in: parent).contains("The key wasn’t sent.") && KeyUI.mountedControl("Add key", in: parent) != nil
            }
            #expect(KeyUI.mountedControl("See whether the key was saved", in: parent) == nil)
            initialAdd.sendActions(for: .touchUpInside)
            initialSave.sendActions(for: .touchUpInside)
            initialInstall.sendActions(for: .touchUpInside)
            #expect(sheet.topViewController === parent && fixture.model.keySave == nil)
            let second = try await KeyUI.openChild(in: sheet, from: parent)
            #expect(second !== first)
            let blankInput = try KeyUI.field("API key", in: second)
            let blankLabel = try KeyUI.field("Label (optional)", in: second)
            #expect((blankInput.text ?? "").isEmpty && (blankLabel.text ?? "").isEmpty)
            let save = try KeyUI.control("Verify it’s you to save", in: second)
            #expect(!save.isEnabled)
            save.sendActions(for: .touchUpInside)
            #expect(await fixture.client.count(.deposit) == 0 && fixture.deviceChecks == 1)
            #expect(await fixture.client.count(.install) == 0)

            blankInput.text = "Invented replacement key"
            blankInput.sendActions(for: .editingChanged)
            #expect(save.isEnabled)
            #expect(await fixture.client.count(.deposit) == 0 && fixture.deviceChecks == 1)
            save.sendActions(for: .touchUpInside)
            try await readTestProgress("The explicit fresh save did not produce its receipt") {
                KeyUI.text(in: second).contains("Key saved")
            }
            #expect(await fixture.client.count(.deposit) == 1 && fixture.deviceChecks == 2)
            #expect(await fixture.client.count(.get) == 2)
            #expect(await fixture.client.count(.lookup) == 0)
            #expect(await fixture.client.count(.install) == 0)
        }
    }

    @Test func changedReviewStaysInTheKeyPageAndCannotApproveFromARetainedControl() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open()
        await fixture.client.changeReview()
        try await fixture.host { _, sheet, parent in
            try await readTestProgress("Add key did not appear") { KeyUI.mountedControl("Add key", in: parent) != nil }
            let oldInstall = try KeyUI.control("Install, then verify it’s you", in: parent)
            #expect(oldInstall.isEnabled)
            try KeyUI.control("Add key", in: parent).sendActions(for: .touchUpInside)
            let child = try await KeyUI.child(in: sheet)
            let field = try KeyUI.field("API key", in: child)
            field.text = "invented"
            field.sendActions(for: .editingChanged)
            try KeyUI.control("Verify it’s you to save", in: child).sendActions(for: .touchUpInside)
            try await readTestProgress("The changed review's read-only outcome was not shown") {
                KeyUI.text(in: child).contains("The review changed")
            }
            #expect(sheet.topViewController === child)
            #expect(KeyUI.mountedControl("Verify it’s you to save", in: child) == nil)
            #expect(await fixture.client.count(.get) == 1 && fixture.deviceChecks == 1)
            #expect(await fixture.client.count(.deposit) == 0)
            oldInstall.sendActions(for: .touchUpInside)
            try KeyUI.control("Back to review", in: child).sendActions(for: .touchUpInside)
            try await readTestProgress("The retired review did not appear after Back") {
                sheet.topViewController === parent && sheet.transitionCoordinator == nil && KeyUI.mountedControl("Check again", in: parent) != nil
            }
            oldInstall.sendActions(for: .touchUpInside)
            #expect(!fixture.model.canApprove)
            #expect(await fixture.client.count(.install) == 0)
        }
    }

    @Test func indistinguishableDestinationsDoNotOfferAKeyForm() async throws {
        typealias KeyUI = CatalogKeyUIKitFixture
        let fixture = try await KeyUI.open(sameComputerName: true)
        try await fixture.host { _, _, parent in
            try await readTestProgress("The reviewed provider status did not load") { KeyUI.text(in: parent).contains("Needs a key") }
            #expect(KeyUI.mountedControl("Add key", in: parent) == nil)
            #expect(try KeyUI.control("Install, then verify it’s you", in: parent).isEnabled)
        }
    }

    @Test func checkedTextAndExtraRowsAreLiteralAndInOrder() throws {
        var object = try Self.object(Self.recording(Self.flow).reviewBody())
        var sections = try #require(object["sections"] as? [[String: Any]])
        var facts = try #require(sections[0]["facts"] as? [[String: Any]])
        var flow = try #require(facts[0]["flow"] as? [String: Any])
        // Derived display data: repeated headings, markup and a URL must stay plain text.
        let values = ["<b>Everybody</b>", "https://Example.test/Exact?q=1", "**team channel**"]
        flow["extra"] = zip(["Notifies", "Settings", "Notifies"], values).map { ["label": $0.0, "value": $0.1] }
        facts[0]["flow"] = flow
        sections[0]["facts"] = facts
        object["sections"] = sections
        let review = try CatalogReview.decode(JSONSerialization.data(withJSONObject: object))
        let texts = Self.labels(Self.content().rows(review))
        #expect(texts.filter { ["Notifies", "Settings"].contains($0) || values.contains($0) }
                == ["Notifies", values[0], "Settings", values[1], "Notifies", values[2]])
        #expect(texts.contains("@example · Version 1.0.0"))
        let titled = try CatalogReview.decode(Self.recording(("subject-titles.json", "titled")).reviewBody())
        #expect(Self.labels(Self.content().rows(titled)).contains("Alpha"))
    }

    @Test func updateAndComparisonShowEveryRecordedAffectedAlfonso() throws {
        let publisher = Self.content(names: .init(agents: ["agent_0000000000000001": "Same name", "agent_0000000000000002": "Same name"]))
        for scenario in ["two", "clipped"] {
            let input = try Self.recording(("in-use.json", "phone-prepare-\(scenario)-users")).reviewBody()
            let review = try CatalogReview.decode(input)
            let usage = try #require(review.update?.usage)
            let texts = Self.labels(publisher.rows(review))
            #expect(texts.contains(scenario == "two" ? "Used by 2 Fonsos" : "Used by"))
            // Two Fonsos with one name have their ids beside it.
            #expect(texts.filter { $0.hasPrefix("Same name · agent_000000000000000") }.count == 2)
            #expect(usage.entries.allSatisfy { user in texts.contains { $0.contains(user.user.id) } })
            #expect(texts.contains("1 more use isn’t listed.") == (scenario == "clipped"))
            #expect(!texts.contains { $0.contains("Automatic") } && !texts.contains("Package updates"))
            if scenario == "clipped" {
                let tag = CatalogReviewReadTag(accountID: "test", computerKey: "studio", reviewID: review.identity.id, pageID: UUID())
                let reader = try CatalogReviewCompareReader(tag: tag, review: review, package: review.subject.package.name, nowMilliseconds: 100)
                let body = try Self.recording(("in-use.json", "phone-compare-clipped-users")).body()
                guard case .value(let comparison) = reader.receive(.success(body), for: reader.request, pageIsOpen: true, nowMilliseconds: 100) else {
                    Issue.record("Expected the bound recorded comparison")
                    continue
                }
                let comparisonText = Self.labels(publisher.comparison(comparison))
                #expect(comparisonText.contains("Added") && comparisonText.contains("Changed"))
                #expect(comparisonText.contains("Used by") && comparisonText.contains("1 more use isn’t listed."))
                #expect(comparisonText.contains("Comparison incomplete."))
                #expect(!comparisonText.contains { $0.contains("File changes are partial.") })
            }
        }
        let update = try CatalogReview.decode(Self.recording(("sections.json", "phone-plugin-update-url")).reviewBody())
        let texts = Self.labels(publisher.rows(update))
        #expect(texts.contains("Keeps access"))
        #expect(texts.contains("No"))
        #expect(texts.contains("https://mcp.linear.app/mcp"))
        #expect(texts.contains("https://New.example.com/Team/mcp"))
    }

    @Test func aFonsoIsListedWhoeverKeepsTrackOfItsUse() throws {
        let package = "@example/flow-board-tidy"
        let body = try Self.recording(("in-use.json", "phone-prepare-two-users")).reviewBody()
        let update = try #require(try Self.object(body)["update"] as? [String: Any])
        let original = try #require((update["used_by"] as? [[String: Any]])?.first)
        let unknown = original.merging(["owner": "future_module", "detach": "future_detach"]) { _, new in new }
        let fields = try CatalogReviewFields(["used_by": [unknown], "used_by_total": 1], at: "compare",
                                             allowing: ["used_by", "used_by_total"])
        let usage = try #require(try CatalogReview.Usage.decode(fields, truncated: false, owners: [package: "future_module"]))
        let comparison = CatalogReviewCompareReader.Comparison(files: [], usage: usage, completeness: .verified)
        let labels = Self.labels(Self.content().comparison(comparison))
        #expect(Array(labels.suffix(2)) == ["Used by 1 Fonso", try #require(usage.entries.first).user.id])
    }

    /// 44 Fonsos filled 44 rows, each with an id and the package's name again.
    @Test func manyFonsosStandBesideEachOtherAndTheRestIsOnePressAway() throws {
        let body = try Self.recording(("in-use.json", "phone-prepare-clipped-users")).reviewBody()
        let usage = try #require(try CatalogReview.decode(body).update?.usage)
        let ids = usage.entries.map(\.user.id)
        let names = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, "Fonso \($0 + 1)") })
        let content = Self.content(names: .init(agents: names))
        let cut = content.usageCard(usage, showAll: {})
        let labels = Self.labels([cut])
        #expect(labels.filter { $0.hasPrefix("Fonso ") } == (1...CatalogUserChips.mostAtFirst).map { "Fonso \($0)" })
        #expect(labels.contains("Show all \(ids.count)"))
        #expect(cut.size.height < 280)
        let whole = Self.labels([content.usageCard(usage)])
        #expect(whole.filter { $0.hasPrefix("Fonso ") }.count == ids.count && !whole.contains { $0.hasPrefix("Show all") })
    }

    /// The review names its own flow once, and the values of a card start at one place.
    @Test func aFlowsReviewSaysNothingTwice() throws {
        let review = try CatalogReview.decode(Self.recording(("in-use.json", "phone-prepare-two-users")).reviewBody())
        let content = Self.content()
        let labels = Self.labels(content.rows(review, canCompare: true, open: { _ in }))
        #expect(labels.filter { $0.contains("Version \(CatalogReviewContent.versions(review.packages[0]))") }.count == 1)
        #expect(labels.filter { $0 == "Compare files" }.count == 1)

        // The heading adds the publisher to a name that isn't CortexKit's, and the card below still doesn't repeat it.
        var body = try #require(JSONSerialization.jsonObject(
            with: Self.recording(("in-use.json", "phone-prepare-two-users")).reviewBody()) as? [String: Any])
        var subject = try #require(body["subject"] as? [String: Any])
        subject["title"] = "Flow board-tidy" // as the flow calls itself
        body["subject"] = subject
        let named = try CatalogReview.decode(JSONSerialization.data(withJSONObject: body))
        let names = Self.labels(content.rows(named, canCompare: true, open: { _ in })).filter { $0.contains("Flow board-tidy") }
        #expect(names.count == 1 && names[0].contains("@example"), "\(names)")

        let card = content.fact("Can read", ["One", "Two"]).make()
        let starts = Self.descendants(card).compactMap { $0 as? UILabel }.map { $0.convert($0.bounds, to: card).minX }
        let other = content.fact("Can change", "Nothing").make()
        let start = try #require(Self.descendants(other).compactMap { $0 as? UILabel }.last)
        #expect(starts.suffix(2) == [start.convert(start.bounds, to: other).minX, start.convert(start.bounds, to: other).minX])
    }

    @Test func reviewControlsFitCompactAccessibleAndTabletWidthsWithDarkPalette() throws {
        let review = try CatalogReview.decode(Self.recording(Self.picks).reviewBody())
        let layouts: [(CGFloat, UIContentSizeCategory)] = [(280, .large), (280, .accessibilityExtraExtraExtraLarge), (500, .large)]
        for (width, category) in layouts {
            let content = Self.content(width: width, category: category)
            let boxes = content.rows(review, selections: ["calendar": ["cal-personal"]], choose: { _, _ in })
            #expect(boxes.allSatisfy { $0.size.width <= width })
            let controls = Self.buttons(boxes)
            #expect(controls.compactMap(\.accessibilityLabel) == ["Work calendar", "Personal (iCloud)", "Shared calendar", "Planning", "Updates"])
            let selected = try #require(controls.first { $0.accessibilityLabel == "Personal (iCloud)" })
            #expect(selected.accessibilityTraits.contains(.selected))
            #expect(selected.accessibilityHint == "Calendars this pack may read")
            let button = content.capsule("Install, then verify it’s you", symbol: "faceid", primary: true) {}
            let warning = content.warning("The review changed.")
            #expect(button.size.width == width && button.size.height >= 44)
            #expect(warning.size.width == width)
            let color = try #require(button.make().backgroundColor)
            #expect(color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
                    != color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)))
            if category.isAccessibilityCategory { #expect(button.size.height > 44) }
        }
    }

    @Test func incompleteConsumerAndProposalReviewsShowTheirOwnRecoveryControls() async throws {
        let incomplete = try Self.recording(("states.json", "prepare-without-flow-consumer")).reviewBody()
        let proposal = try Self.recording(("hire.json", "app-reads-proposal-review")).reviewBody()
        let tooLarge = try Self.recording(("refusals.json", "prepare-too-large")).refusal()
        let consumer = try Self.recording(("refusals.json", "prepare-old-flow-consumer")).refusal()
        let bound = try Self.recording(("hire.json", "apply-proposal-review")).refusal()
        let matrix: [(Data, Result<Data, any Error>, [String])] = [
            (incomplete, .success(incomplete), ["Install", "Try again", "Cancel"]),
            (incomplete, .failure(tooLarge), ["Try again", "Cancel"]),
            (incomplete, .failure(consumer), ["Try again", "Cancel"]),
            (incomplete, .failure(bound), ["Close"]),
            (proposal, .success(proposal), ["Close"]),
        ]
        for (reference, response, expected) in matrix {
            let fixture = try Fixture(reference: reference, prepare: response)
            try await fixture.open()
            let sheet = fixture.sheet()
            let page = try #require(sheet.topViewController as? CatalogReviewPage)
            let boxes = page.boxes(Self.content().layout)
            let controls = Self.buttons([boxes.footer])
            #expect(controls.compactMap(\.accessibilityLabel) == expected)
            if expected.first == "Install" {
                #expect(controls.first?.isEnabled == false)
                #expect(!fixture.model.canApprove)
                #expect(fixture.model.approve(displayed: fixture.model.displayID) == nil)
                #expect(Array(Self.labels([boxes.content]).suffix(2)) == [
                    "Some packages couldn’t be checked.", "No module on Studio can run @example/flow-board-tidy 1.0.0.",
                ])
            }
            if case .failure(let failure) = response, failure.managementCode == "review_too_large" {
                #expect(Self.labels([boxes.content]).contains("@example/flow-board-tidy · 1.0.0"))
            }
            #expect(await fixture.computer.methods == ["catalog.review_prepare"])
        }
    }

    @Test func incompleteWarningsUseTheExactReleaseAndKeepServiceOrder() async throws {
        let body = try Self.recording(("states.json", "prepare-without-flow-consumer")).reviewBody()
        var review = try Self.object(body)
        var subject = try #require(review["subject"] as? [String: Any])
        subject["title"] = "Board tidy"
        review["subject"] = subject
        let warning = "Some packages couldn’t be checked."
        let namedChecks: [(String, String?, String, String)] = [
            ("module_off", "basal", "1.0.0", "Automations is turned off on Studio, so Board tidy 1.0.0 couldn’t be checked."),
            ("capability_missing", "prefrontal", "1.0.0", "Agent Coordination on Studio is too old to check Board tidy 1.0.0. Update Agent Coordination, then review again."),
            ("consumer_unavailable", "basal", "2.0.0", "Automations didn’t answer about @example/flow-board-tidy 2.0.0. Review again in a moment."),
            ("dependent_skipped", nil, "1.0.0", "@example/flow-dependency 1.0.0 wasn’t checked because a package it needs couldn’t be."),
            ("role_not_provided", nil, "1.0.0", "No module on Studio provides what Board tidy 1.0.0 needs."),
            ("no_consumer", nil, "1.0.0", "No module on Studio can run Board tidy 1.0.0."),
            ("future_code", nil, "1.0.0", "Board tidy 1.0.0 couldn’t be checked."),
        ]
        let unnamedChecks = ["capability_missing", "module_off", "consumer_unavailable"].enumerated().map { index, code in
            (code, nil as String?, "1.0.\(index + 1)", "@example/flow-board-tidy 1.0.\(index + 1) couldn’t be checked on Studio.")
        }
        let fallbackChecks = unnamedChecks + namedChecks.suffix(2)
        for (checks, expected) in [(namedChecks, namedChecks.prefix(5).map(\.3) + ["and 2 more"]),
                                   (fallbackChecks, fallbackChecks.map(\.3)),
                                   ([], [])] {
            review["incomplete"] = checks.map { code, module, version, _ in
                let package = code == "dependent_skipped" ? "@example/flow-dependency" : "@example/flow-board-tidy"
                var entry = ["code": code, "package": package, "version": version]
                entry["module_id"] = module
                return entry
            }
            let reply = try JSONSerialization.data(withJSONObject: review)
            let fixture = try Fixture(reference: body, prepare: .success(reply))
            try await fixture.open()
            let sheet = fixture.sheet()
            let page = try #require(sheet.topViewController as? CatalogReviewPage)
            let labels = Self.labels([page.boxes(Self.content().layout).content])
            let start = try #require(labels.firstIndex(of: warning))
            #expect(Array(labels[start...]) == [warning] + expected)
        }
    }

    @Test func unavailableReviewNamesItsTargetOrUsesUnnamedComputer() async throws {
        let body = try Self.recording(Self.picks).reviewBody()
        for (names, label) in [(["studio": "Studio"], "Studio"), ([:], "Unnamed computer")] {
            let fixture = try Fixture(reference: body, prepare: .failure(CocoaError(.fileReadUnknown)))
            try await fixture.open()
            let sheet = fixture.sheet(names: names)
            let page = try #require(sheet.topViewController as? CatalogReviewPage)
            let labels = Self.labels([page.boxes(Self.content().layout).content])
            #expect(labels.first == label && labels.contains("Couldn’t check on \(label)."))
        }
    }

    @Test func applyRefusalExplainsTheUncheckedReleaseAndKeepsRecovery() async throws {
        let incomplete = try Self.recording(("states.json", "prepare-without-flow-consumer")).reviewBody()
        var review = try Self.object(Self.recording(Self.picks).reviewBody())
        review["picks"] = nil
        var subject = try #require(review["subject"] as? [String: Any])
        subject["title"] = "Board tidy"
        review["subject"] = subject
        let complete = try JSONSerialization.data(withJSONObject: review)
        let refusal = try Self.recording(("states.json", "apply-incomplete")).refusal()
        let fixture = try Fixture(reference: complete, prepare: .success(complete), apply: refusal)
        try await fixture.open()
        let task = try #require(fixture.model.approve(displayed: fixture.model.displayID))
        await task.value

        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let boxes = page.boxes(Self.content().layout)
        #expect(Array(Self.labels([boxes.content]).suffix(2)) == [
            "Some packages couldn’t be checked.", "No module on Studio can run Board tidy 1.0.0.",
        ])
        #expect(Self.buttons([boxes.footer]).compactMap(\.accessibilityLabel) == ["Try again", "Cancel"])
        #expect(fixture.model.approve(displayed: fixture.model.displayID) == nil)
        #expect(await fixture.computer.methods == ["catalog.review_prepare", "catalog.review_apply_checked"])

        await fixture.computer.setPreparedReply(incomplete)
        let retry = try #require(fixture.model.checkAgain())
        await retry.value
        let retryFooter = page.boxes(Self.content().layout).footer
        let disabled = try #require(Self.buttons([retryFooter]).first { $0.accessibilityLabel == "Install" })
        #expect(!disabled.isEnabled)
        #expect(await fixture.computer.methods == ["catalog.review_prepare", "catalog.review_apply_checked", "catalog.review_prepare"])
    }

    @Test func recordedPicksNoteIsMeasuredBeforeChoicesAndDoesNotChangeTheApply() async throws {
        let file = "plugin-update-picks-note.json"
        let body = try Self.recording((file, "phone-plugin-update-picks-note-prepare")).reviewBody()
        let saved = try Self.recording((file, "phone-plugin-update-picks-note-apply")).body()
        let fixture = try Fixture(reference: body, prepare: .success(body), applyReceipt: saved, installedVersion: "1.0.0")
        try await fixture.open()
        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)

        var review = try Self.object(body)
        var picks = try #require(review["picks"] as? [String: Any])
        var sections = try #require(picks["sections"] as? [[String: Any]])
        sections[0]["note"] = nil
        picks["sections"] = sections
        review["picks"] = picks
        let withoutNote = try JSONSerialization.data(withJSONObject: review)
        let plainFixture = try Fixture(reference: withoutNote, prepare: .success(withoutNote), installedVersion: "1.0.0")
        try await plainFixture.open()
        let plainSheet = plainFixture.sheet()
        let plainPage = try #require(plainSheet.topViewController as? CatalogReviewPage)

        let noteText = "Fonsos that already use it keep their access."
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let layout = Self.content(width: 280, category: category).layout
            let withNote = page.boxes(layout).content
            let withoutNote = plainPage.boxes(layout).content
            let extraHeight = withNote.size.height - withoutNote.size.height
            #expect(extraHeight > 0)
            #expect(!Self.labels([withoutNote]).contains(noteText))

            let view = withNote.make()
            let all = Self.descendants(view)
            let labels = all.compactMap { $0 as? UILabel }
            let note = try #require(labels.first { $0.text == noteText })
            let count = try #require(labels.first { $0.text == "@cortexkit/plugin-linear · 1.1.0 · Choose 0 to 1" })
            let choice = try #require(all.first { $0 is UIControl && $0.accessibilityLabel == "Ada" })
            let frame = note.convert(note.bounds, to: view)
            let needed = note.sizeThatFits(CGSize(width: frame.width, height: .greatestFiniteMagnitude))
            #expect(frame.height + 1 >= needed.height)
            #expect(extraHeight >= frame.height)
            #expect(count.convert(count.bounds, to: view).maxY <= frame.minY)
            #expect(frame.maxY <= choice.convert(choice.bounds, to: view).minY)
            if category.isAccessibilityCategory { #expect(frame.height > note.font.lineHeight) }
        }

        fixture.model.setSelections(["alfonsos": ["agent_0000000000000001"]], displayed: fixture.model.displayID)
        let apply = try #require(fixture.model.approve(displayed: fixture.model.displayID))
        await apply.value
        guard case .outcome(let notice) = fixture.model.state else {
            Issue.record("Expected the recorded update receipt")
            return
        }
        #expect(notice.outcome == .applied(generation: 8))
        #expect(await fixture.computer.sentSelections == ["alfonsos": ["agent_0000000000000001"]])
        #expect(await fixture.computer.methods == ["catalog.review_prepare", "catalog.review_apply_checked"])
    }

    @Test(arguments: [true, false])
    func theFonsosThatHadAccessComeTicked(_ keepsTick: Bool) async throws {
        let file = "plugin-update-picks-note.json"
        var review = try Self.object(Self.recording((file, "phone-plugin-update-picks-note-prepare")).reviewBody())
        var picks = try #require(review["picks"] as? [String: Any])
        var sections = try #require(picks["sections"] as? [[String: Any]])
        sections[0]["preselected"] = ["agent_0000000000000001"]
        picks["sections"] = sections
        review["picks"] = picks
        let body = try JSONSerialization.data(withJSONObject: review)
        let saved = try Self.recording((file, "phone-plugin-update-picks-note-apply")).body()
        let fixture = try Fixture(reference: body, prepare: .success(body), applyReceipt: saved, installedVersion: "1.0.0")
        try await fixture.open()
        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        func ada() throws -> UIControl {
            let view = page.boxes(Self.content().layout).content.make()
            return try #require(Self.descendants(view).first { $0 is UIControl && $0.accessibilityLabel == "Ada" } as? UIControl)
        }
        #expect(fixture.model.selections == ["alfonsos": ["agent_0000000000000001"]])
        #expect(try ada().accessibilityValue == "Selected" || ada().accessibilityTraits.contains(.selected))
        if !keepsTick {
            try ada().sendActions(for: .touchUpInside)
            #expect(fixture.model.selections.isEmpty)
            return
        }
        let apply = try #require(fixture.model.approve(displayed: fixture.model.displayID))
        await apply.value
        #expect(await fixture.computer.sentSelections == ["alfonsos": ["agent_0000000000000001"]])
    }

    @Test func incompleteUpdateKeepsItsUpdateButtonDisabled() async throws {
        let body = try Self.recording(("states.json", "prepare-update")).reviewBody()
        var review = try Self.object(body)
        review["complete"] = false
        let reply = try JSONSerialization.data(withJSONObject: review)
        let fixture = try Fixture(reference: body, prepare: .success(reply), installedVersion: "1.0.0")
        try await fixture.open()
        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let boxes = page.boxes(Self.content().layout)
        let controls = Self.buttons([boxes.footer])
        #expect(controls.compactMap(\.accessibilityLabel) == ["Update", "Try again", "Cancel"])
        #expect(controls.first?.isEnabled == false)
        #expect(Self.labels([boxes.content]).last == "Some packages couldn’t be checked.")
        #expect(fixture.model.approve(displayed: fixture.model.displayID) == nil)
        #expect(await fixture.computer.methods == ["catalog.review_prepare"])
    }

    @Test func hostedSharedQuestionDrawsOnceAndSendsOneAnswerPerSection() async throws {
        let body = try Self.recording(Self.sharedPicks).reviewBody()
        let review = try CatalogReview.decode(body)
        let shared = "Which Fonsos may use Alpha (@example) and Beta (@example)?"
        let single = "Which Fonsos may use Gamma (@example) after this update? Access ends for anyone not picked."
        let ada = "agent_0000000000000001", grace = "agent_0000000000000002"
        let receipt = try Self.recording((Self.sharedPicks.0, "phone-shared-and-single-apply")).body()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = try Fixture(reference: body, prepare: .success(body), applyReceipt: receipt, installedVersion: "1.0.0")
            try await fixture.open()
            defer { fixture.model.close() }
            #expect(fixture.model.selections == ["alfonsos-2": [ada, grace]])
            let category = UIContentSizeCategory.large
            try await Self.withHostedSheet(fixture, category: category, style: style, button: "Update, then verify it’s you") { window, _, page in
                let labels = Self.labels([page.boxes(Self.content().layout).content])
                #expect(labels.filter { $0 == shared }.count == 1)
                #expect(labels.filter { $0 == single }.count == 1)
                #expect(labels.contains("@example/plugin-alpha · 1.0.0\n@example/plugin-beta · 1.0.0\nChoose 0 to 2"))
                try await readTestProgress("The shared question did not scroll into view") {
                    page.view.layoutIfNeeded()
                    guard let heading = Self.sourceView(in: page, text: shared),
                          let footer = Self.mountedControl("Update, then verify it’s you", in: page) else { return false }
                    let frame = heading.convert(heading.bounds, to: window)
                    if frame.minY > 0 && frame.maxY < footer.convert(footer.bounds, to: window).minY { return true }
                    page.reveal(heading)
                    return false
                }
                await WatchTestSupport.settle()
                try await Task.sleep(for: .milliseconds(600))
                try Self.capture(window, "shared-plugin-picks", category: category)

                if style == .light {
                    @MainActor func adaControl(in question: String) throws -> UIControl {
                        let buttons = Self.buttons([page.boxes(Self.content().layout).content])
                        return try #require(buttons.first { $0.accessibilityLabel == "Ada" && $0.accessibilityHint == question })
                    }
                    try adaControl(in: shared).sendActions(for: .touchUpInside)
                    try adaControl(in: single).sendActions(for: .touchUpInside)
                    let votes = ["alfonsos": [ada], "alfonsos-2": [grace]]
                    #expect(fixture.model.selections == votes)
                    let apply = try #require(fixture.model.approve(displayed: fixture.model.displayID))
                    await apply.value
                    #expect(await fixture.computer.sentSelections == votes)
                }
            }
        }

        let previous = try CatalogReview.decode(Self.recording((Self.sharedPicks.0, "phone-two-updates-prepare")).reviewBody())
        let changes = Self.labels(Self.content().changes(from: previous, to: review))
        #expect(changes.filter { $0.contains(shared) }.count == 1)
    }

    @Test func aReviewThatNeedsANewerAppShowsUpdateInsteadOfRetry() async throws {
        let body = try Self.recording(Self.sharedPicks).reviewBody()
        let review = try CatalogReview.decode(body)
        let replaced = ManagementModuleSource(moduleID: "entorhinal", prefrontalModuleID: "prefrontal").attributing(
            FedFailure.moduleError(code: "review_replaced", message: "Review replaced", detail: .object(["review_id": .string(review.identity.id)])))
        let refusal = try Self.recording((Self.sharedPicks.0, "phone-shared-and-single-get-without-accepts")).refusal()
        let fixture = try Fixture(reference: body, prepare: .failure(replaced), installedVersion: "1.0.0")
        await fixture.computer.setGetFailure(refusal)
        try await fixture.open()
        defer { fixture.model.close() }
        try await readTestProgress("The refusal was not presented") {
            if case .failed(.refused, .closeOnly) = fixture.model.state { return true }
            return false
        }
        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let boxes = page.boxes(Self.content().layout)
        let labels = Self.labels([boxes.content])
        #expect(labels.contains("Update Alfonso on this phone to see this review."))
        #expect(!labels.contains { $0.contains("review_requires_newer_app") })
        #expect(Self.buttons([boxes.footer]).compactMap(\.accessibilityLabel) == ["Update", "Close"])
        #expect(await fixture.computer.methods == ["catalog.review_prepare", "catalog.review_get"])
    }

    @Test func applyChangedClearsSameOptionsAndKeepsChangeListAfterBack() async throws {
        // Derived: add the two recorded pick sections to both the old review and
        // the apply-changed successor. Give two different options the same label.
        let pickBody = try Self.recording(Self.picks).reviewBody()
        let picks = try #require(try Self.object(pickBody)["picks"] as? [String: Any])
        var sections = try #require(picks["sections"] as? [[String: Any]])
        for index in sections.indices {
            sections[index]["package"] = "@example/flow-remind-at"
            var options = try #require(sections[index]["options"] as? [[String: Any]])
            options[0]["label"] = "Same option"
            sections[index]["options"] = options
        }
        var first = try Self.object(Self.recording(Self.flow).reviewBody())
        first["picks"] = ["sections": sections]
        let initial = try JSONSerialization.data(withJSONObject: first)
        var changed = try Self.recording(("refusals.json", "apply-changed")).refusal()
        let successorData = try JSONEncoder().encode(try #require(changed.detail))
        var successor = try Self.object(CatalogReviewFixtureBody.restoringDigest(in: successorData))
        successor["picks"] = ["sections": sections]
        let decoded = try #require(ManagementCallError.decodeDetail(successor))
        changed.detail = decoded
        let fixture = try Fixture(reference: initial, prepare: .success(initial), apply: changed)
        try await fixture.open()
        let sheet = fixture.sheet()
        let parent = try #require(sheet.topViewController as? CatalogReviewPage)
        let layout = Self.content().layout

        func choose(_ section: String) throws -> UIControl {
            let choices = Self.buttons([parent.boxes(layout).content])
            return try #require(choices.first { $0.accessibilityLabel == "Same option" && $0.accessibilityHint == section })
        }
        func approve() throws -> UIControl {
            try #require(Self.buttons([parent.boxes(layout).footer]).first { $0.accessibilityLabel == "Install, then verify it’s you" })
        }
        let oldCalendar = try choose("Calendars this pack may read")
        oldCalendar.sendActions(for: .touchUpInside)
        try choose("Room for the daily digest").sendActions(for: .touchUpInside)
        #expect(fixture.model.selections == ["calendar": ["also-bound"], "digest": ["room-planning"]])
        let oldApprove = try approve()
        #expect(oldApprove.isEnabled)
        oldApprove.sendActions(for: .touchUpInside)
        #expect(await WatchTestSupport.eventually {
            if case .ready(let ready) = fixture.model.state { return ready.previous != nil }
            return false
        })
        #expect(fixture.model.selections.isEmpty)
        #expect(try approve().isEnabled == false)
        oldCalendar.sendActions(for: .touchUpInside)
        oldApprove.sendActions(for: .touchUpInside)
        #expect(fixture.model.selections.isEmpty)
        #expect(await fixture.computer.methods == ["catalog.review_prepare", "catalog.review_apply_checked"])

        let rows = parent.boxes(layout).content
        let source = try #require(Self.buttons([rows]).first { $0.accessibilityLabel == "Source code" })
        source.sendActions(for: .touchUpInside)
        let child = try #require(sheet.topViewController as? CatalogReviewChildPage)
        child.close?()
        #expect(await WatchTestSupport.eventually { sheet.topViewController === parent })
        let texts = Self.labels([parent.boxes(layout).content])
        #expect(texts.contains("What changed"))
        #expect(texts.filter { $0 == "Now also posts to the team channel." }.count == 2)
        #expect(fixture.model.selections.isEmpty)
    }

    @Test func expiryOnlyOffersCheckAgainAndAnOldControlCannotApprove() async throws {
        let initial = try Self.recording(Self.flow).reviewBody()
        let fixture = try Fixture(reference: initial, prepare: .success(initial))
        try await fixture.open()
        let sheet = fixture.sheet()
        let parent = try #require(sheet.topViewController as? CatalogReviewPage)
        let layout = Self.content().layout
        let oldApprove = try #require(Self.buttons([parent.boxes(layout).footer]).first { $0.accessibilityLabel == "Install, then verify it’s you" })
        #expect(oldApprove.isEnabled)
        let expiry = try CatalogReview.decode(initial).identity.expiresAtMilliseconds
        fixture.clock.set(expiry)
        NotificationCenter.default.post(name: UIApplication.significantTimeChangeNotification, object: nil)
        oldApprove.sendActions(for: .touchUpInside)
        #expect(Self.buttons([parent.boxes(layout).footer]).compactMap(\.accessibilityLabel) == ["Check again", "Cancel"])
        #expect(await fixture.computer.methods == ["catalog.review_prepare"])
    }

    @Test func aMountedReviewFollowsThePendingChangesHeading() async throws {
        let body = try Self.recording(Self.picks).reviewBody()
        let fixture = try Fixture(reference: body, prepare: .success(body))
        try await fixture.open()
        let model = fixture.model
        let binding = try #require(fixture.store.binding(accountID: model.accountID, computerKey: "studio"))
        try await Self.withHostedSheet(fixture, category: .accessibilityExtraLarge) { window, _, page in
            @MainActor func headings() -> [String] {
                window.layoutIfNeeded()
                return Self.descendants(page.view).compactMap { view in
                    guard let title = view as? UILabel, title.accessibilityTraits.contains(.header) else { return nil }
                    return title.accessibilityLabel
                }
            }
            try #require(headings().contains("Review installation"))
            let change = CatalogReviewRequest.Change.update(name: model.link.package.name, version: "2.0.0")
            fixture.store.rememberApplyingReview("other-visit", on: binding, link: model.link,
                target: .init(change: change, kind: .flow, installedVersion: "1.0.0"))
            try await readTestProgress("The new pending summary did not appear") {
                CatalogKeyUIKitFixture.text(in: page).contains("We haven’t heard back yet. Check the status before trying again.")
            }
            let labels = headings()
            #expect(labels.contains("Review update"))
            #expect(!labels.contains("Review installation"))
            #expect(await fixture.computer.methods == ["catalog.review_prepare"])
        }
    }

    @Test func sharedStatusAndNoticeKeepTheirOwnPackageSummary() async throws {
        let body = try Self.recording(Self.picks).reviewBody()
        let status = Data(#"{"state":"applied","generation":7}"#.utf8)
        let fixture = try Fixture(reference: body, prepare: .success(body), status: status)
        try await fixture.open()
        let model = fixture.model
        let sheet = fixture.sheet()
        let page = try #require(sheet.topViewController as? CatalogReviewPage)
        let package = model.link.package
        let peer = try #require(fixture.store.binding(accountID: model.accountID, computerKey: "studio"))
        let change = CatalogReviewRequest.Change.update(name: package.name, version: "2.0.0")
        let target = CatalogReview.DirectTarget(change: change, kind: .flow, installedVersion: "1.0.0")
        let sharedTitle = "Board tidy release"
        fixture.store.rememberApplyingReview("retained-update", on: peer, link: .init(package: package, title: sharedTitle), target: target)

        @MainActor func labels() -> [String] { Self.labels([page.boxes(Self.content().layout).content]) }
        let pending = labels()
        #expect(pending.contains("We haven’t heard back yet. Check the status before trying again."))
        #expect(pending.contains(sharedTitle) && pending.contains("Version 2.0.0") && pending.contains(package.name))
        #expect(!pending.contains("Version 1.0.0"))
        let check = try #require(model.checkStatus())
        await check.value
        let notice = try #require(fixture.store.notice(for: package, accountID: model.accountID))
        #expect(model.state == .outcome(notice))
        let unconsumed = labels()
        #expect(unconsumed.contains("The decision was carried out."))
        #expect(unconsumed.contains(sharedTitle) && unconsumed.contains("Version 2.0.0"))
        try #require(model.showNotice())
        #expect(fixture.store.notice(for: package, accountID: model.accountID) == nil)
        #expect(labels() == unconsumed)
    }

    @Test func hostedInstallTracksAnAddKeyVisitInAnotherWindow() async throws {
        var review = try Self.object(Self.recording(("phone-key-provider.json", "phone-prepare-flow-watch")).reviewBody())
        let needs = try #require(review["needs"] as? [[String: Any]])
        // The published capture masks the reference as "<connect-ref-2>". Add key
        // is offered only for a reference its save request can carry (1 to 128
        // ASCII letters, digits, '.', '-', '_' or ':'), so the review would offer
        // none. Use "review:2" without modifying the checked-in capture.
        review["needs"] = needs.map { $0.merging(["connect_ref": "review:2"]) { _, valid in valid } }
        let body = try JSONSerialization.data(withJSONObject: review)
        let fixture = try Fixture(reference: body, prepare: .success(body), computerNames: ["studio": "Studio"])
        let description = Data(#"{"providers":{"openai":{"display_name":"OpenAI (API Key)","mode":"key","connected":false}}}"#.utf8)
        await fixture.computer.setConnectionReply(description)
        try await fixture.open()
        let otherModel = fixture.makeVisit()
        let otherRead = try #require(otherModel.open(fixture.offer))
        await otherRead.value

        let install = "Install, then verify it’s you"
        try await Self.withHostedSheet(fixture, category: .large) { firstWindow, _, first in
            try await readTestProgress("The first review did not finish its sign-in check") {
                firstWindow.layoutIfNeeded()
                return Self.mountedControl("Add key", in: first) != nil
            }
            try await Self.withHostedSheet(fixture, model: otherModel, category: .large) { secondWindow, sheet, second in
                #expect(firstWindow !== secondWindow)
                try await readTestProgress("The second review did not offer Add key") {
                    secondWindow.layoutIfNeeded()
                    return Self.mountedControl("Add key", in: second) != nil
                }
                let oldInstall = try Self.control(install, in: first)
                try #require(oldInstall.isEnabled)
                try Self.control("Add key", in: second).sendActions(for: .touchUpInside)
                let child = try await CatalogKeyUIKitFixture.child(in: sheet)
                try #require(otherModel.keySave != nil && !fixture.model.canApprove)
                try await readTestProgress("Install stayed enabled while Add key was open in the other window") {
                    firstWindow.layoutIfNeeded()
                    return Self.mountedControl(install, in: first)?.isEnabled == false
                }
                oldInstall.sendActions(for: .touchUpInside)
                #expect(!fixture.store.suppressesOffer(for: fixture.offer.package))

                try Self.control("Cancel", in: child).sendActions(for: .touchUpInside)
                try await readTestProgress("Install stayed disabled after the other window cancelled Add key") {
                    firstWindow.layoutIfNeeded()
                    return Self.mountedControl(install, in: first)?.isEnabled == true
                }
                #expect(otherModel.keySave == nil && fixture.model.canApprove)
                #expect(!(await fixture.computer.methods).contains("catalog.review_apply_checked"))
            }
        }
    }

    @Test func hostedSitesOnlyChangeShowsLiteralBeforeAndAfter() async throws {
        for shared in [false, true] {
            let size: UIContentSizeCategory = shared ? .accessibilityExtraExtraExtraLarge : .large
            let (initial, changed, oldText, newText) = try Self.abilityWithChangedSites(shared: shared)
            let fixture = try Fixture(reference: initial, prepare: .success(initial), apply: changed)
            try await fixture.open()
            try await Self.withHostedSheet(fixture, category: size) { window, sheet, parent in
                let expectedPackages = shared ? 2 : 1
                #expect(Self.text(in: parent).filter { $0 == oldText }.count == 1)
                #expect(!Self.text(in: parent).contains(newText))
                let submit = try Self.control("Install, then verify it’s you", in: parent)
                try Self.activate(submit, in: window)
                try await readTestProgress("The successor did not replace the first review") {
                    if case .ready(let ready) = fixture.model.state { return ready.previous != nil }
                    return false
                }
                try await readTestProgress("The successor was not redrawn") {
                    parent.view.layoutIfNeeded()
                    return Self.text(in: parent).contains(newText)
                }
                let rendered = Self.text(in: parent)
                #expect(rendered.contains("What changed"))
                #expect(rendered.filter { $0 == "Access" }.count == expectedPackages)
                #expect(rendered.filter { $0 == oldText }.count == expectedPackages)
                #expect(rendered.filter { $0 == newText }.count == expectedPackages + 1)
                #expect(sheet.topViewController === parent)
                #expect(await fixture.computer.methods == ["catalog.review_prepare", "catalog.review_apply_checked"])
                try Self.capture(window, shared ? "changed-access-shared" : "changed-access", category: size)
            }
        }
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func recordedAbilitySectionIsShownAsServed(category: UIContentSizeCategory) async throws {
        // Browser and Computer Use builds this section from its Install check
        // 1.1.0 reply. The section is text only: no facts array to draw.
        let phone = try Self.recording(Self.ability).reviewBody()
        let app = try Self.recording(("sections.json", "app-ability")).reviewBody()
        let served = try #require((try Self.object(phone)["sections"] as? [[String: Any]])?.first)
        #expect(Set(served.keys) == ["label", "module_id", "packages", "text"])
        let label = "Abilities (Browser and Computer Use)"
        let name = "@cortexkit/ability-install-check"
        let text = "Install check (@cortexkit/ability-install-check · version 1.1.0)\nIt can read.\n"
            + "Sites: https://example.com.\nEach Fonso can use it only after you turn it on in that Fonso's settings."
        #expect(served["text"] as? String == text)

        let review = try CatalogReview.decode(phone)
        try #require(review.sections.count == 1)
        let section = review.sections[0]
        #expect(section.moduleID == "cerebellum" && section.label == label)
        guard case .text(let shown, let packages) = section.content else {
            Issue.record("The ability section was not read as text: \(section.content)")
            return
        }
        #expect(shown == text)
        #expect(packages.map(\.name) == [name] && packages.map(\.version) == ["1.1.0"])
        // The desktop's recording of the same install serves the same section.
        #expect(try CatalogReview.decode(app).sections == review.sections)
        // The publisher comes from the package row, not from the section.
        let row = try #require(review.packages.first { $0.package.name == name })
        #expect(row.publisher?.scope == "@cortexkit" && row.publisher?.firstParty == true)

        let rows = Self.labels(Self.content(category: category).rows(review))
        let start = try #require(rows.firstIndex(of: label))
        #expect(Array(rows.dropFirst(start + 1)) == [text])
        #expect(rows.contains("CortexKit · Version 1.1.0"))
        #expect(!rows.contains("This package is from an outside publisher."))

        let fixture = try Fixture(reference: phone, prepare: .success(phone))
        try await fixture.open()
        try await Self.withHostedSheet(fixture, category: category) { _, _, page in
            page.view.layoutIfNeeded()
            let drawn = Self.text(in: page)
            #expect(drawn.filter { $0 == label }.count == 1)
            #expect(drawn.filter { $0 == text }.count == 1)
            #expect(!drawn.contains("\(name) · 1.1.0"))
            #expect(drawn.contains("CortexKit · Version 1.1.0"))
            #expect(!drawn.contains("This package is from an outside publisher."))
            // Flow and plugin facts would add these rows; a text section has none.
            #expect(!drawn.contains("Can read") && !drawn.contains("Service connection"))
            #expect(await fixture.computer.methods == ["catalog.review_prepare"])
        }
    }

    @Test func publisherVerificationBelongsToEachPackage() async throws {
        let original = try Self.recording(("agent-plugin-third-party-dependency.json", "agent-plugin-third-party-dependency-prepare")).reviewBody()
        let fixture = try Fixture(reference: original, prepare: .success(original))
        try await fixture.open()
        try await Self.withHostedSheet(fixture, category: .large) { _, _, page in
            page.view.layoutIfNeeded()
            let drawn = Self.text(in: page)
            #expect(drawn.contains("CortexKit · Version 1.0.0"))
            #expect(drawn.contains("@example · Version 1.0.0"))
        }

        let ability = try Self.recording(Self.ability).reviewBody()
        var object = try Self.object(ability)
        var packages = try #require(object["packages"] as? [[String: Any]])
        var publisher = try #require(packages[0]["publisher"] as? [String: Any])
        publisher["first_party"] = false
        packages[0]["publisher"] = publisher
        object["packages"] = packages
        let body = try JSONSerialization.data(withJSONObject: object)
        let unverified = try Fixture(reference: body, prepare: .success(body))
        try await unverified.open()
        try await Self.withHostedSheet(unverified, category: .large) { _, _, page in
            page.view.layoutIfNeeded()
            let drawn = Self.text(in: page)
            #expect(drawn.contains("@cortexkit · Version 1.1.0"))
            #expect(!drawn.contains("CortexKit · Version 1.1.0"))
        }
    }

    @Test(arguments: ["app-ability", "app-memory-pack", "phone-memory-pack"])
    func recordedTextSectionKeepsOnlyUsefulAssociations(caseName: String) async throws {
        let body = try Self.recording(("sections.json", caseName)).reviewBody()
        let ability = caseName == "app-ability"
        let label = ability ? "Abilities (Browser and Computer Use)" : "Memory profiles (Magic Context)"
        let association = ability ? "@cortexkit/ability-install-check · 1.1.0" : "@example/memory-project-pack · 1.0.0"
        let fixture = try Fixture(reference: body, prepare: .success(body))
        try await fixture.open()
        try await Self.withHostedSheet(fixture, category: .large) { _, _, page in
            page.view.layoutIfNeeded()
            let drawn = Self.text(in: page)
            #expect(drawn.contains(label))
            #expect(drawn.contains(association) == !ability)
            #expect(drawn.contains("Studio"))
            #expect(Self.mountedControl("Install, then verify it’s you", in: page) != nil)
        }
    }

    @Test(arguments: ["Install check (@cortexkit/ability-install-check · version 1.1.1)",
                      "Install check (@cortexkit/ability-install-check-extra · version 1.1.0)",
                      "Access details\nInstall check (@cortexkit/ability-install-check · version 1.1.0)"])
    func textSectionKeepsAssociationWhenFirstLineDoesNotIdentifyVersion(text: String) async throws {
        let original = try Self.recording(Self.ability).reviewBody()
        var object = try Self.object(original)
        var sections = try #require(object["sections"] as? [[String: Any]])
        sections[0]["text"] = text
        object["sections"] = sections
        let body = try JSONSerialization.data(withJSONObject: object)
        let fixture = try Fixture(reference: body, prepare: .success(body))
        try await fixture.open()
        try await Self.withHostedSheet(fixture, category: .large) { _, _, page in
            page.view.layoutIfNeeded()
            let drawn = Self.text(in: page)
            #expect(drawn.contains("@cortexkit/ability-install-check · 1.1.0"))
            #expect(drawn.contains(text))
        }
    }

    @Test(arguments: [false, true])
    func hostedFonsoChoicesSendOnlyTheSelectedTeam(clearBoth: Bool) async throws {
        let body = try Self.recording(("plugin-picks-empty.json", "phone-picks-empty-prepare")).reviewBody()
        let fixture = try Fixture(reference: body, prepare: .success(body), apply: ManagementCallError(message: "Test refusal"))
        try await fixture.open()
        defer { fixture.model.close() }
        let category: UIContentSizeCategory = clearBoth ? .accessibilityExtraExtraExtraLarge : .large
        try await Self.withHostedSheet(fixture, category: category) { window, _, page in
            let engineering = "Ada (Engineering)", planning = "Ada (Planning)"
            let scroll = try #require(page.bodyView.superview as? UIScrollView)
            // Every choice invalidates the previous controls and starts a fresh
            // sign-in check. The checkmark can appear in the intermediate layout.
            @MainActor func waitForChoices() async throws {
                try await readTestProgress("The connection check did not settle") {
                    page.view.layoutIfNeeded()
                    return Self.text(in: page).contains("Couldn’t check what’s connected.")
                }
            }
            @MainActor func revealChoice(_ name: String) async throws -> UIControl {
                let button = try Self.control(name, in: page)
                #expect(button.accessibilityHint == "Which Fonsos may use Linear?")
                page.reveal(button)
                try await readTestProgress("The current choice did not become tappable: \(name)") {
                    button.window === window && !scroll.isScrollAnimating && Self.isHittable(button, in: window)
                }
                return button
            }
            @MainActor func toggle(_ name: String, selected: Bool) async throws {
                let button = try await revealChoice(name)
                let before = fixture.model.displayID
                try Self.activate(button, in: window)
                try #require(fixture.model.displayID != before)
                try await waitForChoices()
                let redrawn = try Self.control(name, in: page)
                #expect(redrawn !== button && button.window == nil)
                #expect(redrawn.accessibilityTraits.contains(.selected) == selected)
            }
            try await waitForChoices()
            try await toggle(engineering, selected: true)
            try await toggle(planning, selected: true)
            try await toggle(engineering, selected: false)
            if clearBoth { try await toggle(planning, selected: false) }
            let chosen = try await revealChoice(planning)
            #expect(chosen.accessibilityTraits.contains(.selected) == !clearBoth)
            try Self.capture(window, "plugin-teams", category: category)
            try Self.activate(try Self.control("Install, then verify it’s you", in: page), in: window)
            try await readTestProgress("The reviewed choices did not reach the simulated computer") {
                await fixture.computer.sentSelections != nil
            }
            #expect(await fixture.computer.sentSelections == ["alfonsos": clearBoth ? [] : ["agent_0000000000000002"]])
            #expect(await fixture.computer.methods == ["catalog.review_prepare", "catalog.review_apply_checked"])
        }
    }

    @Test func hostedCatalogPicturesUseCheckedFixturesAndPinnedControls() async throws {
        let cto = try Self.recording(Self.cto).reviewBody()
        let chunks = try ["phone-source-first-chunk", "phone-source-last-chunk"].map { name in
            try Self.recording(("phone.json", name)).body()
        }
        var sourceBytes = Data()
        for chunk in chunks {
            let fields = try Self.object(chunk)
            let base64 = try #require(fields["bytes"] as? String)
            sourceBytes.append(try #require(Data(base64Encoded: base64)))
        }
        let sourceText = try #require(String(data: sourceBytes, encoding: .utf8))
        let ability = try Self.recording(Self.ability).reviewBody()
        let picks = try Self.recording(Self.picks).reviewBody()
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let style: UIUserInterfaceStyle = category.isAccessibilityCategory ? .dark : .light
            let ctoFixture = try Fixture(reference: cto, prepare: .success(cto), source: chunks.map { .success($0) })
            try await ctoFixture.open()
            try await Self.withHostedSheet(ctoFixture, category: category, style: style) { window, sheet, parent in
                #expect(Self.text(in: parent).contains("A chief technology officer"))
                try Self.capture(window, "phone-prepare-cto", category: category)
                let source = try Self.control("Source code", in: parent)
                parent.reveal(source)
                try await Self.waitUntilVisible(source, in: window)
                try Self.activate(source, in: window)
                try await readTestProgress("The checked source was not displayed") {
                    // Loading the bytes can finish before the navigation slide.
                    // Capture only when the source has replaced the review.
                    guard let page = sheet.topViewController as? CatalogReviewChildPage,
                          sheet.transitionCoordinator == nil, page.view.window === window,
                          parent.viewIfLoaded?.window == nil else { return false }
                    page.view.layoutIfNeeded()
                    return Self.sourceView(in: page, text: sourceText) != nil
                }
                #expect(await ctoFixture.computer.sourceOffsets == [0, 16_384])
                try Self.capture(window, "source-child", category: category)
                let page = try #require(sheet.topViewController as? CatalogReviewChildPage)
                let sourceView = try #require(Self.sourceView(in: page, text: sourceText))
                let scroll = page.scroll
                let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
                try #require(end > scroll.bounds.height)
                for y in [scroll.contentOffset.y, end / 2, end] {
                    scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                    window.layoutIfNeeded()
                    try Self.checkSourceInk(sourceView, in: window, scroll: scroll, style: style)
                }
                try Self.capture(window, "source-end", category: category)
            }
            let abilityFixture = try Fixture(reference: ability, prepare: .success(ability))
            try await abilityFixture.open()
            try await Self.withHostedSheet(abilityFixture, category: category, style: style) { window, _, parent in
                #expect(Self.text(in: parent).contains { $0.contains("Sites: https://example.com.") })
                try Self.capture(window, "phone-ability", category: category)
            }
            let picksFixture = try Fixture(reference: picks, prepare: .success(picks))
            try await picksFixture.open()
            try await Self.withHostedSheet(picksFixture, category: category, style: style) { window, _, parent in
                let options = ["Work calendar", "Personal (iCloud)", "Shared calendar", "Planning", "Updates"]
                #expect(options.allSatisfy { option in Self.mountedControl(option, in: parent) != nil })
                #expect(try Self.control("Install, then verify it’s you", in: parent).isEnabled == false)
                let picked = try Self.control("Personal (iCloud)", in: parent)
                parent.reveal(picked)
                try await Self.waitUntilVisible(picked, in: window)
                try Self.capture(window, "phone-install-with-picks", category: category)
                try Self.activate(picked, in: window)
                try await readTestProgress("The choice did not redraw as selected") {
                    parent.view.layoutIfNeeded()
                    return Self.mountedControl("Personal (iCloud)", in: parent)?.accessibilityTraits.contains(.selected) == true
                }
                #expect(picksFixture.model.selections == ["calendar": ["cal-personal"]])
                #expect(await picksFixture.computer.methods == ["catalog.review_prepare"])
            }
        }
    }

    @Test func hostedStaleSourceRetryCannotReadAfterBack() async throws {
        let cto = try Self.recording(Self.cto).reviewBody()
        let unavailable = ManagementCallError(message: "Scripted source read failure")
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let fixture = try Fixture(reference: cto, prepare: .success(cto), source: Array(repeating: .failure(unavailable), count: 3))
            try await fixture.open()
            try await Self.withHostedSheet(fixture, category: category) { window, sheet, parent in
                @MainActor func openSource() async throws -> CatalogReviewChildPage {
                    let source = try Self.control("Source code", in: parent)
                    parent.reveal(source)
                    try await Self.waitUntilVisible(source, in: window)
                    try Self.activate(source, in: window)
                    try await readTestProgress("The source retry was not mounted") {
                        guard let child = sheet.topViewController as? CatalogReviewChildPage else { return false }
                        return Self.mountedControl("Try again", in: child) != nil && sheet.transitionCoordinator == nil
                    }
                    return try #require(sheet.topViewController as? CatalogReviewChildPage)
                }

                let child = try await openSource()
                let retry = try Self.control("Try again", in: child)
                try await Self.waitUntilVisible(retry, in: window)
                try Self.activate(retry, in: window)
                try await readTestProgress("A live Retry must issue another source read") {
                    await fixture.computer.sourceOffsets.count == 2
                }
                try await readTestProgress("The second failure did not install a new Retry control") {
                    guard let next = Self.mountedControl("Try again", in: child) else { return false }
                    return next !== retry
                }
                let staleRetry = try Self.control("Try again", in: child)
                try Self.activate(try Self.control("Back", in: child), in: window)
                try await readTestProgress("Back did not restore the review") {
                    sheet.topViewController === parent && sheet.transitionCoordinator == nil
                }
                #expect(staleRetry.window == nil)
                // Deliver the old control's action even though it can no longer be hit.
                staleRetry.sendActions(for: .touchUpInside)
                await WatchTestSupport.settle()
                #expect(await fixture.computer.sourceOffsets == [0, 0])
                #expect(fixture.model.canApprove)

                let reopened = try await openSource()
                staleRetry.sendActions(for: .touchUpInside)
                await WatchTestSupport.settle()
                #expect(reopened !== child)
                #expect(await fixture.computer.sourceOffsets == [0, 0, 0])
            }
        }
    }

    private static func abilityWithChangedSites(shared: Bool) throws -> (Data, ManagementCallError, String, String) {
        let original = try recording(ability).reviewBody()
        var initial = try object(original)
        var sections = try #require(initial["sections"] as? [[String: Any]])
        var section = try #require(sections.first)
        let oldText = try #require(section["text"] as? String)
        let oldSite = "Sites: https://example.com."
        try #require(oldText.contains(oldSite))
        let newText = oldText.replacingOccurrences(of: oldSite, with: "Sites: https://Example.test/Exact?site=1.")
        if shared {
            // Derived: one recorded text section covers two reviewed abilities.
            let second = "@cortexkit/ability-second-install-check"
            var packages = try #require(initial["packages"] as? [[String: Any]])
            var package = try #require(packages.first)
            package["name"] = second
            packages.append(package)
            initial["packages"] = packages
            var associations = try #require(section["packages"] as? [[String: Any]])
            associations.append(["package": second, "version": try #require(package["version"] as? String)])
            section["packages"] = associations
            sections[0] = section
            initial["sections"] = sections
        }
        // The text is the only decision detail changed in this successor.
        var successor = initial
        successor["review_id"] = "derived-sites-changed"
        section["text"] = newText
        sections[0] = section
        successor["sections"] = sections
        let decoded = try #require(ManagementCallError.decodeDetail(successor))
        let refusal = ManagementCallError(message: "The review changed", code: "review_changed", detail: decoded)
        return (shared ? try JSONSerialization.data(withJSONObject: initial) : original, refusal, oldText, newText)
    }

    private static func withHostedSheet(_ fixture: Fixture, model: CatalogReviewDecisionModel? = nil,
                                        category: UIContentSizeCategory, style: UIUserInterfaceStyle = .light,
                                        button: String = "Install, then verify it’s you",
                                        run: @MainActor (UIWindow, CatalogReviewSheet, CatalogReviewPage) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: {
            let presenter = UIViewController()
            presenter.view.backgroundColor = PaperPalette.paper
            return presenter
        }) { window, presenter in
            let sheet = fixture.sheet(for: model)
            await withCheckedContinuation { continuation in
                presenter.present(sheet, animated: false) { continuation.resume() }
            }
            let parent = try #require(sheet.topViewController as? CatalogReviewPage)
            try await readTestProgress("The review was not presented in the hosted window") {
                window.layoutIfNeeded()
                return parent.viewIfLoaded?.window === window && Self.mountedControl(button, in: parent) != nil
            }
            #expect(parent.traitCollection.preferredContentSizeCategory == category)
            try await run(window, sheet, parent)
        }
    }

    private static func text(in page: UIViewController) -> [String] {
        guard let view = page.viewIfLoaded else { return [] }
        return descendants(view).compactMap { ($0 as? UILabel)?.text }
    }

    private static func mountedControl(_ title: String, in page: UIViewController) -> UIControl? {
        guard let view = page.viewIfLoaded, view.window != nil else { return nil }
        return descendants(view).compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == title }
    }

    private static func control(_ title: String, in page: UIViewController) throws -> UIControl {
        // Back schedules a rebuild of the review. Finish it before keeping a
        // button, or reveal() can replace that button while laying out the page.
        page.viewIfLoaded?.layoutIfNeeded()
        return try #require(mountedControl(title, in: page), "Missing hosted control: \(title)")
    }

    private static func isHittable(_ control: UIControl, in window: UIWindow) -> Bool {
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        guard let hit = window.hitTest(center, with: nil) else { return false }
        return hit === control || hit.isDescendant(of: control)
    }

    private static func waitUntilVisible(_ control: UIControl, in window: UIWindow) async throws {
        try await readTestProgress("Control did not scroll into view: \(control.accessibilityLabel ?? "")") {
            isHittable(control, in: window)
        }
    }

    private static func activate(_ control: UIControl, in window: UIWindow) throws {
        try #require(control.isEnabled && isHittable(control, in: window))
        control.sendActions(for: .touchUpInside)
    }

    private static func sourceView(in page: UIViewController, text: String) -> UIView? {
        descendants(page.view).first { view in
            let shown = (view as? UILabel)?.text ?? (view as? UITextView)?.text
            return shown?.utf8.elementsEqual(text.utf8) == true
        }
    }

    // A very tall label can have the correct text and accessibility bounds
    // but no painted glyphs. Look inside the source, away from the card edge.
    private static func checkSourceInk(_ source: UIView, in window: UIWindow, scroll: UIScrollView,
                                      style: UIUserInterfaceStyle) throws {
        let visible = source.convert(source.bounds, to: window).intersection(window.bounds)
            .intersection(scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: window))
        try #require(visible.height > 100 && visible.width > 100)
        let band = CGRect(x: visible.minX + 8, y: visible.midY - 48, width: visible.width - 16, height: 96)
        let scale = UIKitComparison.renderScale
        let image = try UIKitComparison.capture(window)
        let crop = try #require(UIImage(data: image.png)?.cgImage?.cropping(to:
            band.applying(CGAffineTransform(scaleX: scale, y: scale)).integral))
        let context = try #require(CGContext(data: nil, width: crop.width, height: crop.height,
            bitsPerComponent: 8, bytesPerRow: crop.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let ink = withExtendedLifetime(context) {
            UnsafeBufferPointer(start: bytes, count: crop.width * crop.height).count { style == .dark ? $0 > 160 : $0 < 120 }
        }
        #expect(ink > 200, "Blank source at offset \(scroll.contentOffset.y), height \(source.bounds.height)")
    }

    private static func capture(_ window: UIWindow, _ screen: String, category: UIContentSizeCategory) throws {
        let device = window.traitCollection.userInterfaceIdiom == .pad ? "ipad" : "phone"
        guard let folder = try TestRenders.folder(device) else { return }
        let size = category.isAccessibilityCategory ? "axxxl" : "large"
        let style = window.traitCollection.userInterfaceStyle == .dark ? "dark" : "light"
        let name = "\(screen)-\(size)-\(style)-\(Int(window.bounds.width))x\(Int(window.bounds.height))"
        let capture = try UIKitComparison.capture(window)
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(capture.png, named: name)
        try capture.writeAccessibility(to: folder, named: name)
        print("Catalog review capture: \(folder.appendingPathComponent(name).path).png")
    }

    private final class Clock: Sendable {
        private let milliseconds = Mutex(100)
        var now: Int { milliseconds.withLock { $0 } }
        func set(_ value: Int) { milliseconds.withLock { $0 = value } }
    }

    @MainActor private final class Fixture {
        let clock: Clock
        let computer: Replay
        let model: CatalogReviewDecisionModel
        let offer: CatalogReviewOffer
        let store: CatalogReviewStore
        let makeVisit: @MainActor () -> CatalogReviewDecisionModel

        init(reference: Data, prepare: Result<Data, any Error>, apply: ManagementCallError? = nil, applyReceipt: Data? = nil,
             source: [Result<Data, any Error>] = [], status: Data? = nil, computerNames: [String: String] = [:],
             installedVersion: String? = nil) throws {
            let review = try CatalogReview.decode(reference)
            let subject = review.subject
            let package = CatalogPackageID(kind: subject.kind.rawValue, name: subject.package.name)
            let account = "test"
            let clock = Clock()
            self.clock = clock
            let client = Replay(prepare: prepare, apply: apply, applyReceipt: applyReceipt, source: source, status: status)
            computer = client
            let computer = CatalogInstalledStore.Computer(publicKey: "studio", client: client)
            let store = CatalogReviewStore(nowMilliseconds: { clock.now })
            self.store = store
            store.setLiveBindings(accountID: account, computers: [computer])
            let json = try JSONSerialization.data(withJSONObject: ["schema": "ck-catalog-browse/v1", "packages": [
                ["kind": package.kind, "name": package.name, "latest_version": subject.package.version],
            ]])
            let browse = try CatalogBrowseResult(packages: CatalogBrowseDecoder.decode(json).packages, state: .complete, isStale: false)
            let installed: [[String: Any]] = installedVersion.map {
                [["kind": package.kind, "name": package.name, "pinned": true, "version": $0,
                  "update": ["version": subject.package.version]]]
            } ?? []
            let inventory = try CatalogInstalledAnswer.decode(JSONSerialization.data(withJSONObject: [
                "packages": installed, "updates": ["complete": true, "checkedAtMs": 700],
            ]))
            let current = CatalogInstalledSnapshot(answer: inventory, freshness: .current)
            let support = CatalogReviewOffer.Support(canReview: true, canReadSource: true, canCompare: true)
            let reader = CatalogReviewOffer.Reader(binding: computer.installedBinding(accountID: account), snapshot: current, support: support)
            offer = try #require(CatalogReviewOffer.select(package: package, browse: browse, readers: [reader]))
            let makeVisit: @MainActor () -> CatalogReviewDecisionModel = {
                CatalogReviewDecisionModel(accountID: account, link: .init(package: package, title: subject.title ?? package.name),
                    store: store, browse: { browse }, computerNames: { computerNames }, reader: { binding, support in
                        .init(binding: binding.installed, snapshot: current, support: support)
                    })
            }
            self.makeVisit = makeVisit
            model = makeVisit()
        }

        func open() async throws {
            let task = try #require(model.open(offer))
            await task.value
        }

        func sheet(for visit: CatalogReviewDecisionModel? = nil, names: [String: String] = ["studio": "Studio"]) -> CatalogReviewSheet {
            CatalogReviewSheet(model: visit ?? model, names: { .init(computers: names) }, ownerCheck: { .faceID })
        }
    }

    private actor Replay: ManagementClient {
        private var prepare: Result<Data, any Error>
        private let apply: ManagementCallError?
        private let applyReceipt: Data?
        private let status: Data?
        private var source: [Result<Data, any Error>]
        private(set) var methods: [String] = []
        private(set) var sourceOffsets: [Int] = []
        private(set) var connectionParams: [String: any Sendable]?
        private(set) var sentSelections: [String: [String]]?
        private var connectionReply: Data?
        private var getReply: Result<Data, any Error>?

        func setConnectionReply(_ data: Data) { connectionReply = data }
        func setPreparedReply(_ data: Data) { prepare = .success(data) }
        func setGetReply(_ data: Data) { getReply = .success(data) }
        func setGetFailure(_ error: ManagementCallError) { getReply = .failure(error) }

        func isOperationAvailable(_ method: String) async -> Bool {
            method != FedOperation.connectDescribe.rawValue || connectionReply != nil
        }

        init(prepare: Result<Data, any Error>, apply: ManagementCallError?, applyReceipt: Data?,
             source: [Result<Data, any Error>], status: Data?) {
            self.prepare = prepare
            self.apply = apply
            self.applyReceipt = applyReceipt
            self.source = source
            self.status = status
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            methods.append(method)
            if method == FedOperation.connectDescribe.rawValue, let connectionReply {
                connectionParams = params
                return connectionReply
            }
            if method == "catalog.review_prepare" { return try prepare.get() }
            if method == "catalog.review_get", let getReply { return try getReply.get() }
            if method == "catalog.review_status", let status { return status }
            if method == "catalog.review_source", let offset = params["offset"] as? Int {
                sourceOffsets.append(offset)
                if !source.isEmpty { return try source.removeFirst().get() }
            }
            throw ManagementCallError(message: "Unscripted read")
        }

        func callTracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
            methods.append(method)
            guard dispatchAllowed?() == true else { throw UndispatchedCallError(ManagementDispatchVeto()) }
            sentSelections = params["selections"] as? [String: [String]]
            if let apply { throw apply }
            if let applyReceipt { return .init(body: applyReceipt, effect: nil) }
            throw ManagementCallError(message: "Unexpected apply")
        }
    }
}
