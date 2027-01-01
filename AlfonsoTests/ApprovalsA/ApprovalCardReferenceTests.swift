import Foundation
import Observation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ApprovalCardReferenceTests {
    private static let fixtures = TestFolders.fixtures
        .appendingPathComponent("uikit-port/approval-cards", isDirectory: true)
    private static let before = UIKitComparison.ReviewArtifacts(area: "approval-cards").folder
        .appendingPathComponent("before", isDirectory: true)

    private enum State: String, CaseIterable {
        case loading, gone, offline
        case generic, genericFacts, genericDeclined, genericExpired, genericWithdrawn
        case genericAwaitingExecution, genericExecuted, genericNotRun, genericUnverified, genericUnreadable
        case danger, package, flow, sealed, sealedUnreadable
        case settings, settingsDeclineOnly, settingsUnverified, settingsExpired
        case sandbox, sandboxForeground, sandboxUnreadable, sandboxExpired
        case secret, secretBatch, secretUnreadable, secretDeclined, secretExpired
        case flowSecrets, flowSecretsUnreadable, flowSecretsDeclined, flowSecretsExpired

        /// The page of these is drawn by what the rules say that all Alfonso apps share (`ApprovalPageView`).
        var isOnTheSharedPage: Bool {
            switch self {
            case .generic, .genericFacts, .genericDeclined, .genericExpired, .genericWithdrawn, .genericAwaitingExecution, .genericExecuted,
                 .genericNotRun, .genericUnverified, .genericUnreadable, .danger, .package, .flow, .sealed, .sealedUnreadable, .sandbox,
                 .sandboxForeground, .sandboxUnreadable, .sandboxExpired: true
            default: false
            }
        }
    }

    /// The rules answer from another task, so a page that they draw is there a moment after its screen.
    /// What stands beside the answer changes while the phone reads its keys and the request, each at a time of its own.
    private func waitForWords(of name: String, in window: UIWindow) async {
        let recorded = (try? UIKitComparison.readAccessibility(from: Self.fixtures, named: name))?.compactMap(\.label)
            .filter { $0.wholeMatch(of: Self.minutesLeft) == nil } ?? []
        // Once a page didn't get its words, the next ones most likely lack the same ones. A whole minute for each of them would
        // look like a test that is stuck, and nobody would read which words are missing.
        let came = await WatchTestSupport.eventually(seconds: Self.wordsWereMissing ? 5 : 60) {
            let shown = Set(UIKitComparison.accessibility(in: window).compactMap(\.label))
            return recorded.allSatisfy(shown.contains)
        }
        if !came { Self.wordsWereMissing = true }
    }

    private static var wordsWereMissing = false

    /// The minutes go by while a slow machine draws, so their number can be another one than in the recording.
    private static var minutesLeft: Regex<Substring> { /Expires in \d+ min/ }

    private func waitForPage(on screen: ElicitationScreen) async throws {
        guard let page = descendants(of: screen.view, type: ApprovalPageView.self).first else { return }
        try #require(await WatchTestSupport.eventually { descendants(of: page, type: UILabel.self).contains { $0.window != nil } })
        screen.view.window?.layoutIfNeeded()
    }

    @Test func aStructuredApprovalShowsItsServedTargetBelowTheQuestion() async throws {
        let record = try await BasalFlowCardSamples.Card.agentNew.record()
        let target = try #require(record.target)
        try await reviewCard(record) { window in
            try saveReview("rule-3-structured-target", in: window)
            let labels = UIKitComparison.accessibility(in: window)
            let question = try #require(labels.firstIndex { $0.label == record.prompt })
            #expect(labels.dropFirst(question + 1).first?.label == target.label)
        }
    }

    @Test func longAuthorExplanationsFoldOnlyAfterTheAnswer() async throws {
        let short = try await BasalFlowCardSamples.Card.agentNew.record()
        let shortText = try #require(short.explanation?.text)
        try await reviewCard(short) { window in
            let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
            #expect(labels.contains(shortText))
            #expect(!labels.contains("Show all"))
        }

        let sample = BasalFlowCardSamples.Card.maxExplanation
        var wire = try #require(JSONSerialization.jsonObject(with: sample.envelope()) as? [String: Any])
        var legacy = try #require(wire["result"] as? [String: Any])
        for key in ["capabilities", "comparison", "warnings"] { legacy.removeValue(forKey: key) }
        wire["result"] = legacy
        let record = try await sample.record(envelope: JSONSerialization.data(withJSONObject: wire))
        try #require(!record.hasStructuredSections)
        try await reviewCard(record) { window in
            try saveReview("rule-4-long-explanation", in: window)
            let elements = WindowAccessibilityTree.elements(in: window)
            let explanation = try #require(elements.first { $0.accessibilityLabel == BasalFlowCardSamples.explanation })
            let approve = try #require(elements.first { $0.accessibilityLabel?.hasPrefix("Approve") == true })
            #expect(explanation.accessibilityFrame.maxY < approve.accessibilityFrame.minY)
            #expect(!elements.contains { $0.accessibilityLabel == "Show all" })
        }

        legacy["state"] = "answered"
        legacy["answeredChoiceId"] = try #require(record.soleOrdinaryOption(effect: .decline)).id
        wire["result"] = legacy
        let settled = try await sample.record(envelope: JSONSerialization.data(withJSONObject: wire))
        try await reviewCard(settled) { window in
            let expand = try #require(descendants(of: window, type: AskPageButton.self).first { $0.accessibilityLabel == "Show all" })
            @MainActor func isCut() -> Bool { UIKitComparison.truncations(in: window).contains { $0.text == BasalFlowCardSamples.explanation } }
            #expect(isCut())
            UIView.performWithoutAnimation { #expect(expand.accessibilityActivate()) }
            window.layoutIfNeeded()
            #expect(expand.accessibilityLabel == "Show less")
            #expect(UIKitComparison.visibleTexts(in: window).contains(BasalFlowCardSamples.explanation))
            #expect(!isCut())
        }
    }

    @Test func bellApprovalsUseTheCardHeadlineAskerAndTimeLeft() async throws {
        let noDeadline = try await phoneRecord("consent-no-expiry-v1/no-deadline-phone-get-reply.json", id: "el_1")
        let stakes = try await phoneRecord("consent-phone-v1/browser-get-pending.json", id: "el_3")
        let long = try await phoneRecord("flow-decision-phone-v1/decision-reenable-phone-get.json", id: "el_2")
        let now = Date(timeIntervalSince1970: 11)
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "approval-rules.\(UUID())")))
        model.tab = .approvals
        model.approvals = AgentPagePresentation.attentionApprovals(consents: [noDeadline, stakes, long], unreadable: [],
                                                                   directory: Self.directory(knowing: [noDeadline, stakes, long]))
        let bell = AttentionListController(model: model, clock: .init(now: { now }, sleep: { try await Task.sleep(for: $0) }),
                                           open: { _ in }, openAgent: { _ in })
        try await reviewWindow(bell) { window in
            try saveReview("rule-10-bell-approvals", in: window)
            let notes = descendants(of: window, type: NeedsYouNoteView.self)
            let labels = notes.compactMap(\.accessibilityLabel)
            #expect(labels.contains("Approval needed, Allow interaction with this app?, Hard to undo"))
            #expect(labels.contains("ALF asks, Allow reading this documentation page?, Hard to undo, Expires in 1 min"))
            let flowLine = "basal disabled host-flow at 2026-05-01 00:00 UTC: it reached its limit of 1 call per 60-second window in 1 window in a row."
            #expect(labels.contains("Automations asks, \(flowLine), Expires in 24 h"))
            let headline = notes.flatMap { descendants(of: $0, type: BellProseLabel.self) }
                .first { $0.attributedText?.string == flowLine }
            #expect(headline?.numberOfLines == 2)
        }
    }

    /// A phone that knows the Fonsos of these cards by the names that the cards give them.
    private static func directory(knowing records: [ElicitationRecord]) -> AgentCreatureDirectory {
        let samples = SecretUseSamples.directory()
        let names = records.compactMap { record in
            (record.subject.headAgentID ?? record.subject.agentID).map { ($0, record.subject.label) }
        }
        guard names.contains(where: { samples.entry(agentID: $0.0) == nil }) else { return samples }
        return ChoicePhone.directory(Dictionary(names) { first, _ in first })
    }

    private func phoneRecord(_ file: String, id: String) async throws -> ElicitationRecord {
        let bytes = try Data(contentsOf: Self.fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(file))
        return try #require(try await FlowCardStructureReplayClient(bytes).elicitation(id: id))
    }

    private func reviewCard(_ record: ElicitationRecord, body: (UIWindow) throws -> Void) async throws {
        let now = Date(timeIntervalSince1970: Double(record.createdAtMs ?? 0) / 1_000 + 1)
        let wire = try #require(record.served?.json)
        let client = ScriptedConsentClient()
        await client.setGet(wire)
        let store = ElicitationStore(clients: [client], now: { now })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        // The list has no card that was answered already.
        _ = await store.loadRecord(id: record.id)
        let card = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { now }, sceneState: .foregroundInactive)
        try await reviewWindow(card) { window in
            try await waitForPage(on: card)
            try body(window)
        }
    }

    private func reviewWindow(_ controller: UIViewController, body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(controller, in: window)
        try await body(window)
    }

    private func saveReview(_ name: String, in window: UIWindow) throws {
        guard let folder = try TestRenders.folder("approval-rules") else { return }
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
    }

    @Test func approvalCardAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry), "Unexpected reference geometry: \(geometry)")
        for style in [UIUserInterfaceStyle.light, .dark] {
            // The shared page has been recorded on the iPhone only.
            for state in State.allCases where geometry == "402x874" || !state.isOnTheSharedPage {
                let name = "approval-\(state.rawValue)-\(geometry)-\(style == .light ? "light" : "dark")"
                try await capture(state, named: name, in: scene, style: style)
            }
            for state in [State.offline, .sealed, .settings, .secretBatch, .flowSecrets] where geometry == "402x874" || !state.isOnTheSharedPage {
                let name = "approval-\(state.rawValue)-\(geometry)-\(style == .light ? "light" : "dark")-axl"
                try await capture(state, named: name, in: scene, style: style, category: .accessibilityExtraLarge)
            }
        }
    }

    private func capture(_ state: State, named name: String, in scene: UIWindowScene, style: UIUserInterfaceStyle,
                         category: UIContentSizeCategory? = nil) async throws {
        let (record, store, clock) = try await fixture(state)
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"],
            directory: Self.directory(knowing: [record]), clock: { clock }, factsExpanded: state == .genericFacts || state == .sealed)
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.setNavigationBarHidden(true, animated: false)
        navigation.pushViewController(screen, animated: false)
        try await AppearanceProbe.withWindow(in: scene, style: style, category: category, make: { navigation }) { window, _ in
            if state == .gone || state == .offline {
                // The first read replaces the loading view with the reported problem.
                try #require(await WatchTestSupport.eventually { screen.screenReconfigurations > 1 })
            }
            try await waitForPage(on: screen)
            if [.secret, .secretBatch, .flowSecrets].contains(state) {
                // The page checks a secret's request with its computer first. What it shows until then depends on how fast that goes.
                try #require(await WatchTestSupport.eventually {
                    !UIKitComparison.accessibility(in: window).contains { $0.label == "In progress" }
                }, "\(name) never finished checking")
            }
            await waitForWords(of: name, in: window)
            let capture = try UIKitComparison.capture(window)
            try #require(capture.accessibility.contains { $0.label == "Close" }, "\(name) was not laid out with application accessibility enabled")
            let folder = Self.before.deletingLastPathComponent()
            let after = UIKitComparison.ReviewArtifacts(folder: folder.appendingPathComponent("after", isDirectory: true))
            if FileManager.default.fileExists(atPath: Self.before.path) {
                try after.writeReferencePNG(capture.png, named: name)
                try capture.writeAccessibility(to: after.folder, named: name)
            }
            assertVisibleControlsHit(in: screen.view, window: window, name: name)
            let review = UIKitComparison.ReviewArtifacts(folder: folder.appendingPathComponent("diff", isDirectory: true), referencePNGFolder: Self.before)
            // The minutes go by while a slow machine draws, so their number can be another one than in the recording.
            let differences = try UIKitComparison.compare(window, referenceIn: Self.fixtures, named: name, review: review, capture: capture)
                .filter { $0.wholeMatch(of: /Element \d+ \(Expires in \d+ min\): label/) == nil }
            #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
        }
    }

    private func assertVisibleControlsHit(in view: UIView, window: UIWindow, name: String) {
        for control in descendants(of: view, type: UIControl.self) where control.isEnabled && !control.isHidden && control.alpha > 0.01 {
            let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            var ancestor: UIView? = control.superview
            var visible = window.bounds.contains(center)
            while let parent = ancestor, visible {
                if parent.isHidden || parent.alpha <= 0.01 || (parent.clipsToBounds && !parent.bounds.contains(parent.convert(center, from: window))) {
                    visible = false
                }
                ancestor = parent.superview
            }
            if visible {
                let hit = window.hitTest(center, with: nil)
                #expect(hit === control || hit?.isDescendant(of: control) == true, "\(name): \(control.accessibilityLabel ?? "control") misses its center")
            }
        }
    }

    private func descendants<T: UIView>(of view: UIView, type: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(of: $0, type: type) }
    }

    @Test func unchangedReadAndClockDoNotReconfigureThePage() async throws {
        let (record, store, clock) = try await fixture(.secret)
        let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { clock })
        let (window, previous) = try approvalWindow()
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        try await waitForPage(on: page)
        let card = try #require(descendants(of: page.view, type: ApprovalPageView.self).first)
        let buttons = descendants(of: card, type: AskPageButton.self)
        try #require(!buttons.isEmpty)
        let count = page.screenReconfigurations
        // A subscript write invalidates observers synchronously, even if UIKit
        // doesn't get its turn to rebuild the card until after this test ends.
        withObservationTracking {
            _ = store.canAnswer(record)
        } onChange: { Issue.record("An identical read invalidated the approval buttons") }
        withObservationTracking {
            _ = store.pending
        } onChange: { Issue.record("An identical read invalidated the bell list") }
        guard case let .found(fresh) = await store.openRecord(id: record.id) else {
            Issue.record("The original request was not returned")
            return
        }
        #expect(fresh == record)
        page.refreshContent()
        #expect(page.screenReconfigurations == count)
        #expect(descendants(of: card, type: AskPageButton.self).map(ObjectIdentifier.init) == buttons.map(ObjectIdentifier.init))
    }

    @Test func disappearanceWipesTypedInputWhileStillAttached() async throws {
        let (record, store, clock) = try await fixture(.sealed)
        let entry = SealedTextEntry()
        let page = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], clock: { clock }, sealedText: entry)
        let (window, previous) = try approvalWindow()
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        try #require(await WatchTestSupport.eventually { descendants(of: page.view, type: SealedTextSecureField.self).first != nil })
        let field = try #require(descendants(of: page.view, type: SealedTextSecureField.self).first)
        field.text = "example"
        field.sendActions(for: .editingChanged)
        try #require(entry.text == "example")
        page.beginAppearanceTransition(false, animated: false)
        page.endAppearanceTransition()
        try #require(page.view.window === window)
        #expect(entry.text.isEmpty && field.text == "")
    }

    private func approvalWindow() throws -> (UIWindow, UIWindow?) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        return (UIWindow(windowScene: scene), scene.keyWindow)
    }

    @Test func aShownCardRelaysOutForLargerText() async throws {
        let (record, store, clock) = try await fixture(.secretBatch)
        let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { clock })
        let (window, previous) = try approvalWindow()
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        try await waitForPage(on: page)
        let card = try #require(descendants(of: page.view, type: ApprovalPageView.self).first)
        let words = try #require(store.desk.showing.words?.signed?.question.title)
        let heading = ApprovalText(now: store.desk.now()).plain(words)
        func title() -> UILabel? {
            descendants(of: card, type: UILabel.self).first { $0.text == heading }
        }
        let initial = try #require(title()).font.pointSize
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        #expect(await WatchTestSupport.eventually { (title()?.font.pointSize ?? 0) > initial })
        #expect(descendants(of: page.view, type: ApprovalPageView.self).first === card)
    }

    @Test func longApprovalListsReachTheBottomAndTheirActionsTakeTaps() async throws {
        for state in [State.genericFacts, .settingsDeclineOnly, .secretBatch, .flowSecrets] {
            let (record, store, clock) = try await fixture(state)
            let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { clock }, factsExpanded: true)
            let (window, previous) = try approvalWindow()
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(page, in: window)
            try await waitForPage(on: page)
            let body = try #require(descendants(of: page.view, type: ApprovalPageView.self).first)
            #expect(abs(body.convert(body.bounds, to: window).maxY - window.bounds.maxY) <= 1)
            #expect(body.contentInset.bottom == page.view.safeAreaInsets.bottom)
            let offset = max(0, body.contentSize.height + body.contentInset.bottom - body.bounds.height)
            body.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            body.layoutIfNeeded()
            assertVisibleControlsHit(in: page.view, window: window, name: state.rawValue)
            if state == .settingsDeclineOnly, window.bounds.width == 402, FileManager.default.fileExists(atPath: Self.before.path) {
                let review = UIKitComparison.ReviewArtifacts(folder: Self.before.deletingLastPathComponent().appendingPathComponent("security-review"))
                try review.writeReferencePNG(try UIKitComparison.capture(window).png, named: "scrolled-program-settings")
            }
            let header = try #require(descendants(of: body, type: AskPageCard.self).first)
            #expect(header.layer.cornerRadius == 22)
            #expect(header.layer.borderWidth == 0.75)
            #expect(header.layer.shadowOpacity > 0)
        }
    }

    private func fixture(_ state: State) async throws -> (ElicitationRecord, ElicitationStore, Date) {
        var wire: [String: Any]
        switch state {
        case .sandbox, .sandboxUnreadable, .sandboxExpired:
            wire = try SandboxEscapeSamples.pending()
            if state == .sandboxUnreadable {
                var request = try #require(wire["sandboxEscape"] as? [String: Any])
                request["command"] = "echo 'Mark\u{200B}down'"
                wire["sandboxEscape"] = request
            }
        case .sandboxForeground:
            wire = try SandboxEscapeSamples.pending(in: "development", name: "desktop-get")
        case .settings, .settingsExpired:
            wire = try ConfigConsentSamples.typedCard()
        case .settingsDeclineOnly:
            wire = try ConfigConsentSamples.phoneCard("change-all-sections")
        case .settingsUnverified:
            wire = try ConfigConsentSamples.filingCard("plain-change")
        case .secret, .secretUnreadable, .secretExpired:
            wire = try SecretUseSamples.singleObject()
            if state == .secretUnreadable { wire["secretUse"] = ["unreadable": true] }
        case .secretBatch, .secretDeclined:
            let data = try FedManagementClient.decodeReply(body: SecretUseSamples.bytes("batch-phone-get.json"),
                method: FedOperation.consentGet.rawValue)
            wire = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        case .flowSecrets, .flowSecretsUnreadable, .flowSecretsDeclined, .flowSecretsExpired:
            wire = try ConsentCardExplanationSamples.flowSecretsCard()
            if state == .flowSecretsUnreadable {
                var body = try #require(wire["flowInstall"] as? [String: Any])
                body["flow_identity"] = ["version": 8]
                wire["flowInstall"] = body
            }
        case .package:
            wire = try ConsentCardExplanationSamples.record("package")
        case .flow:
            wire = try ConsentCardExplanationSamples.record()
        case .sealed, .sealedUnreadable:
            wire = try SealedTextSamples.card(live: true)
            wire["createdAtMs"] = 1_800_000_000_000 as Int64
            wire["expiresAtMs"] = 1_800_000_600_000 as Int64
            if state == .sealedUnreadable { wire["inputs"] = [["kind": "unknown"]] }
        default:
            let canned = ElicitationFixtureClient()
            let id = state == .danger ? ElicitationFixtureClient.appControlID : ElicitationFixtureClient.githubLoginID
            let data = try await canned.call(method: FedOperation.consentGet.rawValue,
                params: [ElicitationWireKeys.paramElicitationID: id])
            wire = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            wire["createdAtMs"] = 1_800_000_000_000 as Int64
            wire["expiresAtMs"] = 1_800_000_600_000 as Int64
            // Two minutes: "1 min" would stand there only for the first seconds, and a slow machine needs longer for the first page.
            wire["blockUntilMs"] = 1_800_000_120_000 as Int64
        }
        if [.settings, .settingsDeclineOnly, .settingsUnverified].contains(state) {
            // The page gets the fixture's clock, which stands at the filing time.
            let filed = (wire["createdAtMs"] as? NSNumber)?.int64Value ?? 1_800_000_000_000
            wire["expiresAtMs"] = filed + 595_000
        }
        switch state {
        case .genericExpired, .settingsExpired, .sandboxExpired, .secretExpired, .flowSecretsExpired:
            wire["state"] = "expired"
        case .genericWithdrawn:
            wire["state"] = "withdrawn"
        case .genericDeclined, .secretDeclined, .flowSecretsDeclined:
            wire["state"] = "answered"
            wire["answeredChoiceId"] = state == .genericDeclined ? "deny" : "decline"
        case .genericExecuted, .genericNotRun, .genericAwaitingExecution:
            wire["state"] = "answered"
            wire["answeredChoiceId"] = "transfer:chrome"
            if state == .genericExecuted { wire["execution"] = "executed" }
            // The computer says how long a report can still come. Without it the card says only what was answered.
            if state == .genericAwaitingExecution { wire["awaitsExecutionUntilMs"] = 1_800_000_600_000 as Int64 }
            if state == .genericNotRun { wire["execution"] = ElicitationWireKeys.executionApprovedNotExecuted }
        case .genericUnverified, .settingsUnverified:
            wire["round"] = 1
            wire["answerSeq"] = 1
            wire["unverified"] = ["code": "signature", "reported_at_ms": 10_000]
        case .genericUnreadable:
            wire["inputs"] = [["kind": "unknown"]]
        default: break
        }
        let record = try ElicitationRecord(wire: wire)
        let clock = Date(timeIntervalSince1970: Double(record.createdAtMs ?? 1_800_000_000_000) / 1_000)
        let client = Client(state: state, wire: try JSONSerialization.data(withJSONObject: wire))
        let store: ElicitationStore
        switch state {
        case .secret, .secretBatch, .secretDeclined, .secretExpired, .secretUnreadable,
             .flowSecrets, .flowSecretsUnreadable, .flowSecretsDeclined, .flowSecretsExpired:
            let session = SecretSessionFixture()
            store = ElicitationStore(clients: [client], now: { clock }, makeSecretSession: { _ in session.session() })
        case .settings, .settingsUnverified, .settingsDeclineOnly:
            // These references show a phone without an approval key. Seeding
            // a different client's registration made the result depend on
            // whether the page had already checked this client's session.
            let (registry, _) = try ConfigConsentKeyTestsHelpers.registry()
            store = ElicitationStore(clients: [client], now: { clock }, configConsent: registry)
        default:
            store = ElicitationStore(clients: [client], now: { clock })
        }
        if ![.loading, .gone, .offline].contains(state) {
            _ = await store.loadRecord(id: record.id)
        }
        return (record, store, clock)
    }

    private struct Client: ManagementClient {
        let state: State
        let wire: Data
        var computerID: String? { ConfigConsentClient.sampleComputer }
        var vaultMemberID: String? { SecretFakeVault.memberID }

        func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.consentGet.rawValue }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            guard method == FedOperation.consentGet.rawValue else { throw ManagementCallError(message: "Not scripted") }
            switch state {
            case .loading:
                try await Task.sleep(for: .seconds(60))
            case .gone:
                throw ManagementCallError(message: "No such card", code: "elicitation_not_found",
                                          moduleSource: FedManagementClient.moduleSource(for: method))
            case .offline:
                throw ManagementCallError(message: "Not reachable")
            default:
                break
            }
            return wire
        }
    }
}

