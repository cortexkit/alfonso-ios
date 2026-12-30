import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// The vault's `manage-this-computer-only-v1` samples, copied byte for byte.
enum OneComputerSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("manage-this-computer-only-v1")

    static func cases() throws -> [ManageSamples.Case] {
        let data = try Data(contentsOf: folder.appendingPathComponent("samples.json"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let ops = try #require(root["ops"] as? [String: [String: [String: [String: Any]]]])
        return try ops.sorted { $0.key < $1.key }.flatMap { operation, groups in
            try groups.sorted { $0.key < $1.key }.flatMap { group, named in
                try named.sorted { $0.key < $1.key }.map { name, recorded in
                    let request = try #require(recorded["request"] as? [String: Any])
                    #expect(request["method"] as? String == operation)
                    return ManageSamples.Case(
                        operation: operation, group: group, name: name, params: try #require(request["params"] as? [String: Any]),
                        reply: try #require(recorded["reply"] as? [String: Any]), confirm: recorded["confirm"] as? [String: Any])
                }
            }
        }
    }

    static func body(_ operation: FedOperation, _ name: String) throws -> Data {
        let found = try #require(try cases().first { $0.operation == operation.rawValue && $0.name == name }, "\(name)")
        return try ManageSamples.body(found.reply, method: found.operation)
    }
}

/// A request body with its members in one fixed order, to compare and to send
/// between actors.
struct OneComputerRequest: Hashable, Sendable, CustomStringConvertible {
    let description: String

    init(_ object: Any) {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        description = data.map { String(decoding: $0, as: UTF8.self) } ?? "not JSON"
    }
}

/// One computer with a vault that has the permissions of all computers. It
/// answers from the rows a test gives it, and keeps every request as sent.
actor OneComputerVault: ManagementClient {
    struct Sent: Sendable {
        let method: String
        let body: Data
        var params: NSDictionary { ((try? JSONSerialization.jsonObject(with: body)) as? NSDictionary) ?? [:] }
    }

    nonisolated let computerID: String?
    nonisolated let vaultMemberID: String?
    private(set) var sent: [Sent] = []
    private var rows = Data("[]".utf8)
    private var programs = Data("[]".utf8)
    private var reports = Data("[]".utf8)
    private var listed: Bool? = true
    private var provided: Set<String> = []
    private var isSilent = false
    private var isFleet = true
    private var losesAnswers = false
    private var change = Data()
    private var rowsAfterChange: Data?
    private var listGate: SecretTestGate?
    private var changeGate: SecretTestGate?
    private var homeGate: SecretTestGate?

    init(key: String, member: Character) {
        computerID = key
        vaultMemberID = SecretHomesMember.id(member)
    }

    func setRows(_ rows: [[String: Any]]) throws { self.rows = try JSONSerialization.data(withJSONObject: rows) }
    func setRows(_ rows: Data) { self.rows = rows }
    /// The passwords for programs that other computers have (`programs_elsewhere`).
    func setPrograms(_ programs: [[String: Any]]) throws { self.programs = try JSONSerialization.data(withJSONObject: programs) }
    /// What other computers say that they allow (`shown_grants`).
    func setReports(_ reports: Data) { self.reports = reports }
    /// Whether the vault has heard everything from the other computers.
    func setCatchUp(_ value: Bool) { isCaughtUp = value }
    private var isCaughtUp = true
    func lists(_ value: Bool?) { listed = value }
    /// What the vault module says that it can do beyond its operations.
    func provide(_ capabilities: Set<String>) { provided = capabilities }
    func setSilent(_ value: Bool) { isSilent = value }
    func setFleet(_ value: Bool) { isFleet = value }
    func loseAnswers(_ value: Bool) { losesAnswers = value }
    /// The reply to the next changes, and the rows that the vault lists afterwards.
    func answer(_ body: Data, then rows: Data? = nil) { change = body; rowsAfterChange = rows }
    func holdLists(on gate: SecretTestGate?) { listGate = gate }
    func holdChanges(on gate: SecretTestGate?) { changeGate = gate }
    func holdHome(on gate: SecretTestGate?) { homeGate = gate }
    var tellsItsHome: Bool { isFleet && !isSilent }

    func calls(_ operation: FedOperation) -> [OneComputerRequest] {
        sent.filter { $0.method == operation.rawValue }.map { OneComputerRequest($0.params) }
    }
    func asked(_ operation: FedOperation) -> Int { sent.count { $0.method == operation.rawValue } }
    /// Every request that isn't a read.
    var changes: [String] {
        let reads: Set<String> = Set([FedOperation.secretHome, .secretList, .secretDepositKeys, .secretPhoneKeysRegister, .connectorsList]
            .map(\.rawValue))
        return sent.map(\.method).filter { !reads.contains($0) }
    }

    func isOperationAvailable(_ method: String) async -> Bool { method != FedOperation.planPrices.rawValue }
    func listsOperation(_ method: String) async -> Bool? { isSilent ? nil : listed }
    func moduleProvides(_ capability: String, module: String) async -> Bool {
        module == SecretModule.moduleID && provided.contains(capability)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let body = try FedManagementClient.wireParams(params, harness: "h", sessionID: "s", callerDirectory: "/", method: method).jsonData()
        sent.append(Sent(method: method, body: body))
        if isSilent { throw FedFailure.disconnected }
        switch method {
        case FedOperation.secretHome.rawValue:
            await homeGate?.wait()
            // A vault that doesn't share names the computer that keeps the secrets for all, here the first one.
            guard isFleet else { return Data(#"{"home":false,"home_member_id":"\#(SecretHomesMember.id("1"))"}"#.utf8) }
            return Data(#"{"home":true,"home_member_id":"\#(vaultMemberID ?? "")","mode":"fleet"}"#.utf8)
        case FedOperation.secretPhoneKeysRegister.rawValue:
            return Data(#"{"status":"stored"}"#.utf8)
        case FedOperation.secretDepositKeys.rawValue:
            return Data(#"{"member_id":"\#(vaultMemberID ?? "")","keys":[]}"#.utf8)
        case FedOperation.secretList.rawValue:
            await listGate?.wait()
            if isSilent { throw FedFailure.disconnected }
            return Data(#"{"mode":"fleet","catch_up":{"complete":\#(isCaughtUp)},"programs_elsewhere":"#.utf8) + programs
                + Data(#","shown_grants":"#.utf8) + reports
                + Data(#","secrets":"#.utf8) + rows + Data("}".utf8)
        case FedOperation.connectorsList.rawValue:
            return Data(#"{"rows":"#.utf8) + rows + Data("}".utf8)
        default:
            await changeGate?.wait()
            let isRefused = (try? JSONSerialization.jsonObject(with: change) as? [String: Any])?["error"] != nil
            if !isRefused, let rowsAfterChange { rows = rowsAfterChange }
            if losesAnswers { throw FedFailure.disconnected }
            return change
        }
    }
}

enum SecretHomesMember {
    static func id(_ digit: Character) -> String { "fed-computer:\(String(repeating: String(digit), count: 32))" }
}

/// Rows and replies in the vault's own form.
enum OneComputerRows {
    static let kept = Data(#"{"this_computer_only":true}"#.utf8)
    static let shared = Data(#"{"this_computer_only":false}"#.utf8)

    static func sync(_ items: [(String, Int)]) -> [String: Any] {
        ["items": items.map { ["item_id": $0.0, "version": $0.1, "owner": "one", "in_use": true] as [String: Any] }]
    }

    static func secret(_ name: String, incarnation: String, items: [(String, Int)]? = nil, only: Bool = false,
                       _ more: [String: Any] = [:]) -> [String: Any] {
        var row: [String: Any] = [
            "name": name, "kind": "agent_api_key", "incarnation": incarnation, "state": "active", "host": "api.example.com",
            "location": "authorization_bearer", "grants": [], "flow_grants": [], "fleet_grants": [],
        ]
        if let items { row["sync"] = sync(items) }
        if only { row["this_computer_only"] = true }
        return row.merging(more) { $1 }
    }

    static func key(_ id: String, incarnation: String, items: [(String, Int)]? = nil, only: Bool = false,
                    _ more: [String: Any] = [:]) -> [String: Any] {
        var row: [String: Any] = ["id": id, "incarnation": incarnation, "kind": "api_key", "name": "Tides", "label": "work",
                                  "status": ["state": "ok"]]
        if let items { row["sync"] = sync(items) }
        if only { row["this_computer_only"] = true }
        return row.merging(more) { $1 }
    }

    static func data(_ rows: [[String: Any]]) throws -> Data { try JSONSerialization.data(withJSONObject: rows) }

    static func refusal(_ code: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["error": ["code": code, "class": "permanent"]])
    }

    static func request(_ name: String, _ incarnation: String, only: Bool, items: [(String, Int)]? = nil) -> OneComputerRequest {
        var body: [String: Any] = ["name": name, "incarnation": incarnation, "this_computer_only": only]
        if let items { body["items"] = items.map { ["item_id": $0.0, "version": $0.1] as [String: Any] } }
        return OneComputerRequest(body)
    }
}

/// Studio, whose list the Secrets page reads, and Laptop beside it. Workshop
/// joins where a test needs a third.
@MainActor
struct OneComputerRig {
    let studio = OneComputerVault(key: String(repeating: "a", count: 64), member: "1")
    let laptop = OneComputerVault(key: String(repeating: "b", count: 64), member: "2")
    let workshop = OneComputerVault(key: String(repeating: "c", count: 64), member: "3")
    let kept = KeptOnOneComputer()
    let page: SecretsViewModel

    init(withWorkshop: Bool = false, names: [String] = ["Studio", "Laptop", "Workshop"], headStart: Duration = SecretHomeProbe.headStart) {
        let vaults = [studio, laptop] + (withWorkshop ? [workshop] : [])
        let keys = SecretSessionFixture()
        page = SecretsViewModel(home: SecretsHomeModel(
            computers: zip(vaults, names).map { SecretHomeComputer(key: $0.computerID ?? "", name: $1, client: $0) },
            deadline: { _ in try await Task.sleep(for: .seconds(60)) }, headStart: headStart,
            makeSession: { client in
                SecretVaultSession(client: client, keyStore: keys.keyStore, deviceFingerprint: { SecretSessionFixture.phoneFingerprint })
            }), kept: kept)
    }

    var model: SecretsOnOneComputer { page.oneComputer }

    /// Opens the page: finds the vault, reads its list and then the others.
    func open() async {
        await findStudio()
        await model.readAll()
    }

    /// Finds the vault and reads its list. The page takes the first vault that
    /// answers, so the others answer once Studio has.
    func findStudio() async {
        let gate = SecretTestGate()
        if await studio.tellsItsHome {
            for other in [laptop, workshop] { await other.holdHome(on: gate) }
        }
        let opening = Task { await page.reload() }
        if await studio.tellsItsHome { try? await readTestProgress { page.home.home != nil } }
        await gate.release()
        await opening.value
    }

    func entry(_ name: String) throws -> SecretListEntry { try #require(model.homeEntries.first { $0.name == name }) }
    func card(_ name: String) throws -> SecretsOnOneComputer.Card { try #require(model.cards.first { $0.entry.name == name }) }

    /// The page's sheet for a secret, after every computer was read anew.
    func sheet(_ name: String) async throws -> SecretKeeperChoice {
        let choice = try #require(model.chooseKeeper(for: entry(name)))
        await model.fill(choice)
        return choice
    }

    func screen() -> SecretsScreen { SecretsScreen(model: page, sceneState: .foregroundInactive, observesScene: false) }
}

/// What a page draws, read from its real views without a window.
@MainActor
enum DrawnPage {
    static func views(_ page: MenuScrollPage, width: CGFloat = 366, category: UIContentSizeCategory = .large) -> [UIView] {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        return page.render(width: width, category: category).map { $0.make() }.flatMap(all)
    }

    static func buttons(_ page: MenuScrollPage) -> [UIControl] { views(page).compactMap { $0 as? UIControl }.filter { $0.accessibilityLabel != nil } }
    static func titles(_ page: MenuScrollPage) -> [String] { buttons(page).compactMap(\.accessibilityLabel) }

    static func texts(_ page: MenuScrollPage) -> [String] {
        views(page).flatMap { [($0 as? UILabel)?.text, ($0 as? UITextView)?.text, $0.accessibilityLabel].compactMap { $0 } }
    }

    static func press(_ title: String, on page: MenuScrollPage) throws {
        let button = try #require(buttons(page).first { $0.accessibilityLabel == title }, "no button \(title)")
        try #require(button.isEnabled, "\(title) is dimmed")
        button.sendActions(for: .touchUpInside)
    }
}
