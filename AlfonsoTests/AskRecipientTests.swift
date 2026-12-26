import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso

/// A question that a Fonso asked another Fonso. The person can read it, whole,
/// but it's in none of their lists and nothing here answers it. When the other
/// Fonso passes it on, it's an ordinary question of theirs at once.
///
/// In Agent Coordination's recorded samples Birch asks and Ada is to answer.
@MainActor @Suite(.serialized)
struct AskRecipientTests {
    // MARK: Reading

    @Test func theSamplesAreTheRecordedOnes() throws {
        try AskRecipientSamples.folder.checkManifest()
    }

    @Test(arguments: [
        ("get-open", AskRecipientSamples.ada, String?.none, true),
        ("get-answered", AskRecipientSamples.ada, "agent_bbbbbbbb", false),
        ("get-ended", AskRecipientSamples.ada, nil, false),
        ("get-person", nil, nil, true),
    ])
    func aReadSaysWhoseQuestionItIs(_ name: String, recipient: AskRecipient?, answeredBy: String?, isPending: Bool) async throws {
        let asked = try AskRecipientSamples.folder.object(name, ["request", "params"])
        let computer = AskRecipientComputer(try AskRecipientSamples.reply(name))
        let requestID = try #require(asked["requestID"] as? String)
        let read = try #require(try await computer.askWithHireDecision(requestID: requestID))
        #expect(read.ask.question == "Should I continue?")
        #expect(read.ask.options?.map(\.label) == ["Continue", "Wait"])
        #expect(read.recipient == recipient)
        #expect(read.answeredBy == answeredBy)
        #expect(read.ask.isPending == isPending)
        // The phone sends what the sample's app did, and its own features.
        var sent = try #require(await computer.calls.first).params
        sent["clientFeatures"] = nil
        #expect(sent as NSDictionary == asked as NSDictionary)
    }

