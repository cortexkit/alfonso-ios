import UIKit

/// An agent's creature as its board and details pages draw it.
///
/// The home screen can find it, measure where it rests and hide it within
/// one frame. As the reader swipes between the board and the details page, the home screen
/// draws one travelling copy that shrinks from the board's creature into the
/// details page's, and hides both pages' own creatures meanwhile (see
/// `HomeViewController.updateCreatureMorph(progress:)`).
final class CreatureAnchor: UIView {
    static let movedInWindow = Notification.Name("CreatureAnchorMovedInWindow")
    /// Which page draws this creature.
    enum Role {
        case board
        case details
    }

    let role: Role
    private let face = UIImageView()
    private let quietMark = QuietMarkView()
    private var robotVisible = false
    /// A plain disc in the creature's place until its picture arrives.
    private let placeholder = UIView()
    private var breathes = false

    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        placeholder.backgroundColor = AgentPagePalette.UIColors.hairline
        addSubview(placeholder)
        face.contentMode = .scaleAspectFit
        // Breathing scales the creature from its feet, so it rises and
        // settles rather than swelling around its middle.
        face.layer.anchorPoint = CGPoint(x: 0.5, y: 1)
        addSubview(face)
        addSubview(quietMark)
        quietMark.onFaceAlpha = { [weak self] _ in self?.updateFaceStrength() }
        for name in [UIAccessibility.reduceMotionStatusDidChangeNotification,
                     UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(restoreBreathing), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The creature's picture, nil until it has arrived.
    var image: UIImage? { face.image }

    /// Whether the creature is hidden while the home screen draws its
    /// travelling copy in its place.
    private(set) var isConcealed = false
    /// Told when the creature is hidden or shown again, so its page can hide
    /// what would otherwise slide under the travelling copy.
    var onConcealedChange: ((Bool) -> Void)?

    func setConcealed(_ concealed: Bool) {
        guard concealed != isConcealed else { return }
        isConcealed = concealed
        alpha = concealed ? 0 : 1
        onConcealedChange?(concealed)
    }

    /// Breathes while the agent works. The page sets the pixels on their own
    /// (`replaceImage`), so a new picture never prepares the page's rows again.
    func update(breathes: Bool) {
        self.breathes = breathes
        applyBreathing()
    }

    /// Replaces only the pixels, preserving the frame and working-state motion.
    func replaceImage(_ image: UIImage?) {
        guard face.image !== image else { return }
        face.image = image
        placeholder.isHidden = image != nil
    }

    func setRobotVisible(_ visible: Bool) {
        robotVisible = visible
        updateFaceStrength()
        isUserInteractionEnabled = visible
    }

    private weak var creatureStage: UIView?
    private var creatureFit: CreaturePictureFit?

    func placeCreatureStage(_ stage: UIView, fit: CreaturePictureFit) {
        creatureStage = stage
        creatureFit = fit
        layoutCreatureStage()
    }

    private func layoutCreatureStage() {
        guard let creatureStage, creatureStage.superview === self, let creatureFit else { return }
        creatureStage.frame = creatureFit.stageFrame(around: CreaturePictureFit.square(in: bounds))
        creatureStage.isHidden = quietMark.faceAlpha < 1
        bringSubviewToFront(quietMark)
    }

    func setQuietMark(_ mark: QuietMark?) { quietMark.update(mark) }

    /// A sleeping creature is drawn at half strength. The 3D stage's alpha
    /// belongs to its host's crossfade, so a dimmed creature hides the stage
    /// and shows its drawing instead.
    private func updateFaceStrength() {
        let dimmed = quietMark.faceAlpha < 1
        creatureStage?.isHidden = dimmed
        face.alpha = robotVisible && !dimmed ? 0 : quietMark.faceAlpha
        placeholder.alpha = face.alpha
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // The extra room is for drawing the creature in motion, not for taps.
        CreaturePictureFit.square(in: bounds).contains(point)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholder.frame = bounds
        placeholder.layer.cornerRadius = min(bounds.width, bounds.height) / 2
        face.bounds = CGRect(origin: .zero, size: bounds.size)
        face.center = CGPoint(x: bounds.midX, y: bounds.maxY)
        quietMark.place(over: bounds.insetBy(dx: 5, dy: 5), side: role == .board ? 22 : 17)
        layoutCreatureStage()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyBreathing()
        NotificationCenter.default.post(name: Self.movedInWindow, object: self)
    }

    /// Core Animation drops a running animation when the app goes to the
    /// background, so the breathing is added again when the app returns, as
    /// well as when the view joins a window or Reduce Motion changes.
    @objc private func restoreBreathing() {
        applyBreathing()
    }

    private static let breathKey = "breathing"

    /// A slow rise and fall while the agent works. Still otherwise, and
    /// always under Reduce Motion.
    private func applyBreathing() {
        let wanted = breathes && !UIAccessibility.isReduceMotionEnabled && window != nil
        let running = face.layer.animation(forKey: Self.breathKey) != nil
        guard wanted != running else { return }
        guard wanted else {
            face.layer.removeAnimation(forKey: Self.breathKey)
            return
        }
        let breath = CABasicAnimation(keyPath: "transform.scale")
        breath.preferredFrameRateRange = AppFrameRate.standard
        breath.fromValue = 0.98
        breath.toValue = 1.04
        breath.duration = 1.7
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        face.layer.add(breath, forKey: Self.breathKey)
    }

    /// Whether the creature is breathing now; for tests.
    var isBreathing: Bool { face.layer.animation(forKey: Self.breathKey) != nil }

    /// The first creature drawn for `role` in the view tree under `root`.
    static func find(_ role: Role, in root: UIView) -> CreatureAnchor? {
        var pending = [root]
        while let view = pending.popLast() {
            if let anchor = view as? CreatureAnchor, anchor.role == role { return anchor }
            pending.append(contentsOf: view.subviews)
        }
        return nil
    }
}

/// A collection can retain configured cells outside the view tree. Remember
/// their creature views weakly so a detached page can release their pixels too.
@MainActor
final class PageCreatureViews {
    private let anchors = NSHashTable<CreatureAnchor>.weakObjects()

    func bind(_ anchor: CreatureAnchor, image: UIImage?) {
        anchors.add(anchor)
        anchor.replaceImage(image)
    }

    func show(_ image: UIImage?) {
        for anchor in anchors.allObjects { anchor.replaceImage(image) }
    }
}
