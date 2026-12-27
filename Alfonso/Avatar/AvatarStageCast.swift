import AvatarStage
import CryptoKit
import Foundation

struct AvatarStageCast: Equatable, Sendable {
    enum Choice: Int, CaseIterable {
        case stage, wild, plaza, mixed

        var title: String {
            switch self {
            case .stage: String(localized: .Avatar.stageChoiceStage)
            case .wild: String(localized: .Avatar.stageChoiceWild)
            case .plaza: String(localized: .Avatar.stageChoicePlaza)
            case .mixed: String(localized: .Avatar.stageChoiceMixed)
            }
        }

        func cast(held: () -> [String]) -> AvatarStageCast {
            switch self {
            case .stage, .plaza:
                let seeds = AvatarStageCast.agentIDs(held: held).sorted().map { Seed(id: $0, kind: .robotV1) }
                return AvatarStageCast(mode: self == .stage ? .stage : .plaza, seeds: seeds)
            case .wild:
                return AvatarStageCast(mode: .stage, seeds: [Seed(id: "wild-stage", kind: .wildV4)])
            case .mixed:
                return AvatarStageCast(mode: .plaza, seeds: Self.mixedSeeds)
            }
        }

        private static let mixedSeeds = (0..<42).map { index in
            // Alternate families in the plaza's cast order instead of grouping them into separate rows.
            let kinds: [Kind] = [.robotV1, .wildV3, .robotV2, .wildV4]
            let kind: Kind = switch index {
            case 2: .wildPlusV1   // Replaces a v2 robot.
            case 4: .pixelCritterV1 // Replaces a v1 robot.
            case 8: .sproutV1      // Replaces a v1 robot.
            case 10: .knittedToyV1 // Replaces a v2 robot.
            default: kinds[index % kinds.count]
            }
            return Seed(id: String(format: "mixed-%02d", index + 1), kind: kind)
        }
    }

    enum Kind: CaseIterable, Sendable {
        case robotV1, robotV2, wildV3, wildV4, wildPlusV1, pixelCritterV1, sproutV1, knittedToyV1

        var type: String {
            switch self {
            case .robotV1, .robotV2: "creature.small-robots"
            case .wildV3, .wildV4: "creature.wild"
            case .wildPlusV1: "creature.wild-plus"
            case .pixelCritterV1: "creature.pixel-critters"
            case .sproutV1: "creature.sprouts"
            case .knittedToyV1: "creature.knitted-toys"
            }
        }

        var version: UInt32 {
            switch self {
            case .robotV1, .wildPlusV1, .pixelCritterV1, .sproutV1, .knittedToyV1: 1
            case .robotV2: 2
            case .wildV3: 3
            case .wildV4: 4
            }
        }
    }

    struct Seed: Equatable, Sendable {
        let id: String
        let kind: Kind

        func creature() -> CreatureSpec {
            let genome: [UInt8]
            switch kind {
            case .robotV1: return AvatarStageCast.robot(for: id)
            case .wildPlusV1: genome = AvatarStageCast.probeGenome(seed: 9)
            case .pixelCritterV1: genome = AvatarStageCast.probeGenome(seed: 2)
            case .sproutV1: genome = AvatarStageCast.probeGenome(seed: 0)
            case .knittedToyV1: genome = AvatarStageCast.probeGenome(seed: 2)
            default: genome = AvatarStageCast.genome(seedText: "Alfonso measurement \(kind.type) v\(kind.version):\(id)")
            }
            return CreatureSpec(key: id, genome: genome, type: kind.type, version: kind.version)
        }
    }

    let mode: AvatarStagePlayback.Mode
    let seeds: [Seed]

    var kinds: [Kind] {
        if mode == .stage { return seeds.first.map { [$0.kind] } ?? [] }
        let present = Set(seeds.map(\.kind))
        return Kind.allCases.filter { present.contains($0) }
    }

    static func agentIDs(held: () -> [String]) -> [String] {
        #if DEBUG && targetEnvironment(simulator)
        return HomeFixtureAgent.all.map(\.id)
        #else
        return held()
        #endif
    }

    static func robot(for id: String) -> CreatureSpec {
        let genome = Self.genome(seedText: "Alfonso measurement robot v1:\(id)")
        return CreatureSpec(key: id, genome: genome, type: "creature.small-robots", version: 1)
    }

    // AvatarKit's probe_genome generator reproduces the example genomes from its stage tests and demos.
    private static func probeGenome(seed: UInt64) -> [UInt8] {
        var state = seed
        return (0..<16_384).map { _ in
            state &+= 0x9e37_79b9_7f4a_7c15
            let a = (state ^ (state >> 30)) &* 0xbf58_476d_1ce4_e5b9
            let b = (a ^ (a >> 27)) &* 0x94d0_49bb_1331_11eb
            return UInt8(truncatingIfNeeded: (b ^ (b >> 31)) >> 24)
        }
    }

    private static func genome(seedText: String) -> [UInt8] {
        // Fill the stage's 16 KiB genome with repeatable bytes for each seed.
        let seed = SHA256.hash(data: Data(seedText.utf8))
        return (0..<512).flatMap { block in
            var counter = UInt32(block).bigEndian
            var hash = SHA256()
            seed.withUnsafeBytes { hash.update(bufferPointer: $0) }
            withUnsafeBytes(of: &counter) { hash.update(bufferPointer: $0) }
            return hash.finalize()
        }
    }
}
