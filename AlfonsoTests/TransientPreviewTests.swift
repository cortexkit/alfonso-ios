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
        var wire = try S.result("phone", "preview_open")
        wire["language"] = "es"
        let phone = try previewPhone(reply: wire)
        #expect(phone.readableText?.paragraphs.map(\.string).joined(separator: "\n") == (try S.filedText("phone")))
    }

    @Test func markersAtTheLimitsAreRead() throws {
        let longest = String(repeating: "é", count: 120)
        for (label, bytes) in [(longest, 81_920), ("D", 1)] {
            let card = try S.pendingCard { $0[ElicitationWireKeys.transientPreview] = ["label": label, "bytes": bytes] }
            #expect(try ElicitationRecord(wire: card).transientPreview == TransientPreviewMarker(label: label, bytes: bytes))
        }
    }

    // MARK: Open and answer, on the phone's route

    // MARK: Checking the open

    /// An open reply that doesn't match the card is a failed open: approve
    /// stays off, decline stays on.
    @Test(arguments: ["another label", "a byte more", "a byte less", "no challenge"])
    func aMismatchedOpenFails(_ name: String) async throws {
        var reply = try S.result("phone", "preview_open")
        let text = try #require(reply["text"] as? String)
        switch name {
        case "another label": reply["label"] = "Draft "
        case "a byte more": reply["text"] = text + " "
        case "a byte less": reply["text"] = String(text.dropLast())
        default: reply["challenge"] = nil
        }
        let phone = try previewPhone(reply: reply)
        guard case .failed? = phone.page?.text?.is else { Issue.record("Mismatch did not fail: \(name)"); return }
        #expect(phone.readableText == nil)
        try phone.tap("create_once")
        #expect(phone.asked.allSatisfy { if case .answer = $0 { false } else { true } })
    }

    @Test func aLabelThatOnlyLooksTheSameIsAMismatch() async throws {
        // "Café" with a precomposed é on the card, and with e and a combining
        // accent in the reply: equal as Swift strings, different bytes.
        let text = try S.filedText("phone")
        let card = try S.pendingCard {
            $0[ElicitationWireKeys.transientPreview] = ["label": "Caf\u{E9}", "bytes": text.utf8.count]
        }
        var reply = try S.result("phone", "preview_open")
        reply["label"] = "Cafe\u{301}"
        let phone = try previewPhone(card, reply: reply)
        guard case .failed? = phone.page?.text?.is else { Issue.record("The changed label was accepted"); return }
        #expect(phone.readableText == nil)
    }

    private func previewPhone(_ card: [String: Any]? = nil, reply: [String: Any]) throws -> ApprovalPageTests.Phone {
        let bytes = try JSONSerialization.data(withJSONObject: card ?? S.result("phone", "get"))
        let text = try JSONSerialization.data(withJSONObject: reply)
        return try ApprovalPageTests.Phone(bytes, at: 10_000, openText: { _ in .answered(body: text) })
    }

    // MARK: Late replies

    @Test func aLostConnectionRetiresTheDisplayedChallenge() async throws {
        let phone = try previewPhone(reply: S.result("phone", "preview_open"))
        let open = try #require(phone.readableText)
        phone.tell(.textWasRead(number: open.number))
        phone.advance(1_000)
        try #require(phone.page?.options.first { $0.id == "create_once" }?.isReady == true)
        phone.tell(.connectionEnded)
        #expect(phone.readableText?.number != open.number)
        try phone.tap("create_once")
        #expect(phone.asked.allSatisfy { if case .answer = $0 { false } else { true } })
    }

    @Test func aPreviewCannotAlsoCarryAnOrdinaryPreview() throws {
        let card = try S.pendingCard { $0["preview"] = ["label": "Other", "text": "Not the opened text"] }
        #expect(throws: ElicitationDecodeError.self) { _ = try ElicitationRecord(wire: card) }
    }

    @Test func aRefreshWithDifferentLabelBytesInvalidatesTheOpenPreview() async throws {
        let bytes = try S.filedText("phone").utf8.count
        func card(_ label: String) throws -> [String: Any] {
            try S.pendingCard {
                $0[ElicitationWireKeys.transientPreview] = ["label": label, "bytes": bytes]
            }
        }
        let label = "Caf\u{E9}"
        var reply = try S.result("phone", "preview_open")
        reply["label"] = label
        let phone = try previewPhone(card(label), reply: reply)
        let old = try #require(phone.page)
        try #require(phone.readableText != nil)
        let changed = try JSONSerialization.data(withJSONObject: card("Cafe\u{301}"))
        phone.tell(.came(.init(computer: "studio", card: changed, age: phone.age)))
        #expect(phone.page?.id == old.id && phone.page?.version != old.version)
        #expect(phone.readableText == nil)
        phone.tellObsolete(.tap(.init(version: old.version, choices: old.choices, option: "create_once")))
        #expect(phone.asked.allSatisfy { if case .answer = $0 { false } else { true } })
    }

    @Test func aReadThatChangesTheMarkerDuringTheOpenDropsTheReply() async throws {
        let body = try JSONSerialization.data(withJSONObject: S.result("phone", "get"))
        let phone = try ApprovalPageTests.Phone(body, at: 10_000, openText: { _ in nil })
        guard case let .openText(number, _)? = phone.asked.last else { Issue.record("No opening read"); return }
        let changed = try S.pendingCard {
            $0[ElicitationWireKeys.transientPreview] = ["label": "Draft", "bytes": 120]
        }
        phone.tell(.came(.init(computer: "studio", card: try JSONSerialization.data(withJSONObject: changed), age: phone.age)))
        let old = try JSONSerialization.data(withJSONObject: S.result("phone", "preview_open"))
        phone.tellObsolete(.textCame(number: number, end: .answered(body: old)))
        #expect(phone.readableText == nil)
        try phone.tap("create_once")
        #expect(phone.asked.allSatisfy { if case .answer = $0 { false } else { true } })
    }

    // MARK: Refusals

    @Test func everyRefusalInTheSamplesIsReadByItsCode() throws {
        var refused = 0
        for name in Self.sampleFiles {
            for (stepName, value) in try S.file(name) {
                guard let step = value as? [String: Any], let reply = step["reply"] as? [String: Any],
                      step["route"] as? String != nil else { continue }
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
                    refused += 1
                }
            }
        }
        #expect(refused > 0)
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
            let phone = try previewPhone(S.result(name, "get"), reply: S.result(name, "preview_open"))
            let text = try #require(phone.readableText, "\(name)")
            #expect(try text.paragraphs.map(\.string).joined(separator: "\n") == S.filedText(name), "\(name)")
        }
        for (name, step) in [("approve-refusals", "open_a"), ("approve-refusals", "open_b"), ("two-devices", "phone_open"),
                             ("two-devices", "phone_reopen"), ("restart", "preview_open"), ("settled-reads", "preview_open")] {
            let challenge = try #require(S.result(name, step)["challenge"] as? String)
            #expect(challenge.utf8.count == 64 && challenge.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) })
        }
    }

    // MARK: Lost answers

    /// A decline from this phone stays attributed even if the answer has to be read again.
    @Test(arguments: ["immediate", "retained", "reread"])
    func aRecordedPreviewDeclineIsAttributedOnEveryRoute(_ route: String) async throws {
        typealias Object = [String: Any]
        let client = TransientPreviewTestClient()
        let walk = try #require(Self.onceRecording("phone")["new_reader"] as? [String: Object])
        let get = try #require(walk["get"]?["reply"] as? Object)
        let body = try JSONSerialization.data(withJSONObject: #require(get["result"] as? Object))
        let step = try #require(Self.onceRecording("decline")["decline"] as? Object)
        let reply = try #require(step["reply"] as? Object)
        let result = try #require(reply["result"] as? Object)
        let returned = try #require(result["elicitation"] as? Object)
        let device = try #require(returned["answeredDevice"] as? String)
        let phone = try ApprovalPageTests.Phone(body, at: 10_000, ownDevice: device)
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
        phone.advance(1_000)
        try phone.tap("deny")
        let (number, call) = try answer(on: phone)
        let resultOfCall = await calls(to: client, phone: phone).answer(call, mayLeave: { true })
        phone.tell(.answered(number: number, end: resultOfCall))
        guard case let .settled(receipt)? = phone.page?.state, case .declined = receipt.how else {
            Issue.record("No settled decline")
            return
        }
        #expect(receipt.by == .thisPhone)
        #expect(await client.settledLookups == (route == "immediate" ? 0 : 1))
        #expect(phone.asked.filter { if case .openText = $0 { true } else { false } }.count == 1)
        let params = try #require(step["params"] as? [String: Any])
        try await expectOneAnswer(to: client, params: params as NSDictionary)
    }

    private func answer(on phone: ApprovalPageTests.Phone) throws -> (UInt64, ApprovalPageTests.Rules.Call) {
        let answers: [(UInt64, ApprovalPageTests.Rules.Call)] = phone.asked.compactMap {
            if case let .answer(number, call, _, _, _) = $0 { return (number, call) }
            return nil
        }
        try #require(answers.count == 1)
        return try #require(answers.first)
    }

    private func calls(to client: TransientPreviewTestClient, phone: ApprovalPageTests.Phone) -> ApprovalCalls {
        let now = phone.now
        return ApprovalCalls(client: { _ in client }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
    }

    private func expectOneAnswer(to client: TransientPreviewTestClient, params: NSDictionary) async throws {
        let sent = await client.sent(.consentAnswer)
        try #require(sent.count == 1)
        let key = ElicitationWireKeys.paramClientFeatures
        let payload = try #require(sent.first)
        let actual = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let expected = try #require(params as? [String: Any])
        #expect(actual.filter { $0.key != key } as NSDictionary == expected.filter { $0.key != key } as NSDictionary)
        #expect((actual[key] as? [String])?.contains(ElicitationWireKeys.featureTransientPreview) == true)
    }

    @Test func aLostApproveIsSettledByReadingTheCardWithoutSendingItAgain() async throws {
        let client = TransientPreviewTestClient()
        let phone = try previewPhone(reply: S.result("settled-reads", "preview_open"))
        let preview = try #require(phone.readableText)
        phone.tell(.textWasRead(number: preview.number))
        phone.respondsToReadActions = false
        await client.script(.consentAnswer, .lost(effect: "effect-approve"))

        // The reply is lost, the transport can't say yet what became of it,
        // and the card can't be read: the answer stays awaited.
        await client.settle(.timedOut)
        await client.always(.consentGet, .failure)
        try phone.press("create_once")
        let (number, call) = try answer(on: phone)
        let end = await calls(to: client, phone: phone).answer(call, mayLeave: { true })
        phone.tell(.answered(number: number, end: end))
        try await expectOneAnswer(to: client, params: S.answerParams("settled-reads", "approve"))
        guard case .unsure? = phone.page?.state else { Issue.record("The page did not keep the unanswered outcome"); return }

        // Later the transport says the answer may have arrived, and the card
        // reads answered by this choice.
        let settled = try JSONSerialization.data(withJSONObject: S.result("settled-reads", "get"))
        phone.tell(.came(.init(computer: "studio", card: settled, age: phone.age)))
        guard case let .settled(receipt)? = phone.page?.state, case .allowed = receipt.how else {
            Issue.record("The recorded approval did not settle the page")
            return
        }
        #expect(phone.readableText == nil)
        #expect(await client.sent(.consentAnswer).count == 1)
        #expect(await client.settledLookups == 1)
    }

    @Test func theOpenedTextStaysOutOfDescriptions() throws {
        let reply = try S.result("phone", "preview_open")
        let phone = try previewPhone(reply: reply)
        let text = try #require(phone.readableText), challenge = try #require(reply["challenge"] as? String)
        try #require(text.paragraphs.map(\.string).joined().contains("Le Caf"))
        for described in [String(describing: text), String(reflecting: text)] {
            #expect(!described.contains("Le Caf") && !described.contains(challenge))
        }
        var dumped = ""
        dump(text, to: &dumped)
        #expect(!dumped.contains("Le Caf") && !dumped.contains(challenge))
    }
}
