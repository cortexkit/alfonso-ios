import CryptoKit
import Foundation
import SubcFed
import Testing
import SwiftUI
import UIKit
@testable import Alfonso

private enum ConsentPhoneCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-phone-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

/// Decodes the served `{result: …}` envelope bytes through the same reply path
/// production uses, rather than bypassing it with a hand-built record.
private actor PhoneConsentClient: ManagementClient {
    enum Reply: Sendable {
        case bytes(Data)
        case refusal(String)
        case disconnected
        case timedOut
    }
    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }
    private var replies: [String: [Reply]] = [:]
    private var ungranted = Set<String>()
    private(set) var calls: [Call] = []

    func enqueue(_ operation: FedOperation, _ reply: Reply) {
        replies[operation.rawValue, default: []].append(reply)
    }
    func deny(_ operation: FedOperation) { ungranted.insert(operation.rawValue) }
    func isOperationAvailable(_ method: String) async -> Bool { !ungranted.contains(method) }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        let reply: Reply
        if replies[method]?.isEmpty == false {
            reply = replies[method]!.removeFirst()
        } else {
            reply = .refusal("unscripted")
        }
        switch reply {
        case let .bytes(data): return try FedManagementClient.decodeReply(body: data, method: method)
        case let .refusal(code): throw FedFailure.moduleError(code: code, message: "arbitrary wording")
        case .disconnected: throw URLError(.networkConnectionLost)
        case .timedOut: throw URLError(.timedOut)
        }
    }
}

private func envelope(_ value: Any) -> PhoneConsentClient.Reply {
    .bytes(ConsentFixture.data(["result": value]))
}
private func consentPage(_ ids: [String], revision: String,
                         continuation: [String: Any]? = nil) -> PhoneConsentClient.Reply {
    var object: [String: Any] = ["records": ids.map { ConsentFixture.record(id: $0) }, "revision": revision]
    if let continuation { object["continuation"] = continuation }
    return envelope(object)
}

/// The consent module's `consent-card-text-v1` test data: a flow install card
/// and a package card, each carrying its code and a trial run in words. Held
/// byte-exact from the producer's tag, so a change on its side shows up here.
private enum ConsentCardTextCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-card-text-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
}

private enum ConsentNoAnswerCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-card-no-answer-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
}

/// Cingulate 0.40.0 lets the asking module say what happens if nobody
/// answers. Its served sample is a decision card whose default (Keep disabled)
/// is not what silence does, so the card shows the module's sentence instead.
struct ConsentNoAnswerVectorTests {
    @Test func noAnswerVectorsMatchPinnedManifestAndExactCoverage() throws {
        let manifest = try Data(contentsOf: ConsentNoAnswerCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "93e768e93b22223b653d7695d0e7ffed3d429732dd4d0f86949fca2808c5ead7")
        var files = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            files.insert(name)
            let data = try Data(contentsOf: ConsentNoAnswerCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: ConsentNoAnswerCorpus.directory.path))
        #expect(actual == files.union(["SHA256SUMS"]))
    }

    @Test func theModulesNoAnswerSentenceReplacesTheDefaultLine() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, .bytes(try ConsentNoAnswerCorpus.bytes("operator-get-reply")))
        let record = try #require(try await client.elicitation(id: "el_1"))
        let sentence = "The flow stays disabled and keeps checking the grant in the background."
        #expect(record.noAnswer == sentence)
        #expect(record.defaultOption?.label == "Keep disabled", "the default still names the decline")
        #expect(ElicitationCardPresentation.defaultLine(record) == sentence, "shown as served, with nothing added")
    }
}

private enum ConsentAppliesToCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-card-applies-to-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
}

/// Cingulate 0.41.0 lets the asking module mark a card whose Allow changes
/// every computer (`appliesTo: "every_computer"`). With several computers
/// paired, a module's card otherwise names the one computer it came from.
struct ConsentAppliesToVectorTests {
    @Test func appliesToVectorsMatchPinnedManifestAndExactCoverage() throws {
        let manifest = try Data(contentsOf: ConsentAppliesToCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "b115937614e9cc71578efc5a0bbf16b9eefdbd6963560cae50eca3ecce468e7b")
        var files = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            files.insert(name)
            let data = try Data(contentsOf: ConsentAppliesToCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: ConsentAppliesToCorpus.directory.path))
        #expect(actual == files.union(["SHA256SUMS"]))
    }

    @Test func aCardForEveryComputerIsReadAsOne() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, .bytes(try ConsentAppliesToCorpus.bytes("operator-get-reply")))
        let record = try #require(try await client.elicitation(id: "el_1"))
        #expect(record.appliesTo == "every_computer")
        #expect(record.changesEveryComputer)
    }

    /// The sample card names an agent in `subject.headAgentId`, so the phone
    /// titles it with that agent's name. With the subject replaced by a plain
    /// label it is a module's own card, titled "<module> asks", and the
    /// marker keeps the computer's name out of that title.
    @Test func aModulesCardForEveryComputerNamesNoComputer() async throws {
        var reply = try #require(try JSONSerialization.jsonObject(
            with: ConsentAppliesToCorpus.bytes("operator-get-reply")) as? [String: Any])
        var result = try #require(reply["result"] as? [String: Any])
        result["subject"] = ["label": "Plexus"]
        reply["result"] = result
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, .bytes(try JSONSerialization.data(withJSONObject: reply)))
        let record = try #require(try await client.elicitation(id: "el_1"))
        #expect(AskAsker.moduleTitle(for: record, computerNames: ["home-mac", "Test VM"]) == "Service Connections asks")
        result["appliesTo"] = nil
        reply["result"] = result
        let unmarked = PhoneConsentClient()
        await unmarked.enqueue(.consentGet, .bytes(try JSONSerialization.data(withJSONObject: reply)))
        let oneComputer = try #require(try await unmarked.elicitation(id: "el_1"))
        #expect(AskAsker.moduleTitle(for: oneComputer, computerNames: ["home-mac", "Test VM"]) == "Service Connections on home-mac asks")
    }
}

struct ConsentCardTextVectorTests {
    @Test func cardTextVectorsMatchPinnedManifestAndExactCoverage() throws {
        let manifest = try Data(contentsOf: ConsentCardTextCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "d3ef4d87dcec8e1194e788eb651846416e51821782e63ca7c6dedfaa0b67b29f")
        var files = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            files.insert(name)
            let data = try Data(contentsOf: ConsentCardTextCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: ConsentCardTextCorpus.directory.path))
        #expect(actual == files.union(["SHA256SUMS", "README.md"]))
    }

    /// The flow install and package pending lists decode through the real
    /// client with their code and trial run, and each card's facts arrive as
    /// the plain sentences the card shows.
    @Test func flowAndPackageCardsCarryCodeAndAWordedDryRun() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, .bytes(try ConsentCardTextCorpus.bytes("flow-install-list-pending")))
        let flow = try #require(try await client.pendingConsents(ifRevision: nil).page?.records.first)
        #expect(flow.kind == "flow_install")
        #expect(flow.sourceCode?.language == "javascript")
        #expect(flow.sourceCode?.text.hasPrefix("export default flow(") == true)
        let flowRun = try #require(flow.dryRun)
        #expect(flowRun.summary.hasPrefix("In the last 24 h it would have run once"))
        #expect(flowRun.would.count == 2)
        #expect(flowRun.problems.isEmpty)
        #expect(flow.facts.map(\.label) == ["Runs", "Can wake", "Token limit"])
        #expect(ElicitationCardPresentation.sourceTitle(try #require(flow.sourceCode)) == "Source (JavaScript)")

        await client.enqueue(.consentListPending, .bytes(try ConsentCardTextCorpus.bytes("package-list-pending")))
        let package = try #require(try await client.pendingConsents(ifRevision: nil).page?.records.first)
        #expect(package.kind == "package")
        #expect(package.dryRun?.problems == ["The flow's manifest sets no token limit for a wake."])
        #expect(package.dryRun?.would == ["Wake its own agent: 'Nudge: check the open asks'"])
        #expect(package.sourceCode != nil)
    }

    /// A card without the new fields, as every card from an older producer is,
    /// has neither, so the card draws no empty Dry run or Source section.
    @Test func cardsWithoutCodeOrDryRunHaveNeither() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, .bytes(try ConsentPhoneCorpus.bytes("package-list-pending")))
        let record = try #require(try await client.pendingConsents(ifRevision: nil).page?.records.first)
        #expect(record.sourceCode == nil)
        #expect(record.dryRun == nil)
    }
}

/// Test data for flow decisions, held byte-exact from the tag
/// `consent-plain-names-v1` in the consent module's repository (cingulate), which
/// regenerated the `flow-decision-phone-v1` samples with the requester's
/// readable name. The fixture files are the served cards and Basal's
/// requests, copied unchanged, and the tag marks the commit they came from.
/// Basal, the computer's module that runs automated flows, asks the reader
/// to make three decisions about a flow: settle a run whose last call is in
/// doubt, re-enable a disabled flow, or recheck a lost permission. Each card
/// is held as the phone reads it, together with the request Basal sent,
/// which the phone never reads.
///
/// The app has no view of its own for these: each is drawn as an ordinary
/// consent card, and these tests pin how. The action options have the
/// effect `choose`, drawn as plain buttons that take a confirming second tap,
/// never as a grant. The decline is the default and is sent on the first tap.
private enum FlowDecisionPhoneCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/flow-decision-phone-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
}

