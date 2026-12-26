import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// What Approvals recorded for a card about a saved service sign-in that lacks
/// a permission. Read from the source folder, not from the test bundle.
private enum SignInSamples {
    typealias Object = [String: Any]
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/consent-sign-in-v1")

    static func digest(_ file: String) throws -> String {
        SHA256.hash(data: try Data(contentsOf: root.appendingPathComponent(file))).map { String(format: "%02x", $0) }.joined()
    }

    static func object(_ file: String, _ path: [String]) throws -> Object {
        var object = try parsed(Data(contentsOf: root.appendingPathComponent("\(file).json")))
        for key in path { object = try #require(object[key] as? Object, "\(file).json has no \(key)") }
        return object
    }

    /// The bytes the app's readers get for a recorded reply.
    static func served(_ file: String, _ path: [String], _ operation: FedOperation) throws -> Data {
        let reply = try object(file, path + ["reply"])
        return try FedManagementClient.decodeReply(body: bytes(reply), method: operation.rawValue)
    }

    static func pendingCard() throws -> Data { try served("filed", ["apps", "phone", "get"], .consentGet) }
    static func pendingList() throws -> Data { try served("filed", ["apps", "phone", "list"], .consentListPending) }
    static func list(_ cards: [Object] = []) throws -> Data {
        try bytes(["records": cards, "revision": "test-list-of-\(cards.count)"])
    }

    static func parsed(_ data: Data) throws -> Object {
        try #require(JSONSerialization.jsonObject(with: data) as? Object)
    }
    static func bytes(_ object: Object) throws -> Data { try JSONSerialization.data(withJSONObject: object) }
    static func record(_ data: Data) throws -> ElicitationRecord { try ElicitationRecord(wire: parsed(data)) }
}

/// A computer that serves one card and keeps what the phone answers.
private actor SignInComputer: ManagementClient {
    struct Answer: Equatable, Sendable {
        let elicitationID: String?
        let choiceID: String?
        let fields: [String]
    }

    private var card: Data
    private var list: Data
    private var answerReply: Data?
    private var answeredCard: Data?
    private var cardWatch: ScriptedWatch?
    private(set) var cardReads = 0
    private(set) var answers: [Answer] = []

    init(card: Data, list: Data) {
        self.card = card
        self.list = list
    }

    func serve(card: Data, list: Data) {
        self.card = card
        self.list = list
    }

    func serve(answer: Data, answeredCard: Data) {
        answerReply = answer
        self.answeredCard = answeredCard
    }

    func serve(watch: ScriptedWatch) { cardWatch = watch }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.consentListPending.rawValue:
            return list
        case FedOperation.consentGet.rawValue:
            cardReads += 1
            return card
        case FedOperation.consentAnswer.rawValue:
            answers.append(Answer(elicitationID: params[ElicitationWireKeys.paramElicitationID] as? String,
                                  choiceID: params[ElicitationWireKeys.paramChoiceID] as? String, fields: params.keys.sorted()))
            guard let answerReply, let answeredCard else { throw ManagementCallError(message: "no recorded answer") }
            card = answeredCard
            return answerReply
        default:
            throw ManagementCallError(message: "not served by this fixture: \(method)")
        }
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard let cardWatch else { throw ManagementWatchEnd(reason: "not_watch") }
        self.cardWatch = nil
        return cardWatch
    }
}

/// The approval page as the app opens it, over a store that read the card.
@MainActor private final class SignInPage {
    let store: ElicitationStore
    let screen: ElicitationScreen
    let window: UIWindow
    private let previous: UIWindow?

    /// `rereadsQuickly` shortens the page's wait between two reads of its card.
    /// Without it the page reads once, so later changes come from the store.
    init(_ computer: SignInComputer, height: CGFloat = 874, factsExpanded: Bool = false, rereadsQuickly: Bool = false) async throws {
        store = ElicitationStore(clients: [computer], noticeReadGap: .zero)
        await store.refresh()
        let record = try #require(store.pending.first)
        let wait: Duration = rereadsQuickly ? .milliseconds(20) : .seconds(600)
        screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["studio"], factsExpanded: factsExpanded,
                                   sleep: { _ in try? await Task.sleep(for: wait) })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previous = scene.keyWindow
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
        window.traitOverrides.preferredContentSizeCategory = .large
        window.rootViewController = screen
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
        previous?.makeKey()
    }

    var texts: [String] {
        window.layoutIfNeeded()
        return UIKitComparison.visibleTexts(in: screen.view)
    }

    func button(_ label: String) -> AskPageButton? {
        signInViews(AskPageButton.self, in: screen.view).first { $0.accessibilityLabel?.hasPrefix(label) == true }
    }

    func shows(_ text: String) async -> Bool {
        await WatchTestSupport.eventually { self.texts.contains(text) }
    }
}