/// The answers on an approval card (each choice, the explanation under it and
/// the line saying what happens without an answer) keep their sizes at the
/// default text size and grow with the reader's text size, wrapping rather
/// than clipping, and every choice stays at least 44 points tall.
@MainActor @Suite(.serialized)
struct ApprovalAnswerTextSizeTests {
    private typealias K = ElicitationWireKeys

    private static let now = Date(timeIntervalSince1970: 1_700_000_001)
    private static let grantLabel = "Allow copying this login"
    private static let grantDetail = "PINE can sign in to github.com with it until you remove it."
    private static let declineLabel = "Don't allow"
    private static let declineDetail = "Nothing is copied."
    private static let dangerLabel = "Allow every saved login"
    private static let dangerDetail = "PINE could copy any login saved in this browser."
    private static let noAnswerLine = "If you don’t answer: “Don't allow”"

    /// The point sizes the answers use at the default text size.
    private static let choiceSize: CGFloat = 16
    private static let noteSize: CGFloat = 12

    @Test func answersKeepTheirSizesAtTheDefaultTextSize() async throws {
        try await withCard(category: .large) { card, window, _ in
            try openDangerZone(in: card, window: window)
            let grant = try label(Self.grantLabel, in: card)
            #expect(grant.font.pointSize == Self.choiceSize)
            #expect(grant.font.fontName == AskPageFonts.option.fontName)
            #expect(try label(Self.declineLabel, in: card).font.pointSize == Self.choiceSize)
            #expect(try label(Self.dangerLabel, in: card).font.pointSize == Self.choiceSize)
            for detail in [Self.grantDetail, Self.declineDetail, Self.dangerDetail, Self.noAnswerLine] {
                #expect(try label(detail, in: card).font.pointSize == Self.noteSize, "\(detail)")
            }
        }
    }

