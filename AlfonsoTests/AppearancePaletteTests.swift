import Testing
import UIKit
@testable import Alfonso

/// The app's own colours have a dark value as well as a light one, chosen by
/// the system's appearance, and every pairing used for text still reads in
/// both. Without dark values a page in the dark appearance kept its pale
/// paper while the system drew its title, buttons and dock for a dark screen.
@MainActor
struct AppearancePaletteTests {
    private static let light = UITraitCollection(userInterfaceStyle: .light)
    private static let dark = UITraitCollection(userInterfaceStyle: .dark)
    private typealias Palette = AgentPagePalette.UIColors

    /// Relative luminance of a colour resolved for `traits`, as WCAG defines it.
    private static func luminance(_ color: UIColor, _ traits: UITraitCollection) -> Double {
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.resolvedColor(with: traits).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func linear(_ channel: CGFloat) -> Double {
            let value = Double(channel)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    private static func contrast(_ text: UIColor, on ground: UIColor, _ traits: UITraitCollection) -> Double {
        let first = luminance(text, traits), second = luminance(ground, traits)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    /// The grounds are pale by day and dark by night, and the ink goes the
    /// other way, so no page draws light words on light paper.
    @Test func groundsAndInkInvertWithTheAppearance() {
        for (name, ground) in [("paper", Palette.paper), ("card", Palette.card), ("amber note", Palette.amberWash)] {
            #expect(Self.luminance(ground, Self.light) > 0.75, "\(name) isn't pale by day")
            #expect(Self.luminance(ground, Self.dark) < 0.05, "\(name) isn't dark by night")
        }
        #expect(Self.luminance(Palette.ink, Self.light) < 0.05)
        #expect(Self.luminance(Palette.ink, Self.dark) > 0.7)
    }

    /// Body text reads at 4.5:1 or better on every ground it is set on, in
    /// both appearances, and badge numbers read at 3:1 on amber and brick.
    @Test func textReadsOnItsGroundsInBothAppearances() {
        let text: [(String, UIColor, UIColor)] = [
            ("ink on paper", Palette.ink, Palette.paper),
            ("ink on a card", Palette.ink, Palette.card),
            ("soft ink on paper", Palette.inkSoft, Palette.paper),
            ("soft ink on a card", Palette.inkSoft, Palette.card),
            ("ink on an amber note", Palette.ink, Palette.amberWash),
            ("ink on the reader's chat bubble", Palette.ink, Palette.bubble),
            ("soft ink on the reader's chat bubble", Palette.inkSoft, Palette.bubble),
            ("ink on a transcript card", Palette.ink, Palette.transcriptCard),
            ("soft ink on a transcript card", Palette.inkSoft, Palette.transcriptCard),
            ("the send arrow on its ink disc", Palette.paper, Palette.ink),
        ]
        let badges: [(String, UIColor, UIColor)] = [
            ("a number on amber", Palette.onAmber, Palette.amber),
            ("a number on brick", Palette.onAmber, Palette.brick),
        ]
        for traits in [Self.light, Self.dark] {
            let style = traits.userInterfaceStyle == .dark ? "dark" : "light"
            for (name, foreground, ground) in text {
                #expect(Self.contrast(foreground, on: ground, traits) >= 4.5, "\(name), \(style)")
            }
            for (name, foreground, ground) in badges {
                #expect(Self.contrast(foreground, on: ground, traits) >= 3, "\(name), \(style)")
            }
        }
    }

    /// The reader's chat bubble is a shade off the paper in both appearances,
    /// darker by day and lighter by night: enough to see its edge without
    /// giving it a colour, not so much that it reads as a button.
    @Test func theChatBubbleIsAShadeOffThePaper() {
        for traits in [Self.light, Self.dark] {
            let style = traits.userInterfaceStyle == .dark ? "dark" : "light"
            let ratio = Self.contrast(Palette.paper, on: Palette.bubble, traits)
            #expect(ratio >= 1.08 && ratio <= 1.6, "bubble against paper, \(style): \(ratio)")
            let darker = Self.luminance(Palette.bubble, traits) < Self.luminance(Palette.paper, traits)
            #expect(darker == (style == "light"), "the bubble went the wrong way from the paper, \(style)")
        }
    }

    /// The chat draws on the app's paper and in its ink: no ground there is
    /// the system's white, and the send button isn't the system's blue. The
    /// colours are set in view code that no test here lays out on its own,
    /// so the sources are checked, after the check is shown to catch both.
    @Test func theChatUsesThePagesPaperAndInk() throws {
        func plain(_ chat: String, _ composer: String) -> Bool {
            !chat.contains(".systemBackground") && !composer.contains("backgroundColor = .tintColor")
        }
        #expect(plain(
            "view.backgroundColor = AgentPagePalette.UIColors.paper",
            "configuration.background.backgroundColor = AgentPagePalette.UIColors.ink"))
        #expect(!plain("view.backgroundColor = .systemBackground", ""),
                "the check passes a chat on the system's white")
        #expect(!plain("", "configuration.background.backgroundColor = .tintColor"),
                "the check passes a send button in the system's blue")

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let chat = try AlfonChatSource.read()
        let composer = try String(
            contentsOf: root.appendingPathComponent("Alfonso/Chat/KeyboardAttachedComposer.swift"), encoding: .utf8)
        #expect(chat.contains("final class AlfonChatViewController"), "the scan didn't reach the chat screen")
        #expect(plain(chat, composer), "the chat uses the system's white or blue")
    }

    /// A creature's wash is a pale ground of its hue by day and a dark one by
    /// night, and the page's ink reads on it either way. The neutral tint is
    /// the plain paper.
    @Test func creatureWashesFollowTheAppearance() {
        for hue in [0.0, 0.16, 0.33, 0.58, 0.83] {
            let wash = CreatureTint(hue: hue, accentSaturation: 0.5).washColor
            #expect(Self.luminance(wash, Self.light) > 0.75, "hue \(hue) isn't pale by day")
            #expect(Self.luminance(wash, Self.dark) < 0.05, "hue \(hue) isn't dark by night")
            #expect(Self.contrast(Palette.ink, on: wash, Self.dark) >= 4.5, "ink on hue \(hue) by night")
        }
        let neutral = CreatureTint.neutral.washColor
        for traits in [Self.light, Self.dark] {
            #expect(neutral.resolvedColor(with: traits) == Palette.paper.resolvedColor(with: traits))
        }
    }

    /// Two tints are equal when they come from the same hue and accent, even
    /// though each holds colours made fresh for it.
    @Test func tintsCompareByTheirHue() {
        #expect(CreatureTint(hue: 0.3, accentSaturation: 0.5) == CreatureTint(hue: 0.3, accentSaturation: 0.5))
        #expect(CreatureTint(hue: 0.3, accentSaturation: 0.5) != CreatureTint(hue: 0.31, accentSaturation: 0.5))
        #expect(CreatureTint(hue: 0.3, accentSaturation: 0.5) != CreatureTint(hue: 0.3, accentSaturation: 0.6))
        #expect(CreatureTint.neutral != CreatureTint(hue: 0, accentSaturation: 0))
    }

    /// A notification picture keeps the light wash even when the app is dark
    /// as it draws, so every agent's picture looks the same on the lock screen.
    @Test func aNotificationPictureIsPaleWhateverTheAppearance() throws {
        let creature = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            UIColor(hue: 0.33, saturation: 0.8, brightness: 0.8, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        let previous = UITraitCollection.current
        UITraitCollection.current = Self.dark
        defer { UITraitCollection.current = previous }
        let tint = CreatureTint(hue: 0.33, accentSaturation: 0.62)
        let data = try #require(NotificationPictureWriter.picture(creature: creature, tint: tint))
        let picture = try #require(UIImage(data: data)?.cgImage)

        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn: Bool = pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            // The picture's top-left corner, which is wash and not creature.
            context.draw(picture, in: CGRect(x: 0, y: 1 - CGFloat(picture.height),
                                             width: CGFloat(picture.width), height: CGFloat(picture.height)))
            return true
        }
        try #require(drawn)
        let corner = UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                             blue: CGFloat(pixel[2]) / 255, alpha: 1)
        #expect(Self.luminance(corner, Self.light) > 0.75, "the picture took the dark wash")
    }
}
