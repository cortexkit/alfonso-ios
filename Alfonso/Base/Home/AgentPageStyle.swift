import UIKit

/// The agent page's visual language.
///
/// Each agent is a creature, and its page should feel like its own place
/// rather than a settings list. Three moves carry that: the page takes a wash
/// of the creature's own colour, so scrubbing the dock changes the light of
/// the whole screen; the agent's words (its status, its questions) are set in
/// a serif, as speech, while the app's own labels stay in the rounded system
/// face; and work is drawn as beads on a thread, so a lane's progress reads
/// before a word of it does.
///
/// Every colour has a light and a dark value, chosen by the system's
/// appearance: warm paper by day and warm charcoal by night, each colour
/// keeping its role in both.
package enum AgentPagePalette {
    /// Dynamic colours follow appearance automatically when used on views.
    /// set from one follows an appearance change by itself. One turned into a
    /// `CGColor`, for a layer's border or a gradient, holds a single value, so
    /// it must be resolved against the view's traits and set again when the
    /// appearance changes.
    package typealias UIColors = PaperPalette
}

/// A creature lends its page a wash for the ground and an accent for its threads.
/// The wash can have a different hue in each appearance, so the accent follows it.
package struct CreatureTint: Hashable {
    package struct RGB: Hashable {
        package let red: UInt8
        package let green: UInt8
        package let blue: UInt8

        package var color: UIColor {
            UIColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
        }

        package init(red: UInt8, green: UInt8, blue: UInt8) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    private enum Wash: Hashable {
        case neutral
        case sampled(hue: Double)
        case background(light: RGB, dark: RGB)
    }

    private let wash: Wash
    package let accentColor: UIColor
    package let washColor: UIColor
    /// The light and dark accents' hue, from 0 to 1; nil for the neutral tint.
    package let hue: Double?
    package let darkHue: Double?
    /// How saturated the accent is in the light appearance.
    package let accentSaturation: Double

    /// Warm grey on the plain paper, for an agent whose creature has not
    /// arrived or has no colour to speak of.
    package static let neutral = CreatureTint()

    /// Compare the wash inputs and accent saturation rather than the dynamic
    /// UIKit colours, which are created fresh for each tint.
    package static func == (lhs: CreatureTint, rhs: CreatureTint) -> Bool {
        lhs.wash == rhs.wash && lhs.accentSaturation == rhs.accentSaturation
    }

    /// Hashes what `==` compares, so a tint can sit in a navigation route.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(wash)
        hasher.combine(accentSaturation)
    }

    private init() {
        wash = .neutral
        hue = nil
        darkHue = nil
        accentSaturation = 0
        washColor = AgentPagePalette.UIColors.paper
        accentColor = UIColor(
            light: UIColor(red: 0.52, green: 0.49, blue: 0.45, alpha: 1),
            dark: UIColor(red: 0.66, green: 0.63, blue: 0.59, alpha: 1))
    }

    /// The tint for one hue, whose accent has `accentSaturation` in the light
    /// appearance.
    package init(hue: Double, accentSaturation: Double) {
        wash = .sampled(hue: hue)
        self.hue = hue
        darkHue = hue
        self.accentSaturation = accentSaturation
        washColor = UIColor(
            light: UIColor(hue: hue, saturation: 0.13, brightness: 0.985, alpha: 1),
            dark: UIColor(hue: hue, saturation: 0.38, brightness: 0.15, alpha: 1))
        accentColor = Self.accent(lightHue: hue, darkHue: hue, saturation: accentSaturation)
    }

    package init(lightBackground: RGB, darkBackground: RGB, accentSaturation: Double) {
        wash = .background(light: lightBackground, dark: darkBackground)
        let light = lightBackground.color
        let dark = darkBackground.color
        let lightHue = Self.hue(of: light)
        // The dark background of a grey creature is grey and has no hue. Its
        // zero would read as red.
        let darkHue = Set([darkBackground.red, darkBackground.green, darkBackground.blue]).count == 1
            ? lightHue : Self.hue(of: dark)
        hue = lightHue
        self.darkHue = darkHue
        self.accentSaturation = accentSaturation
        washColor = UIColor(light: light, dark: dark)
        accentColor = Self.accent(lightHue: lightHue, darkHue: darkHue, saturation: accentSaturation)
    }

    private static func hue(of color: UIColor) -> Double {
        var hue: CGFloat = 0
        color.getHue(&hue, saturation: nil, brightness: nil, alpha: nil)
        return Double(hue)
    }

    private static func accent(lightHue: Double, darkHue: Double, saturation: Double) -> UIColor {
        UIColor(
            light: UIColor(hue: lightHue, saturation: saturation, brightness: 0.60, alpha: 1),
            dark: UIColor(hue: darkHue, saturation: saturation * 0.85, brightness: 0.82, alpha: 1))
    }
}

/// A rounded speech bubble with a short tail on its leading edge, pointing
/// back at the creature that is speaking.
package struct SpeechBubbleShape {
    package var cornerRadius: CGFloat = 18
    /// How far down the leading edge the tail sits.
    package var tailY: CGFloat = 26
    package var tailWidth: CGFloat = 9
    package var tailHeight: CGFloat = 14

    /// One outline around the bubble and its tail together. Drawn as two
    /// shapes laid over each other, the bubble's own edge showed as a line
    /// across the base of the tail wherever the outline is stroked.
    package func outline(in rect: CGRect) -> CGPath {
        let body = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius).cgPath
        let top = min(max(tailY - tailHeight / 2, cornerRadius), rect.maxY - cornerRadius - tailHeight)
        // The tail's base sits a little inside the bubble, so the two join
        // into one shape with no gap between them.
        let base = rect.minX + 2
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: base, y: top))
        tail.addQuadCurve(
            to: CGPoint(x: rect.minX - tailWidth, y: top + tailHeight * 0.35),
            control: CGPoint(x: rect.minX - tailWidth * 0.3, y: top + tailHeight * 0.1))
        tail.addQuadCurve(
            to: CGPoint(x: base, y: top + tailHeight),
            control: CGPoint(x: rect.minX - tailWidth * 0.2, y: top + tailHeight * 0.75))
        tail.closeSubpath()
        return body.union(tail)
    }

    package init(cornerRadius: CGFloat = 18, tailY: CGFloat = 26, tailWidth: CGFloat = 9, tailHeight: CGFloat = 14) {
        self.cornerRadius = cornerRadius
        self.tailY = tailY
        self.tailWidth = tailWidth
        self.tailHeight = tailHeight
    }
}

package enum AgentPageGround {
    /// How far down the page the creature’s colour fades into plain paper.
    package static let washHeight: CGFloat = 420
}
