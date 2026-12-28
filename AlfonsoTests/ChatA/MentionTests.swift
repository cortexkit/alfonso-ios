import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Mentions while typing: when an "@" opens the names to pick from, which
/// names are offered and in what order, and what picking one writes.
@MainActor
struct MentionTests {
    @Test func changingThePrefixBuildsNoNewRows() {
        let targets = (0..<40).map { Self.agent(String(format: "AGENT%02d", $0)) }
        let list = MentionSuggestionListView()
        list.show(MentionSuggestions.fleet(targets, prefix: ""), typed: "")
        #expect(list.rowsCreatedForTesting == 40)
        let originalRows = suggestionRows(in: list)

        for prefix in ["A", "AGENT0", "A", "", "ZZ", ""] {
            list.show(MentionSuggestions.fleet(targets, prefix: prefix), typed: prefix)
            #expect(list.rowsCreatedForTesting == 40, "prefix \(prefix) constructed rows")
            let expected = targets.filter { $0.name.hasPrefix(prefix) }.map { "mention-suggestion-" + $0.name }
            let visible = suggestionRows(in: list).filter { !$0.isHidden }
            #expect(visible.map(\.accessibilityIdentifier) == expected.map(Optional.some))
            for row in visible {
                #expect(originalRows.contains { $0 === row })
            }
        }
    }

