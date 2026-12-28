import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The New plan sheet and its two ways in, hosted in a window at a phone's
/// width and checked for fit, reachable actions and hit-testing in each
/// state. With `MOCK_RENDER_DIR` set, each state is also saved as a review
/// picture under `next-plan-phone/`.
@MainActor @Suite(.serialized)
struct NextPlanSheetRenderTests {
    private static let canvas = CGSize(width: 393, height: 852)

    private struct Plate {
        let name: String
        let pending: [Data]
        var busy = false
        var style = UIUserInterfaceStyle.light
        var category = UIContentSizeCategory.large
        var expand: String? = nil
        var actions: [String]
        var state: NextPlanSheetContent.State = .plan
    }

    private static func plates() throws -> [Plate] {
        let supported = try NextPlanSamples.pendingBody("pending-tool-schema", changing: ["next_view_supported": true])
        let unsupported = try NextPlanSamples.pendingBody("pending-tool-schema")
        let text = try NextPlanSamples.body(
            try NextPlanSamples.flush("pending-tools-and-text").reply, .runnerHeadPendingChanges)
        let both = ["next-plan-apply-reduction", "next-plan-apply-now"]
        return [
            Plate(name: "03-sheet-deadline-idle", pending: [supported], actions: both),
            Plate(name: "04-sheet-instruction-expanded", pending: [text], expand: "next-plan-row-instruction-0",
                  actions: ["next-plan-apply-next-message"]),
            Plate(name: "05-sheet-internal-no-deadline", pending: [try NextPlanSamples.pendingBody(
                "pending-facts-only", changing: ["next_view_at_ms": NSNull(), "next_view_supported": true])], actions: both),
            Plate(name: "06-sheet-scheduled", pending: [try NextPlanSamples.pendingBody("pending-next-view")],
                  actions: ["next-plan-apply-now"]),
            Plate(name: "07-sheet-busy-tools", pending: [supported], busy: true, actions: both),
            Plate(name: "08-sheet-next-message", pending: [try NextPlanSamples.pendingBody(
                "pending-next-view", changing: ["apply_mode": "next_run", "applies": "rebuild"])], actions: []),
            Plate(name: "09-sheet-no-pending-change", pending: [try NextPlanSamples.pendingBody("pending-none")],
                  actions: [], state: .latest),
            Plate(name: "10-sheet-unreadable", pending: [], actions: ["next-plan-retry"], state: .unreadable),
            Plate(name: "11-sheet-deadline-dark", pending: [supported], style: .dark, actions: both),
            Plate(name: "12-sheet-largest-text-actions", pending: [supported],
                  category: .accessibilityExtraExtraExtraLarge, actions: both),
            Plate(name: "13-sheet-unsupported-pre-tap", pending: [unsupported], actions: ["next-plan-apply-next-message"]),
            Plate(name: "14-sheet-unsupported-busy-dark", pending: [unsupported], busy: true, style: .dark,
                  actions: ["next-plan-apply-next-message"]),
            Plate(name: "15-sheet-unsupported-largest-text", pending: [unsupported],
                  category: .accessibilityExtraExtraExtraLarge, actions: ["next-plan-apply-next-message"]),
            Plate(name: "16-sheet-scheduled-largest-text-dark", pending: [try NextPlanSamples.pendingBody("pending-next-view")],
                  style: .dark, category: .accessibilityExtraExtraExtraLarge, actions: ["next-plan-apply-now"]),
        ]
    }

