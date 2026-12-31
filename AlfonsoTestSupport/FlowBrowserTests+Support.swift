import Testing
import UIKit
@testable import Alfonso

@MainActor
final class TestPage {
    static var firstReminder: String {
        let now = FlowBrowserFixture.now
        let dates = FlowDateText(now: now, zoneID: FlowBrowserFixture.zone)
        return "Remind MO at \(dates.namePart(FlowBrowserFixture.ms(now) + 3_600_000))"
    }

    let client: FlowBrowserFixture
    let window: UIWindow
    let page: FlowsPage
    let navigation: UINavigationController
    private weak var previous: UIWindow?
    private var templates: Task<Void, Never>?

    /// `isStillReading`: the page shows before the computers have given their templates.
    convenience init(client: FlowBrowserFixture, style: UIUserInterfaceStyle = .light, category: UIContentSizeCategory = .large,
                     size: CGSize? = nil, others: KeyValuePairs<String, FlowBrowserFixture> = [:], isStillReading: Bool = false,
                     now: Date = FlowBrowserFixture.now, avatar: @escaping (String?) -> UIImage? = { _ in nil }) async throws {
        let computer = FlowsModel.Computer(id: "studio", name: "Studio", client: client)
        try await self.init(computers: [computer] + others.map { FlowsModel.Computer(id: $0.key, name: $0.key, client: $0.value) }, client: client,
                            agents: FlowBrowserFixture.agentIDs.map { FlowsAgentChoice(id: $0, name: $0, computerID: "studio") },
                            zone: FlowBrowserFixture.zone, style: style, category: category, size: size, isStillReading: isStillReading, now: now, avatar: avatar)
    }

    /// The made-up lists of the design's pictures, at the size of an iPhone.
    convenience init(pictures state: AutomationPictures.State, style: UIUserInterfaceStyle, category: UIContentSizeCategory,
                     avatar: @escaping (String?) -> UIImage?) async throws {
        try await self.init(computers: [.init(id: "studio", name: "Studio", client: AutomationPictures(state))], client: FlowBrowserFixture(),
                            agents: AutomationPictures.fonsos.map { FlowsAgentChoice(id: $0, name: $0.capitalized, computerID: "studio") },
                            zone: AutomationPictures.zone, style: style, category: category, size: CGSize(width: 402, height: 874),
                            isStillReading: false, now: AutomationPictures.now, avatar: avatar)
    }

