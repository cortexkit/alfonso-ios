import Observation
import UIKit

/// The pairing surface's transport status and entry to connection settings.
@MainActor
final class TransportStatusBar: UIView {
    private let environment: AppEnvironment
    private let material = UIVisualEffectView(effect: UIBlurEffect(style: .systemChromeMaterial))
    private let antenna = UIImageView(image: UIImage(systemName: "antenna.radiowaves.left.and.right"))
    private lazy var antennaAccessibility = UIAccessibilityElement(accessibilityContainer: self)
    private let label = UILabel()
    let settingsButton: UIButton = TransportSettingsButton(frame: .zero)
    private var refreshTask: Task<Void, Never>?
    private var isObserving = false
    private static let defaultHeight: CGFloat = 26

    var contentHeight: CGFloat { Self.defaultHeight + ceil(caption.lineHeight - Self.defaultCaption.lineHeight) }

    private var caption: UIFont { .preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection) }
    private static let defaultCaption = UIFont.preferredFont(forTextStyle: .caption1,
        compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))

    init(environment: AppEnvironment, openConnectionSettings: @escaping () -> Void) {
        self.environment = environment
        super.init(frame: .zero)
        addSubview(material)
        [antenna, label, settingsButton].forEach { material.contentView.addSubview($0) }
        antenna.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption2)
        antenna.contentMode = .scaleAspectFit
        antennaAccessibility.isAccessibilityElement = true
        antennaAccessibility.accessibilityLabel = String(localized: .Pairing.lineLabel)
        antennaAccessibility.accessibilityTraits = .image
        label.font = .preferredFont(forTextStyle: .caption2)
        label.adjustsFontForContentSizeCategory = true
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .secondaryLabel
        antenna.tintColor = .secondaryLabel
        settingsButton.setImage(UIImage(systemName: "gearshape"), for: .normal)
        settingsButton.setPreferredSymbolConfiguration(.init(textStyle: .caption1), forImageIn: .normal)
        settingsButton.tintColor = .secondaryLabel
        settingsButton.accessibilityLabel = String(localized: .Pairing.lineSettings)
        settingsButton.addAction(UIAction { _ in openConnectionSettings() }, for: .touchUpInside)
        accessibilityElements = [antennaAccessibility, label, settingsButton]
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            observeDescription()
            guard refreshTask == nil else { return }
            refreshTask = Task { [environment] in
                while !Task.isCancelled {
                    await environment.refreshTransportPath()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        } else {
            stop()
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        material.frame = bounds
        let middle = bounds.minY + contentHeight / 2
        let scale = caption.pointSize / Self.defaultCaption.pointSize
        antenna.frame = CGRect(x: 17, y: middle - 5 * scale, width: 12 * scale, height: 10 * scale)
        antennaAccessibility.accessibilityFrameInContainerSpace = antenna.frame
        let gearWidth = 14.6667 * scale
        settingsButton.frame = CGRect(x: bounds.width - 16 - gearWidth, y: middle - 7 * scale,
                                      width: gearWidth, height: 14 * scale)
        let labelX = antenna.frame.maxX + 6.6667
        let available = max(0, settingsButton.frame.minX - labelX - 12)
        let text = label.sizeThatFits(CGSize(width: available, height: contentHeight))
        label.frame = CGRect(x: labelX, y: middle - text.height / 2, width: min(text.width, available), height: text.height)
    }

    private func observeDescription() {
        guard !isObserving else { return }
        isObserving = true
        let description = withObservationTracking { environment.transportDescription } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isObserving = false
                if self.window != nil { self.observeDescription() }
            }
        }
        label.text = description
        setNeedsLayout()
    }
}

private final class TransportSettingsButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}