    @Test func answersGrowAtAnAccessibilityTextSize() async throws {
        try await withCard(category: .accessibilityExtraLarge) { card, window, _ in
            try openDangerZone(in: card, window: window)
            let grant = try label(Self.grantLabel, in: card)
            #expect(grant.font.pointSize > Self.choiceSize)
            #expect(grant.font.fontName == AskPageFonts.option.fontName, "the choice keeps its typeface as it grows")
            #expect(try label(Self.declineLabel, in: card).font.pointSize > Self.choiceSize)
            #expect(try label(Self.dangerLabel, in: card).font.pointSize > Self.choiceSize)
            for detail in [Self.grantDetail, Self.declineDetail, Self.dangerDetail, Self.noAnswerLine] {
                #expect(try label(detail, in: card).font.pointSize > Self.noteSize, "\(detail)")
            }
        }
    }

    @Test func answersWrapUnclippedAtTheLargestTextSize() async throws {
        try await withCard(category: .accessibilityExtraExtraExtraLarge) { card, window, _ in
            try openDangerZone(in: card, window: window)
            let column = try #require(card.subviews.compactMap { $0 as? AskPageColumn }.first)
            let measured = column.sizeThatFits(CGSize(width: column.bounds.width, height: .greatestFiniteMagnitude)).height
            #expect(abs(column.bounds.height - measured) <= 1)

            let grant = try label(Self.grantLabel, in: card)
            #expect(grant.font.pointSize > Self.choiceSize)
            #expect(grant.bounds.height > grant.font.lineHeight * 1.5, "a long choice wraps onto more lines")

            let buttons = descendants(of: card, type: AskPageButton.self)
            for text in [Self.grantLabel, Self.declineLabel, Self.dangerLabel] {
                let button = try #require(buttons.first { $0.accessibilityLabel?.hasPrefix(text) == true }, "\(text)")
                #expect(button.bounds.height >= 44, "\(text) is at least 44 points tall")
                #expect(button.bounds.width >= 44, "\(text) is at least 44 points wide")
                let frame = button.convert(button.bounds, to: window)
                for words in descendants(of: button, type: UILabel.self) where !words.isHidden {
                    expectUnclipped(words, within: frame, window: window)
                }
            }
            // The card scrolls, so the line need only sit inside the card's content.
            let content = card.convert(CGRect(x: 0, y: 0, width: card.bounds.width, height: card.contentSize.height), to: window)
            expectUnclipped(try label(Self.noAnswerLine, in: card), within: content, window: window)
        }
    }