@MainActor
struct FlowDecisionPhoneVectorTests {
    @Test func decisionVectorsMatchPinnedManifestAndExactCoverage() throws {
        let manifest = try Data(contentsOf: FlowDecisionPhoneCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "fa49ceec82ec26e9ba4e4ac234a07fb147c98577f83d00b3842c7b889cbdf05b")
        var files = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            files.insert(name)
            let data = try Data(contentsOf: FlowDecisionPhoneCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: FlowDecisionPhoneCorpus.directory.path))
        #expect(actual == files.union(["SHA256SUMS"]))
    }

    /// The pending list, decoded by the same client code the app uses, so
    /// each test sees what the app would.
    private func pending() async throws -> [ElicitationRecord] {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, .bytes(try FlowDecisionPhoneCorpus.bytes("list-pending")))
        let page = try #require(try await client.pendingConsents(ifRevision: nil).page)
        #expect(page.unreadable.isEmpty, "a decision card was unreadable on this build")
        return page.records
    }

    private func facts(_ record: ElicitationRecord) -> [String: String] {
        Dictionary(uniqueKeysWithValues: record.facts.map { ($0.label, $0.value) })
    }

    @Test func aReenableDecisionsParagraphUsesBodyTextBelowItsTitle() async throws {
        let client = PhoneConsentClient()
        let bytes = try FlowDecisionPhoneCorpus.bytes("decision-reenable-phone-get")
        await client.enqueue(.consentGet, .bytes(bytes))
        let record = try #require(try await client.elicitation(id: "el_2"))
        let title = try #require(record.title)
        let date = Date(timeIntervalSince1970: 11)
        let output = try TestRenders.folder("flow-decision")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        for style in output == nil ? [UIUserInterfaceStyle.light] : [.light, .dark] {
            await client.enqueue(.consentGet, .bytes(bytes))
            let store = ElicitationStore(clients: [client], now: { date })
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { date })
            window.overrideUserInterfaceStyle = style
            window.rootViewController = page
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            if let output {
                let name = style == .light ? "reenable-light.png" : "reenable-dark.png"
                try UIKitComparison.capture(window).png.write(to: output.appendingPathComponent(name))
            }
            let labels = cardLabels(in: page.view)
            let heading = labels.first { $0.text == title }
            let paragraph = try #require(labels.first { $0.text == record.prompt })
            #expect(heading?.font.pointSize == AskPageFonts.question.pointSize)
            #expect(paragraph.font.pointSize == AskPageFonts.body.pointSize)
            if let heading {
                #expect(heading.convert(heading.bounds, to: window).maxY < paragraph.convert(paragraph.bounds, to: window).minY)
            }
        }
    }

    private func cardLabels(in view: UIView) -> [UILabel] {
        guard !view.isHidden else { return [] }
        return ((view as? UILabel).map { [$0] } ?? []) + view.subviews.flatMap { cardLabels(in: $0) }
    }

    private func shortDecisionCard() async throws -> ElicitationCardView {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, .bytes(try ConsentPhoneCorpus.bytes("flow-decision-get-pending")))
        let record = try #require(try await client.elicitation(id: "el_2"))
        let card = ElicitationCardView(store: ElicitationStore(clients: [client]), record: record)
        card.refreshContent()
        return card
    }

    private func resize(_ card: ElicitationCardView, to width: CGFloat) {
        let height = card.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        card.frame = CGRect(x: 0, y: 0, width: width, height: height)
        card.setNeedsLayout()
        card.layoutIfNeeded()
        #expect(card.contentSize.height == height)
    }

    @Test func aShortDecisionQuestionStaysInHeadlineStyle() async throws {
        let card = try await shortDecisionCard()
        resize(card, to: 402)
        let labels = cardLabels(in: card)
        let question = try #require(labels.first { $0.text == "Send this summary to the inbox?" })
        #expect(question.font.fontName == AskPageFonts.question.fontName)
        #expect(question.font.pointSize == AskPageFonts.question.pointSize)
        #expect(!labels.contains { $0.text == "Choose a summary destination" })
    }

    @Test func twoWrappedLinesAtTheLargestTextSizeStillCountAsAHeadline() async throws {
        let card = try await shortDecisionCard()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 640, height: 874)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = ApprovalCardTestHost(card)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded()
        try #require(card.traitCollection.preferredContentSizeCategory == .accessibilityExtraExtraExtraLarge)
        let title = try #require(card.record.title)
        resize(card, to: 640)
        let wideLabels = cardLabels(in: card)
        let question = try #require(wideLabels.first { $0.text == card.record.prompt })
        #expect(question.font.pointSize > AskPageFonts.question.pointSize)
        #expect(abs(question.bounds.height - 2 * question.font.lineHeight) <= 1)
        #expect(!wideLabels.contains { $0.text == title })

        // A narrower layout of the very same card needs more than two headline lines.
        resize(card, to: 320)
        let narrowLabels = cardLabels(in: card)
        let headline = try #require(narrowLabels.first { $0.text == title })
        let paragraph = try #require(narrowLabels.first { $0.text == card.record.prompt })
        #expect(headline.font.fontName == question.font.fontName)
        #expect(headline.font.pointSize == question.font.pointSize)
        #expect(paragraph.font.pointSize < headline.font.pointSize)
    }

    @Test func anExplicitLineBreakUsesTheTitleEvenWhenBothLinesFit() throws {
        var wire = try FlowCardStructureSamples.object()
        wire["prompt"] = "Send it?\u{2028}Send it now?"
        let record = try ElicitationRecord(wire: wire)
        #expect(record.hasStructuredSections)
        let card = ElicitationCardView(store: ElicitationStore(clients: [PhoneConsentClient()]), record: record)
        card.refreshContent()
        resize(card, to: 402)
        let labels = cardLabels(in: card)
        let title = try #require(record.title)
        #expect(labels.first { $0.text == title }?.font.pointSize == AskPageFonts.question.pointSize)
        #expect(labels.first { $0.text == record.prompt }?.font.pointSize == AskPageFonts.body.pointSize)

        wire.removeValue(forKey: "title")
        let untitled = try ElicitationRecord(wire: wire)
        card.update(untitled)
        resize(card, to: 402)
        #expect(cardLabels(in: card).first { $0.text == untitled.prompt }?.font.pointSize == AskPageFonts.question.pointSize)
    }

    @Test func everyDecisionIsAPendingCardThatBelongsToNoAgent() async throws {
        let records = try await pending()
        #expect(records.map(\.elicitationID) == ["el_1", "el_2", "el_3"])
        for record in records {
            #expect(record.kind == "flow_decision")
            #expect(record.isPending)
            #expect(record.subject == .init(agentID: nil, headAgentID: nil, label: "operator decision"))
            #expect(record.execution == nil, "a decision never claims it ran")
        }
        #expect(AgentPagePresentation.unplaced(rows: [], asks: [], consents: records).consents.map(\.elicitationID)
            == ["el_1", "el_2", "el_3"], "an operator decision belongs to no agent, so Needs you lists it")
    }

    /// A card with no agent names the module that asked, on its page's bar
    /// and on its note, using the readable name the consent module sends
    /// ("Automations"), never the raw identifier the module is admitted under
    /// ("reserved:basal"). The page repeats it in no "From" line.
    @Test func everyDecisionSaysWhichModuleAsked() async throws {
        let records = try await pending()
        for record in records {
            #expect(record.subject.headAgentID == nil)
            #expect(record.requesterName == "Automations")
            #expect(AskAsker.title(for: record, in: AgentCreatureDirectory()) == "Automations asks")
            #expect(ElicitationCardPresentation.moduleLine(record) == nil)
        }
    }

    /// When a card with no agent carries no requester name, nothing names a
    /// module, rather than a name derived from other fields: its page's bar
    /// says only that an approval is needed, and it has no "From" line.
    @Test func aCardWithoutARequesterNameShowsNoRequesterLine() async throws {
        let served = try #require(try JSONSerialization.jsonObject(
            with: try FlowDecisionPhoneCorpus.bytes("decision-reenable-phone-get")) as? [String: Any])
        var card = try #require(served["result"] as? [String: Any])
        card.removeValue(forKey: "requesterName")
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, envelope(card))
        let read = try #require(try await client.elicitation(id: "el_2"))
        #expect(read.requesterName == nil)
        #expect(read.subject.headAgentID == nil)
        #expect(AskAsker.title(for: read, in: AgentCreatureDirectory()) == nil)
        #expect(ElicitationCardPresentation.moduleLine(read) == nil)
    }

    /// The card says which run, which call is in doubt and why its outcome is
    /// unknown, so the choice is not a guess.
    @Test func aReconcileDecisionSaysWhichRunAndWhyItsOutcomeIsUnknown() async throws {
        let record = try #require(try await pending().first { $0.elicitationID == "el_1" })
        #expect(record.options.map(\.label)
            == ["Send the call again", "Continue as applied", "Cancel the run", "Leave it unresolved"])
        #expect(record.options.map { ElicitationCardPresentation.optionStyle($0.effect) }
            == [.neutral, .neutral, .neutral, .decline],
            "an action is never drawn as a grant")
        // No answer leaves it unresolved, so the card carries no sentence of
        // its own and the line names its default, as on any other card.
        #expect(ElicitationCardPresentation.defaultLine(record) == "If you don't answer: Leave it unresolved")
        #expect(record.prompt.hasPrefix("Run 2026-05-01 00:00 UTC of host-flow may not have finished"))
        #expect(record.facts.map(\.label) == ["Run", "Call in doubt", "Why unknown"])
        #expect(facts(record)["Call in doubt"] == "mock.post, attempt 1")
        #expect(facts(record)["Why unknown"] == "The connection closed before a reply came.")
    }

    /// `Re-enable the flow` waits for a second tap, and its hint says "choose
    /// this" rather than "allow", since it grants no permission. `Keep
    /// disabled`, the decline and default, is sent on the first tap.
    @Test func aReenableDecisionArmsTheActionAndSendsTheDeclineAtOnce() async throws {
        let record = try #require(try await pending().first { $0.elicitationID == "el_2" })
        let reenable = try #require(record.options.first { $0.id == "reenable" })
        let keep = try #require(record.options.first { $0.id == "keep" })
        #expect(reenable.effect == .other("choose"))
        #expect(reenable.effect.requiresConfirmation)
        #expect(ElicitationCardPresentation.armedHint(reenable) == "Tap again to choose this")
        #expect(keep.effect == .decline)
        #expect(!keep.effect.requiresConfirmation)
        #expect(ElicitationCardPresentation.defaultLine(record) == "If you don't answer: Keep disabled")
        #expect(record.facts.map(\.label) == ["Disabled at", "Why disabled"])
        #expect(facts(record)["Disabled at"] == "2026-05-01 00:00 UTC")
    }

    /// The module holding a flow's permission (Plexus, in this sample)
    /// refused it, so Basal disabled the flow. The card names the permission
    /// as a plain fact, `Check now` waits for a second tap, and `Keep
    /// disabled` is sent on the first.
    @Test func aGrantLostDecisionShowsTheGrantAndArmsTheRecheck() async throws {
        let record = try #require(try await pending().first { $0.elicitationID == "el_3" })
        let check = try #require(record.options.first { $0.id == "check_now" })
        let keep = try #require(record.options.first { $0.id == "keep_disabled" })
        #expect(check.effect == .other("choose"))
        #expect(check.effect.requiresConfirmation)
        #expect(keep.effect == .decline)
        #expect(!keep.effect.requiresConfirmation)
        // Unanswered, this card keeps checking rather than keeping the flow
        // disabled, so Basal now files it with a sentence of its own, which
        // takes the line's place (`theModulesNoAnswerSentenceReplacesTheDefaultLine`).
        // This older sample predates that sentence.
        #expect(record.facts.map(\.label) == ["Provider", "Grant", "Refused at"])
        #expect(facts(record)["Provider"] == "plexus")
        #expect(facts(record)["Grant"] == "Read GitHub for cortexkit/basal")
    }

    /// A card read by its id, which is the read the app makes when the reader
    /// taps the card's notification, is the same card the pending list
    /// served.
    @Test func eachCardReadsTheSameByIdAsInTheList() async throws {
        let listed = try await pending()
        for (name, id) in [("decision-reconcile-phone-get", "el_1"),
                           ("decision-reenable-phone-get", "el_2"),
                           ("decision-grant-lost-phone-get", "el_3")] {
            let client = PhoneConsentClient()
            await client.enqueue(.consentGet, .bytes(try FlowDecisionPhoneCorpus.bytes(name)))
            let read = try #require(try await client.elicitation(id: id), "\(name) did not read")
            let fromList = try #require(listed.first { $0.elicitationID == id })
            #expect(read.options.map(\.id) == fromList.options.map(\.id), "\(name)")
            #expect(read.facts.map(\.label) == fromList.facts.map(\.label), "\(name)")
            #expect(read.prompt == fromList.prompt, "\(name)")
            #expect(read.isPending)
        }
    }

    /// A decision that expired unanswered carries no chosen option, and reads
    /// as expired rather than failing to decode.
    @Test func anExpiredDecisionWithoutAnAnswerStillReads() async throws {
        let served = try #require(try JSONSerialization.jsonObject(
            with: try FlowDecisionPhoneCorpus.bytes("decision-grant-lost-phone-get")) as? [String: Any])
        var card = try #require(served["result"] as? [String: Any])
        card["state"] = "expired"
        card.removeValue(forKey: "answeredChoiceId")
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, envelope(card))
        let read = try #require(try await client.elicitation(id: "el_3"))
        #expect(!read.isPending)
        #expect(ElicitationCardPresentation.outcomeLine(read, local: .none) == "Expired without an answer")
    }
}

