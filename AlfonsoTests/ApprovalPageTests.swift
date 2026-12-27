import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// Opens a request through ApprovalDesk and sends taps tied to the page and choices that it showed.
@MainActor
final class OpenApprovalForTest {
    let desk: ApprovalDesk
    let request: ApprovalDesk.Request
    let entry = SealedTextEntry()
    private var firstVisibleAt: ContinuousClock.Instant?

    init(_ card: ElicitationRecord, in store: ElicitationStore) {
        if store.fixtureComputerNames.isEmpty {
            store.fixtureComputerNames = (0...card.computer).map { "Test computer \($0 + 1)" }
        }
        desk = store.desk
        request = store.deskRequest(for: card)
        desk.isInFront = { true }
        desk.show(request, card: card.served, entry: entry)
    }

    func close() { desk.close(entry) }

    func ready(_ option: String? = nil) async throws -> ApprovalMachine.Page {
        try #require(await WatchTestSupport.eventually {
            guard self.desk.open == self.request, let page = self.desk.showing.page, case .open = page.state else { return false }
            let now = ContinuousClock.now
            if self.firstVisibleAt == nil { self.firstVisibleAt = now }
            // The rules give the reader time with the page before taking a tap.
            guard now - (self.firstVisibleAt ?? now) >= .milliseconds(700) else { return false }
            guard let option else { return true }
            return page.options.contains { $0.id == option && $0.isReady }
        })
        return try #require(desk.showing.page)
    }

    func tap(_ id: String, on page: ApprovalMachine.Page) {
        desk.tell(.tap(.init(version: page.version, choices: page.choices, option: id)))
    }
}

@MainActor
func expectSharedApprovalScreen(_ card: ElicitationRecord, in store: ElicitationStore) {
    store.apply(page: .init(records: [card], unreadable: []))
    let screen = ElicitationScreen(elicitationID: card.id, store: store)
    screen.loadViewIfNeeded()
    #expect(screen.view.subviews.contains { $0 is ApprovalPageView })
    #expect(!screen.view.subviews.contains { $0 is RecoveryPasskeyPhoneCardView })
    #expect(store.desk.open == nil)
}

/// The page of a request, drawn from what the shared rules say about recorded cards. What a card means is tested in `alfonso-rules`; here
/// it's whether everything that they say stands on the page, and whether a tap says the right thing back.
@MainActor @Suite(.serialized)
struct ApprovalPageTests {
    typealias Rules = ApprovalMachine

    /// The rules and the page of one card on a computer called Studio, one second after the card was made. Every tap goes through the rules, as
    /// in the app.
    @MainActor final class Phone {
        let machine: Rules, id: String, card: Data
        private(set) var steady: Int64 = 5_000_000
        private let openedAt: Int64
        private var showing = ApprovalDriver.Showing()
        private(set) var told: [Rules.Event] = []
        private(set) var asked: [Rules.Action] = []
        private(set) var signsFor: Rules.SignsFor?
        private let openText: (Rules.Call) -> Rules.TextEnd?
        var readCard: ((Rules.Call) -> Rules.Reading)?
        var respondsToReadActions = true
        var isInSight = true
        private(set) var view: ApprovalPageView!

        init(_ card: Data, computer: String = "Studio", at nowMs: Int64? = nil, factsExpanded: Bool = false,
             fonsos: [String: String] = [:], projects: [String: String] = [:],
             languages: [String] = ["en"], ownerCheck: DeviceOwnerCheck = .faceID, directory: AgentCreatureDirectory = .shared, ownDevice: String? = nil, vault: String? = nil,
             openText: @escaping (Rules.Call) -> Rules.TextEnd? = { _ in .failed }) throws {
            let wire = try #require(try JSONSerialization.jsonObject(with: card) as? [String: Any])
            (self.card, id) = (card, wire["elicitationId"] as? String ?? "")
            openedAt = nowMs ?? ((wire["createdAtMs"] as? NSNumber)?.int64Value ?? 0) + 1_000
            self.openText = openText
            machine = try Rules(now: .init(steady: steady, real: openedAt))
            _ = try machine.know(.init(languages: languages, device: .iphone, check: ownerCheck.inWords, computers: ["studio": computer], fonsos: fonsos,
                                       projects: projects))
            view = ApprovalPageView(actions: .init(tell: { [weak self] in self?.tell($0) }), now: { [weak self, instant = now] in self?.now ?? instant }, directory: directory,
                                    ownerCheck: ownerCheck, factsExpanded: factsExpanded)
            view.isInSight = { [weak self] in self?.isInSight == true }
            let names = Rules.Names(computer: computer, vaults: vault.map { [.init(id: $0, name: computer)] } ?? [],
                                    computers: .init(thisComputer: .notKnown, thisVault: vault, ownNames: [],
                ownFonsos: fonsos.map { .init(agentID: $0.key, name: $0.value) }))
            tell(.appProof(computer: "studio", proof: .proven))
            tell(.open(.init(computer: "studio", id: id, card: .init(computer: "studio", card: card, age: age), names: names, ownDevice: ownDevice)))
            told = []
        }

