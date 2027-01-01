import UIKit

/// Lays a page out again whenever the keyboard comes, changes its height or goes.
///
/// UIKit does that only for a view that is bound to `keyboardLayoutGuide`. A page that places its parts by hand and just reads the guide's frame keeps
/// its old layout, and what stands at its foot stays behind the keyboard until something else changes on the page.
package final class KeyboardEdge: UIView {
    /// The upper edge of the keyboard in the page, or the lower edge of the page's safe area while there is none.
    package var top: CGFloat { frame.minY }

    package init() { super.init(frame: .zero) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Call it once the page's view is loaded.
    package func follow(in page: UIView) {
        isHidden = true
        translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: page.keyboardLayoutGuide.topAnchor), leadingAnchor.constraint(equalTo: page.leadingAnchor),
            widthAnchor.constraint(equalToConstant: 0), heightAnchor.constraint(equalToConstant: 0),
        ])
    }
}