struct ConsentPhoneVectorTests {
    @Test func phoneVectorsMatchPinnedManifestAndExactCoverage() throws {
        let manifest = try Data(contentsOf: ConsentPhoneCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "3696d0e428a95962bf27875816091a041174e1cb67474c378503997f01fa4f9b")
        let rows = try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline)
        var files = Set<String>()
        for row in rows {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            files.insert(name)
            let data = try Data(contentsOf: ConsentPhoneCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        #expect(files.count == 17)
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: ConsentPhoneCorpus.directory.path))
        #expect(actual == files.union(["SHA256SUMS", "CONTRACT.md"]))
    }

    @Test func allServedListsDecodeThroughTheRealClient() async throws {
        let client = PhoneConsentClient()
        for name in ["package-list-pending", "other-list-pending", "list-unchanged"] {
            await client.enqueue(.consentListPending, .bytes(try ConsentPhoneCorpus.bytes(name)))
            let reply = try await client.pendingConsents(ifRevision: "saved")
            #expect(!reply.revision.isEmpty)
            #expect(reply.continuation == nil)
            if name == "list-unchanged" {
                #expect(reply.page == nil)
            } else {
                let page = try #require(reply.page)
                #expect(page.unreadable.isEmpty)
                #expect(page.records.count == (name == "package-list-pending" ? 1 : 3))
                for record in page.records {
                    #expect(record.state == "pending")
                    #expect(record.answeredChoiceID == nil)
                    #expect(record.execution == nil)
                }
                if name == "package-list-pending" {
                    let package = try #require(page.records.first?.package)
                    #expect(package.name == "dark-wake")
                    #expect(package.version == 4)
                    #expect(package.codeHash == "443a9c90ca55ba548bfb2fc5b496916ac46e96605be0b2be9469de40bd09743c")
                    #expect(package.script == nil)
                    #expect(package.manifestJSON == nil)
                    #expect(page.records[0].facts.contains { $0.label == "Code hash" && $0.value == package.codeHash })
                    #expect(page.records[0].facts.contains { $0.label == "Package" && $0.value == "\"dark-wake\"" })
                    #expect(page.records[0].facts.contains { $0.label == "Version" && $0.value == "4" })
                }
            }
        }
        // Every call to the consent module that returns card options also
        // declares that this app can display danger options, so the module
        // includes them.
        let calls = await client.calls
        #expect(calls.allSatisfy { Set($0.params.keys) == ["if_revision", "clientFeatures"] })
    }

    @Test func everyServedGetStateAndKindDecodes() async throws {
        let client = PhoneConsentClient()
        let cases = [
            ("package-get-pending", "package", "pending", nil as String?),
            ("package-get-answered", "package", "answered", "allow"),
            ("package-get-expired", "package", "expired", nil),
            ("package-get-withdrawn", "package", "withdrawn", nil),
            ("flow-install-get-pending", "flow_install", "pending", nil),
            ("flow-decision-get-pending", "flow_decision", "pending", nil),
            ("browser-get-pending", "consent", "pending", nil),
        ]
        for (name, kind, state, choice) in cases {
            await client.enqueue(.consentGet, .bytes(try ConsentPhoneCorpus.bytes(name)))
            let record = try #require(try await client.elicitation(id: "el_1"))
            #expect(record.kind == kind)
            #expect(record.state == state)
            #expect(record.answeredChoiceID == choice)
            #expect(record.execution == nil)
            if kind == "package" {
                #expect(record.package?.script == "// package script bytes\n")
                #expect(record.package?.manifestJSON?.contains("dark-wake") == true)
            }
        }
        #expect(await client.calls.allSatisfy { Set($0.params.keys) == ["elicitationId", "clientFeatures"] })
    }

    @Test func everyServedAnswerReportsCommittedState() async throws {
        let client = PhoneConsentClient()
        for (name, state, choice, conflict) in [
            ("answer-success", "answered", "allow" as String?, false),
            ("answer-already-answered", "answered", "allow", false),
            ("answer-different-choice", "answered", "allow", true),
            ("answer-expired", "expired", nil, true),
            ("answer-withdrawn", "withdrawn", nil, true),
            ("answer-not-found", "", nil, false),
        ] {
            await client.enqueue(.consentAnswer, .bytes(try ConsentPhoneCorpus.bytes(name)))
            let outcome = try await client.answerElicitation(id: "el_1", choiceID: "deny")
            if name == "answer-not-found" { #expect(outcome == .notFound); continue }
            let record = try #require(outcome.record)
            #expect(record.state == state)
            #expect(record.answeredChoiceID == choice)
            #expect(record.execution == nil)
            if conflict { #expect(outcome == .conflict(record)) }
            else { #expect(outcome == .settled(record)) }
        }
        #expect(await client.calls.allSatisfy {
            Set($0.params.keys) == ["elicitationId", "choiceId", "clientFeatures"]
        })
    }

    @Test func everyAnswerBuilderKeepsTheListReadFeatures() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, consentPage([], revision: "read"))
        _ = try await client.pendingConsents()
        for _ in 0..<5 {
            await client.enqueue(.consentAnswer, .bytes(try ConsentPhoneCorpus.bytes("answer-not-found")))
        }

        _ = try await client.answerElicitation(id: "el_1", choiceID: "deny")
        _ = try await client.answerElicitation(id: "el_1", choiceID: "deny", features: ["transient-preview"])
        _ = try await client.answerGrant(id: "el_1", answer: .decline, dispatchAllowed: { true })
        _ = try await client.answerFlowInstallGrants(id: "el_1", answer: .init(choiceID: "allow", signature: nil, connections: []),
                                                   dispatchAllowed: { true })

        let calls = await client.calls
        let read = try #require(calls.first?.params["clientFeatures"] as? [String])
        let answers = calls.filter { $0.method == FedOperation.consentAnswer.rawValue }
        let extras = [[], ["transient-preview"],
                      ["grant-card", "grant-card-groups", "grant-card-secrets", "grant-card-batch", "grant-card-alternatives",
                       "secret-hour", "secret-sign-in"],
                      ["secret-use-approval", "flow-install-grants"]]
        try #require(answers.count == extras.count)
        for (answer, additional) in zip(answers, extras) {
            let features = try #require(answer.params["clientFeatures"] as? [String])
            #expect(Set(features) == Set(read).union(additional))
            #expect(features.count == Set(features).count)
        }
    }
}

@MainActor
struct CingulatePollingTests {
    @Test func unchangedConsentPollKeepsCompletedCards() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        await client.enqueue(.consentListPending, consentPage(["new"], revision: "r1"))
        #expect(await store.refresh())
        await client.enqueue(.consentListPending, envelope(["unchanged": true, "revision": "r1"]))
        #expect(await store.refresh())
        #expect(store.pending.map(\.elicitationID) == ["new"])
        #expect(store.unavailableComputers.isEmpty)
        let polls = await client.calls.filter { $0.method == FedOperation.consentListPending.rawValue }
        #expect(polls.count == 2)
        #expect(Set(polls[0].params.keys) == ["clientFeatures"], "the first poll carried a revision")
        #expect(polls[1].params["if_revision"] as? String == "r1")
    }

    @Test func pageRevisionMismatchRestartsBeforeSavingRevision() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        let cursor: [String: Any] = ["expires_at_ms": 123, "elicitation_id": "a", "future": ["opaque": "kept"]]
        await client.enqueue(.consentListPending, consentPage(["a"], revision: "r1", continuation: cursor))
        await client.enqueue(.consentListPending, consentPage(["b"], revision: "r2"))
        await client.enqueue(.consentListPending, consentPage(["c"], revision: "r3", continuation: cursor))
        await client.enqueue(.consentListPending, consentPage(["d"], revision: "r3"))
        #expect(await store.refresh())
        #expect(store.pending.map(\.elicitationID) == ["c", "d"])
        await client.enqueue(.consentListPending, envelope(["unchanged": true, "revision": "r3"]))
        #expect(await store.refresh())
        let polls = await client.calls.filter { $0.method == FedOperation.consentListPending.rawValue }
        #expect(polls.count == 5)
        #expect(Set(polls[2].params.keys) == ["clientFeatures"], "a mismatch restarts at the first page")
        #expect(polls[4].params["if_revision"] as? String == "r3")
        for index in [1, 3] {
            let copied = try #require(polls[index].params["continuation"] as? [String: any Sendable])
            let bytes = try JSONSerialization.data(withJSONObject: copied, options: .sortedKeys)
            let expected = try JSONSerialization.data(withJSONObject: cursor, options: .sortedKeys)
            #expect(bytes == expected)
            #expect(polls[index].params["if_revision"] == nil)
        }
    }

    @Test func failedPageKeepsLastCompletedListAndRevision() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        await client.enqueue(.consentListPending, consentPage(["kept"], revision: "r1"))
        #expect(await store.refresh())
        await client.enqueue(.consentListPending, consentPage(["partial"], revision: "r2",
            continuation: ["expires_at_ms": 123, "elicitation_id": "partial"]))
        await client.enqueue(.consentListPending, .disconnected)
        #expect(await store.refresh() == false)
        #expect(store.pending.map(\.elicitationID) == ["kept"])
        #expect(store.unavailableComputers == [0])
        #expect(store.unreadable.isEmpty)
        #expect(store.staleComputers.isEmpty)
        await client.enqueue(.consentListPending, envelope(["unchanged": true, "revision": "r1"]))
        #expect(await store.refresh())
        let polls = await client.calls.filter { $0.method == FedOperation.consentListPending.rawValue }
        #expect(polls.last?.params["if_revision"] as? String == "r1")
    }
}

@MainActor
struct CingulateRoutingTests {
    @Test func ungrantedCingulateIsSkippedSilently() async {
        let client = PhoneConsentClient()
        await client.deny(.consentListPending)
        let granted = PhoneConsentClient()
        let store = ElicitationStore(clients: [client, granted])
        for _ in 0..<3 {
            await granted.enqueue(.consentListPending, consentPage(["visible"], revision: "r1"))
            #expect(await store.refresh())
            #expect(store.pending.map(\.computer) == [1])
            #expect(store.pending.map(\.elicitationID) == ["visible"])
            #expect(store.staleComputers.isEmpty)
            #expect(store.unreadable.isEmpty)
            #expect(store.unavailableComputers.isEmpty)
        }
        #expect(await client.calls.isEmpty)
    }

    @Test func unavailableComputerNeverProducesUnreadableCards() async {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        for _ in 0..<2 {
            await client.enqueue(.consentListPending, .disconnected)
            #expect(await store.refresh() == false)
            #expect(store.unavailableComputers == [0])
            #expect(store.unreadable.isEmpty)
            #expect(store.pending.isEmpty)
            #expect(store.staleComputers.isEmpty)
            #expect(!store.everLoaded, "an unreachable computer is not a completed empty list")
        }
    }

    @Test func deepLinkUsesCingulateGet() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        await client.enqueue(.consentGet, .bytes(try ConsentPhoneCorpus.bytes("package-get-pending")))
        let record = try #require(await store.loadRecord(id: "el_1"))
        #expect(record.package?.script != nil)
        let calls = await client.calls
        #expect(calls.map(\.method) == [FedOperation.consentGet.rawValue])
        await client.enqueue(.consentGet, .bytes(try ConsentPhoneCorpus.bytes("package-get-answered")))
        #expect(await store.loadRecord(id: "el_1")?.answeredChoiceID == "allow")
        #expect(await client.calls.last?.method == FedOperation.consentGet.rawValue)
    }
}

@MainActor
struct CingulateLostAnswerTests {
    @Test func lostAnswerNeverApprovesWithoutAuthoritativeGet() async throws {
        let failures: [PhoneConsentClient.Reply] = [.refusal("elicitation_store_error"), .refusal("cancelled"),
                                                   .disconnected, .timedOut]
        let cases = failures.flatMap { failure in
            ["pending", "answered", "not_found", "unreachable"].map { (failure, $0) }
        }
        for (failure, recovery) in cases {
            let client = PhoneConsentClient()
            let store = ElicitationStore(client: client)
            await client.enqueue(.consentListPending, consentPage(["new"], revision: "r1"))
            #expect(await store.refresh())
            let record = try #require(store.record(id: "new"))
            await client.enqueue(.consentAnswer, failure)
            switch recovery {
            case "not_found": await client.enqueue(.consentGet, .refusal("elicitation_not_found"))
            case "unreachable": await client.enqueue(.consentGet, .disconnected)
            default:
                await client.enqueue(.consentGet, envelope(ConsentFixture.record(id: "new", state: recovery,
                    answeredChoice: recovery == "answered" ? "transfer:chrome" : nil)))
            }
            await store.tap(try #require(record.option(id: "deny")), on: record)
            #expect(await client.calls.map(\.method) == [
                FedOperation.consentListPending.rawValue,
                FedOperation.consentAnswer.rawValue,
                FedOperation.consentGet.rawValue,
            ])
            #expect(await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }.count == 1,
                    "recovery must not automatically retry an answer")
            let known = try #require(store.record(id: "new"))
            if recovery == "answered" {
                #expect(known.answeredChoiceID == "transfer:chrome", "show the committed choice, not the attempted decline")
                #expect(store.localState(id: ElicitationRecord.key("new", computer: 0)) == .alreadySettled)
            } else {
                #expect(known.answeredChoiceID == nil)
                #expect(store.localState(id: ElicitationRecord.key("new", computer: 0)) != .answeredHere)
                if recovery == "pending" {
                    #expect(store.canAnswer(known))
                    #expect(store.pending.map(\.elicitationID) == ["new"])
                } else {
                    #expect(store.failure?.text.contains("unavailable") == true)
                    #expect(store.failure?.text.contains("could not be confirmed") == true)
                }
            }
        }
    }
}

