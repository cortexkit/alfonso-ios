import CryptoKit
import Foundation
import SignedKit
import SubcFed
import Synchronization
import Testing
import UIKit
@testable import Alfonso

/// Service Connections' own recordings of a plugin that is turned on for all of a person's computers.
enum PluginSamples {
    typealias Object = [String: Any]
    typealias S = SigningSamples
    static let folder = SignedSample.fixtures.appendingPathComponent("shared-permissions-writing-v1-pretag")
    static let ada = "agent_0000000000000001", notes = "@example/plugin-notes", mail = "@example/plugin-mail"
    static let studio = "0000000000000000000000000000000a", laptop = "0000000000000000000000000000000b"

    static func file(_ name: String) throws -> Object { try BatchFixtures.object(Data(contentsOf: folder.appendingPathComponent("\(name).json"))) }
    static func params(_ name: String) throws -> Object { try S.object(file(name), "request", "params") }
    static func result(_ name: String) throws -> Object { try S.object(file(name), "reply", "result") }

    static func reply(_ name: String) throws -> PluginComputer.Reply {
        let reply = try S.object(file(name), "reply")
        if let error = reply["error"] as? Object { return .refusal(try #require(error["code"] as? String)) }
        return .body(try JSONSerialization.data(withJSONObject: reply))
    }

    static func framed(_ result: Object) throws -> PluginComputer.Reply { .body(try JSONSerialization.data(withJSONObject: ["result": result])) }

    static func id(_ number: Int) -> String { String(format: "%032x", number) }
    private static func digest(_ bytes: Data) -> String { Hex.lowercase(Data(SHA256.hash(data: bytes))) }

    /// The recorded permission for another plugin or Fonso, under another id or from another day. Its bytes say so, and its digest fits.
    static func prepared(_ package: String = notes, name: String = "Notes", id number: Int = 1, for fonso: String = ada, day: Int64 = 0) throws -> Object {
        var reply = try result("switch-prepare")
        let recorded = try S.objects(reply, "records")[0]
        var record = try S.decoded(recorded["record_b64url"]), payload = try S.decoded(recorded["payload_b64url"])
        var row = try S.objects(payload, "rows")[0]
        row["subject"] = ["kind": "package", "id": package]
        row["holder"] = ["kind": "agent", "agent_id": fonso]
        payload["rows"] = [row]
        payload["grant_id"] = id(number)
        let bytes = try S.canonical(payload), issued = 1_800_000_000_000 + day * 86_400_000
        record["id"] = id(number)
        record["payload_digest"] = digest(bytes)
        record["issued_at_ms"] = issued
        record["deliver_until_ms"] = issued + 7 * 86_400_000
        reply["records"] = [["record_b64url": Base64URL.encode(try S.canonical(record)), "payload_b64url": Base64URL.encode(bytes), "signing": "check"]]
        reply["names"] = [fonso: "Ada"]
        reply["subject_names"] = [package: name]
        return reply
    }

    /// The container of a prepared permission that somebody has signed before.
    static func signedBefore(_ prepared: Object) throws -> String {
        let one = try S.objects(prepared, "records")[0]
        let container: Object = ["record": try S.decoded(one["record_b64url"]), "payload": try #require(one["payload_b64url"] as? String),
                                 "signer": ["key": "device", "fingerprint": String(repeating: "ab", count: 32)], "signature": "ZWFybGllcg"]
        return Base64URL.encode(try JSONSerialization.data(withJSONObject: container))
    }

    /// A request with the signature in its container blank.
    static func unsigned(_ params: Object) throws -> Object {
        var params = params, container = try S.decoded(params["container_b64url"])
        try #require((container["signature"] as? String)?.isEmpty == false)
        container["signature"] = ""
        params["container_b64url"] = container
        return params
    }

    /// For which plugin and which Fonso a container is.
    static func subject(of container: Any?) throws -> (package: String?, fonso: String?) {
        let rows = try S.objects(S.decoded(S.decoded(container)["payload"]), "rows")
        try #require(rows.count == 1)
        return (try S.object(rows[0], "subject")["id"] as? String, try S.object(rows[0], "holder")["agent_id"] as? String)
    }

    /// What Approvals answers when it takes all of it in. `stays` are containers that it had before, by the permission's id.
    static func taken(_ params: [String: any Sendable], stays: [String: String]) throws -> Data {
        let containers = try #require(params["containers_b64url"] as? [String])
        let records = try containers.map { text -> Object in
            let record = try S.object(S.decoded(text), "record"), id = try #require(record["id"] as? String)
            var answer: Object = ["id": id, "record_digest": digest(try S.canonical(record)), "state": "queued"]
            answer["stays_b64url"] = stays[id]
            return answer
        }
        return try JSONSerialization.data(withJSONObject: ["result": ["records": records]])
    }
}

/// A computer with plugins for one Fonso. It answers by itself as a new one does, except where a test has written the answer.
actor PluginComputer: ManagementClient, ConfigConsentSessions, GrantBatchSessionSnapshot {
    typealias S = ConfigurationSamples
    enum Reply: Sendable {
        case body(Data), refusal(String)
        /// The request was sent, and no answer has come.
        case lost
        /// The computer never answers.
        case silence
    }
    struct Row: Sendable {
        var package: String
        var title: String
        var isOn = false
        var shared = false
    }

    nonisolated let computerID: String? = ConfigConsentClient.sampleComputer
    private var rows: [Row]
    private var recordedList: Data?
    private var configuration = "fresh"
    private var replies: [FedOperation: [Reply]] = [:]
    private var prepared: [String: [Reply]] = [:]
    private var notOffered: Set<FedOperation> = []
    private var settled: [FedOperation: Data] = [:]
    private var isUndecided = false
    private var stays: [String: String] = [:]
    private var beforeReply: [FedOperation: @Sendable (isolated PluginComputer) -> Void] = [:]
    private var beforeWriting: [FedOperation: @Sendable () async -> Void] = [:]
    private var approvalKey = SignedPhone.fingerprint
    private var requests: [(operation: FedOperation, params: [String: any Sendable])] = []

    init(_ rows: [Row]) { self.rows = rows }

    nonisolated func presenceSessionSerial() -> UInt64? { 1 }
    func liveSessionSerial() async -> UInt64? { 1 }

    func show(_ rows: [Row]) { self.rows = rows }
    func script(_ operation: FedOperation, _ reply: Reply) { replies[operation, default: []].append(reply) }
    /// The answers for one plugin, one after the other. The last one stays.
    func prepare(_ package: String, _ replies: Reply...) { prepared[package] = replies }
    func setNotOffered(_ operation: FedOperation) { notOffered.insert(operation) }
    func setStays(_ containers: [String: String]) { stays = containers }
    /// What the transport knows about a lost answer. Until one of these two is called, it says that nobody will ever know.
    func settle(_ operation: FedOperation, _ body: Data) { settled[operation] = body }
    func setUndecided(_ value: Bool) { isUndecided = value }
    /// Runs once, when the next such request has arrived and before it's answered.
    func onNext(_ operation: FedOperation, _ action: @escaping @Sendable (isolated PluginComputer) -> Void) { beforeReply[operation] = action }
    /// Runs once, while the next such change waits in the transport. Nothing of it is written before that, and it can still be stopped.
    func beforeNext(_ operation: FedOperation, _ action: @escaping @Sendable () async -> Void) { beforeWriting[operation] = action }
    /// The computer knows this approval key of the phone.
    func setApprovalKey(_ fingerprint: String) { approvalKey = fingerprint }
    /// From now on the list is this recorded one.
    func setList(_ list: Data) { recordedList = list }

    /// Everything that has changed something, in its order.
    var writes: [FedOperation] { requests.map(\.operation).filter(\.isMutation) }
    func calls(_ operation: FedOperation) -> [[String: any Sendable]] { requests.filter { $0.operation == operation }.map(\.params) }

    func isOperationAvailable(_ method: String) async -> Bool { !notOffered.contains { $0.rawValue == method } }

    private func note(_ method: String, _ params: [String: any Sendable]) throws -> FedOperation {
        let operation = try #require(FedOperation(rawValue: method))
        requests.append((operation, params))
        beforeReply.removeValue(forKey: operation)?(self)
        return operation
    }

    private func body(_ reply: Reply, _ operation: FedOperation) async throws -> Data {
        let source = FedManagementClient.moduleSource(for: operation.rawValue)
        switch reply {
        case let .body(body): return try FedManagementClient.decodeReply(body: body, method: operation.rawValue, source: source)
        case let .refusal(code): throw source.attributing(FedFailure.moduleError(code: code, message: "network wording"))
        case .lost: throw URLError(.networkConnectionLost)
        case .silence:
            try await Task.sleep(for: .seconds(600))
            throw URLError(.timedOut)
        }
    }

    private func scripted(_ operation: FedOperation) -> Reply? {
        guard replies[operation]?.isEmpty == false else { return nil }
        return replies[operation]?.removeFirst()
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let operation = try note(method, params)
        if let reply = scripted(operation) { return try await body(reply, operation) }
        switch operation {
        case .consentKeyStatus: return try await MainActor.run { [approvalKey] in
            ConfigConsentSamples.bare(try TapKeySamples.object("registered", fingerprint: approvalKey))
        }
        case .agentConfiguration: return try S.configurationBody(configuration)
        case .abilityAccessList: return try S.ability("list.none", operation)
        case .abilityAccessChoices: return try S.ability("choices.ungranted", operation)
        case .pluginAccessList: return try await body(.body(try recordedList ?? list()), operation)
        case .pluginAccessPrepare:
            let package = try #require(params["package"] as? String), replies = try #require(prepared[package], "\(package)")
            if replies.count > 1 { prepared[package] = Array(replies.dropFirst()) }
            return try await body(replies[0], operation)
        default: throw URLError(.notConnectedToInternet)
        }
    }

    private func list() throws -> Data {
        let plugins = rows.map { row -> [String: Any] in
            var plugin: [String: Any] = ["package": row.package, "title": row.title, "state": row.isOn ? "granted" : "none", "tag": "plugin:\(row.title)"]
            if row.isOn { plugin["permission_id"] = "plx_\(row.title)" }
            if row.shared { plugin["shared"] = true }
            return plugin
        }
        return try JSONSerialization.data(withJSONObject: ["result": ["plugins": plugins]])
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await callTracked(method: method, params: params, dispatchAllowed: nil)
    }

    func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        if let operation = FedOperation(rawValue: method), let wait = beforeWriting.removeValue(forKey: operation) { await wait() }
        guard dispatchAllowed?() != false else {
            // The transport gives a change its effect id before it checks whether it may still be written.
            throw ManagementTrackedCallError(effect: "assigned-before-write", underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        let effect = "effect-\(requests.count)"
        do {
            let operation = try note(method, params)
            if let reply = scripted(operation) { return .init(body: try await body(reply, operation), effect: effect) }
            let body: Data
            switch operation {
            case .agentConfigure:
                configuration = "after_changes"
                body = try S.configurationBody("configure", operation)
            case .fleetRecordPublish: body = try await self.body(.body(PluginSamples.taken(params, stays: stays)), operation)
            case .pluginAccessGrant:
                for index in rows.indices where rows[index].package == params["package"] as? String {
                    rows[index].isOn = true
                    rows[index].shared = params["container_b64url"] != nil
                }
                body = try await self.body(.body(JSONSerialization.data(withJSONObject: ["result": ["state": "granted"]])), operation)
            case .abilityAccessGrant: body = try S.ability("grant", operation)
            default: throw URLError(.notConnectedToInternet)
            }
            return .init(body: body, effect: effect)
        } catch {
            throw ManagementTrackedCallError(effect: effect, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        if let operation = FedOperation(rawValue: method), let body = settled[operation] {
            return try FedManagementClient.decodeReply(body: body, method: method, source: FedManagementClient.moduleSource(for: method))
        }
        throw isUndecided ? FedSettledOutcomeError.timedOut : .unknownEffect
    }

    /// The change has arrived, although its answer hasn't.
    func configure() { configuration = "after_changes" }
}

/// The time between two checks passes only when a test says so.
final class ChecksOnDemand: Sendable {
    private let state = Mutex((passed: 0, waiting: 0))

    /// How many wait for the next check.
    var waiting: Int { state.withLock { $0.waiting } }
    func pass() { state.withLock { $0.passed += 1 } }
    func wait() async throws {
        state.withLock { $0.waiting += 1 }
        defer { state.withLock { $0.waiting -= 1 } }
        while true {
            try Task.checkCancellation()
            let isOver = state.withLock { state in
                guard state.passed > 0 else { return false }
                state.passed -= 1
                return true
            }
            if isOver { return }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// The real page of the Fonso Ada on "Studio" in a window, with the phone's real client, keys and model. A sheet stands above it as for a
/// person.
@MainActor
final class PluginPhone {
    let phone = ChoicePhone()
    let computer: PluginComputer
    /// Starts at the moment at which the permissions were recorded.
    let clock = MovableClock()
    let checks = ChecksOnDemand()
    let model: ConfigurationModel
    let page: ConfigurationPage
    let shown: Hosted

    var approvals: SoftwareApprovalKeyMaker { phone.approvalMaker }

    convenience init(_ rows: PluginComputer.Row..., knows: [String: String] = [PluginSamples.ada: "Ada"], limit: Duration = .seconds(10),
                     category: UIContentSizeCategory = .large, style: UIUserInterfaceStyle = .light) async throws {
        try await self.init(rows, knows: knows, limit: limit, category: category, style: style)
    }

    init(_ rows: [PluginComputer.Row], knows: [String: String] = [PluginSamples.ada: "Ada"], limit: Duration = .seconds(10),
         size: CGSize = CGSize(width: 402, height: 874), category: UIContentSizeCategory = .large, style: UIUserInterfaceStyle = .light) async throws {
        let id = ConfigConsentClient.sampleComputer
        computer = PluginComputer(rows)
        var keys = PermissionSigningKeys(registry: phone.registry)
        keys.hasPasscode = { true }
        keys.ownFonsos = { knows }
        model = ConfigurationModel(
            client: .init(management: computer),
            agent: .init(id: PluginSamples.ada, name: "Ada", persona: "SWE head", computer: "Studio", elsewhere: false),
            pluginRecheckPause: { _ in try await Task.sleep(for: .seconds(3_600)) },
            signingPhone: .init(keys: keys, machineIDs: { [id: PluginSamples.studio] }, now: { [clock] in clock.now },
                                limit: { try await Task.sleep(for: limit) }),
            pendingCheckPause: { [checks] in try await checks.wait() })
        page = ConfigurationPage(model: model, startRead: false, initialTab: .plugins)
        page.signingNames = {
            ComputerDisplayNames(names: [id: "Studio", "laptop": "Laptop"], machineIDs: [id: PluginSamples.studio, "laptop": PluginSamples.laptop])
        }
        page.signingDirectory = ChoicePhone.directory(knows)
        page.signingCheck = { .faceID }
        await phone.registry.sessionReady(computerID: id, client: computer)
        try #require(phone.registry.registration(computerID: id)?.keyFingerprint == SignedPhone.fingerprint)
        await model.refresh()
        try #require(model.plugins?.count == rows.count && model.snapshot != nil)
        shown = try await Hosted(page: page, size: size, category: category, style: style)
    }

    func close() { shown.close() }

    /// This phone has another approval key now, and the computer knows it.
    func changeKey() async throws {
        await computer.setApprovalKey(try phone.makeAnotherApprovalKey())
        await phone.registry.sessionReady(computerID: ConfigConsentClient.sampleComputer, client: computer)
    }

    /// Presses the check box of each of these rows.
    func tick(_ titles: String...) throws {
        for title in titles { try #require(shown.check(title), "\(title) in \(shown.visibleLabels)").sendActions(for: .touchUpInside) }
    }

    /// A change of another tab, which goes out in the same Save.
    func changeATool() {
        model.change(.init(kind: .capability, id: "web.search/v1")) { $0.checked = true; $0.delivery = "pinned" }
    }

    func save() -> Task<Void, Never> { Task { [model] in await model.save() } }

    /// Presses Save, and comes back when the sheet can be answered.
    func saveUntilTheSheet() async throws -> Task<Void, Never> {
        let save = save()
        try await untilTheSheet()
        return save
    }

    func untilTheSheet(says text: String? = nil) async throws {
        try #require(await eventually { control("Allow with Face ID")?.isEnabled == true && (text.map(sheetTexts.contains) ?? true) },
                     "\(sheetTexts) over \(shown.visibleLabels)")
    }

    var sheet: PermissionSigningSheet? { page.presentedViewController as? PermissionSigningSheet }
    private var sheetViews: [UIView] {
        guard let sheet, !sheet.isBeingDismissed, sheet.viewIfLoaded?.window != nil else { return [] }
        return ConfigurationModelTests.descendants(sheet.view)
    }
    var sheetTexts: [String] { sheetViews.compactMap { ($0 as? UILabel)?.text } }
    private func control(_ label: String) -> UIControl? { sheetViews.compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == label } }

    func press(_ label: String) throws {
        let control = try #require(control(label), "\(label) in \(sheetTexts)")
        try #require(control.isEnabled, "\(label)")
        control.sendActions(for: .touchUpInside)
    }

    /// A button of the page itself.
    func button(_ title: String) -> UIButton? {
        shown.visible.compactMap { $0 as? UIButton }.first { $0.configuration?.title == title || $0.accessibilityLabel == title }
    }

    func tap(_ title: String) throws {
        let button = try #require(button(title), "\(title) over \(shown.visibleLabels)")
        try #require(button.isEnabled, "\(title)")
        button.sendActions(for: .primaryActionTriggered)
    }

    /// The page's own question before something is given up.
    private var questionViews: [UIView] {
        guard let question = page.presentedViewController as? PaperConfirmationController, !question.isBeingDismissed,
              question.viewIfLoaded?.window != nil else { return [] }
        return ConfigurationModelTests.descendants(question.view)
    }
    var questionTexts: [String] { questionViews.compactMap { ($0 as? UILabel)?.text } }

    func answer(_ label: String) async throws {
        try #require(await eventually { !questionTexts.isEmpty }, "no question")
        let control = try #require(questionViews.compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == label }, "\(label) in \(questionTexts)")
        control.sendActions(for: .touchUpInside)
        try #require(await eventually { page.presentedViewController == nil })
    }

    func eventually(_ predicate: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return predicate()
    }

    /// The parameters of every such request, as JSON.
    func calls(_ operation: FedOperation) async -> [PluginSamples.Object] { await computer.calls(operation).map { $0.mapValues { $0 as Any } } }

    /// The page and what stands above it.
    func draw(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(600))
        shown.window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: shown.window.bounds).pngData { _ in
            shown.window.drawHierarchy(in: shown.window.bounds, afterScreenUpdates: true)
        }
        #expect(image.count > 10_000, "\(name) drew almost nothing")
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try image.write(to: folder.appendingPathComponent("\(name).png"), options: .atomic)
    }
}