    @Test func everySheetStateFitsAndItsActionsCanBeTapped() async throws {
        let output = try TestRenders.folder("next-plan-phone")
        let (window, restore) = try Self.window()
        defer { restore() }
        let host = UIViewController()
        host.view.backgroundColor = PaperPalette.sunken
        try await AppearanceProbe().show(host, in: window)
        for plate in try Self.plates() {
            window.overrideUserInterfaceStyle = plate.style
            window.traitOverrides.preferredContentSizeCategory = plate.category
            let client = NextPlanFakeClient()
            client.pending = plate.pending
            let model = NextPlanModel(row: try NextPlanModelTestsHelpers.row(busy: plate.busy), client: client)
            let sheet = NextPlanSheet(model: model)
            await withCheckedContinuation { done in host.present(sheet, animated: false) { done.resume() } }
            // Presentation can finish before the model's read has been drawn.
            let drawn = plate.state == .plan ? "next-plan-intro" : "next-plan-message"
            try #require(await NextPlanModelTestsHelpers.eventually {
                sheet.viewIfLoaded?.window != nil && model.content().state != .loading && !model.refreshing
                    && !sheet.isBeingPresented && sheet.transitionCoordinator == nil
                    && Self.views(in: sheet.view).contains { $0.accessibilityIdentifier == drawn }
            }, "\(plate.name) did not load")
            #expect(model.content().state == plate.state, "\(plate.name)")
            window.layoutIfNeeded()
            if let expand = plate.expand {
                let row = try #require(Self.views(in: sheet.view).compactMap { $0 as? UIControl }
                    .first { $0.accessibilityIdentifier == expand }, "\(plate.name): no \(expand)")
                row.sendActions(for: .touchUpInside)
                window.layoutIfNeeded()
                let texts = Self.views(in: sheet.view).compactMap { ($0 as? UILabel)?.text }
                #expect(texts.contains("\u{2212} Old instruction."))
                #expect(texts.contains("+ New instruction."))
            }
            sheet.view.layoutIfNeeded()
            if plate.category.isAccessibilityCategory { Self.scrollToEnd(sheet.view) }
            try Self.validate(sheet.view, in: window, actions: plate.actions, name: plate.name)
            #expect(client.flushes.isEmpty, "opening sends nothing")
            if let output { try Self.write(window, named: plate.name, output: output) }
            await withCheckedContinuation { done in sheet.dismiss(animated: false) { done.resume() } }
            #expect(await NextPlanModelTestsHelpers.eventually { host.presentedViewController == nil })
            #expect(model.read == .notRead, "closing drops the plan")
            #expect(client.flushes.isEmpty, "closing sends nothing")
        }
    }

    /// The creature panel over a chat, with its New plan row between the
    /// model and the context, and Details → Setup with the row last in Runs on.
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func theTwoWaysInShowTheRow(style: UIUserInterfaceStyle) async throws {
        let output = try TestRenders.folder("next-plan-phone")
        let suffix = style == .dark ? "-dark" : ""
        let (window, restore) = try Self.window()
        defer { restore() }
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = .large

        let controller = CreaturePanelMockViewController(head: .runner, state: .rest)
        try await AppearanceProbe().show(controller, in: window)
        try #require(await NextPlanModelTestsHelpers.eventually { controller.isReady }, "The creature mock did not become ready.")
        controller.field.placeholder = "Message ALE"
        let presenter = try #require(controller.presenter)
        let (sample, choices) = try CreaturePanelMock.content(for: .runner)
        var content = sample
        let pick = HeadModelPick(provider: "anthropic", model: "claude-sonnet-4-6", serviceTier: "standard")
        content.topRow = .switchable(pick)
        content.names[pick.modelID] = ModelNameAnswer(name: "Claude Sonnet 4.6", provider: "Anthropic", variant: nil)
        content.pendingChange = false
        content.note = nil
        content.modelCaption = .none
        content.nextPlan = "Waiting"
        presenter.update(content: content, choices: choices)
        presenter.open(animated: false)
        window.layoutIfNeeded()
        presenter.panel.layoutIfNeeded()
        let row = presenter.panel.nextPlanRow
        #expect(!row.isHidden)
        #expect(row.bounds.height == 44)
        #expect(row.frame.minY > presenter.panel.modelButton.frame.maxY)
        #expect(presenter.panel.contextHeader.frame.minY >= row.frame.maxY)
        #expect(presenter.panel.pendingLabel.isHidden)
        #expect(window.bounds.contains(row.convert(row.bounds, to: window)))
        let hit = window.hitTest(row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: window), with: nil)
        #expect(hit === row || hit?.isDescendant(of: row) == true)
        if let output { try Self.write(window, named: "01-creature-panel-over-chat" + suffix, output: output) }
        presenter.close(animated: false)

        let (setupWindow, restoreSetup) = try Self.window()
        defer { restoreSetup() }
        setupWindow.overrideUserInterfaceStyle = style
        setupWindow.traitOverrides.preferredContentSizeCategory = .large
        let setup = NextPlanSetupPage()
        try await AppearanceProbe().show(setup, in: setupWindow)
        setup.view.layoutIfNeeded()
        let plan = Self.views(in: setup.view).compactMap { $0 as? UIControl }.filter {
            $0.accessibilityLabel == "New plan" && $0.accessibilityValue == "Waiting"
        }
        #expect(plan.count == 1)
        let entry = try #require(plan.first)
        #expect(entry.bounds.height >= 44)
        #expect(setupWindow.bounds.contains(entry.convert(entry.bounds, to: setupWindow)))
        entry.sendActions(for: .touchUpInside)
        #expect(setup.opened == 1)
        if let output { try Self.write(setupWindow, named: "02-details-setup-entry" + suffix, output: output) }
    }

    // MARK: - Helpers

    private static func window() throws -> (UIWindow, () -> Void) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: canvas)
        return (window, {
            window.isHidden = true
            previous?.makeKey()
        })
    }

    private static func views(in view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { views(in: $0) }
    }

    private static func scrollToEnd(_ root: UIView) {
        guard let scroll = views(in: root).compactMap({ $0 as? UIScrollView })
            .first(where: { $0.accessibilityIdentifier == "next-plan-scroll" }) else { return }
        scroll.layoutIfNeeded()
        let bottom = max(-scroll.adjustedContentInset.top,
                         scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        scroll.layoutIfNeeded()
    }

    /// Every label fits its frame; every expected action is on screen, at
    /// least 44 points, hit by a tap at its middle, and stacked actions share
    /// one width.
    private static func validate(_ root: UIView, in window: UIWindow, actions: [String], name: String) throws {
        let all = views(in: root)
        for label in all.compactMap({ $0 as? UILabel }) where !label.isHidden && label.window != nil && label.bounds.width > 0 {
            let fit = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
            #expect(fit.height <= label.bounds.height + 2, "\(name): text does not fit: \(label.text ?? "")")
        }
        let buttons = all.compactMap { $0 as? PaperButton }.filter { $0.window != nil && !$0.isHidden }
        let shown = buttons.compactMap(\.accessibilityIdentifier).filter { $0.hasPrefix("next-plan-") }
        #expect(shown == actions, "\(name)")
        for button in buttons where button.accessibilityIdentifier?.hasPrefix("next-plan-") == true {
            let frame = button.convert(button.bounds, to: window)
            #expect(window.bounds.contains(frame), "\(name): \(button.title) is off screen at \(frame)")
            #expect(frame.width >= 44 && frame.height >= 44, "\(name): \(button.title)")
            let hit = window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
            #expect(hit === button || hit?.isDescendant(of: button) == true,
                    "\(name): \(button.title) can't be hit; the tap reaches \(String(describing: hit))")
        }
        let stacked = buttons.filter { $0.accessibilityIdentifier?.hasPrefix("next-plan-apply") == true }
        if stacked.count == 2 {
            #expect(abs(stacked[0].bounds.width - stacked[1].bounds.width) < 0.5, "\(name): equal widths")
        }
    }

    private static func write(_ window: UIWindow, named name: String, output: URL) throws {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        format.preferredRange = .standard
        var drawn = false
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(drawn)
        try data.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
    }
}