        convenience init(_ record: ElicitationRecord, computer: String = "Studio", at nowMs: Int64? = nil,
                         factsExpanded: Bool = false, ownerCheck: DeviceOwnerCheck = .faceID, ownDevice: String? = nil) throws {
            try self.init(#require(record.served?.json), computer: computer, at: nowMs, factsExpanded: factsExpanded, ownerCheck: ownerCheck, ownDevice: ownDevice)
        }

        var now: Rules.Now { .init(steady: steady, real: openedAt + steady - 5_000_000) }
        var age: Rules.Age { .init(asked: steady, clockAhead: 0) }
        var page: Rules.Page? { showing.page }
        var words: ApprovalWords.Page? { showing.words }
        var readableText: ApprovalDriver.ReadableText? { showing.text }

        func tap(_ option: String) throws {
            let shown = try #require(page)
            tell(.tap(.init(version: shown.version, choices: shown.choices, option: option)))
        }

        /// Read the current page before pressing, then read the confirmation if there is one.
        func press(_ option: String) throws {
            advance(1_000)
            try tap(option)
            if page?.options.contains(where: { $0.id == option && $0.isArmed }) == true {
                advance(1_000)
                try tap(option)
            }
        }

        /// Type into the field, then press the offered button after reading the page.
        /// A choice that needs confirmation first gets a tap with no field value.
        func requestSeal(for option: String = "allow_once", bytes: Int) throws
            -> (version: UInt64, key: Data, info: Data, maxBytes: Int) {
            let field = try #require(page?.what?.field)
            tell(.fieldChanged(version: field.version, bytes: UInt(bytes)))
            advance(1_000)
            if try #require(page?.options.first { $0.id == option }).takesTwoTaps {
                try tap(option)
                advance(1_000)
                try #require(page?.options.first { $0.id == option }?.isArmed == true)
            }
            let shown = try #require(page)
            let before = asked.count
            tell(.send(.init(version: shown.version, choices: shown.choices, option: option)))
            guard asked.count > before, case let .seal(version, key, info, maxBytes)? = asked.last else {
                Issue.record("Pressing the field's answer did not request sealing")
                throw CocoaError(.coderInvalidValue)
            }
            return (version, key, info, Int(clamping: maxBytes))
        }

        func receive(_ card: Data) {
            tell(.came(.init(computer: "studio", card: card, age: age)))
        }

        func mayLeave(_ answer: UInt64) -> Bool {
            (try? machine.mayLeave(answer: answer)) == true
        }

        func advance(_ milliseconds: Int64) {
            steady += milliseconds
            tell(.tick)
        }

        /// Some negative tests submit a previous page's token on purpose. The bridge may decline
        /// that token before the rules see it; the test still has to check that no answer leaves.
        func tellObsolete(_ event: Rules.Event) {
            deliver(event, allowingObsoleteToken: true)
        }

        func tell(_ event: Rules.Event) {
            deliver(event, allowingObsoleteToken: false)
        }

