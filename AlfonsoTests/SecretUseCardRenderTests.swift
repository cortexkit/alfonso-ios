import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// The secret-use card in each state, hosted on its approval page and drawn to
/// PNG in light and dark for review.
///
/// The PNGs are written only when `TEST_RUNNER_MOCK_RENDER_DIR` is set for the
/// run (the test process sees it as `MOCK_RENDER_DIR`), into that folder. The
/// page is hosted either way, so a page that can't be built still fails.
///
/// Nothing on the card blurs or hides while the app is inactive; the page's
/// own reads wait for an active scene, so the card is put in the store first
/// and drawn from there.
@MainActor
@Suite(.serialized)
struct SecretUseCardRenderTests {
    @Test func openSecretsNamesTheVaultComputerOrUsesTheUnnamedLabel() {
        #expect(SecretUseCard.openSecretsLabel(computer: "Workshop") == "Open Secrets on Workshop")
        #expect(SecretUseCard.openSecretsLabel(computer: nil) == "Open Secrets on Unnamed computer")
    }
    private static var renderDirectory: URL? {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"],
              !path.isEmpty
        else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static let nowMillis = Int64(Date().timeIntervalSince1970 * 1000)
    /// Nine minutes from now, so the card reads as open.
    private static let expiry = nowMillis + 540_000

    private static func statement(_ requestID: String, agent: Any = "agent-A", edit: (inout [String: Any]) -> Void = { _ in })
        throws -> Data
    {
        try SecretUseSamples.statement { object in
            object["request_id"] = requestID
            object["request_expires_at_ms"] = Self.expiry
            object["agent_id"] = agent
            edit(&object)
        }
    }

    /// A login on a second request, so a batch shows both kinds.
    private static func loginStatement(_ requestID: String) throws -> Data {
        try statement(requestID) { object in
            object["secret"] = ["name": "example-login", "kind": "site_login", "incarnation": "fedcba9876543210fedcba9876543210"]
            object["use"] = ["origin": "https://example.com"]
        }
    }

    private static let subjectA: [String: Any] = ["agentId": "agent-A", "headAgentId": "agent-A", "label": "agent-A"]

    // MARK: Before Allow

    @Test func oneItemWithAKnownAgent() async throws {
        try await render("single-known", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))])
    }

    @Test func aWorkerNamesItsHeadInTheTitleAndVoiceOverRow() async throws {
        try await render(
            "worker", items: [(SecretUseSamples.firstID, SecretWorkerSamples.statement(expiresAt: Self.expiry))],
            subject: ["agentId": "worker-7", "headAgentId": "agent_x", "label": "ALF", "viaWorker": true],
            expectedAgent: "A worker of ALF")
    }

    @Test func theSubjectMismatchWarning() async throws {
        try await render(
            "subject-mismatch", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            subject: ["agentId": "agent-B", "headAgentId": "agent-B", "label": "agent-B"])
    }

    @Test func anUnknownAgentID() async throws {
        try await render(
            "unknown-agent", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID, agent: "agent-Q"))],
            subject: ["agentId": "agent-Q", "headAgentId": "agent-Q", "label": "agent-Q"])
    }

    @Test func noAgentNamed() async throws {
        try await render(
            "no-agent", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID, agent: NSNull()))],
            subject: ["label": "AFT"])
    }

    @Test func twoItemsWithOneSwitchedOff() async throws {
        try await render("batch-one-off", items: [
            (SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID)),
            (SecretUseSamples.secondID, Self.loginStatement(SecretUseSamples.secondID)),
        ]) { record, _, model in
            let items = SecretUseCard.items(record, members: .oneFakeVault)
            model.setOn(false, item: items[1], among: items)
        }
    }

    @Test func anUnreadableItem() async throws {
        try await render("unreadable", items: [
            (SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID)),
            (SecretUseSamples.secondID, Data("{\"v\":\"something else\"}".utf8)),
        ])
    }

    /// A card with no subject ids whose label names another agent.
    @Test func theLabelMismatchWarning() async throws {
        try await render(
            "label-mismatch", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            subject: ["label": "PLEX"])
    }

    /// The step before Face ID for access until revoked.
    @Test func thePermanentConfirmation() async throws {
        try await render(
            "confirm-permanent", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            confirmPermanent: true)
    }

    @Test func permanentConfirmIsDisabledWhenItsRequestExpires() async throws {
        let (record, store, model) = try makeChoosingCard()
        let now = Date(timeIntervalSince1970: Double(Self.expiry - 60_000) / 1_000)
        var displayTime = now
        model.chosenDuration = .permanent
        await model.allow(record, store: store, computer: "Studio", now: now)
        try #require(model.isConfirmingPermanent)
        let card = SecretUseCardView(store: store, record: record, clock: { displayTime })
        card.refreshContent()
        let title = "Allow until revoked, then verify it’s you"
        let before = try #require(views(in: card, of: UIControl.self).first { $0.accessibilityLabel == title })
        #expect(before.isEnabled)
        displayTime = Date(timeIntervalSince1970: Double(Self.expiry + 1_000) / 1_000)
        card.secondDidChange()
        let after = try #require(views(in: card, of: UIControl.self).first { $0.accessibilityLabel == title })
        #expect(!after.isEnabled)
    }

    @Test func durationChipGrowsWhenItsWordsWrap() throws {
        let (record, store, _) = try makeChoosingCard()
        let card = SecretUseCardView(store: store, record: record)
        card.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        card.refreshContent()
        card.frame = CGRect(x: 0, y: 0, width: 132, height: 874)
        card.layoutIfNeeded()
        let title = SecretUseCard.durationLabel(.permanent)
        let chip = try #require(views(in: card, of: UIControl.self).first { $0.accessibilityLabel == title })
        let label = try #require(views(in: chip, of: UILabel.self).first { $0.text == title })
        try #require(label.bounds.width > 0)
        let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        #expect(needed.height > label.font.lineHeight)
        #expect(label.bounds.height + 1 >= needed.height)
        #expect(chip.bounds.width <= 132 - 36)
        #expect(chip.bounds.width - label.bounds.width == 28, "Measure the wrapped words inside both 14-point insets")
    }

    private func makeChoosingCard() throws -> (ElicitationRecord, ElicitationStore, SecretUseCardModel) {
        let statement = try Self.statement(SecretUseSamples.firstID)
        var object = try SecretUseSamples.recordObject(items: [(SecretUseSamples.firstID, statement)], subject: Self.subjectA)
        object["expiresAtMs"] = Self.expiry
        let record = try ElicitationRecord(wire: object)
        let fixture = SecretSessionFixture()
        let store = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        return (record, store, store.secretUseModel(for: record))
    }

    private func views<T: UIView>(in root: UIView, of type: T.Type) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(in: $0, of: type) }
    }

    /// The same step for a request that covers the agent's workers.
    @Test func theWorkersConfirmation() async throws {
        try await render(
            "confirm-workers", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID) { object in
                object["coverage"] = "agent_and_workers"
                object["durations"] = ["permanent"]
            })],
            confirmPermanent: true)
    }

    // MARK: After Allow

    @Test func allowedAndAnswered() async throws {
        try await render(
            "result-allowed", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            approve: .body(#"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#),
            answer: .allow)
    }

    @Test func oneAllowedOneRefused() async throws {
        try await render(
            "result-partial", items: [
                (SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID)),
                (SecretUseSamples.secondID, Self.loginStatement(SecretUseSamples.secondID)),
            ],
            approve: .body(
                #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"01HF7YAT000000000000000002","outcome":"refused","code":"approval_invalid"}]}"#),
            answer: .allow)
    }

    @Test func leftOutAfterAllow() async throws {
        try await render(
            "result-left-out", items: [
                (SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID)),
                (SecretUseSamples.secondID, Self.loginStatement(SecretUseSamples.secondID)),
            ],
            approve: .body(#"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#),
            answer: .allow
        ) { record, _, model in
            let items = SecretUseCard.items(record, members: .oneFakeVault)
            model.setOn(false, item: items[1], among: items)
        }
    }

    @Test func theVaultRefusedTheEnvelope() async throws {
        try await render(
            "result-vault-refused", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            approve: .refusal("approval_invalid", "permanent"))
    }

    @Test func theVaultAllowedNone() async throws {
        try await render(
            "result-none-granted", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            approve: .body(
                #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"refused","code":"approval_invalid"}]}"#))
    }

    @Test func theVaultReplyWasLost() async throws {
        try await render(
            "result-unconfirmed", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            approve: .lost)
    }

    @Test func theCardAnswerWasRefused() async throws {
        try await render(
            "result-card-refused", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            approve: .body(#"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"}]}"#),
            answer: .refuse("elicitation_invalid_request"))
    }

    @Test func faceIDWasCancelled() async throws {
        try await render(
            "result-cancelled", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            cancelFaceID: true, approve: .body("{}"))
    }

    @Test func declined() async throws {
        try await render(
            "declined", items: [(SecretUseSamples.firstID, Self.statement(SecretUseSamples.firstID))],
            answer: .decline)
    }

    // MARK: Forwarded

    /// A request another computer forwarded to the home vault: the card is
    /// Studio's, the home is the Mac mini, and the card says it was asked
    /// from Studio.
    @Test func aForwardedRequest() async throws {
        try await render(
            "forwarded",
            items: [(SecretUseSamples.firstID, SecretForwardedVectors.useStatement { object in
                object["request_expires_at_ms"] = Self.expiry
            })],
            forwarded: true)
    }

    /// The same request after the home's answer was lost: the way forward
    /// is the home's Secrets page.
    @Test func aForwardedRequestWhoseAnswerWasLost() async throws {
        try await render(
            "forwarded-unconfirmed",
            items: [(SecretUseSamples.firstID, SecretForwardedVectors.useStatement { object in
                object["request_expires_at_ms"] = Self.expiry
            })],
            approve: .lost, forwarded: true)
    }

    // MARK: Hosting

    /// Cingulate's served v2 card, carrying `items` in place of its own.
    private static func forwardedObject(items: [(String?, Data?)]) throws -> [String: Any] {
        var object = try SecretUseV2Samples.object("single-phone-get.json")
        object["secretUse"] = ["items": items.map { requestID, statement -> [String: Any] in
            var item: [String: Any] = [:]
            if let requestID { item["request_id"] = requestID }
            if let statement { item["statement_b64url"] = Base64URL.encode(statement) }
            return item
        }]
        return object
    }

    private enum CardAnswer {
        case allow
        case decline
        case refuse(String)
    }

    private func render(
        _ name: String, items: [(String?, Data?)], subject: [String: Any] = SecretUseCardRenderTests.subjectA,
        cancelFaceID: Bool = false, approve: SecretFakeVault.Reply? = nil, answer: CardAnswer? = nil,
        confirmPermanent: Bool = false, forwarded: Bool = false, expectedAgent: String? = nil,
        setUp: (ElicitationRecord, ElicitationStore, SecretUseCardModel) -> Void = { _, _, _ in }
    ) async throws {
        let object = forwarded
            ? try Self.forwardedObject(items: items)
            : try SecretUseSamples.recordObject(items: items, subject: subject)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            // A forwarded card is filed by Studio (index 0) and approved at
            // the home vault on the Mac mini (index 1); any other card is
            // filed and approved on the one computer.
            let clients = forwarded
                ? [SecretFakeVault(computerID: "computer-a", memberID: SecretForwardedVectors.askingMemberID),
                   SecretFakeVault(computerID: "computer-b", memberID: SecretForwardedVectors.homeMemberID)]
                : [fixture.vault]
            let cardComputer = clients[0]
            let vault = clients[clients.count - 1]
            if cancelFaceID { fixture.maker.signingRefusal = .authenticationRefused }
            if let approve { await vault.script(.secretApprove, approve) }
            var consentObject = object
            consentObject["expiresAtMs"] = Self.expiry
            switch answer {
            case .allow:
                await cardComputer.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "allow", object: consentObject)))
            case .decline:
                await cardComputer.script(.consentAnswer, .body(try SecretUseSamples.answerReply(choice: "decline", object: consentObject)))
            case let .refuse(code):
                await cardComputer.script(.consentAnswer, .errorFrame(code))
            case nil:
                break
            }
            // `consent.get` stays unscripted: a read the page starts then fails
            // and the page keeps the copy the store holds, so a render never
            // swaps an answered card back to the pending copy.
            let store = ElicitationStore(clients: clients, makeSecretSession: { client in
                fixture.session(over: client as? SecretFakeVault)
            })
            let record = try ElicitationRecord(wire: consentObject)
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            let model = store.secretUseModel(for: record)
            model.chosenDuration = .hour
            setUp(record, store, model)
            if confirmPermanent {
                // The first Allow only opens the confirmation.
                model.chosenDuration = .permanent
                await model.allow(record, store: store, computer: "Studio")
                try #require(model.isConfirmingPermanent, "setup: the confirmation didn't open")
            }
            if approve != nil {
                await model.allow(record, store: store, computer: "Studio")
            }
            if case .decline = answer { await store.declineSecretUse(record) }
            let directory = SecretUseSamples.directory(creature: Self.creature)
            let screen = ElicitationScreen(
                elicitationID: record.id, store: store,
                computerNames: forwarded ? ["Studio", "Mac mini"] : ["Studio"], directory: directory,
                sleep: { _ in try? await Task.sleep(for: .seconds(60)) })
            try await draw(
                screen, name: "\(name)-\(style == .dark ? "dark" : "light")", style: style, expectedAgent: expectedAgent)
        }
    }

    /// A stand-in creature: a fox on an amber disc.
    private static let creature: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96)).image { _ in
        UIColor(red: 0.95, green: 0.7, blue: 0.35, alpha: 1).setFill()
        UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 96, height: 96)).fill()
        ("🦊" as NSString).draw(at: CGPoint(x: 18, y: 14), withAttributes: [.font: UIFont.systemFont(ofSize: 56)])
    }

    private func draw(
        _ view: UIViewController, name: String, style: UIUserInterfaceStyle, expectedAgent: String? = nil
    ) async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        frame.size.height = 1_500
        window.frame = frame
        window.overrideUserInterfaceStyle = style
        window.rootViewController = view
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        if let expectedAgent {
            // Wait for the title we inspect, rather than assuming the host is ready after a fixed delay.
            #expect(await eventually {
                SecretUseSamples.accessibilityLabels(in: window).contains("\(expectedAgent) asks")
            }, "VoiceOver must name the worker in the top bar: \(SecretUseSamples.accessibilityLabels(in: window))")
        } else {
            try await Task.sleep(for: .seconds(1.2))
        }
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000, "\(name) drew almost nothing")
        if name == "result-unconfirmed-light" {
            try await checkVaultSheet(from: view, in: window)
        }
        guard let directory = Self.renderDirectory else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("secret-card-\(name).png")
        try data.write(to: url, options: .atomic)
        print("secret card render: \(url.path)")
    }

    private func checkVaultSheet(from view: UIViewController, in window: UIWindow) async throws {
        let title = SecretUseCard.openSecretsLabel(computer: "Studio")
        @MainActor func control(in view: UIView) -> UIControl? {
            if let button = view as? UIControl, button.accessibilityLabel == title { return button }
            return view.subviews.lazy.compactMap { control(in: $0) }.first
        }
        let button = try #require(control(in: view.view))
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
        #expect(window.hitTest(point, with: nil) === button)
        button.sendActions(for: .touchUpInside)
        try #require(await eventually {
            view.presentedViewController?.view.window === window
                && SecretUseSamples.accessibilityLabels(in: window).contains("Done")
        })
        let sheet = try #require(view.presentedViewController as? UINavigationController)
        #expect(sheet.topViewController is SecretsScreen)
        #expect(await eventually {
            WindowAccessibilityTree.contains(label: SecretPresentation.introduction(computer: "Studio"), in: window)
        }, "The vault sheet should show Secrets for Studio")
        let presentation = try #require(sheet.presentationController)
        #expect(presentation.presentingViewController === view)
        #expect(presentation.frameOfPresentedViewInContainerView.minY > 0, "The vault should open as a sheet above the approval")
        let area = UIKitComparison.ReviewArtifacts(area: "approval-cards").folder
        if FileManager.default.fileExists(atPath: area.appendingPathComponent("before").path) {
            let review = UIKitComparison.ReviewArtifacts(folder: area.appendingPathComponent("overlays"))
            try review.writeReferencePNG(try UIKitComparison.capture(window).png, named: "vault-sheet")
        }
        await withCheckedContinuation { continuation in view.dismiss(animated: false) { continuation.resume() } }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
