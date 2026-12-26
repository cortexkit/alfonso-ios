import UIKit

extension UIButton.Configuration {
    /// A round glass button showing one symbol, as iOS draws the buttons of
    /// its own bars. It is round on a square frame, where the capsule's two
    /// ends meet, so the caller gives the button equal width and height.
    @MainActor
    static func glassCircle(
        symbol: String, pointSize: CGFloat, weight: UIImage.SymbolWeight, foreground: UIColor
    ) -> UIButton.Configuration {
        var configuration = UIButton.Configuration.glass()
        configuration.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
        configuration.baseForegroundColor = foreground
        configuration.cornerStyle = .capsule
        return configuration
    }
}
