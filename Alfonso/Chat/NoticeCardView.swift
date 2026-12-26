import UIKit

@MainActor
final class NoticeCardView: UIControl {
    private let content: ToolTemplateRowView
    private let measurement: ToolRowMeasurement

    init(measurement: ToolRowMeasurement, context: ToolComponentContext = .init(), open: (() -> Void)? = nil) {
        self.measurement = measurement
        content = ToolTemplateRowView(prepared: .init(measurement: measurement, timing: .init()),
                                      context: context, action: {})
        super.init(frame: .zero)
        TwoLineWakeCard.styleFrame(self)
        clipsToBounds = true
        content.isUserInteractionEnabled = false
        content.isAccessibilityElement = false
        addSubview(content)
        isAccessibilityElement = true
        accessibilityIdentifier = "transcript-notice-card"
        accessibilityLabel = content.accessibilityLabel
        accessibilityTraits = open == nil ? .staticText : .button
        if let open { addAction(UIAction { _ in open() }, for: .touchUpInside) }
        isUserInteractionEnabled = open != nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func accessibilityActivate() -> Bool {
        guard accessibilityTraits.contains(.button) else { return false }
        sendActions(for: .touchUpInside)
        return true
    }

    static func contentWidth(_ width: CGFloat) -> CGFloat { max(1, width - TwoLineWakeCard.inset * 2) }

    static func height(_ measurement: ToolRowMeasurement) -> CGFloat {
        measurement.height + TwoLineWakeCard.verticalInset * 2
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.height(measurement))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        TwoLineWakeCard.updateFrameBorder(self)
        content.frame = CGRect(x: TwoLineWakeCard.inset, y: TwoLineWakeCard.verticalInset,
                               width: Self.contentWidth(bounds.width), height: measurement.height)
    }

    static func prepare(_ source: NoticeCardSource, width: CGFloat, textSize: String) async -> ToolRowMeasurement? {
        guard let template = source.row, let input = source.record.templateInput() else { return nil }
        return await ToolRowPreparer.shared.prepare(template: template, input: input,
                                                     width: contentWidth(width), textSize: textSize)
    }
}

/// Holds the measured frames for each inserted notice. A failed first
/// preparation is final. A width change can remeasure an existing card but
/// cannot turn a folded text notice into a card.
@MainActor
final class NoticeRowMeasurements {
    private struct Size: Equatable {
        let width: CGFloat
        let textSize: String
    }
    private var sizes: [String: Size] = [:]
    private var rows: [String: ToolRowMeasurement] = [:]
    private(set) var revision = 0

    func needsPreparation(_ entry: AlfonChatEntry, width: CGFloat) -> Bool {
        guard case .turn(let message) = entry, message.notice != nil, !message.showsOnlyWakeAskAnswers,
              message.wakeResolution?.notice?.row != nil else { return false }
        let size = Size(width: width, textSize: RichTextStyleTable.contentSizeCategory)
        guard let previous = sizes[entry.id] else { return true }
        return rows[entry.id] != nil && previous != size
    }

    func prepare(_ entry: AlfonChatEntry, width: CGFloat, canCommit: () -> Bool = { true }) async {
        guard needsPreparation(entry, width: width), case .turn(let message) = entry,
              let source = message.wakeResolution?.notice else { return }
        let size = Size(width: width, textSize: RichTextStyleTable.contentSizeCategory)
        let measured = await NoticeCardView.prepare(source, width: width, textSize: size.textSize)
        guard !Task.isCancelled, canCommit(), size.textSize == RichTextStyleTable.contentSizeCategory,
              needsPreparation(entry, width: width) else { return }
        sizes[entry.id] = size
        if let measured { rows[entry.id] = measured }
        revision &+= 1
    }

    func measurement(for entry: AlfonChatEntry) -> ToolRowMeasurement? {
        guard case .turn(let message) = entry, message.notice != nil, !message.showsOnlyWakeAskAnswers else { return nil }
        return rows[entry.id]
    }
}
