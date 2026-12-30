import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The page of a request, drawn from what the shared rules say about recorded cards. What a card means is tested in `alfonso-rules`; here
/// it's whether everything that they say stands on the page, and whether a tap says the right thing back.
@MainActor @Suite(.serialized)
struct ApprovalPageTests {
    private static let cards = Result { try RecordedApprovalCards.cards() }

    /// The first open card of a recording.
    private static func sample(_ file: String) throws -> Data {
        try #require(try RecordedApprovalCards.cards(in: file).first, "no open card in \(file)").data
    }

private func onScreen(_ phone: ApprovalPageTestsHelpers.Phone, category: UIContentSizeCategory = .large, size: CGSize = .init(width: 402, height: 874),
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

private func buttons(_ phone: ApprovalPageTestsHelpers.Phone) -> [AskPageButton] { all(AskPageButton.self, in: phone.view) }

private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        guard !view.isHidden, view.alpha > 0.01 else { return [] }
        return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

private func button(_ start: String, on phone: ApprovalPageTestsHelpers.Phone) throws -> AskPageButton {
        try #require(buttons(phone).first { $0.accessibilityLabel?.hasPrefix(start) == true }, "no button begins with \(start)")
    }

private func texts(_ phone: ApprovalPageTestsHelpers.Phone) -> [String] {
        all(UILabel.self, in: phone.view).compactMap { $0.attributedText?.string ?? $0.text }
            + all(UITextView.self, in: phone.view).compactMap(\.text)
    }

private func recordedCommand() throws -> Data {
        let root = TestFolders.repository
        return try Data(contentsOf: root.appendingPathComponent("Packages/SignedKit/bridge/fixtures/approval/command.json"))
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
            let phone = try ApprovalPageTestsHelpers.Phone(card.data)
            guard let page = phone.page, let words = phone.words, case .open = page.state else { continue }
            let probe = phone.view.sizeThatFitsWidth(402, category: category)
            try await onScreen(phone, category: category, size: .init(width: 402, height: max(874, min(probe + 200, 9_000)))) { window in
                let drawn = texts(phone).joined(separator: "\n")
                if let prompt = page.what?.prompt?.text, words.question == nil {
                    #expect(drawn.contains(prompt) || drawn.contains(page.what?.title?.text ?? prompt), "\(card.name): the question is missing")
                }
                for (offer, said) in zip(page.options, words.options) where !offer.isDangerous && !said.inFolderChoice {
                    let title = said.title.map { ApprovalText(now: phone.now).plain($0) } ?? offer.label.text
                    #expect(buttons(phone).contains { $0.accessibilityLabel?.hasPrefix(title) == true }, "\(card.name): no button for \(offer.id)")
                }
                // Nobody can allow what they can't see, so nothing that a yes allows is folded up, except for an automation's program and
                // what stands above it already. A row opens each.
                let readable = drawn + all(UITextView.self, in: phone.view).map(\.text).joined(separator: "\n")
                // Which commands and paths the sentences leave out is the shared rules' to say; here it's whether those stand on the page.
                let hasProgram = page.what?.source != nil
                let isSaidAbove = page.what?.comparison != nil || page.what?.capabilities.isEmpty == false
                #expect(buttons(phone).contains { $0.accessibilityLabel?.hasPrefix("Source") == true } == hasProgram, "\(card.name)")
                #expect(buttons(phone).contains { $0.accessibilityLabel == "Details" } == (isSaidAbove && page.what?.facts.isEmpty == false), "\(card.name)")
                let allowed = (isSaidAbove ? [] : page.what?.facts.map(\.value.text) ?? []) + words.leftOut.paths
                    + [page.what?.explanation?.text.text, words.leftOut.command, words.leftOut.pattern].compactMap { $0 }
                for text in allowed where !text.isEmpty { #expect(readable.contains(text) || readable.contains(VisibleCodes.display(text)), "\(card.name): “\(text.prefix(60))” isn't on the page") }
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

    /// Hundreds of lines of a program would push the answers out of sight.
    @Test func anAutomationsProgramAndItsDetailsOpenFromClosedRows() async throws {
        let file = "basal-flow-install-cards-served-v1.2/agent-update-v2-phone-get.json"
        let phone = try ApprovalPageTestsHelpers.Phone(#require(try RecordedApprovalCards.cards(in: file, isSigned: true).first).data)
        let what = try #require(phone.page?.what), program = try #require(what.source?.text.text), hash = try #require(what.facts.first?.value.text)
        try await onScreen(phone) { window in
            @MainActor func isShown(_ text: String) -> Bool { texts(phone).contains { $0.contains(text) } }
            #expect(!isShown(program) && !isShown(hash))
            #expect(isShown(try #require(what.comparison?.note?.text)))
            for row in ["Source", "Details"] {
                try button(row, on: phone).sendActions(for: .touchUpInside)
                window.layoutIfNeeded()
            }
            try await readTestProgress { isShown(program) && isShown(hash) }
        }
    }

    /// The rules use the original card text in English, even when the card includes phrases for other languages.
    @Test(arguments: ["app-list", "automation-app", "password-app", "picks-app", "plugin-app", "plugin-app-without-signing", "spending-app",
                      "spending-refiled-app"])
    func cardWordsDoNotChangeTheEnglishPage(_ name: String) throws {
        let folder = SignedSample.fixtures.appendingPathComponent("card-words-v1/cards.json")
        let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: folder)) as? [String: Any])
        let result = try #require(((all[name] as? [String: Any])?["reply"] as? [String: Any])?["result"] as? [String: Any])
        let cards = result["records"] as? [[String: Any]] ?? [result]
        #expect(cards.contains { $0["words"] != nil })
        for card in cards {
            let phones = try [card, card.filter { $0.key != "words" }].map { try ApprovalPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: $0)) }
            #expect(phones[0].words != nil && phones[0].words == phones[1].words)
            #expect(phones[0].page?.options.isEmpty == false && phones[0].page?.options.map(\.id) == phones[1].page?.options.map(\.id))
        }
    }

@Test func aCommandCardDrawsTurkishPhrasesAndKeepsTheCommandAndPath() async throws {
        let phone = try ApprovalPageTestsHelpers.Phone(recordedCommand(), languages: ["tr"])
        try await onScreen(phone) { _ in
            let drawn = texts(phone)
            #expect(drawn.contains("Cedar şunu çalıştırmak istiyor: ls"))
            #expect(drawn.contains("Bir komut çalıştırmak"))
            #expect(!drawn.contains("Runs a command"))
            #expect(drawn.contains("Komut"))
            #expect(drawn.contains("ls"))
            #expect(drawn.filter { $0 == "/example/orchard" }.count == 1)
            #expect(drawn.contains("List the orchard folder."))
            #expect(buttons(phone).contains { $0.accessibilityLabel?.hasPrefix("Bir kez izin ver") == true })
        }
    }

@Test func aCardWithoutWordsDrawsItsEnglishOnATurkishPage() async throws {
        var card = try #require(JSONSerialization.jsonObject(with: recordedCommand()) as? [String: Any])
        card.removeValue(forKey: "words")
        let phone = try ApprovalPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: card), languages: ["tr"])
        try await onScreen(phone) { _ in
            let drawn = texts(phone)
            #expect(phone.view.accessibilityLanguage == "tr")
            #expect(drawn.contains("Cedar wants to run: ls"))
            #expect(drawn.contains("ls"))
            #expect(drawn.contains("/example/orchard"))
            let action = try #require(all(UITextView.self, in: phone.view).first { $0.text == "Runs a command" })
            #expect(action.accessibilityAttributedLabel?.attribute(.accessibilitySpeechLanguage, at: 0, effectiveRange: nil) as? String == "en")
        }
    }

    /// A folder stands in the path of every file in it, and that alone names it nowhere.
    @Test func aFolderThatOnlyAFilesPathContainsIsNamedOnItsOwn() async throws {
        var wire = try #require(JSONSerialization.jsonObject(with: Self.sample("tool-permission-v1/phone-get-escalated-reply.json")) as? [String: Any])
        wire["paths"] = ["/example/orchard/notes.txt", "/example/orchard"]
        wire["facts"] = [["label": "File", "value": "/example/orchard/notes.txt"]]
        let phone = try ApprovalPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire))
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
        let phone = try ApprovalPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire))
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
        let phone = try ApprovalPageTestsHelpers.Phone(record)
        phone.advance(1_000)
        try await onScreen(phone) { _ in
            let page = try #require(phone.page)
            #expect(page.options.map(\.id) == [no.id])
            let choices = buttons(phone).filter(\.isEnabled)
            try #require(choices.count == 1)
            try #require(choices.first).sendActions(for: .touchUpInside)
            let calls: [ApprovalPageTestsHelpers.Rules.Call] = phone.asked.compactMap {
                if case let .answer(_, call, _, _, _, _) = $0 { return call }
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
        var wire = try SpendingMediaCardTestsHelpers.served(.defaultAsk)
        let phone = try ApprovalPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire), at: 10_000)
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
        let phone = try ApprovalPageTestsHelpers.Phone(Self.sample("phone-ordinary-cards-v1/consent.json"))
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
        let phone = try ApprovalPageTestsHelpers.Phone(Self.sample("danger-option-group-v1/get-declared.json"))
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
        let phone = try ApprovalPageTestsHelpers.Phone(Self.sample("consent-card-picks-v3/account-and-junk-phone-get-reply.json"))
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
        let phone = try ApprovalPageTestsHelpers.Phone(Self.sample("sealed-text-v1.1/desktop-card-reply.json"))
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
        let whole = try ApprovalPageTestsHelpers.Phone(card, factsExpanded: true), what = try #require(whole.page?.what), note = try #require(what.note?.text)
        let path = try #require(what.tool?.paths.first?.text)
        try await onScreen(whole) { _ in
            #expect(texts(whole).filter { $0 == note }.count == 1, "it stands only once")
        }
        wire["facts"] = [["label": "Action", "value": "read"]]
        let bare = try ApprovalPageTestsHelpers.Phone(JSONSerialization.data(withJSONObject: wire, options: [.sortedKeys]))
        try await onScreen(bare) { _ in
            let shown = texts(bare)
            #expect(shown.contains(note))
            #expect(shown.contains { $0.contains(path) }, "a sentence can name it, too")
        }
    }

@Test func aSpendingCardSaysForWhomItIs() async throws {
        let limit = try Self.spendingLimitCard()
        let known = try ApprovalPageTestsHelpers.Phone(limit, fonsos: ["alfa": "Ada"]), unknown = try ApprovalPageTestsHelpers.Phone(limit)
        try await onScreen(known) { _ in #expect(texts(known).contains("For Ada")) }
        try await onScreen(unknown) { _ in #expect(!texts(unknown).contains { $0.contains("alfa") }) }
        #expect(known.page?.what?.spending?.agentID == "alfa")
    }

    /// A new price must not stay out of sight above the buttons, and the same card read again must not move the page.
    @Test func newTermsBringThePageBackToItsTop() async throws {
        let first = try Self.spendingLimitCard(), phone = try ApprovalPageTestsHelpers.Phone(first)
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
        let phone = try ApprovalPageTestsHelpers.Phone(Self.sample("phone-ordinary-cards-v1/consent.json"))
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
