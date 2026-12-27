import UIKit

/// A premeasured progress block shared by the command card and Details.
@MainActor final class SummarizerProgressView: UIView {
    enum Style { case card, details, chat }
    private static let chatFont = UIFont.systemFont(ofSize: 12)

    @MainActor
    struct Layout {
        let progress: SummarizerProgress
        let style: Style
        let width: CGFloat
        let title: ChatSideText
        let count: ChatSideText?
        let detail: ChatSideText?
        let titleFrame: CGRect
        let countWidth: CGFloat
        let barFrame: CGRect?
        let detailFrame: CGRect?
        let height: CGFloat
        let inset: CGFloat

        init(_ progress: SummarizerProgress, style: Style, width: CGFloat) {
            self.progress = progress
            self.style = style
            self.width = width
            let inset: CGFloat = switch style { case .card: 12; case .details: 0; case .chat: 16 }
            self.inset = inset
            let top: CGFloat = switch style { case .card: 12; case .details: 0; case .chat: 4 }
            let font = style == .chat ? SummarizerProgressView.chatFont
                : UIFont.systemFont(ofSize: style == .card ? 14 : 12, weight: .medium)
            let metaFont = UIFont.systemFont(ofSize: style == .card ? 13 : 11)
            let x = inset + 22
            let inner = max(1, width - x - inset)
            title = ChatSideText(text: progress.title, font: font, color: progress.tone.ink(for: style))
            count = progress.count.map { ChatSideText(text: $0, font: metaFont, color: PaperPalette.inkSoft, wraps: false) }
            countWidth = min(count?.size(inner).width ?? 0, inner / 2)
            let titleWidth = max(1, inner - (countWidth > 0 ? countWidth + 8 : 0))
            let titleHeight = title.size(titleWidth).height
            titleFrame = CGRect(x: x, y: top, width: titleWidth, height: titleHeight)
            var y = titleFrame.maxY
            if progress.fraction != nil {
                y += 6
                let thickness: CGFloat = style == .card ? 5 : 4
                barFrame = CGRect(x: x, y: y, width: inner, height: thickness)
                y += thickness
            } else {
                barFrame = nil
            }
            detail = progress.detail.map { ChatSideText(text: $0, font: metaFont, color: PaperPalette.inkSoft) }
            if let detail {
                y += 6
                let textHeight = detail.size(inner).height
                detailFrame = CGRect(x: x, y: y, width: inner, height: textHeight)
                y += textHeight
            } else {
                detailFrame = nil
            }
            height = y + top
        }
    }

    init(layout: Layout) {
        super.init(frame: CGRect(x: 0, y: 0, width: layout.width, height: layout.height))
        let tone = layout.progress.tone
        if layout.style == .card {
            backgroundColor = tone.wash
            layer.cornerRadius = 9
        }
        place(layout.title, frame: layout.titleFrame)
        if let count = layout.count {
            count.add(to: self, x: layout.width - layout.inset - layout.countWidth, y: layout.titleFrame.minY,
                      width: layout.countWidth, alignment: .right)
        }
        if let detail = layout.detail, let frame = layout.detailFrame { place(detail, frame: frame) }
        if let bar = layout.barFrame, let fraction = layout.progress.fraction {
            let track = UIView(frame: bar)
            track.backgroundColor = PaperPalette.ink.withAlphaComponent(0.08)
            track.layer.cornerRadius = bar.height / 2
            let fill = UIView(frame: CGRect(x: 0, y: 0, width: bar.width * CGFloat(fraction), height: bar.height))
            fill.backgroundColor = tone.accent
            fill.layer.cornerRadius = bar.height / 2
            track.addSubview(fill)
            addSubview(track)
        }
        let icon = Self.icon(tone)
        icon.frame = CGRect(x: layout.inset, y: layout.titleFrame.minY + (layout.titleFrame.height - 14) / 2,
                            width: 14, height: 14)
        if layout.titleFrame.height > 18 { icon.frame.origin.y = layout.titleFrame.minY + 1 }
        addSubview(icon)
        isAccessibilityElement = true
        accessibilityIdentifier = switch layout.style {
        case .card: "summarizer-card-progress"
        case .details: "summarizer-details-progress"
        case .chat: nil
        }
        accessibilityTraits = .staticText
        accessibilityLabel = [layout.progress.title, layout.progress.count, layout.progress.detail]
            .compactMap { $0 }.joined(separator: ", ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func place(_ text: ChatSideText, frame: CGRect) {
        text.add(to: self, x: frame.minX, y: frame.minY, width: frame.width,
                 measuredSize: frame.size)
    }

    private static func icon(_ tone: SummarizerProgress.Tone) -> UIView {
        if tone == .running {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = PaperPalette.inkSoft
            spinner.transform = CGAffineTransform(scaleX: 0.75, y: 0.75)
            spinner.startAnimating()
            return spinner
        }
        let name: String = switch tone {
        case .running: ""
        case .waiting: "clock"
        case .needsPerson, .paused, .stopped: "exclamationmark.circle"
        case .finished: "checkmark.circle"
        }
        let image = UIImageView(image: UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12)))
        image.contentMode = .center
        image.tintColor = tone.accent
        return image
    }
}

private extension SummarizerProgress.Tone {
    var accent: UIColor {
        switch self {
        case .running: PaperPalette.info
        case .waiting, .needsPerson, .stopped: PaperPalette.warning
        case .paused: PaperPalette.brick
        case .finished: PaperPalette.moss
        }
    }

    var wash: UIColor {
        switch self {
        case .running: PaperPalette.transcriptCard
        case .waiting, .needsPerson, .stopped: PaperPalette.amberWash
        case .paused, .finished: accent.withAlphaComponent(0.10)
        }
    }

    func ink(for style: SummarizerProgressView.Style) -> UIColor {
        self == .running ? (style == .chat ? PaperPalette.inkSoft : PaperPalette.ink) : accent
    }
}
