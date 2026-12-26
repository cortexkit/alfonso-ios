import CoreGraphics

/// The room around a creature's drawing that the stage needs for motion, in
/// shares of the square's edge. Equal side margins keep the view centred.
/// If a creature reaches further, the stage keeps its feet and centre and
/// shrinks it just enough to fit.
struct CreaturePictureFit: Equatable {
    let top: CGFloat
    let side: CGFloat
    let bottom: CGFloat

    static let smallRobot = Self(top: 0.40, side: 0.27, bottom: 0.10)

    /// Only versions with both a drawing and a stage model can take over the
    /// drawing. These margins are for the level camera, measured over 2,000
    /// genomes per kind and version, with the figure's dark line and shadow.
    /// One in a thousand reaches further and is drawn smaller. Changing the camera changes the space needed for motion.
    static func forAvatar(_ avatar: ResolvedAgentAvatar) -> Self? {
        guard let version = avatar.version else { return nil }
        switch (avatar.type, version) {
        case ("creature.small-robots", 1...4): return .smallRobot
        case ("creature.wild", 3...6): return Self(top: 0.55, side: 0.25, bottom: 0.04)
        case ("creature.wild-plus", 1...4): return Self(top: 0.54, side: 0.20, bottom: 0.01)
        case ("creature.pixel-critters", 1...4): return Self(top: 0.71, side: 0.49, bottom: 0.12)
        case ("creature.sprouts", 1...4): return Self(top: 0.52, side: 0.21, bottom: 0.02)
        case ("creature.knitted-toys", 1...4): return Self(top: 0.54, side: 0.35, bottom: 0.02)
        default: return nil
        }
    }

    /// The square the creature's drawing fills inside `bounds`: the picture is
    /// square and drawn to fit, so its edge is the shorter side, centred.
    static func square(in bounds: CGRect) -> CGRect {
        let edge = min(bounds.width, bounds.height)
        return CGRect(x: bounds.midX - edge / 2, y: bounds.midY - edge / 2, width: edge, height: edge)
    }

    /// The stage view's frame round a picture square, in the square's
    /// coordinates.
    func stageFrame(around square: CGRect) -> CGRect {
        let edge = square.width
        return CGRect(x: square.minX - side * edge, y: square.minY - top * edge,
                      width: edge * (1 + 2 * side), height: edge * (1 + top + bottom))
    }

    /// The picture's square inside a stage view of `size` laid out by
    /// `stageFrame(around:)`, in the stage view's own points.
    func square(inStage size: CGSize) -> CGRect {
        let edge = size.width / (1 + 2 * side)
        return CGRect(x: side * edge, y: top * edge, width: edge, height: edge)
    }
}
