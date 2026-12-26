import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// This suite only exports review pictures, so its tests run only when someone
/// asks for pictures through `MOCK_RENDER_DIR` (see `TestRenders`).
@MainActor @Suite(.serialized)
struct CardAuditPreviewTests {
    @Test(.enabled(if: TestRenders.isEnabled))
    func exportBasalFlowCards() async throws {
        let output = try #require(try TestRenders.folder("basal-flow-cards"))
        for card in BasalFlowCardSamples.Card.allCases {
            let record = try await card.record()
            let filingTime = try #require(record.createdAtMs)
            let date = Date(timeIntervalSince1970: Double(filingTime + 1_000) / 1_000)
            let fixture = SecretSessionFixture()
            let body = try FedManagementClient.decodeReply(body: card.envelope(), method: "consent.get")
            await fixture.vault.always(.consentGet, .body(String(decoding: body, as: UTF8.self)))
            for scheme in [ColorScheme.light, .dark] {
                let store = ElicitationStore(clients: [fixture.vault], now: { date }, makeSecretSession: { _ in
                    fixture.session()
                })
                store.apply(page: ElicitationListPage(records: [record], unreadable: []))
                let screen = ElicitationScreen(elicitationID: record.id, store: store,
                    computerNames: ["Studio"], directory: AgentCreatureDirectory(), clock: { date })
                let draw = CardAuditImages(output: output, scheme: scheme)
                let name = "\(card.rawValue)-\(scheme == .dark ? "dark" : "light")"
                try await draw.save(name, height: card == .maxExplanation ? 2_500 : 1_460, prepare: { window in
                    try await prepareBasalPage(card, record: record, window: window)
                }, controller: screen)
            }
        }
    }

    private func prepareBasalPage(_ card: BasalFlowCardSamples.Card, record: ElicitationRecord,
                                  window: UIWindow) async throws {
        let heading = card == .flowSecrets ? "Install sample-vault" : record.prompt
        let appeared = await WatchTestSupport.eventually { basalElement(heading, in: window) != nil }
        try #require(appeared, "\(card.rawValue) labels: \(SecretUseSamples.accessibilityLabels(in: window))")
        #expect(basalElement("Automations asks", in: window) != nil)
        let viewport = window.convert(window.bounds, to: window.screen.coordinateSpace)
        if card == .flowSecrets {
            #expect(basalElement(FlowSecretsCard.unreadableLine, in: window) == nil)
            for name in ["inventory-token", "status-token"] {
                #expect(SecretUseSamples.accessibilityLabels(in: window).contains { $0.contains(name) })
            }
            let decline = try #require(basalElement("Decline", in: window))
            #expect(viewport.contains(decline.accessibilityFrame))
            return
        }

        // Leave Details folded on the long page so its full explanation and choices fit in the snapshot.
        if card == .maxExplanation {
            try #require(try #require(basalElement("Show all", in: window)).accessibilityActivate())
        } else {
            try #require(try #require(basalElement("Details", in: window)).accessibilityActivate())
        }
        try await Task.sleep(for: .milliseconds(700))
        window.layoutIfNeeded()
        let decline = try #require(basalElement("Decline", in: window))
        #expect(viewport.contains(decline.accessibilityFrame), "The answer choices must fit below the card details")
        if card == .maxExplanation {
            try #require(basalElement("Show less", in: window) != nil)
            let explanation = try #require(basalElement(BasalFlowCardSamples.explanation, in: window))
            let frame = explanation.accessibilityFrame
            #expect(frame.height > 1_000 && viewport.contains(frame), "The complete explanation must fit in the capture")
        } else if card == .agentUpdate {
            #expect(basalElement("Everything else is the same as version 1, which you approved.", in: window) != nil)
        }
    }

