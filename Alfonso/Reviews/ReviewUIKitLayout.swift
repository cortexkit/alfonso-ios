import UIKit

/// Measures each row without creating its controls; the collection installs only rows in view.
@MainActor
struct ReviewRow {
    let measure: (CGFloat, UIContentSizeCategory) -> CGFloat
    let make: (CGFloat, UIContentSizeCategory) -> UIView

    init(measure: @escaping (CGFloat, UIContentSizeCategory) -> CGFloat,
         make: @escaping (CGFloat, UIContentSizeCategory) -> UIView) {
        self.measure = measure
        self.make = make
    }

    func inset(_ insets: UIEdgeInsets) -> Self {
        inset { _ in insets }
    }

    func inset(_ padding: @escaping (UIContentSizeCategory) -> UIEdgeInsets) -> Self {
        return Self { width, category in
            let insets = padding(category)
            let available = max(1, width - insets.left - insets.right)
            return measure(available, category) + insets.top + insets.bottom
        } make: { width, category in
            let insets = padding(category)
            let available = max(1, width - insets.left - insets.right)
            let parent = UIView()
            let child = make(available, category)
            if child is ReviewVersionStrip { child.frame = .zero }
            if child.frame == .zero {
                child.frame.size = CGSize(width: available, height: measure(available, category))
            }
            child.frame.origin.x += insets.left
            child.frame.origin.y += insets.top
            parent.addSubview(child)
            return parent
        }
    }

    static func label(_ text: String, font: UIFont, color: UIColor = AgentPagePalette.UIColors.ink,
                      lines: Int = 0, header: Bool = false, centered: Bool = false) -> Self {
        label(text, font: { _ in font }, color: color, lines: lines, header: header, centered: centered)
    }

    static func label(_ text: String, font: @escaping (UIContentSizeCategory) -> UIFont,
                      color: UIColor = AgentPagePalette.UIColors.ink, lines: Int = 0,
                      header: Bool = false, centered: Bool = false) -> Self {
        func size(_ width: CGFloat, _ category: UIContentSizeCategory) -> CGSize {
            let face = font(category)
            var size = PaperText.size(text, font: face, width: width, wraps: lines != 1)
            let scale = max(2, UITraitCollection.current.displayScale)
            if size.height <= face.lineHeight + 0.5 { size.height = ceil(face.lineHeight * scale) / scale }
            if lines > 0 { size.height = min(size.height, ceil(face.lineHeight * CGFloat(lines))) }
            return size
        }
        return Self(measure: { size($0, $1).height }) { width, category in
            let view = UILabel()
            let measured = size(width, category)
            view.frame = CGRect(x: centered ? (width - measured.width) / 2 : 0, y: 0,
                                width: measured.width, height: measured.height)
            view.text = text
            view.font = font(category)
            view.textColor = color
            view.numberOfLines = lines
            view.textAlignment = centered ? .center : .natural
            if header { view.accessibilityTraits.insert(.header) }
            return view
        }
    }

    /// A line that names a Fonso, with its creature before the name.
    static func label(_ line: AgentNameLine, font: @escaping (UIContentSizeCategory) -> UIFont,
                      side: @escaping (UIContentSizeCategory) -> CGFloat, color: UIColor, tracking: CGFloat = 0,
                      header: Bool = false, creature: UIImage) -> Self {
        func view(_ category: UIContentSizeCategory) -> UILabel {
            let view = PaperText.label("", color: color, header: header)
            view.font = font(category)
            InlineCreature.show(line, in: view, side: side(category), tracking: tracking) { _ in creature }
            return view
        }
        return Self { width, category in
            InlineCreature.size(of: view(category), width: width).height
        } make: { width, category in
            let label = view(category)
            label.frame.size = InlineCreature.size(of: label, width: width)
            return label
        }
    }

    static func column(_ rows: [Self], spacing: CGFloat) -> Self {
        Self { width, category in
            rows.reduce(0) { $0 + $1.measure(width, category) } + CGFloat(max(0, rows.count - 1)) * spacing
        } make: { width, category in
            let view = UIView()
            var y: CGFloat = 0
            var order: [UIView] = []
            for row in rows {
                let item = row.make(width, category)
                if item.frame == .zero {
                    item.frame.size = CGSize(width: width, height: row.measure(width, category))
                }
                item.frame.origin.y += y
                view.addSubview(item)
                order.append(item)
                y += row.measure(width, category) + spacing
            }
            view.accessibilityElements = order
            return view
        }
    }
}

