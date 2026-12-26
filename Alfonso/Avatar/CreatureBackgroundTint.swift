import AvatarKit
import UIKit

extension CreatureTint {
    init(lightBackground: Rgb, darkBackground: Rgb, lightIdentity: Rgb) {
        func rgb(_ colour: Rgb) -> RGB {
            RGB(red: colour.r, green: colour.g, blue: colour.b)
        }
        self.init(lightBackground: rgb(lightBackground), darkBackground: rgb(darkBackground),
                  accentSaturation: Self.clampedSaturation(of: lightIdentity))
    }

    private static func clampedSaturation(of identityColour: Rgb) -> Double {
        let body = UIColor(red: CGFloat(identityColour.r) / 255, green: CGFloat(identityColour.g) / 255,
                           blue: CGFloat(identityColour.b) / 255, alpha: 1)
        var saturation: CGFloat = 0
        body.getHue(nil, saturation: &saturation, brightness: nil, alpha: nil)
        return min(0.62, max(0.38, Double(saturation)))
    }

    /// Classic has no background colour in AvatarKit, so it keeps the tint
    /// sampled from its drawing.
    init(picture: UIImage) {
        guard let sample = Self.dominantHue(of: picture) else {
            self = .neutral
            return
        }
        self.init(hue: sample.hue, accentSaturation: min(0.62, max(0.38, sample.saturation)))
    }

    /// The circular mean of the hues of the creature's coloured pixels,
    /// weighted towards the most saturated. Outlines, shadows and grey parts
    /// are skipped: they carry no colour, and a creature's shadow would
    /// otherwise pull every page towards grey.
    static func dominantHue(of image: UIImage) -> (hue: Double, saturation: Double)? {
        guard let cgImage = image.cgImage else { return nil }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var x = 0.0, y = 0.0, weightSum = 0.0, saturationSum = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0.6 else { continue }
            let red = Double(pixels[index]) / 255 / alpha
            let green = Double(pixels[index + 1]) / 255 / alpha
            let blue = Double(pixels[index + 2]) / 255 / alpha
            let top = max(red, green, blue), bottom = min(red, green, blue)
            let delta = top - bottom
            guard top > 0.2, delta > 0.12 else { continue }
            let saturation = delta / top
            var hue: Double
            if top == red {
                hue = (green - blue) / delta
            } else if top == green {
                hue = 2 + (blue - red) / delta
            } else {
                hue = 4 + (red - green) / delta
            }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let weight = alpha * saturation * saturation
            x += cos(hue * 2 * .pi) * weight
            y += sin(hue * 2 * .pi) * weight
            weightSum += weight
            saturationSum += saturation * weight
        }
        guard weightSum > 0 else { return nil }
        var mean = atan2(y, x) / (2 * .pi)
        if mean < 0 { mean += 1 }
        return (mean, saturationSum / weightSum)
    }
}

/// A background tint depends on the avatar record, not the raster size, mood or shadow.
@MainActor
final class CreatureBackgroundTintCache {
    private struct Colours: Sendable {
        let lightBackground: Rgb
        let darkBackground: Rgb
        let lightIdentity: Rgb

        var tint: CreatureTint {
            CreatureTint(lightBackground: lightBackground, darkBackground: darkBackground, lightIdentity: lightIdentity)
        }
    }

    private enum Entry {
        case preparing(Task<Colours?, Never>)
        case ready(CreatureTint)
    }

    private var entries: [AgentAvatar: Entry] = [:]

    func tint(for avatar: ResolvedAgentAvatar) -> CreatureTint? {
        guard case let .ready(tint) = entries[Self.key(for: avatar)] else { return nil }
        return tint
    }

    func prepare(_ avatars: [ResolvedAgentAvatar]) async {
        var pending: [AgentAvatar: Task<Colours?, Never>] = [:]
        for avatar in avatars where avatar.type != classicAvatarType {
            let key = Self.key(for: avatar)
            switch entries[key] {
            case .ready: continue
            case .preparing(let task): pending[key] = task
            case nil:
                let task = Task.detached { Self.lookup(avatar) }
                entries[key] = .preparing(task)
                pending[key] = task
            }
        }
        for (key, task) in pending {
            let colours = await task.value
            if case .preparing = entries[key] {
                entries[key] = .ready(colours?.tint ?? .neutral)
            }
        }
    }

    private static func key(for avatar: ResolvedAgentAvatar) -> AgentAvatar {
        AgentAvatar(fingerprint: avatar.fingerprint, type: avatar.type, version: avatar.version)
    }

    private nonisolated static func lookup(_ avatar: ResolvedAgentAvatar) -> Colours? {
        guard let version = avatar.version.flatMap(UInt32.init(exactly:)),
              let genome = AvatarRenderer.genomeBytes(fromHex: avatar.genome),
              let light = try? backgroundColourViaCore(genomeBytes: genome, type: avatar.type, version: version, appearance: .light),
              let dark = try? backgroundColourViaCore(genomeBytes: genome, type: avatar.type, version: version, appearance: .dark),
              let identity = try? identityColourViaCore(genomeBytes: genome, type: avatar.type, version: version, appearance: .light)
        else { return nil }
        return Colours(lightBackground: light, darkBackground: dark, lightIdentity: identity)
    }
}
