import UIKit
@testable import Alfonso

/// Installs a stand-alone card or row when a render test supplies its own state.
@MainActor final class ApprovalCardTestHost: UIViewController {
    private let content: UIView
    private let header: AskPageHeader?
    /// Whether UIKit finished showing this screen in a window. A test that
    /// hides its window before then leaves an appearance half done.
    private(set) var hasAppeared = false

    init(_ content: UIView, asker: AskAsker? = nil) {
        self.content = content
        header = asker.map { asker in
            let bar = AskPageHeader(underSheetHandle: false) {}
            bar.show(asker)
            return bar
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        view.addSubview(content)
        if let header { view.addSubview(header) }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let header {
            header.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: header.contentHeight)
            content.frame = CGRect(x: 0, y: header.frame.maxY, width: view.bounds.width, height: view.bounds.height - header.frame.maxY)
        } else {
            content.frame = view.bounds
        }
    }
}
