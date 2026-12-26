import AvatarKit
import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

enum CreatureBackgroundReferences {
    struct Corpus: Decodable { let pairs: [Pair] }

    struct Pair: Decodable {
        struct Override: Decodable { let offset: Int; let value: UInt8 }
        let genome: String
        let genomeHex: String
        let overrides: [Override]
        let type: String
        let version: UInt32
        let identityRgb: [UInt8]
        let identityDarkRgb: [UInt8]
        let backgroundRgb: [UInt8]?
        let backgroundDarkRgb: [UInt8]?

        func avatar() throws -> ResolvedAgentAvatar {
            let hex = try String(contentsOf: Self.url(genomeHex), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let genome: String
            if overrides.isEmpty {
                genome = hex
            } else {
                var bytes = try #require(AvatarRenderer.genomeBytes(fromHex: hex))
                for entry in overrides { bytes[entry.offset] = entry.value }
                genome = bytes.map { String(format: "%02x", $0) }.joined()
            }
            return ResolvedAgentAvatar(agentId: self.genome, fingerprint: genome, genome: genome,
                                       type: type, version: Int(version))
        }

        static func url(_ path: String) -> URL {
            // Unchanged base and classic genomes are already held with the identity references.
            let fixtures = path.hasSuffix("-flip.hex") ? dark : dark.deletingLastPathComponent()
                .appendingPathComponent("avatar-identity-colour-v1")
            return fixtures.appendingPathComponent("genomes/\(path)")
        }
    }

    static let dark = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/avatar-dark-colours-v2")

    static func pairs() throws -> [Pair] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Corpus.self, from: Data(contentsOf: dark.appendingPathComponent("pairs.json"))).pairs
    }
}

