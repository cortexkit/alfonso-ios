import SignedKit
import UIKit

/// One folder of the path that a lasting yes can count for. The folders up to the chosen one are lit, and the chosen one has a frame.
final class ApprovalFolderPart: UIControl {
    private typealias Palette = AgentPagePalette.UIColors
    private static let inset = CGSize(width: 11, height: 9)
    private let label: UILabel
    private let isChosen: Bool

    init(_ part: ApprovalWords.FolderChoice.Part, isEnabled: Bool, font: UIFont, choose: @escaping (String) -> Void) {
        // The rules put a name that is written from right to left between two marks that keep its direction to itself. Alone in its label it
        // doesn't need them, and `folderPath` would show them as codes. It marks a space at either end of the name, which nobody would see
        // otherwise.
        let marks = (first: "\u{2068}", last: "\u{2069}")
        let isMarked = part.name.hasPrefix(marks.first) && part.name.hasSuffix(marks.last)
        label = AskPageUI.text(VisibleCodes.folderPath(isMarked ? String(part.name.dropFirst().dropLast()) : part.name), font, part.isOnPath ? Palette.ink : part.option == nil ? Palette.inkFaint : Palette.inkSoft)
        isChosen = part.isChosen
        super.init(frame: .zero)
        label.lineBreakMode = .byCharWrapping
        addSubview(label)
        backgroundColor = part.isOnPath ? Palette.moss.withAlphaComponent(0.16) : part.option == nil ? .clear : Palette.paper
        layer.cornerRadius = 9
        layer.cornerCurve = .continuous
        self.isEnabled = isEnabled && part.option != nil
        isAccessibilityElement = true
        accessibilityLabel = VisibleCodes.spokenFolderPath(part.folder)
        accessibilityTraits = part.option == nil ? .staticText : isChosen ? [.button, .selected] : .button
        if part.option != nil, !isEnabled { accessibilityTraits.insert(.notEnabled) }
        if let option = part.option { addAction(UIAction { _ in choose(option) }, for: .touchUpInside) }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        sendActions(for: .touchUpInside)
        return true
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = label.sizeThatFits(CGSize(width: max(0, size.width - Self.inset.width * 2), height: .greatestFiniteMagnitude))
        return CGSize(width: min(size.width, ceil(text.width) + Self.inset.width * 2), height: max(38, ceil(text.height) + Self.inset.height * 2))
    }

    /// The gaps between the folders belong to them, so that each one is easy to hit.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: -3, dy: -3).contains(point) }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: Self.inset.width, dy: Self.inset.height)
        layer.borderWidth = isChosen ? 2 : 0
        layer.borderColor = Palette.moss.resolvedColor(with: traitCollection).cgColor
    }
}

/// The folders of a path, one after the other from left to right in every language, on as many lines as they need.
final class ApprovalFolderPath: UIView {
    private static let gap: CGFloat = 6
    private let parts: [ApprovalFolderPart]

    init(_ parts: [ApprovalFolderPart]) {
        self.parts = parts
        super.init(frame: .zero)
        parts.forEach(addSubview)
        accessibilityElements = parts
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private func frames(_ width: CGFloat) -> [CGRect] {
        let sizes = parts.map { $0.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)) }
        var frames: [CGRect] = [], top: CGFloat = 0
        for row in FlowLayout.rows(sizes: sizes, availableWidth: width, spacing: Self.gap) {
            var left: CGFloat = 0
            for index in row.indices {
                frames.append(CGRect(origin: CGPoint(x: left, y: top), size: CGSize(width: sizes[index].width, height: row.height)))
                left += sizes[index].width + Self.gap
            }
            top += row.height + Self.gap
        }
        return frames
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: frames(size.width).last?.maxY ?? 0) }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (part, frame) in zip(parts, frames(bounds.width)) { part.frame = frame }
    }
}