    @Test func theArmedHintGrowsAtAnAccessibilityTextSize() async throws {
        for category in [UIContentSizeCategory.large, .accessibilityExtraLarge] {
            try await withCard(category: category) { card, window, phone in
                try openDangerZone(in: card, window: window)
                let grant = try #require(descendants(of: card, type: AskPageButton.self).first {
                    $0.accessibilityLabel?.hasPrefix(Self.dangerLabel) == true
                })
                grant.sendActions(for: .touchUpInside)
                let page = try #require(phone.page), words = try #require(phone.words)
                let armed = try #require(page.options.firstIndex { $0.isArmed })
                let hint = ApprovalText(now: phone.now).plain(try #require(words.options[armed].hint))
                try #require(await WatchTestSupport.eventually {
                    window.layoutIfNeeded()
                    return descendants(of: card, type: UILabel.self).contains { $0.text == hint }
                })
                let size = try label(hint, in: card).font.pointSize
                if category == .large { #expect(size == Self.noteSize) } else { #expect(size > Self.noteSize) }
            }
        }
    }

    /// A label is unclipped when it is as tall as its text at its own width,
    /// draws on every line it needs, and sits inside the given frame.
    private func expectUnclipped(_ label: UILabel, within frame: CGRect, window: UIWindow) {
        let name = label.text ?? ""
        #expect(label.numberOfLines == 0, "\(name) wraps instead of truncating")
        let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        #expect(label.bounds.height >= needed.height - 0.5, "\(name) is cut off at the bottom")
        #expect(label.bounds.width >= needed.width - 0.5, "\(name) is cut off at the side")
        let drawn = label.convert(label.bounds, to: window)
        #expect(frame.insetBy(dx: -0.5, dy: -0.5).contains(drawn), "\(name) draws outside \(frame): \(drawn)")
    }

    private func withCard(category: UIContentSizeCategory,
                           body: (ApprovalPageView, UIWindow, ApprovalPageTestsHelpers.Phone) async throws -> Void) async throws {
        let phone = try ApprovalPageTestsHelpers.Phone(try ConsentFixture.data(Self.record()))
        phone.advance(1_000)
        let card = try #require(phone.view)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(ApprovalCardTestHost(card), in: window)
        try #require(card.traitCollection.preferredContentSizeCategory == category)
        try await body(card, window, phone)
    }

    private static func record() -> [String: Any] {
        ConsentFixture.record(options: [
            [K.optionID: "transfer:chrome", K.optionLabel: grantLabel, K.optionEffect: K.effectGrant,
             K.optionDetail: grantDetail],
            [K.optionID: "deny", K.optionLabel: declineLabel, K.optionEffect: K.effectDecline,
             K.optionDetail: declineDetail],
            [K.optionID: "transfer:all", K.optionLabel: dangerLabel, K.optionEffect: K.effectGrant,
             K.optionDetail: dangerDetail, K.optionGroup: K.groupDanger],
        ])
    }

    /// The danger zone's choices are drawn by the same answer control, folded
    /// away until the reader opens it.
    private func openDangerZone(in card: ApprovalPageView, window: UIWindow) throws {
        let toggle = try #require(descendants(of: card, type: AskPageButton.self).first {
            $0.accessibilityLabel == "Danger zone"
        })
        UIView.performWithoutAnimation { #expect(toggle.accessibilityActivate()) }
        window.layoutIfNeeded()
    }

    private func label(_ text: String, in view: UIView) throws -> UILabel {
        try #require(descendants(of: view, type: UILabel.self).first { $0.text == text && !$0.isHidden }, "\(text)")
    }

    private func descendants<T: UIView>(of view: UIView, type: T.Type) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(of: $0, type: type) }
    }
}