    /// An older computer passes over the member and answers `null`, as it did.
    @Test func anOlderComputerStillAnswersThatThereIsNone() async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-without-member"))
        #expect(try await computer.askWithHireDecision(requestID: "ask_hire") == nil)
        let model = AskListViewModel(client: computer)
        await model.resolveTranscriptAsk("ask_hire")
        #expect(model.closedTranscriptAsks == ["ask_hire"])
        #expect(model.recipient(of: "ask_hire") == nil)
    }

    /// Whatever stands there isn't the person, so nobody can answer it here.
    @Test(arguments: [
        (#"{"kind":"room","agentId":"agent_c"}"#, AskRecipient(agentID: "agent_c", name: nil)),
        (#"{"kind":"room"}"#, AskRecipient(agentID: "", name: nil)),
        (#""ada""#, AskRecipient(agentID: "", name: nil)),
        (#"{"kind":"agent","agentId":"agent_b","name":""}"#, AskRecipient(agentID: "agent_b", name: nil)),
        ("null", nil),
    ])
    func anyRecipientIsSomeoneElse(_ sent: String, recipient: AskRecipient?) async throws {
        let record = #"{"requestID":"ask_hire","question":"Go on?","askedAt":1,"recipient":\#(sent)}"#
        let model = AskListViewModel(client: AskRecipientComputer(Data(record.utf8)))
        let ask = try #require(await model.loadDetail(requestID: "ask_hire"))
        #expect(model.recipient(of: "ask_hire") == recipient)
        #expect(model.isOpen(ask) == (recipient == nil))
    }

    /// Only the paged read can say that the file is to be read only, so it's
    /// used even where the computer serves ranges.
    @Test func itsFilesAreReadWithTheMemberToo() async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-open"))
        let model = AskListViewModel(client: computer)
        _ = await model.loadDetail(requestID: "ask_hire")
        await model.fetchAttachment(requestID: "ask_hire", ref: .inline(0))
        let last = try #require(await computer.calls.last)
        #expect(last.method == FedOperation.askAttachmentContent.rawValue)
        #expect(last.params as NSDictionary == ["requestID": "ask_hire", "index": 0, "with_recipient": true] as NSDictionary)
        guard case .loaded = model.attachmentFetchState(requestID: "ask_hire", ref: .inline(0)) else {
            Issue.record("the file wasn't read")
            return
        }
    }

    // MARK: The engine

    @Test func itsInNoListAndNoCountAndRefusesEveryAction() async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-open"))
        let model = AskListViewModel(client: computer)
        // The last list was read while the question was still the person's.
        await computer.list([try AskRecipientSamples.passedOn()])
        await model.refresh()
        let listed = try #require(model.asks.first)
        model.armAnswer("Continue", requestID: listed.requestID, expectedRevision: 1)
        var dropped: [String] = []
        model.onAskSettled = { dropped.append($0) }

        let ask = try #require(await model.loadDetail(requestID: "ask_hire"))
        #expect(model.recipient(of: "ask_hire") == AskRecipientSamples.ada)
        #expect(model.liveRecord(for: "ask_hire") == ask, "the card in the chat has nothing to show")
        #expect(model.asks.isEmpty && dropped == ["ask_hire"])
        #expect(!model.isOpen(ask) && !model.canAnswer(ask))
        #expect(model.isLocallyCompleted("ask_hire"), "how it goes on would be announced")

        await model.refreshDismissAvailability(requestID: "ask_hire")
        await model.refreshClarificationAvailability(requestID: "ask_hire")
        await model.refreshParkingAvailability(requestID: "ask_hire")
        let before = await computer.calls.count
        for _ in 0..<2 {
            #expect(await model.submitAnswer("Continue", requestID: "ask_hire", expectedRevision: 1) == nil)
            #expect(await model.submitForm(ask) == nil)
            #expect(await model.submitHireDecision("Approve", ask: ask) == nil)
            #expect(await model.dismissAsk(requestID: "ask_hire", askerSessionID: ask.askerSessionID, expectedRevision: 1) == false)
            #expect(await model.requestClarification(requestID: "ask_hire", requestText: "Why?") == nil)
            #expect(await model.changeParking(.park(note: nil), for: ask) == false)
        }
        #expect(!model.beginPhotoPreparation(requestID: "ask_hire"))
        #expect(model.armedAnswer == nil && model.armedDismissal == nil && model.armedForm == nil)
        #expect(model.status(for: "ask_hire") == .idle)
        #expect(await computer.calls.count == before, "something was sent for it")
    }

    /// The copy the Fonso passed on has its note to the person, but the
    /// revision and the time of the one before.
    @Test(arguments: [false, true])
    func itsAnOrdinaryQuestionOnceTheRecipientIsGone(byTheList: Bool) async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-open"))
        let model = AskListViewModel(client: computer)
        await model.refresh()
        let opened = try #require(await model.loadDetail(requestID: "ask_hire"))
        // Its computer once found no such question, and its end was heard of.
        model.applyLiveResolution(requestID: "ask_hire", record: nil)

        let passedOn = try AskRecipientSamples.passedOn()
        if byTheList {
            await computer.list([passedOn])
            await model.refresh()
            #expect(model.asks.map(\.requestID) == ["ask_hire"])
        } else {
            await computer.serve(passedOn)
            _ = await model.loadDetail(requestID: "ask_hire")
        }
        #expect(model.recipient(of: "ask_hire") == nil)
        #expect(!model.isLocallyCompleted("ask_hire"), "the person's own question would stay silent")
        let shown = model.currentRecord(opened: opened, detail: opened)
        #expect(shown.context?.contains("Please decide whether Birch should continue.") == true)
        #expect(model.isOpen(shown) && model.canAnswer(shown))

        _ = await model.submitAnswer("Continue", requestID: "ask_hire", expectedRevision: 1)
        _ = await model.submitAnswer("Continue", requestID: "ask_hire", expectedRevision: 1)
        #expect(await computer.calls.contains { $0.method == FedOperation.askPersistAnswer.rawValue })
    }

    /// The computer refuses an answer because the question isn't the person's
    /// any more. That isn't its end, so it opens when it comes back to them.
    /// With several computers the answer isn't sent a second time either.
    @Test(arguments: [false, true])
    func aRefusedAnswerDoesntCloseItForLater(severalComputers: Bool) async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.passedOn())
        let other = AskRecipientComputer(Data("null".utf8))
        let model = AskListViewModel(clients: severalComputers ? [computer, other] : [computer])
        await computer.list([try AskRecipientSamples.passedOn()])
        await model.refresh()
        await computer.serve(try AskRecipientSamples.reply("get-open"))
        await computer.list([])
        await computer.refuseAnswers()
        for _ in 0..<2 { _ = await model.submitAnswer("Continue", requestID: "ask_hire", expectedRevision: 1) }
        #expect(model.recipient(of: "ask_hire") == AskRecipientSamples.ada)
        #expect(model.actionNotice == nil, "the page would call it closed")
        #expect(await computer.calls.count { $0.method == FedOperation.askPersistAnswer.rawValue } == 1)

        await computer.list([try AskRecipientSamples.passedOn()])
        await model.refresh()
        #expect(model.asks.first.map(model.isOpen) == true)
    }

    /// A read sent before the question was passed on can arrive after the list
    /// that has it. It doesn't take the question away again.
    @Test func aSlowReadDoesntTakeItFromThePerson() async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-open"))
        let model = AskListViewModel(client: computer)
        _ = await model.loadDetail(requestID: "ask_hire")
        await computer.holdReads()
        let slow = Task { _ = await model.loadDetail(requestID: "ask_hire") }
        #expect(await WatchTestSupport.eventually { await computer.heldReads == 1 })
        await computer.list([try AskRecipientSamples.passedOn()])
        await model.refresh()
        await computer.releaseReads()
        await slow.value
        #expect(model.recipient(of: "ask_hire") == nil)
        #expect(model.asks.first.map(model.isOpen) == true)
        #expect(model.liveRecord(for: "ask_hire")?.context?.contains("Please decide") == true)
    }

    /// A card in a chat reads its question again while it's open, because no
    /// list tells when the other Fonso has answered.
    @Test func aCardLearnsOfTheOtherFonsosAnswer() async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-open"))
        let model = AskListViewModel(client: computer)
        await model.resolveTranscriptAsk("ask_hire")
        #expect(model.liveRecord(for: "ask_hire")?.isPending == true)
        await computer.serve(try AskRecipientSamples.reply("get-answered"))
        await model.resolveTranscriptAsk("ask_hire")
        #expect(model.liveRecord(for: "ask_hire")?.answer == "Continue")
        #expect(model.answererID(of: "ask_hire") == "agent_bbbbbbbb")
        let reads = await computer.calls.count
        await model.resolveTranscriptAsk("ask_hire")
        #expect(await computer.calls.count == reads)
    }

    // MARK: Notices

    /// Nothing about it is announced while it lies with the other Fonso. Its
    /// arrival at the person is, although an open page has read it before.
    @Test func itsSilentUntilItsThePersons() async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-open"))
        let model = AskListViewModel(client: computer)
        let toasts = ToastCenter(lifetime: .seconds(600))
        let hub = LiveUpdateHub(toasts: toasts)
        hub.setActive(true)
        hub.attach(store: model)
        await hub.deliverAndWait(.askAppeared(requestID: "ask_hire", eventAtMs: 1_001))
        #expect(model.recipient(of: "ask_hire") != nil)
        #expect(toasts.current == nil)

        hub.focus("ask_hire", openedPending: true)
        await hub.pollFocusedAsk("ask_hire")
        hub.defocus("ask_hire")

        await computer.serve(try AskRecipientSamples.passedOn())
        await hub.deliverAndWait(.askAppeared(requestID: "ask_hire", eventAtMs: 1_001))
        #expect(model.recipient(of: "ask_hire") == nil)
        #expect(toasts.presentations == 1, "the person's own question stayed silent")
    }

    /// An open page of the person's own question closes when it's answered
    /// elsewhere. This one stays, and shows what the other Fonso answered.
    @Test func itsOpenPageStaysWhenTheOtherFonsoAnswers() async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-open"))
        let model = AskListViewModel(client: computer)
        let toasts = ToastCenter(lifetime: .seconds(600))
        let hub = LiveUpdateHub(toasts: toasts)
        hub.setActive(true)
        hub.attach(store: model)
        _ = await model.loadDetail(requestID: "ask_hire")
        hub.focus("ask_hire", openedPending: true)
        await computer.serve(try AskRecipientSamples.reply("get-answered"))
        await hub.pollFocusedAsk("ask_hire")
        #expect(model.goneAsk == nil && toasts.current == nil)
        #expect(model.liveRecord(for: "ask_hire")?.answer == "Continue")
    }

    // MARK: The page

    @Test(arguments: [
        ("get-open", ["Birch asked Ada, not you. Ada answers it.", "Should I continue?", "Checks are green.", "OPTIONS", "Continue", "Wait"]),
        ("get-answered", ["Birch asked Ada, not you.", "Should I continue?", "Checks are green.", "Ada answered", "Answer", "Continue"]),
        ("get-ended", ["Birch asked Ada, not you.", "Should I continue?", "Checks are green.", "Cancelled",
                       "It was cancelled before Ada answered."]),
    ])
    func itsPageHasNothingToAnswerWith(_ name: String, words: [String]) async throws {
        let page = try await page(AskRecipientSamples.reply(name), directory: Self.directory())
        let shown = Self.words(in: page)
        for text in words { #expect(shown.contains(text), "\(name) lacks \(text)") }
        #expect(Self.controls(in: page).isEmpty, "\(name) has something to press or to type in")
        let line = try #require(Self.views(in: page).first { $0.accessibilityIdentifier == "ask-recipient" } as? UILabel)
        var pictures = 0
        let text = try #require(line.attributedText)
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if value != nil { pictures += 1 }
        }
        #expect(pictures == 2, "each Fonso's picture stands before its name")
        #expect(page.pageSections.first?.id == .recipient)
    }

    @Test func withoutANameItSpeaksOfAnotherFonso() async throws {
        let open = try AskRecipientSamples.change("get-open") {
            $0["recipient"] = ["kind": "agent", "agentId": "agent_bbbbbbbb"]
            $0["blocking"] = true
            $0["defaultDecision"] = "I continue."
            $0["materialDamage"] = true
        }
        let shown = Self.words(in: try await page(open, directory: Self.directory(knowsAda: false)))
        #expect(shown.contains("Birch asked another Fonso, not you."))
        #expect(shown.contains("Stopped until the other Fonso answers"))
        #expect(shown.contains("IF THE OTHER FONSO DOESN'T ANSWER"))
        #expect(shown.contains("Waits for the other Fonso — material damage never auto-proceeds."))
        let ended = try AskRecipientSamples.change("get-ended") { $0["recipient"] = ["kind": "agent", "agentId": "agent_bbbbbbbb"] }
        #expect(Self.words(in: try await page(ended, directory: Self.directory(knowsAda: false)))
            .contains("It was cancelled before the other Fonso answered."))
    }

    /// A form's questions stand there with their choices, and the page gets
    /// its fields, with a draft to fill them, once the form is the person's.
    @Test func aFormIsReadOnlyUntilItsThePersons() async throws {
        let form = try AskRecipientSamples.change("get-open") { fields in
            fields["answerKind"] = "form"
            fields["options"] = nil
            fields["revision"] = 1
            fields["round"] = 1
            fields["rounds"] = [["round": 1, "questions": [
                ["id": "when", "kind": "single", "title": "When?", "recommended": "now",
                 "options": [["id": "now", "label": "Now"], ["id": "later", "label": "Later"]]],
                ["id": "note", "kind": "text", "title": "A note?", "recommended": "None needed"],
            ]]]
        }
        let computer = AskRecipientComputer(form)
        let model = AskListViewModel(client: computer)
        let page = try await page(on: model, directory: Self.directory())
        for text in ["QUESTIONS", "When?", "Now", "Later", "A note?", "None needed"] {
            #expect(Self.words(in: page).contains(text), "it lacks \(text)")
        }
        #expect(Self.controls(in: page).isEmpty && model.formDrafts.isEmpty)

        await computer.serve(try HireDecisionFixture.rewrite(form) { $0["recipient"] = nil })
        _ = await model.loadDetail(requestID: "ask_hire")
        #expect(model.formDrafts["ask_hire"] != nil)
        #expect(await WatchTestSupport.eventually { page.formRows != nil && !Self.controls(in: page).isEmpty })
    }

    @Test func anOpenPageTurnsIntoTheOrdinaryOne() async throws {
        let computer = AskRecipientComputer(try AskRecipientSamples.reply("get-open"))
        let model = AskListViewModel(client: computer)
        let page = try await page(on: model, directory: Self.directory())
        #expect(Self.controls(in: page).isEmpty)
        await computer.serve(try AskRecipientSamples.passedOn())
        _ = await model.loadDetail(requestID: "ask_hire")
        #expect(await WatchTestSupport.eventually { page.pageSections.contains { $0.id == .dismiss } })
        #expect(page.pageSections.map(\.id) == [.opening, .options, .freeText, .clarification, .dismiss])
        #expect(Self.words(in: page).contains { $0.contains("Please decide whether Birch should continue.") })
        #expect(!Self.words(in: page).contains { $0.contains("not you") })
    }

    private func page(_ record: Data, directory: AgentCreatureDirectory) async throws -> AskDetailView {
        try await page(on: AskListViewModel(client: AskRecipientComputer(record)), directory: directory)
    }

    /// `model` reads the question first, as the screen that opens the page does.
    private func page(on model: AskListViewModel, directory: AgentCreatureDirectory) async throws -> AskDetailView {
        let ask = try #require(await model.loadDetail(requestID: "ask_hire"))
        let page = AskDetailView(model: model, ask: ask, sceneState: .background)
        page.referenceDirectory = directory
        page.loadViewIfNeeded()
        page.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        page.view.layoutIfNeeded()
        return page
    }

    private static func directory(knowsAda: Bool = true) -> AgentCreatureDirectory {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
        let directory = AgentCreatureDirectory()
        directory.update([("agent_aaaaaaaa", "Birch"), ("agent_bbbbbbbb", "Ada")].prefix(knowsAda ? 2 : 1).map { id, name in
            .init(agentID: id, name: name, harness: "opencode", session: "ses_" + name, creature: picture)
        })
        return directory
    }

    private static func views(in page: AskDetailView) -> [UIView] {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        return all(page.view)
    }

    private static func words(in page: AskDetailView) -> [String] {
        views(in: page).compactMap { view in
            if let label = view as? UILabel { return label.accessibilityLabel ?? label.text }
            return (view as? UITextView)?.text
        }
    }

    private static func controls(in page: AskDetailView) -> [UIView] {
        views(in: page).filter { $0 is UIControl || $0 is MentionTextBoxView || ($0 as? UITextView)?.isEditable == true }
    }
}