@MainActor
struct CreatureBackgroundTintTests {
    @Test func theDarkColourReferencesMatchThePinnedDigests() throws {
        let files = [
            "README.md": "3098a80755de74fc20f7d5988de79a1de6adee4f19b7e5395e982685d2304899",
            "pairs.json": "0e6c2c70704c91f55d04aae7b392d88b3e9ac7e4ec78afca577e95f9cd90165e",
        ]
        for (file, digest) in files {
            let data = try Data(contentsOf: CreatureBackgroundReferences.dark.appendingPathComponent(file))
            #expect(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == digest, "\(file)")
        }
        let paths = Set(try CreatureBackgroundReferences.pairs().map(\.genomeHex)).sorted()
        var genomes = SHA256()
        for path in paths {
            genomes.update(data: Data("\(path)\0".utf8))
            genomes.update(data: try Data(contentsOf: CreatureBackgroundReferences.Pair.url(path)))
        }
        #expect(genomes.finalize().map { String(format: "%02x", $0) }.joined()
                == "192b94a027395c3affda39179008ba0a405d2c5ef89e05657927f5b71d594e52")
    }

    @Test func preparedTintsUseTheGoldenWashAndAccentInEachAppearance() async throws {
        let pairs = try CreatureBackgroundReferences.pairs()
        let renderer = AvatarRenderer()
        let examples: [(String, String, UInt32)] = [
            ("wild-port-0005", "creature.wild", 3), ("wild-port-0077", "creature.wild", 3),
            ("wild-port-0031", "creature.wild", 4), ("wild-port-0031-flip", "creature.small-robots", 2),
            ("wild-port-0005-flip", "creature.knitted-toys", 2),
        ]
        for (name, type, version) in examples {
            let pair = try #require(pairs.first { $0.genome == name && $0.type == type && $0.version == version && $0.overrides.isEmpty })
            let avatar = try pair.avatar()
            let genome = try #require(AvatarRenderer.genomeBytes(fromHex: avatar.genome))
            let identity = try identityColourViaCore(genomeBytes: genome, type: type, version: version, appearance: .light)
            let identityDark = try identityColourViaCore(genomeBytes: genome, type: type, version: version, appearance: .dark)
            let lightWash = try backgroundColourViaCore(genomeBytes: genome, type: type, version: version, appearance: .light)
            let darkWash = try backgroundColourViaCore(genomeBytes: genome, type: type, version: version, appearance: .dark)
            let light = try #require(pair.backgroundRgb)
            let dark = try #require(pair.backgroundDarkRgb)
            #expect([identity.r, identity.g, identity.b] == pair.identityRgb)
            #expect([identityDark.r, identityDark.g, identityDark.b] == pair.identityDarkRgb)
            #expect([lightWash.r, lightWash.g, lightWash.b] == light)
            #expect([darkWash.r, darkWash.g, darkWash.b] == dark)

            let request = Self.request(avatar)
            await renderer.prepare([request])
            let tint = try #require(renderer.preparedFace(request)?.tint)
            let saturation = min(0.62, max(0.38, hueAndSaturation(pair.identityRgb).saturation))
            #expect(tint == CreatureTint(lightBackground: lightWash, darkBackground: darkWash, lightIdentity: identity))
            for (style, wash, multiplier, brightness) in [
                (UIUserInterfaceStyle.light, light, 1.0, 0.60), (.dark, dark, 0.85, 0.82),
            ] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                let washColor = tint.washColor.resolvedColor(with: traits)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
                #expect(washColor.getRed(&r, green: &g, blue: &b, alpha: &alpha))
                #expect([r, g, b].map { Int(($0 * 255).rounded()) } == wash.map(Int.init), "\(name), \(style)")
                #expect(alpha == 1)

                let expectedHue = hueAndSaturation(wash).hue
                let accent = tint.accentColor.resolvedColor(with: traits)
                var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
                #expect(accent.getHue(&h, saturation: &s, brightness: &v, alpha: &alpha))
                #expect(abs(Double(h) - expectedHue) < 0.0001, "\(name), \(style)")
                #expect(abs(Double(s) - saturation * multiplier) < 0.0001)
                #expect(abs(Double(v) - brightness) < 0.0001)
                #expect(alpha == 1)
            }
        }
    }

    @Test func classicKeepsTheTintSampledFromItsPicture() async throws {
        let pair = try #require(CreatureBackgroundReferences.pairs().first { $0.type == classicAvatarType })
        let avatar = try pair.avatar()
        let genome = try #require(AvatarRenderer.genomeBytes(fromHex: avatar.genome))
        for appearance in [Appearance.light, .dark] {
            #expect(throws: CoreRenderError.unsupportedType) {
                try backgroundColourViaCore(genomeBytes: genome, type: avatar.type, version: pair.version, appearance: appearance)
            }
        }
        let renderer = AvatarRenderer()
        let request = Self.request(avatar)
        await renderer.prepare([request])
        let prepared = try #require(renderer.preparedFace(request))
        let image = try #require(prepared.image)
        #expect(prepared.tint == CreatureTint(picture: image))

        let red = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        #expect(renderer.tint(for: avatar, creature: red) == CreatureTint(hue: 0, accentSaturation: 0.62))
        #expect(renderer.tint(for: avatar) == .neutral)
    }

    @Test func equalityUsesBothBackgroundRGBsAndTheClampedSaturation() {
        let light = Rgb(r: 240, g: 0, b: 0)
        let dark = Rgb(r: 64, g: 0, b: 0)
        let identity = Rgb(r: 255, g: 0, b: 0)
        let tint = CreatureTint(lightBackground: light, darkBackground: dark, lightIdentity: identity)
        let same = CreatureTint(lightBackground: light, darkBackground: dark, lightIdentity: Rgb(r: 0, g: 255, b: 0))
        let otherLight = CreatureTint(lightBackground: Rgb(r: 239, g: 0, b: 0), darkBackground: dark, lightIdentity: identity)
        let otherDark = CreatureTint(lightBackground: light, darkBackground: Rgb(r: 65, g: 0, b: 0), lightIdentity: identity)
        let otherSaturation = CreatureTint(lightBackground: light, darkBackground: dark, lightIdentity: Rgb(r: 200, g: 100, b: 100))
        #expect(tint == same)
        #expect(Set([tint, same, otherDark, otherLight, otherSaturation]).count == 4)
    }

    @Test func aGreyDarkBackgroundTakesItsHueFromTheLightOne() throws {
        let tint = CreatureTint(lightBackground: Rgb(r: 220, g: 230, b: 250), darkBackground: Rgb(r: 31, g: 31, b: 31),
                                lightIdentity: Rgb(r: 120, g: 120, b: 120))
        #expect(tint.darkHue == tint.hue)
        #expect(try #require(tint.hue) > 0.5)
    }

    private func hueAndSaturation(_ rgb: [UInt8]) -> (hue: Double, saturation: Double) {
        let r = Double(rgb[0]), g = Double(rgb[1]), b = Double(rgb[2])
        let peak = max(r, g, b), delta = peak - min(r, g, b)
        let sector: Double
        if delta == 0 { sector = 0 }
        else if peak == r { sector = (g - b) / delta }
        else if peak == g { sector = 2 + (b - r) / delta }
        else { sector = 4 + (r - g) / delta }
        return ((sector < 0 ? sector + 6 : sector) / 6, peak == 0 ? 0 : delta / peak)
    }

    private static func request(_ avatar: ResolvedAgentAvatar) -> AvatarRenderer.Request {
        AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 44, height: 44), scale: 1)
    }
}