@MainActor
struct CingulateCardTests {
    @Test func anOrdinaryDeclineStillSettlesTheCard() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_700_000_001) })
        await client.enqueue(.consentListPending, consentPage(["eli_1"], revision: "read"))
        #expect(await store.refresh())
        let record = try #require(store.pending.first)
        let decline = try #require(record.soleOrdinaryOption(effect: .decline))
        await client.enqueue(.consentAnswer, .bytes(ConsentFixture.data([
            "result": try JSONSerialization.jsonObject(with: ConsentFixture.answered(decline.id)),
        ])))

        await store.tap(decline, on: record)

        let answers = await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }
        try #require(answers.count == 1)
        let params = answers[0].params
        #expect(Set(params.keys) == ["choiceId", "elicitationId", "clientFeatures"])
        #expect(params["choiceId"] as? String == decline.id)
        #expect(params["elicitationId"] as? String == record.elicitationID)
        #expect(params["clientFeatures"] as? [String] == CingulateClientFeatures.declared)
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    @Test func aNotFoundAnswerShowsTheCardAsGone() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        await client.enqueue(.consentListPending, .bytes(try ConsentPhoneCorpus.bytes("package-list-pending")))
        #expect(await store.refresh())
        let record = try #require(store.pending.first)
        await client.enqueue(.consentAnswer, .bytes(try ConsentPhoneCorpus.bytes("answer-not-found")))
        await store.tap(try #require(record.option(id: "deny")), on: record)
        #expect(store.localState(id: record.id) == .gone)
        #expect(store.pending.isEmpty)
        #expect(!store.canAnswer(record))
        #expect(ElicitationCardPresentation.outcomeLine(record, local: store.localState(id: record.id))
                == "This request is unavailable.")
    }

    @Test func completedEmptyApprovalReadLeavesNothingWaiting() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        await client.enqueue(.consentListPending, consentPage([], revision: "empty"))
        #expect(await store.refresh())
        #expect(store.everLoaded)
        #expect(store.pending.isEmpty)
        #expect(store.unreadable.isEmpty)
        #expect(store.staleComputers.isEmpty)
        // The bell's list gets no approval card, and no agent's group either,
        // even for an agent that is running.
        #expect(AgentPagePresentation.attentionApprovals(consents: store.pending, unreadable: store.unreadable)
            .isEmpty)
        let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data("""
            {"agentId": "agt_a", "displayName": "ALF",
             "residence": {"harness": "opencode", "state": "active", "session": "ses_a"}}
            """.utf8))
        #expect(AgentPagePresentation.needsYouGroups(rows: [row], asks: [], consents: store.pending).isEmpty,
                "an empty read left an agent's group in the bell's list")
        let source = try UserFacingCopyTests.sourceWithCatalogCopy(
            at: UserFacingCopyTests.repositoryRoot.appendingPathComponent("Alfonso/Home/AttentionListView.swift"))
        // The All tab shows "Nothing needs you." when neither the bell's model,
        // the account's device approvals nor a pending account deletion has
        // anything to show.
        #expect(source.contains("if model.hasAnything || showsAccount || deletionCount > 0 {"))
        #expect(source.contains("append(.message(\"Nothing needs you.\", padding: 14))"))
    }

    @Test func conflictShowsTheCommittedChoiceNotTheAttempt() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        await client.enqueue(.consentListPending, .bytes(try ConsentPhoneCorpus.bytes("package-list-pending")))
        #expect(await store.refresh())
        let record = try #require(store.pending.first)
        await client.enqueue(.consentAnswer, .bytes(try ConsentPhoneCorpus.bytes("answer-different-choice")))
        await store.tap(try #require(record.option(id: "deny")), on: record)
        let committed = try #require(store.record(id: record.id))
        #expect(committed.answeredChoiceID == "allow")
        #expect(store.localState(id: record.id) == .alreadySettled)
        #expect(ElicitationCardPresentation.outcomeLine(committed, local: .alreadySettled) == "Already answered: Approve")
    }

    // These checks avoid SwiftUI's accessibility tree, which stays empty on CI's
    // headless simulators because no accessibility client is attached there.
    // The rules are read from the same values the views draw, and a source scan
    // checks that each view still draws them.

    @Test func consoleCardCannotSendAndRendersNoActionButtons() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        var wire = ConsentFixture.record()
        wire["atConsole"] = "console-machine"
        let record = try ElicitationRecord(wire: wire)
        // The card's options section is drawn only when the store allows an answer.
        #expect(!store.canAnswer(record))
        #expect(ElicitationCardPresentation.consoleNotice(record) == "This request doesn’t accept an answer from this device.")
        await store.tap(try #require(record.option(id: "deny")), on: record)
        #expect(await client.calls.isEmpty)
        // The same card without a console requirement is answerable and silent.
        let ordinary = try ElicitationRecord(wire: ConsentFixture.record())
        #expect(store.canAnswer(ordinary))
        #expect(ElicitationCardPresentation.consoleNotice(ordinary) == nil)
        let card = try Self.source("Alfonso/Elicitations/ElicitationCardView.swift")
        #expect(card.contains("ElicitationCardPresentation.consoleNotice(record)"))
        #expect(card.contains("store.canAnswer(record)"))
    }

    /// Three failed approval reads in a row set the refresh notice, even with
    /// no cards and no agents to show. The home screen draws it under the
    /// agent's name (`HomeConnectionNoticeTests`).
    @Test func persistentApprovalFailureSetsTheRefreshNotice() async throws {
        let client = PhoneConsentClient()
        let model = ProjectsViewModel(client: client)
        for _ in 0..<3 {
            await client.enqueue(.consentListPending, .disconnected)
            #expect(await model.elicitations.refresh() == false)
        }
        #expect(model.elicitations.pending.isEmpty)
        #expect(model.elicitations.unreadable.isEmpty)
        #expect(model.elicitations.staleComputers.keys.sorted() == [0])
    }

    private static func source(_ path: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path), encoding: .utf8)
    }

    @Test func knownAndUnknownExecutionOutcomesDegradeSafely() throws {
        for (execution, line) in [
            ("executed", "Done"),
            ("approved_not_executed", "Approved, but it didn't run."),
            ("outcome_unknown", "Approved; the result is unknown"),
            ("future_outcome", ElicitationCardPresentation.unrecognizedExecutionLine),
        ] {
            let record = try ElicitationRecord(wire: ConsentFixture.record(
                state: "answered", answeredChoice: "transfer:chrome", execution: execution))
            #expect(ElicitationCardPresentation.executionLine(record) == line)
            if execution != "executed" { #expect(ElicitationCardPresentation.executionSymbol(record) != "checkmark.seal") }
        }
    }

    @Test func refusalCodesSurviveBothErrorSeams() throws {
        for code in ["elicitation_invalid_choice", "user_not_at_console", "elicitation_operator_required",
                     "consent_unavailable", "elicitation_store_error", "cancelled", "elicitation_not_found"] {
            let body = ConsentFixture.data(["error": ["code": code, "message": "unrelated prose"]])
            do {
                _ = try FedManagementClient.decodeReply(body: body, method: FedOperation.consentAnswer.rawValue)
                Issue.record("expected typed refusal")
            } catch { #expect(error.managementCode == code) }
            #expect(FedFailure.moduleError(code: code, message: nil).managementCode == code)
        }
    }
}

/// Cingulate serves approval cards alongside the fleet model's pending asks.
/// The home screen shows each card under the agent the card names.
@MainActor
struct CingulateProjectsTests {
    private actor Client: ManagementClient {
        let phone = PhoneConsentClient()
        let projects = ProjectsFixtureClient()
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            if method == FedOperation.consentListPending.rawValue {
                return try await phone.call(method: method, params: params)
            }
            return try await projects.call(method: method, params: params)
        }
    }

    /// The agent directory's row for agt_plex, the agent `ConsentFixture.record`
    /// names on every card unless a test says otherwise.
    private static func plexRow() throws -> AgentFleetRow {
        let data = try JSONSerialization.data(withJSONObject: [
            "agentId": "agt_plex",
            "residence": ["harness": "opencode", "state": "active", "session": "sess_a1"],
        ] as [String: Any])
        return try JSONDecoder().decode(AgentFleetRow.self, from: data)
    }

    /// Cards are placed by the agent they name; one naming no agent is left
    /// for the Needs you page. A failed read keeps the cards, and after three
    /// in a row the
    /// refresh notice appears.
    @Test func cardsArePlacedByTheirAgent() async throws {
        let client = Client()
        await client.phone.enqueue(.consentListPending, envelope(["revision": "r1", "records": [
            ConsentFixture.record(id: "new"), ConsentFixture.record(id: "agentless", head: nil),
        ]]))
        let model = ProjectsViewModel(client: client)
        await model.refresh()
        let cards = model.elicitations.pending
        #expect(cards.map(\.elicitationID) == ["new", "agentless"])
        #expect(cards.filter { AgentPagePresentation.consent($0, belongsTo: "agt_plex") }.map(\.elicitationID) == ["new"])
        #expect(AgentPagePresentation.unplaced(rows: [try Self.plexRow()], asks: [], consents: cards)
            .consents.map(\.elicitationID) == ["agentless"])

        await client.phone.enqueue(.consentListPending, envelope(["revision": "r1", "unchanged": true]))
        await model.refresh()
        #expect(model.elicitations.pending.map(\.elicitationID) == ["new", "agentless"])
        for failureCount in 1...3 {
            await client.phone.enqueue(.consentListPending, .disconnected)
            await model.refresh()
            #expect(model.elicitations.pending.count == 2)
            #expect(model.elicitations.unreadable.isEmpty)
            #expect(!model.elicitations.staleComputers.isEmpty == (failureCount == 3))
        }
    }

    /// A card this version of the app can't read still reaches the Needs you
    /// page when no agent can be found for it. The card below is a worker's
    /// permission request without a `prompt` or a `subject`: those missing
    /// make it unreadable, and it names its lead agent only in `head`, a field
    /// the reader of unreadable cards doesn't look at. If the page didn't list
    /// it, it would show nowhere on the phone while the worker waits.
    @Test func anUnreadableCardWithNoAgentIsListedForNeedsYou() async throws {
        let client = Client()
        await client.phone.enqueue(.consentListPending, envelope(["revision": "r1", "records": [
            ConsentFixture.record(id: "placed"),
            ["elicitationId": "acc_16", "kind": "tool_permission", "tool": "bash",
             "operation": "exec", "command": "git push", "head": "agt_plex",
             "options": [["id": "allow_once", "label": "allow_once", "effect": "grant"],
                         ["id": "deny", "label": "deny", "effect": "decline"]],
             "default": "deny", "createdAtMs": 1_000, "state": "pending:user"] as [String: Any],
        ]]))
        let model = ProjectsViewModel(client: client)
        await model.refresh()

        let rows = [try Self.plexRow()]
        #expect(model.elicitations.pending.map(\.elicitationID) == ["placed"])
        #expect(model.elicitations.unreadable.map(\.elicitationID) == ["acc_16"])
        #expect(AgentPagePresentation.unplacedUnreadable(
            rows: rows, asks: [], consents: model.elicitations.unreadable).consents.map(\.elicitationID) == ["acc_16"])
        #expect(AgentPagePresentation.unplaced(
            rows: rows, asks: [], consents: model.elicitations.pending).consents.isEmpty)
    }

    /// A card with no options is informational, as a request to grant a macOS
    /// privacy permission is, and is shown under its agent. A card whose
    /// options exist but can't be read stays unreadable: it is answerable, and
    /// this build can't show how.
    @Test func aCardWithNoOptionsIsInformationalButUnreadableOptionsAreNot() async throws {
        let client = Client()
        await client.phone.enqueue(.consentListPending, envelope(["revision": "r1", "records": [
            ConsentFixture.record(id: "info", options: []),
            ConsentFixture.record(id: "garbled", options: [["label": "no id"]]),
        ]]))
        let model = ProjectsViewModel(client: client)
        await model.refresh()

        #expect(model.elicitations.pending.map(\.elicitationID) == ["info"])
        #expect(model.elicitations.pending.first?.options.isEmpty == true)
        #expect(model.elicitations.unreadable.map(\.elicitationID) == ["garbled"])
        #expect(model.elicitations.pending.filter { AgentPagePresentation.consent($0, belongsTo: "agt_plex") }
            .map(\.elicitationID) == ["info"])
    }
}

@MainActor
struct ApprovalStaleListTests {
    /// A computer's approval cards are out of date only after three failed
    /// reads in a row, so a brief network drop stays quiet, and a list read
    /// before is out of date rather than unread.
    @Test func approvalsAreOutOfDateOnlyAfterThreeFailedReadsInARow() async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        // Options without ids cannot be answered safely and remain unreadable.
        var broken = ConsentFixture.record(id: "unreadable")
        broken["options"] = [["label": "no id"]]
        await client.enqueue(.consentListPending, envelope([
            "records": [ConsentFixture.record(id: "new"), broken], "revision": "r1",
        ]))
        #expect(await store.refresh())
        let unreadable = store.unreadable
        #expect(unreadable.count == 1)
        #expect(store.staleComputers.isEmpty)

        for failureCount in 1...3 {
            await client.enqueue(.consentListPending, .disconnected)
            #expect(await store.refresh() == false)
            #expect(store.unavailableComputers == [0])
            #expect(store.unreadable == unreadable, "transport status must never create an unreadable card")
            #expect(store.pending.map(\.elicitationID) == ["new"])
            #expect(store.pending.filter { AgentPagePresentation.consent($0, belongsTo: "agt_plex") }.count == 1)
            if failureCount < 3 {
                #expect(store.staleComputers.isEmpty, "a transient failure must not show a warning")
            } else {
                #expect(store.staleComputers == [0: true], "a list read before was reported as never read")
            }
        }