enum AskRecipientSamples {
    static let folder = ServedSampleFolder(
        name: "ask-recipient-v1-pretag", manifest: "4c73af5f04254645e6281776af1a2d60c3f0d39c7d105b8c167f0c9844dab897")
    static let ada = AskRecipient(agentID: "agent_bbbbbbbb", name: "Ada")

    /// The recorded reply, as the phone's transport hands it on. The question
    /// has the same id in each, so that one can follow on the other.
    static func reply(_ name: String) throws -> Data {
        let reply = try ServedSampleFolder.bytes(folder.object(name, ["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.askGet.rawValue)
        guard name != "get-without-member" else { return body }
        return try HireDecisionFixture.rewrite(body) { $0["requestID"] = "ask_hire" }
    }

    /// The question after Ada passed it on to the person.
    static func passedOn() throws -> Data { try reply("get-person") }

    static func change(_ name: String, _ change: (inout [String: Any]) -> Void) throws -> Data {
        try HireDecisionFixture.rewrite(reply(name), with: change)
    }
}

/// Serves one question and a list, and records every call.
private actor AskRecipientComputer: ManagementClient {
    struct Call: @unchecked Sendable {
        let method: String
        var params: [String: Any]
    }

    private var record: Data
    private var pending: [Data] = []
    private var holds = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var refuses = false
    private(set) var calls: [Call] = []

    init(_ record: Data) { self.record = record }

    var heldReads: Int { waiting.count }

    func serve(_ record: Data) { self.record = record }
    func list(_ records: [Data]) { pending = records }
    func refuseAnswers() { refuses = true }
    func holdReads() { holds = true }
    func releaseReads() {
        holds = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(Call(method: method, params: params))
        switch method {
        case FedOperation.askGet.rawValue:
            let served = record
            if holds { await withCheckedContinuation { waiting.append($0) } }
            return served
        case FedOperation.askListPendingForUser.rawValue:
            return Data("[\(pending.map { String(decoding: $0, as: UTF8.self) }.joined(separator: ","))]".utf8)
        case FedOperation.askAttachmentContent.rawValue:
            return Data(#"{"requestID":"ask_hire","index":0,"title":"a.txt","mime":"text/plain","byteCount":2,"contentB64":"aGk="}"#.utf8)
        case FedOperation.askPersistAnswer.rawValue where refuses:
            return Data(#"{"ok":false,"code":"not_found"}"#.utf8)
        case FedOperation.askPersistAnswer.rawValue:
            return Data(#"{"ok":true,"request":\#(String(decoding: record, as: UTF8.self))}"#.utf8)
        default:
            throw ManagementCallError(message: "Unexpected call: \(method)")
        }
    }
}
