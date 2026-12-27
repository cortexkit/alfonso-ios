import SubcChatAskSupport
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct HireDecisionPageTests {
    @Test(arguments: [false, true])
    func changeFirstPrefillsFromTheServingComputerAndSendsTheProposal(_ replacePersona: Bool) async throws {
        let body = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let fleetURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fleet-status-v1/response.reporting-tree.json")
        let fleet = try Data(contentsOf: fleetURL)
        let source = try ProposalHiringComputer(id: "studio", body: body, fleet: fleet)
        let other = try ProposalHiringComputer(id: "desk")
        let environment = proposalEnvironment(other)
        let engine = AskListViewModel(clients: [other, source])
        let read = try #require(await engine.loadDetail(requestID: "ask-persona-sample"))
        let home = HomeShellLiveCoordinator(client: other, fleetClients: [other, source],
            computerNames: ["Desk", "Studio"], toasts: environment.toasts, chatLinks: ChatLinks(), fleetCache: nil)
        try #require(await home.pollOnce())
        let page = AskRecordScreen(requestID: read.requestID, engine: engine, initial: read, computerNames: ["Desk", "Studio"],
            environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundInactive,
            openHire: { route, presenter in home.openHire(route, from: presenter) })
        try await withProposalWindow(page) {
            try #require(await WatchTestSupport.eventually { page.view.button("Change first…") != nil })
            let destinations = page.view.descendants.filter { $0.accessibilityIdentifier == "Value: Computer" }
            #expect(destinations.compactMap { ($0 as? UILabel)?.text } == ["Studio"])
            let change = try #require(page.view.button("Change first…"))
            #expect(change.accessibilityActivate())
            try #require(await WatchTestSupport.eventually {
                presentationFinished(from: page)
            })
            let form = try #require(page.presentedViewController as? HiringForm)
            #expect(form.place.name == "Reef")
            #expect(form.place.title == "Into Reef · reports to MC")
            let texts = form.view.descendants.compactMap { ($0 as? UILabel)?.text }
            #expect(texts.contains("Into Reef · reports to MC\nOn Studio"))
            #expect(texts.filter { $0 == "On Studio" }.count == 1)
            #expect(texts.contains("/work/hire-persona/project"))
            #expect(form.nameEditor.text == "persona-hire")
            #expect(form.purposeEditor.text == "Triage new GitHub issues for this project.")
            try #require(await WatchTestSupport.eventually {
                form.view.hiringControl("Model")?.accessibilityValue == "Claude Opus 4.7"
                    && form.view.hiringControl("Issue Triage") != nil
            })
            if replacePersona {
                try #require(form.view.hiringControl("Issue Triage")).sendActions(for: .touchUpInside)
                try #require(await WatchTestSupport.eventually {
                    presentationFinished(from: form)
                })
                let picker = try #require(form.presentedViewController)
                try #require(picker.view.hiringControl("SWE head")).sendActions(for: .touchUpInside)
                try #require(await WatchTestSupport.eventually {
                    form.presentedViewController == nil && form.transitionCoordinator == nil && picker.viewIfLoaded?.window == nil
                })
                #expect(form.view.hiringControl("SWE head") != nil)
            }
            try #require(await WatchTestSupport.eventually {
                form.view.hiringControl("Hire persona-hire")?.isEnabled == true
            })
            try #require(form.view.hiringControl("Hire persona-hire")).sendActions(for: .touchUpInside)
            try #require(await WatchTestSupport.eventually { presentationFinished(from: form) })
            try #require(await WatchTestSupport.eventually { await source.sentHire != nil })
            let request = try #require(await source.sentHire)
            let sent = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
            let original = try #require(JSONSerialization.jsonObject(with: HireDecisionFixture.extract("hireDecision", from: body)) as? [String: Any])
            #expect(sent["proposal"] as? String == "ask-persona-sample")
            for key in ["configuration", "model", "placement", "start_folder"] {
                #expect(try #require(sent[key] as? NSObject) == original[key] as? NSObject, "\(key)")
            }
            let persona: Any? = replacePersona ? "@cortexkit/persona-swe-head" : original["persona"]
            #expect(try #require(sent["persona"] as? NSObject) == persona as? NSObject)
            #expect(await other.sentHire == nil)
            #expect(await other.inventoryReads == 0)
        }
    }

    @Test func aRoomAskDoesNotOfferChangeFirstUntilItsComputerAllowsHiring() async throws {
        let body = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let source = try ProposalHiringComputer(id: "studio", body: body, offered: nil)
        let other = try ProposalHiringComputer(id: "desk")
        let environment = proposalEnvironment(other)
        let page = RoomVerifiedAskScreen(requestID: "ask-persona-sample", client: source, computerName: "Studio",
            environment: environment, activity: UserActivityMonitor(), sceneState: .foregroundInactive,
            openHire: { _, _ in Issue.record("Hiring isn't offered by the room's computer.") })
        defer { Task { await source.setOffer(false) } }
        try await withProposalWindow(page) {
            try #require(await WatchTestSupport.eventually { page.view.button("Hire persona-hire") != nil })
            #expect(page.view.words.contains("Computer") && page.view.words.contains("Studio"))
            try #require(await WatchTestSupport.eventually { await source.hireOfferReads > 0 })
            #expect(page.view.button("Change first…") == nil)
            await source.setOffer(false)
            try #require(await WatchTestSupport.eventually { await source.hireOfferAnswers > 0 })
            await WatchTestSupport.settle()
            #expect(page.view.button("Change first…") == nil)
            #expect(await other.hireOfferReads == 0)
        }
    }

    @Test func aMissingProposalProjectShowsAToastInsideTheBellInsteadOfAForm() async throws {
        let body = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let source = try ProposalHiringComputer(id: "studio", body: body)
        let environment = proposalEnvironment(source)
        let home = HomeShellLiveCoordinator(client: source, computerNames: ["Studio"], toasts: environment.toasts,
            chatLinks: ChatLinks(), fleetCache: nil)
        let bell = AttentionSheetController(model: AttentionModel(), environment: environment, activity: UserActivityMonitor(),
            sceneState: .foregroundInactive, openHire: { route, presenter in
                home.openHire(route, from: presenter, toastPlacement: .bottom)
            })
        try await withProposalWindow(bell) {
            bell.open(.ask(.init(requestID: "ask-persona-sample")))
            let page = try #require(bell.topViewController as? AskRecordScreen)
            try #require(await WatchTestSupport.eventually {
                page.view.button("Change first…") != nil && bell.transitionCoordinator == nil && page.viewIfLoaded?.window != nil
            })
            #expect(try #require(page.view.button("Change first…")).accessibilityActivate())
            let message = "This proposal's project isn't on Studio any more."
            try #require(await WatchTestSupport.eventually { environment.toasts.current?.text == message })
            #expect(environment.toasts.current?.route == nil)
            #expect(page.presentedViewController == nil && bell.presentedViewController == nil)
            #expect(await WatchTestSupport.eventually {
                bell.view.descendants.contains { $0.accessibilityLabel == message }
            })
        }
    }

    private func proposalEnvironment(_ client: any ManagementClient) -> AppEnvironment {
        AppEnvironment(managementClient: client, transportDescription: "fixtures",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
    }

    private func withProposalWindow(_ controller: UIViewController, check: () async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { controller }) { _, _ in
            try await check()
        }
    }

    private func presentationFinished(from presenter: UIViewController) -> Bool {
        guard let sheet = presenter.presentedViewController else { return false }
        return sheet.viewIfLoaded?.window != nil && !sheet.isBeingPresented && !sheet.isBeingDismissed
            && sheet.transitionCoordinator == nil && presenter.transitionCoordinator == nil
    }

    @Test func readsCompositionAndMarkdownFromThePinnedAsk() async throws {
        let body = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let client = HireDecisionTestClient(body)
        let model = AskListViewModel(client: client)
        let ask = try #require(await model.loadDetail(requestID: "ask-persona-sample"))
        let proposal = try #require(model.hireDecision(for: ask))
        #expect(proposal.placement?.projectId == "project-reef")
        #expect(proposal.harness == "opencode2")
        #expect(proposal.startFolder == "/work/hire-persona/project")
        #expect(proposal.personaDigest == "a607733f30395812db8c33caf938224a39662602981192ee434fd3c33fa4fa0f")
        #expect(proposal.persona?.compose?.title == "Issue Triage")
        #expect(proposal.configuration == [.init(kind: "capability", id: "code.read/v1", checked: false)])
        let file = try #require(OpenAskAttachment.files(in: ask.attachments ?? []).first)
        let reply = try HireDecisionFixture.reply("read-persona-markdown", folder: "hire-persona-v1", operation: .askAttachmentContent)
        let payload = try await HireDecisionTestClient(body, file: reply).askAttachmentContent(requestID: ask.requestID, ref: file.ref)
        #expect(payload.title == "persona-triage.md")
        #expect(payload.data.flatMap { String(data: $0, encoding: .utf8) } == proposal.persona?.compose?.prompt)
        let page = AskDetailView(model: model, ask: ask)
        page.loadViewIfNeeded()
        #expect(page.view.words.contains("Triage new GitHub issues for this project."))
        #expect(page.view.words.contains("New issues wait days for a first reply."))
        #expect(page.view.words.contains("Code reading: off"))
        #expect(!page.view.words.contains { $0.contains("private-marker") || $0.contains("Purpose:") || $0.contains("project-reef") })
        #expect(page.view.button("persona-triage.md") != nil)
        #expect(page.view.button("Change first…") == nil)
        page.changeHireProposal = { _, _ in }
        #expect(page.view.button("Change first…") != nil)
    }

    @Test func approveAndDeclineSendTheSampledFieldsAndTheReviewedRevision() async throws {
        let open = try HireDecisionFixture.pending("ask-list-open-proposals")
        let closed = try HireDecisionFixture.body("ask-answered-hire-started")
        let approval = HireDecisionTestClient(open, updated: closed)
        let approvalModel = AskListViewModel(client: approval)
        let ask = try #require(await approvalModel.loadDetail(requestID: "ask-hire-started"))
        let result = try #require(await approvalModel.submitHireDecision("Approve", ask: ask, reply: "not sent"))
        #expect(await approval.params == ["requestID": "ask-hire-started", "answer": "Approve"])
        #expect(await approval.revision == (ask.revision ?? 1))
        let hire = try #require(approvalModel.hireDecision(for: result))
        #expect(hire.resultAgentId == "agent_00000017")
        #expect(HireDecisionOutcome(ask: result, proposal: hire, refusal: nil) == .hired)

        let declineBody = try HireDecisionFixture.reply("ask-decline-with-reply", operation: .askPersistAnswer)
        let declined = try HireDecisionFixture.extract("request", from: declineBody)
        let requestID = "ask-hire-declined-with-reply"
        let declineOpen = try HireDecisionFixture.rewrite(open) { $0["requestID"] = requestID }
        let decline = HireDecisionTestClient(declineOpen, updated: declined, answer: declineBody)
        let declineModel = AskListViewModel(client: decline)
        let toDecline = try #require(await declineModel.loadDetail(requestID: requestID))
        #expect(await declineModel.submitHireDecision("Decline", ask: toDecline, reply: String(repeating: "a", count: 2_001)) == nil)
        #expect(await decline.params.isEmpty)
        let settled = try #require(await declineModel.submitHireDecision("Decline", ask: toDecline,
            reply: "  Not yet: wait until the workspace head has settled in.  "))
        #expect(await decline.params == ["requestID": requestID, "answer": "Decline",
            "reply": "Not yet: wait until the workspace head has settled in."])
        #expect(await decline.revision == (toDecline.revision ?? 1))
        let decision = try #require(declineModel.hireDecision(for: settled))
        #expect(decision.reply == "Not yet: wait until the workspace head has settled in.")
        #expect(HireDecisionOutcome(ask: settled, proposal: decision, refusal: nil) == .declined)
    }

    /// The computer names each change from its next version on. One without a
    /// name shows its id, which says enough to decide.
    @Test(arguments: [
        (#"{"kind":"capability","id":"web.search/v1","checked":true,"title":"Web search","delivery":"pinned"}"#, "Web search: Pinned"),
        (#"{"kind":"capability","id":"code.read/v1","checked":false,"title":"Reading code"}"#, "Reading code: off"),
        (#"{"kind":"capability","id":"web.search/v1","checked":true}"#, "web.search/v1: on"),
        (#"{"kind":"skill","id":"plain-language","delivery":"search"}"#, "plain-language: Search"),
        (#"{"kind":"flow","id":"tidy","checked":false,"delivery":"direct"}"#, "tidy: off"),
        (#"{"kind":"flow","id":"tidy","checked":true,"title":"Ti\u202edy"}"#, "tidy: on"),
    ])
    func aChangeIsShownByItsNameOrItsID(_ sent: String, words: String) throws {
        let change = try #require(HireDecision.Change.read(JSONDecoder().decode(FedJSONValue.self, from: Data(sent.utf8))))
        #expect(change.words == words)
    }

    @Test(arguments: [
        #"{"kind":"capability","id":"web.search/v1","checked":true,"settings":{}}"#, #"{"kind":"capability","id":"web.search/v1"}"#,
        #"{"kind":"capability","id":"web.search/v1","checked":"yes","delivery":"pinned"}"#,
        #"{"kind":"capability","id":"web.search/v1","checked":true,"delivery":"loud"}"#,
        #"{"kind":"capability","id":"web\u202e.search/v1","checked":true,"title":"Web search"}"#, #"{"kind":"capability","checked":true}"#,
    ])
    func aChangeThatCantBeShownWholeHasNoWords(_ sent: String) throws {
        let change = try #require(HireDecision.Change.read(JSONDecoder().decode(FedJSONValue.self, from: Data(sent.utf8))))
        #expect(change.words == nil)
    }

    @Test func aProposalWhoseChangesAreAllShownCanBeApproved() async throws {
        let pinned = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let body = try HireDecisionFixture.rewrite(pinned) {
            var decision = $0["hireDecision"] as? [String: Any]
            var changes = decision?["configuration"] as? [Any] ?? []
            changes.append(["kind": "capability", "id": "web.search/v1", "checked": true, "title": "Web search"])
            changes.append(["kind": "flow", "id": "tidy-the-board", "checked": false])
            decision?["configuration"] = changes
            $0["hireDecision"] = decision
        }
        let model = AskListViewModel(client: HireDecisionTestClient(body))
        let ask = try #require(await model.loadDetail(requestID: "ask-persona-sample"))
        let page = AskDetailView(model: model, ask: ask, computerNames: ["Studio"])
        page.loadViewIfNeeded()
        let words = page.view.words
        #expect(words.contains { $0.contains("Web search: on") } && words.contains { $0.contains("tidy-the-board: off") })
        #expect(page.view.button("Hire persona-hire") != nil)
    }

    @Test(arguments: [1, 2])
    func unnamedConfigurationChangesAllowDeclineButNotApprovalOrEditing(_ unnamed: Int) async throws {
        let pinned = try HireDecisionFixture.pending("phone-pending-compose", folder: "hire-persona-v1")
        let body = try HireDecisionFixture.rewrite(pinned) {
            var decision = $0["hireDecision"] as? [String: Any]
            var changes = decision?["configuration"] as? [Any] ?? []
            changes.append(["kind": "future_change", "id": "opaque-0", "checked": true])
            if unnamed == 2 { changes.append(-1) }
            decision?["configuration"] = changes
            $0["hireDecision"] = decision
        }
        let client = HireDecisionTestClient(body)
        let model = AskListViewModel(client: client)
        let ask = try #require(await model.loadDetail(requestID: "ask-persona-sample"))
        let page = AskDetailView(model: model, ask: ask, computerNames: ["Studio"])
        page.changeHireProposal = { _, _ in Issue.record("An undisplayed change cannot be edited on the page.") }
        page.loadViewIfNeeded()
        #expect(page.view.words.contains("Code reading: off"))
        #expect(page.view.words.contains(unnamed == 1 ? "1 more change this phone can't show yet." : "2 more changes this phone can't show yet."))
        #expect(page.view.words.contains("You can’t approve a hire until you can review every change."))
        #expect(!page.view.words.contains { $0.hasPrefix("Answer this on ") })
        #expect(!page.view.words.contains { $0.contains("future_change") || $0.contains("opaque-") })
        #expect(page.view.button("Hire persona-hire") == nil)
        #expect(page.view.button("Change first…") == nil)
        #expect(page.view.button("Decline…") != nil)
        #expect(await model.submitHireDecision("Approve", ask: ask) == nil)
        #expect(await client.params.isEmpty)
    }

    /// The standard persona became a package of the catalog, and a proposal names it in either way.
    @Test(arguments: [#""swe-head""#, #""@cortexkit/persona-swe-head""#, #"{"package":"@cortexkit/persona-swe-head"}"#])
    func theStandardPersonaReadsTheSameUnderBothNames(_ persona: String) async throws {
        let value = try JSONSerialization.jsonObject(with: Data(persona.utf8), options: .fragmentsAllowed)
        let body = try HireDecisionFixture.rewrite(HireDecisionFixture.pending("ask-list-open-proposals")) {
            var decision = $0["hireDecision"] as? [String: Any]
            decision?["persona"] = value
            $0["hireDecision"] = decision
        }
        let model = AskListViewModel(client: HireDecisionTestClient(body))
        let ask = try #require(await model.loadDetail(requestID: "ask-hire-started"))
        let page = AskDetailView(model: model, ask: ask)
        page.loadViewIfNeeded()
        let words = page.view.words
        let start = try #require(words.firstIndex(of: "Persona"))
        #expect(Array(words.dropFirst(start).prefix(3)) == ["Persona", "Fonso", "Built in."])
        #expect(page.view.button("Hire proposed-alfonso") != nil)
    }

    @Test func showsThePinnedStartFolderAfterPlacementWithoutChangingIt() async throws {
        let body = try HireDecisionFixture.pending("ask-list-open-proposals")
        let model = AskListViewModel(client: HireDecisionTestClient(body))
        let ask = try #require(await model.loadDetail(requestID: "ask-hire-started"))
        let page = AskDetailView(model: model, ask: ask)
        page.hireProposalPlace = .init(project: "reef", supervisor: "MC")
        page.changeHireProposal = { _, _ in }
        page.loadViewIfNeeded()
        let labels = page.view.words
        #expect(!labels.contains("Computer"), "No paired name was supplied for this proposal.")
        let location = try #require(labels.firstIndex(of: "In"))
        #expect(Array(labels.dropFirst(location).prefix(6)) == ["In", "reef", "Reports to MC", "Starts in",
            "/work/hire-app/project", "In charge of"])
        #expect(page.view.button("Hire proposed-alfonso") != nil)
        #expect(page.view.button("Change first…") != nil)
    }

    @Test(arguments: ["relative", "control", "wrong type", "negative"])
    func anUnreadableStartFolderBlocksApproveButDoesNotDropTheAsk(_ form: String) async throws {
        let pinned = try HireDecisionFixture.pending("ask-list-open-proposals")
        let body = try HireDecisionFixture.rewrite(pinned) {
            var decision = $0["hireDecision"] as? [String: Any]
            switch form {
            case "relative": decision?["start_folder"] = "elsewhere"
            case "control": decision?["start_folder"] = "/one\n/two"
            case "negative": decision?["start_folder"] = -1
            default: decision?["start_folder"] = ["not": "a path"]
            }
            $0["hireDecision"] = decision
        }
        let client = HireDecisionTestClient(body)
        let model = AskListViewModel(client: client)
        let ask = try #require(await model.loadDetail(requestID: "ask-hire-started"))
        let page = AskDetailView(model: model, ask: ask)
        page.changeHireProposal = { _, _ in Issue.record("An unreadable start folder cannot be edited on the page.") }
        page.loadViewIfNeeded()
        #expect(page.view.words.contains("1 more change this phone can't show yet."))
        #expect(page.view.words.contains("You can’t approve a hire until you can review every change."))
        #expect(!page.view.words.contains { $0.hasPrefix("Answer this on ") })
        #expect(!page.view.words.contains("Starts in"))
        #expect(page.view.button("Hire proposed-alfonso") == nil)
        #expect(page.view.button("Change first…") == nil)
        #expect(page.view.button("Decline…") != nil)
        #expect(await model.submitHireDecision("Approve", ask: ask) == nil)
        #expect(await client.params.isEmpty)
    }

    @Test func settledSampleKeepsTheCreatedAgentAndDrawsAppCopy() async throws {
        let body = try HireDecisionFixture.body("ask-answered-hire-partial")
        let model = AskListViewModel(client: HireDecisionTestClient(body))
        let ask = try #require(await model.loadDetail(requestID: "ask-hire-partial"))
        let proposal = try #require(model.hireDecision(for: ask))
        #expect(HireDecisionOutcome(ask: ask, proposal: proposal, refusal: nil)
            == .hireStopped(code: "runner_unsupported", resultAgentId: "agent_00000018"))
        let page = AskDetailView(model: model, ask: ask)
        page.hireFailureSentence = { code in code == "runner_unsupported" ? "This runner can't start the new chat." : "Unexpected code" }
        page.loadViewIfNeeded()
        #expect(page.view.words.contains("The hire stopped: This runner can't start the new chat."))
        #expect(page.view.words.contains("partial-alfonso exists, with no chat yet."))
        #expect(!page.view.words.contains { $0.contains("runner_unsupported") || $0.contains("agent_00000018") })
        #expect(page.view.button("Hire partial-alfonso") == nil)
    }

    @Test func unknownAndCatalogProposalsDoNotGainAnApproveButton() async throws {
        let body = try HireDecisionFixture.pending("catalog-card-with-picks", folder: "hire-persona-v1")
        let client = HireDecisionTestClient(body)
        let model = AskListViewModel(client: client)
        let ask = try #require(await model.loadDetail(requestID: "ask-catalog-hire-sample"))
        let page = AskDetailView(model: model, ask: ask)
        page.changeHireProposal = { _, _ in Issue.record("Catalog installs cannot be edited on the page.") }
        page.loadViewIfNeeded()
        #expect(page.view.words.contains("This persona asks you to choose options when it's installed. Install it from the Catalog first, then hire it."))
        #expect(page.view.button("Decline…") != nil)
        #expect(page.view.button("Hire catalog-hire") == nil)
        #expect(page.view.button("Change first…") == nil)
        #expect(await model.submitHireDecision("Approve", ask: ask) == nil)
        #expect(await client.params.isEmpty)

        let unknown = try HireDecisionFixture.rewrite(body) {
            var decision = $0["hireDecision"] as? [String: Any]
            decision?["action"] = "future_action"
            $0["hireDecision"] = decision
        }
        let unknownModel = AskListViewModel(client: HireDecisionTestClient(unknown))
        let unknownAsk = try #require(await unknownModel.loadDetail(requestID: "ask-catalog-hire-sample"))
        #expect(unknownModel.hireDecision(for: unknownAsk)?.action == "future_action")
        let unknownPage = AskDetailView(model: unknownModel, ask: unknownAsk)
        unknownPage.loadViewIfNeeded()
        #expect(unknownPage.view.words == ["Ask unavailable"])
    }

    @Test func retireReadsInjectedFactsAndRequiresTheThreeSecondGesture() async throws {
        let open = try HireDecisionFixture.pending("ask-list-open-proposals", index: 1)
        let client = HireDecisionTestClient(open)
        let model = AskListViewModel(client: client)
        let ask = try #require(await model.loadDetail(requestID: "ask-retire"))
        let page = AskDetailView(model: model, ask: ask)
        page.loadViewIfNeeded()
        #expect(page.view.words.contains("hiree"))
        #expect(!page.view.words.contains("In charge of"))
        #expect(!page.view.words.contains("In"))
        page.retireProposalFacts = .init(purpose: "Issue triage", place: "reef", supervisor: "MC")
        #expect(page.view.words.contains("Issue triage"))
        #expect(page.view.words.contains("reef"))
        #expect(page.view.words.contains("Reports to MC"))
        let hold = try #require(page.view.descendants.compactMap { $0 as? HireDecisionHold }.first)
        let recognizer = try #require(hold.gestureRecognizers?.first as? ComposerStopHoldRecognizer)
        #expect(recognizer.minimumPressDuration == HoldToConfirm.duration)
        try #require(page.view.button("Hold to retire hiree")).sendActions(for: .touchUpInside)
        #expect(await client.params.isEmpty)
    }

    @Test func refusalUsesNamedReportsWhenAvailableAndNeverTheServerSentence() async throws {
        let open = try HireDecisionFixture.pending("ask-list-open-proposals", index: 1)
        let error = try HireDecisionFixture.json(["ok": false, "code": "has_reports", "message": "Never show this sentence", "detail":
            ["reports": [["name": "MC"], ["name": "ALF"]]]])
        let model = AskListViewModel(client: HireDecisionTestClient(open, answer: error))
        let ask = try #require(await model.loadDetail(requestID: "ask-retire"))
        #expect(await model.submitHireDecision("Approve", ask: ask) == nil)
        let page = AskDetailView(model: model, ask: ask)
        page.loadViewIfNeeded()
        #expect(page.view.words.contains("Other Fonsos still report to hiree: MC, ALF. Have them report to somebody else, or retire them first."))
        #expect(!page.view.words.contains("Never show this sentence"))
        #expect(page.view.button("Close") != nil)
        #expect(page.view.button("Hold to retire hiree") == nil)

        let retired = try HireDecisionFixture.body("ask-answered-retire")
        let retiredModel = AskListViewModel(client: HireDecisionTestClient(retired))
        let done = try #require(await retiredModel.loadDetail(requestID: "ask-retire"))
        let proposal = try #require(retiredModel.hireDecision(for: done))
        #expect(HireDecisionOutcome(ask: done, proposal: proposal, refusal: nil).sentence(name: "hiree", hireFailure: { _ in "" })
            == "hiree is retired.")
        var noNames = done
        noNames.resolution = "has_reports"
        #expect(HireDecisionOutcome(ask: noNames, proposal: proposal, refusal: nil).sentence(name: "hiree", hireFailure: { _ in "" })
            == "Other Fonsos still report to hiree. Have them report to somebody else, or retire them first.")
        let merged = try HireDecisionFixture.body("ask-answered-retire-merged")
        let mergedModel = AskListViewModel(client: HireDecisionTestClient(merged))
        let mergedAsk = try #require(await mergedModel.loadDetail(requestID: "ask-retire-merged"))
        let mergedDecision = try #require(mergedModel.hireDecision(for: mergedAsk))
        #expect(HireDecisionOutcome(ask: mergedAsk, proposal: mergedDecision, refusal: nil)
            .sentence(name: mergedDecision.name, hireFailure: { _ in "" })
            == "start-failed had been merged into another Fonso, so there was nothing to retire.")
    }
}

/// The names that a computer gives to the changes of a proposed Fonso, from its recordings.
struct HireChangeTitleSamplesTests {
    private static let folder = "hire-app-v1"

    private actor Caller: ManagementClient {
        private let reply: Data
        private(set) var params: Data?
        init(_ reply: Data) { self.reply = reply }
        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            self.params = try JSONSerialization.data(withJSONObject: params, options: .sortedKeys)
            return reply
        }
    }

    @Test func theSamplesAreTheRecordedOnes() throws {
        try ServedSampleFolder(name: Self.folder, manifest: "21070513d986dc84ce15d9a33214052e358ff27d30cf4807d76d0dce66f852c8").checkManifest()
    }

    @Test(arguments: [
        ("configuration-titles-pending-phone", ["Code reading: off", "Fixture flow: off", "Workspace review notes: off",
                                                "unknown-plugin:missing-tool/v1: on"]),
        // Filed before the computer kept the names.
        ("configuration-titles-legacy-ask", ["Code reading: off"]),
    ])
    func aProposalsChangesHaveTheComputersNames(_ name: String, words: [String]) async throws {
        let sample = try ServedSampleFolder(name: Self.folder, manifest: "").object("samples", [name])
        var asked = try #require((sample["request"] as? [String: Any])?["params"] as? [String: Any])
        let client = Caller(try HireDecisionFixture.reply(name, folder: Self.folder, operation: .askGet))
        let requestID = try #require(asked["requestID"] as? String)
        let read = try #require(try await client.askWithHireDecision(requestID: requestID))
        #expect(read.decision?.namedChanges == words)
        // Recorded before the phone asked who each question lies with.
        asked["with_recipient"] = true
        #expect(await client.params == (try JSONSerialization.data(withJSONObject: asked, options: .sortedKeys)))
    }

    /// The list and its watch name the same feature, or a card that opens from them would lose the names.
    @Test func theListAsksForThemToo() async throws {
        let client = Caller(Data("[]".utf8))
        _ = try await client.pendingAsks()
        #expect(await client.params == Data(#"{"clientFeatures":["hire-change-titles"]}"#.utf8))
        #expect(AskReadFeatures.params["clientFeatures"] as? [String] == ["hire-change-titles"])
    }
}