    @Test func reusedRowsKeepOrderInkAccessibilityAndTapTargets() throws {
        let ale = Self.agent("ALE")
        let all = MentionTarget.everyone()
        let list = MentionSuggestionListView()
        list.show([.target(ale), .target(all)], typed: "")
        let original = suggestionRows(in: list)
        list.show([.heading("Not in this room"), .outsider(ale), .target(all)], typed: "A")
        #expect(list.rowsCreatedForTesting == 2)
        let row = try #require(suggestionRows(in: list).first { $0.accessibilityIdentifier == "mention-suggestion-ALE" })
        #expect(row === original.first)
        #expect(row.accessibilityLabel == "Mention ALE")
        #expect(row.accessibilityHint == ale.detail)
        #expect(row.accessibilityTraits.contains(.button))
        let title = try #require(row.subviews.compactMap { $0 as? UILabel }.first { $0.attributedText?.string == "ALE" })
        #expect(title.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
                == AgentPagePalette.UIColors.inkSoft)
        #expect(title.attributedText?.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? UIColor
                == AgentPagePalette.UIColors.inkFaint)
        var picked: [MentionTarget] = []
        list.onPick = { picked.append($0) }
        row.sendActions(for: .touchUpInside)
        #expect(picked == [ale])

        list.show([.target(all), .target(ale)], typed: "")
        #expect(suggestionRows(in: list).filter { !$0.isHidden }.map(\.accessibilityLabel)
                == ["Mention everyone in this room", "Mention ALE"])
        #expect(MentionSuggestionListView.height(of: list.items) == 112)
    }

    private func suggestionRows(in view: UIView) -> [UIControl] {
        let children = (view as? UIStackView)?.arrangedSubviews ?? view.subviews
        return children.flatMap { child -> [UIControl] in
            if let row = child as? UIControl, row.accessibilityIdentifier?.hasPrefix("mention-suggestion-") == true {
                return [row]
            }
            return suggestionRows(in: child)
        }
    }

    // MARK: What is being typed

    /// An "@" opens the list unless a letter, digit or "_" stands right
    /// before it: at the start of the text or a line, after "(" and after
    /// ", ", but not inside "a@b".
    @Test func anAtSignOpensTheListUnlessAWordCharacterStandsBeforeIt() {
        #expect(MentionQuery.at(2, in: "a@b") == nil)
        #expect(MentionQuery.at(4, in: "me_@") == nil)
        #expect(MentionQuery.at(2, in: "4@") == nil)
        #expect(MentionQuery.at(1, in: "@") == MentionQuery(range: NSRange(location: 0, length: 1), prefix: ""))
        #expect(MentionQuery.at(5, in: "hi\n@S") == MentionQuery(range: NSRange(location: 3, length: 2), prefix: "S"))
        #expect(MentionQuery.at(2, in: "(@") == MentionQuery(range: NSRange(location: 1, length: 1), prefix: ""))
        #expect(MentionQuery.at(7, in: "yes, @a") == MentionQuery(range: NSRange(location: 5, length: 2), prefix: "a"))
        #expect(MentionQuery.at(7, in: "(@su-b_") == MentionQuery(range: NSRange(location: 1, length: 6), prefix: "su-b_"))
    }

    /// The mention runs from its "@" to the caret, and a space, a comma or a
    /// dot ends a name, so a finished mention offers nothing.
    @Test func theMentionEndsAtTheCaretAndAtTheEndOfAName() {
        #expect(MentionQuery.at(3, in: "@SUKI hello") == MentionQuery(range: NSRange(location: 0, length: 3), prefix: "SU"))
        #expect(MentionQuery.at(6, in: "@SUKI ") == nil)
        #expect(MentionQuery.at(6, in: "@SUKI,") == nil)
        #expect(MentionQuery.at(4, in: "@a.b") == nil)
    }

    /// Positions are the UTF-16 offsets a text view's selection uses: an
    /// emoji before the "@" counts as two, and a chip as one.
    @Test func positionsCountUTF16Units() {
        #expect(MentionQuery.at(5, in: "🙂 @a") == MentionQuery(range: NSRange(location: 3, length: 2), prefix: "a"))
        #expect(MentionQuery.at(4, in: "\u{FFFC} @a") == MentionQuery(range: NSRange(location: 2, length: 2), prefix: "a"))
    }

    // MARK: Which names are offered

    private static func agent(_ name: String, _ computer: String = "studio") -> MentionTarget {
        .agent(name, detail: computer, creature: nil)
    }

    /// Outside rooms every agent is offered by name, narrowed by the letters
    /// typed without regard to case, each name once.
    @Test func theFleetIsFilteredByPrefixIgnoringCase() {
        let fleet = [Self.agent("SUKI"), Self.agent("ale", "home"), Self.agent("ALFONSO"), Self.agent("ALE")]
        #expect(MentionSuggestions.fleet(fleet, prefix: "").compactMap(\.target?.name) == ["ale", "ALFONSO", "SUKI"])
        #expect(MentionSuggestions.fleet(fleet, prefix: "Al") == [.target(Self.agent("ale", "home")), .target(Self.agent("ALFONSO"))])
        #expect(MentionSuggestions.fleet(fleet, prefix: "x").isEmpty)
    }

    /// In a room: the members first, then everyone, then the other agents
    /// under a heading, greyed. A name a member has isn't offered again
    /// among the others, and no member is offered as "all".
    @Test func aRoomOffersItsMembersThenEveryoneThenTheRest() {
        let members = [Self.agent("SUKI"), .person("Athena", detail: ""), Self.agent("All")]
        let outsiders = [Self.agent("OPAL"), Self.agent("suki"), Self.agent("ALFONSO")]
        #expect(MentionSuggestions.room(members: members, outsiders: outsiders, prefix: "") == [
            .target(.person("Athena", detail: "Member of this room")),
            .target(.agent("SUKI", detail: "Member of this room", creature: nil)),
            .target(.everyone()),
            .heading("Not in this room"),
            .outsider(.agent("ALFONSO", detail: "Not woken by this post", creature: nil)),
            .outsider(.agent("OPAL", detail: "Not woken by this post", creature: nil)),
        ])
        #expect(MentionSuggestions.room(members: members, outsiders: outsiders, prefix: "a").compactMap(\.target?.name)
            == ["Athena", "all", "ALFONSO"])
        #expect(MentionSuggestions.room(members: members, outsiders: outsiders, prefix: "s")
            == [.target(.agent("SUKI", detail: "Member of this room", creature: nil))])
        #expect(MentionSuggestions.room(members: members, outsiders: [], prefix: "zz").isEmpty)
    }

    // MARK: Chips

    private final class ChangeCounter: NSObject, UITextViewDelegate {
        var changes = 0
        func textViewDidChange(_ textView: UITextView) { changes += 1 }
    }

    private static func field(_ text: String) -> ComposerTextField {
        let field = ComposerTextField()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        field.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        field.text = text
        field.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        return field
    }

    /// A pick puts one chip where "@" and the typed letters were, then a
    /// space, with the caret after both, and tells the delegate the text
    /// changed. The draft reads back as "@" and the registry name.
    @Test func aPickPutsAChipInPlaceOfWhatWasTyped() throws {
        let field = Self.field("hi @su")
        let counter = ChangeCounter()
        field.delegate = counter
        let query = try #require(MentionDraft.query(in: field))
        MentionDraft.insert(Self.agent("SUKI"), replacing: query, in: field)
        #expect(MentionDraft.chips(in: field.textStorage).map(\.name) == ["SUKI"])
        #expect(field.textStorage.string == "hi \u{FFFC} ")
        #expect(MentionDraft.plainText(of: field) == "hi @SUKI ")
        #expect(field.selectedRange == NSRange(location: 5, length: 0))
        #expect(counter.changes == 1, "the pick didn't run as an edit of the draft")
    }

    /// A space already after the typed mention is kept rather than doubled,
    /// and the caret goes past it.
    @Test func aSpaceAlreadyAfterTheMentionIsKept() throws {
        let field = Self.field("hi @su there")
        field.selectedRange = NSRange(location: 6, length: 0)
        let query = try #require(MentionDraft.query(in: field))
        MentionDraft.insert(Self.agent("SUKI"), replacing: query, in: field)
        #expect(MentionDraft.plainText(of: field) == "hi @SUKI there")
        #expect(field.selectedRange == NSRange(location: 5, length: 0))
    }

    /// One Backspace after a chip takes the whole chip out, and nothing else.
    @Test func oneBackspaceRemovesTheWholeChip() throws {
        let field = Self.field("ask @al")
        let query = try #require(MentionDraft.query(in: field))
        MentionDraft.insert(Self.agent("ALFONSO"), replacing: query, in: field)
        field.insertText("now")
        #expect(MentionDraft.plainText(of: field) == "ask @ALFONSO now")
        // The caret after the chip, before the space that followed it.
        field.selectedRange = NSRange(location: 5, length: 0)
        field.deleteBackward()
        #expect(MentionDraft.chips(in: field.textStorage).isEmpty, "the chip survived a Backspace")
        #expect(MentionDraft.plainText(of: field) == "ask  now", "Backspace took more or less than the chip")
        #expect(field.selectedRange == NSRange(location: 4, length: 0))
    }

    /// The text sent for a draft with two chips among punctuation is plain
    /// text, each chip written as "@" and its name exactly.
    @Test func chipsAreSentAsPlainNames() throws {
        let field = Self.field("Ask (@al")
        MentionDraft.insert(Self.agent("ALE"), replacing: try #require(MentionDraft.query(in: field)), in: field)
        field.deleteBackward()
        field.insertText(", @Su")
        MentionDraft.insert(Self.agent("SUKI"), replacing: try #require(MentionDraft.query(in: field)), in: field)
        field.deleteBackward()
        field.insertText(").")
        #expect(MentionDraft.chips(in: field.textStorage).count == 2)
        #expect(MentionDraft.plainText(of: field) == "Ask (@ALE, @SUKI).")
        #expect(field.quoteParts == [.text("Ask (@ALE, @SUKI).")])
    }
}

/// Every input that takes mentions opens the names after an "@", and the
/// chat's bar sends and keeps its chips as plain "@name" text.
@MainActor
@Suite(.serialized)
struct MentionInputTests {
    private static let fleet: [MentionTarget] = [
        .agent("ALE", detail: "studio", creature: nil),
        .agent("ALFONSO", detail: "studio", creature: nil),
        .agent("SUKI", detail: "laptop", creature: nil),
    ]

    private static let source: MentionSuggestionSource = { MentionSuggestions.fleet(MentionInputTests.fleet, prefix: $0) }

    // MARK: The chat

    private actor Sender: AlfonChatSender {
        private(set) var sent: [String] = []
        func availability() async -> AlfonChatAvailability { .available }
        func send(_ text: String, _ attachments: [MessageAttachment], clientMessageID: String) async throws -> EnqueueMessageOutcome {
            sent.append(text)
            return .delivered
        }
    }

private struct Chat {
        let controller: AlfonChatViewController
        let window: UIWindow
        let field: ComposerTextField
        let session: String
    }

private func openChat(sender: Sender = Sender(), session: String = "ses_mentions_\(UUID().uuidString)") async throws -> Chat {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("mention-tests-\(UUID().uuidString)", isDirectory: true)
        let host = MentionRenderTestsHelpers.chat([("user", "Hello")], other: try CommandHost(previews: []))
        let controller = AlfonChatViewController(
            agentLabel: "ALFONSO", session: session, sender: sender, client: host,
            harness: "opencode2", levelWiring: .fixture(), computerName: "studio",
            store: SentMessageStore(directory: scratch.appendingPathComponent("sent")),
            copies: ChatListCopies(directory: scratch.appendingPathComponent("conversation")),
            isForeground: { true }, sessionRoute: .occipital)
        controller.mentionSource = Self.source
        let window = try MentionRenderTestsHelpers.window(style: .light)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        let field = try #require(MentionRenderTestsHelpers.descendants(controller.view).compactMap { $0 as? ComposerTextField }.first)
        _ = await eventually { field.isEditable && controller.list.hasAnswered }
        controller.textViewDidBeginEditing(field)
        return Chat(controller: controller, window: window, field: field, session: session)
    }

private func close(_ chat: Chat) {
        chat.controller.invalidateSessionRoute()
        chat.window.isHidden = true
        chat.window.rootViewController = nil
        ChatCompositionCache.shared.removeComposition(for: chat.session)
    }

    /// Types `text` at the caret, as the keyboard does.
    private func type(_ text: String, into chat: Chat) {
        chat.field.insertText(text)
        chat.controller.textViewDidChange(chat.field)
    }

    /// "@" in the chat's bar opens the names; a pick puts a chip in the bar
    /// and closes them; and the draft the chat keeps holds "@name".
    @Test func theChatBarOpensTheNamesAndPicksAChip() async throws {
        let chat = try await openChat()
        defer { close(chat) }
        type("Ask @", into: chat)
        #expect(chat.controller.mentionNamesForTesting == ["ALE", "ALFONSO", "SUKI"])
        type("su", into: chat)
        #expect(chat.controller.mentionNamesForTesting == ["SUKI"])
        chat.controller.pickMentionForTesting("SUKI")
        #expect(MentionDraft.chips(in: chat.field.textStorage).map(\.name) == ["SUKI"])
        #expect(chat.controller.mentionNamesForTesting.isEmpty, "the names stayed up after a pick")
        #expect(ChatCompositionCache.shared.composition(for: chat.session).draft == "Ask @SUKI ")
    }

    /// "a@b" in the chat's bar opens nothing.
    @Test func theChatBarIgnoresAnAtSignInsideAWord() async throws {
        let chat = try await openChat()
        defer { close(chat) }
        type("mail a@b", into: chat)
        #expect(chat.controller.mentionNamesForTesting.isEmpty)
    }

    /// A draft with chips is kept as "@name" text, and a screen opened on it
    /// later shows that text as plain text.
    @Test func aDraftWithChipsRoundTripsAsPlainText() async throws {
        let session = "ses_mentions_draft_\(UUID().uuidString)"
        let first = try await openChat(session: session)
        type("Ping @al", into: first)
        first.controller.pickMentionForTesting("ALE")
        type("please", into: first)
        #expect(ChatCompositionCache.shared.composition(for: session).draft == "Ping @ALE please")
        first.controller.invalidateSessionRoute()
        first.window.isHidden = true
        first.window.rootViewController = nil

        let second = try await openChat(session: session)
        defer { close(second) }
        #expect(second.field.text == "Ping @ALE please")
        #expect(MentionDraft.chips(in: second.field.textStorage).isEmpty, "a restored draft drew chips")
    }

    /// The message sent for a draft with two chips among punctuation is the
    /// plain text, each chip as "@" and its registry name.
    @Test func theChatSendsChipsAsPlainNames() async throws {
        let sender = Sender()
        let chat = try await openChat(sender: sender)
        defer { close(chat) }
        type("Can (@al", into: chat)
        chat.controller.pickMentionForTesting("ALE")
        chat.field.deleteBackward()
        type(", @su", into: chat)
        chat.controller.pickMentionForTesting("SUKI")
        chat.field.deleteBackward()
        type(") check?", into: chat)
        chat.window.layoutIfNeeded()
        let send = try #require(MentionRenderTestsHelpers.descendants(chat.controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "message-composer-send" })
        send.sendActions(for: .touchUpInside)
        #expect(await eventually { await !sender.sent.isEmpty }, "nothing was sent")
        #expect(await sender.sent == ["Can (@ALE, @SUKI) check?"])
    }

    /// Edits the field as the keyboard does: asks the chat first, so the
    /// transcribed spans hear of the edit, then changes the text.
    private func typeAtCaret(_ text: String, into chat: Chat) {
        let range = chat.field.selectedRange
        guard chat.controller.textView(chat.field, shouldChangeTextIn: range, replacementText: text) else { return }
        chat.field.textStorage.replaceCharacters(
            in: range, with: NSAttributedString(string: text, attributes: chat.field.typingAttributes))
        chat.field.selectedRange = NSRange(location: range.location + (text as NSString).length, length: 0)
        chat.controller.textViewDidChange(chat.field)
    }

    /// A chip typed in front of a voice message's text moves the transcribed
    /// span with it, counted in the field's own characters (a chip is one),
    /// so the message is sent with its microphone mark and the span still
    /// covers exactly the spoken words.
    @Test func aChipBeforeTranscribedTextKeepsTheMicrophoneMark() async throws {
        let sender = Sender()
        let chat = try await openChat(sender: sender)
        defer { close(chat) }
        chat.controller.insertTranscribedTextForTesting("open the project.")
        #expect(chat.controller.spokenTextForTesting == ["open the project."])
        chat.field.selectedRange = NSRange(location: 0, length: 0)
        typeAtCaret("Ask @su", into: chat)
        #expect(chat.controller.mentionNamesForTesting == ["SUKI"])
        chat.controller.pickMentionForTesting("SUKI")
        #expect(MentionDraft.chips(in: chat.field.textStorage).map(\.name) == ["SUKI"])
        #expect(chat.controller.spokenTextForTesting == ["open the project."], "the span drifted off the spoken words")

        chat.window.layoutIfNeeded()
        let send = try #require(MentionRenderTestsHelpers.descendants(chat.controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "message-composer-send" })
        send.sendActions(for: .touchUpInside)
        #expect(await eventually { await !sender.sent.isEmpty }, "nothing was sent")
        #expect(await sender.sent == ["Ask @SUKI open the project."])
        let store = chat.controller.sentStoreForTesting
        let session = chat.session
        #expect(await eventually { await !store.messages(forSession: session).isEmpty }, "nothing was recorded")
        let record = await store.messages(forSession: session).last
        #expect(record?.text == "Ask @SUKI open the project.")
        #expect(record?.fromRecording == true, "the spoken message lost its microphone mark")
    }

    // MARK: The room

    /// "@" in a room's bar opens the names.
    @Test func theRoomBarOpensTheNames() async throws {
        let fleet = try await MentionRenderTestsHelpers.fleet()
        let room = try await MentionRenderTestsHelpers.openRoom(fleet: fleet, style: .light)
        defer { room.window.isHidden = true; room.window.rootViewController = nil }
        room.controller.textViewDidBeginEditing(room.field)
        room.field.insertText("@")
        room.controller.textViewDidChange(room.field)
        #expect(room.controller.mentionHandlesForTesting == ["ALE", "SUKI", "all", "ALFONSO", "MO", "OPAL"])
    }

    // MARK: Ask and review editors

    /// Hosts `view` in a window, starts writing in the box named
    /// `identifier`, types "@", and returns the names its list offers.
    private func namesOffered<V: View>(in view: V, box identifier: String) async throws -> [String] {
        try await namesOffered(in: UIHostingController(rootView: view), box: identifier)
    }

private func namesOffered(in host: UIViewController, box identifier: String) async throws -> [String] {
        let window = try MentionRenderTestsHelpers.window(style: .light)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.layoutIfNeeded()
        let box = try #require(await eventuallyValue {
            MentionRenderTestsHelpers.descendants(host.view).compactMap { $0 as? MentionTextView }
                .first { $0.accessibilityIdentifier == identifier }
        }, "no mention box \(identifier)")
        _ = box.becomeFirstResponder()
        box.delegate?.textViewDidBeginEditing?(box)
        box.insertText("Ask @")
        box.delegate?.textViewDidChange?(box)
        let list = await eventuallyValue {
            window.layoutIfNeeded()
            return MentionRenderTestsHelpers.descendants(host.view).compactMap { $0 as? MentionSuggestionListView }
                .first { !$0.items.isEmpty && !$0.bounds.isEmpty && MentionRenderTestsHelpers.ancestorsVisible($0) }
        }
        if box.delegate is MentionTextBoxView, let list {
            let frame = list.convert(list.bounds, to: window).intersection(window.bounds)
            try #require(!frame.isEmpty)
            let hit = window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
            #expect(hit === list || hit?.isDescendant(of: list) == true)
        }
        return list?.items.compactMap(\.target?.name) ?? []
    }

