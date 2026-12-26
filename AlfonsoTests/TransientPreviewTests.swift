import CryptoKit
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

/// Cingulate's temporary preview samples (`transient-preview-v1`), read from
/// their folder in the source tree. Each file is one JSON object of named
/// steps; a step is `{route, method, params, reply}`, and `reply` is the
/// framed reply exactly as the transport receives it.
enum TransientPreviewSamples {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/transient-preview-v1", isDirectory: true)

    /// The routes that stand for a device answering cards. `requester` is the
    /// filer, which the phone never is.
    static let deviceRoutes: Set<String> = ["phone", "second_phone", "paired_desktop", "local_desktop"]

    static func file(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name + ".json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func step(_ name: String, _ step: String) throws -> [String: Any] {
        try #require(try file(name)[step] as? [String: Any], "\(name).json has no step \(step)")
    }

    /// The step's reply as framed bytes, for `FedManagementClient.decodeReply`.
    static func framed(_ name: String, _ step: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: try #require(try Self.step(name, step)["reply"]))
    }

    static func params(_ name: String, _ step: String) throws -> NSDictionary {
        try #require(try Self.step(name, step)["params"] as? NSDictionary)
    }

    static func answerParams(_ name: String, _ step: String) throws -> NSDictionary {
        try ConsentFixture.answerParams(#require(Self.step(name, step)["params"] as? [String: Any])) as NSDictionary
    }

    static func result(_ name: String, _ step: String) throws -> [String: Any] {
        try #require((try Self.step(name, step)["reply"] as? [String: Any])?["result"] as? [String: Any])
    }

    /// The text filed with the card in `name` (its `file` step).
    static func filedText(_ name: String) throws -> String {
        let filed = try #require(try params(name, "file")["transient_preview"] as? [String: Any])
        return try #require(filed["text"] as? String)
    }

    /// A framed `consent.get` reply carrying `record`.
    static func framedGet(_ record: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["result": record])
    }

    /// The pending card from `name`'s `get` step, with changes applied.
    static func pendingCard(_ name: String = "phone", id: String = "el_1",
                            _ change: (inout [String: Any]) -> Void = { _ in }) throws -> [String: Any] {
        var record = try result(name, "get")
        record[ElicitationWireKeys.elicitationID] = id
        change(&record)
        return record
    }
}

/// A computer that answers each Cingulate call from a script, sending every
/// reply through the production decoders. Replies are queued per operation;
/// an operation with an empty queue repeats its `always` reply.
actor TransientPreviewTestClient: ManagementClient {
    enum Reply: Sendable {
        /// A recorded reply, framed as the transport receives it.
        case framed(Data)
        /// The call failed before the computer answered.
        case failure
        /// A tracked call reached the computer but its reply was lost.
        case lost(effect: String)
    }

    enum Settled: Sendable {
        case reply(Data)
        /// The transport can only say the answer may have arrived.
        case indeterminate
        /// The lookup timed out, so the outcome is still unknown.
        case timedOut
    }

    private var queued: [String: [(reply: Reply, gate: SecretTestGate?)]] = [:]
    private var standing: [String: Reply] = [:]
    private var settled: [Settled] = []
    private var calls: [(method: String, params: Data)] = []
    private(set) var settledLookups = 0
    private var beforeDispatch: (@Sendable () async -> Void)?
    private(set) var dispatchChecks = 0

    func beforeWrite(_ action: @escaping @Sendable () async -> Void) {
        beforeDispatch = action
    }

    func script(_ operation: FedOperation, _ reply: Reply, gate: SecretTestGate? = nil) {
        queued[operation.rawValue, default: []].append((reply, gate))
    }

    func always(_ operation: FedOperation, _ reply: Reply) {
        standing[operation.rawValue] = reply
    }

    func settle(_ outcome: Settled) { settled.append(outcome) }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try record(method, params)
        return try await reply(to: method, tracked: false).body
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        if let action = beforeDispatch {
            beforeDispatch = nil
            await action()
        }
        dispatchChecks += 1
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        try record(method, params)
        return try await reply(to: method, tracked: true)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settledLookups += 1
        switch settled.isEmpty ? .timedOut : settled.removeFirst() {
        case let .reply(body): return body
        case .indeterminate: throw FedFailure.indeterminateMutation
        case .timedOut: throw FedSettledOutcomeError.timedOut
        }
    }

    /// The parameters of every call to `operation`, in order, as JSON objects.
    func sent(_ operation: FedOperation) -> [Data] {
        calls.filter { $0.method == operation.rawValue }.map(\.params)
    }

    private func record(_ method: String, _ params: [String: any Sendable]) throws {
        calls.append((method, try JSONSerialization.data(withJSONObject: params, options: .sortedKeys)))
    }

    private func reply(to method: String, tracked: Bool) async throws -> ManagementTrackedReply {
        let next: (reply: Reply, gate: SecretTestGate?)
        if var queue = queued[method], !queue.isEmpty {
            next = queue.removeFirst()
            queued[method] = queue
        } else if let reply = standing[method] {
            next = (reply, nil)
        } else {
            throw ManagementCallError(message: "Unexpected call: \(method)")
        }
        if let gate = next.gate { await gate.wait() }
        switch next.reply {
        case let .framed(data):
            return ManagementTrackedReply(body: try FedManagementClient.decodeReply(body: data, method: method), effect: nil)
        case .failure:
            throw ManagementCallError(message: "Connection lost")
        case let .lost(effect):
            guard tracked else { throw ManagementCallError(message: "Connection lost") }
            throw ManagementTrackedCallError(effect: effect, underlying: ManagementCallError(message: "Lost reply"))
        }
    }
}

@MainActor @Suite
struct TransientPreviewTests {
    typealias S = TransientPreviewSamples

    /// Every sample file, as `SHA256SUMS` lists them.
    static let sampleFiles = [
        "approve-refusals", "cut-notice", "filing-refusals", "local-desktop", "mail-sized", "old-reader",
        "paired-desktop", "phone", "requester-reads", "restart", "settled-reads", "two-devices",
    ]

