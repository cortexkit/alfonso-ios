import AvatarKit
import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct CreatureIdentityTintTests {
    private struct Corpus: Decodable {
        let pairs: [Pair]
    }

    private struct Pair: Decodable {
        struct Channels: Decodable {
            let r: UInt8
            let g: UInt8
            let b: UInt8
        }

        let genome: String
        let genomeHex: String
        let type: String
        let version: Int
        let rgb: Channels

        var colour: Rgb { Rgb(r: rgb.r, g: rgb.g, b: rgb.b) }

        @MainActor func avatar() throws -> ResolvedAgentAvatar {
            let url = CreatureIdentityTintTests.fixtures.appendingPathComponent("genomes/\(genomeHex)")
            let hex = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            return ResolvedAgentAvatar(agentId: genome, fingerprint: genome, genome: hex, type: type, version: version)
        }

    }

    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/avatar-identity-colour-v1")

    private func pairs() throws -> [Pair] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Corpus.self, from: Data(contentsOf: Self.fixtures.appendingPathComponent("pairs.json"))).pairs
    }

    @Test func theIdentityGoldensMatchTheirPinnedDigests() throws {
        let expected = [
            "README.md": "fd42f5672f5e5e7ef47b0a406abfa7e768371175021ab0163a341cf578a7c164",
            "pairs.json": "b01b2e547144f12bcde2068da7ed69ea88ec848257fe51f55517e518cfab2574",
        ]
        for (file, digest) in expected {
            let bytes = try Data(contentsOf: Self.fixtures.appendingPathComponent(file))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest, "\(file)")
        }
        // The golden pairs refer to genome files under AvatarKit's vectors/wild and vectors/dna.
        // Hash each distinct path and its exact bytes in a fixed order.
        let genomePaths = Set(try pairs().map(\.genomeHex)).sorted()
        var genomes = SHA256()
        for path in genomePaths {
            genomes.update(data: Data("\(path)\0".utf8))
            genomes.update(data: try Data(contentsOf: Self.fixtures.appendingPathComponent("genomes/\(path)")))
        }
        #expect(genomes.finalize().map { String(format: "%02x", $0) }.joined()
                == "5b384d6f36d19938b8bf47c16be2c90d714fa1d803b617d7c22c799ca05c2427")
    }

    @Test func everyGoldenPairStillProducesItsIdentityColour() throws {
        let pairs = try pairs()
        try #require(pairs.count == 118)
        for pair in pairs {
            let label: Comment = "\(pair.genome) \(pair.type) v\(pair.version)"
            let genome = try #require(AvatarRenderer.genomeBytes(fromHex: pair.avatar().genome), label)
            #expect(try identityColourViaCore(genomeBytes: genome, type: pair.type, version: UInt32(pair.version)) == pair.colour, label)
        }
    }

    @Test func switchingFromWildToEachNewTypeKeepsTheTint() async throws {
        let renderer = AvatarRenderer()
        let sameGenome = try pairs().filter { $0.genome == "wild-port-0005" }
        let wild = try #require(sameGenome.first { $0.type == wildAvatarType && $0.version == 2 })
        let base = try request(wild.avatar())
        let switches = try sameGenome.filter { $0.type != wildAvatarType }.map { try request($0.avatar()) }
        #expect(Set(switches.map(\.avatar.type)).count == 6)
        await renderer.prepare([base])
        let original = try #require(renderer.preparedFace(base)?.tint)
        #expect(original != .neutral)
        for next in switches {
            await renderer.prepare([next])
            #expect(renderer.preparedFace(next)?.tint == original, "\(next.avatar.type)")
        }
    }

    @Test func aRefusedAvatarDoesNotReuseAnotherTypesTintForTheSameFingerprint() async throws {
        let renderer = AvatarRenderer()
        let valid = try request(#require(pairs().first).avatar())
        let avatar = valid.avatar
        let unsupported = request(ResolvedAgentAvatar(agentId: avatar.agentId, fingerprint: avatar.fingerprint,
            genome: avatar.genome, type: "creature.unknown", version: avatar.version))
        let malformed = request(ResolvedAgentAvatar(agentId: avatar.agentId, fingerprint: "short-genome",
            genome: "00", type: avatar.type, version: avatar.version))
        await renderer.prepare([valid, unsupported, malformed])
        #expect(renderer.tint(for: valid.avatar) != .neutral)
        for refused in [unsupported, malformed] {
            #expect(renderer.tint(for: refused.avatar) == .neutral)
            #expect(renderer.preparedFace(refused)?.image == nil)
        }
    }

    @Test func aPageKeepsTheOldFacesTintUntilTheNewFaceIsPrepared() async throws {
        let pairs = try pairs()
        let old = try request(#require(pairs.first { $0.genome == "wild-port-0005" }).avatar())
        let replacement = try request(#require(pairs.first { $0.genome == "wild-port-0031" }).avatar())
        func row(_ request: AvatarRenderer.Request) throws -> AgentFleetRow {
            let avatar = request.avatar
            let json = FleetTestReplies.data(["agentId": "agent", "avatar": [
                "fingerprint": avatar.fingerprint, "type": avatar.type, "version": try #require(avatar.version),
            ]])
            return try JSONDecoder().decode(AgentFleetRow.self, from: json)
        }

        let renderer = AvatarRenderer()
        let source = AgentPageSource(row: try row(old), client: PageArtifactClient())
        await renderer.prepare([old])
        let previous = try #require(renderer.preparedFace(old))
        let oldFace = try #require(previous.image)
        #expect(previous.tint != .neutral)
        source.update(row: try row(old), needsYou: nil, creature: oldFace, tint: previous.tint)

        let latestRow = try row(replacement)
        let loading = AgentFleetAvatarRow(agent: latestRow, resolvedAvatar: nil, previousAvatar: old.avatar)
        let held = try #require(loading.displayAvatar)
        #expect(held.fingerprint != latestRow.avatar?.fingerprint)
        let fallback = try #require(renderer.preparedFace(request(held)))
        source.update(row: latestRow, needsYou: nil, creature: fallback.image, tint: fallback.tint)
        #expect(source.creature === oldFace && source.tint == previous.tint)
        #expect(renderer.preparedFace(replacement) == nil)
        source.update(row: latestRow, needsYou: nil, creature: nil)
        #expect(source.creature === oldFace && source.tint == previous.tint)

        await renderer.prepare([replacement])
        let next = try #require(renderer.preparedFace(replacement))
        let nextFace = try #require(next.image)
        #expect(nextFace !== oldFace && next.tint != previous.tint)
        source.update(row: latestRow, needsYou: nil, creature: nextFace, tint: next.tint)
        #expect(source.creature === nextFace && source.tint == next.tint)
    }

    @Test func aMentionCarriesTheDirectorysTintRatherThanTheImagesHue() async throws {
        let renderer = AvatarRenderer()
        let avatar = try #require(pairs().first).avatar()
        await renderer.prepare([request(avatar)])
        let tint = renderer.tint(for: avatar)
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: avatar.agentId, name: "Finch", harness: "chat", session: "session",
                                creature: UIImage(systemName: "circle.fill"), tint: tint)])
        let target = try #require(MentionDisplaySnapshot.fleet(directory: directory).item(named: "Finch")?.target)
        #expect(target.tint == tint)
        #expect(target.with(detail: "Member of this room").tint == tint)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let ink = MentionChipColors(target: target).ink.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            #expect(ink.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil))
            let expectedHue = try #require(style == .light ? tint.hue : tint.darkHue)
            let expectedSaturation = tint.accentSaturation * (style == .light ? 1 : 0.7)
            #expect(abs(Double(hue) - expectedHue) < 0.0001)
            #expect(abs(Double(saturation) - expectedSaturation) < 0.0001)
        }
    }

    private func request(_ avatar: ResolvedAgentAvatar) -> AvatarRenderer.Request {
        AvatarRenderer.Request(avatar: avatar, size: CGSize(width: 44, height: 44), scale: 1)
    }
}
