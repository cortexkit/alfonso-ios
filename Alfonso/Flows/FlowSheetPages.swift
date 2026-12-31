import UIKit

/// The runs or the details of an automation, on a page over ``FlowSheet``. The sheet has read them and goes on following them, so it draws
/// this page, too, and asks it to draw again whenever something changed.
final class FlowSheetPart: MenuScrollPage {
    enum Kind { case runs, details }

    private let kind: Kind
    private let token: () -> MenuRenderToken?
    private let boxes: (FlowBrowserLayout) -> [MenuBox]

    init(_ kind: Kind, clock: MenuPageClock, token: @escaping () -> MenuRenderToken?, boxes: @escaping (FlowBrowserLayout) -> [MenuBox]) {
        self.kind = kind
        self.token = token
        self.boxes = boxes
        super.init(clock: clock)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: kind == .runs ? .Flows.flowAllRuns : .Flows.flowDetails))
    }

    override func renderToken() -> MenuRenderToken? { token() }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        boxes(FlowBrowserLayout(width: width, category: category))
    }
}