        await client.enqueue(.consentListPending, envelope(["unchanged": true, "revision": "r1"]))
        #expect(await store.refresh())
        #expect(store.unavailableComputers.isEmpty)
        #expect(store.staleComputers.isEmpty)
        await client.enqueue(.consentListPending, .disconnected)
        #expect(await store.refresh() == false)
        #expect(store.staleComputers.isEmpty, "success resets the consecutive-failure counter")
        #expect(store.unreadable == unreadable)
        #expect(store.pending.count == 1)
    }

    /// A computer whose card list has never been read is reported as unread,
    /// since none of its cards are on show, not as out of date.
    @Test func aCardListNeverReadIsReportedAsUnread() async {
        let client = PhoneConsentClient()
        let store = ElicitationStore(client: client)
        for _ in 1...3 {
            await client.enqueue(.consentListPending, .disconnected)
            #expect(await store.refresh() == false)
        }
        #expect(store.staleComputers == [0: false])
    }

    @Test func failuresOnDifferentComputersDoNotAccumulateTogether() async {
        let first = PhoneConsentClient()
        let second = PhoneConsentClient()
        let store = ElicitationStore(clients: [first, second])
        for failed in [0, 1, 0, 1] {
            await first.enqueue(.consentListPending,
                failed == 0 ? .disconnected : consentPage([], revision: "first"))
            await second.enqueue(.consentListPending,
                failed == 1 ? .disconnected : consentPage([], revision: "second"))
            #expect(await store.refresh() == false)
            #expect(store.unavailableComputers == [failed])
            #expect(store.staleComputers.isEmpty)
        }
    }
}

/// Test data published by the consent module on the user's computer
/// (Cingulate) under the git tag `consent-plain-names-v1`, copied here
/// unchanged and checked by SHA-256, so any change on the module's side shows
/// up as a failing test. A card may offer grants much broader than its
/// request, such as the whole computer; each such option carries
/// `group: "danger"`. The module serves them only to a call that declares
/// `clientFeatures: ["option-group"]`, and the app shows them apart from the
/// card's own choices, in a folded danger zone.
private enum DangerOptionCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/danger-option-group-v1")

    struct MissingPart: Error { let name: String }

    static func vector(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
        guard let vector = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MissingPart(name: name)
        }
        return vector
    }

    /// The sample's reply as the app's client receives it: a result, or a
    /// refusal.
    ///
    /// The module's real list replies always carry a revision token for the
    /// pending set, and the app rejects a list without one, but these list
    /// samples leave it out. So a placeholder token is added, ending in
    /// `:option-group` for the declared samples, as the module's own tokens do
    /// when the feature is declared.
    static func reply(_ name: String) throws -> PhoneConsentClient.Reply {
        let vector = try vector(name)
        if let error = vector["error"] as? [String: Any], let code = error["code"] as? String {
            return .refusal(code)
        }
        guard var reply = vector["reply"] as? [String: Any] else { throw MissingPart(name: name) }
        if vector["method"] as? String == "consent.list_pending", reply["revision"] == nil {
            reply["revision"] = name.hasSuffix("-declared")
                ? "pending-v1:1:sample:option-group" : "pending-v1:1:sample"
        }
        return envelope(reply)
    }

    /// The parameters the producer's sample sends, as sorted JSON. The samples
    /// are older than `served-time`, which the app declares as well.
    static func request(_ name: String) throws -> Data {
        guard var request = try vector(name)["request"] as? [String: Any],
              let features = request["clientFeatures"] as? [String] else { throw MissingPart(name: name) }
        request["clientFeatures"] = features + ["served-time"]
        return try JSONSerialization.data(withJSONObject: request, options: .sortedKeys)
    }
}

/// Parameters as sorted JSON, to compare with a sample's request.
private func sortedJSON(_ params: [String: any Sendable]) throws -> Data {
    try JSONSerialization.data(withJSONObject: params as [String: Any], options: .sortedKeys)
}

@MainActor
struct DangerOptionGroupTests {
    @Test func dangerVectorsMatchPinnedManifestAndExactCoverage() throws {
        let manifest = try Data(contentsOf: DangerOptionCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "379b7ee933860ac6886f175e1735afccc3598518a04d4314db4f8aa8fbbf7088")
        var files = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            files.insert(name)
            let data = try Data(contentsOf: DangerOptionCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: DangerOptionCorpus.directory.path))
        #expect(actual == files.union(["SHA256SUMS"]))
    }

    /// On the simulator, list, get and answer match the danger-option samples.
    @Test func everyCingulateCardCallDeclaresTheFeature() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, try DangerOptionCorpus.reply("list-pending-declared"))
        await client.enqueue(.consentGet, try DangerOptionCorpus.reply("get-declared"))
        await client.enqueue(.consentAnswer, try DangerOptionCorpus.reply("answer-danger-declared"))

        _ = try await client.pendingConsents()
        _ = try await client.elicitation(id: "el_1")
        _ = try await client.answerElicitation(id: "el_1", choiceID: "computer_30m")

        let calls = await client.calls
        #expect(calls.map(\.method) == ["consent.list_pending", "consent.get", "consent.answer"])
        #expect(try sortedJSON(calls[0].params) == DangerOptionCorpus.request("list-pending-declared"))
        #expect(try sortedJSON(calls[1].params) == DangerOptionCorpus.request("get-declared"))
        #expect(try sortedJSON(calls[2].params) == DangerOptionCorpus.request("answer-danger-declared"))
    }

    /// Danger options are drawn apart, in the danger zone, each saying what it
    /// adds. The card's own choices and its default are unchanged.
    @Test func dangerOptionsAreShownApartFromTheCardsOwnChoices() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, try DangerOptionCorpus.reply("list-pending-declared"))
        let record = try #require(try await client.pendingConsents().page?.records.first)
        let groups = ElicitationCardPresentation.optionGroups(record)

        #expect(groups.regular.map(\.id) == ["app_30m", "app_always", "deny"])
        #expect(groups.danger.map(\.label)
            == ["Use the whole computer for 30 minutes", "Always allow the whole computer"])
        #expect(groups.danger.allSatisfy { $0.detail == "Includes taking over your mouse and keyboard." })
        #expect(groups.danger.allSatisfy { $0.effect == .grant })
        #expect(groups.regular.allSatisfy { !$0.isDanger })
        #expect(ElicitationCardPresentation.defaultLine(record) == "If you don't answer: Don't allow")
        #expect(record.defaultOption?.isDanger == false, "a danger option was the default")
    }

    /// A call that doesn't declare the feature gets the same card without them.
    @Test func anUndeclaredReadShowsTheCardWithoutDangerOptions() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, try DangerOptionCorpus.reply("list-pending-undeclared"))
        await client.enqueue(.consentGet, try DangerOptionCorpus.reply("get-undeclared"))
        let listed = try #require(try await client.pendingConsents().page?.records.first)
        let read = try #require(try await client.elicitation(id: "el_1"))
        for record in [listed, read] {
            #expect(ElicitationCardPresentation.optionGroups(record).regular.map(\.id) == ["app_30m", "app_always", "deny"])
            #expect(ElicitationCardPresentation.optionGroups(record).danger.isEmpty)
        }
    }

    @Test func closingDangerZoneDisarmsItWithoutReplacingOtherChoices() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, try DangerOptionCorpus.reply("list-pending-declared"))
        let store = ElicitationStore(client: client)
        #expect(await store.refresh())
        let record = try #require(store.pending.first { $0.elicitationID == "el_1" })
        let danger = try #require(record.option(id: "computer_30m"))
        let card = ElicitationCardView(store: store, record: record)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let key = scene.keyWindow
        window.frame = scene.screen.bounds
        window.rootViewController = ApprovalCardTestHost(card)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; key?.makeKey() }
        window.layoutIfNeeded()

        func button(_ prefix: String, in view: UIView) -> AskPageButton? {
            if let button = view as? AskPageButton, button.accessibilityLabel?.hasPrefix(prefix) == true { return button }
            return view.subviews.lazy.compactMap { button(prefix, in: $0) }.first
        }
        func toggle(_ control: AskPageButton) { UIView.performWithoutAnimation { #expect(control.accessibilityActivate()) } }
        let header = try #require(button(ElicitationCardPresentation.dangerZoneTitle, in: card))
        #expect(button(danger.label, in: card) == nil)
        toggle(header)
        #expect(button(ElicitationCardPresentation.dangerZoneTitle, in: card) === header)
        #expect(button(danger.label, in: card)?.isEnabled == true)
        await store.tap(danger, on: record)
        let hint = ElicitationCardPresentation.armedHint(danger)
        try #require(await WatchTestSupport.eventually { button(danger.label, in: card)?.accessibilityLabel?.contains(hint) == true })
        let armedHeader = try #require(button(ElicitationCardPresentation.dangerZoneTitle, in: card))
        let decline = try #require(record.option(id: "deny"))
        let declineButton = try #require(button(decline.label, in: card))
        let viewsReconfigured = card.viewsReconfigured
        toggle(armedHeader)
        #expect(!store.isArmed(choiceID: danger.id, cardKey: record.id))
        #expect(button(danger.label, in: card) == nil)
        await Task.yield()
        #expect(card.viewsReconfigured == viewsReconfigured)
        #expect(button(decline.label, in: card) === declineButton)
        #expect(declineButton.isEnabled)
        toggle(armedHeader)
        #expect(button(danger.label, in: card)?.accessibilityLabel?.contains(hint) == false)
        #expect(await client.calls.allSatisfy { $0.method != FedOperation.consentAnswer.rawValue })
    }

    /// Allowing a danger option (a grant much broader than the request) takes
    /// two taps, as every grant does, and the line under the armed option says
    /// once more how broad it is. The second tap sends exactly one answer,
    /// naming that option.
    @Test func allowingADangerOptionTakesTwoTaps() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, try DangerOptionCorpus.reply("list-pending-declared"))
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_000) })
        #expect(await store.refresh())
        let record = try #require(store.pending.first { $0.elicitationID == "el_1" })
        let danger = try #require(record.option(id: "computer_30m"))

        await store.tap(danger, on: record)
        #expect(await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }.isEmpty,
            "a danger option was sent on one tap")
        #expect(store.isArmed(choiceID: "computer_30m", cardKey: record.id))
        #expect(ElicitationCardPresentation.armedHint(danger) == "Tap again to allow this much broader access")

        await client.enqueue(.consentAnswer, try DangerOptionCorpus.reply("answer-danger-declared"))
        await store.tap(danger, on: record)
        let answers = await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }
        #expect(answers.count == 1)
        #expect(answers.first?.params[ElicitationWireKeys.paramChoiceID] as? String == "computer_30m")
        let settled = try #require(store.record(id: record.id))
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: record.id))
            == "You chose: Use the whole computer for 30 minutes")
    }

    /// If the consent module refuses an answer naming a danger option because
    /// the call didn't declare that the app can display them, the app doesn't
    /// send the answer again by itself: it reads the card again, and the
    /// reader chooses from what it shows.
    @Test func anOptionGroupRefusalRereadsTheCardAndNeverResends() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, try DangerOptionCorpus.reply("list-pending-declared"))
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 1_000) })
        #expect(await store.refresh())
        let record = try #require(store.pending.first { $0.elicitationID == "el_1" })
        let danger = try #require(record.option(id: "computer_30m"))
        await client.enqueue(.consentAnswer, try DangerOptionCorpus.reply("answer-danger-undeclared"))
        await client.enqueue(.consentGet, try DangerOptionCorpus.reply("get-declared"))

        await store.tap(danger, on: record)
        await store.tap(danger, on: record)

        let calls = await client.calls
        #expect(calls.filter { $0.method == FedOperation.consentAnswer.rawValue }.count == 1,
            "the refused answer was sent again")
        #expect(calls.last?.method == FedOperation.consentGet.rawValue, "the card wasn't read again")
        #expect(store.failure?.text == "This choice couldn't be sent. Check the card and choose again.")
        #expect(store.record(id: record.id)?.isPending == true)
    }

    /// An option whose `group` is a value this app doesn't know is shown
    /// nowhere, because the app can't tell the reader what that group means.
    @Test func anOptionInAnUnknownGroupIsNotShown() async throws {
        var card = try #require(try DangerOptionCorpus.vector("get-declared")["reply"] as? [String: Any])
        var options = try #require(card["options"] as? [[String: Any]])
        options[3]["group"] = "caution"
        card["options"] = options
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, envelope(card))
        let record = try #require(try await client.elicitation(id: "el_1"))
        let groups = ElicitationCardPresentation.optionGroups(record)
        #expect(groups.regular.map(\.id) == ["app_30m", "app_always", "deny"])
        #expect(groups.danger.map(\.id) == ["computer_always"])
    }
}

