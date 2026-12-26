#if DEBUG
import UIKit

/// Shows the notice that this version of the app is too old, without a
/// service that says so: `-too-old-fixture bar`, `-too-old-fixture sheet`
/// (the strip above an open sheet) or `-too-old-fixture screen`.
final class AppTooOldLaunchFixture: UIViewController {
    static let argument = "-too-old-fixture"
    private let state: String
    private let topBar = PaperPageTopBar(title: "Settings", onBack: {})
    private let text = UITextView()
    private var started = false

    init(arguments: [String]) {
        state = arguments.firstIndex(of: Self.argument).flatMap { arguments.dropFirst($0 + 1).first } ?? "bar"
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        text.isEditable = false
        text.backgroundColor = .clear
        text.textColor = PaperPalette.ink
        text.font = PaperText.font(.body, category: traitCollection.preferredContentSizeCategory)
        text.text = (1...40).map { "Line \($0) of a page that somebody is reading." }.joined(separator: "\n")
        view.addSubview(text)
        view.addSubview(topBar)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        text.frame = view.bounds
        text.textContainerInset = UIEdgeInsets(top: topBar.intrinsicContentSize.height, left: 16, bottom: 16, right: 16)
        topBar.paperExtensionAbove = view.safeAreaInsets.top
        topBar.frame = CGRect(x: 0, y: view.safeAreaInsets.top, width: view.bounds.width, height: topBar.intrinsicContentSize.height)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started, let window = view.window as? AppWindow else { return }
        started = true
        window.tooOldNotice = state == "screen" ? .screen : .bar
        guard state == "sheet" else { return }
        let sheet = AppTooOldLaunchFixture(arguments: [])
        sheet.started = true
        PaperSheetStyle.apply(to: sheet)
        present(sheet, animated: false)
    }
}
#endif
