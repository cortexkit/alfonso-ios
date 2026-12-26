import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// The flow install card that asks for secrets, in each state, hosted on its
/// approval page and drawn to PNG in light and dark for review.
///
/// The PNGs are written only when `TEST_RUNNER_MOCK_RENDER_DIR` is set for the
/// run (the test process sees it as `MOCK_RENDER_DIR`), into that folder, as
/// `flow-card-<state>-<light|dark>.png`. The page is hosted either way, so a
/// page that can't be built still fails.
@MainActor
@Suite(.serialized)
struct FlowSecretsCardRenderTests {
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

    /// An API key and a login, each expiring with the card.
    private static func secrets() throws -> [[String: Any]] {
        let key = try FlowSecretsSamples.statement { object in
            object["request_expires_at_ms"] = expiry
            var use = object["use"] as? [String: Any] ?? [:]
            use["methods"] = ["GET", "POST"]
            object["use"] = use
        }
        let login = try FlowSecretsSamples.statement { object in
            object["request_id"] = FlowSecretsSamples.secondID
            object["request_expires_at_ms"] = expiry
            object["secret"] = ["name": "example-login", "kind": "site_login", "incarnation": "fedcba9876543210fedcba9876543210"]
            object["use"] = ["origin": "https://example.com"]
        }
        return FlowSecretsSamples.entries([(FlowSecretsSamples.firstID, key), (FlowSecretsSamples.secondID, login)])
    }

    private static func object(_ edit: (inout [String: Any]) throws -> Void = { _ in }) throws -> [String: Any] {
        var object = try FlowSecretsSamples.object { body in
            body["secrets"] = try secrets()
            try edit(&body)
        }
        object["expiresAtMs"] = expiry
        return object
    }

    private static let granted =
        #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"01HF7YAT000000000000000002","outcome":"granted"}]}"#

    // MARK: States

    /// Before Allow: two secrets, no switches. A `secret_use` card with two
    /// items is drawn alongside as the control, so the check for switches is
    /// known to find one where there is one.
    @Test func pending() async throws {
        let hasSwitch = try await render("pending", object: Self.object())
        #expect(!hasSwitch, "the flow card drew a switch")
        let control = try SecretUseSamples.record("batch-phone-get.json")
        let store = ElicitationStore(clients: [SecretFakeVault()], makeSecretSession: { _ in SecretSessionFixture().session() })
        store.apply(page: ElicitationListPage(records: [control], unreadable: []))
        let controlHasSwitch = try await draw(
            ElicitationScreen(elicitationID: control.id, store: store, computerNames: ["Studio"],
                              sleep: { _ in try? await Task.sleep(for: .seconds(60)) }),
            name: nil, style: .light)
        #expect(controlHasSwitch, "a secret_use card's switch wasn't found, so the check proves nothing")
    }

    @Test func allowed() async throws {
        try await render("allowed", object: Self.object(), approve: .body(Self.granted), answer: "install")
    }

