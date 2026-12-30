import Foundation
import SubcChatAskSupport
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The list the home screen's bell opens: the computers that need a look,
/// then every approval card, each naming who it is from, then asks under
/// their agents, then the asks no agent's page shows.
@MainActor
struct AttentionListTests {
    typealias K = ElicitationWireKeys

    /// Every approval card is listed, in the agent page's order: a card that
    /// stops its agent first, then the longest-waiting, then what this app
    /// couldn't read. Only a readable card opens.
    @Test func everyApprovalCardIsListedInPageOrder() throws {
        var blocking = ConsentFixture.record(id: "eli_blocking", head: "agt_pine", blockUntilMs: 99_000)
        blocking[K.createdAtMs] = 8_000
        var basal = ConsentFixture.record(id: "eli_basal", head: nil)
        basal[K.createdAtMs] = 5_000
        let items = AgentPagePresentation.attentionApprovals(
            consents: [try ElicitationRecord(wire: basal), try ElicitationRecord(wire: blocking)],
            unreadable: [
                UnreadableElicitationRow(elicitationID: nil, headAgentID: nil, prompt: "Install an automation?", reason: "bad"),
            ],
            directory: AgentCreatureDirectory())
        #expect(items.map(\.id) == [
            "consent:" + Self.cardKey("eli_blocking"), "consent:" + Self.cardKey("eli_basal"), "unreadable:consent:#0",
        ])
        #expect(items.map(\.opens) == [true, true, false])
        #expect(items.last?.question == "Install an automation?")
        #expect(AgentPagePresentation.attentionApprovals(
            consents: [], unreadable: [], directory: AgentCreatureDirectory()).isEmpty)
    }

    /// An approval card names who it is from, as its page's bar would: the
    /// agent, using the card's own label when the home screen doesn't list
    /// it, or the module that raised a card no agent owns. A card naming
    /// neither uses the approval header's fallback. Cards that belong to an agent are named too,
    /// since cards from every agent and module sit together in the list.
    @Test func approvalCardsSayWhoTheyAreFrom() throws {
        func card(_ id: String, subject: [String: Any], module: String?) throws -> ElicitationRecord {
            var wire = ConsentFixture.record(id: id)
            wire[K.subject] = subject
            if let module { wire[K.requesterName] = module }
            return try ElicitationRecord(wire: wire)
        }
        let consents = [
            try card("eli_basal", subject: [K.subjectLabel: "operator"], module: "Basal"),
            try card("eli_plex", subject: [K.subjectHeadAgentID: "agt_pine", K.subjectLabel: "PINE"], module: "Cerebellum"),
            try card("eli_worker", subject: [
                K.subjectHeadAgentID: "agt_pine", K.subjectLabel: "PINE", K.subjectViaWorker: true,
            ], module: nil),
            try card("eli_nobody", subject: [K.subjectLabel: "operator"], module: nil),
        ]

        let bylines = Dictionary(uniqueKeysWithValues: AgentPagePresentation
            .attentionApprovals(consents: consents, unreadable: [], directory: ChoicePhone.directory(["agt_pine": "PINE"]))
            .map { ($0.id, $0.byline) })
        #expect(bylines["consent:" + Self.cardKey("eli_basal")] == "Basal asks")
        #expect(bylines["consent:" + Self.cardKey("eli_plex")] == "PINE asks")
        #expect(bylines["consent:" + Self.cardKey("eli_worker")] == "One of PINE's workers asks")
        #expect(bylines["consent:" + Self.cardKey("eli_nobody")] == "Approval needed")
        // The label is only the computer's word for a Fonso that this phone doesn't know.
        #expect(AgentPagePresentation.attentionApprovals(consents: consents, unreadable: [], directory: AgentCreatureDirectory())
            .compactMap(\.byline).filter { $0.contains("PINE") }.sorted()
            == ["A worker of PINE ‹agt_pine› asks", "PINE ‹agt_pine› asks"])

        // On an agent's own page the notes carry no name: they are all that
        // agent's.
        let own = AgentPagePresentation.needsYou(
            agentID: "agt_pine", session: nil, asks: [], consents: consents)
        #expect(own?.map(\.byline) == [nil, nil])
    }

    /// A question that needs more lines than it gets ends with "…", so nobody takes the piece for the whole question.
    @Test(arguments: [2, 3])
    func aCutQuestionSaysThatMoreFollows(_ lines: Int) {
        let words = NSAttributedString(string: "When you save a key and the computer doesn't confirm it, should the phone stop sending it once you leave the page?",
                                       attributes: [.font: BellDrawing.question])
        let frame = CGRect(x: 0, y: 0, width: 300, height: CGFloat(lines) * BellDrawing.line(BellDrawing.question))
        func label(_ lines: Int) -> BellProseLabel {
            .init(text: BellDrawing.standardLineBreaks(words), font: BellDrawing.question, measuredFrame: frame, layoutWidth: frame.width, lines: lines)
        }
        #expect(label(lines).lineBreakMode == .byTruncatingTail)
        #expect(label(0).lineBreakMode == .byWordWrapping)
    }

    /// A Fonso's name never stands without its picture. An asker that has none keeps the shield.
    @Test func anApprovalShowsThePictureOfTheFonsoThatAsks() throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { _ in }
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "agt_pine", name: "PINE", harness: "broca", session: "s", creature: picture)])
        var module = ConsentFixture.record(id: "eli_basal", head: nil)
        module[K.requesterName] = "Basal"
        let items = AgentPagePresentation.attentionApprovals(
            consents: [try ElicitationRecord(wire: ConsentFixture.record(id: "eli_plex", head: "agt_pine")), try ElicitationRecord(wire: module)],
            unreadable: [], directory: directory)
        #expect(items.count == 2)
        for item in items {
            let note = NeedsYouNoteView(approvalStyle: true)
            note.configure(.init(item: item, question: NSAttributedString(string: item.question), approvalStyle: true), width: 366) { _ in }
            func images(_ view: UIView) -> [UIImage] { [(view as? UIImageView)?.image].compactMap(\.self) + view.subviews.flatMap(images) }
            let isPlex = item.byline == "PINE asks"
            #expect((item.creature === picture) == isPlex)
            #expect(images(note).contains { $0 === picture } == isPlex, "\(item.byline ?? "")")
            #expect(images(note).count == 2, "one picture or shield, and the arrow")
        }
    }

    @Test func moduleBylinesNameOnlyTheComputerAnApprovalChanges() throws {
        let directory = ChoicePhone.directory(["agt_ale": "ALE"])
        func byline(_ record: ElicitationRecord, _ names: [String]) throws -> String? {
            let notes = AgentPagePresentation.attentionApprovals(
                consents: [record], unreadable: [], directory: directory, computerNames: names)
            return try #require(notes.first).byline
        }

        var wire = ConsentFixture.record(head: nil)
        wire[K.requesterName] = "Plexus"
        var local = try ElicitationRecord(wire: wire)
        #expect(try byline(local, ["Studio"]) == "Plexus asks")
        local.computer = 1
        let names = ["Studio", "Test VM"]
        #expect(try byline(local, names) == "Plexus on Test VM asks")
        #expect(try byline(local, ["Studio", ""]) == "Plexus asks")
        local.computer = 2
        #expect(try byline(local, names) == "Plexus asks")

        // Only Cingulate's `applies_to` mark says a card changes every computer.
        wire["appliesTo"] = "every_computer"
        var everywhere = try ElicitationRecord(wire: wire)
        everywhere.computer = 1
        #expect(try byline(everywhere, names) == "Plexus asks")
        // A value this build doesn't know counts as absent: one computer.
        for value in ["some_later_reach", ""] {
            wire["appliesTo"] = value
            var unknown = try ElicitationRecord(wire: wire)
            unknown.computer = 1
            #expect(try byline(unknown, names) == "Plexus on Test VM asks")
        }
        wire.removeValue(forKey: "appliesTo")

        // `scope` names what the request is about (an ability, a flow), never
        // which computers it changes, whether it is a string or an object.
        for value: Any in ["fleet", ["ability": "@cortexkit/ability-calendar"]] {
            wire["scope"] = value
            var scoped = try ElicitationRecord(wire: wire)
            scoped.computer = 1
            #expect(try byline(scoped, names) == "Plexus on Test VM asks")
        }
        wire.removeValue(forKey: "scope")
        wire[K.subject] = [K.subjectHeadAgentID: "agt_ale", K.subjectLabel: "ALE"]
        #expect(try byline(ElicitationRecord(wire: wire), names) == "ALE asks · Studio")
        wire[K.subject] = [K.subjectHeadAgentID: "agt_ale", K.subjectLabel: "ALE", K.subjectViaWorker: true]
        #expect(try byline(ElicitationRecord(wire: wire), names) == "One of ALE's workers asks · Studio")
    }

    @Test(arguments: [false, true])
    func anAgentApprovalNamesTheTargetEvenWhenAnotherComputerAsked(worker: Bool) async throws {
        var wire = ConsentFixture.record()
        wire[K.subject] = [K.subjectHeadAgentID: "agt_ale", K.subjectLabel: "ALE", K.subjectViaWorker: worker]
        wire[K.prompt] = "A program on Studio asks to use this app."
        let names = ["Studio", "Test VM"]
        let requester = worker ? "One of ALE's workers asks" : "ALE asks"
        for scope in [nil, "future_value", "every_computer"] as [String?] {
            wire["appliesTo"] = scope
            var record = try ElicitationRecord(wire: wire)
            record.computer = 1
            let client = ScriptedConsentClient()
            let store = ElicitationStore(clients: [client, client])
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            let directory = ChoicePhone.directory(["agt_ale": "ALE"])
            let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: names, directory: directory)
            let items = AgentPagePresentation.attentionApprovals(
                consents: [record], unreadable: [], directory: directory, computerNames: names)
            let all = scope == "every_computer"
            try await withApproval(screen, store: store) { header, body in
                #expect(SecretUseSamples.accessibilityLabels(in: header).contains(requester.replacingOccurrences(of: "'", with: "’")))
                #expect(SecretUseSamples.accessibilityLabels(in: body).contains(all ? "On every computer" : "On Test VM"))
            }
            #expect(items.first?.byline == (all ? requester : "\(requester) · Test VM"))
        }
    }

    @Test func aPlainModuleCardKeepsALongComputerNameOutOfTheOneLineHeader() async throws {
        var wire = ConsentFixture.record(head: nil)
        wire[K.requesterName] = "Service Connections"
        var record = try ElicitationRecord(wire: wire)
        record.computer = 1
        let target = "Development computer for the Barcelona project"
        let names = ["Studio", target]
        let client = ScriptedConsentClient()
        let store = ElicitationStore(clients: [client, client])
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: names)
        try await withApproval(screen, store: store) { header, body in
            #expect(SecretUseSamples.accessibilityLabels(in: header).contains("Service Connections asks"))
            func labels(_ view: UIView) -> [UILabel] {
                ((view as? UILabel).map { [$0] } ?? []) + view.subviews.flatMap(labels)
            }
            let line = try #require(labels(body).first { $0.text == "On \(target)" })
            #expect(line.numberOfLines == 0)
            #expect(line.frame.width > 0)
            #expect(line.bounds.height >= line.font.lineHeight * 2)
            #expect(line.bounds.height >= line.sizeThatFits(CGSize(width: line.bounds.width, height: .greatestFiniteMagnitude)).height)
        }
    }

    @Test func structuredModuleCardAndItsApprovalRowSpeakTheSameComputerName() async throws {
        var record = try await BasalFlowCardSamples.Card.agentUpdate.record()
        try #require(record.hasStructuredSections)
        record.computer = 1
        let names = ["Studio", "Test VM"]
        let client = ScriptedConsentClient()
        let store = ElicitationStore(clients: [client, client])
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let directory = AgentCreatureDirectory()
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: names, directory: directory)
        let expected = "Automations on Test VM asks"
        try await withApproval(screen, store: store) { bar, body in
            #expect(SecretUseSamples.accessibilityLabels(in: bar).contains("Automations asks"))
            #expect(SecretUseSamples.accessibilityLabels(in: body).contains("On Test VM"))
        }

        let items = AgentPagePresentation.attentionApprovals(
            consents: [record], unreadable: [], directory: directory, computerNames: names)
        let item = try #require(items.first)
        let row = NeedsYouNoteView(approvalStyle: true)
        row.configure(.init(item: item, question: NSAttributedString(string: item.question)), width: 360) { _ in }
        #expect(row.accessibilityLabel?.hasPrefix("\(expected), \(item.question)") == true)
    }

    private func withApproval(_ screen: ElicitationScreen, store: ElicitationStore,
                              check: @MainActor (AskPageHeader, ApprovalPageView) throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow, window = UIWindow(windowScene: scene)
        window.frame = .init(x: 0, y: 0, width: 320, height: 640)
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(screen, in: window)
        let body = try #require(screen.view.subviews.compactMap { $0 as? ApprovalPageView }.first)
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return store.desk.showing.words != nil && !SecretUseSamples.accessibilityLabels(in: body).isEmpty
        })
        try check(#require(screen.view.subviews.compactMap { $0 as? AskPageHeader }.first), body)
    }

    /// "Other requests" holds the asks no agent's page shows, readable or
    /// not, oldest first, with no name: an ask record carries only the id of
    /// the session that asked, and no agent in the dock runs it. Approval
    /// cards are never there; they are all in the approvals section.
    @Test func otherRequestsHoldOnlyAsks() throws {
        let items = AgentPagePresentation.otherAsks(
            asks: [try Self.ask(id: "ask_new", askedAt: 9_000), try Self.ask(id: "ask_old", askedAt: 1_000)],
            unreadable: [UnreadableAskRow(requestID: "ask_broken", askerSessionID: nil, question: nil, reason: "bad")])
        #expect(items.map(\.id) == ["ask:ask_old", "ask:ask_new", "unreadable:ask:ask_broken"])
        #expect(items.map(\.opens) == [true, true, false])
        #expect(items.last?.question == AgentPagePresentation.unreadableAskQuestion)
        #expect(items.allSatisfy { $0.byline == nil }, "an ask named someone")
    }

    // MARK: Every agent's group

    /// Each agent with something waiting gets a group under its name, holding
    /// exactly the notes its own page shows; an agent with nothing waiting
    /// gets none.
    @Test func eachAgentWithSomethingWaitingGetsItsOwnGroup() throws {
        let rows = [
            try Self.row("agt_a", name: "ALE", session: "ses_a"),
            try Self.row("agt_b", name: "SUKI", session: "ses_b"),
            try Self.row("agt_c", name: "FERN", session: "ses_c"),
        ]
        let asks = [
            try Self.ask(id: "ask_a1", session: "ses_a", askedAt: 1_000),
            try Self.ask(id: "ask_b1", session: "ses_b", askedAt: 2_000),
            try Self.ask(id: "ask_a2", session: "ses_a", askedAt: 3_000),
        ]
        let groups = AgentPagePresentation.needsYouGroups(rows: rows, asks: asks, consents: [])
        #expect(groups.map(\.agentID) == ["agt_a", "agt_b"], "an agent with nothing waiting got a group")
        #expect(groups.map(\.name) == ["ALE", "SUKI"])
        #expect(groups.first?.items.map(\.id) == ["ask:ask_a1", "ask:ask_a2"])
        for group in groups {
            let session = rows.first { $0.agentId == group.agentID }?.residence?.session
            let page = AgentPagePresentation.needsYou(
                agentID: group.agentID, session: session, asks: asks, consents: [])
            #expect(group.items == page, "\(group.name)'s group differs from the notes on its own page")
        }
    }

    /// The agent whose first note stops it comes first, then the agent whose
    /// first note has waited longest.
    @Test func theMostPressingAgentComesFirst() throws {
        let rows = [
            try Self.row("agt_a", name: "ALE", session: "ses_a"),
            try Self.row("agt_b", name: "SUKI", session: "ses_b"),
            try Self.row("agt_c", name: "FERN", session: "ses_c"),
        ]
        var blocking = ConsentFixture.record(id: "eli_c", head: "agt_c", blockUntilMs: 99_000)
        blocking[K.createdAtMs] = 9_000
        let groups = AgentPagePresentation.needsYouGroups(
            rows: rows,
            asks: [
                try Self.ask(id: "ask_a", session: "ses_a", askedAt: 5_000),
                try Self.ask(id: "ask_b", session: "ses_b", askedAt: 2_000),
            ],
            consents: [try ElicitationRecord(wire: blocking)])
        #expect(groups.map(\.agentID) == ["agt_c", "agt_b", "agt_a"])
    }

    /// A worker's ask belongs to its lead agent's group, and an agent listed
    /// by two computers is grouped once.
    @Test func aWorkersAskJoinsItsLeadAgentWhoIsGroupedOnce() throws {
        let ale = try Self.row("agt_a", name: "ALE", session: "ses_a")
        let groups = AgentPagePresentation.needsYouGroups(
            rows: [ale, ale],
            asks: [try Self.ask(id: "ask_worker", session: "ses_worker", head: "agt_a", askedAt: 1_000)],
            consents: [])
        #expect(groups.count == 1, "an agent listed twice got two groups")
        #expect(groups.first?.items.map(\.id) == ["ask:ask_worker"])
    }

    /// The list puts the computers first, then the approval cards, then the
    /// agents' asks, then the asks no agent's page shows; and the home
    /// screen's poll builds the agents' groups from asks alone, since their
    /// approval cards are listed above. That is in code this test doesn't
    /// run, so the source is checked, after the check is shown to catch a
    /// list without the computers, approvals listed after the asks, and
    /// groups that repeat their approval cards.
    @Test func theListPutsComputersThenApprovalsThenAgentsThenOthers() throws {
        func wired(_ list: String, _ host: String) -> Bool {
            let order = [
                "for problem in problems", "for item in model.shownApprovals", "for group in model.shownAskGroups",
                "for item in model.shownOtherAsks",
            ]
            let positions = order.compactMap { list.range(of: $0)?.lowerBound }
            return positions.count == order.count && positions == positions.sorted()
                && host.contains("attentionList.askGroups = AgentPagePresentation.ordered(groups, .oldestFirst)")
                && host.contains("case .consent: return false")
        }
        let list = """
            for problem in problems { ProblemCard(problem: $0) }
            for item in model.shownApprovals { item in }
            for group in model.shownAskGroups { group in }
            for item in model.shownOtherAsks { item in }
            """
        let host = """
            attentionList.askGroups = AgentPagePresentation.ordered(groups, .oldestFirst)
            case .consent: return false
            """
        #expect(wired(list, host))
        #expect(!wired(list.replacingOccurrences(of: "for problem in problems", with: "if false"), host),
                "the check passes a list without the computers")
        let approvalsLast = """
            for problem in problems { ProblemCard(problem: $0) }
            for group in model.shownAskGroups { group in }
            for item in model.shownOtherAsks { item in }
            for item in model.shownApprovals { item in }
            """
        #expect(!wired(approvalsLast, host), "the check passes approvals listed after the asks")
        #expect(!wired(list, host.replacingOccurrences(of: "case .consent: return false", with: "case .consent: return true")),
                "the check passes agents' groups that repeat their approval cards")
        #expect(wired(
            try Self.source("Alfonso/Home/AttentionListView.swift"),
            try Self.source("Alfonso/Home/HomeShellLiveHost.swift")))
    }

    // MARK: The reader's order

    /// Newest first flips only the order by time: a note that stops its
    /// agent stays first, and a note with no time stays last.
    @Test func newestFirstFlipsOnlyTheOrderByTime() {
        let items = [
            Self.note("old", at: 1_000), Self.note("new", at: 9_000), Self.note("untimed", at: nil),
            Self.note("stops", at: 5_000, blocking: true), Self.note("middle", at: 4_000),
        ]
        #expect(AgentPagePresentation.ordered(items, .oldestFirst).map(\.id)
            == ["ask:stops", "ask:old", "ask:middle", "ask:new", "ask:untimed"])
        #expect(AgentPagePresentation.ordered(items, .newestFirst).map(\.id)
            == ["ask:stops", "ask:new", "ask:middle", "ask:old", "ask:untimed"])
    }

    /// Newest first orders each agent's asks newest first, and the agents by
    /// their newest ask. An agent whose first note stops it stays first.
    @Test func newestFirstReordersTheAgentsToo() throws {
        let rows = [
            try Self.row("agt_a", name: "ALE", session: "ses_a"),
            try Self.row("agt_b", name: "SUKI", session: "ses_b"),
            try Self.row("agt_c", name: "FERN", session: "ses_c"),
        ]
        var blocking = ConsentFixture.record(id: "eli_c", head: "agt_c", blockUntilMs: 99_000)
        blocking[K.createdAtMs] = 500
        let groups = AgentPagePresentation.needsYouGroups(
            rows: rows,
            asks: [
                try Self.ask(id: "ask_a1", session: "ses_a", askedAt: 1_000),
                try Self.ask(id: "ask_a2", session: "ses_a", askedAt: 2_000),
                try Self.ask(id: "ask_b1", session: "ses_b", askedAt: 3_000),
            ],
            consents: [try ElicitationRecord(wire: blocking)])
        #expect(groups.map(\.agentID) == ["agt_c", "agt_a", "agt_b"])
        #expect(AgentPagePresentation.ordered(groups, .oldestFirst) == groups, "oldest first changed the list's order")

        let newest = AgentPagePresentation.ordered(groups, .newestFirst)
        #expect(newest.map(\.agentID) == ["agt_c", "agt_b", "agt_a"], "the agent with the newest ask isn't next")
        #expect(newest.last?.items.map(\.id) == ["ask:ask_a2", "ask:ask_a1"], "an agent's asks aren't newest first")
    }

    // MARK: Wiring

    /// The two card styles share a measured row, and the sheet pushes its
    /// pages without a zoom. A zoom inside a sheet can hide the sheet itself.
    @Test func theSheetsPagesSlideInWithoutAZoom() throws {
        let list = try Self.source("Alfonso/Home/AttentionListView.swift")
        #expect(list.contains(".note(item, approval: true"))
        #expect(list.contains(".note(item, approval: false"))
        #expect(list.contains("NeedsYouNoteView(approvalStyle: approval)"))
        let sheet = try Self.source("Alfonso/Navigation/AttentionSheetController.swift")
        #expect(sheet.contains("animated: Bool = true"))
        #expect(sheet.contains("pushViewController(page, animated: animated)"))
        #expect(!sheet.contains("preferredTransition"))
    }

    /// The heading sends the selected agent to the home coordinator, which
    /// brings its board forward rather than opening a page in the sheet.
    @Test func anAgentsHeadingOpensItsBoard() throws {
        let list = try Self.source("Alfonso/Home/AttentionListView.swift")
        let sheet = try Self.source("Alfonso/Navigation/AttentionSheetController.swift")
        let host = try Self.source("Alfonso/Home/HomeShellLiveHost.swift")
        #expect(list.contains("action: { [weak self] in self?.openAgent(group.agentID) }"))
        #expect(sheet.contains("openAgent: { model.onOpenAgent?($0) }"))
        #expect(host.contains("attentionList.onOpenAgent = { [weak self] agentID in self?.openAgentBoard(agentID) }"))
    }

    /// The title has one glass group with Order and a Close X. The Notices
    /// tab hides Order but still allows the reader to close the sheet.
    @Test func theTitleRowPillHoldsTheOrderButtonAndClose() throws {
        let list = try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(
            at: UserFacingCopyTestsHelpers.repositoryRoot.appendingPathComponent("Alfonso/Home/AttentionListView.swift"))
        let sheet = try Self.source("Alfonso/Navigation/AttentionSheetController.swift")
        #expect(list.contains("titleGlass.contentView.addSubview(orderButton)"))
        #expect(list.contains("titleGlass.contentView.addSubview(closeButton)"))
        #expect(list.contains("(closeButton, \"xmark\", \"Close\")"))
        #expect(list.contains("orderButton.isHidden = !showOrder"))
        #expect(list.contains("let showOrder = snapshot.page.tab != .notices"))
        #expect(list.contains("self?.model.order = order"))
        #expect(list.contains("self?.close()"))
        #expect(sheet.contains("close: { model.isPresented = false }"))
    }

    // MARK: Helpers

    /// The phone's key for a card the first paired computer served, which is
    /// what a card's note is keyed by.
    private static func cardKey(_ id: String) -> String {
        ElicitationRecord.key(id, computer: 0)
    }

    private static func ask(id: String, askedAt: Int64) throws -> AskRequest {
        let data = try JSONSerialization.data(withJSONObject: [
            "requestID": id, "askerSessionID": "ses_gone", "recipientKind": "user",
            "question": "Question \(id)?", "askedAt": askedAt,
        ])
        return try JSONDecoder().decode(AskRequest.self, from: data)
    }

    private static func note(
        _ id: String, at time: Int64?, blocking: Bool = false
    ) -> AgentPagePresentation.NeedsYouItem {
        AgentPagePresentation.NeedsYouItem(
            source: .ask(requestID: id), question: "Question?", options: [],
            isBlocking: blocking, isHardToUndo: false, raisedAtMs: time)
    }

    private static func row(_ agentID: String, name: String, session: String?) throws -> AgentFleetRow {
        var json: [String: Any] = ["agentId": agentID, "displayName": name]
        json["residence"] = session.map { ["harness": "opencode", "state": "active", "session": $0] } ?? NSNull()
        return try JSONDecoder().decode(AgentFleetRow.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private static func ask(
        id: String, session: String, head: String? = nil, askedAt: Int64
    ) throws -> AskRequest {
        var json: [String: Any] = [
            "requestID": id, "askerSessionID": session, "recipientKind": "user",
            "question": "Question \(id)?", "askedAt": askedAt,
        ]
        if let head { json["headAgentId"] = head }
        return try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private static func source(_ path: String) throws -> String {
        try String(
            contentsOf: TestFolders.repository
                .appendingPathComponent(path),
            encoding: .utf8)
    }
}
