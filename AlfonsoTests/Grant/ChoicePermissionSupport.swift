import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// Approvals' recordings of ordinary cards that carry permissions to sign (`option-grant-v1`).
enum ChoiceSamples {
    typealias Object = [String: Any]

    static func cases() throws -> Object {
        try BatchFixtures.object(Data(contentsOf: SignedSample.fixtures.appendingPathComponent("option-grant-v1/phone.json")))
    }

    static func step(_ name: String, _ step: String) throws -> Object {
        try #require((cases()[name] as? Object)?[step] as? Object, "\(name) \(step)")
    }

    /// The card of a case, as the computer serves it to an app that can sign.
    static func card(_ name: String) throws -> Object { try result(step(name, "get")) }

    static func result(_ step: Object) throws -> Object { try #require((step["reply"] as? Object)?["result"] as? Object) }
    static func params(_ step: Object) throws -> Object { try #require(step["params"] as? Object) }

    static func framed(_ result: Object) throws -> ConfigConsentClient.Reply {
        .body(try JSONSerialization.data(withJSONObject: ["result": result]))
    }

    static func reply(_ step: Object) throws -> ConfigConsentClient.Reply {
        let reply = try #require(step["reply"] as? Object)
        if let error = reply["error"] as? Object { return .refusal(try #require(error["code"] as? String)) }
        return .body(try JSONSerialization.data(withJSONObject: reply))
    }

    /// The options of a card with one of them changed.
    static func changing(_ card: Object, option id: String, _ change: (inout Object) throws -> Void) throws -> Object {
        var card = card
        var options = try #require(card["options"] as? [Object])
        let index = try #require(options.firstIndex { $0["id"] as? String == id })
        try change(&options[index])
        card["options"] = options
        return card
    }

    /// The recorded option's permission with this many subjects instead of one, drawn as its computer would. With `address` it's
    /// about sending email to that address.
    static func grant(rows count: Int, signing: String = "check", endsAtMs: Int64? = nil, id: String? = nil,
                      address: String? = nil) throws -> Object {
        let option = try #require((card("option")["options"] as? [Object])?[1]["grant"] as? Object)
        var payload = try BatchFixtures.object(#require((option["payload_b64url"] as? String).flatMap(Base64URL.decode)))
        let row = try #require((payload["rows"] as? [Object])?.first)
        let subjects = (1...count).map { count == 1 ? "@example/plugin-gmail" : "@example/plugin-\($0)" }
        payload["rows"] = subjects.map { subject in
            var row = row
            row["subject"] = ["kind": "package", "id": subject]
            if let address { row["resource"] = ["kind": "email", "key": "exact:\(address)", "label": address] }
            return row
        }
        if let id { payload["grant_id"] = id }
        if let endsAtMs { payload["expires_at_ms"] = endsAtMs }
        let names = DrawnPermission.Names(
            computers: ["10000000000000000000000000000000": ("Studio", "paired"), "20000000000000000000000000000000": ("Laptop", "paired")],
            holders: ["agent-cedar": ("Cedar", "directory")],
            subjects: Dictionary(uniqueKeysWithValues: subjects.enumerated().map {
                ($1, (count == 1 ? "Gmail" : "Plugin \($0 + 1)", "guard"))
            }))
        var signed = try BatchFixtures.signed(payload, fleetID: String(repeating: "12", count: 16), issuedAtMs: 10_000,
                                              deliverUntilMs: 610_000, names: names)
        signed["signing"] = signing
        return signed
    }

    /// A card like the recorded one whose lasting choice allows this much.
    static func option(rows: Int = 1, signing: String = "check", endsAtMs: Int64? = nil, address: String? = nil) throws -> Object {
        try changing(card("option"), option: "always_exact") {
            $0["grant"] = try grant(rows: rows, signing: signing, endsAtMs: endsAtMs, address: address)
        }
    }

    static let longFolder = "/Users/zoe/Documents/Projects/Harbour print shop/customer-letters-and-invoices/october"

    /// The recorded option for everybody in a folder that the computer calls "My notes".
    static func folder(_ path: String) throws -> Object {
        let recorded = try #require((card("option")["options"] as? [Object])?[1]["grant"] as? Object)
        var payload = try BatchFixtures.object(#require((recorded["payload_b64url"] as? String).flatMap(Base64URL.decode)))
        payload["rows"] = try #require(payload["rows"] as? [Object]).map { $0.merging(["holder": ["kind": "project", "project_root": path]]) { $1 } }
        let subject = try #require(((payload["rows"] as? [Object])?.first?["subject"] as? Object)?["id"] as? String)
        let signed = try BatchFixtures.signed(payload, fleetID: String(repeating: "12", count: 16), issuedAtMs: 10_000, deliverUntilMs: 610_000,
            names: .init(computers: ["10000000000000000000000000000000": ("Studio", "paired"), "20000000000000000000000000000000": ("Laptop", "paired")],
                         holders: [path: ("My notes", "directory")], subjects: [subject: ("Gmail", "guard")]))
        return try changing(card("option"), option: "always_exact") { $0["grant"] = signed.merging(["signing": "check"]) { $1 } }
    }

    /// What the approval key would sign for the recorded option.
    static func signedText(of grants: ChoiceGrants) throws -> Data {
        try ChoiceGrants.Yes(option: "always_exact", of: grants, ticks: nil).prepare(nowMs: 10_000, clock: .phone, key: SignedPhone.fingerprint).bytes
    }

    /// The computer's own form of an answered card, with the ticks as they were sent.
    static func receipt(_ card: Object, choice: String, selections: [String: [String]]? = nil) throws -> Object {
        var card = card
        card["state"] = "answered"
        card["answeredChoiceId"] = choice
        card["answeredAtMs"] = 10_000
        if let selections { card["selections"] = selections }
        return ["ok": true, "alreadyAnswered": false, "elicitation": card]
    }
}

/// A phone with one paired computer: the production store, registries and key stores over a keychain in memory. Its approval
/// key is the one that the recordings are signed with.
@MainActor
final class ChoicePhone {
    /// The time at which the cards were recorded.
    static let recordedAt = Date(timeIntervalSince1970: 10)
    let clock = MovableClock(recordedAt)
    static let key = SignedPhone.fingerprint

    let client = ConfigConsentClient()
    let approvalMaker = SoftwareApprovalKeyMaker()
    let registry: ConfigConsentKeyRegistry
    let owner = ConsentAuthenticatorStub(approve: true)
    let store: ElicitationStore
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let deleteApprovalKey: @Sendable () -> Void

    var tapKeys: TapKeyRegistry { registry.tapKeys! }

    init() {
        let keychain = ConfigConsentKeychain(calls: FakeKeychain())
        let production = ConfigConsentKeyStore.using(keychain)
        deleteApprovalKey = production.deleteStored
        let keys = ConfigConsentKeyStore(keychain: production.keychain, maker: approvalMaker, derivePublicKey: softwarePublicKey,
                                         deleteStored: production.deleteStored, deleteTapKey: production.deleteTapKey)
        let tap = TapKeyStore.using(keychain)
        registry = ConfigConsentKeyRegistry(
            keys: keys, enabled: true, phoneFingerprint: { ConfigConsentKeyTests.samplePhone },
            log: ConnectionLog(process: .app, container: { [root] in root }), computerName: { _ in "Studio" },
            tapKeys: TapKeyRegistry(keys: TapKeyStore(keychain: tap.keychain, maker: SoftwareTapKeyMaker(), approvalKeys: keys,
                                                      deleteStored: tap.deleteStored)))
        store = ElicitationStore(clients: [client], now: { [clock] in clock.now }, configConsent: registry, consentAuthenticator: owner,
                                 notifications: NotificationCenter())
        store.hasPasscode = { true }
        // Both computers that the recorded cards name are paired with this phone.
        name(["Studio", "Laptop"])
    }

    /// This phone's own names for the two computers of the recordings. With only one name, the second isn't paired.
    func name(_ names: [String]) {
        let keys = [ConfigConsentClient.sampleComputer, "laptop"]
        let labels = ComputerDisplayNames(
            names: Dictionary(uniqueKeysWithValues: zip(keys, names)),
            machineIDs: [keys[0]: "1" + String(repeating: "0", count: 31), keys[1]: "2" + String(repeating: "0", count: 31)])
        store.pairedDisplayNames = { labels }
    }

    /// The Fonsos that this phone knows, by id.
    static func directory(_ names: [String: String] = ["agent-cedar": "Cedar", "agent-marble": "Marble", "agent-birch": "Birch"])
        -> AgentCreatureDirectory {
        let directory = AgentCreatureDirectory()
        directory.update(names.map { .init(agentID: $0, name: $1, harness: "opencode", session: "ses_" + $0, creature: nil) })
        return directory
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// The computer knows the approval key.
    func register() async throws {
        await client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(
            try TapKeySamples.object("registered", fingerprint: Self.key))))
        await registry.sessionReady(computerID: ConfigConsentClient.sampleComputer, client: client)
        try #require(registry.registration(computerID: ConfigConsentClient.sampleComputer)?.keyFingerprint == Self.key)
    }

    /// This phone has lost its approval key and made another one, which the computer knows now.
    func changeApprovalKey() async throws {
        let fingerprint = try makeAnotherApprovalKey()
        await client.script(.consentKeyStatus, .body(ConfigConsentSamples.bare(
            try TapKeySamples.object("registered", fingerprint: fingerprint))))
        await registry.sessionReady(computerID: ConfigConsentClient.sampleComputer, client: client)
        try #require(registry.registration(computerID: ConfigConsentClient.sampleComputer)?.keyFingerprint == fingerprint)
    }

    /// This phone has lost its approval key and made another one, which no computer knows yet. Returns its fingerprint.
    func makeAnotherApprovalKey() throws -> String {
        deleteApprovalKey()
        approvalMaker.seed = Data(repeating: 8, count: 32)
        let publicKey = try P256.Signing.PrivateKey(rawRepresentation: approvalMaker.seed).publicKey.x963Representation
        return ConfigConsentKeyStore.fingerprint(publicKey: publicKey)
    }

    /// The computer knows the key that asks nobody, too.
    func registerTapKey() async throws {
        let signer = try #require(registry.registration(computerID: ConfigConsentClient.sampleComputer).flatMap(registry.signer))
        let check = CardOwnerCheck(reason: "Earlier")
        defer { check.end() }
        _ = try await tapKeys.make(approvalKey: signer, under: check)
        await client.script(.tapKeyStatus, try TapKeySamples.reply("registered"))
        await tapKeys.sessionReady(computerID: ConfigConsentClient.sampleComputer, client: client)
        try #require(tapKeys.registration(computerID: ConfigConsentClient.sampleComputer) != nil)
    }

    /// Takes over a card as the list brings it, and lets the computer serve it this often again.
    func show(_ card: ChoiceSamples.Object, reads: Int = 2) async throws -> ElicitationRecord {
        for _ in 0..<reads { await client.script(.consentGet, try ChoiceSamples.framed(card)) }
        let record = try ElicitationRecord(wire: card)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        return record
    }

    /// The parameters of every answer that was sent.
    func answers() async -> [[String: any Sendable]] { await client.calls(.consentAnswer) }
}

/// The real page of an ordinary card in a window.
@MainActor
final class ChoicePage {
    let page: ElicitationCardView
    private let window: UIWindow
    private let store: ElicitationStore

    init(_ phone: ChoicePhone, _ record: ElicitationRecord, height: CGFloat = 1_600, style: UIUserInterfaceStyle = .light,
         size: UIContentSizeCategory = .large, directory: AgentCreatureDirectory? = nil, ticksPause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) })
        throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        store = phone.store
        page = ElicitationCardView(store: phone.store, record: record, clock: { [clock = phone.clock] in clock.now }, computerNames: ["Studio"],
                                   directory: directory ?? ChoicePhone.directory(), notifications: NotificationCenter(), ticksPause: ticksPause)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = size
        window.rootViewController = UIViewController()
        window.rootViewController?.view.backgroundColor = AgentPagePalette.UIColors.paper
        window.isHidden = false
        page.frame = window.bounds
        page.setPreviewSceneState(.foregroundActive)
        window.rootViewController?.view.addSubview(page)
        page.setPreviewSceneState(.foregroundActive)
        window.layoutIfNeeded()
    }

    func close() {
        page.removeFromSuperview()
        window.isHidden = true
    }

    /// The approval screen gives its page each new copy of the card. Here the page gets it before it's looked at.
    private func takeOver() {
        if let latest = store.record(id: page.record.id), latest != page.record { page.update(latest) }
    }

    private func views<T: UIView>(_ type: T.Type, in root: UIView) -> [T] {
        ((root as? T).map { [$0] } ?? []) + root.subviews.flatMap { views(type, in: $0) }
    }

    /// Every text on the page, in the order of its views.
    var texts: [String] {
        takeOver()
        return views(UILabel.self, in: page).compactMap { $0.accessibilityLabel ?? $0.text }
    }
    /// The sentences about what somebody may do.
    var sentences: [String] {
        texts.filter { text in ["Cedar", "Marble", "Birch"].contains { text.hasPrefix("\($0) may ") } }
    }

    func label(_ text: String) -> UILabel? { views(UILabel.self, in: page).first { $0.accessibilityLabel == text } }

    var buttons: [AskPageButton] {
        takeOver()
        return views(AskPageButton.self, in: page)
    }

    func button(_ start: String) throws -> AskPageButton {
        try #require(buttons.first { $0.accessibilityLabel?.hasPrefix(start) == true },
                     "\(start) in \(buttons.compactMap(\.accessibilityLabel))")
    }

    func isEnabled(_ start: String) throws -> Bool { try button(start).isEnabled }

    /// Whether the button asks for its second tap.
    func isArmed(_ start: String) -> Bool { (try? button(start).accessibilityLabel?.hasSuffix("Tap again to allow")) == true }

    /// A press as VoiceOver makes it. False if the button takes none.
    @discardableResult
    func press(_ start: String) throws -> Bool { try button(start).accessibilityActivate() }

    /// Ticks every option with this name, in every section.
    func tick(_ label: String) { for button in buttons where button.accessibilityLabel == label { _ = button.accessibilityActivate() } }

    /// Ticks this name in every section of the card. The page draws its rows anew after each tick.
    func tickInEverySection(_ label: String) {
        for position in buttons.indices.filter({ buttons[$0].accessibilityLabel == label }) {
            let now = buttons
            if now.indices.contains(position), now[position].accessibilityLabel == label { _ = now[position].accessibilityActivate() }
        }
    }

    func draw(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(image.count > 10_000, "\(name) drew almost nothing")
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try image.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