/// Cingulate's tool-permission recordings, including worker requests passed up
/// by an agent and requests that ask the person directly.
private enum EscalatedPermissionCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/tool-permission-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
    /// A sample's reply, or the refusal it records.
    static func reply(_ name: String) throws -> PhoneConsentClient.Reply {
        let data = try bytes("access-escalated-phone-" + name)
        if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["result"] == nil, let code = object["code"] as? String {
            return .refusal(code)
        }
        return .bytes(data)
    }
}

@MainActor
struct EscalatedPermissionCardTests {
    @Test func escalatedSamplesMatchTheirManifestLines() throws {
        let manifest = try Data(contentsOf: EscalatedPermissionCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "adc2079d721c962ed0554a8d6cc29203a9a2ecf48e52192a3556d1c05c576085")
        var listed: [String: String] = [:]
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            listed[String(try #require(parts.last))] = String(parts[0])
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: EscalatedPermissionCorpus.directory.path))
        #expect(actual == Set(listed.keys).union(["SHA256SUMS"]))
        for (name, digest) in listed {
            let data = try Data(contentsOf: EscalatedPermissionCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == digest, "\(name) changed")
        }
    }

    /// An escalated request is a readable card, shown under the lead agent that
    /// `subject.headAgentId` names, with the user's three choices (Allow once,
    /// Allow for this task, Don't allow) and the note the lead agent added when
    /// passing it up.
    @Test func anEscalatedRequestIsAReadableCardUnderItsLeadAgent() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, .bytes(try EscalatedPermissionCorpus.bytes("access-escalated-phone-list-reply")))
        await client.enqueue(.consentGet, .bytes(try EscalatedPermissionCorpus.bytes("access-escalated-phone-get-reply")))
        let page = try #require(try await client.pendingConsents().page)
        #expect(page.unreadable.isEmpty, "an escalated card was unreadable on this build")
        #expect(page.records.map(\.elicitationID) == ["acc_3", "acc_4"])
        let read = try #require(try await client.elicitation(id: "acc_4"))

        for card in [try #require(page.records.last), read] {
            #expect(card.kind == "tool_permission")
            #expect(card.isPending)
            #expect(card.subject.headAgentID == "agent")
            #expect(card.title == "Worker permission")
            #expect(card.prompt == "A Fonso wants to read 1 path: /x/y")
            #expect(card.subject.viaWorker)
            #expect(AskAsker.title(for: card, in: AgentCreatureDirectory()) == "One of agent's workers asks")
            #expect(ElicitationCardPresentation.moduleLine(card) == "From Agent Foundational Toolkit")
            #expect(card.options.map(\.label) == ["Allow once", "Allow for this task", "Don't allow"])
            #expect(card.options.map(\.effect) == [.grant, .grant, .decline])
            #expect(ElicitationCardPresentation.defaultLine(card) == "If you don't answer: Don't allow")
            #expect(card.facts.contains { $0.label == "Fonso's note" && $0.value == "Please approve this read" })
        }
        #expect(page.records.filter { AgentPagePresentation.consent($0, belongsTo: "agent") }.count == 2,
            "the escalated card isn't shown under its lead agent")
        // The macOS permission request is informational: it lists what to do
        // in System Settings and offers nothing to answer.
        let macos = try #require(page.records.first)
        #expect(macos.options.isEmpty)
        #expect(macos.facts.contains { $0.label == "Reason" })
    }

    @Test func toolPermissionPhoneReadsShowWorkerHeadAndInformationalCards() async throws {
        let samples = EscalatedPermissionCorpus.self
        let client = PhoneConsentClient()
        for name in ["phone-list-reply", "escalator-phone-pending-reply"] {
            await client.enqueue(.consentListPending, .bytes(try samples.bytes(name)))
        }
        let workerPage = try #require(try await client.pendingConsents().page)
        let informationalPage = try #require(try await client.pendingConsents().page)
        #expect(workerPage.unreadable.isEmpty && informationalPage.unreadable.isEmpty)
        let worker = try #require(workerPage.records.first)
        let informational = try #require(informationalPage.records.first)
        for name in ["phone-get-escalated-reply", "phone-macos-reply", "named-head-phone-get-reply"] {
            await client.enqueue(.consentGet, .bytes(try samples.bytes(name)))
        }
        #expect(try await client.elicitation(id: worker.elicitationID) == worker)
        #expect(try await client.elicitation(id: informational.elicitationID) == informational)
        let head = try #require(try await client.elicitation(id: "acc_9"))
        #expect(head.title == "Fonso permission")
        #expect(AskAsker.title(for: head, in: AgentCreatureDirectory()) == "Navigator ‹\(try #require(head.subject.headAgentID))› asks")
        #expect(ElicitationCardPresentation.optionGroups(head).regular.map(\.label) == ["Allow once", "Allow for this task", "Don't allow"])
        #expect(worker.facts.contains { $0.label == "Fonso's note" && $0.value == "Please decide" })
        #expect(ElicitationCardPresentation.optionGroups(informational).regular.isEmpty)
        let response = try FedManagementClient.decodeReply(body: samples.bytes("phone-settled-reply"), method: "consent.answer")
        let settled = try #require(ElicitationReplyParser.answerOutcome(data: response).record)
        #expect(settled.elicitationID == worker.elicitationID)
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: .none) == "Answered on another device: Allow for this task")
    }

    /// A store holding the pending escalated card, read from the list sample.
    private func storeWithPendingCard() async throws -> (PhoneConsentClient, ElicitationStore, ElicitationRecord) {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, try EscalatedPermissionCorpus.reply("list-reply"))
        let store = ElicitationStore(client: client)
        #expect(await store.refresh())
        let card = try #require(store.pending.first { $0.elicitationID == "acc_4" })
        return (client, store, card)
    }

    /// Allowing an escalated request takes two taps, sends the sample's
    /// parameters plus the danger-option declaration, and leaves the card
    /// saying which choice was made rather than only that it closed.
    @Test func answeringAnEscalatedRequestSaysWhatWasChosen() async throws {
        let (client, store, card) = try await storeWithPendingCard()
        let allowOnce = try #require(card.option(id: "allow_once"))
        await client.enqueue(.consentAnswer, try EscalatedPermissionCorpus.reply("answer-reply"))
        await store.tap(allowOnce, on: card)
        await store.tap(allowOnce, on: card)

        let answers = await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }
        #expect(answers.count == 1)
        let sample = try #require(try JSONSerialization.jsonObject(
            with: EscalatedPermissionCorpus.bytes("access-escalated-phone-answer-request")) as? [String: Any])
        let sampleParams = try #require(sample["params"] as? [String: Any])
        var sent = try #require(answers.first?.params)
        #expect(sent.removeValue(forKey: ElicitationWireKeys.paramClientFeatures) != nil)
        #expect(try sortedJSON(sent) == JSONSerialization.data(withJSONObject: sampleParams, options: .sortedKeys))

        let settled = try #require(store.record(id: card.id))
        #expect(settled.state == ElicitationWireKeys.stateAnswered)
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: card.id))
            == "You chose: Allow once")
    }

    /// When the answer's reply is lost, reading the card again confirms the
    /// answer landed, so the app reports it as answered here rather than as
    /// unconfirmed.
    @Test func aLostAnswerReplyIsConfirmedByReadingTheCardAgain() async throws {
        let (client, store, card) = try await storeWithPendingCard()
        let allowOnce = try #require(card.option(id: "allow_once"))
        await client.enqueue(.consentAnswer, .disconnected)
        await client.enqueue(.consentGet, try EscalatedPermissionCorpus.reply("get-after-answer-reply"))
        await store.tap(allowOnce, on: card)
        await store.tap(allowOnce, on: card)

        #expect(await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }.count == 1,
            "the answer was sent again")
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(store.failure == nil, "a confirmed answer was reported as unconfirmed")
        let settled = try #require(store.record(id: card.id))
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: card.id))
            == "You chose: Allow once")
    }

    /// A request the lead agent declined after passing it up, or that the
    /// worker withdrew, reads as withdrawn, with no choice claimed.
    @Test func aRequestEndedByItsAgentsReadsAsWithdrawn() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, try EscalatedPermissionCorpus.reply("get-after-head-deny-reply"))
        await client.enqueue(.consentGet, try EscalatedPermissionCorpus.reply("get-after-worker-withdraw-reply"))
        for id in ["acc_6", "acc_7"] {
            let card = try #require(try await client.elicitation(id: id))
            #expect(card.state == ElicitationWireKeys.stateWithdrawn)
            #expect(card.answeredOption == nil)
            #expect(ElicitationCardPresentation.outcomeLine(card, local: .none) == "Withdrawn before you answered")
            #expect(ElicitationCardPresentation.executionLine(card) == nil)
        }
    }

    /// A request that never reached the user is not found on the phone.
    @Test func aRequestThatNeverReachedTheUserIsNotFound() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, try EscalatedPermissionCorpus.reply("get-never-escalated-refusal"))
        #expect(try await client.elicitation(id: "acc_5") == nil)
    }
}

/// The computer-control module's (Cerebellum's) agent-permission cards as the
/// consent module (Cingulate) serves them to the phone: an app card, a
/// takeover card and a website card from a head agent, and an app card from
/// one of its workers. Copied unchanged from Cingulate's git tag
/// `consent-plain-names-v1` and checked by SHA-256, so a change on
/// either module's side shows up as a failing test. Every phone read in them
/// declared that the phone can display danger options, so each card keeps its
/// broad options, such as "Use the whole computer for 30 minutes".
private enum CerebellumCardCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/cerebellum-agent-permission-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
    /// Every file under the directory, as a path relative to it.
    static func files() throws -> Set<String> {
        let root = directory.standardizedFileURL.path + "/"
        var paths = Set<String>()
        let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        while let url = enumerator?.nextObject() as? URL {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            paths.insert(String(url.standardizedFileURL.path.dropFirst(root.count)))
        }
        return paths
    }
}

@MainActor
struct CerebellumPermissionCardTests {
    @Test func cerebellumSamplesMatchTheirManifest() throws {
        let manifest = try Data(contentsOf: CerebellumCardCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "58424218330c8b6ebe4ea3088345cf806ca74e432c2fc63ce546d99e0c95b3ef")
        var listed = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            listed.insert(name)
            let data = try Data(contentsOf: CerebellumCardCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        #expect(try CerebellumCardCorpus.files() == listed.union(["SHA256SUMS"]))
    }

    private func listedCards() async throws -> [ElicitationRecord] {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, .bytes(try CerebellumCardCorpus.bytes("list-pending")))
        let page = try #require(try await client.pendingConsents().page)
        #expect(page.unreadable.isEmpty, "a Cerebellum card was unreadable on this build")
        return page.records
    }