    private func makeStore(_ client: TransientPreviewTestClient,
                           notifications: NotificationCenter = NotificationCenter()) -> ElicitationStore {
        // The samples run on a store clock at 10,000 ms; their cards expire at 70,000 ms.
        ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 10) }, notifications: notifications)
    }

    private func loadCard(_ store: ElicitationStore, _ client: TransientPreviewTestClient,
                          _ card: [String: Any]) async throws -> ElicitationRecord {
        await client.always(.consentGet, .framed(try S.framedGet(card)))
        let id = try #require(card[ElicitationWireKeys.elicitationID] as? String)
        return try #require(await store.loadRecord(id: id))
    }

    private func approve(_ store: ElicitationStore, _ card: ElicitationRecord) async throws {
        let option = try #require(card.option(id: "create_once"))
        // The first tap arms the approve; the second sends it.
        await store.tap(option, on: card)
        await store.tap(option, on: card)
    }

    private func json(_ data: Data) throws -> NSDictionary {
        try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    /// Vary the flags independently of the visible text and option IDs.
    private func oneTimeCard(complete: Any? = true, once: Any? = true, presence: Bool = false) throws -> [String: Any] {
        var wire = try S.pendingCard()
        var marker = try #require(wire["transientPreview"] as? [String: Any])
        marker["complete"] = complete
        wire["transientPreview"] = marker
        wire["requirePresence"] = presence
        var options = try #require(wire["options"] as? [[String: Any]])
        try #require(options.first?["effect"] as? String == "grant")
        options[0]["once"] = once
        options[0]["label"] = "Send"
        wire["options"] = options
        return wire
    }

    @Test func onlyOneOrdinaryGrantCanBeMarkedForOneTap() throws {
        let valid = try ElicitationRecord(wire: oneTimeCard())
        #expect(valid.options.filter(\.once).map(\.id) == ["create_once"])
        let invalid: [Any] = [1, 0, false, "true", NSNull()]
        for value in invalid {
            let badFlag = try oneTimeCard(once: value)
            let badMarker = try oneTimeCard(complete: value)
            #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: badFlag) }
            #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: badMarker) }
        }
        var noMarker = try oneTimeCard()
        noMarker.removeValue(forKey: "transientPreview")
        let incomplete = try oneTimeCard(complete: nil)
        for wire in [noMarker, incomplete] {
            #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: wire) }
        }
        for (field, value) in [("effect", "decline"), ("effect", "unknown"), ("group", "danger"), ("id", "deny"), ("id", "extra")] {
            var wire = try oneTimeCard()
            var choices = try #require(wire["options"] as? [[String: Any]])
            if value == "extra" { choices.append(choices[0].merging(["id": value]) { _, new in new }) }
            else { choices[0][field] = value }
            wire["options"] = choices
            #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: wire) }
        }
    }

    @Test(arguments: [true, false]) func aCompletePreviewAloneNeverRemovesTheSecondTap(once: Bool) async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try oneTimeCard(once: once ? true : nil))
        let choice = try #require(card.option(id: "create_once"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await client.script(.consentAnswer, .lost(effect: "effect-once"))
        await store.tap(choice, on: card)
        #expect(await client.sent(.consentAnswer).isEmpty)
        #expect(!store.isArmed(choiceID: choice.id, cardKey: card.id))
        await store.openTransientPreview(card)
        await client.always(.consentGet, .failure)
        await store.tap(choice, on: card)
        if !once {
            #expect(store.isArmed(choiceID: choice.id, cardKey: card.id))
            #expect(await client.sent(.consentAnswer).isEmpty)
            await store.tap(choice, on: card)
        }
        #expect(store.localState(id: card.id) == .settling)
        await store.tap(choice, on: card)
        var expected = try #require(S.params("phone", "approve") as? [String: Any])
        expected["clientFeatures"] = ["transient-preview", "transient-preview-once"]
        #expect(try await client.sent(.consentAnswer).map(json) == [ConsentFixture.answerParams(expected) as NSDictionary])
    }

    @Test func leavingThePreviewBeforeTheWriteVetoesTheAnswer() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try oneTimeCard())
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await store.openTransientPreview(card)
        try #require(store.transientPreview.challenge(for: card) != nil)
        await client.beforeWrite { await store.closeTransientPreview(card) }
        await store.tap(try #require(card.option(id: "create_once")), on: card)
        #expect(await client.dispatchChecks == 1)
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    private actor Owner: OperatorAuthenticating {
        var attempts = 0
        var duringCheck: (@Sendable () async -> Void)?
        func onCheck(_ action: @escaping @Sendable () async -> Void) { duringCheck = action }
        func authenticate(action: OperatorAction) async throws {
            attempts += 1
            let change = duringCheck
            duringCheck = nil
            await change?()
        }
    }

    @Test func anOwnerCheckCannotApproveAReopenedPreview() async throws {
        let client = TransientPreviewTestClient()
        let owner = Owner()
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 10) },
                                     consentAuthenticator: owner)
        let card = try await loadCard(store, client, try oneTimeCard(presence: true))
        let choice = try #require(card.option(id: "create_once"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("two-devices", "phone_open")))
        await client.script(.consentPreviewOpen, .framed(try S.framed("two-devices", "phone_reopen")))
        await store.openTransientPreview(card)
        let first = try #require(store.transientPreview.challenge(for: card))
        await owner.onCheck { await store.openTransientPreview(card) }
        await store.tap(choice, on: card)
        let replacement = try #require(store.transientPreview.challenge(for: card))
        #expect(first != replacement)
        #expect(await owner.attempts == 1)
        #expect(await client.sent(.consentAnswer).isEmpty)
        await client.script(.consentAnswer, .lost(effect: "effect-owner"))
        await client.always(.consentGet, .failure)
        await store.tap(choice, on: card)
        #expect(await owner.attempts == 2)
        let answers = try await client.sent(.consentAnswer).map(json)
        try #require(answers.count == 1)
        #expect(answers[0]["previewChallenge"] as? String == replacement)
        #expect(answers[0]["userPresence"] as? String == "verified")
    }

    private func phase(_ store: ElicitationStore, _ card: ElicitationRecord) -> TransientPreviewSession.Phase? {
        store.transientPreview.phase(for: card.id)
    }

    // MARK: The samples and the features

    @Test func theSamplesAreTheTaggedBytes() throws {
        let sums = try String(contentsOf: S.folder.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        var listed: [String] = []
        for line in sums.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(parts.count == 2)
            let name = String(parts[1])
            let digest = SHA256.hash(data: try Data(contentsOf: S.folder.appendingPathComponent(name)))
            #expect(digest.map { String(format: "%02x", $0) }.joined() == parts[0], "\(name)")
            listed.append(name)
        }
        #expect(listed.sorted() == (["README.md"] + Self.sampleFiles.map { $0 + ".json" }).sorted())
    }

    /// Simulators cannot open a live preview. Only a physical device asks
    /// the computer for these cards.
    @Test func onlyDeviceReadsDeclareBothPreviewFeatures() {
        let feature = ElicitationWireKeys.featureTransientPreview
        #expect(feature == "transient-preview")
        let flags = [feature, "transient-preview-once"]
        #expect(CingulateClientFeatures.preview == flags)
        let ordinary = [ElicitationWireKeys.featureOptionGroup, ElicitationWireKeys.featureServedTime]
        #expect(CingulateClientFeatures.declared == (ConfigConsentBuild.canSign ? CingulateClientFeatures.device + flags : ordinary))
        #expect(CingulateClientFeatures.declared.contains(feature) == ConfigConsentBuild.canSign)
        #expect(!CingulateClientFeatures.device.contains(feature))
    }

    @Test func previewOpenIsARoutedCingulateRead() {
        let operation = FedOperation.consentPreviewOpen
        #expect(operation.rawValue == "consent.preview_open")
        #expect(!operation.isMutation)
        #expect(operation.schedulesAsRead)
        #expect(CingulateWire.moduleOverrides[operation.rawValue] == "cingulate")
    }

    private static let onceFolder = S.folder.deletingLastPathComponent().appendingPathComponent("transient-preview-once-v1")

    private static func onceRecording(_ file: String) throws -> [String: Any] {
        let data = try Data(contentsOf: onceFolder.appendingPathComponent(file + ".json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func theOneTimeWalkthroughsAreThePublishedSet() throws {
        let data = try Data(contentsOf: Self.onceFolder.appendingPathComponent("SHA256SUMS"))
        func digest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
        try #require(digest(data) == "beca936614abbe66010c44e329e5c92a4a97173af29c52bea46b71e04ef1a55b")
        var files: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ")
            try #require(parts.count == 2)
            let file = String(parts[1])
            files.append(file)
            #expect(try digest(Data(contentsOf: Self.onceFolder.appendingPathComponent(file))) == String(parts[0]))
        }
        #expect(files.sorted() == ["README.md", "decline.json", "filing-refusals.json", "local-desktop.json", "paired-desktop.json", "phone.json"])
    }

    /// These are protocol recordings, not a demonstration of either mail
    /// sender. Only a sender can vouch for the addresses in the message.
    @Test(arguments: ["phone", "paired-desktop", "local-desktop"], ["new_reader", "old_reader"])
    func sendRequiresTheRecordedPreviewAndOnlyTheMarkedChoiceSkipsConfirmation(_ route: String, _ reader: String) async throws {
        let walk = try #require(Self.onceRecording(route)[reader] as? [String: [String: Any]])
        func reply(_ step: String) throws -> [String: Any] {
            try #require(walk[step]?["reply"] as? [String: Any])
        }
        func result(_ step: String) throws -> [String: Any] {
            try #require(try reply(step)["result"] as? [String: Any])
        }
        let once = reader == "new_reader"
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try result("get"))
        let send = try #require(card.option(id: "send"))
        #expect(send.label == "Send" && send.once == once)
        #expect(card.transientPreview?.complete == once)
        let pending = try CingulateListReply(raw: result("list"))
        #expect(pending.page?.records == [card])
        let settled = try ElicitationRecord(wire: result("settled_get"))
        #expect(!settled.isPending && settled.transientPreview == nil && !settled.options.contains(where: \.once))
        let events = try #require(walk["watch"]?["items"] as? [[String: Any]])
        try #require(events.count == 3)
        #expect(events.compactMap { $0["type"] as? String } == ["reread", "changed", "changed"])
        for (event, expected) in zip(events.dropFirst(), [card, settled]) {
            let body = try #require(event["card"] as? [String: Any])
            #expect(try ElicitationRecord(wire: body) == expected)
        }
        await client.script(.consentPreviewOpen, .framed(try JSONSerialization.data(withJSONObject: reply("preview_open"))))
        await client.script(.consentAnswer, .framed(try JSONSerialization.data(withJSONObject: reply("approve"))))
        await store.tap(send, on: card)
        #expect(await client.sent(.consentAnswer).isEmpty)
        #expect(!store.isArmed(choiceID: send.id, cardKey: card.id))
        await store.openTransientPreview(card)
        let open = try #require(walk["preview_open"]?["params"] as? NSDictionary)
        #expect(try await client.sent(.consentPreviewOpen).map(json) == [open])
        guard case let .open(content) = phase(store, card) else { Issue.record("Preview did not open"); return }
        #expect(try content.text == result("preview_open")["text"] as? String)
        await store.tap(send, on: card)
        if !once {
            #expect(await client.sent(.consentAnswer).isEmpty)
            #expect(store.isArmed(choiceID: send.id, cardKey: card.id))
            await store.tap(send, on: card)
        }
        let approve = try #require(walk["approve"]?["params"] as? [String: Any])
        #expect(try await client.sent(.consentAnswer).map(json) == [ConsentFixture.answerParams(approve) as NSDictionary])
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(phase(store, card) == nil)
    }

    /// The Gmail send card as Approvals serves it. Its `scope` only names the connection for a matching rule;
    /// a card for a call from a paired computer has none.
    @Test(arguments: ["", "federated-", "single-recipient-", "always-allow-"])
    func theGmailSendCardAsksOnceAfterItsPreview(_ prefix: String) async throws {
        let folder = S.folder.deletingLastPathComponent().appendingPathComponent("gmail-send-card-served-v2")
        func recording(_ file: String) throws -> [String: Any] {
            let data = try Data(contentsOf: folder.appendingPathComponent(file + ".json"))
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        func result(_ name: String) throws -> [String: Any] {
            try #require((recording(prefix + name)["reply"] as? [String: Any])?["result"] as? [String: Any])
        }
        let get = try result("phone-get")
        #expect((get["scope"] == nil) == (prefix == "federated-"))
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, get)
        #expect(card.prompt == (prefix == "federated-" ? "“Juniper” says Fonso Sage wants to make changes in Gmail (Send message)"
            : "Send this email with Gmail?"))
        // Before the preview is opened, only the lasting choice names an address: it's what that choice allows.
        #expect(String(describing: card).contains("example.com") == (prefix == "always-allow-"))
        let send = try #require(card.option(id: "approve"))
        #expect(send.once && card.transientPreview?.complete == true)
        let open = try recording(prefix + "phone-preview-open")
        await client.script(.consentPreviewOpen, .framed(try JSONSerialization.data(withJSONObject: #require(open["reply"]))))
        await store.tap(send, on: card)
        #expect(await client.sent(.consentAnswer).isEmpty)
        await store.openTransientPreview(card)
        #expect(try await client.sent(.consentPreviewOpen).map(json) == [#require(open["params"] as? NSDictionary)])
        guard case let .open(content) = phase(store, card) else { Issue.record("Preview did not open"); return }
        let previewText = try #require(result("phone-preview-open")["text"] as? String)
        #expect(content.text.utf8.elementsEqual(previewText.utf8))
        // The other two recordings end here.
        guard let answered = ["": "phone-answer", "always-allow-": "always-allow-phone-answer-send"][prefix] else { return }
        if prefix.isEmpty {
            #expect(try CingulateListReply(raw: result("phone-list")).page?.records == [card])
            let legacy = try ElicitationRecord(wire: result("phone-get-preview-only"))
            #expect(legacy.transientPreview?.complete == false)
            #expect(ElicitationCardPresentation.optionGroups(legacy).regular.map(\.label) == ["Send", "Don't send"])
        }
        let answer = try recording(answered)
        await client.script(.consentAnswer, .framed(try JSONSerialization.data(withJSONObject: #require(answer["reply"]))))
        await store.tap(send, on: card)
        let params = try ConsentFixture.answerParams(#require(answer["params"] as? [String: Any]))
        #expect(try await client.sent(.consentAnswer).map(json) == [params as NSDictionary])
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    @Test func dontSendNeedsNeitherTheMessageNorAnOpeningChallenge() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let walk = try #require(Self.onceRecording("phone")["new_reader"] as? [String: [String: Any]])
        let get = try #require(walk["get"]?["reply"] as? [String: Any])
        let card = try await loadCard(store, client, #require(get["result"] as? [String: Any]))
        let step = try #require(Self.onceRecording("decline")["decline"] as? [String: Any])
        let reply = try #require(step["reply"] as? [String: Any])
        let params = try #require(step["params"] as? [String: Any])
        await client.script(.consentAnswer, .framed(try JSONSerialization.data(withJSONObject: reply)))
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(await client.sent(.consentPreviewOpen).isEmpty)
        #expect(try await client.sent(.consentAnswer).map(json) == [ConsentFixture.answerParams(params) as NSDictionary])
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    // MARK: Reading the marker

    @Test func operatorReadsCarryOnlyTheMarker() throws {
        let text = try S.filedText("phone")
        for name in ["phone", "paired-desktop", "local-desktop"] {
            let get = try S.result(name, "get")
            let card = try ElicitationRecord(wire: get)
            #expect(card.transientPreview == TransientPreviewMarker(label: "Draft", bytes: text.utf8.count), "\(name)")
            #expect(card.preview == nil)
            let list = try CingulateListReply(raw: S.result(name, "list"))
            #expect(list.page?.records.map(\.transientPreview) == [card.transientPreview], "\(name)")
            #expect(list.page?.unreadable.isEmpty == true)
            // The text and the digest never travel on a read or a watch.
            for step in ["get", "list", "watch"] {
                let raw = String(decoding: try JSONSerialization.data(withJSONObject: S.step(name, step)), as: UTF8.self)
                #expect(!raw.contains("previewDigest") && !raw.contains("preview_digest"), "\(name) \(step)")
                #expect(!raw.contains("Le Caf"), "\(name) \(step)")
            }
            let items = try #require(try S.step(name, "watch")["items"] as? [Any])
            let types = try items.map { try JSONDecoder().decode(ConsentWatchNotice.self, from: JSONSerialization.data(withJSONObject: $0)).type }
            #expect(types == [ConsentWatchNotice.reread, ConsentWatchNotice.changed])
        }
        for name in ["cut-notice", "mail-sized"] {
            #expect(try ElicitationRecord(wire: S.result(name, "get")).transientPreview == TransientPreviewMarker(label: "Draft", bytes: 81_920))
        }
        // Settled reads carry no marker at all.
        let settled = try ElicitationRecord(wire: S.result("settled-reads", "get"))
        #expect(!settled.isPending && settled.transientPreview == nil)
        #expect(try CingulateListReply(raw: S.result("settled-reads", "list")).page?.records.isEmpty == true)
        let restarted = try ElicitationRecord(wire: S.result("restart", "get_after_restart"))
        #expect(restarted.state == ElicitationWireKeys.stateWithdrawn && restarted.transientPreview == nil)
    }

    /// Each marker as JSON text, the way it arrives on the wire.
    @Test(arguments: [
        ("no bytes", #"{"label":"Draft"}"#),
        ("no label", #"{"bytes":119}"#),
        ("empty label", #"{"label":"","bytes":119}"#),
        ("label too long", #"{"label":""# + String(repeating: "é", count: 121) + #"","bytes":119}"#),
        ("label not text", #"{"label":7,"bytes":119}"#),
        ("no bytes counted", #"{"label":"Draft","bytes":0}"#),
        ("over the limit", #"{"label":"Draft","bytes":81921}"#),
        ("negative", #"{"label":"Draft","bytes":-1}"#),
        ("fractional", #"{"label":"Draft","bytes":119.5}"#),
        ("size as text", #"{"label":"Draft","bytes":"119"}"#),
        ("size as a flag", #"{"label":"Draft","bytes":true}"#),
        ("not an object", #"["Draft",119]"#),
        ("null", "null"),
    ])
    func aMalformedMarkerMakesTheCardUnreadable(_ name: String, _ markerJSON: String) throws {
        let marker = try JSONSerialization.jsonObject(with: Data(markerJSON.utf8), options: .fragmentsAllowed)
        let card = try S.pendingCard { $0[ElicitationWireKeys.transientPreview] = marker }
        #expect(throws: ElicitationDecodeError.self, "\(name)") { try ElicitationRecord(wire: card) }
        let page = try ElicitationReplyParser.page(from: [ElicitationWireKeys.listRows: [card]])
        #expect(page.records.isEmpty, "\(name)")
        #expect(page.unreadable.map(\.elicitationID) == ["el_1"], "\(name)")
    }

    @Test func aMemberThisBuildDoesNotKnowIsIgnored() throws {
        let marker: [String: Any] = ["label": "Draft", "bytes": 119, "language": "es", "parts": [["kind": "address"]]]
        let card = try S.pendingCard { $0[ElicitationWireKeys.transientPreview] = marker }
        #expect(try ElicitationRecord(wire: card).transientPreview == TransientPreviewMarker(label: "Draft", bytes: 119))
        let reply: [String: Any] = ["label": "Draft", "text": "Hello", "challenge": String(repeating: "a", count: 64), "language": "es"]
        #expect(try TransientPreviewOpenReply(wire: reply).content == TransientPreviewText(label: "Draft", text: "Hello"))
    }

    @Test func markersAtTheLimitsAreRead() throws {
        let longest = String(repeating: "é", count: 120)
        for (label, bytes) in [(longest, 81_920), ("D", 1)] {
            let card = try S.pendingCard { $0[ElicitationWireKeys.transientPreview] = ["label": label, "bytes": bytes] }
            #expect(try ElicitationRecord(wire: card).transientPreview == TransientPreviewMarker(label: label, bytes: bytes))
        }
    }

    // MARK: Open and answer, on the phone's route

    @Test func openingAndApprovingSendExactlyThePhoneSamples() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await client.script(.consentAnswer, .framed(try S.framed("phone", "approve")))

        // Approve isn't possible before the text has been opened.
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).isEmpty)

        await store.openTransientPreview(card)
        let text = try S.filedText("phone")
        #expect(phase(store, card) == .open(TransientPreviewText(label: "Draft", text: text)))
        #expect(try await client.sent(.consentPreviewOpen).map(json) == [S.params("phone", "preview_open")])

        try await approve(store, card)
        #expect(try await client.sent(.consentAnswer).map(json) == [S.answerParams("phone", "approve")])
        #expect(store.localState(id: card.id) == .answeredHere)
        // The card settled: the text and the challenge are gone.
        #expect(phase(store, card) == nil)
        #expect(store.transientPreview.challenge(for: card) == nil)
    }

    @Test func aDeclineCarriesNoChallengeEvenWithThePreviewOpen() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.pendingCard(id: "el_2"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await client.script(.consentAnswer, .framed(try S.framed("phone", "decline")))
        await store.openTransientPreview(card)
        guard case .open = phase(store, card) else { Issue.record("the preview didn't open"); return }

        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(try await client.sent(.consentAnswer).map(json) == [S.answerParams("phone", "decline")])
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    @Test func aDeclineNeedsNoOpenEvenAfterTheOpenFailed() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.pendingCard(id: "el_2"))
        await client.script(.consentPreviewOpen, .failure)
        await client.script(.consentAnswer, .framed(try S.framed("phone", "decline")))
        await store.openTransientPreview(card)
        #expect(phase(store, card) == .failed(.unavailable))

        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).isEmpty)
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(try await client.sent(.consentAnswer).map(json) == [S.answerParams("phone", "decline")])
    }

    @Test(arguments: ["cut-notice", "mail-sized"])
    func theLargestTextOpensWhole(_ name: String) async throws {
        let text = try S.filedText(name)
        let file = try S.file(name)
        #expect(text.utf8.count == 81_920 && file["text_bytes"] as? Int == 81_920)
        // JSON escaping makes the reply larger than the limit; only the text counts.
        #expect(try #require(file["text_json_bytes"] as? Int) > 81_920)
        if name == "cut-notice" {
            #expect(text.hasPrefix("Showing the first 80 KiB of 210 KiB"))
        } else {
            #expect(text.unicodeScalars.contains { $0.value > 0xFFFF })
            #expect(text.contains("\t") && text.contains("\"") && text.contains("\\"))
        }

        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result(name, "get"))
        await client.script(.consentPreviewOpen, .framed(try S.framed(name, "preview_open")))
        await client.script(.consentAnswer, .framed(try S.framed(name, "approve")))
        await store.openTransientPreview(card)
        #expect(phase(store, card) == .open(TransientPreviewText(label: "Draft", text: text)))
        try await approve(store, card)
        #expect(try await client.sent(.consentPreviewOpen).map(json) == [S.params(name, "preview_open")])
        #expect(try await client.sent(.consentAnswer).map(json) == [S.answerParams(name, "approve")])
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    // MARK: Checking the open

    /// An open reply that doesn't match the card is a failed open: approve
    /// stays off, decline stays on.
    @Test(arguments: ["another label", "a byte more", "a byte less", "an uppercase challenge", "a short challenge", "no challenge"])
    func aMismatchedOpenFails(_ name: String) async throws {
        var reply = try S.result("phone", "preview_open")
        let text = try #require(reply["text"] as? String)
        let challenge = try #require(reply["challenge"] as? String)
        switch name {
        case "another label": reply["label"] = "Draft "
        case "a byte more": reply["text"] = text + " "
        case "a byte less": reply["text"] = String(text.dropLast())
        case "an uppercase challenge": reply["challenge"] = challenge.uppercased()
        case "a short challenge": reply["challenge"] = String(challenge.dropLast())
        default: reply["challenge"] = nil
        }
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        await client.script(.consentPreviewOpen, .framed(try JSONSerialization.data(withJSONObject: ["result": reply])))
        await store.openTransientPreview(card)
        #expect(phase(store, card) == .failed(.mismatched), "\(name)")
        #expect(store.transientPreview.challenge(for: card) == nil, "\(name)")
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).isEmpty, "\(name)")
    }

    @Test func aLabelThatOnlyLooksTheSameIsAMismatch() async throws {
        // "Café" with a precomposed é on the card, and with e and a combining
        // accent in the reply: equal as Swift strings, different bytes.
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let text = try S.filedText("phone")
        let card = try await loadCard(store, client, try S.pendingCard {
            $0[ElicitationWireKeys.transientPreview] = ["label": "Caf\u{E9}", "bytes": text.utf8.count]
        })
        var reply = try S.result("phone", "preview_open")
        reply["label"] = "Cafe\u{301}"
        await client.script(.consentPreviewOpen, .framed(try JSONSerialization.data(withJSONObject: ["result": reply])))
        await store.openTransientPreview(card)
        #expect(phase(store, card) == .failed(.mismatched))
    }

    // MARK: Late replies

    @Test(arguments: [true, false])
    func aGoneDeclineDiscardsEvenALateOpen(_ late: Bool) async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, S.pendingCard())
        let gate = SecretTestGate()
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")), gate: late ? gate : nil)
        let open = Task { await store.openTransientPreview(card) }
        if late { await gate.waitUntilEntered() } else { await open.value }
        let wasOpen = store.transientPreview.challenge(for: card) != nil
        let decline = try #require(card.option(id: "deny"))
        await client.script(.consentAnswer, .framed(try S.framedGet(["ok": false, "code": "not_found"])))
        await store.tap(decline, on: card)
        if late { await gate.release(); await open.value }
        #expect(wasOpen != late)
        #expect(store.localState(id: card.id) == .gone)
        #expect(phase(store, card) == nil)
        #expect(store.transientPreview.challenge(for: card) == nil)
        #expect(await client.sent(.consentAnswer).count == 1)
    }

    @Test func anExpiredPreviewCannotOpenOrDecline() async throws {
        let clock = ConfigConsentClock()
        let client = TransientPreviewTestClient()
        let store = ElicitationStore(clients: [client], now: { clock.date }, notifications: NotificationCenter())
        let card = try await loadCard(store, client, S.pendingCard())
        try #require(store.canAnswer(card) && card.expiresAtMs == 70_000)
        let gate = SecretTestGate()
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")), gate: gate)
        let open = Task { await store.openTransientPreview(card) }
        await gate.waitUntilEntered()
        clock.date = Date(timeIntervalSince1970: 70)
        await gate.release()
        await open.value
        #expect(phase(store, card) == nil)
        #expect(!store.canAnswer(card))
        await store.openTransientPreview(card)
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(await client.sent(.consentPreviewOpen).count == 1)
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    @Test func aFailedDetailReadRetiresTheDisplayedChallenge() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, S.pendingCard())
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await store.openTransientPreview(card)
        try #require(store.transientPreview.challenge(for: card) != nil)
        await client.script(.consentGet, .failure)
        _ = await store.openRecord(id: card.id)
        #expect(phase(store, card) == nil)
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    @Test func aQueuedDeclineCannotFollowAChangedCard() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, S.pendingCard())
        let change = try S.pendingCard { $0["prompt"] = "Different question" }
        await client.script(.consentGet, .framed(try S.framedGet(change)))
        await client.beforeWrite { _ = await store.loadRecord(id: card.id) }
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(await client.dispatchChecks == 1)
        #expect(store.record(id: card.id)?.prompt == "Different question")
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    @Test func aPreviewCannotAlsoCarryAnOrdinaryPreview() throws {
        let card = try S.pendingCard { $0["preview"] = ["label": "Other", "text": "Not the opened text"] }
        #expect(throws: ElicitationDecodeError.self) { _ = try ElicitationRecord(wire: card) }
    }

    @Test func aRefusalCannotRemoveThePreviewRequirement() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, S.pendingCard())
        let changed = try S.pendingCard { $0["transientPreview"] = nil }
        let refusal: [String: Any] = ["ok": false, "code": "elicitation_card_changed", "elicitation": changed]
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await store.openTransientPreview(card)
        await client.script(.consentAnswer, .framed(try S.framedGet(refusal)))
        await client.always(.consentGet, .framed(try S.framedGet(changed)))
        try await approve(store, card)
        _ = await store.loadRecord(id: card.id)
        let held = try #require(store.record(id: card.id))
        #expect(held.transientPreview != nil)
        try await approve(store, held)
        #expect(await client.sent(.consentAnswer).count == 1)
    }

    @Test func aReplyAfterTheCardClosedIsIgnored() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        let gate = SecretTestGate()
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")), gate: gate)
        let open = Task { await store.openTransientPreview(card) }
        await gate.waitUntilEntered()
        #expect(phase(store, card) == .opening)
        store.closeTransientPreview(card)
        await gate.release()
        await open.value
        #expect(phase(store, card) == nil)
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    @Test func aReplyAfterTheAppWentToTheBackgroundIsIgnored() async throws {
        let notifications = NotificationCenter()
        let client = TransientPreviewTestClient()
        let store = makeStore(client, notifications: notifications)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        let gate = SecretTestGate()
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")), gate: gate)
        let open = Task { await store.openTransientPreview(card) }
        await gate.waitUntilEntered()
        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(await WatchTestSupport.eventually { phase(store, card) == nil })
        await gate.release()
        await open.value
        #expect(phase(store, card) == nil)
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    @Test func goingToTheBackgroundDropsAnOpenPreview() async throws {
        let notifications = NotificationCenter()
        let client = TransientPreviewTestClient()
        let store = makeStore(client, notifications: notifications)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await store.openTransientPreview(card)
        guard case .open = phase(store, card) else { Issue.record("the preview didn't open"); return }
        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(await WatchTestSupport.eventually { phase(store, card) == nil })
        #expect(store.transientPreview.challenge(for: card) == nil)
    }

    @Test func aLostConnectionDropsAnOpenPreview() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await store.openTransientPreview(card)
        guard case .open = phase(store, card) else { Issue.record("the preview didn't open"); return }
        await client.always(.consentListPending, .failure)
        let poll = Task { await store.refresh() }
        #expect(await WatchTestSupport.eventually { phase(store, card) == nil })
        poll.cancel()
    }

    @Test func aReadOfTheSameCardDuringTheOpenLetsTheReplyThrough() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        let gate = SecretTestGate()
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")), gate: gate)
        let open = Task { await store.openTransientPreview(card) }
        await gate.waitUntilEntered()
        #expect(await store.loadRecord(id: card.id) == card)
        await gate.release()
        await open.value
        #expect(phase(store, card) == .open(TransientPreviewText(label: "Draft", text: try S.filedText("phone"))))
    }

    @Test func aRefreshWithDifferentLabelBytesInvalidatesTheOpenPreview() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let bytes = try S.filedText("phone").utf8.count
        func read(_ label: String) async throws -> ElicitationRecord {
            try await loadCard(store, client, try S.pendingCard {
                $0[ElicitationWireKeys.transientPreview] = ["label": label, "bytes": bytes]
            })
        }
        let label = "Caf\u{E9}"
        let card = try await read(label)
        var reply = try S.result("phone", "preview_open")
        reply["label"] = label
        await client.script(.consentPreviewOpen, .framed(try JSONSerialization.data(withJSONObject: ["result": reply])))
        await store.openTransientPreview(card)
        try #require(store.transientPreview.openedToken(for: card) != nil)
        let replacement = try await read("Cafe\u{301}")
        #expect(replacement.id == card.id && !replacement.hasSameTerms(as: card))
        #expect(phase(store, card) == nil)
        #expect(store.transientPreview.challenge(for: replacement) == nil)
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    @Test func aReadThatChangesTheMarkerDuringTheOpenDropsTheReply() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        let gate = SecretTestGate()
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")), gate: gate)
        let open = Task { await store.openTransientPreview(card) }
        await gate.waitUntilEntered()
        let changed = try await loadCard(store, client, try S.pendingCard {
            $0[ElicitationWireKeys.transientPreview] = ["label": "Draft", "bytes": 120]
        })
        #expect(changed.id == card.id && changed.transientPreview?.bytes == 120)
        await gate.release()
        await open.value
        #expect(phase(store, card) == nil)
        #expect(store.transientPreview.challenge(for: changed) == nil)
        try await approve(store, changed)
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    @Test func openingAnotherCardIgnoresTheFirstCardsReply() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let first = try await loadCard(store, client, try S.result("phone", "get"))
        let second = try await loadCard(store, client, try S.pendingCard(id: "el_2"))
        let gate = SecretTestGate()
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")), gate: gate)
        await client.script(.consentPreviewOpen, .framed(try S.framed("two-devices", "phone_reopen")))
        let open = Task { await store.openTransientPreview(first) }
        await gate.waitUntilEntered()
        await store.openTransientPreview(second)
        await gate.release()
        await open.value
        #expect(phase(store, first) == nil)
        guard case .open = phase(store, second) else { Issue.record("the second card's preview didn't open"); return }
        #expect(store.transientPreview.challenge(for: first) == nil)
    }

    // MARK: Refusals

    /// Every refusal a device route receives in the samples, and what the
    /// phone reads it as. `nil` is a refusal that isn't about the preview.
    static let deviceRefusals: [String: TransientPreviewRefusal?] = [
        "approve-refusals/without_challenge": .previewRequired,
        "approve-refusals/another_cards_challenge": .cardChanged,
        "approve-refusals/another_devices_challenge": .cardChanged,
        "approve-refusals/replaced_cards_challenge_on_new_card": .cardChanged,
        "approve-refusals/decline_with_challenge": .invalidAnswer,
        "approve-refusals/approve_after_expiry": .noLongerPending,
        "approve-refusals/open_after_expiry": .noLongerPending,
        "restart/approve_after_restart": .noLongerPending,
        "restart/preview_open_after_restart": .noLongerPending,
        "two-devices/phone_replaced_challenge": .cardChanged,
        "two-devices/second_phone_with_phones_challenge": .cardChanged,
        "settled-reads/preview_open_after_settlement": .noLongerPending,
        "settled-reads/different_choice": .noLongerPending,
        "old-reader/answer": .featureRequired,
        "old-reader/preview_open": .featureRequired,
        "old-reader/get": nil,
    ]

    @Test func everyRefusalInTheSamplesIsReadByItsCode() throws {
        var seen = Set<String>()
        for name in Self.sampleFiles {
            for (stepName, value) in try S.file(name) {
                guard let step = value as? [String: Any], let reply = step["reply"] as? [String: Any],
                      let route = step["route"] as? String else { continue }
                let key = "\(name)/\(stepName)"
                let method = try #require(step["method"] as? String)
                let code = (reply["error"] as? [String: Any])?["code"] as? String
                    ?? (reply["result"] as? [String: Any])?[ElicitationWireKeys.replyCode] as? String
                if reply["error"] != nil {
                    // The production decoder surfaces the code as a value.
                    let decoded = #expect(throws: (any Error).self, "\(key)") {
                        try FedManagementClient.decodeReply(body: S.framed(name, stepName), method: method)
                    }
                    #expect(decoded?.managementCode == code, "\(key)")
                }
                guard let code else { continue }
                guard S.deviceRoutes.contains(route) else {
                    // Filing refusals go to the filer, never to a device.
                    #expect(TransientPreviewRefusal(code: code) == nil, "\(key)")
                    continue
                }
                let expected = try #require(Self.deviceRefusals[key], "\(key) refuses \(code) and isn't listed")
                #expect(TransientPreviewRefusal(code: code) == expected, "\(key)")
                seen.insert(key)
            }
        }
        #expect(seen == Set(Self.deviceRefusals.keys))
    }

    @Test func answerRepliesReadAsOutcomes() throws {
        func outcome(_ name: String, _ step: String) throws -> ElicitationAnswerOutcome {
            try ElicitationReplyParser.answerOutcome(from: S.result(name, step))
        }
        let marker = TransientPreviewMarker(label: "Draft", bytes: try S.filedText("phone").utf8.count)
        // A refused approve leaves the card pending, still carrying its marker.
        guard case let .cardRefused(.previewRequired, card, _) = try outcome("approve-refusals", "without_challenge") else {
            Issue.record("without_challenge"); return
        }
        #expect(card.isPending && card.transientPreview == marker)
        for (name, step) in [("approve-refusals", "another_cards_challenge"), ("approve-refusals", "another_devices_challenge"),
                             ("two-devices", "phone_replaced_challenge"), ("two-devices", "second_phone_with_phones_challenge")] {
            guard case let .cardRefused(.changed, card, _) = try outcome(name, step) else { Issue.record("\(name)/\(step)"); continue }
            #expect(card.isPending && card.transientPreview == marker, "\(name)/\(step)")
        }
        for (name, step, state) in [("approve-refusals", "approve_after_expiry", ElicitationWireKeys.stateExpired),
                                    ("restart", "approve_after_restart", ElicitationWireKeys.stateWithdrawn),
                                    ("settled-reads", "different_choice", ElicitationWireKeys.stateAnswered)] {
            guard case let .conflict(card) = try outcome(name, step) else { Issue.record("\(name)/\(step)"); continue }
            #expect(card.state == state && card.transientPreview == nil, "\(name)/\(step)")
        }
        // A repeat after settlement returns the settled record.
        for (name, step) in [("settled-reads", "lost_reply_repeat"), ("two-devices", "phone_repeat_after_settlement"),
                             ("approve-refusals", "approve_after_same_text_refile")] {
            #expect(try S.result(name, step)[ElicitationWireKeys.replyAlreadyAnswered] as? Bool != nil)
            guard case let .settled(card) = try outcome(name, step) else { Issue.record("\(name)/\(step)"); continue }
            #expect(card.answeredChoiceID == "create_once" && card.transientPreview == nil, "\(name)/\(step)")
        }
    }

    @Test func everyOpenReplyMatchesItsCardsMarker() throws {
        for name in ["phone", "paired-desktop", "local-desktop", "cut-notice", "mail-sized"] {
            let marker = try #require(try ElicitationRecord(wire: S.result(name, "get")).transientPreview)
            let reply = try TransientPreviewOpenReply(wire: S.result(name, "preview_open"))
            #expect(marker.matches(label: reply.content.label, text: reply.content.text), "\(name)")
            #expect(try reply.content.text == S.filedText(name), "\(name)")
        }
        for (name, step) in [("approve-refusals", "open_a"), ("approve-refusals", "open_b"), ("two-devices", "phone_open"),
                             ("two-devices", "phone_reopen"), ("restart", "preview_open"), ("settled-reads", "preview_open")] {
            #expect(TransientPreviewOpenReply.isChallenge(try #require(S.result(name, step)["challenge"] as? String)))
        }
    }

    /// Two devices: the phone's open is replaced by its own second open, so
    /// the first challenge is refused; the second, after a fresh open, settles.
    @Test func aReplacedChallengeIsRefusedAndAFreshOpenApproves() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("two-devices", "phone_open")))
        await client.script(.consentAnswer, .framed(try S.framed("two-devices", "phone_replaced_challenge")))
        await store.openTransientPreview(card)
        try await approve(store, card)
        #expect(try await client.sent(.consentAnswer).map(json) == [S.answerParams("two-devices", "phone_replaced_challenge")])
        #expect(phase(store, card) == .failed(.refused(.cardChanged)))
        #expect(store.localState(id: card.id) == .none)
        #expect(store.failure?.cardKey == card.id)

        // The refused challenge is never sent again.
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).count == 1)

        await client.script(.consentPreviewOpen, .framed(try S.framed("two-devices", "phone_reopen")))
        await client.script(.consentAnswer, .framed(try S.framed("two-devices", "phone_repeat_after_settlement")))
        // The card as the refusal returned it, still pending.
        let current = try #require(store.record(id: card.id))
        #expect(current.hasSameTerms(as: card))
        await store.openTransientPreview(current)
        try await approve(store, current)
        let sent = try await client.sent(.consentAnswer).map(json)
        let expected = try S.answerParams("two-devices", "phone_repeat_after_settlement")
        #expect(sent.count == 2 && sent.last == expected)
        #expect(store.localState(id: card.id) == .answeredHere)
    }

    /// Refusals the phone can receive for an approve it sent with a
    /// challenge: each records nothing, drops the preview and asks for a
    /// fresh open, whether it comes as a refused card or an error.
    @Test(arguments: [
        ("approve-refusals", "without_challenge", TransientPreviewRefusal.previewRequired),
        ("approve-refusals", "another_devices_challenge", .cardChanged),
        ("approve-refusals", "decline_with_challenge", .invalidAnswer),
        ("old-reader", "answer", .featureRequired),
    ])
    func aRefusedApproveNeedsAFreshOpen(_ name: String, _ step: String, _ refusal: TransientPreviewRefusal) async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await client.script(.consentAnswer, .framed(try S.framed(name, step)))
        await store.openTransientPreview(card)
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).count == 1)
        #expect(phase(store, card) == .failed(.refused(refusal)), "\(name)/\(step)")
        #expect(store.transientPreview.challenge(for: card) == nil)
        #expect(store.localState(id: card.id) == .none)
        #expect(store.record(id: card.id)?.isPending == true)
    }

    @Test func afterARestartTheApproveIsNoLongerPending() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        await client.script(.consentPreviewOpen, .framed(try S.framed("restart", "preview_open")))
        await client.script(.consentAnswer, .framed(try S.framed("restart", "approve_after_restart")))
        await store.openTransientPreview(card)
        try await approve(store, card)
        #expect(try await client.sent(.consentAnswer).map(json) == [S.answerParams("restart", "approve_after_restart")])
        #expect(store.localState(id: card.id) == .alreadySettled)
        #expect(store.record(id: card.id)?.state == ElicitationWireKeys.stateWithdrawn)
        #expect(phase(store, card) == .failed(.refused(.noLongerPending)))
    }

    @Test(arguments: [("restart", "preview_open_after_restart", "get_after_restart"),
                      ("settled-reads", "preview_open_after_settlement", "get")])
    func anOpenOfASettledCardIsNoLongerPending(_ name: String, _ open: String, _ get: String) async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        await client.script(.consentPreviewOpen, .framed(try S.framed(name, open)))
        await client.always(.consentGet, .framed(try S.framed(name, get)))
        await store.openTransientPreview(card)
        #expect(try await client.sent(.consentPreviewOpen).map(json) == [S.params(name, open)])
        // The card is read again and shows how it ended.
        #expect(store.record(id: card.id)?.isPending == false)
        #expect(phase(store, card) == .failed(.refused(.noLongerPending)))
        try await approve(store, card)
        #expect(await client.sent(.consentAnswer).isEmpty)
    }

    // MARK: Lost answers

    /// Simulate an inconsistent receipt. Approval choices are immutable for
    /// one card, but an ID alone must not turn a decline into an approval here.
    @Test(arguments: ["immediate", "retained", "reread"], ["effect", "label", "prompt", "target", "other option", "unchanged"])
    func aPreviewDeclineCanOnlyConfirmTheChoiceReviewed(_ route: String, _ change: String) async throws {
        typealias Object = [String: Any]
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let walk = try #require(Self.onceRecording("phone")["new_reader"] as? [String: Object])
        let get = try #require(walk["get"]?["reply"] as? Object)
        let card = try await loadCard(store, client, #require(get["result"] as? Object))
        let step = try #require(Self.onceRecording("decline")["decline"] as? Object)
        let reply = try #require(step["reply"] as? Object)
        var result = try #require(reply["result"] as? Object)
        var returned = try #require(result["elicitation"] as? Object)
        var choices = try #require(returned["options"] as? [Object])
        let index = try #require(choices.firstIndex { $0["id"] as? String == "deny" })
        if change == "prompt" { returned["prompt"] = "Another request" }
        if change == "target" { returned["target"] = ["kind": "other", "label": "Changed"] }
        if change == "other option" { choices[0]["label"] = "Another approval" }
        if change == "effect" { choices[index]["effect"] = "grant" }
        if change == "label" { choices[index]["label"] = "Different choice" }
        returned["options"] = choices
        result["elicitation"] = returned
        let settled = try ElicitationRecord(wire: returned)
        try #require(settled.answeredChoiceID == "deny" && !settled.isPending)
        await client.always(.consentGet, .framed(try S.framedGet(returned)))
        if route == "immediate" {
            await client.script(.consentAnswer, .framed(try S.framedGet(result)))
        } else {
            await client.script(.consentAnswer, .lost(effect: "decline-once"))
            let data = try JSONSerialization.data(withJSONObject: result)
            await client.settle(route == "retained" ? .reply(data) : .indeterminate)
        }
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(store.localState(id: card.id) == (change == "unchanged" ? .answeredHere : .alreadySettled))
        #expect(await client.settledLookups == (route == "immediate" ? 0 : 1))
        #expect(await client.sent(.consentPreviewOpen).isEmpty)
        let params = try #require(step["params"] as? [String: Any])
        #expect(try await client.sent(.consentAnswer).map(json) == [ConsentFixture.answerParams(params) as NSDictionary])
    }

    @Test(arguments: [true, false])
    func aLateReceiptCannotReplaceAnObservedDecline(_ retained: Bool) async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, S.pendingCard())
        let option = try #require(card.option(id: "create_once"))
        var declined = try S.result("settled-reads", "get")
        declined["answeredChoiceId"] = "deny"
        await client.script(.consentPreviewOpen, .framed(try S.framed("phone", "preview_open")))
        await store.openTransientPreview(card)
        try #require(store.transientPreview.challenge(for: card) != nil)
        let gate = SecretTestGate()
        if retained {
            await client.script(.consentAnswer, .lost(effect: "effect"), gate: gate)
            await client.settle(.reply(try JSONSerialization.data(withJSONObject: S.result("phone", "approve"))))
        } else {
            await client.script(.consentAnswer, .framed(try S.framed("phone", "approve")), gate: gate)
        }
        await client.always(.consentGet, .framed(try S.framedGet(declined)))
        let attempt = Task {
            await store.tap(option, on: card)
            await store.tap(option, on: card)
        }
        await gate.waitUntilEntered()
        _ = await store.loadRecord(id: card.id)
        let observed = store.record(id: card.id)?.answeredChoiceID
        await gate.release()
        await attempt.value
        #expect(observed == "deny")
        #expect(store.record(id: card.id)?.answeredChoiceID == "deny")
        #expect(store.localState(id: card.id) == .alreadySettled)
        #expect(await client.sent(.consentAnswer).count == 1)
        #expect(await client.settledLookups == (retained ? 1 : 0))
    }

    @Test func aLostApproveIsSettledByReadingTheCardWithoutSendingItAgain() async throws {
        let client = TransientPreviewTestClient()
        let store = makeStore(client)
        let card = try await loadCard(store, client, try S.result("phone", "get"))
        let challenge = try #require(S.result("settled-reads", "preview_open")["challenge"] as? String)
        let text = try S.filedText("settled-reads")
        await client.script(.consentPreviewOpen, .framed(try S.framed("settled-reads", "preview_open")))
        await client.script(.consentAnswer, .lost(effect: "effect-approve"))
        await store.openTransientPreview(card)

        // The reply is lost, the transport can't say yet what became of it,
        // and the card can't be read: the answer stays awaited.
        await client.settle(.timedOut)
        await client.always(.consentGet, .failure)
        try await approve(store, card)
        #expect(try await client.sent(.consentAnswer).map(json) == [S.answerParams("settled-reads", "approve")])
        #expect(store.localState(id: card.id) == .settling)

        // What is kept to settle the lost answer holds the card and the
        // choice, never the text or the challenge.
        let kept = try #require(Mirror(reflecting: store).children.first { $0.label?.contains("awaitedAnswers") == true }?.value)
        var dumped = ""
        dump(kept, to: &dumped)
        #expect(dumped.contains("el_1") && dumped.contains("create_once"))
        #expect(!dumped.contains(challenge))
        #expect(!dumped.contains(text) && !dumped.contains("Le Caf"))
        // The approve used the challenge up.
        #expect(phase(store, card) == nil)

        // Later the transport says the answer may have arrived, and the card
        // reads answered by this choice.
        await client.settle(.indeterminate)
        await client.always(.consentGet, .framed(try S.framed("settled-reads", "get")))
        await store.resolveAwaitedAnswer(id: card.id)
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(await client.sent(.consentAnswer).count == 1)
        #expect(await client.settledLookups == 2)
    }

    @Test func theOpenedTextStaysOutOfDescriptions() throws {
        let reply = try TransientPreviewOpenReply(wire: S.result("phone", "preview_open"))
        for described in [String(describing: reply), String(reflecting: reply),
                          String(describing: reply.content), String(reflecting: reply.content)] {
            #expect(!described.contains("Le Caf") && !described.contains(reply.challenge))
        }
        var dumped = ""
        dump(reply, to: &dumped)
        dump(TransientPreviewSession.Phase.open(reply.content), to: &dumped)
        #expect(!dumped.contains("Le Caf") && !dumped.contains(reply.challenge))
    }
}
