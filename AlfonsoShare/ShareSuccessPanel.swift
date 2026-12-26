import UIKit

/// A quiet confirmation for shares that arrived or were saved to send when Alfonso opens.
final class ShareSuccessPanel: UIView {
    typealias Target = (id: String, name: String, agentID: String?)

    private let faces: [UIView]
    private let overflow: UILabel?
    private let badge = UIView()
    private let check = CAShapeLayer()
    private let message: UILabel
    private let delivered: Bool
    private var feedback: Task<Void, Never>?

    init(targets: [Target], line: String, delivered: Bool, picture: (String) -> UIImage?) {
        self.delivered = delivered
        faces = targets.prefix(3).map { target in
            ShareFace(title: target.name, image: target.agentID.flatMap(picture),
                      room: target.agentID == nil, side: 48, fill: PaperPalette.paper)
        }
        overflow = targets.count > 3 ? PaperText.label("+\(targets.count - 3)") : nil
        message = PaperText.label(line)
        super.init(frame: .zero)
        backgroundColor = PaperPalette.paper
        for face in faces { addSubview(face) }
        if let overflow { addSubview(overflow) }
        badge.backgroundColor = PaperPalette.moss.withAlphaComponent(0.14)
        badge.layer.cornerRadius = 22
        check.fillColor = nil
        check.lineWidth = 2.5
        check.lineCap = .round
        check.lineJoin = .round
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 12, y: 22))
        path.addLine(to: CGPoint(x: 19.6, y: 32))
        path.addLine(to: CGPoint(x: 32, y: 12))
        check.path = path
        badge.layer.addSublayer(check)
        addSubview(badge)
        message.textAlignment = .center
        message.accessibilityIdentifier = "share-success-line"
        addSubview(message)
        isAccessibilityElement = true
        accessibilityLabel = line
        accessibilityTraits = .staticText
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        let width = max(1, bounds.width - 64)
        message.font = PaperText.font(.body, category: category, weight: .medium)
        let messageSize = ShareLayout.textSize(message, width: width)
        let faceWidth = faces.isEmpty ? 0 : CGFloat(faces.count) * 42 + 6
        overflow?.font = PaperText.font(.body, category: category, weight: .semibold)
        let overflowSize = overflow.map { ShareLayout.textSize($0, width: width) } ?? .zero
        let overflowWidth = overflow == nil ? 0 : 12 + overflowSize.width
        let badgeHeight = max(faces.isEmpty ? 44 : 48, overflowSize.height)
        let available = bounds.inset(by: safeAreaInsets)
        let x = available.midX - (faceWidth + overflowWidth + 12 + 44) / 2
        let top = available.midY - (badgeHeight + 22 + messageSize.height) / 2
        for (index, face) in faces.enumerated() {
            face.frame = CGRect(x: x + CGFloat(index) * 42, y: top + (badgeHeight - 48) / 2, width: 48, height: 48)
        }
        overflow?.frame = CGRect(x: x + faceWidth + 12, y: top + (badgeHeight - overflowSize.height) / 2,
                                 width: overflowSize.width, height: overflowSize.height)
        badge.frame = CGRect(x: x + faceWidth + overflowWidth + 12, y: top + (badgeHeight - 44) / 2, width: 44, height: 44)
        check.strokeColor = PaperPalette.moss.resolvedColor(with: traitCollection).cgColor
        message.frame = CGRect(x: available.midX - messageSize.width / 2, y: top + badgeHeight + 22,
                               width: messageSize.width, height: messageSize.height)
        if let window { accessibilityFrame = UIAccessibility.convertToScreenCoordinates(window.bounds, in: window) }
        faces.forEach { $0.setNeedsLayout() }
    }

    func appear(reduceMotion: Bool) {
        layoutIfNeeded()
        if !reduceMotion {
            for (index, face) in faces.enumerated() {
                face.transform = CGAffineTransform(translationX: CGFloat(index - 1) * 14, y: 8)
            }
            UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseOut) {
                self.faces.forEach { $0.transform = .identity }
            }
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0
            draw.toValue = 1
            draw.duration = 0.2
            draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
            check.add(draw, forKey: "draw")
        }
        feedback?.cancel()
        feedback = Task { [delivered] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            Self.playFeedback(delivered: delivered)
        }
    }

    func disappear() {
        feedback?.cancel()
        feedback = nil
    }

    static func playFeedback(delivered: Bool) {
        Haptics.play(delivered ? .success : .light)
    }
}