@Test func theAskOwnAnswerBoxOpensTheNames() async throws {
        let ask = try OwnAnswerVectors.open("single")
        let model = AskListViewModel(client: FormTestClient(record: try JSONEncoder().encode(ask), replies: []))
        model.syncFormDraft(with: ask)
        model.setFormValue(.own(""), question: "pick", requestID: ask.requestID)
        let detail = AskDetailView(model: model, ask: ask, mentionSource: Self.source)
        #expect(try await namesOffered(in: AskScreenFixture(detail), box: "ask-form-answer") == ["ALE", "ALFONSO", "SUKI"])
    }

    /// An open ask with options, on its page as the app shows it.
    private static func askPage() -> some View {
        let json = #"{"requestID":"ask_mentions","question":"Ship it?","askedAt":1000,"options":[{"label":"Yes"}]}"#
        let client = LiveUpdateTestClient(recordJSON: json)
        let environment = AppEnvironment(
            managementClient: client, transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        return AskScreenFixture(AskDetailView(model: AskListViewModel(client: client), ask: LiveUpdateTestRecords.decode(json),
            environment: environment, activity: UserActivityMonitor(), mentionSource: Self.source))
    }

@Test func theAskTypedAnswerBoxOpensTheNames() async throws {
        #expect(try await namesOffered(in: Self.askPage(), box: "ask-free-answer-field") == ["ALE", "ALFONSO", "SUKI"])
    }

@Test func theAskQuestionBoxOpensTheNames() async throws {
        #expect(try await namesOffered(in: Self.askPage(), box: "ask-clarification-field") == ["ALE", "ALFONSO", "SUKI"])
    }

@Test func theReviewNoteBoxOpensTheNames() async throws {
        let composer = ReviewNoteComposer(model: try await MentionInputTestsHelpers.reviewModel(), draft: ReviewNoteDraft(kind: .comment),
                                          close: {}, mentionSource: Self.source)
        #expect(try await namesOffered(in: composer, box: "review-note-field") == ["ALE", "ALFONSO", "SUKI"])
    }

    // MARK: Waiting

    private func eventually(_ check: () async -> Bool) async -> Bool {
        for _ in 0..<150 {
            if await check() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return await check()
    }

private func eventuallyValue<T>(_ read: () -> T?) async -> T? {
        for _ in 0..<150 {
            if let value = read() { return value }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return read()
    }
}
