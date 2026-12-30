import UIKit

/// The parts of a computer's restore, each with how far it has come. It follows the restore for as long as it's open.
final class ComputerPartsSheet: UIViewController {
    private var run: ComputerReturn.Run
    private let category: UIContentSizeCategory?
    private let scroll = UIScrollView()
    private var content: UIView?
    private var drawn: (width: CGFloat, category: UIContentSizeCategory)?
    private var contentHeight: CGFloat = 320

    /// - Parameter category: The text size, where a test wants another one than the phone's.
    init(_ run: ComputerReturn.Run, category: UIContentSizeCategory? = nil) {
        self.run = run
        self.category = category
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        sheetPresentationController?.prefersGrabberVisible = true
        sheetPresentationController?.preferredCornerRadius = 34
        sheetPresentationController?.detents = [.custom(identifier: .init("computer-parts")) { [weak self] context in
            min(self?.contentHeight ?? 320, context.maximumDetentValue)
        }]
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        if let category { traitOverrides.preferredContentSizeCategory = category }
        view.backgroundColor = PaperPalette.paper
        view.accessibilityIdentifier = "computer-parts-sheet"
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = false
        view.addSubview(scroll)
    }

    /// Takes what the computer has said since. Where the person has scrolled to stays.
    func show(_ run: ComputerReturn.Run) {
        guard self.run != run else { return }
        self.run = run
        drawn = nil
        viewIfLoaded?.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let width = view.bounds.width - 40
        let category = traitCollection.preferredContentSizeCategory
        guard width > 0, drawn?.width != width || drawn?.category != category else { return }
        drawn = (width, category)
        let boxes = ComputerReturnLayout(width: width, category: category).parts(run)
        // The heading and its sentence stand together, the parts have their own room.
        let lead = run.partsLead == nil ? 1 : 2
        let box = MenuBox.column([.column(Array(boxes.prefix(lead)), gap: 6), .column(Array(boxes.dropFirst(lead)), gap: 0)], gap: 8)
        content?.removeFromSuperview()
        let made = box.make()
        made.frame = CGRect(x: 20, y: 30, width: box.size.width, height: box.size.height)
        scroll.addSubview(made)
        content = made
        scroll.contentSize = CGSize(width: view.bounds.width, height: box.size.height + 30 + 20 + view.safeAreaInsets.bottom)
        let height = box.size.height + 50
        guard contentHeight != height else { return }
        contentHeight = height
        sheetPresentationController?.invalidateDetents()
    }
}
