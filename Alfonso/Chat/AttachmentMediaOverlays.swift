import UIKit

@MainActor
enum AttachmentMediaOverlays {
    static func addVideoChrome(duration: String?, to view: UIView) {
        let disc = UIView()
        disc.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        disc.layer.cornerRadius = 16
        disc.isUserInteractionEnabled = false
        disc.accessibilityElementsHidden = true
        disc.translatesAutoresizingMaskIntoConstraints = false
        let play = UIImageView(image: UIImage(systemName: "play.fill", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        play.tintColor = .white
        play.contentMode = .center
        play.translatesAutoresizingMaskIntoConstraints = false
        disc.addSubview(play)
        view.addSubview(disc)
        NSLayoutConstraint.activate([
            disc.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            disc.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            disc.widthAnchor.constraint(equalToConstant: 32),
            disc.heightAnchor.constraint(equalTo: disc.widthAnchor),
            play.centerXAnchor.constraint(equalTo: disc.centerXAnchor, constant: 1),
            play.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
        ])

        guard let duration else { return }
        let badge = UIView()
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        badge.layer.cornerRadius = 5
        badge.isUserInteractionEnabled = false
        badge.accessibilityElementsHidden = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        let time = UILabel()
        time.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        time.textColor = .white
        time.text = duration
        time.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(time)
        view.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -5),
            badge.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -5),
            time.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 4),
            time.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -4),
            time.topAnchor.constraint(equalTo: badge.topAnchor, constant: 2),
            time.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -2),
        ])
    }

    static func addDuration(_ duration: String?, to view: UIView) {
        let badge = UIView()
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.58)
        badge.layer.cornerRadius = 5
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        let play = UIImageView(image: UIImage(systemName: "play.fill", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 7, weight: .semibold)))
        play.tintColor = .white
        play.contentMode = .center
        let time = UILabel()
        time.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        time.textColor = .white
        time.text = duration
        time.isHidden = duration == nil
        let contents = UIStackView(arrangedSubviews: [play, time])
        contents.alignment = .center
        contents.spacing = 3
        contents.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(contents)
        view.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 5),
            badge.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -5),
            contents.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 4),
            contents.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -4),
            contents.topAnchor.constraint(equalTo: badge.topAnchor, constant: 2),
            contents.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -2),
        ])
    }
}

@MainActor
final class AttachmentProgressRing: UIView {
    static let side: CGFloat = 12
    private let track = CAShapeLayer()
    private let ink = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for shape in [track, ink] {
            shape.fillColor = nil
            shape.lineWidth = 1.5
            shape.lineCap = .round
            layer.addSublayer(shape)
        }
        ink.strokeEnd = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let color = AgentPagePalette.UIColors.ink.resolvedColor(with: traitCollection)
        track.strokeColor = color.withAlphaComponent(0.22).cgColor
        ink.strokeColor = color.cgColor
        let path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
                                radius: Self.side / 2 - 1, startAngle: -.pi / 2,
                                endAngle: .pi * 1.5, clockwise: true).cgPath
        track.path = path
        ink.path = path
    }

    func setFraction(_ fraction: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ink.strokeEnd = CGFloat(fraction)
        CATransaction.commit()
    }
}

@MainActor
final class SentAttachmentFileLine: UIView {
    private let clip = UIImageView(image: UIImage(systemName: "paperclip", withConfiguration:
        UIImage.SymbolConfiguration(pointSize: AttachmentProgressRing.side)))
    private let ring = AttachmentProgressRing()
    private let name = UILabel()
    private let bytes = UILabel()

    init(filename: String, height: CGFloat) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = filename
        clip.contentMode = .center
        clip.tintColor = .secondaryLabel
        name.text = filename
        name.lineBreakMode = .byTruncatingMiddle
        bytes.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        name.font = .systemFont(ofSize: 12)
        for label in [name, bytes] {
            label.numberOfLines = 1
            label.textColor = .secondaryLabel
        }
        bytes.setContentCompressionResistancePriority(.required, for: .horizontal)
        ring.alpha = 0
        let line = UIStackView(arrangedSubviews: [name, bytes])
        line.alignment = .firstBaseline
        for view in [clip, ring, line] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: height),
            clip.leadingAnchor.constraint(equalTo: leadingAnchor),
            clip.centerYAnchor.constraint(equalTo: centerYAnchor),
            clip.widthAnchor.constraint(equalToConstant: AttachmentProgressRing.side),
            clip.heightAnchor.constraint(equalTo: clip.widthAnchor),
            ring.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            ring.centerYAnchor.constraint(equalTo: clip.centerYAnchor),
            ring.widthAnchor.constraint(equalTo: clip.widthAnchor),
            ring.heightAnchor.constraint(equalTo: clip.heightAnchor),
            line.leadingAnchor.constraint(equalTo: clip.trailingAnchor, constant: 4),
            line.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        // Give the filename and its suffix one stable slot. The label can
        // truncate inside it without pushing the rest of the message around.
        let width = widthAnchor.constraint(equalToConstant: 16 + name.intrinsicContentSize.width + 114)
        width.priority = .defaultHigh
        width.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func apply(_ progress: AttachmentUploadProgress?) {
        accessibilityValue = progress?.accessibilityValue
        bytes.text = progress.map { " · " + $0.byteLabel }
        if let progress { ring.setFraction(progress.fraction) }
        let update = { self.ring.alpha = progress == nil ? 0 : 1; self.clip.alpha = progress == nil ? 1 : 0 }
        if progress == nil, ring.alpha > 0, window != nil {
            UIView.animate(withDuration: 0.2, delay: 0, options: .beginFromCurrentState, animations: update)
        } else {
            ring.layer.removeAllAnimations()
            clip.layer.removeAllAnimations()
            update()
        }
    }
}
