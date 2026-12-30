import UIKit

/// A model provider's logo, as the panel and the picker draw it beside a
/// model's name.
///
/// The logos are models.dev's, bundled in the asset catalog as
/// `provider-<id>` by `scripts/import-provider-logos.sh`, where `<id>` is the
/// provider id routing uses. They are template images, drawn in the text
/// colour, so they read in light and dark. A provider with no bundled logo
/// gets a letter mark instead: its first letter in a small circle, in the
/// same ink.
enum ProviderLogo: Equatable {
    case logo(UIImage)
    case letter(String)

    #if DEBUG
    /// Lets simulator measurements isolate asset lookup and drawing from row layout.
    @MainActor static var omitImagesForTiming = false
    #endif

    /// The models.dev commit the bundled logos were copied from.
    static let sourceCommit = "9afe121d524c044965ab0442daac933d99edf010"

    static func assetName(for provider: String) -> String { "provider-\(provider)" }

    // API-key accounts of the same vendor; models.dev lists only the vendor.
    private static let vendors = ["anthropic-platform": "anthropic", "openai-platform": "openai"]

    static func vendor(of provider: String) -> String { vendors[provider] ?? provider }

    /// The logo for `provider`, or its letter mark when none is bundled.
    static func lookup(_ provider: String, in bundle: Bundle = .main) -> ProviderLogo {
        let logoID = vendor(of: provider)
        if !logoID.isEmpty,
           let image = UIImage(named: assetName(for: logoID), in: bundle, compatibleWith: nil) {
            return .logo(image.withRenderingMode(.alwaysTemplate))
        }
        return .letter(letter(for: provider))
    }

    /// The letter a provider's mark shows: its id's first letter or digit,
    /// capitalised, or "?" for an id with neither.
    static func letter(for provider: String) -> String {
        guard let first = provider.first(where: { $0.isLetter || $0.isNumber }) else { return "?" }
        return String(first).uppercased()
    }
}

/// Draws a provider's logo, or its letter mark, at a fixed size in the
/// view's tint colour.
final class ProviderLogoView: UIView {
    private let imageView = UIImageView()
    private let letterLabel = UILabel()
    private let side: CGFloat
    private(set) var shown: ProviderLogo = .letter("?")

    init(side: CGFloat = 16) {
        self.side = side
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        letterLabel.font = .systemFont(ofSize: side * 0.6, weight: .bold)
        letterLabel.textAlignment = .center
        letterLabel.translatesAutoresizingMaskIntoConstraints = false
        letterLabel.layer.borderWidth = 1.2
        letterLabel.layer.cornerRadius = side / 2
        letterLabel.clipsToBounds = true
        addSubview(letterLabel)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            letterLabel.topAnchor.constraint(equalTo: topAnchor),
            letterLabel.bottomAnchor.constraint(equalTo: bottomAnchor),
            letterLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            letterLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        applyInk()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _: UITraitCollection) in
            self.applyInk()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(provider: String) {
        #if DEBUG
        if ProviderLogo.omitImagesForTiming { return }
        #endif
        shown = ProviderLogo.lookup(provider)
        switch shown {
        case let .logo(image):
            imageView.image = image
            imageView.isHidden = false
            letterLabel.isHidden = true
        case let .letter(letter):
            letterLabel.text = letter
            imageView.isHidden = true
            letterLabel.isHidden = false
        }
        accessibilityLabel = provider
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        applyInk()
    }

    /// The letter mark's ring is a layer colour, which doesn't follow the
    /// light or dark appearance by itself.
    private func applyInk() {
        letterLabel.textColor = tintColor
        letterLabel.layer.borderColor = tintColor.resolvedColor(with: traitCollection).cgColor
    }
}