        private func deliver(_ event: Rules.Event, allowingObsoleteToken: Bool) {
            told.append(event)
            do {
                let reply = try machine.handle(event, now: now)
                signsFor = reply.signsFor
                if !reply.isSamePage { (showing.page, showing.words) = (reply.page, reply.words) }
                asked += reply.actions
                for case let .showText(number, paragraphs) in reply.actions { showing.text = .init(number: number, paragraphs: paragraphs) }
                if case let .here(number, _)? = showing.page?.text?.is, number == showing.text?.number {} else { showing.text = nil }
                view.show(showing)
                if respondsToReadActions {
                    for case let .read(number, call) in reply.actions { tell(.read(number: number, end: readCard?(call) ?? .answered(body: card, age: age))) }
                }
                for case let .openText(number, call) in reply.actions {
                    if let end = openText(call) { tell(.textCame(number: number, end: end)) }
                }
            } catch {
                if allowingObsoleteToken, case .badRequest(let part) = error,
                   ["version", "choices", "number"].contains(part) { return }
                // The bridge reports schema names, never any of the approval's contents.
                let failure = switch error {
                case .badRequest(let part): "bad request: \(part)"
                case .notStarted: "not started"
                case .panicked: "panicked"
                case .ended: "ended"
                case .unreadableReply: "unreadable reply"
                }
                Issue.record("the rules failed on \(id): \(failure)")
            }
        }
    }

    private static let cards = Result { try RecordedApprovalCards.cards() }

    /// The first open card of a recording.
    private static func sample(_ file: String) throws -> Data {
        try #require(try RecordedApprovalCards.cards(in: file).first, "no open card in \(file)").data
    }