    /// All four cards are readable, sit under the head agent that asked (or
    /// whose worker asked), use the served requester name, and default to
    /// Don't allow. The worker's card's page names one of ALF's workers.
    @Test func everyCerebellumCardIsReadableUnderItsHeadAgent() async throws {
        let cards = try await listedCards()
        #expect(cards.map(\.elicitationID) == ["el_2", "el_1", "el_3", "el_4"])
        #expect(cards.filter { AgentPagePresentation.consent($0, belongsTo: "agent-alf") }.count == 4,
            "a Cerebellum card isn't shown under its head agent")
        for card in cards {
            #expect(card.isPending)
            #expect(ElicitationCardPresentation.defaultLine(card) == "If you don't answer: Don't allow")
            #expect(card.defaultOption?.isDanger == false, "a danger option was the default")
        }
        for card in cards {
            #expect(ElicitationCardPresentation.moduleLine(card) == "From Browser and Computer Use")
        }
        let alf = try #require(cards.first?.subject.headAgentID)
        let titles = Dictionary(uniqueKeysWithValues: cards.map {
            ($0.elicitationID, AskAsker.title(for: $0, in: AgentCreatureDirectory()))
        })
        #expect(titles == [
            "el_1": "ALF ‹\(alf)› asks", "el_2": "ALF ‹\(alf)› asks", "el_3": "ALF ‹\(alf)› asks",
            "el_4": "A worker of ALF ‹\(alf)› asks",
        ])
    }

    /// Each card keeps its own choices as ordinary options, and its broad
    /// grants (the whole computer, or every site) in the danger zone, each
    /// with the line saying what it covers.
    @Test func eachCardKeepsItsBroadOptionsInTheDangerZone() async throws {
        let cards = Dictionary(uniqueKeysWithValues: try await listedCards().map { ($0.elicitationID, $0) })
        let wholeComputer = "Covers every app, including taking over your mouse and keyboard."
        let everySite = "Covers every public site. Sign-in and payment pages still ask."
        let expected: [String: (regular: [String], danger: [String], detail: String)] = [
            "el_1": (["allow_30m", "allow_always", "deny"], ["computer_30m", "computer_always"], wholeComputer),
            "el_2": (["allow_once", "deny"], ["computer_30m", "computer_always"], wholeComputer),
            "el_3": (["allow_30m", "allow_origin_always", "deny"], ["allow_all_sites_30m", "allow_all_sites_always"], everySite),
            "el_4": (["allow_30m", "deny"], ["computer_30m"], wholeComputer),
        ]
        for (id, want) in expected {
            let card = try #require(cards[id])
            let groups = ElicitationCardPresentation.optionGroups(card)
            #expect(groups.regular.map(\.id) == want.regular, "\(id) ordinary options")
            #expect(groups.danger.map(\.id) == want.danger, "\(id) danger options")
            #expect(groups.danger.allSatisfy { $0.detail == want.detail && $0.effect == .grant }, "\(id) danger details")
        }
        let site = try #require(cards["el_3"])
        #expect(site.target?.label == "example.com")
        #expect(site.facts.contains { $0.label == "Standing access" && $0.value == "example.com and its subdomains" })
    }

    /// Reading one card on the phone gives the same card the list holds.
    @Test func eachPhoneReadMatchesTheListedCard() async throws {
        let listed = Dictionary(uniqueKeysWithValues: try await listedCards().map { ($0.elicitationID, $0) })
        let reads = [
            "el_1": "head-app-control-phone-get", "el_2": "head-takeover-phone-get",
            "el_3": "head-website-public-in-call-phone-get", "el_4": "worker-app-control-phone-get",
        ]
        for (id, file) in reads {
            let client = PhoneConsentClient()
            await client.enqueue(.consentGet, .bytes(try CerebellumCardCorpus.bytes(file)))
            let read = try #require(try await client.elicitation(id: id))
            #expect(read == listed[id], "\(file) differs from the listed card")
        }
    }
}

/// Approval cards the consent module (Cingulate) has closed, as the phone
/// reads them by id after the executive module (prefrontal) acknowledged the
/// answer, which prefrontal does within seconds of reading it from Cingulate's
/// answers feed. Each sample is one phone read: a card answered while the
/// approved action hasn't run yet, one whose action ran, one approved but not
/// run, one that expired unanswered, one withdrawn before an answer, one
/// removed 24 hours after it closed, and a second answer refused because the
/// card was already answered. Before Cingulate kept closed cards readable, a
/// read after that acknowledgement came back not found, so the phone could
/// neither show what an approval led to nor confirm an answer whose reply was
/// lost. The files are copied unchanged from Cingulate's git tag
/// `consent-plain-names-v1`, its published record of these replies, and
/// checked by SHA-256 so that a change on its side fails here. The pending
/// card the phone answers is the same package card, from `consent-phone-v1`.
private enum SettledCardCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-phone-settled-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
    /// A sample's reply, or the refusal it records.
    static func reply(_ name: String) throws -> PhoneConsentClient.Reply {
        let data = try bytes(name)
        if let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["result"] == nil, let code = object["code"] as? String {
            return .refusal(code)
        }
        return .bytes(data)
    }
}

@MainActor
struct SettledCardReadTests {
    @Test func settledSamplesMatchTheirManifest() throws {
        let manifest = try Data(contentsOf: SettledCardCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "9a6f581379dcef4df6a6baf77c827f69241ae1c80185d5fd3b025a10a025b0de")
        var listed: [String: String] = [:]
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            listed[String(try #require(parts.last))] = String(parts[0])
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: SettledCardCorpus.directory.path))
        #expect(actual == Set(listed.keys).union(["SHA256SUMS"]))
        #expect(listed.count == 10)
        for (name, digest) in listed {
            let data = try Data(contentsOf: SettledCardCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == digest, "\(name) changed")
        }
    }

    /// An answered card stays readable after prefrontal has acknowledged the answer.
    /// It keeps the chosen option and both options' labels, so the card can say
    /// what was chosen. Until the agent reports whether the approved action
    /// ran (`execution`), the card screen keeps re-reading the card.
    @Test func anAnsweredCardStaysReadableWithTheChoiceMade() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, try SettledCardCorpus.reply("answered-after-ack-pending-execution-phone-get"))
        let card = try #require(try await client.elicitation(id: "el_1"))

        #expect(card.state == ElicitationWireKeys.stateAnswered)
        #expect(card.answeredOption?.label == "Approve")
        #expect(card.options.map(\.label) == ["Approve", "Decline"])
        #expect(ElicitationCardPresentation.outcomeLine(card, local: .answeredHere) == "You chose: Approve")
        #expect(ElicitationCardPresentation.executionLine(card) == nil)
        #expect(ElicitationCardPresentation.awaitsExecution(card))
        #expect(!ElicitationScreen.isFinal(card), "the card stopped reading before the agent reported anything")
    }

    /// Once the agent reports whether the approved action ran, the card shows
    /// that outcome and the card screen stops re-reading it
    /// (`ElicitationScreen.isFinal`). Only an action that ran gets the
    /// checkmark: an approval that didn't run must not look like a success.
    @Test func theCardStopsReadingOnceTheOutcomeIsReported() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, try SettledCardCorpus.reply("answered-after-ack-executed-phone-get"))
        await client.enqueue(.consentGet, try SettledCardCorpus.reply("answered-after-ack-not-run-phone-get"))
        let done = try #require(try await client.elicitation(id: "el_1"))
        let notRun = try #require(try await client.elicitation(id: "el_1"))

        #expect(ElicitationCardPresentation.executionLine(done) == "Done")
        #expect(ElicitationCardPresentation.executionSymbol(done) == "checkmark.seal")
        #expect(ElicitationScreen.isFinal(done))
        // Final with no reason given too: no retry is claimed, by the words or
        // by a retry arrow.
        #expect(ElicitationCardPresentation.executionLine(notRun) == "Approved, but it didn't run.")
        #expect(ElicitationCardPresentation.executionSymbol(notRun) == "xmark.circle")
        #expect(ElicitationScreen.isFinal(notRun))
    }

    /// Expired and withdrawn cards stay readable too, with no choice claimed.
    @Test func expiredAndWithdrawnCardsStayReadable() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, try SettledCardCorpus.reply("expired-after-ack-phone-get"))
        await client.enqueue(.consentGet, try SettledCardCorpus.reply("withdrawn-after-ack-phone-get"))
        let expired = try #require(try await client.elicitation(id: "el_1"))
        let withdrawn = try #require(try await client.elicitation(id: "el_1"))

        #expect(expired.answeredOption == nil)
        #expect(ElicitationCardPresentation.outcomeLine(expired, local: .none) == "Expired without an answer")
        #expect(withdrawn.answeredOption == nil)
        #expect(ElicitationCardPresentation.outcomeLine(withdrawn, local: .none) == "Withdrawn before you answered")
        #expect(ElicitationScreen.isFinal(expired))
        #expect(ElicitationScreen.isFinal(withdrawn))
    }

    /// Cingulate deletes a closed card 24 hours after it closed, and from then
    /// on the phone reads it as not found.
    @Test func aCardRemovedAfterItsDayIsNotFound() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, try SettledCardCorpus.reply("pruned-after-ack-phone-get"))
        #expect(try await client.elicitation(id: "el_1") == nil)
    }

    /// When an answer's reply is lost and prefrontal has already acknowledged the
    /// answer, reading the card again still confirms it landed. Before this
    /// change that read came back not found, and the app said the answer could
    /// not be confirmed. The answer is never sent twice.
    @Test func aLostAnswerReplyIsConfirmedAfterCoresAcknowledgement() async throws {
        let (client, store, card) = try await Self.storeWithPendingCard()
        let approve = try #require(card.option(id: "allow"))
        await client.enqueue(.consentAnswer, .disconnected)
        await client.enqueue(.consentGet, try SettledCardCorpus.reply("answered-after-ack-pending-execution-phone-get"))
        await store.tap(approve, on: card)
        await store.tap(approve, on: card)

        #expect(await client.calls.filter { $0.method == FedOperation.consentAnswer.rawValue }.count == 1,
                "the answer was sent again")
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(store.failure == nil, "a confirmed answer was reported as unconfirmed")
        let settled = try #require(store.record(id: card.id))
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: card.id))
                == "You chose: Approve")
    }

    /// A second answer to a card that is already answered is refused with the
    /// card as answered, so the app shows the choice that stands.
    @Test func aSecondAnswerGetsTheSettledCard() async throws {
        let (client, store, card) = try await Self.storeWithPendingCard()
        let decline = try #require(card.option(id: "deny"))
        await client.enqueue(.consentAnswer, try SettledCardCorpus.reply("answer-acknowledged-conflict"))
        await store.tap(decline, on: card)

        #expect(store.localState(id: card.id) == .alreadySettled)
        let settled = try #require(store.record(id: card.id))
        #expect(settled.answeredOption?.label == "Approve")
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: .alreadySettled)
                == "Already answered: Approve")
    }

    /// A store holding the pending package card, read by id.
    private static func storeWithPendingCard() async throws -> (PhoneConsentClient, ElicitationStore, ElicitationRecord) {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, .bytes(try ConsentPhoneCorpus.bytes("package-get-pending")))
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 10) })
        let card = try #require(await store.loadRecord(id: "el_1"))
        #expect(card.isPending)
        return (client, store, card)
    }
}

/// Approval cards without a deadline, and the reason an approved action
/// didn't run, as served by Cingulate, the computer's approvals service. On
/// 17 October 2026 the project's owner decided that approval cards wait until
/// they are answered, as asks do, so Cingulate made the deadline optional: a
/// card without one has no `expiresAtMs`, and pending cards are listed oldest
/// first whether or not they have one. The files are copied unchanged from
/// Cingulate's git tag `consent-no-expiry-v1` and checked by SHA-256, so a
/// change on its side fails here.
private enum NoExpiryCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-no-expiry-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
}

@MainActor
struct NoDeadlineCardTests {
    @Test func noExpirySamplesMatchTheirManifest() throws {
        let manifest = try Data(contentsOf: NoExpiryCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "30a702ac0a13c5e3ab5cb9087af8ccc229ba5f6444d83f7a53e81fd19881fcbd")
        var listed = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            listed.insert(name)
            let data = try Data(contentsOf: NoExpiryCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: NoExpiryCorpus.directory.path))
        #expect(actual == listed.union(["SHA256SUMS"]))
        #expect(listed.count == 22)
    }

    /// A card without a deadline is pending and answerable, and shows no
    /// countdown, however much later it is read.
    @Test func aCardWithoutADeadlineWaitsWithNoCountdown() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, .bytes(try NoExpiryCorpus.bytes("no-deadline-phone-get-reply")))
        let card = try #require(try await client.elicitation(id: "el_1"))

        #expect(card.isPending)
        #expect(card.expiresAtMs == nil)
        #expect(!card.options.isEmpty, "a card without a deadline offered nothing to answer")
        #expect(ElicitationCardPresentation.expiryLine(
            expiresAtMs: card.expiresAtMs, nowMs: 10_000_010_000) == nil)
    }

    /// A page holding cards with and without a deadline lists all of them in
    /// the order served, oldest first.
    @Test func cardsWithAndWithoutADeadlineListOldestFirst() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentListPending, .bytes(try NoExpiryCorpus.bytes("mixed-list-page-reply")))
        let page = try #require(try await client.pendingConsents().page)

        #expect(page.unreadable.isEmpty, "a card without a deadline was unreadable on this build")
        #expect(page.records.map(\.elicitationID) == ["el_1", "el_2", "el_3"])
        #expect(page.records.map(\.expiresAtMs) == [nil, 11_010, nil])
    }

    /// An approval that didn't run because the agent's session ended says so,
    /// without claiming the agent will try again. The outcome is final, so the
    /// card screen stops reading the card again (`ElicitationScreen.isFinal`).
    @Test func aStatedReasonSaysWhyAnApprovalDidntRun() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, .bytes(try NoExpiryCorpus.bytes("execution-reason-phone-get-reply")))
        let card = try #require(try await client.elicitation(id: "el_1"))

        #expect(card.executionReason == "session_ended")
        #expect(ElicitationCardPresentation.executionLine(card)
                == "Approved, but it didn't run: the Fonso's session ended first.")
        #expect(ElicitationCardPresentation.executionSymbol(card) == "xmark.circle")
        #expect(ElicitationScreen.isFinal(card))
    }

    @Test func missingAndUnknownExecutionReasonsStayTerminalWithoutClaimingDone() throws {
        let data = try FedManagementClient.decodeReply(
            body: NoExpiryCorpus.bytes("execution-reason-phone-get-reply"),
            method: FedOperation.consentGet.rawValue)
        let original = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for reason in [nil, "future_reason"] as [String?] {
            var wire = original
            wire["executionReason"] = reason
            let card = try ElicitationRecord(wire: wire)
            #expect(card.executionReason == reason)
            #expect(ElicitationCardPresentation.executionLine(card) == "Approved, but it didn't run.")
            #expect(ElicitationCardPresentation.executionSymbol(card) == "xmark.circle")
            #expect(!ElicitationCardPresentation.awaitsExecution(card))
        }
    }

    /// Cingulate, the computer's approvals service, documents four reason
    /// codes a requester may send with `consent.report_execution` when an
    /// approved action didn't run. Each gets its own line, and none claims a
    /// retry. Requesters may send other codes, so one this build doesn't know
    /// reads as not run, without a cause.
    @Test func everyNamedReasonHasItsOwnLine() {
        let lines = [
            ElicitationWireKeys.executionReasonSessionEnded,
            ElicitationWireKeys.executionReasonTargetGone,
            ElicitationWireKeys.executionReasonGrantStoreUnavailable,
            ElicitationWireKeys.executionReasonRefusedAtDispatch,
        ].map(ElicitationCardPresentation.notRunLine(reason:))
        #expect(Set(lines).count == 4)
        #expect(lines.allSatisfy { $0.hasPrefix("Approved, but it didn't run:") && !$0.contains("try again") })
        #expect(ElicitationCardPresentation.notRunLine(reason: "power_lost") == "Approved, but it didn't run.")
    }
}