enum HireDecisionFixture {
    static func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }

    static func reply(_ key: String, folder: String = "hire-app-v1", operation: FedOperation) throws -> Data {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/\(folder)/samples.json")
        let corpus = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let sample = try #require(corpus[key] as? [String: Any])
        return try FedManagementClient.decodeReply(body: json(try #require(sample["reply"])), method: operation.rawValue)
    }

    static func body(_ key: String) throws -> Data { try reply(key, operation: .askGet) }

    static func extract(_ key: String, from data: Data) throws -> Data {
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try json(try #require(object[key]))
    }

    static func pending(_ key: String, folder: String = "hire-app-v1", index: Int = 0) throws -> Data {
        let result = try reply(key, folder: folder, operation: .askListPendingForUser)
        let rows = try #require(JSONSerialization.jsonObject(with: result) as? [[String: Any]])
        return try json(try #require(rows.indices.contains(index) ? rows[index] : nil))
    }

    static func rewrite(_ data: Data, with transform: (inout [String: Any]) -> Void) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        transform(&object)
        return try json(object)
    }
}

actor HireDecisionTestClient: ManagementClient {
    private let open: Data
    private let updated: Data?
    private let answer: Data?
    private let file: Data?
    private(set) var params: [String: String] = [:]
    private(set) var revision: Int?

    init(_ open: Data, updated: Data? = nil, answer: Data? = nil, file: Data? = nil) {
        self.open = open
        self.updated = updated
        self.answer = answer
        self.file = file
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue: return self.params.isEmpty ? open : updated ?? open
        case FedOperation.askListPendingForUser.rawValue: return Data("[]".utf8)
        case FedOperation.askPersistAnswer.rawValue:
            revision = try #require(params["expectedRevision"] as? Int)
            self.params = params.compactMapValues { $0 as? String }
            #expect(Set(params.keys) == Set(self.params.keys).union(["expectedRevision"]))
            if let answer { return answer }
            let record = try JSONSerialization.jsonObject(with: try #require(updated))
            return try HireDecisionFixture.json(["ok": true, "request": record])
        case FedOperation.askAttachmentContent.rawValue:
            return try #require(file)
        default:
            throw ManagementCallError(message: "Unexpected call: \(method)")
        }
    }
}

private actor ProposalHiringComputer: ManagementClient {
    nonisolated let computerID: String?
    private let body: Data?
    private let fleet: Data
    private let identity: Data
    private let choices: Data
    private var offered: Bool?
    private(set) var hireOfferReads = 0
    private(set) var hireOfferAnswers = 0
    private(set) var inventoryReads = 0
    private(set) var sentHire: Data?

    init(id: String, body: Data? = nil, fleet: Data? = nil, offered: Bool? = true) throws {
        computerID = id
        self.body = body
        self.offered = offered
        let members = try fleet.map { data in
            try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }?["agents"] as? [[String: Any]] ?? []
        identity = FleetTestReplies.half(members.map { row in
            var named = row
            named["displayName"] = row["agentId"] as? String == "agent_00000005" ? "MC" : "Another Fonso"
            return named
        }, method: FedOperation.agentFleetIdentity.rawValue)
        self.fleet = try hiringResult(["result": ["agents": members, "token": "proposal-core", "unchanged": false]], method: .fleetStatus)
        choices = try HireDecisionFixture.reply("persona-choices-before-hire", operation: .agentPersonaChoices)
    }

    func setOffer(_ value: Bool) { offered = value }

    func isOperationAvailable(_ method: String) async -> Bool {
        if method == FedOperation.agentPersonaChoices.rawValue { return true }
        guard method == FedOperation.agentHire.rawValue else { return false }
        hireOfferReads += 1
        while offered == nil {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        hireOfferAnswers += 1
        return offered == true
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .askGet: return body ?? Data("null".utf8)
        case .askListPendingForUser: return Data("[]".utf8)
        case .agentFleetIdentity: return identity
        case .fleetStatus: return fleet
        case .userScopeInventory:
            inventoryReads += 1
            return try hiringResult(["result": ["projects": [["project_id": "project-reef", "name": "Reef"]], "workspaces": []]],
                                    method: .userScopeInventory)
        case .agentPersonaChoices: return choices
        case .routeHeadChoices:
            return Data(#"{"catalog_version":"proposal","runner_module":"opencode2","models":[{"provider":"anthropic","model":"claude-opus-4-7","billing":"subscription"}]}"#.utf8)
        case .displayModelNames:
            return Data(#"{"models":{"anthropic/claude-opus-4-7":{"name":"Claude Opus 4.7","provider":"Anthropic"}}}"#.utf8)
        case .agentHire:
            sentHire = try HireDecisionFixture.json(params)
            return try HireDecisionFixture.reply("hire-exact-replay", operation: .agentHire)
        default: throw ManagementCallError(message: "Unexpected call: \(method)")
        }
    }
}

extension UIView {
    fileprivate var descendants: [UIView] { [self] + subviews.flatMap(\.descendants) }
    fileprivate var words: [String] { descendants.compactMap { ($0 as? UILabel)?.text } }
    fileprivate func button(_ title: String) -> AskPageButton? {
        descendants.compactMap { $0 as? AskPageButton }.first { $0.accessibilityLabel == title }
    }
    fileprivate func hiringControl(_ title: String) -> UIControl? {
        descendants.compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == title }
    }
}
