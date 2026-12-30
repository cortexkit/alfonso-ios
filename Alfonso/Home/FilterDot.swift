import UIKit

/// What the filter's button says about the Fonsos that the filter leaves out.
enum FilterMark: Equatable {
    /// No filter is set.
    case none
    /// A filter is set. The button's symbol stands in a full circle, because nothing else on the page says why Fonsos are missing.
    case on
    /// A filter is set, and a Fonso that it leaves out waits for the person. Only then the button also has the dot, which looks
    /// like the badges on the bell and on the strip.
    case hidesWaiting
}

/// The small dot on the filter's button (`FilterMark.hidesWaiting`).
final class FilterDot: UIView {
    private static let side: CGFloat = 9
    /// How far the dot stays inside the button's top and trailing edges, so that
    /// the round end of the button's glass still holds all of it.
    private static let inset: CGFloat = 6

    init() {
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.amber
        layer.cornerRadius = Self.side / 2
        isUserInteractionEnabled = false
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    static func symbol(_ mark: FilterMark) -> String {
        mark == .none ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
    }

    /// Shows what `mark` says on `button`, whose symbol has this size and weight.
    func show(_ mark: FilterMark, on button: UIButton, size: UIImage.SymbolConfiguration) {
        isHidden = mark != .hidesWaiting || button.isHidden
        let image = UIImage(systemName: Self.symbol(mark), withConfiguration: size)
        if button.configuration == nil {
            button.setImage(image, for: .normal)
        } else if button.configuration?.image != image {
            button.configuration?.image = image
        }
        button.accessibilityValue = switch mark {
        case .none: nil
        case .on: String(localized: .Home.filterOn)
        case .hidesWaiting: String(localized: .Home.filterHidesWaiting)
        }
    }

    /// Puts the dot on the corner of a button, whose frame is in the dot's superview.
    func place(onButtonAt frame: CGRect) {
        self.frame = CGRect(x: frame.maxX - Self.side - Self.inset, y: frame.minY + Self.inset, width: Self.side, height: Self.side)
    }
}