/// Samples of one answered approval card whose requester never reported what
/// became of it, read after the session that asked had ended. Cingulate, the
/// service on the computer that holds approval cards, then marks such a card
/// itself as approved but not run, with the reason `session_ended`; a later
/// report from the requester would replace that mark. The folder holds the
/// requests and the replies Cingulate's handler served for that card to the
/// requester and to the phone, copied unchanged from Cingulate's git tag
/// `consent-plain-names-v1` and checked by SHA-256, so a change on its side
/// fails here.
private enum SessionEndedCorpus {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-session-ended-v1")
    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
    }
}

@MainActor
struct SessionEndedBackstopTests {
    @Test func sessionEndedSamplesMatchTheirManifest() throws {
        let manifest = try Data(contentsOf: SessionEndedCorpus.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "b2d68e906f9f4a7e57230cd738d5e0d1adb9ec7ec9536f9adc053d8f5838e48b")
        var listed = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            #expect(parts.count == 2)
            let name = String(try #require(parts.last))
            listed.insert(name)
            let data = try Data(contentsOf: SessionEndedCorpus.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(data) == String(parts[0]), "\(name) changed")
        }
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: SessionEndedCorpus.directory.path))
        #expect(actual == listed.union(["SHA256SUMS"]))
        #expect(listed.count == 5)
    }

    /// The phone's copy of that card keeps the choice made ("Allow once"),
    /// says the approved action didn't run because the agent's session ended,
    /// shows a cross rather than a retry arrow, and is final, so the card
    /// screen doesn't read it again (`ElicitationScreen.isFinal`).
    @Test func aCardCingulateMarkedSaysTheSessionEnded() async throws {
        let client = PhoneConsentClient()
        await client.enqueue(.consentGet, .bytes(try SessionEndedCorpus.bytes("phone-get-reply")))
        let card = try #require(try await client.elicitation(id: "el_1"))

        #expect(card.answeredOption?.label == "Allow once")
        #expect(card.executionReason == "session_ended")
        #expect(ElicitationCardPresentation.executionLine(card)
                == "Approved, but it didn't run: the Fonso's session ended first.")
        #expect(ElicitationCardPresentation.executionSymbol(card) == "xmark.circle")
        #expect(ElicitationScreen.isFinal(card))
    }
}

@MainActor @Suite(.serialized)
struct SpendingTrackerConsentTests {
    enum Limit: String, CaseIterable {
        case daily = "alfonso-limit"
        case monthly = "overall-limit"
    }

    private static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-requester-astrocyte-v1")
    nonisolated private static let filedAt = Date(timeIntervalSince1970: 10)
    private static let noAnswer = "The spend stays blocked while it exceeds the limit."

    private static func bytes(_ limit: Limit, _ sample: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent("\(limit.rawValue)-\(sample).json"))
    }

    @Test func samplesMatchTheirPinnedManifest() throws {
        let manifest = try Data(contentsOf: Self.directory.appendingPathComponent("SHA256SUMS"))
        #expect(ConsentPhoneCorpus.digest(manifest) == "4e8216abee58750c9720a3f1a842f79d8716695ad3ea8a6e7cbcd241bc4c0c33")
        var listed = Set<String>()
        for row in try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: " ")
            try #require(parts.count == 2)
            let name = String(parts[1])
            #expect(listed.insert(name).inserted)
            let bytes = try Data(contentsOf: Self.directory.appendingPathComponent(name))
            #expect(ConsentPhoneCorpus.digest(bytes) == String(parts[0]), "\(name) changed")
        }
        let actual = try FileManager.default.contentsOfDirectory(atPath: Self.directory.path)
        #expect(Set(actual) == listed.union(["SHA256SUMS"]))
        #expect(listed.count == 41)
    }

    private func pendingCard(_ limit: Limit, route: String, client: PhoneConsentClient,
                             store: ElicitationStore) async throws -> ElicitationRecord {
        await client.enqueue(.consentListPending, .bytes(try Self.bytes(limit, "\(route)-list-reply")))
        try #require(await store.refresh())
        #expect(store.unreadable.isEmpty)
        try #require(store.pending.count == 1)
        return try #require(store.pending.first)
    }

    @Test(arguments: Limit.allCases)
    func operatorReadsAgreeOnTheCardAndItsExpiry(_ limit: Limit) async throws {
        var local: ElicitationRecord?
        for route in ["desktop", "paired"] {
            let client = PhoneConsentClient()
            let store = ElicitationStore(clients: [client], now: { Self.filedAt })
            let card = try await pendingCard(limit, route: route, client: client, store: store)
            await client.enqueue(.consentGet, .bytes(try Self.bytes(limit, "\(route)-get-reply")))
            #expect(try await client.elicitation(id: card.elicitationID) == card)

            let watch = try Self.bytes(limit, "\(route)-watch")
            #expect(try JSONDecoder().decode(ConsentWatchNotice.self, from: watch).type == ConsentWatchNotice.changed)
            let item = try #require(JSONSerialization.jsonObject(with: watch) as? [String: Any])
            #expect(try ElicitationRecord(wire: #require(item["card"])) == card)

            #expect(card.isPending)
            #expect(card.title == "Spending limit reached")
            #expect(card.requesterName == "Spending Tracker")
            #expect(AskAsker.title(for: card, in: AgentCreatureDirectory()) == "Spending Tracker asks")
            #expect(card.facts.first?.label == (limit == .daily ? "Daily limit" : "Monthly limit"))
            #expect(card.options.map(\.id) == ["allow_once", "deny"])
            #expect(card.options.map(\.label) == ["Allow once", "Don't allow"])
            #expect(card.requirePresence)
            #expect(card.onExpiry == "deny")
            #expect(card.defaultOption?.id == "deny")
            #expect(card.expiresAtMs == 86_410_000)
            #expect(ElicitationCardPresentation.defaultLine(card) == Self.noAnswer)

            if let local { #expect(card == local) }
            else { local = card }
        }
    }

    private actor PresenceCheck: OperatorAuthenticating {
        let client: PhoneConsentClient
        private(set) var attempts = 0

        init(client: PhoneConsentClient) { self.client = client }

        func authenticate(action: OperatorAction) async throws {
            try #require(action == .approveConsent)
            #expect(await client.calls.allSatisfy { $0.method != "consent.answer" })
            attempts += 1
            if attempts == 1 { throw CancellationError() }
        }
    }

    @Test(arguments: Limit.allCases)
    func pairedApprovalRequiresPresenceBeforeItCanSettle(_ limit: Limit) async throws {
        let client = PhoneConsentClient()
        let check = PresenceCheck(client: client)
        let store = ElicitationStore(clients: [client], now: { Self.filedAt }, consentAuthenticator: check)
        let card = try await pendingCard(limit, route: "paired", client: client, store: store)
        let allow = try #require(card.option(id: "allow_once"))

        // The paired desktop capture leaves the presence check to Cingulate,
        // which sends operator.confirm to the computer on that route.
        let request = try #require(JSONSerialization.jsonObject(with: Self.bytes(limit, "paired-answer-request")) as? [String: Any])
        #expect(request["method"] as? String == "consent.answer")
        let params = try #require(request["params"] as? [String: String])
        #expect(params == ["choiceId": allow.id, "elicitationId": card.elicitationID])
        let confirm = try #require(JSONSerialization.jsonObject(with: Self.bytes(limit, "paired-operator-confirm")) as? [String: Any])
        #expect(confirm["op"] as? String == "operator.confirm")
        #expect(confirm["summary"] as? String == card.title)

        // The phone checks the device owner locally before sending its mark.
        await client.enqueue(.consentAnswer, .bytes(try Self.bytes(limit, "paired-answer-reply")))
        await store.tap(allow, on: card)
        #expect(await check.attempts == 1)
        #expect(await client.calls.allSatisfy { $0.method != "consent.answer" })
        #expect(store.pending == [card])

        await store.tap(allow, on: card)
        #expect(await check.attempts == 2)
        let answers = await client.calls.filter { $0.method == "consent.answer" }
        try #require(answers.count == 1)
        #expect(answers[0].params["elicitationId"] as? String == card.elicitationID)
        #expect(answers[0].params["choiceId"] as? String == "allow_once")
        #expect(answers[0].params["userPresence"] as? String == "verified")
        #expect(store.failure == nil)
        #expect(store.pending.isEmpty)
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(store.record(id: card.id)?.answeredOption?.label == "Allow once")
    }

    @Test(arguments: Limit.allCases)
    func pendingCardDrawsWithoutClippingInLightAndDark(_ limit: Limit) async throws {
        let client = PhoneConsentClient()
        let store = ElicitationStore(clients: [client], now: { Self.filedAt })
        let card = try await pendingCard(limit, route: "paired", client: client, store: store)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let output = try TestRenders.folder("spending-tracker-consent")

        for style in [UIUserInterfaceStyle.light, .dark] {
            let name = "\(limit.rawValue)-\(style == .light ? "light" : "dark")"
            let view = ElicitationCardView(store: store, record: card, clock: { Self.filedAt })
            let asker = AskAsker.resolve(card, in: AgentCreatureDirectory())
            window.overrideUserInterfaceStyle = style
            window.rootViewController = ApprovalCardTestHost(view, asker: asker)
            window.makeKeyAndVisible()
            view.refreshContent()
            window.layoutIfNeeded()
            #expect(view.bounds.width == 393)
            #expect(view.traitCollection.userInterfaceStyle == style)

            let capture = try UIKitComparison.capture(window)
            let text = UIKitComparison.visibleTexts(in: window)
            for expected in ["Spending Tracker asks", card.prompt, "Expires in 24 h", Self.noAnswer] {
                #expect(text.contains(expected), "\(name): missing \(expected)")
            }
            #expect(!text.contains { $0.contains("reserved:astrocyte") })
            let answerLabels = ["Allow once, then verify it’s you", "Don't allow"]
            for label in answerLabels {
                let button = try #require(capture.accessibility.first { $0.label == label }, "\(name): missing \(label)")
                #expect(button.traits & UIAccessibilityTraits.button.rawValue != 0)
                #expect(button.traits & UIAccessibilityTraits.notEnabled.rawValue == 0)
                let frame = try #require(button.frame)
                #expect(window.bounds.contains(frame) && !frame.isEmpty)
            }
            #expect(view.contentSize.height <= view.bounds.height, "\(name): card extends past its viewport")
            let cuts = UIKitComparison.truncations(in: window)
            #expect(cuts.isEmpty, "\(name): \(cuts.map(\.description))")
            if let output {
                try capture.png.write(to: output.appendingPathComponent("\(name).png"))
                try capture.writeAccessibility(to: output, named: name)
            }
        }
    }
}
