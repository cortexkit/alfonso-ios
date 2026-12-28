import UIKit

/// Text that stands at its full height in somebody else's scroll view.
///
/// The view's own layout gives the size, because the view draws exactly that
/// layout. Measuring the string instead breaks some lines differently, and its
/// time grows with the square of the length: over a minute for a 1 MB log. The
/// layout is TextKit 1's, since TextKit 2 estimates the lines that it hasn't
/// laid out yet.
open class WholeTextView: UITextView {
    // A text view doesn't keep the storage behind a container it is given.
    private let backingStorage = NSTextStorage()

    package init() {
        let layout = NSLayoutManager()
        backingStorage.addLayoutManager(layout)
        let container = NSTextContainer()
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        backgroundColor = .clear
        isEditable = false
        isScrollEnabled = false
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("Not used") }

    open override func sizeThatFits(_ size: CGSize) -> CGSize {
        guard textStorage.length > 0, size.width > 0 else { return .zero }
        let width = CGRect(origin: .zero, size: size).width
        let scale = max(1, traitCollection.displayScale)
        textContainer.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        return CGSize(width: min(ceil(used.width * scale) / scale, width), height: ceil(used.height * scale) / scale)
    }
}
