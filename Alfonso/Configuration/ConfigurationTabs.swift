import UIKit

/// The page's tabs, in the desktop's order.
enum ConfigurationTab: String, CaseIterable, Sendable {
    case tools, flows, skills, workers, plugins, abilities, memory

    var title: String {
        switch self {
        case .tools: String(localized: .Configuration.makeupTabTools)
        case .flows: String(localized: .Configuration.makeupPageFlows)
        case .skills: String(localized: .Configuration.makeupTabSkills)
        case .workers: String(localized: .Configuration.makeupPageWorkers)
        case .plugins: String(localized: .Configuration.makeupTabPlugins)
        case .abilities: String(localized: .Configuration.makeupPageAbilities)
        case .memory: String(localized: .Configuration.makeupPageMemory)
        }
    }
}

/// The configuration page's tab item, drawn with the same row and cell as the
/// Work, Asks and Timeline tabs and the Details tabs. The capsule stays still. When the titles don't fit, only the
/// titles and the selection pill slide inside it, and they come to rest with
/// every visible title whole.
@MainActor
final class ConfigurationTabStrip: UIView, UIScrollViewDelegate {
    static let height: CGFloat = 43
    var select: ((ConfigurationTab) -> Void)?
    private(set) var tabs: [ConfigurationTab] = []
    private(set) var selected: ConfigurationTab = .tools
    private var tint: CreatureTint = .neutral
    private let capsule = AgentDetailsCell(frame: .zero)
    private let clip = UIView()
    private let fade = CAGradientLayer()
    private let scroll = UIScrollView()
    private let titles = AgentDetailsCell(frame: .zero)
    private let scope = ChatLinkScope(client: NoTabLinks())
    private var drawn: Drawn?
    /// The distance from one title's start to the next.
    private var step: CGFloat = 0
    private var fitting = 0

    private struct Drawn: Equatable {
        let width: CGFloat
        let scale: CGFloat
        let tabs: [ConfigurationTab]
        let selected: ConfigurationTab
        let tint: CreatureTint
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        capsule.isUserInteractionEnabled = false
        capsule.accessibilityElementsHidden = true
        addSubview(capsule)
        clip.layer.cornerRadius = Self.height / 2
        clip.layer.cornerCurve = .continuous
        clip.clipsToBounds = true
        addSubview(clip)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.locations = [0, 0.04, 0.96, 1]
        clip.layer.mask = fade
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .fast
        scroll.scrollsToTop = false
        scroll.delegate = self
        scroll.addSubview(titles)
        clip.addSubview(scroll)
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ tabs: [ConfigurationTab], selected: ConfigurationTab, tint: CreatureTint) {
        guard tabs != self.tabs || selected != self.selected || tint != self.tint else { return }
        self.tabs = tabs
        self.selected = selected
        self.tint = tint
        setNeedsLayout()
        layoutIfNeeded()
    }

    /// How wide the titles' row is and how many titles show whole at once.
    /// Every title gets the room of the widest, so no title is shortened.
    static func geometry(_ tabs: [ConfigurationTab], width: CGFloat, scale: CGFloat) -> (full: CGFloat, step: CGFloat, fitting: Int) {
        let count = tabs.count
        guard count > 0, width > 8 else { return (max(width, 0), 0, count) }
        let font = AgentBoardRow.Font.selectedTab.ui
        let widest = tabs.map { ceil(($0.title as NSString).size(withAttributes: [.font: font]).width * scale) / scale + 2 }.max() ?? 0
        let least = widest + 8
        let fitting = max(1, min(count, Int((width - 6) / (least + 2))))
        let segment = (width - 8 - CGFloat(fitting - 1) * 2) / CGFloat(fitting)
        let full = fitting == count ? width : 8 + CGFloat(count) * segment + CGFloat(count - 1) * 2
        return (full, segment + 2, fitting)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let scale = max(1, traitCollection.displayScale)
        let next = Drawn(width: width, scale: scale, tabs: tabs, selected: selected, tint: tint)
        guard width > 0, next != drawn else { return }
        let reveals = drawn?.selected != selected || drawn?.width != width || drawn?.tabs != tabs
        let animated = drawn?.width == width && drawn?.tabs == tabs
        drawn = next
        let rect = CGRect(x: 0, y: 0, width: width, height: Self.height)
        let (full, step, fitting) = Self.geometry(tabs, width: width, scale: scale)
        self.step = step
        self.fitting = fitting
        capsule.frame = rect
        capsule.configure(AgentDetailsRow(id: .tabs, width: width, bodyHeight: Self.height,
                                          pieces: [.init(frame: rect, content: .capsule(.card))]),
                          tint: tint, scope: scope, now: .now, openNote: { _ in }, perform: { _ in })
        var row = AgentDetailsRowPreparer.tabRow(tabs.map { ($0.title, nil, $0 == selected, .configurationTab($0)) },
                                                 width: full, scale: scale)
        row.before = 0
        row.after = 0
        if !row.pieces.isEmpty { row.pieces.removeFirst() }
        clip.frame = rect
        fade.frame = clip.bounds
        scroll.frame = clip.bounds
        titles.frame = CGRect(x: 0, y: 0, width: full, height: Self.height)
        titles.configure(row, tint: tint, scope: scope, now: .now, openNote: { _ in },
                         perform: { [weak self] action in
            guard case let .configurationTab(tab) = action else { return }
            self?.select?(tab)
        })
        scroll.contentSize = titles.frame.size
        if reveals { reveal(selected, animated: animated) }
        updateFade()
    }

    /// Scrolls the fewest whole titles needed to show the chosen one in full.
    private func reveal(_ tab: ConfigurationTab, animated: Bool) {
        let count = tabs.count
        guard let index = tabs.firstIndex(of: tab), step > 0, fitting < count else {
            scroll.setContentOffset(.zero, animated: false)
            return
        }
        var first = Int((scroll.contentOffset.x / step).rounded())
        if index < first { first = index } else if index >= first + fitting { first = index - fitting + 1 }
        first = min(max(0, first), count - fitting)
        scroll.setContentOffset(CGPoint(x: CGFloat(first) * step, y: 0),
                                animated: animated && !UIAccessibility.isReduceMotionEnabled && window != nil)
    }

    private func updateFade() {
        let solid = UIColor.black.cgColor, clear = UIColor.clear.cgColor
        let end = scroll.contentSize.width - scroll.bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.colors = [scroll.contentOffset.x > 0.5 ? clear : solid, solid, solid, scroll.contentOffset.x < end - 0.5 ? clear : solid]
        CATransaction.commit()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateFade() }

    /// A drag ends with whole titles at both edges.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard step > 0 else { return }
        let end = max(0, scrollView.contentSize.width - scrollView.bounds.width)
        let whole = (targetContentOffset.pointee.x / step).rounded() * step
        targetContentOffset.pointee.x = min(end, max(0, whole))
    }
}

/// The tab titles are plain text, so the link scope they are drawn with never
/// has a link to check.
private struct NoTabLinks: ManagementClient {
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw URLError(.notConnectedToInternet)
    }
}
