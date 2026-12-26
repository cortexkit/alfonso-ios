import UIKit

/// The attachment measured with a room row contains its geometry, not pixels.
/// Only a displayed cell asks for the visible version of its attributed text.
final class DeferredMentionChip: NSTextAttachment {
    let target: MentionTarget
    let font: UIFont

    init(target: MentionTarget, font: UIFont) {
        self.target = target
        self.font = font
        let size = MentionChip.size(target, font: font)
        super.init(data: nil, ofType: nil)
        bounds = CGRect(origin: CGPoint(x: 0, y: font.descender), size: size)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("in-memory mention only") }

    @MainActor static func displaying(_ text: NSAttributedString, traits: UITraitCollection) -> NSAttributedString {
        var displayed: NSMutableAttributedString?
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let chip = value as? DeferredMentionChip else { return }
            let copy = displayed ?? NSMutableAttributedString(attributedString: text)
            displayed = copy
            let attachment = MentionChipAttachment(target: chip.target,
                raster: RoomMentionImages.image(for: chip, traits: traits), bounds: chip.bounds)
            copy.addAttribute(.attachment, value: attachment, range: range)
        }
        return displayed ?? text
    }
}

@MainActor
private enum RoomMentionImages {
    private struct Key: Hashable {
        let name: String
        let kind: String
        let creature: ObjectIdentifier?
        let font: UIFont
        let style: UIUserInterfaceStyle
        let scale: CGFloat
    }

    private final class Box: NSObject {
        let key: Key
        init(_ key: Key) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { key == (object as? Box)?.key }
    }

    private static let cache: NSCache<Box, UIImage> = {
        let cache = NSCache<Box, UIImage>()
        cache.countLimit = 256
        cache.totalCostLimit = 4 * 1_024 * 1_024
        return cache
    }()

    static func image(for chip: DeferredMentionChip, traits: UITraitCollection) -> UIImage {
        let key = Box(Key(name: chip.target.name, kind: String(describing: chip.target.kind),
            creature: chip.target.creature.map(ObjectIdentifier.init), font: chip.font,
            style: traits.userInterfaceStyle, scale: traits.displayScale))
        if let image = cache.object(forKey: key) { return image }
        let image = MentionChip.image(chip.target, font: chip.font, style: traits.userInterfaceStyle)
        cache.setObject(image, forKey: key, cost: AvatarRasterCache.cost(of: image))
        return image
    }
}