    private func onScreen(_ phone: Phone, category: UIContentSizeCategory = .large, size: CGSize = .init(width: 402, height: 874),
                          _ body: @MainActor (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(ApprovalCardTestHost(phone.view), in: window)
        window.layoutIfNeeded()
        try await body(window)
    }

    private func buttons(_ phone: Phone) -> [AskPageButton] { all(AskPageButton.self, in: phone.view) }

    private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func button(_ start: String, on phone: Phone) throws -> AskPageButton {
        try #require(buttons(phone).first { $0.accessibilityLabel?.hasPrefix(start) == true }, "no button begins with \(start)")
    }

    private func texts(_ phone: Phone) -> [String] {
        all(UILabel.self, in: phone.view).compactMap { $0.attributedText?.string ?? $0.text }
            + all(UITextView.self, in: phone.view).compactMap(\.text)
    }

    // MARK: What stands on the page

    /// Every answer of every recorded card is on the page with its whole text, at the ordinary and at the largest size. A run with
    /// `TEST_RUNNER_MOCK_RENDER_DIR` keeps the pictures.
    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func everyRecordedCardIsDrawnInFull(category: UIContentSizeCategory) async throws {
        let folder = try TestRenders.folder("approval-page")
        let cards = try Self.cards.get()
        #expect(cards.count >= 100)
        for card in cards {
            let phone = try Phone(card.data)
            guard let page = phone.page, let words = phone.words, case .open = page.state else { continue }
            let probe = phone.view.sizeThatFitsWidth(402, category: category)
            try await onScreen(phone, category: category, size: .init(width: 402, height: max(874, min(probe + 200, 9_000)))) { window in
                let drawn = texts(phone).joined(separator: "\n")
                if let prompt = page.what?.prompt?.text, words.question == nil {
                    #expect(drawn.contains(prompt) || drawn.contains(page.what?.title?.text ?? prompt), "\(card.name): the question is missing")
                }
                for (offer, said) in zip(page.options, words.options) where !offer.isDangerous {
                    let title = said.title.map { ApprovalText(now: phone.now).plain($0) } ?? offer.label.text
                    #expect(buttons(phone).contains { $0.accessibilityLabel?.hasPrefix(title) == true }, "\(card.name): no button for \(offer.id)")
                }
                // Nobody can allow what they can't see, so nothing that a yes allows is folded up.
                let readable = drawn + all(UITextView.self, in: phone.view).map(\.text).joined(separator: "\n")
                let allowed = (page.what?.facts.map(\.value.text) ?? []) + [page.what?.explanation?.text.text, page.what?.source?.text.text,
                    page.what?.tool?.command?.text, page.what?.tool?.covers?.text].compactMap { $0 } + (page.what?.tool?.paths.map(\.text) ?? [])
                for text in allowed where !text.isEmpty { #expect(readable.contains(text), "\(card.name): “\(text.prefix(60))” isn't on the page") }
                window.layoutIfNeeded()
                let cut = UIKitComparison.truncations(in: window)
                #expect(cut.isEmpty, "\(card.name): \(cut.map(\.text))")
                if let folder, category == .large {
                    let name = card.name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "#", with: "").replacingOccurrences(of: ".json", with: "")
                    try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
                }
            }
        }
    }

    /// The computer sends the facts of its sentences beside them, for an app that writes them itself. This one doesn't yet, so nothing changes.
    @Test(arguments: ["app-list", "automation-app", "password-app", "picks-app", "plugin-app", "plugin-app-without-signing", "spending-app",
                      "spending-refiled-app"])
    func theFactsOfACardsTextsChangeNothing(_ name: String) throws {
        let folder = SignedSample.fixtures.appendingPathComponent("card-words-v1/cards.json")
        let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder)) as? [String: Any])
        let result = try #require(((all[name] as? [String: Any])?["reply"] as? [String: Any])?["result"] as? [String: Any])
        let cards = result["records"] as? [[String: Any]] ?? [result]
        #expect(cards.contains { $0["words"] != nil })
        for card in cards {
            let phones = try [card, card.filter { $0.key != "words" }].map { try Phone(JSONSerialization.data(withJSONObject: $0)) }
            #expect(phones[0].words != nil && phones[0].words == phones[1].words)
            #expect(phones[0].page?.options.isEmpty == false && phones[0].page?.options.map(\.id) == phones[1].page?.options.map(\.id))
        }
    }

    /// A folder stands in the path of every file in it, and that alone names it nowhere.
    @Test func aFolderThatOnlyAFilesPathContainsIsNamedOnItsOwn() async throws {
        var wire = try #require(JSONSerialization.jsonObject(with: Self.sample("tool-permission-v1/phone-get-escalated-reply.json")) as? [String: Any])
        wire["paths"] = ["/example/orchard/notes.txt", "/example/orchard"]
        wire["facts"] = [["label": "File", "value": "/example/orchard/notes.txt"]]
        let phone = try Phone(JSONSerialization.data(withJSONObject: wire))
        try await onScreen(phone) { _ in
            let lines = all(UITextView.self, in: phone.view).map(\.text)
            #expect(lines.contains("/example/orchard"))
            #expect(lines.filter { $0 == "/example/orchard/notes.txt" }.count == 1)
        }
    }

    /// The computer gives the person more time, and nothing else changes.
    @Test func aCountdownFollowsANewDeadline() async throws {
        var wire = try #require(JSONSerialization.jsonObject(with: Self.sample("phone-ordinary-cards-v1/consent.json")) as? [String: Any])
        let created = try #require((wire["createdAtMs"] as? NSNumber)?.int64Value)
        wire["expiresAtMs"] = created + 5 * 60_000
        let phone = try Phone(JSONSerialization.data(withJSONObject: wire))
        try await onScreen(phone) { window in
            @MainActor func left() -> String? { all(ApprovalClockLine.self, in: phone.view).compactMap(\.accessibilityLabel).first }
            let before = try #require(left())
            wire["expiresAtMs"] = created + 3 * 3_600_000
            phone.receive(try JSONSerialization.data(withJSONObject: wire))
            window.layoutIfNeeded()
            let after = try #require(left())
            #expect(before != after, "\(after)")
        }
    }

    // MARK: Taps

    @Test(arguments: ["settings", "saved key"])
    func anUnreadableSpecializedInputCanOnlySendThePlainNo(_ kind: String) async throws {
        var wire: [String: Any]
        if kind == "settings" {
            let recording = ServedSampleFolder(name: "config-plan-v1", manifest: "7050c048711e1ce5a7816a50338d24de1864dff8d7968501bf6c7cd811658fd3")
            let reply = try recording.object("phone-get", ["reply"])
            wire = try #require(reply["result"] as? [String: Any])
        } else {
            wire = try SecretUseSamples.singleObject()
        }
        wire["inputs"] = ["this shape can't be read"]
        let record = try ElicitationRecord(wire: wire)
        try #require(record.inputsUnreadable)
        let no = try #require(record.soleOrdinaryOption(effect: .decline))
        let phone = try Phone(record)
        phone.advance(1_000)
        try await onScreen(phone) { _ in
            let page = try #require(phone.page)
            #expect(page.options.map(\.id) == [no.id])
            let choices = buttons(phone).filter(\.isEnabled)
            try #require(choices.count == 1)
            try #require(choices.first).sendActions(for: .touchUpInside)
            let calls: [Rules.Call] = phone.asked.compactMap {
                if case let .answer(_, call, _, _, _) = $0 { return call }
                return nil
            }
            try #require(calls.count == 1)
            let call = try #require(calls.first)
            #expect(call.operation == FedOperation.consentAnswer.rawValue)
            let params = try #require(JSONSerialization.jsonObject(with: Data(call.params.utf8)) as? [String: Any])
            let bare = params.filter { $0.key != ElicitationWireKeys.paramClientFeatures }
            var expected: [String: Any] = ["elicitationId": record.elicitationID, "choiceId": no.id]
            // Settings can be asked again under the same id, so the answer says which time it is for.
            if kind == "settings" { expected["expectedRound"] = wire["round"] ?? 0 }
            #expect(bare as NSDictionary == expected as NSDictionary)
        }
    }

    @Test func newMediaTermsBringTheFactsBackIntoView() async throws {
        var wire = try SpendingMediaCardTests.served(.defaultAsk)
        let phone = try Phone(JSONSerialization.data(withJSONObject: wire), at: 10_000)
        try await onScreen(phone, size: .init(width: 402, height: 420)) { window in
            @MainActor func modelIsVisible() throws -> Bool {
                window.layoutIfNeeded()
                let label = try #require(all(UILabel.self, in: phone.view).first { $0.text == "Model" })
                let frame = label.convert(label.bounds, to: phone.view)
                return phone.view.bounds.contains(frame)
            }
            let bottom = phone.view.contentSize.height - phone.view.bounds.height
            try #require(bottom > 0)
            phone.view.setContentOffset(.init(x: 0, y: bottom), animated: false)
            let isStillVisible = try modelIsVisible()
            try #require(!isStillVisible)
            let before = phone.view.contentOffset.y
            phone.tell(.came(.init(computer: "studio", card: phone.card, age: phone.age)))
            phone.advance(1_000)
            window.layoutIfNeeded()
            #expect(phone.view.contentOffset.y == before)

            var scope = try #require(wire["scope"] as? [String: Any])
            var media = try #require(scope["media"] as? [String: Any])
            media["max_cost_nanos"] = 1_680_000_001
            scope["media"] = media
            wire["scope"] = scope
            phone.tell(.came(.init(computer: "studio", card: try JSONSerialization.data(withJSONObject: wire), age: phone.age)))
            #expect(try modelIsVisible(), "the revised terms stayed off-screen")
        }
    }

    /// The tap names the page that the person saw, so one that comes late can't answer something else.
    @Test func aTapNamesThePageThatWasSeen() async throws {
        let phone = try Phone(Self.sample("phone-ordinary-cards-v1/consent.json"))
        let page = try #require(phone.page), decline = try #require(page.options.first { !$0.allows })
        phone.advance(1_000)
        try await onScreen(phone) { _ in
            let version = try #require(phone.page).version
            let button = try button(decline.label.text, on: phone)
            button.sendActions(for: .touchUpInside)
            guard case let .tap(tap)? = phone.told.last(where: { if case .tap = $0 { true } else { false } }) else { return #expect(Bool(false), "nothing was tapped") }
            #expect(tap.option == decline.id && tap.version == version)
            guard case .answer? = phone.asked.last else { return #expect(Bool(false), "the answer didn't leave") }
            guard case .sending? = phone.page?.state else { return #expect(Bool(false), "the page doesn't say that it's sending") }
            #expect(buttons(phone).allSatisfy { !$0.isEnabled || $0.accessibilityLabel?.hasPrefix(decline.label.text) != true })
        }
    }

    /// The choices that allow much more stand folded, and one of them needs a second tap.
    @Test func aDangerousChoiceNeedsASecondTap() async throws {
        let phone = try Phone(Self.sample("danger-option-group-v1/get-declared.json"))
        phone.advance(1_000)
        let danger = try #require(phone.page?.options.first { $0.isDangerous })
        #expect(danger.takesTwoTaps)
        try await onScreen(phone) { window in
            #expect(!buttons(phone).contains { $0.accessibilityLabel?.hasPrefix(danger.label.text) == true })
            let fold = try button("Danger zone", on: phone)
            UIView.performWithoutAnimation {
                fold.sendActions(for: .touchUpInside)
                window.layoutIfNeeded()
            }
            try button(danger.label.text, on: phone).sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            #expect(phone.page?.options.first { $0.id == danger.id }?.isArmed == true)
            #expect(phone.asked.allSatisfy { if case .answer = $0 { false } else { true } })
            let page = try #require(phone.page), said = try #require(phone.words?.options)
            let place = try #require(page.options.firstIndex { $0.id == danger.id })
            let again = try #require(said[place].hint.map { ApprovalText(now: phone.now).plain($0) })
            #expect(texts(phone).contains(again))
        }
    }

    // MARK: A list with two layers

    @Test func anAccountUnfoldsAndItsBoxTicksAllOfIt() async throws {
        let phone = try Phone(Self.sample("consent-card-picks-v3/account-and-junk-phone-get-reply.json"))
        phone.advance(1_000)
        let section = try #require(phone.page?.sections.first).section
        let account = try #require(section.options.first), inside = section.options.filter { $0.within == account.id }
        let junk = try #require(inside.first { $0.staysOut }), inbox = try #require(inside.first { !$0.staysOut })
        try await onScreen(phone) { window in
            #expect(!texts(phone).contains(inbox.title.text), "the account stands open from the beginning")
            // The row unfolds it, and doesn't tick anything.
            let row = try #require(buttons(phone).first { $0.accessibilityValue == "Collapsed" && $0.accessibilityLabel?.hasPrefix(account.title.text) == true })
            row.sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            #expect(phone.told.allSatisfy { if case .pick = $0 { false } else { true } })
            #expect(texts(phone).contains(inbox.title.text) && texts(phone).contains(junk.title.text))
            #expect(texts(phone).contains("Stays out unless you tick it"))

            let box = try #require(buttons(phone).first { $0.accessibilityLabel == account.title.text && $0.accessibilityValue == "Off" })
            box.sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            let marks = try #require(phone.page?.sections.first).rows
            #expect(marks[0].mark == .on)
            #expect(zip(section.options, marks).filter { $0.0.within == account.id }.allSatisfy { $0.1.mark == ($0.0.staysOut ? .off : .through) })
            #expect(try button(inbox.title.text, on: phone).accessibilityTraits.contains(.selected))

            // One taken out leaves the others, and the account says what no longer comes along.
            try button(inbox.title.text, on: phone).sendActions(for: .touchUpInside)
            window.layoutIfNeeded()
            #expect(phone.page?.sections.first?.rows[0].mark == .partly)
            #expect(texts(phone).contains { $0.contains("no longer come along") })
            #expect(buttons(phone).contains { $0.accessibilityLabel == account.title.text && $0.accessibilityValue == "Partly on" })
        }
    }

    // MARK: What the page keeps

    /// A new page with the same field leaves the keyboard and the typed text where they are. A countdown doesn't draw anything else anew.
    @Test func aCountdownTouchesNothingButItsOwnLine() async throws {
        let phone = try Phone(Self.sample("sealed-text-v1.1/desktop-card-reply.json"))
        try await onScreen(phone) { window in
            let field = try #require(all(UITextField.self, in: phone.view).first), column = try #require(field.superview)
            #expect(field.becomeFirstResponder())
            field.insertText("example")
            field.sendActions(for: .editingChanged)
            guard case let .fieldChanged(_, bytes)? = phone.told.last(where: { if case .fieldChanged = $0 { true } else { false } }) else {
                return #expect(Bool(false), "the rules weren't told how long it is")
            }
            #expect(bytes == 7)
            field.text = String(repeating: "x", count: 65)
            field.sendActions(for: .editingChanged)
            window.layoutIfNeeded()
            #expect(texts(phone).contains("Too long for this request.") && field.isFirstResponder && field.window === window)
            #expect(try !button("Allow once", on: phone).isEnabled)
            field.text = "example"
            field.sendActions(for: .editingChanged)
            window.layoutIfNeeded()
            #expect(try button("Allow once", on: phone).isEnabled)
            let titles = buttons(phone)
            phone.advance(30_000)
            window.layoutIfNeeded()
            #expect(field.isFirstResponder && field.superview === column && field.window === window && field.text == "example")
            #expect(zip(buttons(phone), titles).allSatisfy { $0 === $1 })
        }
    }

    /// The end of a list or text counts as read only while the person can really see it.
    /// A spending card says only "This Alfonso", so the page names whose limit it is.
    /// A yes counts for what the tool does and comes after the Fonso's note. Both mostly stand in the facts, and nothing guarantees that.
    @Test func whatTheFactsLeaveOutStandsOnThePage() async throws {
        let card = try Self.sample("tool-permission-v1/phone-get-escalated-reply.json")
        var wire = try #require(try JSONSerialization.jsonObject(with: card) as? [String: Any])
        let whole = try Phone(card, factsExpanded: true), what = try #require(whole.page?.what), note = try #require(what.note?.text)
        let path = try #require(what.tool?.paths.first?.text)
        try await onScreen(whole) { _ in
            #expect(texts(whole).filter { $0 == note }.count == 1, "it stands only once")
        }
        wire["facts"] = [["label": "Action", "value": "read"]]
        let bare = try Phone(JSONSerialization.data(withJSONObject: wire, options: [.sortedKeys]))
        try await onScreen(bare) { _ in
            let shown = texts(bare)
            #expect(shown.contains(note))
            #expect(shown.contains(path))
        }
    }

    @Test func aSpendingCardSaysForWhomItIs() async throws {
        let limit = try Self.spendingLimitCard()
        let known = try Phone(limit, fonsos: ["alfa": "Ada"]), unknown = try Phone(limit)
        try await onScreen(known) { _ in #expect(texts(known).contains("For Ada")) }
        try await onScreen(unknown) { _ in #expect(!texts(unknown).contains { $0.contains("alfa") }) }
        #expect(known.page?.what?.spending?.agentID == "alfa")
    }

    /// A new price must not stay out of sight above the buttons, and the same card read again must not move the page.
    @Test func newTermsBringThePageBackToItsTop() async throws {
        let first = try Self.spendingLimitCard(), phone = try Phone(first)
        try await onScreen(phone, size: CGSize(width: 402, height: 420)) { window in
            let bottom = phone.view.contentSize.height + phone.view.adjustedContentInset.bottom - phone.view.bounds.height
            try #require(bottom > 0, "the card fits its window, so nothing can be out of sight")
            phone.view.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            window.layoutIfNeeded()
            phone.advance(1_000)
            phone.tell(.came(.init(computer: "studio", card: first, age: .init(asked: phone.steady, clockAhead: 0))))
            window.layoutIfNeeded()
            #expect(abs(phone.view.contentOffset.y - bottom) < 1)

            var card = try #require(try JSONSerialization.jsonObject(with: first) as? [String: Any])
            card["prompt"] = "This Alfonso reached its $1.00 daily limit. This needs about $9.00 more. Allow it once?"
            phone.advance(1_000)
            phone.tell(.came(.init(computer: "studio", card: try JSONSerialization.data(withJSONObject: card), age: .init(asked: phone.steady, clockAhead: 0))))
            window.layoutIfNeeded()
            #expect(phone.view.contentOffset.y == -phone.view.adjustedContentInset.top)
            #expect(texts(phone).contains { $0.contains("$9.00") })
        }
    }

    private static func spendingLimitCard() throws -> Data {
        let url = SignedSample.fixtures.appendingPathComponent("consent-requester-astrocyte-v1/alfonso-limit-paired-get-reply.json")
        return try FedManagementClient.decodeReply(body: Data(contentsOf: url), method: FedOperation.consentGet.rawValue)
    }

    @Test func whatStandsUnderASheetWasNotRead() async throws {
        let phone = try Phone(Self.sample("phone-ordinary-cards-v1/consent.json"))
        phone.isInSight = false
        try await onScreen(phone) { _ in
            #expect(phone.told.allSatisfy { event in
                switch event {
                case .textWasRead, .rowsWereRead: false
                default: true
                }
            })
        }
    }
}

extension ApprovalPageView {
    /// How high the whole page is at a width, for a window that shows all of it.
    func sizeThatFitsWidth(_ width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        traitOverrides.preferredContentSizeCategory = category
        frame = CGRect(x: 0, y: 0, width: width, height: 874)
        layoutIfNeeded()
        defer { traitOverrides.remove(UITraitPreferredContentSizeCategory.self) }
        return contentSize.height
    }
}
