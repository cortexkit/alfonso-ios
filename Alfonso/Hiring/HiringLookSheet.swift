import AvatarKit
import AvatarStage
import UIKit

/// Picks the type of a new Fonso's creature. Every type draws the same genome, so the tiles show one creature in eight ways.
/// What is picked counts at once, in the form below, too.
@MainActor
final class HiringLookSheet: HiringSheet {
    private var avatar: ResolvedAgentAvatar
    private let changed: (ResolvedAgentAvatar) -> Void
    /// The pictures on the page. New ones take their place together, once all of them are drawn.
    private var tiles: [(avatar: ResolvedAgentAvatar, image: UIImage?)] = []
    private var large: UIImage?
    private static let tileSide: CGFloat = 64, largeSide: CGFloat = 168, gap: CGFloat = 8

    init(avatar: ResolvedAgentAvatar, changed: @escaping (ResolvedAgentAvatar) -> Void) {
        (self.avatar, self.changed) = (avatar, changed)
        super.init(title: String(localized: .Hiring.hireLook), closes: true)
        tiles = Self.looks(of: avatar).map { ($0, nil) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        draw()
    }

    /// A new creature, saved at the version that the library gives new avatars of its type.
    static func creature(seed: String, type: String) -> ResolvedAgentAvatar {
        let genome = Data(AvatarStageCast.Seed(id: seed, kind: .wildV4).creature().genome).map { String(format: "%02x", $0) }.joined()
        let version = avatarTypes().first { $0.wire == type }?.currentVersion
        return ResolvedAgentAvatar(agentId: seed, fingerprint: seed, genome: genome, type: type, version: version.map(Int.init))
    }

    static func picture(of avatar: ResolvedAgentAvatar, side: CGFloat) -> AvatarRenderer.Request {
        .init(avatar: avatar, size: CGSize(width: side, height: side), scale: 3)
    }

    /// The same creature in every type that the library offers, in its order.
    private static func looks(of avatar: ResolvedAgentAvatar) -> [ResolvedAgentAvatar] {
        avatarTypes().map {
            .init(agentId: avatar.agentId, fingerprint: avatar.fingerprint, genome: avatar.genome, type: $0.wire, version: Int($0.currentVersion))
        }
    }

    static func name(ofType wire: String) -> String {
        switch wire {
        case "creature.wild": String(localized: .Hiring.hireLookWild)
        case "creature.wild-plus": String(localized: .Hiring.hireLookWildPlus)
        case "creature.sprouts": String(localized: .Hiring.hireLookSprouts)
        case "creature.pixel-critters": String(localized: .Hiring.hireLookPixelCritters)
        case "creature.knitted-toys": String(localized: .Hiring.hireLookKnittedToys)
        case "creature.small-robots": String(localized: .Hiring.hireLookSmallRobots)
        case "creature.drawn-heads": String(localized: .Hiring.hireLookDrawnHeads)
        case "creature.folded-paper": String(localized: .Hiring.hireLookFoldedPaper)
        // A newer library can offer more. Its own name is in English.
        default: avatarTypes().first { $0.wire == wire }?.label ?? wire
        }
    }

    private func take(_ avatar: ResolvedAgentAvatar) {
        guard avatar != self.avatar else { return }
        self.avatar = avatar
        changed(avatar)
        redraw()
        draw()
    }

    private func draw() {
        let avatar = avatar, looks = Self.looks(of: avatar)
        let small = looks.map { Self.picture(of: $0, side: Self.tileSide) }, big = Self.picture(of: avatar, side: Self.largeSide)
        Task { [weak self] in
            await AvatarRenderer.shared.prepare(small + [big])
            guard let self, self.avatar == avatar else { return }
            tiles = zip(looks, small).map { ($0, AvatarRenderer.shared.cachedImage($1)) }
            large = AvatarRenderer.shared.cachedImage(big)
            redraw()
        }
    }

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        let top = layout.creature(large, side: Self.largeSide)
        let shown = MenuBox.positioned([(top, CGPoint(x: (layout.width - Self.largeSide) / 2, y: 0))], width: layout.width, height: Self.largeSide)
        let columns = layout.category.isAccessibilityCategory ? 2 : 4
        let width = (layout.width - CGFloat(columns - 1) * Self.gap) / CGFloat(columns)
        let names = tiles.map { tile in
            let isPicked = tile.avatar.type == avatar.type
            return MenuBox.text(Self.name(ofType: tile.avatar.type), PaperText.font(.caption1, category: layout.category, weight: isPicked ? .semibold : .regular),
                                isPicked ? PaperPalette.ink : PaperPalette.inkSoft, width: width - 8, alignment: .center)
        }
        let height = 10 + Self.tileSide + 6 + (names.map(\.size.height).max() ?? 0) + 9
        let boxes = zip(tiles, names).map { tile, name in
            let isPicked = tile.avatar.type == avatar.type
            return MenuBox.positioned([(layout.creature(tile.image, side: Self.tileSide), CGPoint(x: (width - Self.tileSide) / 2, y: 10)),
                                       (name, CGPoint(x: (width - name.size.width) / 2, y: 10 + Self.tileSide + 6))], width: width, height: height)
                .card(.init(radius: 18, fill: PaperPalette.card, border: isPicked ? .init(width: 2, color: PaperPalette.ink) : .hairline))
                .action(Self.name(ofType: tile.avatar.type), selected: isPicked) { [weak self] in self?.take(tile.avatar) }
        }
        let rows = stride(from: 0, to: boxes.count, by: columns).map { MenuBox.line(Array(boxes[$0..<min($0 + columns, boxes.count)]), gap: Self.gap) }
        let another = layout.button(String(localized: .Hiring.hireAnotherLook)) { [weak self] in
            guard let self else { return }
            take(Self.creature(seed: UUID().uuidString, type: avatar.type))
        }
        return (.column([shown, .column(rows, gap: Self.gap, width: layout.width)], gap: 12, width: layout.width), another)
    }
}
