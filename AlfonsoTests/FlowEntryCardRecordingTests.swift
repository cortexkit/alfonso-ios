import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Replays Cingulate's recorded replies without sending a request or signing an approval.
@MainActor
struct FlowEntryCardRecordingTests: AsyncPredicateTestWaits {
    enum Sample: String, CaseIterable {
        case credential = "credential-phone"
        case connection = "connect-phone"
        case mixed = "mixed-paired-desktop"

        var choice: String { self == .connection ? "decline" : "install" }
        var expiry: Int64 { self == .mixed ? 1_700_000_600_000 : 1_700_086_400_000 }
    }

    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/flow-install-entry-statements-v1")
    private static let pairedFeatures = ["secret-use-approval", "flow-install-entry-statements"]
    private static let memberID = "fed-computer:22222222222222222222222222222222"
    private static let members = SecretVaultMembers(memberIDs: ["fed-computer:33333333333333333333333333333333", memberID])
    private static let cardComputer = 1
    private static let firstID = "01HF7YAT000000000000000001"
    private static let secondID = "01HF7YAT000000000000000002"
    private static let legacyID = "01HF7YAT000000000000000003"
    private static let entryExpiry: Int64 = 1_700_086_400_000
    private static let legacyExpiry: Int64 = 1_700_000_600_000