    @Test func oneSecretRefused() async throws {
        try await render(
            "partial-refusal", object: Self.object(),
            approve: .body(
                #"{"results":[{"request_id":"01HF7YAT000000000000000001","outcome":"granted"},{"request_id":"01HF7YAT000000000000000002","outcome":"refused","code":"approval_invalid"}]}"#))
    }

    @Test func theVaultReplyWasLost() async throws {
        try await render("unconfirmed", object: Self.object(), approve: .lost)
    }

    @Test func unreadable() async throws {
        try await render("unreadable", object: Self.object { body in
            var identity = body["flow_identity"] as? [String: Any] ?? [:]
            identity["version"] = 8
            body["flow_identity"] = identity
        })
    }

    @Test func declined() async throws {
        try await render("declined", object: Self.object(), answer: "decline")
    }

    /// A flow install that asks for no secrets, drawn by the generic card.
    @Test func withoutSecrets() async throws {
        var object = try FlowSecretsSamples.object { body in
            body["secrets"] = nil
            body["flow_identity"] = nil
        }
        object["expiresAtMs"] = Self.expiry
        try await render("no-secrets", object: object)
    }

    /// A flow install another computer forwarded to the home vault: the card
    /// is Studio's and the home is the Mac mini. Studio is named once, in the
    /// version line, since the flow runs there and it is also where the
    /// install was asked from.
    @Test func forwarded() async throws {
        // Cingulate's served v2 card, with each statement's expiry moved to
        // the card's so it reads as open.
        var object = try FlowSecretsV2Samples.phoneObject()
        var body = try #require(object["flowInstall"] as? [String: Any])
        let vectors = try SecretForwardedVectors.cases(SecretForwardedVectors.flow)
        body["secrets"] = try FlowSecretsSamples.entries(vectors.map { vector in
            var statement = vector.object
            statement["request_expires_at_ms"] = Self.expiry
            return (vector.requestID, try #require(SecretCanonicalJSON.encode(statement)))
        })
        object["flowInstall"] = body
        object["expiresAtMs"] = Self.expiry
        try await render("forwarded", object: object, forwarded: true)
    }

    // MARK: Hosting

    /// Draws the card in light and dark, after `approve` (an Allow) or
    /// `answer` (the card answered with that choice) when given. Returns
    /// whether either drawing held a switch. A `forwarded` card is filed by
    /// Studio (index 0) and approved at the home vault on the Mac mini
    /// (index 1); any other card is filed and approved on the one computer.
    @discardableResult
    private func render(
        _ name: String, object: [String: Any], approve: SecretFakeVault.Reply? = nil, answer: String? = nil,
        forwarded: Bool = false
    ) async throws -> Bool {
        var hasSwitch = false
        for style in [UIUserInterfaceStyle.light, .dark] {
            let fixture = SecretSessionFixture()
            let clients = forwarded
                ? [SecretFakeVault(computerID: "computer-a", memberID: SecretForwardedVectors.askingMemberID),
                   SecretFakeVault(computerID: "computer-b", memberID: SecretForwardedVectors.homeMemberID)]
                : [fixture.vault]
            if let approve { await clients[clients.count - 1].script(.secretApprove, approve) }
            if let answer {
                var answered = object
                answered["state"] = "answered"
                answered["answeredChoiceId"] = answer
                let reply: [String: Any] = ["ok": true, "alreadyAnswered": false, "elicitation": answered]
                await clients[0].script(.consentAnswer, .body(
                    String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)))
            }
            // `consent.get` stays unscripted: a read the page starts then fails
            // and the page keeps the copy the store holds.
            let store = ElicitationStore(clients: clients, makeSecretSession: { client in
                fixture.session(over: client as? SecretFakeVault)
            })
            let record = try ElicitationRecord(wire: object)
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            if approve != nil {
                await store.flowSecretsModel(for: record).allow(record, store: store, computer: "Studio")
            } else if answer == "decline" {
                await store.declineSecretUse(record)
            }
            let screen = ElicitationScreen(
                elicitationID: record.id, store: store,
                computerNames: forwarded ? ["Studio", "Mac mini"] : ["Studio"],
                sleep: { _ in try? await Task.sleep(for: .seconds(60)) })
            if try await draw(screen, name: "\(name)-\(style == .dark ? "dark" : "light")", style: style) {
                hasSwitch = true
            }
        }
        return hasSwitch
    }

    /// Hosts `view` in a window, draws it, writes the PNG when `name` is given
    /// and a render folder is set, and says whether the hierarchy holds a
    /// switch.
    private func draw(_ view: UIViewController, name: String?, style: UIUserInterfaceStyle) async throws -> Bool {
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
        try await Task.sleep(for: .seconds(1.2))
        window.layoutIfNeeded()
        let hasSwitch = Self.containsSwitch(window)
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000, "\(name ?? "control") drew almost nothing")
        guard let name, let directory = Self.renderDirectory else { return hasSwitch }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("flow-card-\(name).png")
        try data.write(to: url, options: .atomic)
        print("flow card render: \(url.path)")
        return hasSwitch
    }

    private static func containsSwitch(_ view: UIView) -> Bool {
        view is UISwitch || view.subviews.contains(where: containsSwitch)
    }
}
