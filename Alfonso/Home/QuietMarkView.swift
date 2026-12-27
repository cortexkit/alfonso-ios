import UIKit

enum QuietMark: Equatable, Sendable {
    case doNotDisturb, sleep, restartSleep

    init?(_ quiet: AgentQuiet) {
        if let sleep = quiet.sleep { self = sleep == .restart ? .restartSleep : .sleep }
        else if quiet.doNotDisturb != nil { self = .doNotDisturb }
        else { return nil }
    }

    var name: String { self == .doNotDisturb ? String(localized: .Home.quietMarkDisturb) : String(localized: .Home.quietMarkAsleep) }

    var symbol: String {
        switch self {
        case .doNotDisturb: "bell.slash"
        case .sleep: "moon"
        case .restartSleep: "timer"
        }
    }

    var faceAlpha: CGFloat { self == .doNotDisturb ? 1 : 0.5 }
}

/// A separate view keeps the badge and its colour out of the creature's raster
/// cache and leaves the original expression and animation untouched.
@MainActor final class QuietMarkView: UIView {
    private let icon = UIImageView()
    private let drawsDisc: Bool
    private(set) var mark: QuietMark?
    var symbol: String? { mark?.symbol }
    var faceAlpha: CGFloat { mark?.faceAlpha ?? 1 }
    var onFaceAlpha: ((CGFloat) -> Void)?

    init(disc: Bool = true) {
        drawsDisc = disc
        super.init(frame: .zero)
        isHidden = true
        backgroundColor = disc ? PaperPalette.paper : .clear
        layer.borderWidth = disc ? 1 : 0
        icon.contentMode = .center
        icon.tintColor = PaperPalette.inkSoft
        addSubview(icon)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: QuietMarkView, _) in
            view.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func update(_ mark: QuietMark?) {
        guard self.mark != mark else { return }
        let previousAlpha = faceAlpha
        self.mark = mark
        isHidden = mark == nil
        if faceAlpha != previousAlpha { onFaceAlpha?(faceAlpha) }
        setNeedsLayout()
    }

    func place(over image: CGRect, side: CGFloat = 15) {
        frame = CGRect(x: image.maxX - side, y: image.maxY - side, width: side, height: side)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        icon.frame = bounds
        icon.image = symbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(
            pointSize: max(1, bounds.width * (drawsDisc ? 11.0 / 18 : 0.85)), weight: .medium)) }
        layer.cornerRadius = bounds.width / 2
        layer.borderColor = PaperPalette.hairline.resolvedColor(with: traitCollection).cgColor
    }

    static func wrap(_ face: UIView, mark: QuietMark?, side: CGFloat) -> UIView {
        guard let mark else { return face }
        let view = UIView(frame: CGRect(x: 0, y: 0, width: side, height: side))
        face.frame = view.bounds
        view.addSubview(face)
        let badge = QuietMarkView()
        badge.place(over: view.bounds)
        face.alpha = mark.faceAlpha
        badge.update(mark)
        view.addSubview(badge)
        return view
    }
}