/// Details → Setup's Runs on card as the Details page draws it, with the New
/// plan row the fleet's plan adds.
@MainActor
private final class NextPlanSetupPage: MenuScrollPage {
    private(set) var opened = 0
    override var sides: CGFloat { 20 }
    override var topPadding: CGFloat { 12 }
    override var bottomPadding: CGFloat { 40 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar("Details")
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let title = MenuBox.text("ALE", PaperText.font(24, weight: .semibold, design: .rounded),
                                 PaperPalette.ink, width: width, header: true)
        let tabs = MenuBox(size: CGSize(width: width, height: 44)) {
            let control = UISegmentedControl(items: DetailsTab.allCases.map(\.title))
            control.selectedSegmentIndex = DetailsTab.allCases.firstIndex(of: .setup) ?? 1
            return control
        }
        let content = HarnessMoveDetailsContent(harness: "OpenCode", model: "Claude Sonnet 4.6")
        let rows = DetailsTabRows(width: width, category: category, scale: max(1, traitCollection.displayScale))
        guard let setup = rows.setup(content, nextPlan: "Waiting", open: {}, openPlan: { [weak self] in
            self?.opened += 1
        }) else { return [] }
        return [title.inset(bottom: 12), tabs.inset(bottom: 24), setup]
    }
}