    private func basalElement(_ label: String, in root: NSObject) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func find(_ element: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return nil }
            if let view = element as? UIView, view.isHidden || view.alpha == 0 { return nil }
            if element.accessibilityLabel == label { return element }
            if let view = element as? UIView {
                for child in view.subviews { if let match = find(child) { return match } }
            }
            let count = element.accessibilityElementCount()
            if (1..<1_000).contains(count) {
                for index in 0..<count {
                    if let child = element.accessibilityElement(at: index) as? NSObject,
                       let match = find(child) { return match }
                }
            }
            return nil
        }
        return find(root)
    }

    @Test(.enabled(if: TestRenders.isEnabled))
    func exportLightCards() async throws {
        let output = try #require(try TestRenders.folder("card-audit"))
        let draw = CardAuditImages(output: output)

        let choice = try askFixture("ask-attachments-v1/read-parked-policy-ask.json")
        let photos = try askFixture("ask-attachments-v1/ask-read-both.json")
        let form = try AskFormVectors.record("kinds_get")
        let earlier = try AskFormVectors.record("two_round_open_get")
        let answered = try AskFormVectors.record("answered_get")
        let settled = try askFixture("ask-closed-v1/answered-option.json")
        let flow = try ElicitationRecord(wire: result("flow-card-structure-v1/install-phone-get.json"))
        let settings = try ElicitationRecord(wire: ConfigConsentSamples.filingCard("plain-change"))
        let bot = try ManifestCardSamples.record()
        let secret = try SecretUseSamples.record("batch-phone-get.json")
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "<asking-agent>", name: "Release review", harness: "broca",
                                session: "<asking-session>", creature: nil)])

        try await exportAttention(draw, asks: [choice, form], consents: [flow, settings, bot, secret], directory: directory)
        try await exportAsks(draw, choice: choice, form: form, photos: photos, earlier: earlier,
                             answered: answered, settled: settled)
        try await exportApprovals(draw, flow: flow, settings: settings, bot: bot, secret: secret)
        try await exportToastsAndBanners(draw, ask: choice, settled: settled, directory: directory)
    }

    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    }

    private func result(_ file: String) throws -> [String: Any] {
        let bytes = try Data(contentsOf: fixtures.appendingPathComponent(file))
        let wire = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let reply = wire["reply"] as? [String: Any] ?? wire
        return try #require(reply["result"] as? [String: Any], "No result in \(file)")
    }

    private func askFixture(_ file: String) throws -> AskRequest {
        try JSONDecoder().decode(AskRequest.self, from: JSONSerialization.data(withJSONObject: result(file)))
    }

    private func environment(_ client: any ManagementClient) -> AppEnvironment {
        AppEnvironment(managementClient: client, transportDescription: "Card rendering fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
    }

    private func exportAttention(_ draw: CardAuditImages, asks: [AskRequest], consents: [ElicitationRecord],
                                 directory: AgentCreatureDirectory) async throws {
        let now = Date()
        let ms = Int64(now.timeIntervalSince1970 * 1_000)
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "card-audit.\(UUID())")))
        let report = try #require((try result("notice-app-v1/notice-attachments.json")["notices"] as? [[String: Any]])?.first)
        var fields = report
        fields["updatedAt"] = ms - 60_000
        fields["createdAt"] = ms - 120_000
        fields["title"] = "Release validation is ready to review"
        fields["body"] = "The release check finished. Review the build output and the two notes before publishing the report."
        fields["severity"] = "urgent"
        let urgent = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(fields))
        let read = try NoticeTestData.row(id: 2, updated: ms - 7_200_000, state: "read", system: true,
                                           title: "The nightly backup finished")
        let client = NoticeTestClient(page: try NoticeTestData.page([urgent, read]))
        let store = NoticeStore(computers: [.init(id: "card-audit", client: client)])
        await store.refresh()
        model.notices = store
        model.unreadNoticeCount = 1
        model.noticeNames = ["head": "Release review"]
        // Each fixture uses ids local to its computer. Scope them before displaying one mixed list.
        let located = consents.enumerated().map { index, record in
            var located = record
            located.computer = index
            return located
        }
        model.approvals = recentNotes(AgentPagePresentation.attentionApprovals(
            consents: located, unreadable: [], directory: directory), now: ms)
        try #require(Set(model.approvals.map(\.id)).count == consents.count)
        let notes = recentNotes(AgentPagePresentation.otherAsks(asks: asks, unreadable: []), now: ms)
        model.askGroups = [.init(agentID: "<asking-agent>", name: "Release review", items: Array(notes.prefix(1)))]
        model.otherAsks = Array(notes.dropFirst())
        let env = environment(client)
        var tabs: [String] = []
        for tab in AttentionTab.allCases {
            model.tab = tab
            let name = "needs-you-\(tab.rawValue)"
            try await draw.save(name, height: tab == .all ? 1_200 : 874,
                                 controller: AttentionSheetController(model: model, environment: env,
                                     activity: UserActivityMonitor(), sceneState: .foregroundActive))
            tabs.append(name)
        }
        model.tab = .notices
        let row = try #require(store.notices.first(where: { $0.notice.id == urgent.id }))
        store.opened = row.id
        try await draw.save("notice-open-page", controller: AttentionSheetController(model: model, environment: env,
            activity: UserActivityMonitor(), sceneState: .foregroundActive))
        let approval = try #require(model.approvals.first)
        let note = try #require(notes.first)
        for (name, item, isApproval) in [("needs-you-approval-row", approval, true), ("needs-you-ask-row", note, false)] {
            let width = CardAuditImages.width - 32
            let question = BellDrawing.prose(item.question, project: nil, font: BellDrawing.question,
                                              color: AgentPagePalette.UIColors.ink, underlined: true)
            let content = NeedsYouNoteView.Content(item: item, question: question,
                age: item.raisedAtMs.map { AgentPagePresentation.compactAge($0, now: now) }, approvalStyle: isApproval)
            let view = NeedsYouNoteView(approvalStyle: isApproval)
            view.configure(content, width: width, open: { _ in })
            let height = NeedsYouNoteView.height(content, width: width)
            try await draw.saveInset(name, view: view, height: height)
        }
        try draw.sheet("needs-you-contact", names: tabs)
        let quietRow = try #require(store.notices.first(where: { $0.notice.id == read.id }))
        for (name, value, expanded, unread) in [("unread", row, false, true), ("read", quietRow, false, false), ("expanded", row, true, false)] {
            let card = NoticeCard(row: value, model: model, now: now, expanded: expanded, unread: unread)
            let layout = NoticeRowLayout(content: card, width: CardAuditImages.width - 32, disabled: false, actions: nil)
            try await draw.saveInset("notice-\(name)", view: layout.makeView(attachments: nil, open: nil, mute: {}), height: layout.height)
        }
        try draw.sheet("notice-contact", names: ["notice-unread", "notice-read", "notice-expanded", "notice-open-page"])
    }

    private func recentNotes(_ notes: [AgentPagePresentation.NeedsYouItem], now: Int64) -> [AgentPagePresentation.NeedsYouItem] {
        notes.enumerated().map { index, note in
            .init(source: note.source, question: note.question, options: note.options, isBlocking: note.isBlocking,
                  isHardToUndo: note.isHardToUndo, raisedAtMs: now - Int64(index + 1) * 180_000, byline: note.byline)
        }
    }

    private func exportAsks(_ draw: CardAuditImages, choice: AskRequest, form: AskRequest, photos: AskRequest,
                            earlier: AskRequest, answered: AskRequest, settled: AskRequest) async throws {
        for (name, ask, height, arm) in [
            ("ask-options", choice, CGFloat(1_320), false), ("ask-options-armed", choice, 1_320, true),
            ("ask-form", form, 2_150, false), ("ask-form-earlier", earlier, 1_800, false),
            ("ask-form-answered", answered, 1_440, false), ("ask-attachments-thread-photos", photos, 1_360, false),
            ("ask-answered", settled, 900, false),
        ] {
            let client = FormTestClient(record: try JSONEncoder().encode(ask), replies: [])
            let env = environment(client)
            let engine = env.projects.askEngine
            engine.syncFormDraft(with: ask)
            if arm, let label = ask.options?.first?.label { engine.armAnswer(label, requestID: ask.requestID, expectedRevision: ask.revision ?? 1) }
            try await draw.save(name, height: height, content: AskScreenFixture(AskRecordScreen(
                requestID: ask.requestID, engine: engine, initial: ask, environment: env,
                activity: UserActivityMonitor(), sceneState: .foregroundActive)))
            if name == "ask-form" {
                let detail = AskDetailView(model: engine, ask: ask)
                let form = AskSubviewFixture(detail.formSection(ask), owner: detail)
                try await draw.saveNatural("ask-form-controls", content: form.padding(18))
            }
            if name == "ask-attachments-thread-photos", let attachments = ask.answerAttachments {
                let strip = AskAttachedPhotoStrip(model: engine, requestID: ask.requestID, attachments: attachments) { _, _ in }
                try await draw.saveNatural("ask-photo-strip", content: AskSubviewFixture(strip).padding(18))
            }
        }
        let imageReplies = try ["phone-reader-claude-code-v1/04-photo-full.json", "phone-reader-files-v2/02-thumb.json"].map { file in
            let reply = try result(file)
            return CardAuditAskClient.ImageReply(
                mime: try #require(reply["mime"] as? String), base64: try #require(reply["data"] as? String))
        }
        let client = CardAuditAskClient(record: try JSONEncoder().encode(photos), images: imageReplies)
        let env = environment(client)
        let model = env.projects.askEngine
        let files = AskPhotos.imageFiles(in: photos.answerAttachments ?? [])
        for file in files { await model.fetchAttachment(requestID: photos.requestID, ref: file.ref) }
        try #require(model.attachmentPhotoPreviews[photos.requestID]?.count == files.count && !files.isEmpty)
        try await draw.save("ask-attachments-loaded", height: 1_160, content: AskScreenFixture(AskRecordScreen(
            requestID: photos.requestID, engine: model, initial: photos, environment: env,
            activity: UserActivityMonitor(), sceneState: .foregroundActive)))
        let strip = AskAttachedPhotoStrip(model: model, requestID: photos.requestID,
                                         attachments: photos.answerAttachments ?? []) { _, _ in }
        try await draw.saveNatural("ask-photo-strip-loaded", content: AskSubviewFixture(strip).padding(18))
        let staged = try imageReplies.enumerated().map { index, picture in
            MessageAttachment(mime: picture.mime, filename: "review-\(index + 1)",
                              data: try #require(Data(base64Encoded: picture.base64)))
        }
        model.setPhotos(staged, requestID: photos.requestID)
        let tray = AskPickedPhotoStrip(photos: staged, previews: model.photoPreviews, remove: { _ in })
        try await draw.saveNatural("ask-photo-strip-draft", content: AskSubviewFixture(tray).padding(18))
        try draw.sheet("ask-contact", names: ["ask-options", "ask-options-armed", "ask-answered",
            "ask-attachments-thread-photos", "ask-photo-strip", "ask-attachments-loaded", "ask-photo-strip-loaded",
            "ask-photo-strip-draft"])
        try draw.sheet("ask-form-contact", names: ["ask-form", "ask-form-earlier", "ask-form-answered", "ask-form-controls"])
    }

    private func exportApprovals(_ draw: CardAuditImages, flow: ElicitationRecord, settings: ElicitationRecord,
                                 bot: ElicitationRecord, secret: ElicitationRecord) async throws {
        let withSecrets = try ElicitationRecord(wire: ConsentCardExplanationSamples.flowSecretsCard())
        for (name, record, height) in [
            ("approval-flow", flow, CGFloat(1_420)), ("approval-flow-secrets", withSecrets, 1_660),
            ("approval-settings", settings, 1_500), ("approval-bot-repository", bot, 1_260),
            ("approval-secret-use", secret, 1_280),
        ] {
            let ms = record.createdAtMs ?? (record.expiresAtMs ?? 10_000) - 10_000
            let date = Date(timeIntervalSince1970: Double(ms + 1_000) / 1_000)
            let fixture = SecretSessionFixture()
            let store = ElicitationStore(clients: [fixture.vault], now: { date }, makeSecretSession: { client in
                fixture.session(over: client as? SecretFakeVault)
            })
            store.apply(page: ElicitationListPage(records: [record], unreadable: []))
            let screen = ElicitationScreen(elicitationID: record.id, store: store,
                computerNames: ["Studio"], directory: SecretUseSamples.directory(), clock: { date }, factsExpanded: true)
            try await draw.save(name, height: height, controller: screen)
            if name == "approval-flow", let grant = record.options.first(where: { $0.effect.isGrant }) {
                let armedStore = ElicitationStore(clients: [fixture.vault], now: { date })
                armedStore.apply(page: ElicitationListPage(records: [record], unreadable: []))
                await armedStore.tap(grant, on: record)
                try #require(armedStore.isArmed(choiceID: grant.id, cardKey: record.id))
                try await draw.save("approval-flow-armed", height: height, controller: ApprovalCardTestHost(
                    ElicitationCardView(store: armedStore, record: record, clock: { date }, factsExpanded: true),
                    asker: AskAsker.resolve(record, in: .shared)))
                try await draw.save("approval-flow-folded", height: 960, controller: ApprovalCardTestHost(
                    ElicitationCardView(store: store, record: record, clock: { date }),
                    asker: AskAsker.resolve(record, in: .shared)))
            } else if name == "approval-bot-repository" {
                try await draw.save("approval-bot-repository-pending", height: 760, controller: ApprovalCardTestHost(
                    ManifestBindingCardView(store: store, record: record, computerNames: ["Studio"], clock: { date }),
                    asker: AskAsker(title: "A Fonso asks", creature: nil, tint: .neutral)))
            } else if name == "approval-settings" {
                let client = ConfigConsentClient()
                let (registry, _) = try ConfigConsentKeyTests.registry()
                await client.script(.consentKeyStatus, try ConfigConsentKeyTests.reply("status_registered"))
                await registry.sessionReady(computerID: ConfigConsentKeyTests.computer, client: client)
                let settingsStore = ElicitationStore(clients: [client], now: { date }, configConsent: registry)
                settingsStore.apply(page: ElicitationListPage(records: [record], unreadable: []))
                try await draw.save("approval-settings-pending", height: 920, controller: ApprovalCardTestHost(
                    ConfigPlanCardView(store: settingsStore, record: record, computerName: "Studio", clock: { date }),
                    asker: AskAsker(title: ConfigPlanCard.fromLine(computer: "Studio"), creature: nil, tint: .neutral)))
            }
        }
        for kind in ["sudo-typed", "sudo-vault", "ssh-agent", "ssh-passphrase", "ssh-vault"] {
            let (store, record) = try await LocalSecretServedV13Samples.loaded(kind)
            let screen = ElicitationScreen(elicitationID: record.id, store: store,
                computerNames: ["Studio"], clock: { LocalSecretServedV13Samples.now }, factsExpanded: true)
            try await draw.save("approval-\(kind)", height: 1_380, controller: screen)
        }
        try draw.sheet("approval-secret-contact", names: ["approval-secret-use"])
        try draw.sheet("approval-flow-contact", names: ["approval-flow", "approval-flow-armed", "approval-flow-secrets"])
        try draw.sheet("approval-settings-contact", names: ["approval-settings-pending", "approval-settings"])
        try draw.sheet("approval-bot-contact", names: ["approval-bot-repository-pending", "approval-bot-repository"])
        try draw.sheet("approval-sudo-contact", names: ["approval-sudo-typed", "approval-sudo-vault"])
        try draw.sheet("approval-ssh-contact", names: ["approval-ssh-agent", "approval-ssh-passphrase", "approval-ssh-vault"])
        try draw.sheet("approval-contact", names: ["approval-secret-use", "approval-flow", "approval-flow-armed",
            "approval-flow-folded", "approval-flow-secrets", "approval-settings-pending", "approval-settings",
            "approval-bot-repository-pending", "approval-bot-repository"])
        try draw.sheet("local-approval-contact", names: ["approval-sudo-typed", "approval-sudo-vault",
            "approval-ssh-agent", "approval-ssh-passphrase", "approval-ssh-vault"])
    }

    private func exportToastsAndBanners(_ draw: CardAuditImages, ask: AskRequest, settled: AskRequest,
                                        directory: AgentCreatureDirectory) async throws {
        let toasts = ToastCenter(lifetime: .seconds(60))
        let pending = ToastSubject(ask, headline: "New ask")
        var answer = ToastSubject(settled, headline: "Answered")
        answer.note = "The answer was recorded on another device."
        for (name, subject, tone, route) in [
            ("toast-needs-you", Optional(pending), ToastTone.needsYou, Optional(ToastRoute.forRecord(ask))),
            ("toast-info", Optional(answer), .info, nil), ("toast-plain", nil, .info, nil),
        ] {
            toasts.show(subject?.question ?? "The release answer was recorded.", route: route, subject: subject, tone: tone)
            try await draw.saveUIKit(name, view: ToastHostView(toasts: toasts, creatures: directory, onOpen: { _ in }),
                                     height: 185)
        }
        let unreadable = TranscriptUnreadableBannerView(frame: .zero)
        let cacheText = "Showing saved messages. The conversation will update when the computer answers."
        unreadable.render(message: cacheText)
        try await draw.saveUIKit("banner-transcript", view: unreadable,
            height: TranscriptUnreadableBannerView.height(for: cacheText, width: CardAuditImages.width))
        let problem = ComposerBannerView(frame: .zero)
        problem.configure(sendError: "Couldn't send the release answer. Try again.", width: CardAuditImages.width)
        try await draw.saveUIKit("banner-composer-problem", view: problem, height: problem.requiredHeight)
        let neutral = ComposerBannerView(frame: .zero)
        neutral.configure(sendError: "Hold to stop", width: CardAuditImages.width, tone: .neutral)
        try await draw.saveUIKit("banner-composer-neutral", view: neutral, height: neutral.requiredHeight)
        try draw.sheet("toast-banner-contact", names: ["toast-needs-you", "toast-info", "toast-plain", "banner-transcript",
                                                        "banner-composer-problem", "banner-composer-neutral"])
    }
}

@MainActor
private final class CardAuditImages {
    static let width: CGFloat = 402
    private let output: URL
    private let scheme: ColorScheme
    private var interfaceStyle: UIUserInterfaceStyle { scheme == .dark ? .dark : .light }
    private let format: UIGraphicsImageRendererFormat = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        return format
    }()

    init(output: URL, scheme: ColorScheme = .light) {
        self.output = output
        self.scheme = scheme
    }

    func save<Content: View>(_ name: String, height: CGFloat = 874,
                             prepare: ((UIWindow) async throws -> Void)? = nil, content: Content) async throws {
        try await capture(name, height: height, controller: host(content), prepare: prepare)
    }

    func saveNatural<Content: View>(_ name: String, content: Content) async throws {
        let controller = host(content, fillHeight: false)
        let size = controller.sizeThatFits(in: CGSize(width: Self.width, height: 2_500))
        try await capture(name, height: ceil(size.height), controller: controller)
    }

    func saveUIKit(_ name: String, view: UIView, height: CGFloat) async throws {
        let controller = UIViewController()
        controller.view = view
        try await capture(name, height: height, controller: controller)
    }

    func save(_ name: String, height: CGFloat = 874,
              prepare: ((UIWindow) async throws -> Void)? = nil, controller: UIViewController) async throws {
        try await capture(name, height: height, controller: controller, prepare: prepare)
    }

    func saveInset(_ name: String, view: UIView, height: CGFloat) async throws {
        let paper = UIView()
        paper.backgroundColor = AgentPagePalette.UIColors.paper
        view.frame = CGRect(x: 16, y: 16, width: Self.width - 32, height: height)
        paper.addSubview(view)
        try await saveUIKit(name, view: paper, height: ceil(height + 32))
    }

    private func host<Content: View>(_ content: Content, fillHeight: Bool = true) -> UIHostingController<some View> {
        let root = content
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .top)
            .background(Color(uiColor: PaperPalette.paper))
            .environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, .large)
        let controller = UIHostingController(rootView: root)
        controller.safeAreaRegions = []
        controller.overrideUserInterfaceStyle = interfaceStyle
        return controller
    }

    private func capture(_ name: String, height: CGFloat, controller: UIViewController,
                         prepare: ((UIWindow) async throws -> Void)? = nil) async throws {
        try #require(height > 0 && height <= 2_500, "Unexpected height for \(name): \(height)")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.width, height: height)
        window.overrideUserInterfaceStyle = interfaceStyle
        window.backgroundColor = AgentPagePalette.UIColors.paper
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(350))
        window.layoutIfNeeded()
        try await prepare?(window)
        var drewHierarchy = false
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            drewHierarchy = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(drewHierarchy, "Could not capture \(name)")
        try write(name, image: image)
    }

    func sheet(_ name: String, names: [String]) throws {
        let width: CGFloat = 180, gutter: CGFloat = 14, labelHeight: CGFloat = 24
        let columns = 3
        let entries = try names.map { name in
            (name, try #require(UIImage(contentsOfFile: output.appendingPathComponent(name + ".png").path)))
        }
        let rows = stride(from: 0, to: entries.count, by: columns).map { index in
            Array(entries[index..<min(index + columns, entries.count)])
        }
        let heights = rows.map { row in row.map { ceil(width * $0.1.size.height / $0.1.size.width) }.max()! }
        let size = CGSize(width: width * CGFloat(columns) + gutter * CGFloat(columns + 1),
                          height: heights.reduce(gutter) { $0 + $1 + labelHeight + gutter })
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.94, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            var y = gutter
            for (index, row) in rows.enumerated() {
                for (column, entry) in row.enumerated() {
                    let (label, tile) = entry
                    let x = gutter + CGFloat(column) * (width + gutter)
                    (label as NSString).draw(in: CGRect(x: x, y: y, width: width, height: labelHeight),
                        withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: 9, weight: .semibold),
                                         .foregroundColor: UIColor.black])
                    let height = ceil(width * tile.size.height / tile.size.width)
                    tile.draw(in: CGRect(x: x, y: y + labelHeight, width: width, height: height))
                }
                y += heights[index] + labelHeight + gutter
            }
        }
        try write(name, image: image)
    }

    private func write(_ name: String, image: UIImage) throws {
        let bytes = try #require(image.pngData())
        if !name.hasSuffix("-contact") {
            try #require(image.cgImage?.width == Int(Self.width * format.scale), "Wrong export width for \(name)")
        }
        let file = output.appendingPathComponent(name + ".png")
        try bytes.write(to: file, options: .atomic)
        print("CARD_AUDIT_PNG \(file.path)")
    }
}

private actor CardAuditAskClient: ManagementClient {
    struct ImageReply: Sendable {
        let mime: String
        let base64: String
    }

    let record: Data
    let images: [ImageReply]

    init(record: Data, images: [ImageReply]) {
        self.record = record
        self.images = images
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.askGet.rawValue || method == FedOperation.askAttachmentContent.rawValue
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.askGet.rawValue { return record }
        if method == FedOperation.askAttachmentContent.rawValue,
           let request = params["requestID"] as? String, let artifact = params["artifactID"] as? String {
            let image = images[artifact == "<artifact-3>" ? 1 : 0]
            return try JSONSerialization.data(withJSONObject: [
                "requestID": request, "artifactId": artifact, "title": "Fixture picture", "mime": image.mime,
                "byteCount": Data(base64Encoded: image.base64)?.count ?? 0, "contentB64": image.base64,
            ])
        }
        throw ManagementCallError(message: "No read fixture for \(method)")
    }
}
