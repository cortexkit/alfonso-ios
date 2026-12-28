import UIKit

/// Draws a prepared creature raster without adding a shadow of its own.
open class CreatureImageView: UIImageView {
    package enum Shape {
        case natural, circle, transcript
    }

    package static let markedSide: CGFloat = 24
    package static let transcriptCornerRatio: CGFloat = 0.24

    public override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        contentMode = .scaleAspectFit
    }

    package convenience init(side: CGFloat, shape: Shape, image: UIImage? = nil, fill: UIColor? = nil) {
        self.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        self.image = image
        backgroundColor = fill
        switch shape {
        case .natural: break
        case .circle:
            layer.cornerRadius = side / 2
            clipsToBounds = true
        case .transcript:
            layer.cornerRadius = side * Self.transcriptCornerRatio
            layer.cornerCurve = .continuous
            clipsToBounds = true
        }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("not from a nib") }
}