@MainActor
final class ReviewRowsView: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    private var rows: [ReviewRow] = []
    private var heights: [CGFloat] = []
    private var measuredWidth: CGFloat = 0
    private var measuredCategory: UIContentSizeCategory?
    private var laidOutWidth: CGFloat = 0
    var paragraphSpacing: CGFloat = 0
    var rowInsets: UIEdgeInsets = .zero
    var snapshotsApplied = 0
    var cellsConfigured = 0

    init() {
        let flow = UICollectionViewFlowLayout()
        flow.estimatedItemSize = .zero
        super.init(frame: .zero, collectionViewLayout: flow)
        backgroundColor = .clear
        dataSource = self
        delegate = self
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = true
        register(UICollectionViewCell.self, forCellWithReuseIdentifier: "ReviewRow")
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.measuredCategory = nil
            view.collectionViewLayout.invalidateLayout()
            view.reloadData()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var rowWidth: CGFloat { max(1, bounds.width - rowInsets.left - rowInsets.right) }

    override func layoutSubviews() {
        if bounds.width > 0, bounds.width != laidOutWidth {
            laidOutWidth = bounds.width
            collectionViewLayout.invalidateLayout()
            reloadData()
        }
        super.layoutSubviews()
    }

    func install(_ rows: [ReviewRow]) {
        self.rows = rows
        heights = []
        snapshotsApplied += 1
        reloadData()
    }

    private func measureIfNeeded() {
        let width = rowWidth
        let category = traitCollection.preferredContentSizeCategory
        guard measuredWidth != width || measuredCategory != category || heights.count != rows.count else { return }
        measuredWidth = width
        measuredCategory = category
        heights = rows.map { $0.measure(width, category) }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { rows.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = dequeueReusableCell(withReuseIdentifier: "ReviewRow", for: indexPath)
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        measureIfNeeded()
        let row = rows[indexPath.item]
        let content = row.make(rowWidth, traitCollection.preferredContentSizeCategory)
        if content.frame == .zero { content.frame.size = CGSize(width: rowWidth, height: heights[indexPath.item]) }
        cell.contentView.addSubview(content)
        cellsConfigured += 1
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        measureIfNeeded()
        return CGSize(width: rowWidth, height: heights[indexPath.item])
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        insetForSectionAt section: Int) -> UIEdgeInsets { rowInsets }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat { paragraphSpacing }
}

@MainActor
class ReviewSheetController: UIViewController {
    private var bar: PaperSheetBarView?
    let rows = ReviewRowsView()
    var modePicker: UIView? { didSet { oldValue?.removeFromSuperview(); if let modePicker { view.addSubview(modePicker) } } }
    var notice: UIView? { didSet { oldValue?.removeFromSuperview(); if let notice { view.addSubview(notice) } } }
    var readingView: UIView { rows }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.addSubview(rows)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: ReviewSheetController, _) in
            controller.view.setNeedsLayout()
        }
    }

    func setBar(title: String, leading: PaperSheetBarView.Action? = nil, trailing: PaperSheetBarView.Action? = nil,
                wrappedTitleLineSpacing: CGFloat = 0) {
        bar?.removeFromSuperview()
        let bar = PaperSheetBarView(title: title, leading: leading, trailing: trailing, trailingKeepsNaturalWidth: true,
                                    wrappedTitleLineSpacing: wrappedTitleLineSpacing, keepsActionWordsWhole: true)
        self.bar = bar
        view.addSubview(bar)
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let width = view.bounds.width
        let height = bar?.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height ?? 0
        bar?.frame = CGRect(x: 0, y: safe.top, width: width, height: height)
        let top = safe.top + height
        let pickerHeight = modePicker?.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height ?? 0
        modePicker?.frame = CGRect(x: 0, y: top, width: width, height: pickerHeight)
        rows.frame = CGRect(x: 0, y: top + pickerHeight, width: width, height: max(0, view.bounds.height - top - pickerHeight))
        rows.contentInset.bottom = safe.bottom
        rows.verticalScrollIndicatorInsets.bottom = safe.bottom
        if let notice {
            let size = notice.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            notice.frame = CGRect(x: (width - size.width) / 2, y: rows.frame.midY - (safe.bottom + size.height) / 2,
                                  width: size.width, height: size.height)
        }
        view.accessibilityElements = [bar as UIView?, modePicker, readingView, notice].compactMap { $0 }
    }
}

@MainActor
let reviewMetaFont = PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true)

class ReviewControl: UIControl {
    var accessibilityContentFrame: CGRect?

    init(label: String, action: @escaping () -> Void) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = label
        accessibilityTraits = .button
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isEnabled: Bool {
        didSet { if isEnabled { accessibilityTraits.remove(.notEnabled) } else { accessibilityTraits.insert(.notEnabled) } }
    }

    override var accessibilityFrame: CGRect {
        get { accessibilityContentFrame.map { UIAccessibility.convertToScreenCoordinates($0, in: self) } ?? super.accessibilityFrame }
        set { super.accessibilityFrame = newValue }
    }

    override func accessibilityActivate() -> Bool {
        guard isEnabled else { return false }
        sendActions(for: .touchUpInside)
        return true
    }
}

/// Holds a passage and the numbers beside its lines. A number on the last line
/// can reach below the passage, into the space before the next one.
final class ReviewNoteMargin: UIView, ChatSideOverhang {
    static let side: CGFloat = 16
    static let gap: CGFloat = 4
    /// The middle of the first number when its line isn't known.
    static let top: CGFloat = 10

