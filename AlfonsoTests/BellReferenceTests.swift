import Testing
import UIKit
@testable import Alfonso

@MainActor @Suite(.serialized)
struct BellReferenceTests {
    private static let references = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/bell", isDirectory: true)
    private static let artifacts = UIKitComparison.ReviewArtifacts(area: "bell").folder
    private enum State: String, CaseIterable {
        case all, approvals, asks, notices, opened, muted, mute, missingNotices, readOnly
        case emptyAll, emptyApprovals, emptyAsks, emptyNotices, failed, account, boardAsk, boardApproval, boardUnreadable
    }

    @Test func theBellCreatesItsAccountClientOnlyWhenTheAccountSectionAppears() throws {
        let approvals = DeviceApprovalModel.shared
        let previous = approvals.actionKey
        approvals.actionKey = .unknown
        defer { approvals.actionKey = previous }
        let environment = AppEnvironment(managementClient: ProjectsFixtureClient(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "bell-account-lazy.\(UUID())")))
        model.tab = .notices
        let bell = AttentionSheetController(model: model, environment: environment,
                                            activity: UserActivityMonitor(), sceneState: .foregroundActive)
        #expect(!environment.hasDeviceApprovalCenterForTesting)
        let list = try #require(bell.topViewController as? AttentionListController)
        list.loadViewIfNeeded()
        #expect(!environment.hasDeviceApprovalCenterForTesting)
        approvals.actionKey = .successorRequired
        list.refresh()
        #expect(environment.deviceApprovalAccountCount == 1)
        #expect(!environment.hasDeviceApprovalCenterForTesting)
        model.tab = .all
        list.refresh()
        #expect(environment.hasDeviceApprovalCenterForTesting)
        #expect(environment.deviceApprovalAccountCount == 1)
    }

    @Test func equalSymbolConfigurationsShareAnImage() throws {
        let bold = try #require(BellDrawing.image("arrow.right", font: UIFont.systemFont(ofSize: 11, weight: .bold)))
        let again = try #require(BellDrawing.image("arrow.right", font: UIFont.systemFont(ofSize: 11, weight: .bold)))
        let light = try #require(BellDrawing.image("arrow.right", font: UIFont.systemFont(ofSize: 11, weight: .light)))
        #expect(bold === again)
        #expect(bold !== light)
    }

    @Test func aVaultAccessApprovalOpensInsideTheBell() async throws {
        let environment = AppEnvironment(managementClient: VaultAccessSamples.client(), transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(paired: true))
        let record = try VaultAccessSamples.record("enroll-four-grants-get-reply")
        environment.projects.elicitations.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let model = AttentionModel(defaults: try #require(UserDefaults(suiteName: "bell-vault.\(UUID())")))
        let item = AgentPagePresentation.NeedsYouItem(source: .consent(cardKey: record.id), question: "Vault access approval",
            options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: nil, byline: nil)
        model.approvals = [item]
        let bell = AttentionSheetController(model: model, environment: environment, activity: UserActivityMonitor(),
                                            sceneState: .foregroundInactive)
        try await withWindow(bell) { _ in
            bell.open(try #require(AttentionRoute(item)))
            let page = try #require(bell.topViewController as? ElicitationScreen)
            #expect(page.elicitationID == record.id)
            page.loadViewIfNeeded()
            #expect(page.view.subviews.contains { $0 is VaultAccessCardView })
        }
    }

    @Test func theTitleStaysReadableBesideTheButtonsAcrossTabs() async throws {
        let defaults = try #require(UserDefaults(suiteName: "bell-title.\(UUID())"))
        let model = AttentionModel(defaults: defaults)
        let list = AttentionListController(model: model, open: { _ in }, openAgent: { _ in })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await AppearanceProbe.withWindow(in: scene, make: { list }) { _, _ in
            let view = try #require(list.viewIfLoaded)
            let title = try #require(view.subviews.compactMap { $0 as? UILabel }.first { $0.text == "Needs you" })
            let controls = try #require(view.subviews.compactMap { $0 as? UIVisualEffectView }.first)
            for category in [UIContentSizeCategory.large, .accessibilityExtraLarge, .accessibilityExtraExtraExtraLarge] {
                list.traitOverrides.preferredContentSizeCategory = category
                for width: CGFloat in [320, 402, 744] {
                    view.frame.size.width = width
                    var first: CGRect?
                    for tab in [AttentionTab.all, .notices, .approvals] {
                        model.tab = tab
                        list.refresh()
                        view.setNeedsLayout()
                        view.layoutIfNeeded()
                        #expect(title.font.pointSize == PaperText.font(.headline, category: category, weight: .semibold).pointSize)
                        #expect(title.frame.minX >= 15.5)
                        #expect(title.frame.maxX + 7.5 <= controls.frame.minX)
                        #expect(controls.frame.width == (tab == .notices ? 44 : 88))
                        let needed = title.textRect(forBounds: CGRect(x: 0, y: 0, width: title.bounds.width, height: 500), limitedToNumberOfLines: 0)
                        #expect(needed.height <= title.bounds.height + 0.5)
                        #expect(needed.width <= title.bounds.width + 0.5)
                        if category == .large { #expect(abs(title.frame.midX - width / 2) <= 0.5) }
                        if let first { #expect(title.frame == first) } else { first = title.frame }
                        let rows = view.subviews.compactMap { $0 as? UIScrollView }
                        try #require(rows.count == 2)
                        #expect(rows.allSatisfy { $0.frame.minY >= max(controls.frame.maxY, title.frame.maxY) })
                    }
                }
            }
        }
    }

    @Test func shownBellRelaysAfterDynamicTypeChanges() async throws {
        let defaults = try #require(UserDefaults(suiteName: "bell-type.\(UUID())"))
        let model = AttentionModel(defaults: defaults)
        model.tab = .all
        let controller = AttentionListController(model: model, open: { _ in }, openAgent: { _ in })
        try await withWindow(controller) { window in
            window.traitOverrides.preferredContentSizeCategory = .large
            window.layoutIfNeeded()
            let before = try #require(UIKitComparison.accessibility(in: window).first { $0.label == "Nothing needs you." }?.frame)
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            let after = try #require(UIKitComparison.accessibility(in: window).first { $0.label == "Nothing needs you." }?.frame)
            #expect(after.height > before.height && after.minY > before.minY)
            #expect(window.rootViewController === controller)
        }
    }

    @Test func firstClockTickIsOneMinuteFromOpening() async throws {
        let defaults = try #require(UserDefaults(suiteName: "bell-clock.\(UUID())"))
        let model = AttentionModel(defaults: defaults)
        model.tab = .all
        let start = Date(timeIntervalSince1970: 1_030)
        let raised: Int64 = 985_000
        let tick = AsyncStream<Void>.makeStream()
        defer { tick.continuation.finish() }
        var now = start
        var sleeps: [Duration] = []
        model.otherAsks = [.init(source: .ask(requestID: "clock"), question: "Review the clock?", options: [],
                                 isBlocking: false, isHardToUndo: false, raisedAtMs: raised)]
        let clock = AttentionClock(now: { now }, sleep: { duration in
            sleeps.append(duration)
            for await _ in tick.stream { return }
            throw CancellationError()
        })
        let controller = AttentionListController(model: model, clock: clock, open: { _ in }, openAgent: { _ in })
        try await withWindow(controller) { window in
            func age(at time: Date) -> String { "Review the clock?, \(AgentPagePresentation.compactAge(raised, now: time))" }
            let before = UIKitComparison.accessibility(in: window).compactMap(\.label)
            #expect(before.contains(age(at: start)))
            #expect(await WatchTestSupport.eventually { sleeps == [.seconds(60)] })
            now = start.addingTimeInterval(59)
            await Task.yield()
            #expect(UIKitComparison.accessibility(in: window).compactMap(\.label) == before)
            now = start.addingTimeInterval(60)
            tick.continuation.yield()
            for _ in 0..<100 where sleeps.count < 2 { await Task.yield() }
            let after = UIKitComparison.accessibility(in: window).compactMap(\.label)
            #expect(after.contains(age(at: now)))
            #expect(after != before)
        }
    }

    private func withWindow(_ controller: UIViewController, body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        try await body(window)
    }

    @Test func focusWalksViewportMountedRequestsInBothDirections() throws {
        let defaults = try #require(UserDefaults(suiteName: "bell-request-scroll.\(UUID())"))
        let model = AttentionModel(defaults: defaults)
        func question(_ i: Int) -> String {
            i.isMultiple(of: 3) ? "Review release \(i) after the draft and the verification notes have been checked?"
                : "Review release \(i)?"
        }
        let items: [AgentPagePresentation.NeedsYouItem] = (1...40).map { i in
            .init(source: i <= 10 ? .consent(cardKey: "\(i)") : .ask(requestID: "\(i)"), question: question(i),
                  options: [], isBlocking: false, isHardToUndo: false, raisedAtMs: nil, byline: i <= 10 ? "Ada" : nil)
        }
        model.approvals = Array(items.prefix(10))
        model.otherAsks = Array(items.dropFirst(10))
        var opened: [String] = []
        let list = AttentionListController(model: model, open: { opened.append($0.id) }, openAgent: { _ in })
        list.view.frame = CGRect(x: 0, y: 0, width: 390, height: 480)
        list.view.layoutIfNeeded()
        let scroll = try #require(list.view.accessibilityElements?.last as? UIScrollView)
        let canvas = try #require(scroll.subviews.first)
        func requests() -> [NeedsYouNoteView] { canvas.accessibilityElements?.compactMap { $0 as? NeedsYouNoteView } ?? [] }
        func pixels(_ rect: CGRect) -> CGRect {
            let scale = BellDrawing.scale
            let x = (rect.minX * scale).rounded(), y = (rect.minY * scale).rounded()
            return CGRect(x: x, y: y, width: (rect.maxX * scale).rounded() - x, height: (rect.maxY * scale).rounded() - y)
        }
        let labels = items.map { [$0.byline, $0.question].compactMap { $0 }.joined(separator: ", ") }
        #expect(requests().count < model.approvals.count)
        #expect(list.topFade.alpha == 0 && abs(list.topFade.frame.minY - scroll.frame.minY) < 0.01)
        #expect(!canvas.subviews.compactMap(\.accessibilityLabel).contains(labels[39]))
        for expected in [labels, Array(labels.reversed())] {
            var reached: [String] = []
            for label in expected {
                let rows = requests()
                let rowLabels = rows.compactMap(\.accessibilityLabel)
                #expect(rowLabels == labels.filter { rowLabels.contains($0) })
                let row = try #require(rows.first { $0.accessibilityLabel == label })
                #expect(row.superview === canvas)
                row.accessibilityElementDidBecomeFocused()
                #expect(pixels(scroll.bounds).contains(pixels(row.frame)))
                row.layoutIfNeeded()
                let drawnBottom = try #require(row.subviews.last?.subviews.map(\.frame.maxY).max())
                #expect(abs(row.bounds.height - drawnBottom - 16) < 0.001)
                #expect(row.accessibilityTraits == [.button, .staticText])
                #expect(row.accessibilityActivate())
                reached.append(try #require(row.accessibilityLabel))
            }
            #expect(reached == expected)
        }
        #expect(opened == items.map(\.id) + items.reversed().map(\.id))
        #expect(!requests().contains { $0.accessibilityLabel == labels[39] })
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
        let last = try #require(requests().last)
        #expect(last.accessibilityLabel == labels[39])
        #expect(pixels(scroll.bounds).contains(pixels(last.frame)))
        #expect(list.topFade.alpha == 1)
    }

    @Test func reopeningReusesRequestMeasurementsButNotStaleContentOrWidth() throws {
        let defaults = try #require(UserDefaults(suiteName: "bell-plan-reuse.\(UUID())"))
        let model = AttentionModel(defaults: defaults)
        func request(_ i: Int, question: String) -> AgentPagePresentation.NeedsYouItem {
            .init(source: .ask(requestID: "\(i)"), question: question, options: [],
                  isBlocking: false, isHardToUndo: false, raisedAtMs: 1_000_000)
        }
        model.otherAsks = (1...30).map { request($0, question: "Review release \($0)?") }
        func open(width: CGFloat = 390, category: UIContentSizeCategory = .large, time: TimeInterval = 1_030)
            -> AttentionListController {
            let list = AttentionListController(model: model, clock: .init(now: { Date(timeIntervalSince1970: time) },
                sleep: { _ in throw CancellationError() }), open: { _ in }, openAgent: { _ in })
            list.traitOverrides.preferredContentSizeCategory = category
            list.view.frame = CGRect(x: 0, y: 0, width: width, height: 480)
            list.view.layoutIfNeeded()
            return list
        }
        let first = open()
        let reopened = open(time: 1_150)
        #expect(first.rowMeasurementsForTesting == 30)
        #expect(reopened.rowMeasurementsForTesting == 0)
        func firstNote(_ list: AttentionListController) throws -> NeedsYouNoteView {
            let scroll = try #require(list.view.accessibilityElements?.last as? UIScrollView)
            return try #require(scroll.subviews.first?.accessibilityElements?.compactMap { $0 as? NeedsYouNoteView }.first)
        }
        let earlier = try firstNote(first)
        let later = try firstNote(reopened)
        #expect(earlier.frame == later.frame)
        #expect(earlier.accessibilityLabel == "Review release 1?, now")
        #expect(later.accessibilityLabel == "Review release 1?, 2m")

        let revision = "Review the updated release draft after you have checked all of the verification notes and the deployment schedule?"
        model.otherAsks[0] = request(1, question: revision)
        let revised = open()
        #expect(revised.rowMeasurementsForTesting == 1)
        let row = try firstNote(revised)
        #expect(row.accessibilityLabel == "\(revision), now")
        #expect(row.frame.height > earlier.frame.height)
        #expect(open(width: 320).rowMeasurementsForTesting == 30)
        #expect(open(width: 320, category: .accessibilityExtraLarge).rowMeasurementsForTesting == 30)
        #expect(open(width: 320, category: .accessibilityExtraLarge).rowMeasurementsForTesting == 0)
    }

    @Test func bellAccessibilityAndRenderMatrix() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.keyWindow)
        let size = window.bounds.size
        let geometry = "\(Int(size.width))x\(Int(size.height))"
        let reviewSelection = ProcessInfo.processInfo.environment["ALFONSO_WRITE_BELL_REVIEW"]
        try #require(["402x874", "820x1180", "1180x820"].contains(geometry))
        let previous = window.rootViewController
        let previousStyle = window.overrideUserInterfaceStyle
        defer {
            window.rootViewController = previous
            window.overrideUserInterfaceStyle = previousStyle
            window.traitOverrides.remove(UITraitPreferredContentSizeCategory.self)
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            for state in State.allCases {
                let categories: [UIContentSizeCategory] = [.large, .accessibilityExtraLarge]
                for category in categories {
                    window.traitOverrides.preferredContentSizeCategory = category
                    let stem = "\(state.rawValue)-\(geometry)-\(style == .light ? "light" : "dark")"
                        + (category == .large ? "" : "-axl")
                    try await capture(state, named: stem, in: window, writesReview: reviewSelection == "1" || reviewSelection == state.rawValue)
                }
            }
        }
    }

    private func capture(_ state: State, named name: String, in window: UIWindow, writesReview: Bool) async throws {
        let note = AgentPagePresentation.NeedsYouItem(source: .ask(requestID: "ask"),
            question: "Ship the release today, or wait for the last review?", options: [],
            isBlocking: true, isHardToUndo: true, raisedAtMs: 4_102_444_800_000, byline: "Ada asks")
        let approval = AgentPagePresentation.NeedsYouItem(source: .consent(cardKey: "approval"),
            question: "Allow access to the release repository?", options: [],
            isBlocking: false, isHardToUndo: false, raisedAtMs: 4_102_444_800_000, byline: "Ada · Releases")
        let unreadable = AgentPagePresentation.NeedsYouItem(source: .unreadable(key: "future"),
            question: AgentPagePresentation.unreadableAskQuestion, options: [],
            isBlocking: false, isHardToUndo: false, raisedAtMs: nil)
        let presenter = UIViewController()
        presenter.view.backgroundColor = AgentPagePalette.UIColors.paper
        window.rootViewController = presenter
        window.layoutIfNeeded()
        switch state {
        case .boardAsk, .boardApproval, .boardUnreadable:
            let item = state == .boardAsk ? note : state == .boardApproval ? approval : unreadable
            let cell = AgentBoardCell(frame: CGRect(x: 16, y: window.safeAreaInsets.top + 16,
                                                   width: window.bounds.width - 32, height: 155))
            presenter.view.addSubview(cell)
            cell.layoutIfNeeded()
            let question = BellDrawing.prose(item.question, project: nil, font: BellDrawing.question,
                                             color: AgentPagePalette.UIColors.ink, underlined: true)
            cell.showNote(.init(item: item, question: question, age: item.opens ? "now" : nil),
                          before: 0, width: cell.bounds.width, height: 155, open: { _ in })
        default:
            let fixture = try await models(state, note: note, approval: approval, unreadable: unreadable)
            let content: UIViewController
            if state == .mute {
                // The historical capture mounted the mute content directly,
                // without its SwiftUI presenter applying the fitted detent.
                content = NoticeMuteSheet(row: try #require(fixture.store.notices.first), senderName: "Ada",
                                          store: fixture.store, fitsContent: false)
            } else {
                let account = state == .account ? try Self.accountFixture() : nil
                content = AttentionSheetController(model: fixture.model, environment: fixture.environment,
                    activity: UserActivityMonitor(), sceneState: .foregroundActive, account: account)
            }
            await withCheckedContinuation { continuation in
                presenter.present(content, animated: false) { continuation.resume() }
            }
        }
        try await Task.sleep(for: .milliseconds(250))
        window.layoutIfNeeded()
        let capture = writesReview ? try UIKitComparison.capture(window)
            : UIKitComparison.Capture(png: Data(), accessibility: UIKitComparison.accessibility(in: window))
        #expect(!capture.accessibility.isEmpty, "No accessibility for \(name)")
        assertVisibleControlsHit(in: presenter.presentedViewController?.view ?? presenter.view, window: window, state: name)
        let review = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("diff"),
            referencePNGFolder: Self.artifacts.appendingPathComponent("before"))
        let differences = try UIKitComparison.compare(window, referenceIn: Self.references, named: name,
                                                      review: writesReview ? review : nil, capture: capture)
        #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
        if writesReview {
            let after = UIKitComparison.ReviewArtifacts(folder: Self.artifacts.appendingPathComponent("after"))
            try after.writeReferencePNG(capture.png, named: name)
            try capture.writeAccessibility(to: after.folder, named: name)
        } else if !differences.isEmpty {
            let reference = try UIKitComparison.readAccessibility(from: Self.references, named: name)
            for (old, new) in zip(reference, capture.accessibility) where !new.differences(from: old).isEmpty {
                print("Bell frame \(name) \(old.label ?? "?"): \(old.frame ?? .zero) → \(new.frame ?? .zero)")
            }
        }
        if presenter.presentedViewController != nil {
            await withCheckedContinuation { continuation in
                presenter.dismiss(animated: false) { continuation.resume() }
            }
        }
    }

    private func assertVisibleControlsHit(in root: UIView, window: UIWindow, state: String) {
        func drawnLabel(_ title: String, in view: UIView) -> UILabel? {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            if let label = view as? UILabel, label.text == title { return label }
            return view.subviews.lazy.compactMap { drawnLabel(title, in: $0) }.first
        }
        func verify(_ view: UIView, within visible: CGRect) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let frame = view.convert(view.bounds, to: window)
            let center = CGPoint(x: frame.midX, y: frame.midY)
            if let control = view as? UIControl, control.isEnabled, control.isAccessibilityElement,
               control.accessibilityTraits.contains(.button), visible.contains(center) {
                let hit = window.hitTest(center, with: nil)
                let reached = if control is NeedsYouNoteView { hit === control || hit is BellProseView }
                    else { hit === control || hit?.isDescendant(of: control) == true }
                #expect(reached,
                        "\(state) \(control.accessibilityLabel ?? "control") is covered at \(center) by \(hit.map { String(describing: type(of: $0)) } ?? "nil")")
                // At the default Dynamic Type size these titles draw on one
                // line. A correct accessibility label alone won't catch a
                // visibly truncated or unexpectedly wrapped title.
                if !state.hasSuffix("-axl"), let title = control.accessibilityLabel,
                   ["Notices", "Notices about Release checks from Ada", "All notices from Ada"].contains(title) {
                    let label = drawnLabel(title, in: control)
                    #expect(label != nil, "\(state) should draw \(title)")
                    if let label, let font = label.font {
                        let naturalWidth = (title as NSString).size(withAttributes: [.font: font]).width
                        #expect(label.bounds.width + 0.25 >= naturalWidth, "\(state) clips \(title)")
                        #expect(label.bounds.height <= control.bounds.height, "\(state) wraps \(title) beyond its row")
                    }
                }
            }
            let childVisible = view.clipsToBounds ? visible.intersection(frame) : visible
            guard !childVisible.isNull else { return }
            for child in view.subviews { verify(child, within: childVisible) }
        }
        verify(root, within: window.bounds)
    }

    private static func accountFixture() throws -> DeviceApprovalScreenModel {
        let center = DeviceApprovalHarness.center(service: FakeDeviceApprovalService(), signer: try SoftwareDeviceApprovalSigner.vectors())
        center.model.actionKey = .successorRequired
        return DeviceApprovalScreenModel(center: center)
    }

    private func models(_ state: State, note: AgentPagePresentation.NeedsYouItem,
                        approval: AgentPagePresentation.NeedsYouItem, unreadable: AgentPagePresentation.NeedsYouItem) async throws
        -> (model: AttentionModel, environment: AppEnvironment, store: NoticeStore) {
        let defaults = try #require(UserDefaults(suiteName: "bell-reference"))
        let model = AttentionModel(defaults: defaults)
        model.order = .oldestFirst
        model.tab = switch state {
        case .approvals, .emptyApprovals: .approvals
        case .asks, .emptyAsks: .asks
        case .notices, .opened, .muted, .mute, .emptyNotices, .failed, .missingNotices: .notices
        default: .all
        }
        let now: Int64 = 4_102_444_800_000
        let baseNotice = try NoticeTestData.row(id: 10, updated: now, title: "Release validation failed")
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(baseNotice)) as? [String: Any])
        fields["body"] = "The release has not been published.\n\nThe payment retry needs review before work can continue. The build results are available to read."
        fields["severity"] = "urgent"
        fields["prefixLabel"] = "Release checks"
        fields["attachments"] = [["url": "https://builds.example.test/releases/1", "title": "Build results"],
                                 ["path": "/projects/example/Release notes.txt"]]
        let urgent = try JSONDecoder().decode(UserNotice.self, from: NoticeTestData.bytes(fields))
        let resolved = try NoticeTestData.row(id: 8, updated: now, state: "resolved", system: true, title: "Nightly backup recovered")
        let quiet = try NoticeTestData.row(id: 7, updated: now, state: "read", title: "Review notes are ready")
        let mute = NoticeMute(muteId: 1, senderKind: "agent", senderId: "ada", senderName: "Ada", prefix: "release", until: nil)
        let empty = [State.emptyAll, .emptyApprovals, .emptyAsks, .emptyNotices, .failed, .missingNotices].contains(state)
        let page = try NoticeTestData.page(empty ? [] : state == .readOnly ? [quiet] : [urgent, resolved, quiet],
            cursor: state == .notices ? "more" : nil, mutes: [.muted, .notices].contains(state) ? [mute] : [])
        let client = NoticeTestClient(page: state == .failed ? Data("[]".utf8) : page)
        let store = NoticeStore(computers: [.init(id: "bell-reference", name: "Studio", client: client)])
        await store.refresh()
        if state != .missingNotices { model.notices = store }
        model.unreadNoticeCount = store.unread.count
        if state == .opened { store.opened = store.notices.first?.id }
        if state == .muted { model.showsMutedNotices = true }
        if state == .all {
            model.update(problems: [.init(computerKey: "studio", computerName: "Studio", kind: .notAnswering,
                                          since: Date(timeIntervalSince1970: 4_102_444_800))])
            store.sentence = "Couldn't dismiss this notice. Try again."
        }
        if !empty && state != .readOnly {
            model.approvals = [approval]
            model.askGroups = [.init(agentID: "ada", name: "Ada", items: [note])]
            model.otherAsks = [unreadable]
        }
        let environment = AppEnvironment(managementClient: client, transportDescription: "Fixture",
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
            localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            pairingStateStore: InMemoryPairingStateStore(paired: true))
        return (model, environment, store)
    }
}