    private init(computers: [FlowsModel.Computer], client: FlowBrowserFixture, agents: [FlowsAgentChoice], zone: String, style: UIUserInterfaceStyle,
                 category: UIContentSizeCategory, size: CGSize?, isStillReading: Bool, now: Date, avatar: @escaping (String?) -> UIImage?) async throws {
        self.client = client
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = FlowsModel(computers: computers)
        let catalog = FlowCatalog()
        await model.refresh()
        let reading = Task { await catalog.refresh(computers) }
        templates = reading
        if !isStillReading { await reading.value }
        let clock = MenuPageClock(now: { now }, sleep: { _ in try await Task.sleep(for: .seconds(600)) })
        page = FlowsPage(model: model, agents: agents, sceneState: .foregroundInactive, avatar: avatar, zoneID: { zone }, catalog: catalog, clock: clock)
        navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size ?? scene.effectiveGeometry.coordinateSpace.bounds.size)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        page.setBar("Automations")
        previous = scene.keyWindow
        do { try await AppearanceProbe().show(navigation, in: window) }
        catch { close(); throw error }
    }

    var top: UIViewController? { navigation.topViewController }
    var sheet: FlowSheet? { top?.presentedViewController as? FlowSheet }
    /// The page that lies over the others.
    var front: MenuScrollPage? { sheet?.presentedViewController as? MenuScrollPage ?? sheet ?? top as? MenuScrollPage }

    var visibleViews: [UIView] {
        func views(_ view: UIView, clip: CGRect) -> [UIView] {
            guard !view.isHidden, view.alpha > 0.01 else { return [] }
            let frame = view.convert(view.bounds, to: window)
            let visible = frame.intersection(clip)
            guard !visible.isEmpty else { return [] }
            return [view] + view.subviews.flatMap { views($0, clip: view.clipsToBounds ? visible : clip) }
        }
        return views(window, clip: window.bounds)
    }

    var labels: [String] {
        window.layoutIfNeeded()
        return UIKitComparison.accessibility(in: window).compactMap(\.label)
    }

    func button(_ title: String, prefix: Bool = false) throws -> UIButton {
        window.layoutIfNeeded()
        return try #require(findButton(title, prefix: prefix), "Missing button \(title): \(labels)")
    }

    private func findButton(_ title: String, prefix: Bool) -> UIButton? {
        visibleViews.compactMap { $0 as? UIButton }.first {
            let label = $0.accessibilityLabel ?? $0.currentTitle ?? ""
            return (prefix ? label.hasPrefix(title) : label == title) && hits($0)
        }
    }

    private func hits(_ control: UIControl) -> Bool {
        let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        return window.hitTest(point, with: nil)?.isDescendant(of: control) == true
    }

    func checkHit(_ control: UIControl) throws {
        let center = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
        let hit = try #require(window.hitTest(center, with: nil))
        try #require(hit.isDescendant(of: control), "A tap did not reach \(control.accessibilityLabel ?? "the control")")
    }

    func tap(_ title: String, prefix: Bool = false) throws {
        let control = try button(title, prefix: prefix)
        try checkHit(control)
        control.sendActions(for: .touchUpInside)
        window.layoutIfNeeded()
    }

    func wait(_ condition: () async -> Bool) async throws {
        func ready() async -> Bool {
            window.layoutIfNeeded()
            guard navigation.transitionCoordinator == nil else { return false }
            var controller = top
            while let current = controller {
                guard current.transitionCoordinator == nil, !current.isBeingPresented, !current.isBeingDismissed else { return false }
                controller = current.presentedViewController
            }
            return await condition()
        }
        for _ in 0..<120 {
            if await ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(await ready(), "The page did not reach the expected state: \(labels)")
    }

    func scrollToEnd() {
        guard let scroll = front?.scroll else { return }
        let y = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        scroll.layoutIfNeeded()
    }

    func reveal(_ title: String, prefix: Bool, topAligned: Bool = false) throws {
        guard let scroll = front?.scroll else { return }
        let end = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        for offset in stride(from: CGFloat(0), through: end + 1, by: max(1, scroll.bounds.height / 3)) {
            scroll.setContentOffset(CGPoint(x: 0, y: min(offset, end)), animated: false)
            scroll.layoutIfNeeded()
            if let button = findButton(title, prefix: prefix) {
                if topAligned {
                    let top = button.convert(button.bounds, to: scroll).minY
                    scroll.setContentOffset(CGPoint(x: 0, y: min(top - 8, end)), animated: false)
                }
                return
            }
        }
        scrollToEnd()
        try checkHit(button(title, prefix: prefix))
    }

    func openTemplates() async throws {
        scrollToEnd()
        try tap("What Fonsos can set up")
        try await wait { self.top is AutomationTemplatesPage }
    }

    /// The one that ACE's persona turned off. It stands last on the page of its kind.
    func openTidyOfACE() async throws {
        try tap("Tidy this Fonso's board,", prefix: true)
        try await wait { self.top is AutomationKindPage }
        try reveal("Tidy ACE's board", prefix: true)
        try tap("Tidy ACE's board", prefix: true)
        try await wait { self.sheet != nil && self.labels.contains { $0.hasPrefix("Turned off for ACE") } && self.labels.contains("All runs") }
    }

    func closeSheet() async throws {
        let shown = try #require(sheet)
        try tap("Close")
        try await wait { self.sheet == nil && shown.presentingViewController == nil && shown.transitionCoordinator == nil }
    }

    func close() {
        templates?.cancel()
        window.isHidden = true
        previous?.makeKey()
    }
}