    /// Where each number begins so that its middle is on its line. Numbers for
    /// one line stand below each other.
    static func places(beside lines: [CGFloat]) -> [CGFloat] {
        var next = -CGFloat.greatestFiniteMagnitude
        return lines.map { line in
            let y = max((line - side / 2).rounded(), next)
            next = y + side + gap
            return y
        }
    }

    func overhang(at point: CGPoint) -> UIView? {
        subviews.last { $0 is ReviewNoteDot && $0.frame.contains(point) }
    }
}

final class ReviewNoteDot: ReviewControl {
    init(mark: ReviewMark, size: CGFloat, row: Bool = false, action: @escaping () -> Void) {
        super.init(label: ReviewNotesPresentation.label(for: mark), action: action)
        frame.size = CGSize(width: size, height: size)
        layer.cornerRadius = size / 2
        backgroundColor = mark.isDraft ? .clear : mark.isOpen ? PaperPalette.amber
            : row ? PaperPalette.inkFaint : PaperPalette.ink.withAlphaComponent(0.08)
        let number = UILabel(frame: CGRect(x: 0, y: 0, width: size, height: size))
        number.text = "\(mark.number)"
        number.font = PaperText.font(row ? 12 : 10, weight: .bold, design: .rounded, monoDigits: true)
        number.textAlignment = .center
        number.textColor = mark.isDraft ? PaperPalette.amber : row ? PaperPalette.onAmber : mark.isOpen ? .white : PaperPalette.inkSoft
        number.isAccessibilityElement = false
        addSubview(number)
        if mark.isDraft {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.redrawOutline() }
            redrawOutline()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func redrawOutline() {
        layer.borderWidth = 1.5
        layer.borderColor = PaperPalette.amber.resolvedColor(with: traitCollection).cgColor
    }
}

extension ReviewRow {
    func card(fill: UIColor = PaperPalette.card, radius: CGFloat, border: CGFloat = 0) -> Self {
        Self(measure: measure) { width, category in
            let view = ReviewCard(fill: fill, radius: radius, border: border)
            let content = make(width, category)
            if content.frame == .zero { content.frame.size = CGSize(width: width, height: measure(width, category)) }
            view.addSubview(content)
            return view
        }
    }

    static func selectable(_ text: String, font: UIFont, color: UIColor = PaperPalette.ink, struck: Bool = false) -> Self {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakStrategy = .standard
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        if struck {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = PaperPalette.brick.withAlphaComponent(0.5)
        }
        let drawn = NSAttributedString(string: text, attributes: attributes)
        func size(_ width: CGFloat) -> CGSize {
            var measured = PaperText.size(text, font: font, width: width)
            let scale = max(2, UITraitCollection.current.displayScale)
            measured.height = ceil(max(measured.height, font.lineHeight) * scale - 0.00001) / scale
            return measured
        }
        return Self { width, _ in
            size(width).height
        } make: { width, _ in
            let size = size(width)
            let view = ReviewSelectionTextView(text: drawn)
            view.frame.size = CGSize(width: max(1, width), height: size.height)
            view.accessibilityCopyBounds = CGRect(origin: .zero, size: size)
            return view
        }
    }
}

class ReviewCard: UIView {
    private let border: CGFloat

    init(fill: UIColor = PaperPalette.card, radius: CGFloat, border: CGFloat = 0) {
        self.border = border
        super.init(frame: .zero)
        backgroundColor = fill
        layer.cornerRadius = radius
        layer.cornerCurve = .continuous
        if border > 0 {
            registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.refreshBorder() }
            refreshBorder()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func refreshBorder() {
        layer.borderWidth = border
        layer.borderColor = PaperPalette.hairline.resolvedColor(with: traitCollection).cgColor
    }
}

@MainActor
enum ReviewActionRow {
    static func inline(_ title: String, symbol: String? = nil, font: UIFont,
                       color: UIColor = .tintColor, action: @escaping () -> Void) -> ReviewRow {
        let symbolWidth: CGFloat = symbol == nil ? 0 : font.pointSize + 5
        return ReviewRow { width, _ in
            PaperText.size(title, font: font, width: width - symbolWidth).height
        } make: { width, _ in
            let size = PaperText.size(title, font: font, width: width - symbolWidth)
            let control = ReviewControl(label: title, action: action)
            control.frame.size = CGSize(width: size.width + symbolWidth, height: size.height)
            let label = PaperText.label(title, color: color)
            label.font = font
            label.isAccessibilityElement = false
            label.frame = CGRect(x: symbolWidth, y: 0, width: size.width, height: size.height)
            control.addSubview(label)
            if let symbol {
                let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font)))
                icon.tintColor = color
                icon.contentMode = .scaleAspectFit
                icon.frame = CGRect(x: 0, y: 0, width: font.pointSize, height: size.height)
                control.addSubview(icon)
            }
            return control
        }
    }
}
