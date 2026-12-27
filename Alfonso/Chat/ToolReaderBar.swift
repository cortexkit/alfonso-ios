import UIKit

@MainActor
final class ToolReaderBar: UIStackView {
    private let dismiss: () -> Void

    static func install(in view: UIView, title: String, fileTitle: ToolPageFileTitle? = nil,
                        dismiss: @escaping () -> Void) -> ToolReaderBar {
        let bar = ToolReaderBar(title: title, fileTitle: fileTitle, dismiss: dismiss)
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: safe.topAnchor, constant: 14),
            bar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
        ])
        return bar
    }

    private init(title: String, fileTitle: ToolPageFileTitle?, dismiss: @escaping () -> Void) {
        self.dismiss = dismiss
        super.init(frame: .zero)

        let heading: UILabel
        if let fileTitle {
            heading = ToolFileNameLabel(name: fileTitle.name)
        } else {
            heading = UILabel()
            heading.text = title
        }
        heading.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .systemFont(ofSize: 22, weight: .semibold))
        heading.adjustsFontForContentSizeCategory = true
        heading.maximumContentSizeCategory = .extraExtraExtraLarge
        heading.textColor = AgentPagePalette.UIColors.ink
        heading.numberOfLines = fileTitle == nil ? 0 : 1
        if fileTitle != nil { heading.lineBreakMode = .byTruncatingMiddle }
        heading.accessibilityTraits = .header
        heading.isUserInteractionEnabled = true
        heading.largeContentTitle = fileTitle?.name ?? title
        heading.showsLargeContentViewer = true

        let done = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled()
        configuration.title = String(localized: .Chat.stepReaderDone)
        configuration.baseBackgroundColor = AgentPagePalette.UIColors.ink
        configuration.baseForegroundColor = AgentPagePalette.UIColors.paper
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 18, bottom: 12, trailing: 18)
        done.configuration = configuration
        done.maximumContentSizeCategory = .extraExtraExtraLarge
        done.largeContentTitle = configuration.title
        done.showsLargeContentViewer = true
        done.setContentHuggingPriority(.required, for: .horizontal)
        done.setContentCompressionResistancePriority(.required, for: .horizontal)
        done.addTarget(self, action: #selector(doneTapped), for: .touchUpInside)

        spacing = 12
        alignment = .center
        if let folder = fileTitle?.folder {
            let subtitle = UILabel()
            subtitle.text = folder
            subtitle.font = .preferredFont(forTextStyle: .subheadline)
            subtitle.adjustsFontForContentSizeCategory = true
            subtitle.maximumContentSizeCategory = .extraExtraExtraLarge
            subtitle.textColor = AgentPagePalette.UIColors.inkSoft
            subtitle.numberOfLines = 1
            subtitle.lineBreakMode = .byTruncatingMiddle
            let headings = UIStackView(arrangedSubviews: [heading, subtitle])
            headings.axis = .vertical
            headings.spacing = 2
            addArrangedSubview(headings)
        } else {
            addArrangedSubview(heading)
        }
        addArrangedSubview(done)
        addInteraction(UILargeContentViewerInteraction())
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func doneTapped() { dismiss() }
}

@MainActor
private final class ToolFileNameLabel: UILabel {
    private let name: String

    init(name: String) {
        self.name = name
        super.init(frame: .zero)
        text = name
        accessibilityLabel = name
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        let display = fittedName()
        if text != display { text = display }
        super.layoutSubviews()
    }

    private func fittedName() -> String {
        guard let font, bounds.width > 0 else { return name }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        func fits(_ text: String) -> Bool {
            (text as NSString).size(withAttributes: attributes).width.rounded(.up) <= bounds.width
        }
        guard !fits(name), let dot = name.lastIndex(of: "."), dot != name.startIndex,
              name.index(after: dot) != name.endIndex else { return name }

        // The default middle truncation can take characters out of the extension.
        let suffix = "…" + name[dot...]
        guard fits(suffix) else { return name }
        var prefix = ""
        for character in name[..<dot] {
            let next = prefix + String(character)
            guard fits(next + suffix) else { break }
            prefix = next
        }
        return prefix + suffix
    }
}
