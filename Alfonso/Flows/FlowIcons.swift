import CoreText
import UIKit

@MainActor
enum FlowIcons {
    private struct Entry: Decodable { let encodedCode: String }

    private static let names: [String: Entry] = {
        guard let url = Bundle.main.url(forResource: "lucide-info", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }()

    private static let font: CTFont? = {
        guard let url = Bundle.main.url(forResource: "lucide", withExtension: "ttf"),
              let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider) else { return nil }
        return CTFontCreateWithGraphicsFont(font, 21, nil, nil)
    }()

    private static var images: [String: UIImage] = [:]
    static let side: CGFloat = 22

    static func image(_ name: String?) -> UIImage? {
        guard let name else { return nil }
        if let image = images[name] { return image }
        guard let entry = names[name], var scalar = UniChar(entry.encodedCode.dropFirst(), radix: 16),
              let font else { return nil }
        var glyph: CGGlyph = 0
        guard CTFontGetGlyphsForCharacters(font, &scalar, &glyph, 1),
              let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { output in
            let context = output.cgContext
            let bounds = path.boundingBoxOfPath
            context.translateBy(x: side / 2 - bounds.midX, y: side / 2 + bounds.midY)
            context.scaleBy(x: 1, y: -1)
            context.addPath(path)
            context.setFillColor(UIColor.black.cgColor)
            context.fillPath()
        }.withRenderingMode(.alwaysTemplate)
        images[name] = image
        return image
    }

    static func box(_ name: String?) -> MenuBox {
        // Defer reading the font and map until an icon is on screen.
        MenuBox(size: CGSize(width: side, height: side)) {
            if let image = image(name) {
                let view = UIImageView(image: image)
                view.tintColor = PaperPalette.inkSoft
                view.isAccessibilityElement = false
                return view
            }
            let wrapper = UIView()
            let dot = MenuBox.dot(6, color: PaperPalette.inkFaint).make()
            dot.frame = CGRect(x: 8, y: 8, width: 6, height: 6)
            wrapper.addSubview(dot)
            return wrapper
        }
    }
}
