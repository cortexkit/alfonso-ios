import CoreGraphics
import Foundation
import QuartzCore
import UIKit

extension MenuBox {
    static func catalogLogo(_ hash: CatalogLogoHash?, symbol: String, size: CGFloat,
                            color: UIColor = PaperPalette.inkFaint, store: CatalogLogoStore = .shared) -> MenuBox {
        guard let hash else { return .icon(symbol, size: size, color: color) }
        let fallback = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .regular))
        // Measure the symbol, not the picture. The text and row keep their
        // original positions both while the logo loads and if it is refused.
        return MenuBox(size: fallback?.size ?? .zero) {
            CatalogLogoView(hash: hash, fallback: fallback, color: color, store: store)
        }
    }
}

final class CatalogLogoView: UIImageView {
    private let logoHash: CatalogLogoHash
    private let store: CatalogLogoStore
    private var load: Task<Void, Never>?
    private var wasVisible = false
    private var hasLogo = false
    private weak var scroll: UIScrollView?
    private var scrollWatch: NSKeyValueObservation?

    init(hash: CatalogLogoHash, fallback: UIImage?, color: UIColor, store: CatalogLogoStore) {
        logoHash = hash
        self.store = store
        super.init(image: fallback)
        tintColor = color
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        if let image = store.cachedImage(for: hash) { show(image) }
    }

    required init?(coder: NSCoder) { nil }
    isolated deinit { load?.cancel() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        scrollWatch = nil
        scroll = nil
        if window != nil {
            var ancestor = superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            scroll = ancestor as? UIScrollView
            scrollWatch = scroll?.observe(\.contentOffset) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.updateVisibility()
                }
            }
        }
        updateVisibility()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateVisibility()
    }

    private func updateVisibility() {
        let visible = window.map { $0.bounds.intersects(convert(bounds, to: $0)) } == true
            && scroll.map { $0.bounds.intersects(convert(bounds, to: $0)) } != false
        guard visible != wasVisible else { return }
        wasVisible = visible
        if !visible {
            load?.cancel()
            load = nil
        } else if !hasLogo {
            load = Task { [weak self, store, logoHash] in
                let image = await store.image(for: logoHash)
                guard !Task.isCancelled, let self else { return }
                if let image { show(image) }
                load = nil
            }
        }
    }

    private func show(_ image: UIImage) {
        hasLogo = true
        self.image = image
        contentMode = .scaleAspectFit
    }
}
