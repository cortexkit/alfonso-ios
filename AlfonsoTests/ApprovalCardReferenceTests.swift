import Foundation
import Observation
import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct ApprovalCardReferenceTests {
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/approval-cards", isDirectory: true)
    private static let before = UIKitComparison.ReviewArtifacts(area: "approval-cards").folder
        .appendingPathComponent("before", isDirectory: true)

    private enum State: String, CaseIterable {
        case loading, gone, offline
        case generic, genericFacts, genericArmed, genericDeclined, genericExpired, genericWithdrawn
        case genericAwaitingExecution, genericExecuted, genericNotRun, genericUnverified, genericUnreadable
        case danger, package, flow, sealed, sealedUnreadable
        case settings, settingsDeclineOnly, settingsUnverified, settingsExpired
        case repository, repositoryUnreadable, repositoryExpired, repositoryUnconfirmed
        case sandbox, sandboxForeground, sandboxUnreadable, sandboxExpired
        case secret, secretBatch, secretUnreadable, secretDeclined, secretExpired
        case flowSecrets, flowSecretsUnreadable, flowSecretsDeclined, flowSecretsExpired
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

    @Test func longAuthorExplanationsFoldWithoutHidingShortOnes() async throws {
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
            let buttons = descendants(of: window, type: AskPageButton.self)
            let expand = try #require(buttons.first { $0.accessibilityLabel == "Show all" })
            let approve = try #require(buttons.first { $0.accessibilityLabel == "Approve" })
            #expect(expand.convert(expand.bounds, to: window).maxY < approve.convert(approve.bounds, to: window).minY)
            UIView.performWithoutAnimation { #expect(expand.accessibilityActivate()) }
            window.layoutIfNeeded()
            #expect(expand.accessibilityLabel == "Show less")
            #expect(UIKitComparison.visibleTexts(in: window).contains(BasalFlowCardSamples.explanation))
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
            #expect(labels.contains("Automations asks, host-flow was disabled, Expires in 24 h"))
            let headline = notes.flatMap { descendants(of: $0, type: BellProseLabel.self) }
                .first { $0.attributedText?.string == "host-flow was disabled" }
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
        let store = ElicitationStore(clients: [FlowCardStructureReplayClient(Data())], now: { now })
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let card = ElicitationScreen(elicitationID: record.id, store: store, clock: { now }, sceneState: .foregroundInactive)
        try await reviewWindow(card, body: body)
    }

    private func reviewWindow(_ controller: UIViewController, body: (UIWindow) throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = .large
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(controller, in: window)
        try body(window)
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
            for state in State.allCases {
                let name = "approval-\(state.rawValue)-\(geometry)-\(style == .light ? "light" : "dark")"
                try await capture(state, named: name, in: scene, style: style)
            }
            for state in [State.offline, .sealed, .settings, .repository, .secretBatch, .flowSecrets] {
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
            let differences = try UIKitComparison.compare(window, referenceIn: Self.fixtures, named: name, review: review,
                capture: capture, adjustReference: { reference in self.identifierWidths(in: reference, fixture: name) })
            #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
        }
    }

    private func identifierWidths(in recorded: [UIKitComparison.Element], fixture: String) -> [UIKitComparison.Element] {
        let label: String
        let recordedWidth: CGFloat
        let secureWidth: CGFloat
        switch fixture {
        case "approval-settings-402x874-light-axl", "approval-settings-402x874-dark-axl":
            // Exact identifiers no longer hyphenate; the setting wraps by character instead.
            label = "settings.enabled"
            recordedWidth = 282
            secureWidth = 329
        case "approval-settingsDeclineOnly-402x874-light", "approval-settingsDeclineOnly-402x874-dark":
            // Exact identifiers no longer hyphenate; the program code wraps by character instead.
            label = "Example module, from Project setting\nbin/tool: not set → bin/tool --safe"
            recordedWidth = 287
            secureWidth = 336 + 1.0 / 3
        default:
            return recorded
        }
        #expect(recorded.filter { $0.label == label }.count == 1)
        return recorded.map { element in
            guard element.label == label, var frame = element.frame else { return element }
            #expect(abs(frame.width - recordedWidth) <= 1, "Keep the original width in the reference file")
            frame.size.width = secureWidth
            var adjusted = element
            adjusted.frame = frame
            return adjusted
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
        let (record, store, clock) = try await fixture(.generic)
        let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { clock })
        let (window, previous) = try approvalWindow()
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        let card = try #require(descendants(of: page.view, type: ApprovalCardBody.self).first)
        let count = card.viewsReconfigured
        #expect(count > 0)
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
        #expect(fresh == card.record)
        page.refreshContent()
        card.secondDidChange()
        #expect(page.screenReconfigurations == 1)
        #expect(card.viewsReconfigured == count)
    }

    @Test func typingKeepsTheSecureFieldInPlaceAndFocused() async throws {
        let (record, store, clock) = try await fixture(.sealed)
        var displayTime = clock
        let entry = SealedTextEntry()
        let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { displayTime }, sealedText: entry)
        let (window, previous) = try approvalWindow()
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        let field = try #require(descendants(of: page.view, type: UITextField.self).first)
        let parent = try #require(field.superview)
        let card = try #require(descendants(of: page.view, type: ApprovalCardBody.self).first)
        #expect(field.becomeFirstResponder())
        for (index, key) in "One example sentence.".enumerated() {
            field.insertText(String(key))
            if index == 5 { displayTime = clock.addingTimeInterval(120); card.secondDidChange() }
            await Task.yield()
            #expect(field.isFirstResponder && field.superview === parent && field.window === window)
        }
        #expect(UIKitComparison.accessibility(in: window).contains { $0.label == "Expires in 8 min" })
        let grant = try #require(record.option(id: "allow_once"))
        await store.tap(grant, on: record, sealedText: entry)
        try #require(store.isArmed(choiceID: grant.id, cardKey: record.id))
        var wire = try SealedTextSamples.card()
        wire["createdAtMs"] = record.createdAtMs
        wire["expiresAtMs"] = record.expiresAtMs
        for wait in [30, 45, nil] as [Int64?] {
            let now = Int64(displayTime.timeIntervalSince1970 * 1_000)
            let deadline = wait.map { now + $0 * 1_000 }
            wire["blockUntilMs"] = deadline
            let next = try ElicitationRecord(wire: wire)
            let previous = try #require(store.pending.first)
            #expect(next != previous)
            #expect(next.hasSameTerms(as: previous) && previous.hasSameTerms(as: next))
            store.apply(page: .init(records: [next], unreadable: []))
            let expected = ElicitationCardPresentation.blockLine(blockUntilMs: deadline, nowMs: now)
            try #require(await WatchTestSupport.eventually {
                let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
                return labels.first { $0.hasPrefix("Answer within") } == expected
            })
            #expect(store.pending == [next] && store.record(id: next.id) == next)
            #expect(store.canAnswer(record) && store.isArmed(choiceID: grant.id, cardKey: record.id))
            #expect(field.isFirstResponder && field.superview === parent && field.window === window)
            #expect(field.text == "One example sentence." && entry.text == field.text)
        }
    }

    @Test func typingDoesNotObservePlaintextOrRebuildRows() async throws {
        let (record, store, clock) = try await fixture(.sealed)
        let entry = SealedTextEntry()
        let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { clock }, sealedText: entry)
        let (window, previous) = try approvalWindow()
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        let body = try #require(descendants(of: page.view, type: ApprovalCardBody.self).first)
        let field = try #require(descendants(of: page.view, type: SealedTextSecureField.self).first)
        let button = try #require(descendants(of: page.view, type: UIControl.self).first { $0.accessibilityLabel == "Allow once" })
        #expect(!button.isEnabled)
        let builds = body.viewsReconfigured
        withObservationTracking { _ = entry.text } onChange: { Issue.record("Typing invalidated an observer of plaintext") }
        field.text = "example"
        field.sendActions(for: .editingChanged)
        await Task.yield()
        #expect(entry.text == "example")
        #expect(button.isEnabled)
        #expect(body.viewsReconfigured == builds)
        let input = try #require(record.sealedTextInput)
        field.text = String(repeating: "x", count: input.maxBytes + 1)
        field.sendActions(for: .editingChanged)
        await Task.yield()
        #expect(!button.isEnabled)
        #expect(body.viewsReconfigured == builds)
        #expect(descendants(of: page.view, type: UILabel.self).contains { $0.text == "Too long for this request." })
    }

    @Test func disappearanceWipesTypedInputWhileStillAttached() async throws {
        let (record, store, clock) = try await fixture(.sealed)
        let entry = SealedTextEntry()
        let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { clock }, sealedText: entry)
        let (window, previous) = try approvalWindow()
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        let field = try #require(descendants(of: page.view, type: SealedTextSecureField.self).first)
        field.text = "example"
        field.sendActions(for: .editingChanged)
        try #require(entry.text == "example")
        page.beginAppearanceTransition(false, animated: false)
        page.endAppearanceTransition()
        try #require(page.view.window === window)
        #expect(entry.text.isEmpty && field.text == "")
    }

    @Test func disappearanceCancelsSandboxAnswerWhileStillAttached() async throws {
        let client = SandboxEscapeClient(wire: try SandboxEscapeSamples.reply("phone-get"), answer: Data("{}".utf8))
        let store = ElicitationStore(clients: [client], now: { SandboxEscapeSamples.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { SandboxEscapeSamples.now })
        let (window, previous) = try approvalWindow()
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)
        let gate = SecretTestGate()
        await client.holdDispatch(on: gate)
        defer { Task { await gate.release() } }
        let decline = try #require(descendants(of: page.view, type: UIControl.self).first { $0.accessibilityLabel == "Don't run" })
        decline.sendActions(for: .touchUpInside)
        await gate.waitUntilEntered()
        #expect(store.submittingID == record.id)
        page.beginAppearanceTransition(false, animated: false)
        page.endAppearanceTransition()
        try #require(page.view.window === window)
        await gate.release()
        try #require(await WatchTestSupport.eventually { store.submittingID == nil })
        #expect(await client.bodies("consent.answer").isEmpty)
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
        let card = try #require(descendants(of: page.view, type: ApprovalCardBody.self).first)
        func title() -> UILabel? {
            descendants(of: page.view, type: UILabel.self).first { $0.text == SecretUseCard.heading(itemCount: 2) }
        }
        let initial = try #require(title()).font.pointSize
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        #expect(await WatchTestSupport.eventually { (title()?.font.pointSize ?? 0) > initial })
        #expect(descendants(of: page.view, type: ApprovalCardBody.self).first === card)
    }

    @Test func longApprovalListsReachTheBottomAndTheirActionsTakeTaps() async throws {
        for state in [State.genericFacts, .settingsDeclineOnly, .secretBatch, .flowSecrets] {
            let (record, store, clock) = try await fixture(state)
            let page = ElicitationScreen(elicitationID: record.id, store: store, clock: { clock }, factsExpanded: true)
            let (window, previous) = try approvalWindow()
            defer { window.isHidden = true; previous?.makeKey() }
            try await AppearanceProbe().show(page, in: window)
            let body = try #require(descendants(of: page.view, type: ApprovalCardBody.self).first)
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

    @Test func submittingOverlayStaysCentredInTheCardViewport() async throws {
        let canned = ElicitationFixtureClient()
        let bytes = try await canned.call(method: FedOperation.consentGet.rawValue,
                                         params: [ElicitationWireKeys.paramElicitationID: ElicitationFixtureClient.githubLoginID])
        let client = ScriptedConsentClient()
        await client.setGet(bytes)
        await client.holdNextAnswer()
        let store = ElicitationStore(client: client)
        let record = try #require(await store.loadRecord(id: ElicitationFixtureClient.githubLoginID))
        let decline = try #require(record.options.first { $0.effect.isDecline })
        let page = ElicitationScreen(elicitationID: record.id, store: store)
        let (window, previous) = try approvalWindow()
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(page, in: window)

        let answer = Task { await store.tap(decline, on: record) }
        defer { answer.cancel(); Task { await client.releaseAnswer() } }
        func visibleSpinner() -> UIActivityIndicatorView? {
            descendants(of: page.view, type: UIActivityIndicatorView.self).first { $0.isAnimating && !$0.isHidden }
        }
        try #require(await WatchTestSupport.eventually { await client.answerCount() == 1 })
        try #require(await WatchTestSupport.eventually { visibleSpinner() != nil })
        window.layoutIfNeeded()
        let spinner = try #require(visibleSpinner())
        let body = try #require(descendants(of: page.view, type: ApprovalCardBody.self).first)
        let position = spinner.convert(CGPoint(x: spinner.bounds.midX, y: spinner.bounds.midY), to: window)
        // The SwiftUI overlay used the scroll viewport, below the title bar
        // and above the bottom safe area, without padding or offset.
        let visibleBottom = window.bounds.maxY - page.view.safeAreaInsets.bottom
        let visibleTop = body.convert(body.bounds, to: window).minY
        #expect(abs(position.x - window.bounds.midX) <= 1)
        #expect(abs(position.y - (visibleTop + visibleBottom) / 2) <= 1)
        if FileManager.default.fileExists(atPath: Self.before.path) {
            let review = UIKitComparison.ReviewArtifacts(folder: Self.before.deletingLastPathComponent().appendingPathComponent("overlays"))
            let name = "submitting-\(Int(window.bounds.width))x\(Int(window.bounds.height))"
            try review.writeReferencePNG(try UIKitComparison.capture(window).png, named: name)
        }
        await client.releaseAnswer()
        await answer.value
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
        case .repository, .repositoryExpired, .repositoryUnconfirmed:
            wire = try ManifestCardSamples.rawCard()
        case .repositoryUnreadable:
            wire = try ManifestCardSamples.rawCard("phone-refuse-mismatch")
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
            wire["blockUntilMs"] = 1_800_000_060_000 as Int64
        }
        if [.settings, .settingsDeclineOnly, .settingsUnverified, .repository, .repositoryUnreadable, .repositoryUnconfirmed].contains(state) {
            // The page gets the fixture's clock, which stands at the filing time.
            let filed = (wire["createdAtMs"] as? NSNumber)?.int64Value ?? 1_800_000_000_000
            wire["expiresAtMs"] = filed + 595_000
        }
        switch state {
        case .genericExpired, .settingsExpired, .repositoryExpired, .sandboxExpired, .secretExpired, .flowSecretsExpired:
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
            let (registry, _) = try ConfigConsentKeyTests.registry()
            store = ElicitationStore(clients: [client], now: { clock }, configConsent: registry)
            try #require(store.configPlanRegistration(record) == nil)
        default:
            store = ElicitationStore(clients: [client], now: { clock })
        }
        if ![.loading, .gone, .offline].contains(state) {
            _ = await store.loadRecord(id: record.id)
        }
        if state == .genericArmed, let option = record.options.first(where: { $0.effect.isGrant }) {
            await store.tap(option, on: record)
        }
        if state == .repositoryUnconfirmed { store.manifestBindingModel(for: record).block() }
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
    private static let grantDetail = "PLEX can sign in to github.com with it until you remove it."
    private static let declineLabel = "Don't allow"
    private static let declineDetail = "Nothing is copied."
    private static let dangerLabel = "Allow every saved login"
    private static let dangerDetail = "PLEX could copy any login saved in this browser."
    private static let noAnswerLine = "If you don't answer: Don't allow"

    /// The point sizes the answers use at the default text size.
    private static let choiceSize: CGFloat = 16
    private static let noteSize: CGFloat = 12

    @Test func answersKeepTheirSizesAtTheDefaultTextSize() async throws {
        try await withCard(category: .large) { card, window in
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
        try await withCard(category: .accessibilityExtraLarge) { card, window in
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
        try await withCard(category: .accessibilityExtraExtraExtraLarge) { card, window in
            try openDangerZone(in: card, window: window)
            // The card's height is measured before layout, and layout keeps it.
            let measured = card.sizeThatFits(CGSize(width: card.bounds.width, height: .greatestFiniteMagnitude)).height
            #expect(card.contentSize.height == measured)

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
            try await withCard(category: category) { card, window in
                let grant = try #require(descendants(of: card, type: AskPageButton.self).first {
                    $0.accessibilityLabel?.hasPrefix(Self.grantLabel) == true
                })
                grant.sendActions(for: .touchUpInside)
                let hint = ElicitationCardPresentation.armedHint(try #require(card.record.options.first { $0.effect.isGrant }))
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
                          body: (ElicitationCardView, UIWindow) async throws -> Void) async throws {
        let client = ScriptedConsentClient()
        await client.setList(ConsentFixture.list([Self.record()]))
        let now = Self.now
        let store = ElicitationStore(clients: [client], now: { now })
        await store.refresh()
        let record = try #require(store.pending.first)
        let card = ElicitationCardView(store: store, record: record, clock: { now })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = category
        defer { window.isHidden = true; previous?.makeKey() }
        try await AppearanceProbe().show(ApprovalCardTestHost(card), in: window)
        try #require(card.traitCollection.preferredContentSizeCategory == category)
        try await body(card, window)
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
    private func openDangerZone(in card: ElicitationCardView, window: UIWindow) throws {
        let toggle = try #require(descendants(of: card, type: AskPageButton.self).first {
            $0.accessibilityLabel == ElicitationCardPresentation.dangerZoneTitle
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
