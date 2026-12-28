import UIKit

/// The strip under the status bar that says this version of the app is too
/// old. It can't be dismissed, because nothing but an update ends the state.
package final class AppTooOldBar: UIView {
    package static let updateTitle = String(localized: .Shared.appUpdate)
    private static let buttonStyle = PaperButton.Style(kind: .primary, compact: true)
    private static let side: CGFloat = 16
    private static let vertical: CGFloat = 8
    private static let gap: CGFloat = 12

    private let message = PaperText.label(AppTooOld.sentence)
    private let update: PaperButton
    private let hairline = CALayer()

    package init(onUpdate: @escaping () -> Void) {
        update = PaperButton(Self.updateTitle, style: Self.buttonStyle, action: onUpdate)
        super.init(frame: .zero)
        // The strip stays for as long as the app runs. At the largest sizes
        // it would leave no page to read below it.
        maximumContentSizeCategory = .accessibilityLarge
        backgroundColor = PaperPalette.amberWash
        accessibilityIdentifier = "app-too-old-bar"
        addSubview(message)
        addSubview(update)
        accessibilityElements = [message, update]
        layer.addSublayer(hairline)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.setNeedsLayout()
            view.superview?.setNeedsLayout()
        }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshEdge() }
        refreshEdge()
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    private struct Layout {
        let message: CGRect
        let update: CGRect
        let height: CGFloat
    }

    private static func font(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.footnote, category: category, weight: .medium, design: .rounded)
    }

    /// Frames for a left-to-right strip, below whatever covers its top.
    private static func layout(width: CGFloat, category: UIContentSizeCategory) -> Layout {
        let inside = max(1, width - 2 * side)
        let button = PaperButton.size(for: updateTitle, width: inside, category: category, style: buttonStyle)
        guard !category.isAccessibilityCategory else {
            let text = PaperText.size(AppTooOld.sentence, font: font(category), width: inside)
            let top = vertical + text.height + vertical
            return Layout(message: CGRect(origin: CGPoint(x: side, y: vertical), size: text),
                          update: CGRect(origin: CGPoint(x: side, y: top), size: button),
                          height: ceil(top + button.height + vertical))
        }
        let text = PaperText.size(AppTooOld.sentence, font: font(category), width: inside - button.width - gap)
        let height = ceil(max(text.height, button.height) + 2 * vertical)
        return Layout(message: CGRect(origin: CGPoint(x: side, y: (height - text.height) / 2), size: text),
                      update: CGRect(origin: CGPoint(x: width - side - button.width, y: (height - button.height) / 2), size: button),
                      height: height)
    }

    /// The strip's own height, without the status bar above it.
    package func contentHeight(width: CGFloat) -> CGFloat {
        Self.layout(width: width, category: traitCollection.preferredContentSizeCategory).height
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let layout = Self.layout(width: bounds.width, category: category)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        // The strip's paper reaches up behind the status bar.
        func placed(_ frame: CGRect) -> CGRect {
            CGRect(x: rtl ? bounds.width - frame.maxX : frame.minX, y: bounds.height - layout.height + frame.minY,
                   width: frame.width, height: frame.height)
        }
        message.font = Self.font(category)
        message.frame = placed(layout.message)
        message.frame.size.width = PaperText.drawingWidth(layout.message.width, scale: traitCollection.displayScale)
        update.frame = placed(layout.update)
        let edge = PaperBorder.hairline.width
        hairline.frame = CGRect(x: 0, y: bounds.height - edge, width: bounds.width, height: edge)
    }

    /// The capsule is lower than a finger needs, so its reach is larger than
    /// its drawing. The rest of the strip keeps touches from the page.
    package override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        let reach = update.frame.insetBy(dx: min(0, (update.frame.width - 44) / 2), dy: min(0, (update.frame.height - 44) / 2))
        return reach.contains(point) ? update : hit
    }

    private func refreshEdge() { hairline.backgroundColor = PaperPalette.amberLine.resolvedColor(with: traitCollection).cgColor }
}

/// Takes the whole window while no computer is connected: without one, a
/// strip above pages that can't load would leave the person guessing.
package final class AppTooOldScreen: UIView {
    package static let reassurance = String(localized: .Shared.appTooOldStays)
    private static let buttonStyle = PaperButton.Style(kind: .primary)
    private static let side: CGFloat = 24
    private static let widest: CGFloat = 420

    package let heading = PaperText.label(AppTooOld.sentence, header: true)
    private let update: PaperButton
    private let detail = PaperText.label(AppTooOldScreen.reassurance, color: PaperPalette.inkSoft)
    private let scroll = UIScrollView()

    package init(onUpdate: @escaping () -> Void) {
        update = PaperButton(AppTooOldBar.updateTitle, style: Self.buttonStyle, action: onUpdate)
        super.init(frame: .zero)
        backgroundColor = PaperPalette.paper
        accessibilityIdentifier = "app-too-old-screen"
        // Pages and sheets stay in place behind this, out of VoiceOver's reach.
        accessibilityViewIsModal = true
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        addSubview(scroll)
        for label in [heading, detail] { label.textAlignment = .center }
        [heading, update, detail].forEach(scroll.addSubview)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) { fatalError("not from a nib") }

    package override func layoutSubviews() {
        super.layoutSubviews()
        scroll.setFrameKeepingBounce(safeAreaLayoutGuide.layoutFrame)
        let category = traitCollection.preferredContentSizeCategory
        let area = scroll.bounds.size
        let width = max(1, min(Self.widest, area.width - 2 * Self.side))
        let x = (area.width - width) / 2
        heading.font = PaperSheetStyle.titleFont(category)
        detail.font = PaperText.font(.footnote, category: category)
        let headingHeight = PaperText.size(AppTooOld.sentence, font: heading.font, width: width).height
        let buttonHeight = PaperButton.height(for: update.title, width: width, category: category, style: Self.buttonStyle)
        let detailHeight = PaperText.size(Self.reassurance, font: detail.font, width: width).height
        let total = headingHeight + 24 + buttonHeight + 16 + detailHeight
        var y = max(Self.side, (area.height - total) / 2)
        heading.frame = CGRect(x: x, y: y, width: width, height: headingHeight)
        y += headingHeight + 24
        update.frame = CGRect(x: x, y: y, width: width, height: buttonHeight)
        y += buttonHeight + 16
        detail.frame = CGRect(x: x, y: y, width: width, height: detailHeight)
        scroll.contentSize = CGSize(width: area.width, height: max(area.height, detail.frame.maxY + Self.side))
    }
}