    @Test func recordingsMatchThePublishedChecksums() throws {
        let sums = try Self.bytes("SHA256SUMS")
        try #require(FlowSecretsSamples.sha256(sums) == "cfb7ace5dcf9460d744d416ec64181bc7f3d94e2046e8578081dc1a90e8ea307")
        let rows = String(decoding: sums, as: UTF8.self).split(separator: "\n")
        var listed: Set<String> = ["SHA256SUMS"]
        for row in rows {
            let fields = row.split(separator: " ")
            try #require(fields.count == 2)
            let name = String(fields[1])
            let inserted = listed.insert(name).inserted
            try #require(inserted, "Duplicate checksum for \(name)")
            #expect(FlowSecretsSamples.sha256(try Self.bytes(name)) == String(fields[0]), "\(name)")
        }
        #expect(rows.count == 8)
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path)
        #expect(Set(files) == listed)
    }

    @Test(arguments: Sample.allCases)
    func pairedListGetWatchAndAnswerPreserveTheCard(_ sample: Sample) throws {
        let recording = try Self.file(sample.rawValue)
        let features = Self.pairedFeatures
        let list = try Self.call("list_pending", method: FedOperation.consentListPending.rawValue, in: recording, features: features)
        let get = try Self.call("get", method: FedOperation.consentGet.rawValue, in: recording, features: features)
        let watch = try Self.call("watch_pending", method: FedOperation.consentWatchPending.rawValue, in: recording, features: features)
        let answer = try Self.call("answer", method: FedOperation.consentAnswer.rawValue, in: recording, features: features)

        let listing = try CingulateListReply(raw: Self.json(Self.result(list)))
        #expect(listing.revision.hasSuffix(":secret-use:flow-install-entry-statements"))
        #expect(listing.continuation == nil)
        let page = try #require(listing.page)
        #expect(page.unreadable.isEmpty)
        #expect(page.records.map(\.elicitationID) == ["el_1"])

        let opened = try ElicitationRecord(wire: Self.json(Self.result(get)))
        let events = try Self.watchItems(watch, types: ["reread", "changed"])
        // The live watch treats items as notices. Check the recorded card with the same reader as get.
        let watched = try ElicitationRecord(wire: #require(events.last?["card"]))
        let outcome = try ElicitationReplyParser.answerOutcome(data: Self.result(answer))
        guard case let .settled(settled) = outcome else {
            Issue.record("Expected the recorded \(sample.choice) answer to settle: \(outcome)")
            return
        }

        let original = try Self.originalStatements()
        #expect(settled.state == "answered")
        #expect(settled.answeredChoiceID == sample.choice)
        #expect(settled.answeredAtMs == 1_700_000_000_000)
        try Self.expectCard(settled, sample: sample, original: original)
        for record in page.records + [opened, watched] {
            #expect(record.isPending)
            #expect(record.answeredChoiceID == nil)
            try Self.expectCard(record, sample: sample, original: original)
        }
    }

    @Test(arguments: Sample.allCases)
    func theServingComputerOwnsTheAnswerAndEveryStatementInIt(_ sample: Sample) async throws {
        let recording = try Self.file(sample.rawValue)
        func reply(_ key: String, _ operation: FedOperation) throws -> String {
            let call = try Self.call(key, method: operation.rawValue, in: recording)
            return try String(decoding: Self.result(call), as: UTF8.self)
        }
        let other = SecretFakeVault(computerID: "computer-b", memberID: Self.members.memberIDs[0])
        await other.setOffered(false)
        let fixture = SecretSessionFixture()
        let computer = fixture.vault
        let store = ElicitationStore(clients: [other, computer], now: { SecretSessionFixture.issuedAt },
                                     makeSecretSession: { fixture.session(over: $0 as? SecretFakeVault) })
        await computer.script(.consentListPending, .body(try reply("list_pending", .consentListPending)))
        await computer.script(.consentGet, .body(try reply("get", .consentGet)))
        try #require(await store.refresh())
        try #require(store.pending.map(\.computer) == [Self.cardComputer])
        let listed = try #require(store.pending.first)
        let card = try #require(await store.loadRecord(id: listed.id))
        #expect(card.computer == Self.cardComputer)
        #expect(await computer.calls(.consentGet).count == 1)
        let body = try #require(FlowSecretsCard.body(card, members: store.secretVaultMembers))
        let answer = try Self.call("answer", method: FedOperation.consentAnswer.rawValue, in: recording)
        let params = try #require(answer["params"] as? [String: Any])
        #expect(params["elicitationId"] as? String == card.elicitationID)
        #expect(params["choiceId"] as? String == sample.choice)
        if sample == .connection {
            #expect(params["envelope_b64url"] == nil)
            await computer.script(.consentAnswer, .body(try reply("answer", .consentAnswer)))
            await store.declineSecretUse(card)
            let declines = await computer.calls(.consentAnswer)
            #expect(declines.map(\.params) == [["elicitationId": card.elicitationID, "choiceId": "decline"]])
            #expect(store.localState(id: listed.id) == .answeredHere)
        } else {
            // These are binding examples, not signed vault outcomes. The card
            // can only be answered after the vault has granted every item.
            let encoded = try #require(params["envelope_b64url"] as? String)
            let bytes = try #require(Base64URL.decode(encoded))
            let envelope = try #require(try Self.json(bytes) as? [String: Any])
            #expect(envelope["duration"] as? String == "version")
            #expect(envelope["grant_expires_at_ms"] as? Int == 0)
            let items = try #require(envelope["items"] as? [[String: String]])
            #expect(items == body.items.map { ["request_id": $0.requestID, "statement_sha256": $0.request.statementSHA256] })
            let binding = try #require(SecretApprovalBinding(card, envelope: bytes))
            #expect(binding.matches(listed, members: store.secretVaultMembers))
            for index in items.indices {
                var changed = items
                changed[index]["statement_sha256"] = String(repeating: "0", count: 64)
                var replacement = envelope
                replacement["items"] = changed
                let wrong = try #require(SecretApprovalBinding(card, envelope: JSONSerialization.data(withJSONObject: replacement)))
                #expect(!wrong.matches(listed, members: store.secretVaultMembers))
            }
            #expect(await computer.calls(.consentAnswer).isEmpty)
        }
        #expect(fixture.maker.signatures == 0)
        #expect(await computer.calls(.secretApprove).isEmpty)
        #expect(await other.calls.isEmpty)
    }

    private static func expectCard(_ record: ElicitationRecord, sample: Sample, original: [String: Data]) throws {
        #expect(record.elicitationID == "el_1")
        #expect(record.isFlowInstallSecrets)
        #expect(record.title == "Install crash watcher")
        #expect(record.target?.label == "crash watcher")
        #expect(record.options.map(\.id) == ["install", "decline"])
        #expect(record.expiresAtMs == sample.expiry)

        var record = record
        record.computer = cardComputer
        let body = try #require(FlowSecretsCard.body(record, members: members), "Unreadable \(sample.rawValue) card")
        #expect(body.flow.flowID == #"crash "watcher""#)
        #expect(body.flow.installID == #"install\A"#)
        #expect(body.flow.version == 7)
        #expect(body.flow.codeHash == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
        #expect(body.askingMemberID == nil)
        #expect(body.vaultComputer == record.computer)
        #expect(body.memberID == members.memberIDs[record.computer])
        #expect(FlowSecretsCard.earliestExpiry(body) == sample.expiry)

        let expectedIDs: [String] = switch sample {
        case .credential: [firstID]
        case .connection: [secondID]
        case .mixed: [firstID, secondID, legacyID]
        }
        #expect(body.items.map(\.requestID) == expectedIDs)
        for item in body.items {
            #expect(item.statement.memberID == members.memberIDs[record.computer])
            #expect(item.statement.askingMemberID == nil)
            switch item.requestID {
            case firstID: try expectEntry(item, source: "cred", original: original)
            case secondID: try expectEntry(item, source: "connect", original: original)
            case legacyID: expectLegacy(item)
            default: Issue.record("Unexpected statement request ID: \(item.requestID)")
            }
        }

        record.computer = 0
        #expect(FlowSecretsCard.body(record, members: members) == nil)
    }

    private static func expectEntry(_ item: FlowSecretsCardItem, source: String, original: [String: Data]) throws {
        let isSavedKey = source == "cred"
        let fixedHash = isSavedKey
            ? "a6ca29aa72f6b427dfa5db1a7b91b59c28ce3d9786db62a57e6713d7c60cc96c"
            : "d0b23bb1371f47ad22e766b9916a40e9d0cc8a7cfbbf12a0d5716453e2e08011"
        let expectedBytes = try #require(original[source])
        #expect(item.request.statement == expectedBytes)
        #expect(FlowSecretsSamples.sha256(item.request.statement) == fixedHash)
        #expect(item.request.expiresAtMillis == entryExpiry)

        let line = FlowSecretsCard.secretLine(item.statement)
        #expect(line.name == "crash-key")
        #expect(line.kind == (isSavedKey ? "Saved key" : "Connection"))
        #expect(line.savedKeyID == (isSavedKey ? "tokenkey:appstoreconnect:release" : nil))
        #expect(line.provider == (isSavedKey ? nil : "appstoreconnect"))
        if isSavedKey {
            #expect(item.statement.entry == .credential(id: "tokenkey:appstoreconnect:release",
                incarnation: "00000000000000000000000000000149", name: "crash-key"))
        } else {
            #expect(item.statement.entry == .connect(connectRef: "card:crash.1", name: "crash-key", provider: "appstoreconnect"))
        }
        let methods = isSavedKey ? ["GET", "POST"] : ["DELETE", "GET", "POST"]
        #expect(item.statement.use == .apiKey(host: "api.appstoreconnect.apple.com", pathPrefix: "/v1/apps",
            location: "authorization_bearer", methods: methods))
        #expect(FlowSecretsCard.useDetails(item.statement) == [
            .destination("Used on api.appstoreconnect.apple.com, under /v1/apps", explanation: nil),
            .location("Key goes in the Authorization header, as a bearer token"),
            .methods(isSavedKey ? "Only GET and POST requests" : "Only DELETE, GET and POST requests"),
        ])
    }

    private static func expectLegacy(_ item: FlowSecretsCardItem) {
        #expect(item.requestID == legacyID)
        #expect(item.request.expiresAtMillis == legacyExpiry)
        let line = FlowSecretsCard.secretLine(item.statement)
        #expect(line.name == "key")
        #expect(line.kind == "API key")
        #expect(line.savedKeyID == nil)
        #expect(line.provider == nil)
        #expect(item.statement.use == .apiKey(host: "x.test", pathPrefix: "/repos/a", location: "header:X-Api-Key", methods: ["GET"]))
        #expect(FlowSecretsCard.useDetails(item.statement) == [
            .destination("Used on x.test, under /repos/a", explanation: nil),
            .location("Key goes in the X-Api-Key header"), .methods("Only GET requests"),
        ])
    }

    @Test func theMixedReviewShowsAllThreeUsesWithNoKeyMaterial() async throws {
        // The desktop paired with a computer sees the same mixed card as
        // the phone. Two entries deliberately use the same display name.
        let recording = try Self.file(Sample.mixed.rawValue)
        let get = try Self.call("get", method: FedOperation.consentGet.rawValue, in: recording, features: Self.pairedFeatures)
        let record = try ElicitationRecord(wire: Self.json(Self.result(get)))
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], now: { SecretSessionFixture.issuedAt },
                                    makeSecretSession: { _ in fixture.session() })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let card = FlowSecretsCardView(store: store, record: record, computerName: "Studio")
            try await AppearanceProbe.withWindow(in: scene, style: style, category: .large,
                make: { ApprovalCardTestHost(card) }) { window, _ in
                let width: CGFloat = 390
                let height = ceil(card.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
                // Grow the whole window. Resizing just the scroll view clips
                // the bottom buttons to the test device's screen height.
                window.frame = CGRect(x: 0, y: 0, width: width, height: height)
                window.layoutIfNeeded()
                try #require(card.bounds.width == width && card.contentSize.height <= card.bounds.height)
                @MainActor func labels(_ view: UIView) -> [String] {
                    if view.isAccessibilityElement, let text = view.accessibilityLabel { return [text] }
                    return view.subviews.flatMap { labels($0) }
                }
                let words = labels(card)
                #expect(words.contains("Expires in 10 min"))
                let buttons = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? AskPageButton }
                let allow = try #require(buttons.first { $0.accessibilityLabel == "Verify it’s you to approve" })
                let decline = try #require(buttons.first { $0.accessibilityLabel == "Decline" })
                for button in [allow, decline] {
                    #expect(button.isEnabled)
                    let frame = button.convert(button.bounds, to: window)
                    #expect(!frame.isEmpty && window.bounds.contains(frame))
                }
                let uses = ["crash-key", "Saved key: tokenkey:appstoreconnect:release", "Only GET and POST requests",
                            "crash-key", "Connection", "Provider: appstoreconnect", "Only DELETE, GET and POST requests",
                            "key", "API key", "Only GET requests"]
                #expect(words.filter { uses.contains($0) } == uses)
                #expect(words.filter { $0 == "Used on api.appstoreconnect.apple.com, under /v1/apps" }.count == 2)
                #expect(words.contains("Used on x.test, under /repos/a"))
                #expect(!words.contains { $0.contains("00000000000000000000000000000149") || $0.contains("card:crash.1") })
                if let folder = try TestRenders.folder("flow-keys") {
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 2
                    let image = UIGraphicsImageRenderer(bounds: card.bounds, format: format).pngData { context in
                        PaperPalette.paper.resolvedColor(with: card.traitCollection).setFill()
                        context.fill(card.bounds)
                        card.layer.render(in: context.cgContext)
                    }
                    try image.write(to: folder.appendingPathComponent(style == .light ? "mixed-light.png" : "mixed-dark.png"))
                }
            }
        }
        #expect(await fixture.vault.calls.isEmpty)
        #expect(fixture.maker.signatures == 0)
    }

    @Test(arguments: [false, true])
    func aLostFlowReplyOpensPermissionsOnTheSameStack(inBell: Bool) async throws {
        let recording = try Self.file(inBell ? Sample.mixed.rawValue : Sample.credential.rawValue)
        let get = try Self.call("get", method: FedOperation.consentGet.rawValue, in: recording)
        let record = try ElicitationRecord(wire: Self.json(Self.result(get)))
        let answer = try Self.call("answer", method: FedOperation.consentAnswer.rawValue, in: recording)
        let params = try #require(answer["params"] as? [String: Any])
        let bytes = try #require((params["envelope_b64url"] as? String).flatMap(Base64URL.decode))
        let approval = try #require(SecretUnconfirmedApproval(envelope: bytes, effect: nil))
        let computer = SecretFakeVault(computerID: nil)
        let environment = AppEnvironment(managementClient: computer, transportDescription: "fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let root = RootViewController(environment: environment, activity: UserActivityMonitor(),
                                      sceneState: .foregroundInactive, pushReport: PushRegistrationReport())
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { root }) { window, _ in
            defer { root.dismantle() }
            let router = try #require(root.router)
            try #require(await eventually { router.home != nil && router.navigation.transitionCoordinator == nil })
            let store = environment.projects.elicitations
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            let model = store.flowSecretsModel(for: record)
            model.restore(approval, for: record, sentTo: 0, members: store.secretVaultMembers)
            let route = ElicitationRoute(elicitationID: record.id)
            let stack: UINavigationController
            if inBell {
                router.attentionList.initialRoute = .elicitation(route)
                router.attentionList.isPresented = true
                try #require(await eventually { root.coverage.bell })
                stack = try #require(root.presentedViewController as? AttentionSheetController)
            } else {
                router.open(.elicitation(route))
                stack = router.navigation
            }
            try #require(await eventually {
                stack.topViewController is ElicitationScreen && stack.transitionCoordinator == nil && stack.view.window === window
            })
            let page = try #require(stack.topViewController as? ElicitationScreen)
            window.layoutIfNeeded()
            let controls = WindowAccessibilityTree.elements(in: window).compactMap { $0 as? AskPageButton }
            #expect(!controls.contains { $0.accessibilityLabel?.hasPrefix("Open Secrets") == true })
            let action = try #require(controls.first { $0.accessibilityLabel == "Open Permissions" })
            #expect(action.accessibilityActivate())
            try #require(await eventually { stack.topViewController is PermissionsScreen && stack.transitionCoordinator == nil })
            let permissions = try #require(stack.topViewController as? PermissionsScreen)
            #expect(stack.viewControllers.dropLast().last === page)
            permissions.close?()
            #expect(await eventually { stack.topViewController === page && stack.transitionCoordinator == nil })
            #expect(model.stage == .unconfirmed)
            #expect(!model.offersDecline)
        }
        #expect(await computer.calls(.consentAnswer).isEmpty)
        #expect(await computer.calls(.secretApprove).isEmpty)
        #expect(await computer.calls(.permissionsRevoke).isEmpty)
    }

    @Test func oldReaderSeesOnlyTheLegacyCardEvenAfterPruning() throws {
        let recording = try Self.file("old-reader")
        let features = ["secret-use-approval"]
        let list = try Self.call("list_pending", method: FedOperation.consentListPending.rawValue, in: recording, features: features)
        let listing = try CingulateListReply(raw: Self.json(Self.result(list)))
        #expect(listing.revision.hasSuffix(":secret-use"))
        let page = try #require(listing.page)
        #expect(page.unreadable.isEmpty)
        #expect(page.records.map(\.elicitationID) == ["el_2"])

        let watch = try Self.call("watch_pending", method: FedOperation.consentWatchPending.rawValue, in: recording, features: features)
        let changes = try Self.watchItems(watch, types: ["changed"])
        let changedCards = try changes.map { try ElicitationRecord(wire: #require($0["card"])) }
        #expect(changedCards.map(\.elicitationID) == ["el_2"])
        for var record in page.records + changedCards {
            record.computer = Self.cardComputer
            let body = try #require(FlowSecretsCard.body(record, members: Self.members))
            #expect(body.items.map(\.requestID) == [Self.legacyID])
            let item = try #require(body.items.first)
            #expect(item.statement.memberID == Self.members.memberIDs[record.computer])
            Self.expectLegacy(item)
        }

        let pruned = try Self.call("watch_after_pruning", method: FedOperation.consentWatchPending.rawValue, in: recording, features: features)
        let removals = try Self.watchItems(pruned, types: ["removed"])
        // The notice reader does not use the removed ID, but the computer must not leak the mixed card's ID.
        #expect(removals.compactMap { $0["elicitation_id"] as? String } == ["el_2"])
        #expect(removals.allSatisfy { $0["card"] == nil })

        let get = try Self.call("get", method: FedOperation.consentGet.rawValue, in: recording, features: features)
        let answer = try Self.call("answer", method: FedOperation.consentAnswer.rawValue, in: recording, features: features)
        #expect((get["params"] as? [String: Any])?["elicitationId"] as? String == "el_1")
        #expect((answer["params"] as? [String: Any])?["elicitationId"] as? String == "el_1")
        try Self.expectRefusal(get, code: "elicitation_not_found")
        try Self.expectRefusal(answer, code: "elicitation_secret_use_approval_required")
    }

    @Test func refusedFilingsWouldNotProduceReadableCards() throws {
        let refusals = try Self.file("filing-refusals")
        let expected = [
            "asking-member": "elicitation_invalid_flow_secrets",
            "bad-durations": "elicitation_invalid_flow_durations",
            "mismatched-member": "elicitation_invalid_flow_secrets",
            "unknown-kind": "elicitation_invalid_flow_secrets",
            "wrong-flow": "elicitation_flow_identity_mismatch",
        ]
        #expect(Set(refusals.keys) == Set(expected.keys))

        let mixed = try Self.file(Sample.mixed.rawValue)
        let get = try Self.call("get", method: FedOperation.consentGet.rawValue, in: mixed, features: Self.pairedFeatures)
        let served = try #require(try Self.json(Self.result(get)) as? [String: Any])
        var good = try ElicitationRecord(wire: served)
        good.computer = Self.cardComputer
        try #require(FlowSecretsCard.body(good, members: Self.members) != nil)

        for (name, code) in expected {
            let filing = try Self.call(name, method: "consent.request", in: refusals)
            try Self.expectRefusal(filing, code: code)
            let filedBody = try #require((filing["params"] as? [String: Any])?["flow_install"] as? [String: Any])
            // A refused filing has no served record. Use its body unchanged in the served card's wire shape.
            var wire = served
            wire["flowInstall"] = filedBody
            var card = try ElicitationRecord(wire: wire)
            card.computer = Self.cardComputer
            #expect(card.isFlowInstallSecrets, "\(name)")
            #expect(FlowSecretsCard.body(card, members: Self.members) == nil, "\(name)")
        }
    }

    private static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    private static func json(_ data: Data) throws -> Any {
        try JSONSerialization.jsonObject(with: data)
    }

    private static func file(_ name: String) throws -> [String: Any] {
        try #require(try json(bytes("\(name).json")) as? [String: Any])
    }

    private static func call(
        _ key: String, method: String, in recording: [String: Any], features: [String]? = nil
    ) throws -> [String: Any] {
        let call = try #require(recording[key] as? [String: Any], "Missing \(key) recording")
        try #require(call["method"] as? String == method)
        if let features {
            #expect((call["params"] as? [String: Any])?["clientFeatures"] as? [String] == features)
        }
        return call
    }

    private static func reply(_ call: [String: Any]) throws -> (body: Data, method: String) {
        let wire = try #require(call["reply"] as? [String: Any])
        let method = try #require(call["method"] as? String)
        return (try JSONSerialization.data(withJSONObject: wire), method)
    }

    private static func result(_ call: [String: Any]) throws -> Data {
        let envelope = try reply(call)
        return try FedManagementClient.decodeReply(body: envelope.body, method: envelope.method)
    }

    private static func expectRefusal(_ call: [String: Any], code: String) throws {
        let envelope = try reply(call)
        do {
            _ = try FedManagementClient.decodeReply(body: envelope.body, method: envelope.method)
            Issue.record("Expected \(envelope.method) to fail with \(code)")
        } catch {
            #expect(error.managementCode == code)
        }
    }

    private static func watchItems(_ call: [String: Any], types: [String]) throws -> [[String: Any]] {
        let items = try #require(call["items"] as? [[String: Any]])
        let notices = try items.map { item in
            try JSONDecoder().decode(ConsentWatchNotice.self, from: JSONSerialization.data(withJSONObject: item))
        }
        #expect(notices.map(\.type) == types)
        #expect(notices.allSatisfy { ConsentWatchNotice.known.contains($0.type) })
        return items
    }

    private static func originalStatements() throws -> [String: Data] {
        let source = try file("secret-flow-credential-v1")
        let vectors = try #require(source["vectors"] as? [[String: String]])
        var statements: [String: Data] = [:]
        for vector in vectors {
            let name = try #require(vector["case"])
            let hex = try #require(vector["statement_jcs_hex"])
            try #require(statements[name] == nil)
            statements[name] = try SecretVectors.bytes(hex)
        }
        #expect(Set(statements.keys) == ["cred", "connect"])
        return statements
    }
}