@MainActor private func signInViews<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
    ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { signInViews(type, in: $0) }
}

/// A service refused a call, because the saved sign-in lacks a permission. The
/// button that adds it is on the computer; the phone says so on the card.
@MainActor @Suite(.serialized)
struct SignInCardTests {
    private typealias Samples = SignInSamples
    private static let place = "Sign in on studio"
    private static let note = "This card has the button there, in Alfonso."
    private static let prompt = "Cedar wants to use “Execute”. The sign-in at Cloudflare doesn't allow it yet."
    private static let missing = "workers:write"
    private static let missingAfterChange = "workers:write, d1:write"

    @Test func theSamplesAreTheRecordedOnes() throws {
        #expect(try Samples.digest("SHA256SUMS") == "1dd4bcbbabef88f44e0b81d8f3cf997f26dbc0f80a341f170413aef4e3fcbcbc")
        let manifest = try String(contentsOf: Samples.root.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        var listed: Set<String> = []
        for line in manifest.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            let file = String(try #require(parts.last))
            #expect(try Samples.digest(file) == String(parts[0]), "\(file) changed")
            listed.insert(file)
        }
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: Samples.root.path)) == listed.union(["SHA256SUMS"]))
    }

    // MARK: Reading

    @Test func theCardIsReadTheSameFromBothReplies() throws {
        let card = try Samples.record(Samples.pendingCard())
        let page = try ElicitationReplyParser.page(from: Samples.parsed(Samples.pendingList()))
        #expect(page.unreadable.isEmpty)
        #expect(page.records == [card])
        #expect(card.signIn == .init(label: "Add access…", provider: "mcp", id: "oauth:mcp:mcp.cloudflare.com-08594bff",
                                     resource: "https://mcp.cloudflare.com/mcp",
                                     scopes: ["account:read", "user:read", "workers:read", "workers:write"]))
        #expect(card.isPending && card.withdrawnReason == nil)
        #expect(card.options.map(\.label) == ["Not now", "Don't ask again"])
        #expect(card.options.allSatisfy { $0.effect.isDecline && !card.requiresPresence(for: $0) })
    }

    /// Google and Slack come without an address: the vault knows it.
    @Test func aSignInWithoutAnAddressIsShownLikeEveryOther() throws {
        var wire = try Samples.parsed(Samples.pendingCard())
        wire["signIn"] = ["label": "Add permission…", "provider": "google-workspace", "id": "oauth:google-workspace",
                          "scopes": ["https://www.googleapis.com/auth/gmail.modify"]] as [String: Any]
        let card = try ElicitationRecord(wire: wire)
        #expect(card.signIn?.provider == "google-workspace" && card.signIn?.resource == nil)
        let texts = try texts(of: card, names: ["studio"])
        #expect(texts.contains("Sign in on studio") && texts.contains(Self.note))
        for option in card.options { #expect(texts.contains(option.label)) }
    }

    /// A sign-in the phone can't read costs only the line about it. The card
    /// still opens, and both answers stay.
    @Test func anUnreadableSignInLeavesOutOnlyItsBlock() throws {
        let wire = try Samples.parsed(Samples.pendingCard())
        let served = try #require(wire["signIn"] as? [String: Any])
        var damaged: [(String, Any?)] = [("missing", nil), ("text", "mcp"), ("number", 7), ("null", NSNull()), ("list", [served])]
        for member in ["label", "provider", "id", "resource", "scopes"] {
            if member != "resource" {
                var without = served
                without[member] = nil
                damaged.append(("without \(member)", without))
            }
            var mistyped = served
            mistyped[member] = 7
            damaged.append(("\(member) as a number", mistyped))
        }
        var mixed = served
        mixed["scopes"] = ["account:read", 7] as [Any]
        damaged.append(("a scope as a number", mixed))
        for (name, value) in damaged {
            var edited = wire
            edited["signIn"] = value
            let card = try ElicitationRecord(wire: edited)
            #expect(card.signIn == nil, "\(name)")
            let texts = try texts(of: card, names: ["studio"])
            #expect(texts.contains(Self.prompt), "\(name)")
            #expect(!texts.contains { $0.contains("Sign in on") } && !texts.contains(Self.note), "\(name)")
            for option in card.options { #expect(texts.contains(option.label), "\(name): \(option.label)") }
        }

        var newer = served
        newer["later"] = ["member": true]
        var tolerant = wire
        tolerant["signIn"] = newer
        #expect(try ElicitationRecord(wire: tolerant).signIn == Samples.record(Samples.pendingCard()).signIn)

        // Only ordinary cards carry one.
        var otherKind = wire
        otherKind["kind"] = "flow_decision"
        #expect(try ElicitationRecord(wire: otherKind).signIn == nil)
    }

    @Test func anotherSignInAloneChangesTheCard() throws {
        let before = try Samples.parsed(Samples.pendingCard())
        let after = try Samples.parsed(Samples.served("change-in-place", ["apps_after", "phone", "get"], .consentGet))
        var onlySignIn = before
        onlySignIn["signIn"] = after["signIn"]
        let first = try ElicitationRecord(wire: before)
        let second = try ElicitationRecord(wire: onlySignIn)
        try #require(first.facts == second.facts && first.prompt == second.prompt)
        #expect(first != second)
        #expect(!first.hasSameTerms(as: second))
    }

    // MARK: The block

    @Test func theOpenCardSaysWhereTheButtonIs() async throws {
        let computer = try SignInComputer(card: Samples.pendingCard(), list: Samples.pendingList())
        let page = try await SignInPage(computer, factsExpanded: true)
        defer { page.close() }
        let texts = page.texts
        for text in ["Cloudflare needs more access", Self.prompt, "Cloudflare", "Missing", Self.missing, "Counts for",
                     "Every Fonso that may use Cloudflare", Self.place, Self.note, "Not now", "Don't ask again",
                     "Fonsos then see only the tools that this sign-in allows."] {
            #expect(texts.contains(text), "missing \(text)")
        }
        // The provider, the id and the address are for the computer only.
        #expect(!texts.contains { $0.localizedCaseInsensitiveContains("mcp") })

        let elements = UIKitComparison.accessibility(in: page.window)
        let spoken = elements.filter { $0.label?.contains("Sign in on") == true || $0.label?.contains(Self.note) == true }
        #expect(spoken.map(\.label) == ["\(Self.place). \(Self.note)"])
        let block = try #require(spoken.first)
        #expect(block.traits == UIAccessibilityTraits.staticText.rawValue)
        let view = try #require(signInViews(ApprovalAXGroup.self, in: page.screen.view).first)
        #expect(signInViews(UIControl.self, in: view).isEmpty)
        #expect(!sequence(first: view as UIView, next: \.superview).contains { $0 is UIControl })

        let frame = try #require(block.frame)
        let facts = try #require(elements.first { $0.label == "Every Fonso that may use Cloudflare" }?.frame)
        let answer = try #require(elements.first { $0.label == "Not now" }?.frame)
        #expect(facts.maxY < frame.minY && frame.maxY < answer.minY)
    }

    @Test func theBlockNamesTheComputerThatServedTheCard() throws {
        var card = try Samples.record(Samples.pendingCard())
        let unnamed = "Sign in on the computer"
        for (names, computer, expected) in [(["studio"], 0, Self.place), (["studio", "Dev box"], 1, "Sign in on Dev box"),
                                            ([], 0, unnamed), ([" "], 0, unnamed), (["studio"], 1, unnamed)] {
            card.computer = computer
            let texts = try texts(of: card, names: names)
            #expect(Set(texts.filter { $0.hasPrefix("Sign in on") && !$0.contains(Self.note) }) == [expected])
            #expect(texts.contains(Self.note))
        }
    }

    private func texts(of card: ElicitationRecord, names: [String]) throws -> [String] {
        let computer = try SignInComputer(card: Samples.pendingCard(), list: Samples.pendingList())
        let view = ElicitationCardView(store: ElicitationStore(clients: [computer, computer]), record: card, computerNames: names)
        view.refreshContent()
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        return UIKitComparison.visibleTexts(in: view)
    }

    // MARK: Changes

    /// Another missing permission or another text keeps the card's id. The page
    /// that shows the card draws it anew, without moving or folding anything.
    @Test func theOpenCardChangesInPlace() async throws {
        let computer = try SignInComputer(
            card: Samples.served("change-in-place", ["phone_get_before"], .consentGet), list: Samples.pendingList())
        let watch = ScriptedWatch()
        await computer.serve(watch: watch)
        let page = try await SignInPage(computer, height: 420)
        defer { page.close() }
        #expect(await WatchTestSupport.eventually { await computer.cardReads == 1 })
        let watching = Task { await page.store.runWatches() }
        defer { watching.cancel() }

        let details = try #require(page.button("Details"))
        UIView.performWithoutAnimation { #expect(details.accessibilityActivate()) }
        #expect(page.texts.contains(Self.missing))
        let body = try #require(signInViews(ElicitationCardView.self, in: page.screen.view).first)
        let offset: CGFloat = 120
        try #require(body.contentSize.height - body.bounds.height > offset + 40)
        body.contentOffset.y = offset
        let installed = page.screen.screenReconfigurations

        func expectInPlace(_ step: Comment) {
            page.window.layoutIfNeeded()
            #expect(signInViews(ElicitationCardView.self, in: page.screen.view).first === body, step)
            #expect(page.screen.screenReconfigurations == installed, step)
            #expect(abs(body.contentOffset.y - offset) < 1, step)
            #expect(page.texts.contains(Self.place) && page.texts.contains(Self.note), step)
            #expect(page.button("Not now")?.isEnabled == true && page.button("Don't ask again")?.isEnabled == true, step)
            #expect(page.store.pending.map(\.elicitationID) == ["el_1"], step)
        }

        let after = try Samples.served("change-in-place", ["apps_after", "phone", "get"], .consentGet)
        let notice = try Samples.object("change-in-place", ["watch_item"])
        #expect(try ElicitationRecord(wire: #require(notice["card"])) == Samples.record(after))
        await computer.serve(card: after, list: try Samples.served("change-in-place", ["apps_after", "phone", "list"], .consentListPending))
        watch.send(WatchTestSupport.notice(notice))
        #expect(await page.shows(Self.missingAfterChange))
        #expect(!page.texts.contains(Self.missing))
        expectInPlace("another missing permission")

        // The recorded change keeps the title and the prompt. The requester can
        // change those on an open card too.
        var reworded = try Samples.parsed(after)
        let title = "Cloudflare needs other access"
        let prompt = "Maple wants to use “Execute”. The sign-in at Cloudflare doesn't allow it yet."
        reworded["title"] = title
        reworded["prompt"] = prompt
        await computer.serve(card: try Samples.bytes(reworded), list: try Samples.list([reworded]))
        watch.send(WatchTestSupport.notice(["type": ConsentWatchNotice.changed, "card": reworded]))
        #expect(await page.shows(prompt))
        #expect(page.texts.contains(title) && !page.texts.contains(Self.prompt))
        expectInPlace("another text")
        watching.cancel()
        await watching.value
    }

    // MARK: Endings

    @Test(arguments: [("closed-access-added", "access_added", "Access added"),
                      ("closed-without-reason", nil, "Withdrawn before you answered")] as [(String, String?, String)])
    func aCardThatWasTakenBackSaysWhy(file: String, reason: String?, words: String) async throws {
        let closed = try Samples.served(file, ["apps_get", "phone"], .consentGet)
        let record = try Samples.record(closed)
        #expect(record.withdrawnReason == reason)
        #expect(record.state == ElicitationWireKeys.stateWithdrawn && record.signIn != nil)
        #expect(try ElicitationRecord(wire: Samples.object(file, ["watch_item", "card"])) == record)

        let computer = try SignInComputer(card: Samples.pendingCard(), list: Samples.pendingList())
        let page = try await SignInPage(computer, rereadsQuickly: true)
        defer { page.close() }
        #expect(page.texts.contains(Self.place))
        await computer.serve(card: closed, list: try Samples.list())
        await page.store.refresh()
        #expect(await page.shows(words))
        let texts = page.texts
        #expect(Set(texts.filter { $0 == "Access added" || $0 == "Withdrawn before you answered" }) == [words])
        #expect(!texts.contains { $0.contains("Sign in on") } && !texts.contains(Self.note))
        #expect(page.button("Not now") == nil && page.button("Don't ask again") == nil)
        #expect(page.store.pending.isEmpty)
    }

    /// The phone can learn from the list that a card ended before it reads how.
    @Test func theBlockLeavesAsSoonAsTheListDropsTheCard() async throws {
        let computer = try SignInComputer(card: Samples.pendingCard(), list: Samples.pendingList())
        let page = try await SignInPage(computer)
        defer { page.close() }
        #expect(await WatchTestSupport.eventually { await computer.cardReads == 1 })
        await computer.serve(card: try Samples.pendingCard(), list: try Samples.list())
        await page.store.refresh()
        #expect(await WatchTestSupport.eventually { !page.texts.contains(Self.place) })
        #expect(page.button("Not now") == nil)
    }

    @Test func aReasonThisBuildDoesNotKnowReadsLikeNone() throws {
        var wire = try Samples.parsed(Samples.served("closed-access-added", ["apps_get", "phone"], .consentGet))
        let others: [Any] = ["later_reason", "", 7, NSNull(), ["access_added"]]
        for value in others {
            wire["withdrawnReason"] = value
            let card = try ElicitationRecord(wire: wire)
            #expect(ElicitationCardPresentation.outcomeLine(card, local: .none) == "Withdrawn before you answered", "\(value)")
        }
    }

    @Test(arguments: [("answered-not-now", "Not now"), ("answered-dont-ask", "Don't ask again")])
    func eachAnswerGoesOutWithOneTap(file: String, label: String) async throws {
        let computer = try SignInComputer(card: Samples.pendingCard(), list: Samples.pendingList())
        let reply = try Samples.served(file, ["answer"], .consentAnswer)
        let answered = try #require(try Samples.parsed(reply)["elicitation"] as? [String: Any])
        await computer.serve(answer: reply, answeredCard: try Samples.bytes(answered))
        let page = try await SignInPage(computer)
        defer { page.close() }
        page.window.layoutIfNeeded()
        let button = try #require(page.button(label))
        #expect(button.isEnabled)
        #expect(button.accessibilityLabel?.localizedCaseInsensitiveContains("verify") == false)
        #expect(button.accessibilityActivate())
        #expect(await page.shows("You chose: \(label)"))

        // The recorded answer names the card and the choice. The phone adds
        // only the features it can show, and no word of an owner check.
        let sent = try Samples.object(file, ["answer", "params"])
        #expect(await computer.answers == [.init(
            elicitationID: sent["elicitationId"] as? String, choiceID: sent["choiceId"] as? String,
            fields: (Array(sent.keys) + [ElicitationWireKeys.paramClientFeatures]).sorted())])
        #expect(!page.texts.contains { $0.contains("Sign in on") } && !page.texts.contains(Self.note))
        #expect(page.store.pending.isEmpty)
    }

    // MARK: Pictures

    struct Picture: CustomTestStringConvertible, Sendable {
        let name: String
        let style: UIUserInterfaceStyle
        var category: UIContentSizeCategory = .large
        var testDescription: String { name }
    }

    nonisolated static let pictures = [
        Picture(name: "light", style: .light), Picture(name: "dark", style: .dark),
        Picture(name: "largest-text", style: .light, category: .accessibilityExtraExtraExtraLarge),
    ]

    /// Draws the card with its facts open. Pictures are kept only when a render
    /// folder is set; a card taller than the screen gets a second one of the block.
    @Test(arguments: pictures)
    func theCardIsDrawnWithItsBlock(_ picture: Picture) async throws {
        let computer = try SignInComputer(card: Samples.pendingCard(), list: Samples.pendingList())
        let store = ElicitationStore(clients: [computer])
        await store.refresh()
        let card = try #require(store.pending.first)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.overrideUserInterfaceStyle = picture.style
        window.traitOverrides.preferredContentSizeCategory = picture.category
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let view = ElicitationCardView(store: store, record: card, factsExpanded: true, computerNames: ["studio"])
        window.rootViewController = ApprovalCardTestHost(view, asker: AskAsker.resolve(card, in: AgentCreatureDirectory()))
        window.makeKeyAndVisible()
        view.refreshContent()
        window.layoutIfNeeded()

        let output = try TestRenders.folder("sign-in-card")
        func save(_ name: String) throws {
            let capture = try UIKitComparison.capture(window)
            guard let output else { return }
            try capture.png.write(to: output.appendingPathComponent("\(name).png"))
            try capture.writeAccessibility(to: output, named: name)
        }
        try save(picture.name)
        let block = try #require(signInViews(ApprovalAXGroup.self, in: view).first)
        let lowest = view.contentSize.height - view.bounds.height
        if lowest > 0 {
            let top = block.convert(block.bounds, to: view).minY - 40
            view.setContentOffset(CGPoint(x: 0, y: min(max(0, top), lowest)), animated: false)
            window.layoutIfNeeded()
            try save("\(picture.name)-block")
        }

        let labels = signInViews(UILabel.self, in: block)
        #expect(labels.map(\.text) == [Self.place, Self.note])
        #expect(!UIKitComparison.truncations(in: window).contains { $0.text == Self.place || $0.text == Self.note })
        let fonts = labels.map(\.font.pointSize)
        if picture.category == .large {
            // The first line looks like a fact's value, the second like a fact's name.
            #expect(fonts == [AskPageFonts.body.pointSize, AskPageFonts.meta.pointSize])
        } else {
            #expect(fonts[0] > AskPageFonts.body.pointSize && fonts[1] > AskPageFonts.meta.pointSize)
        }
    }
}
