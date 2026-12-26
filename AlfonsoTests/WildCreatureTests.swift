import AvatarCore
import AvatarKit
import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Checks that the package still produces its reference wild trees and that
/// the app displays the corresponding core images. The genomes and trees are
/// copied from AvatarKit release tags `avatarkit-core-only-v1.2` (v1 neutral
/// and working creatures), `avatarkit-wild-v2` (all v2 moods), and
/// `avatar-wild-v3` (all v3 moods and the 256px neutral image). The v3 files
/// come byte for byte from `vectors/wild`, `vectors/tree`, and `vectors/image`
/// at tag object `e5bc41c205177966514343486996442c61e9abbc`, commit
/// `9055fa71f3440892cd974e944da3ab573fced8d2`.
@MainActor
struct WildCreatureTests {
    private static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    private static let fixtures = tests.appendingPathComponent("Fixtures/avatarkit-wild-v1")
    private static let version2Fixtures = tests.appendingPathComponent("Fixtures/avatarkit-wild-v2")
    private static let version3Fixtures = tests.appendingPathComponent("Fixtures/avatarkit-wild-v3")
    private static let colourFixtures = tests.appendingPathComponent("Fixtures/avatarkit-colour-versions-v1")
    /// A classic genome: 1,024 bytes, far shorter than a wild one.
    private static let classicGenomeHex = String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64)

    private static let digests: [(URL, String)] = [
        (fixtures.appendingPathComponent("manifest.json"),
         "5d192dcb245543f1579ef6e76823ac5e4407d1267be6cac841a48d531a81f859"),
        (fixtures.appendingPathComponent("wild-port-0005.hex"),
         "29092c973687a3a99ef294aa1fb2fbf68cafe37e7cc61dce1cca5f1ae1ea78b5"),
        (fixtures.appendingPathComponent("wild-port-0005__working.json"),
         "f8278b8820bd9960a4932d061163c40d0f0495a691fd94b3fdb633bbe62e27a8"),
        (fixtures.appendingPathComponent("wild-port-0007.hex"),
         "531c4cb56e9afed239f8ed7d3427f2d277aff6ec7374ece7a88194302f35b303"),
        (fixtures.appendingPathComponent("wild-port-0007__neutral.json"),
         "7d067a9e77d7195f5c682e6e3577fd0841e908841594efc6a64c6f33b600717d"),
        (version2Fixtures.appendingPathComponent("corpus.tsv"),
         "7feddcd729948e94e64f0e10192cd14e0ce9836fc47211adafed2fdb28d00cd9"),
        (version2Fixtures.appendingPathComponent("manifest.json"),
         "16c774eebd67470d1d34e781beff585d2eb7419d8e65a0724a3dc86bd8cb8d43"),
        (version2Fixtures.appendingPathComponent("wild-port-0022.hex"),
         "9a999e964f60dee52ef3af5840137a54af799ed24c727123f83a7156d382244f"),
        (version2Fixtures.appendingPathComponent("wild-port-0022__neutral.json"),
         "c3c7f3953f0736a81e5ea7324d7884e5fcfa8a431fc8ac56832350548adaa35e"),
        (version2Fixtures.appendingPathComponent("wild-port-0022__v2__blocked.json"),
         "7102cbdb69a0550f430568bb7ef4be10c4e88bb9bdbfc9987424780ab378b179"),
        (version2Fixtures.appendingPathComponent("wild-port-0022__v2__happy.json"),
         "9f52940b175d556d40f7243b4e872dade554401b187aa243576f75c87603cbcf"),
        (version2Fixtures.appendingPathComponent("wild-port-0022__v2__neutral.json"),
         "c3c7f3953f0736a81e5ea7324d7884e5fcfa8a431fc8ac56832350548adaa35e"),
        (version2Fixtures.appendingPathComponent("wild-port-0022__v2__sad.json"),
         "f47fbcabf239e762e3693543b91ebdfdd17f62fac0a144eebc975badf1afdf03"),
        (version2Fixtures.appendingPathComponent("wild-port-0022__v2__sleepy.json"),
         "15a7b3abf84f9ef36bc1cd7bcf171da4181d63dd76e4fb32118b27c66f16c50d"),
        (version2Fixtures.appendingPathComponent("wild-port-0022__v2__waiting.json"),
         "4b11d73428f5496f524f897436425cf629aece8f2a923ce99aeba6d0a0e642e4"),
        (version2Fixtures.appendingPathComponent("wild-port-0022__v2__working.json"),
         "2d08798470e1c4aec0cf4d94a78796ef7c20588f0800532ca5ba57fa2b82ba9b"),
        (version3Fixtures.appendingPathComponent("corpus.tsv"),
         "4ed0448c05e6ee033639903c09aceb1c7360c9d35fc97de0be2bcf888f572627"),
        (version3Fixtures.appendingPathComponent("manifest.json"),
         "b7175484b448740df0c988ed7ec755f621db3252b8b09f8afa005f3efddd4634"),
        (version3Fixtures.appendingPathComponent("wild-port-0869.hex"),
         "3b397fb5b968dd95262a6a3974e83e2bcd3f827751b05ccd81f93ef2c0419b43"),
        (version3Fixtures.appendingPathComponent("wild-port-0869__v2__neutral.json"),
         "5a9742a027cf6c249caa51535de5739105adf7d7178ce5f253589118e1ff04d8"),
        (version3Fixtures.appendingPathComponent("wild-port-0869__v3__blocked.json"),
         "a1e1ae54e4713ea5208c967ec49dc5a0421ba77e0c319ae6212d944b763e5799"),
        (version3Fixtures.appendingPathComponent("wild-port-0869__v3__happy.json"),
         "416f72a8e37aa648a868b84246f1c96260ad3e65f2465fa6028b88f4b19fb08f"),
        (version3Fixtures.appendingPathComponent("wild-port-0869__v3__neutral.json"),
         "1e5d7f3594163cf2efa09204def221c053a899f4fe95d1ac729774234afc9f3c"),
        (version3Fixtures.appendingPathComponent("wild-port-0869__v3__sad.json"),
         "599c2e6fd38e30180d7a1628ef08931f61e79c068d1808c2fe84051c16f09544"),
        (version3Fixtures.appendingPathComponent("wild-port-0869__v3__sleepy.json"),
         "a92a8f101256e912eb79ab3e3d5fedbea90d4e380d59b2f4ca03a9811bd0c689"),
        (version3Fixtures.appendingPathComponent("wild-port-0869__v3__waiting.json"),
         "e9a4e2bda869c65ea288a4746ed4dc3a67805ca8497ebfa6a0a8934f761280e9"),
        (version3Fixtures.appendingPathComponent("wild-port-0869__v3__working.json"),
         "0800e2b43e617353c1ca7f1cebb5b51697ebfead2f732d8894e52e252754a8a1"),
        (version3Fixtures.appendingPathComponent(
            "wild__wild-port-0869__v3__neutral__256px__keep__premultiplied.png"),
         "547fcdc6ab9ff46d224ae73af146a79c79b9189b9f87c5e0a92988b0c2810675"),
    ]

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private static func drawing(_ url: URL) throws -> RenderTree {
        try decodeRenderTreeJson(Array(try Data(contentsOf: url)))
    }

    private static var genome0007: String {
        get throws { try text(fixtures.appendingPathComponent("wild-port-0007.hex")) }
    }

    private static var genome0022: String {
        get throws { try text(version2Fixtures.appendingPathComponent("wild-port-0022.hex")) }
    }

    private static var genome0869: String {
        get throws { try text(version3Fixtures.appendingPathComponent("wild-port-0869.hex")) }
    }

    private static func avatar(genome: String, version: Int? = 1, fingerprint: String) -> ResolvedAgentAvatar {
        ResolvedAgentAvatar(
            agentId: "agent-wild", fingerprint: fingerprint, genome: genome,
            type: wildAvatarType, version: version)
    }

    private static func request(
        _ avatar: ResolvedAgentAvatar, mood: Mood = .neutral, withoutGroundShadow: Bool = false
    ) -> AvatarRenderer.Request {
        AvatarRenderer.Request(
            avatar: avatar, size: CGSize(width: 40, height: 40), scale: 3, mood: mood,
            withoutGroundShadow: withoutGroundShadow)
    }

    private final class Recorder {
        var diagnostics: [String] = []
    }

    private static func renderer(_ recorder: Recorder, tally: AvatarGenerationTally = AvatarGenerationTally()) -> AvatarRenderer {
        AvatarRenderer(
            resources: AvatarRenderResources(notificationCenter: NotificationCenter()),
            reportDiagnostic: { recorder.diagnostics.append($0) },
            generate: tally.generator)
    }

    private static func tree(for request: AvatarRenderer.Request) throws -> RenderTree {
        try renderTreeViaCore(
            genomeBytes: #require(AvatarRenderer.genomeBytes(fromHex: request.avatar.genome)),
            type: request.avatar.type, version: UInt32(#require(request.avatar.version)), mood: request.mood)
    }

    private static func pixels(of image: UIImage?) throws -> Data {
        let bytes = try #require(image?.cgImage?.dataProvider?.data)
        return bytes as Data
    }

    private static func expectedPixels(for request: AvatarRenderer.Request) throws -> Data {
        let output = try renderImageViaCore(
            genomeBytes: #require(AvatarRenderer.genomeBytes(fromHex: request.avatar.genome)),
            type: request.avatar.type, version: UInt32(#require(request.avatar.version)), mood: request.mood,
            sizePx: UInt32(request.size.width * request.scale),
            options: AvatarImageOptions(groundShadow: request.withoutGroundShadow ? .drop : .keep))
        return Data(output.pixels)
    }

    private struct GoldenPixels {
        let width: Int
        let height: Int
        let pixels: [UInt8]
    }

    private struct GoldenImageError: Error, CustomStringConvertible {
        let description: String
    }

    /// AvatarKit's cross-system image rule: every channel is within 8/255 and
    /// at most 0.1% of pixels differ, with one differing pixel allowed in a
    /// small image. This absorbs only the platform maths library's last-bit
    /// differences at clipped antialiased edges.
    private static func expectImage(_ image: UIImage?, matchesGoldenAt url: URL) throws {
        let actualImage = try #require(image?.cgImage)
        let golden = try decodeGoldenPNG(
            Data(contentsOf: url), label: url.lastPathComponent)
        #expect(actualImage.width == golden.width)
        #expect(actualImage.height == golden.height)
        let actual = [UInt8](try pixels(of: image))
        #expect(actual.count == golden.pixels.count)
        guard actual.count == golden.pixels.count, actual.count % 4 == 0 else { return }
        if actual == golden.pixels { return }

        var maxChannel = 0
        var differingPixels = 0
        for pixel in stride(from: 0, to: actual.count, by: 4) {
            var differs = false
            for channel in pixel..<pixel + 4 where actual[channel] != golden.pixels[channel] {
                differs = true
                maxChannel = max(maxChannel, abs(Int(actual[channel]) - Int(golden.pixels[channel])))
            }
            if differs { differingPixels += 1 }
        }
        let pixelCount = actual.count / 4
        let allowedDifferingPixels = max(1, pixelCount / 1_000)
        #expect(
            maxChannel <= 8 && differingPixels <= allowedDifferingPixels,
            Comment(rawValue: "\(url.lastPathComponent): max channel difference \(maxChannel)/255, "
                + "\(differingPixels) of \(pixelCount) pixels differ; tolerance is 8/255 "
                + "on at most \(allowedDifferingPixels) pixels"))
    }

    /// Decodes the reference's non-interlaced 8-bit RGBA PNG without ImageIO,
    /// so decoding cannot premultiply or colour-convert the stored bytes.
    private static func decodeGoldenPNG(_ data: Data, label: String) throws -> GoldenPixels {
        let bytes = [UInt8](data)
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard bytes.count >= signature.count, Array(bytes[0..<signature.count]) == signature else {
            throw GoldenImageError(description: "\(label): not a PNG file")
        }
        func bigEndian(_ start: Int) -> Int {
            bytes[start..<start + 4].reduce(0) { $0 << 8 | Int($1) }
        }

        // Each chunk is a 4-byte length, a 4-byte type, the data and a 4-byte CRC.
        var offset = signature.count
        var header: [UInt8]?
        var compressed: [UInt8] = []
        var ended = false
        while !ended {
            guard offset + 8 <= bytes.count else {
                throw GoldenImageError(description: "\(label): truncated chunk header")
            }
            let length = bigEndian(offset)
            let type = String(decoding: bytes[offset + 4..<offset + 8], as: UTF8.self)
            let dataStart = offset + 8
            guard dataStart + length + 4 <= bytes.count else {
                throw GoldenImageError(description: "\(label): truncated \(type) chunk")
            }
            let chunk = bytes[dataStart..<dataStart + length]
            switch type {
            case "IHDR": header = Array(chunk)
            case "IDAT": compressed += chunk
            case "IEND": ended = true
            default: break
            }
            offset = dataStart + length + 4
        }

        guard let header, header.count == 13 else {
            throw GoldenImageError(description: "\(label): missing or malformed IHDR")
        }
        let width = header[0..<4].reduce(0) { $0 << 8 | Int($1) }
        let height = header[4..<8].reduce(0) { $0 << 8 | Int($1) }
        // Bit depth 8, colour type 6 (RGBA), standard compression and filtering,
        // no interlacing.
        guard Array(header[8..<13]) == [8, 6, 0, 0, 0] else {
            throw GoldenImageError(description: "\(label): not a non-interlaced 8-bit RGBA PNG")
        }

        // Foundation's zlib algorithm reads the raw DEFLATE data between the
        // stream's 2-byte header and its 4-byte Adler-32 checksum.
        guard compressed.count > 6 else {
            throw GoldenImageError(description: "\(label): image data too short")
        }
        let deflate = Data(compressed[2..<compressed.count - 4])
        let inflated = [UInt8](try (deflate as NSData).decompressed(using: .zlib) as Data)
        let rowBytes = width * 4
        guard inflated.count == height * (rowBytes + 1) else {
            throw GoldenImageError(description: "\(label): image data has the wrong length")
        }

        // Each row starts with a filter byte; undo the filter against the row
        // above and the pixel to the left, as the PNG specification defines.
        var pixels = [UInt8](repeating: 0, count: height * rowBytes)
        for row in 0..<height {
            let source = row * (rowBytes + 1)
            let filter = inflated[source]
            let target = row * rowBytes
            for column in 0..<rowBytes {
                let left = column >= 4 ? Int(pixels[target + column - 4]) : 0
                let up = row > 0 ? Int(pixels[target - rowBytes + column]) : 0
                let upLeft = row > 0 && column >= 4 ? Int(pixels[target - rowBytes + column - 4]) : 0
                let predictor: Int
                switch filter {
                case 0: predictor = 0
                case 1: predictor = left
                case 2: predictor = up
                case 3: predictor = (left + up) / 2
                case 4:
                    let estimate = left + up - upLeft
                    let toLeft = abs(estimate - left)
                    let toUp = abs(estimate - up)
                    let toUpLeft = abs(estimate - upLeft)
                    if toLeft <= toUp && toLeft <= toUpLeft {
                        predictor = left
                    } else if toUp <= toUpLeft {
                        predictor = up
                    } else {
                        predictor = upLeft
                    }
                default:
                    throw GoldenImageError(description: "\(label): unknown filter \(filter) in row \(row)")
                }
                pixels[target + column] = UInt8((Int(inflated[source + 1 + column]) + predictor) & 0xFF)
            }
        }
        return GoldenPixels(width: width, height: height, pixels: pixels)
    }

    /// A hosted test gets both products from the app. A separate AvatarKit
    /// dependency makes Xcode embed a framework as well as linking the same
    /// classes into the app through AvatarStage.
    @Test func onlyTheHostLinksTheCreatureProducts() throws {
        let file = Self.tests.deletingLastPathComponent().appendingPathComponent("Alfonso.xcodeproj/project.pbxproj")
        let project = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
        let objects = try #require((project as? [String: Any])?["objects"] as? [String: [String: Any]])
        func products(_ target: String) throws -> Set<String> {
            let item = try #require(objects.values.first {
                $0["isa"] as? String == "PBXNativeTarget" && $0["name"] as? String == target
            })
            let ids = try #require(item["packageProductDependencies"] as? [String])
            return Set(try ids.map { id in try #require(objects[id]?["productName"] as? String) })
        }
        let creatures: Set<String> = ["AvatarKit", "AvatarStage"]
        let host = try products("Alfonso")
        let tests = try products("AlfonsoTests")
        #expect(creatures.isSubset(of: host))
        #expect(creatures.isDisjoint(with: tests))
    }

    @Test func theReferenceFilesMatchThePinnedDigests() throws {
        for (url, pinned) in Self.digests {
            #expect(Self.digest(try Data(contentsOf: url)) == pinned, "\(url.lastPathComponent) changed")
        }
    }

    /// The app's package retains the output of the original 2D
    /// colour references. The fixture manifest still names the release that
    /// produced the files.
    @Test func theAppPinsThePackageWithTheVerifiedReferences() throws {
        let project = try Self.text(Self.tests.deletingLastPathComponent()
            .appendingPathComponent("project.yml"))
        let manifest = try Self.colourManifest()
        #expect(manifest.producerTag == "avatar-colour-versions-v1")
        #expect(manifest.producerSha == "3ee161e2b0a2e75efb08357057627c81409bb83e")
        #expect(project.contains("revision: 27ad42a84b7e5bbf9cec078045734a0c6e6b532f"))
        #expect(Set(manifest.genomesByCreature.keys) == Set(ColourCreature.allCases.map(\.rawValue)))
    }

    @Test func theManifestNamesTheTypeAndVersionTheAppDraws() throws {
        let manifest = try #require(try JSONSerialization.jsonObject(
            with: Data(contentsOf: Self.fixtures.appendingPathComponent("manifest.json"))) as? [String: Any])
        #expect(manifest["type"] as? String == wildAvatarType)
        #expect(manifest["version"] as? Int == 1)
        #expect(manifest["genome_bytes"] as? Int == 16_384)
    }

    @Test func theNewManifestCarriesVersionsPerVector() throws {
        let data = try Data(contentsOf: Self.version2Fixtures.appendingPathComponent("manifest.json"))
        let manifest = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(manifest["type"] as? String == wildAvatarType)
        #expect(manifest["genome_bytes"] as? Int == 16_384)
        #expect(manifest["version"] == nil)
        let vectors = try #require(manifest["vectors"] as? [[String: Any]])
        let sample = vectors.filter { $0["project_id"] as? String == "wild-port-0022" }
        #expect(sample.count == 2)
        #expect(Set(sample.compactMap { $0["version"] as? Int }) == [1, 2])
    }

    @Test func theVersionThreeManifestKeepsVersionTwoAndAddsVersionThree() throws {
        let data = try Data(contentsOf: Self.version3Fixtures.appendingPathComponent("manifest.json"))
        let manifest = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(manifest["type"] as? String == wildAvatarType)
        #expect(manifest["genome_bytes"] as? Int == 16_384)
        let vectors = try #require(manifest["vectors"] as? [[String: Any]])
        let sample = vectors.filter { $0["project_id"] as? String == "wild-port-0869" }
        #expect(sample.count == 2)
        #expect(Set(sample.compactMap { $0["version"] as? Int }) == [2, 3])
        let version3 = try #require(sample.first { $0["version"] as? Int == 3 })
        #expect(version3["moods"] as? [String] == [
            "neutral", "working", "happy", "waiting", "blocked", "sad", "sleepy",
        ])
    }

    /// Checksums of `wild-port-0007`'s neutral drawings (`<kind>/tree/…json`) in the repository of AvatarKit, the library that
    /// draws the creatures, at its tag `avatar-grown-v1`, the same at `avatar-grown-v2`. The files themselves have 1.5 MB.
    private static let richerDrawings: [ColourCreature: String] = [
        .wild: "981b53f79dfc6a43a3d4b5ff88f1a83d5dceaad41dd2887729ffaee3ecf6277b",
        .wildPlus: "a65f2c9b618c613dfc7f0729372a3bb34183bf5a0948c1c0b845a82763d00c1a",
        .sprouts: "67de74825aec0a8687ed4e40351c95f5fc339e4680245f285e05d6b2e26936f7",
        .smallRobots: "2ace55d5041a8f072cb154dde653744cf177308b85de86b18cc72788fe061428",
        .pixelCritters: "da3dc1db7f26cf48e3e7a4579b307774445a59e5c23f817d8e6404812781be8b",
        .knittedToys: "2cb24a13ebf36a945fa9af7d7e566d3d6e9d1835a3796a8e17ed40084ff1517b",
        .drawnHeads: "cf21fc4348e54731f9960172741ed103dfdff78c53679e90a3f39459173f6390",
    ]

    /// The versions with richer shapes, which the library gives to new Fonsos, are drawn as AvatarKit recorded them.
    @Test(arguments: ColourCreature.allCases)
    func theRicherVersionsAreDrawnAsRecorded(_ creature: ColourCreature) async throws {
        let request = try Self.colourRequest(creature, genomeID: "wild-port-0007", version: creature == .wild ? 6 : 4)
        #expect(Self.digest(try Self.colourTreeJSON(for: request)) == Self.richerDrawings[creature])
        let recorder = Recorder()
        let renderer = Self.renderer(recorder)
        await renderer.prepare([request])
        #expect(try Self.pixels(of: renderer.cachedImage(request)) == Self.expectedPixels(for: request))
        #expect(recorder.diagnostics.isEmpty, "\(recorder.diagnostics)")
    }

    @Test func aNewFonsosCreatureHasTheLibrarysNewestWildVersion() throws {
        let avatar = HiringForm.wildAvatar(seed: "new")
        let wild = try #require(avatarTypes().first { $0.wire == avatar.type })
        #expect(avatar.version == Int(wild.currentVersion) && avatar.version == 6)
    }

    @Test(arguments: ColourCreature.allCases)
    func theNewDrawingChangesOnlyTheBlockedExpression(_ creature: ColourCreature) async throws {
        let kind = try #require(avatarTypes().first { $0.wire == creature.wireType })
        #expect(kind.versions == (creature == .wild ? [1, 2, 3, 4, 5, 6] : [1, 2, 3, 4]))
        #expect(kind.currentVersion == (creature == .wild ? 6 : 4))
        let pair = try #require(Self.colourManifest().genomesByCreature[creature.rawValue])
        let old = try Self.colourRequest(creature, genomeID: pair.paletteOn, version: creature.version)
        let new = try Self.colourRequest(creature, genomeID: pair.paletteOn, version: creature.version + 1)
        let renderer = Self.renderer(Recorder())
        for mood in [Mood.blocked, .waiting, .neutral, .working, .happy, .sad, .sleepy] {
            let before = Self.request(old.avatar, mood: mood)
            let after = Self.request(new.avatar, mood: mood)
            await renderer.prepare([before, after])
            let previous = try Self.pixels(of: renderer.cachedImage(before))
            let current = try Self.pixels(of: renderer.cachedImage(after))
            #expect((previous != current) == (mood == .blocked), "\(creature.rawValue) · \(mood.rawValue)")
            if mood == .blocked {
                #expect(try current == Self.expectedPixels(for: after))
                let oldTint = try #require(renderer.preparedFace(before)?.tint)
                #expect(renderer.preparedFace(after)?.tint == oldTint)
            }
        }
    }

    @Test func aPreparedWildCreatureIsDrawnAsItsReferenceDrawing() async throws {
        let recorder = Recorder()
        let renderer = Self.renderer(recorder)
        let request = Self.request(Self.avatar(genome: try Self.genome0007, fingerprint: "wild-0007"))
        await renderer.prepare([request])
        #expect(recorder.diagnostics.isEmpty, "\(recorder.diagnostics)")
        let reference = try Self.drawing(Self.fixtures.appendingPathComponent("wild-port-0007__neutral.json"))
        #expect(try Self.tree(for: request) == reference)
        #expect(try Self.pixels(of: renderer.image(request)) == Self.expectedPixels(for: request))
    }

    @Test func theMoodReachesTheGenerator() async throws {
        let renderer = Self.renderer(Recorder())
        let genome = try Self.text(Self.fixtures.appendingPathComponent("wild-port-0005.hex"))
        let request = Self.request(Self.avatar(genome: genome, fingerprint: "wild-0005"), mood: .working)
        await renderer.prepare([request])
        let reference = try Self.drawing(Self.fixtures.appendingPathComponent("wild-port-0005__working.json"))
        #expect(try Self.tree(for: request) == reference)
        #expect(try Self.pixels(of: renderer.image(request)) == Self.expectedPixels(for: request))
    }

    @Test(arguments: [Mood.neutral, .working, .happy, .waiting, .blocked, .sad, .sleepy])
    func aVersionTwoMoodMatchesItsReferenceDrawing(_ mood: Mood) async throws {
        let recorder = Recorder()
        let renderer = Self.renderer(recorder)
        let avatar = Self.avatar(genome: try Self.genome0022, version: 2, fingerprint: "wild-0022")
        let request = Self.request(avatar, mood: mood)
        await renderer.prepare([request])

        let reference = try Self.drawing(Self.version2Fixtures
            .appendingPathComponent("wild-port-0022__v2__\(mood.rawValue).json"))
        #expect(try Self.tree(for: request) == reference)
        #expect(try Self.pixels(of: renderer.cachedImage(request)) == Self.expectedPixels(for: request))
        #expect(recorder.diagnostics.isEmpty)
    }

    @Test(arguments: [Mood.neutral, .working, .happy, .waiting, .blocked, .sad, .sleepy])
    func aVersionThreeMoodMatchesItsReferenceDrawing(_ mood: Mood) async throws {
        let recorder = Recorder()
        let renderer = Self.renderer(recorder)
        let avatar = Self.avatar(genome: try Self.genome0869, version: 3, fingerprint: "wild-0869")
        let request = AvatarRenderer.Request(
            avatar: avatar, size: CGSize(width: 128, height: 128), scale: 2, mood: mood)
        await renderer.prepare([request])

        let reference = try Self.drawing(Self.version3Fixtures
            .appendingPathComponent("wild-port-0869__v3__\(mood.rawValue).json"))
        #expect(try Self.tree(for: request) == reference)
        #expect(try Self.pixels(of: renderer.cachedImage(request)) == Self.expectedPixels(for: request))
        if mood == .neutral {
            try Self.expectImage(
                renderer.cachedImage(request),
                matchesGoldenAt: Self.version3Fixtures.appendingPathComponent(
                    "wild__wild-port-0869__v3__neutral__256px__keep__premultiplied.png"))
        }
        #expect(recorder.diagnostics.isEmpty)
    }

    @Test func versionTwoNeutralIsIdenticalToVersionOneNeutral() async throws {
        let version1Reference = Self.version2Fixtures.appendingPathComponent("wild-port-0022__neutral.json")
        let version2Reference = Self.version2Fixtures.appendingPathComponent("wild-port-0022__v2__neutral.json")
        #expect(try Data(contentsOf: version1Reference) == Data(contentsOf: version2Reference))

        let renderer = Self.renderer(Recorder())
        let genome = try Self.genome0022
        let requests = [1, 2].map { Self.request(Self.avatar(genome: genome, version: $0, fingerprint: "wild-0022")) }
        await renderer.prepare(requests)
        let reference = try Self.drawing(version1Reference)
        for request in requests { #expect(try Self.tree(for: request) == reference) }
        #expect(try Self.pixels(of: renderer.image(requests[0])) == Self.pixels(of: renderer.image(requests[1])))
    }

    enum ColourCreature: String, CaseIterable, Sendable {
        case wild, sprouts
        case wildPlus = "wild-plus"
        case pixelCritters = "pixel-critters"
        case knittedToys = "knitted-toys"
        case smallRobots = "small-robots"
        case drawnHeads = "drawn-heads"

        var wireType: String { "creature.\(rawValue)" }
        var version: Int { self == .wild ? 4 : 2 }
        var treeDirectory: String { self == .wild ? "tree" : "\(rawValue)/tree" }
    }

    private struct ColourManifest: Decodable {
        struct GenomePair: Decodable {
            let paletteOn: String
            let paletteOff: String
        }

        let producerTag: String
        let producerSha: String
        let genomeBytes: Int
        let genomesByCreature: [String: GenomePair]
    }

    private static func colourManifest() throws -> ColourManifest {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(ColourManifest.self,
            from: Data(contentsOf: colourFixtures.appendingPathComponent("manifest.json")))
    }

    private static func colourRequest(_ creature: ColourCreature, genomeID: String, version: Int) throws
        -> AvatarRenderer.Request {
        let genome = try text(colourFixtures.appendingPathComponent("wild/\(genomeID).hex"))
        let avatar = ResolvedAgentAvatar(agentId: "agent-colour", fingerprint: genomeID,
                                        genome: genome, type: creature.wireType, version: version)
        return AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 128, height: 128), scale: 2)
    }

    /// The Swift tree decoder does not model every shape the core can draw.
    /// Compare the core's canonical JSON without dropping those fields.
    private static func colourTreeJSON(for request: AvatarRenderer.Request) throws -> Data {
        let genome = try #require(AvatarRenderer.genomeBytes(fromHex: request.avatar.genome))
        let version = try #require(request.avatar.version.flatMap { UInt32(exactly: $0) })
        var json: UnsafeMutablePointer<CChar>?
        defer { avatar_string_free(json) }
        let status = genome.withUnsafeBufferPointer { bytes in
            request.avatar.type.withCString { type in
                request.mood.rawValue.withCString { mood in
                    avatar_render_tree_json(bytes.baseAddress, bytes.count, type, version, mood, &json)
                }
            }
        }
        try #require(status == AVATAR_STATUS_OK)
        return Data(String(cString: try #require(json)).utf8)
    }

    @Test(arguments: ColourCreature.allCases)
    func eachColourVersionDrawsItsTaggedReferences(_ creature: ColourCreature) async throws {
        let manifest = try Self.colourManifest()
        let pair = try #require(manifest.genomesByCreature[creature.rawValue])
        for genomeID in [pair.paletteOn, pair.paletteOff] {
            let request = try Self.colourRequest(creature, genomeID: genomeID, version: creature.version)
            let reference = Self.colourFixtures.appendingPathComponent(
                "\(creature.treeDirectory)/\(genomeID)__v\(creature.version)__neutral.json")
            #expect(try Self.colourTreeJSON(for: request) == Data(contentsOf: reference), "\(genomeID)")
        }

        let request = try Self.colourRequest(creature, genomeID: pair.paletteOn, version: creature.version)
        let bytes = try #require(AvatarRenderer.genomeBytes(fromHex: request.avatar.genome))
        try #require(bytes.count == manifest.genomeBytes && bytes.indices.contains(16_002))
        #expect(bytes[16_002] & 1 == 1, "The golden must exercise the new palette")
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        await renderer.prepare([request])
        let golden = Self.colourFixtures.appendingPathComponent(
            "image/\(creature.rawValue)__\(pair.paletteOn)__v\(creature.version)__neutral__256px__keep__premultiplied.png")
        try Self.expectImage(renderer.cachedImage(request), matchesGoldenAt: golden)
    }

    @Test(arguments: ColourCreature.allCases)
    func aClearColourBitKeepsThePreviousVersionsDrawing(_ creature: ColourCreature) async throws {
        let manifest = try Self.colourManifest()
        let genomeID = try #require(manifest.genomesByCreature[creature.rawValue]?.paletteOff)
        let current = try Self.colourRequest(creature, genomeID: genomeID, version: creature.version)
        let previous = try Self.colourRequest(creature, genomeID: genomeID, version: creature.version - 1)
        let bytes = try #require(AvatarRenderer.genomeBytes(fromHex: current.avatar.genome))
        try #require(bytes.indices.contains(16_002))
        try #require(bytes[16_002] & 1 == 0)
        let renderer = AvatarRenderer(resources: AvatarRenderResources(notificationCenter: NotificationCenter()))
        await renderer.prepare([current, previous])
        #expect(try Self.colourTreeJSON(for: current) == Self.colourTreeJSON(for: previous))
        #expect(try Self.pixels(of: renderer.cachedImage(current)) == Self.pixels(of: renderer.cachedImage(previous)))
    }

    /// Asking for a wild creature that isn't prepared never runs the generator
    /// on the main thread: it answers nil. Preparing runs the generator off
    /// the main thread, after which the pixels are there.
    @Test func aWildCreatureIsNeverGeneratedOnTheMainThread() async throws {
        let recorder = Recorder()
        let tally = AvatarGenerationTally()
        let renderer = Self.renderer(recorder, tally: tally)
        let request = Self.request(Self.avatar(genome: try Self.genome0007, fingerprint: "wild-0007-thread"))

        #expect(renderer.image(request) == nil)
        #expect(tally.calls == 0, "asking for an unprepared wild creature drew it on the main thread")

        await renderer.prepare([request])
        #expect(tally.calls == 1)
        #expect(tally.mainThreadCalls == 0, "the generator ran on the main thread")
        #expect(renderer.image(request) != nil)
    }

    @Test func theComposerCreatureLeavesOutOnlyTheGroundShadow() async throws {
        let tally = AvatarGenerationTally()
        let renderer = Self.renderer(Recorder(), tally: tally)
        let avatar = Self.avatar(genome: try Self.genome0022, version: 2, fingerprint: "wild-0022-composer")
        let size = CGSize(width: 128, height: 128)
        let dock = AvatarRenderer.Request(avatar: avatar, size: size, scale: 2)
        let composer = AvatarRenderer.Request(avatar: avatar, size: size, scale: 2, withoutGroundShadow: true)
        await renderer.prepare([dock, composer, dock])
        await renderer.prepare([dock, composer])

        #expect(tally.calls == 2, "each shadow variant should be prepared exactly once")
        let withShadow = try Self.pixels(of: renderer.image(dock))
        let withoutShadow = try Self.pixels(of: renderer.image(composer))
        #expect(try withShadow == Self.expectedPixels(for: dock))
        #expect(try withoutShadow == Self.expectedPixels(for: composer))
        // The pinned 256px neutral reference has only ground shadow here.
        let offset = (218 * 256 + 128) * 4
        #expect(Array(withShadow[offset..<offset + 4]) == [6, 4, 7, 36])
        #expect(Array(withoutShadow[offset..<offset + 4]) == [0, 0, 0, 0])
    }

    @Test func theCorePixelKeepsItsColourAndAlphaAfterTheCGImageWrap() async throws {
        let renderer = Self.renderer(Recorder())
        let avatar = Self.avatar(genome: try Self.genome0022, version: 2, fingerprint: "wild-0022-pixel")
        let request = AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 128, height: 128), scale: 2)
        await renderer.prepare([request])
        let image = try #require(renderer.cachedImage(request)?.cgImage)
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        #expect(image.alphaInfo == .premultipliedLast)
        #expect(image.bitsPerComponent == 8)
        #expect(image.bytesPerRow == 4 * 256)
        // Top-left row order and four different channels make swapped colour,
        // flipped rows, or treating premultiplied RGB as straight alpha visible.
        let pixel = try #require(image.cropping(to: CGRect(x: 124, y: 43, width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { buffer in
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setBlendMode(.copy)
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        #expect(rgba == [36, 42, 25, 111])
    }

    /// A wild version this build doesn't know is one it can't depict: blank,
    /// nothing wrong with the row, and not tried again.
    @Test func anUnknownWildVersionDrawsBlankWithoutAFault() async throws {
        let recorder = Recorder()
        let tally = AvatarGenerationTally()
        let renderer = Self.renderer(recorder, tally: tally)
        let request = Self.request(Self.avatar(
            genome: try Self.genome0007, version: 99, fingerprint: "wild-v99"))
        await renderer.prepare([request])
        await renderer.prepare([request])
        #expect(renderer.image(request) == nil)
        #expect(recorder.diagnostics.isEmpty)
        #expect(renderer.cachedImage(request) == nil)
        #expect(tally.calls == 1, "a refused drawing was tried again")
    }

    /// A genome of the wrong length for the wild type is a malformed row. It
    /// is reported once, however often the strip asks.
    @Test func aWildGenomeOfTheWrongLengthIsReportedOnce() async throws {
        let recorder = Recorder()
        let renderer = Self.renderer(recorder)
        let request = Self.request(Self.avatar(genome: Self.classicGenomeHex, fingerprint: "wild-short"))
        await renderer.prepare([request])
        await renderer.prepare([request])
        #expect(renderer.image(request) == nil)
        #expect(recorder.diagnostics.count == 1)
        #expect(recorder.diagnostics.first?.contains("Malformed avatar genome") == true)
        #expect(renderer.cachedImage(request) == nil)
    }

    @Test func genomeTextThatIsNotHexadecimalIsReported() async {
        #expect(AvatarRenderer.genomeBytes(fromHex: "0aFf") == [0x0a, 0xff])
        #expect(AvatarRenderer.genomeBytes(fromHex: "0") == nil)
        #expect(AvatarRenderer.genomeBytes(fromHex: "0g") == nil)

        let recorder = Recorder()
        await Self.renderer(recorder).prepare([
            Self.request(Self.avatar(genome: "0g", fingerprint: "wild-not-hex")),
        ])
        #expect(recorder.diagnostics == ["Malformed avatar genome: not hexadecimal text."])
    }

    @Test func preparingDrawsClassicCreaturesOffTheMainThreadToo() async throws {
        let tally = AvatarGenerationTally()
        let renderer = Self.renderer(Recorder(), tally: tally)
        let request = Self.request(ResolvedAgentAvatar(
            agentId: "agent-classic", fingerprint: "classic-0",
            genome: Self.classicGenomeHex, type: classicAvatarType, version: 2))
        #expect(renderer.image(request) == nil)
        #expect(tally.calls == 0)

        await renderer.prepare([request])
        #expect(renderer.image(request) != nil)
        #expect(tally.calls == 1)
        #expect(tally.mainThreadCalls == 0, "the generator ran on the main thread")
    }

    /// The home screen's fleet poll prepares every agent's creatures before it
    /// lays out the strip, and the strip asks for them with the same requests.
    /// Otherwise the strip would show blank creatures, or the poll would draw
    /// pixels nobody asks for.
    @Test func theHomeScreenPreparesCreaturesBeforeLayingOutTheStrip() throws {
        func preparesBeforeApplying(_ source: String) -> Bool {
            guard let poll = source.range(of: "func pollOnce()") else { return false }
            let rest = poll.upperBound..<source.endIndex
            guard let prepare = source.range(of: "avatarRenderer.prepare(", range: rest),
                  let apply = source.range(of: "apply(rearrange:", range: rest)
            else { return false }
            return prepare.lowerBound < apply.lowerBound
        }
        // First, check the check: it must pass a poll that prepares first,
        // and fail one that prepares after laying out, or not at all.
        #expect(preparesBeforeApplying(
            "func pollOnce() { await avatarRenderer.prepare(r); apply(rearrange: true) }"))
        #expect(!preparesBeforeApplying(
            "func pollOnce() { apply(rearrange: true); await avatarRenderer.prepare(r) }"))
        #expect(!preparesBeforeApplying("func pollOnce() { apply(rearrange: true) }"))

        let source = try Self.text(Self.tests.deletingLastPathComponent()
            .appendingPathComponent("Alfonso/Home/HomeShellLiveHost.swift"))
        #expect(preparesBeforeApplying(source))
        #expect(source.contains("await avatarRenderer.prepare(Array(changedFaces.values) + Array(composers.values) + neutralComposers)"),
                "the poll doesn't prepare the changed dock and composer requests")
        #expect(source.contains("let changedFaces = changedInputs.compactMapValues(\\.request)") &&
                source.contains("cacheFaces(changedInputs, keeping: Set(faces.keys))"),
                "the strip doesn't get the same requests the poll prepared")
    }
}

/// Counts the generator's calls, and how many ran on the main thread, from
/// whichever thread it runs on.
final class AvatarGenerationTally: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var onMain = 0

    var generator: AvatarRenderer.Generator {
        { [self] genome, type, version, mood, sizePx, options in
            record()
            return try AvatarRenderer.builtInGenerator(genome, type, version, mood, sizePx, options)
        }
    }

    private func record() {
        lock.lock()
        count += 1
        if pthread_main_np() != 0 { onMain += 1 }
        lock.unlock()
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var mainThreadCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return onMain
    }
}
