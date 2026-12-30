import Observation
import UIKit

/// The glass controls and scrollable agent shortcuts alongside the iPad desk.
final class PadAgentRail: UIViewController {
    private let chrome: PadShellChrome
    private let openAgent: (String) -> Void
    private let menu: UIVisualEffectView
    private let overview: UIVisualEffectView
    private let bell: UIVisualEffectView
    private let settings: UIVisualEffectView
    private let scroll = UIScrollView()
    private let divider = UIView()
    private var badges: [UIView] = []
    private var agents: [PadFocusableButton] = []
    private var previousItems: [DockItem] = []
    private var previousFocus: String?
    private var previousBell: Int?
    private var minimumTop: CGFloat = 0
    private var tracking = false

    init(chrome: PadShellChrome, openMenu: @escaping () -> Void, openGrid: @escaping () -> Void,
         openAgent: @escaping (String) -> Void, openBell: @escaping () -> Void, openSettings: @escaping () -> Void) {
        self.chrome = chrome
        self.openAgent = openAgent
        menu = Self.icon("line.3.horizontal", label: String(localized: .Home.menu), action: openMenu)
        overview = Self.icon("square.grid.2x2", label: String(localized: .Home.deskAllFonsos), action: openGrid)
        bell = Self.icon("bell", label: String(localized: .Home.bellTitle), action: openBell)
        settings = Self.icon("gearshape", label: String(localized: .Home.menuSettings), action: openSettings)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.bubble
        divider.backgroundColor = PaperPalette.hairline
        divider.isUserInteractionEnabled = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        for child in [menu, overview, scroll, bell, settings, divider] { view.addSubview(child) }
        view.accessibilityElements = [menu, overview, scroll, bell, settings]
        refresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let x = (view.bounds.width - 44) / 2
        let top = safe.minY + max(8, minimumTop)
        let end = safe.maxY - 8
        menu.frame = CGRect(x: x, y: top, width: 44, height: 44)
        overview.frame = CGRect(x: x, y: top + 52, width: 44, height: 44)
        settings.frame = CGRect(x: x, y: end - 44, width: 44, height: 44)
        bell.frame = CGRect(x: x, y: end - 96, width: 44, height: 44)
        scroll.setFrameKeepingBounce(CGRect(x: 0, y: top + 104, width: view.bounds.width, height: max(0, end - top - 208)))
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: agents.isEmpty ? 0 : CGFloat(agents.count) * 57 - 1)
        for (index, button) in agents.enumerated() {
            button.frame = CGRect(x: (scroll.bounds.width - 52) / 2, y: 2 + CGFloat(index) * 57, width: 52, height: 52)
        }
        let pixel = 1 / max(1, traitCollection.displayScale)
        divider.frame = CGRect(x: view.bounds.width - pixel, y: 0, width: pixel, height: view.bounds.height)
    }

    private func refresh() {
        if tracking { draw(); return }
        tracking = true
        withObservationTracking {
            draw()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.tracking = false
                self?.refresh()
            }
        }
    }

    private func draw() {
        minimumTop = chrome.railMinimumTop
        let items = chrome.fleet
        let focus = chrome.focusedID
        let count = chrome.bellCount
        let grid = chrome.gridSelected
        let gridButton = overview.contentView.subviews.first
        gridButton?.accessibilityTraits = grid ? [.button, .selected] : .button
        if previousItems != items || previousFocus != focus {
            previousItems = items
            previousFocus = focus
            agents.forEach { $0.removeFromSuperview() }
            agents = items.map { item in
                let portrait = MenuFurnitureLayout.face(item.avatar, size: 44, quiet: item.quietMark).make()
                portrait.frame = CGRect(x: 4, y: 4, width: 44, height: 44)
                portrait.isUserInteractionEnabled = false
                let button = PadFocusableButton(type: .custom)
                button.layer.cornerRadius = 26
                button.accessibilityLabel = item.spokenName
                button.accessibilityValue = [item.waitingCount > 0 ? String(localized: .Home.deskWaitingCount(waiting: item.waitingCount)) : nil, item.quietMark?.name]
                    .compactMap { $0 }.joined(separator: ", ")
                button.addSubview(portrait)
                if focus == item.agentID {
                    button.accessibilityTraits.insert(.selected)
                    button.registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (button: PadFocusableButton, _) in
                        Self.selectionEdge.apply(to: button.layer, traits: button.traitCollection)
                    }
                    Self.selectionEdge.apply(to: button.layer, traits: button.traitCollection)
                }
                if item.waitingCount > 0 { button.addSubview(Self.badge(item.waitingCount, blocking: item.isBlocking, trailing: 52)) }
                button.addAction(UIAction { [weak self] _ in self?.openAgent(item.agentID) }, for: .touchUpInside)
                button.onFocus = { [weak scroll, weak button] in
                    guard let button else { return }
                    scroll?.scrollRectToVisible(button.frame, animated: false)
                }
                scroll.addSubview(button)
                return button
            }
            scroll.accessibilityElements = agents
        }
        if previousBell != count {
            previousBell = count
            badges.forEach { $0.removeFromSuperview() }
            badges = []
            bell.contentView.subviews.first?.accessibilityValue = count > 0 ? "\(count)" : ""
            if count > 0 {
                let badge = Self.badge(count, blocking: false, trailing: 44)
                bell.contentView.addSubview(badge)
                badges.append(badge)
            }
        }
        view.setNeedsLayout()
    }

    private static let selectionEdge = PaperBorder(width: 1.5, color: PaperPalette.ink)

    private static func icon(_ symbol: String, label: String, action: @escaping () -> Void) -> UIVisualEffectView {
        let view = PadGlassControls.glass()
        let button = PadGlassControls.button(symbol, label: label, action: action)
        button.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        view.contentView.addSubview(button)
        view.accessibilityElements = [button]
        return view
    }

    private static func badge(_ count: Int, blocking: Bool, trailing: CGFloat) -> UIView {
        let label = PaperText.label("\(count)", color: PaperPalette.onAmber)
        label.font = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold)
        label.textAlignment = .center
        label.numberOfLines = 1
        label.isAccessibilityElement = false
        label.isUserInteractionEnabled = false
        label.backgroundColor = blocking ? PaperPalette.brick : PaperPalette.amber
        let width = max(16, ceil(label.intrinsicContentSize.width) + 6)
        label.frame = CGRect(x: trailing - width, y: 0, width: width, height: 16)
        label.layer.cornerRadius = 8
        label.clipsToBounds = true
        let edge = PaperBorder(width: 1, color: PaperPalette.paper)
        label.registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (label: UILabel, _) in
            edge.apply(to: label.layer, traits: label.traitCollection)
        }
        edge.apply(to: label.layer, traits: label.traitCollection)
        return label
    }
}

@MainActor
enum PadGlassControls {
    static func glass() -> UIVisualEffectView {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let view = UIVisualEffectView(effect: effect)
        view.cornerConfiguration = .capsule()
        return view
    }

    static let symbolSize = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)

    static func button(_ symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
        let button = UIButton(type: .custom)
        button.setImage(UIImage(systemName: symbol, withConfiguration: symbolSize), for: .normal)
        button.tintColor = PaperPalette.ink
        button.accessibilityLabel = label
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }
}

/// A card or shortcut can receive VoiceOver focus before it is visible.
final class PadFocusableButton: UIButton {
    var onFocus: (() -> Void)?

    override func accessibilityElementDidBecomeFocused() {
        super.accessibilityElementDidBecomeFocused()
        onFocus?()
    }
}
