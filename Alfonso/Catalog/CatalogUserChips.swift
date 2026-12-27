import UIKit

/// What uses a package, as small chips that stand beside each other, so 44
/// Fonsos don't take 44 rows.
@MainActor struct CatalogUserChips {
    struct User: Equatable {
        /// The Fonso whose creature stands before the name.
        let agentID: String?
        let label: String

        init(_ person: CatalogUses.Person) {
            agentID = person.kind == .agent ? person.id : nil
            label = person.label
        }

        /// Fonsos can have the same name. Those have their id beside it.
        static func agents(_ ids: [String], name: (String) -> String) -> [Self] {
            let names = ids.map(name)
            let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
            return zip(ids, names).map { id, name in
                Self(agentID: id, label: name != id && counts[name, default: 0] > 1 ? "\(name) · \(id)" : name)
            }
        }

        private init(agentID: String?, label: String) {
            self.agentID = agentID
            self.label = label
        }
    }

    /// How many stand there until the person asks for all of them.
    static let mostAtFirst = 12

    let layout: HiringLayout
    let creature: (String) -> UIImage?

    /// The chips, and the button that shows the rest of a long list. Without a
    /// way to ask for the rest, all of them stand there.
    func rows(_ users: [User], showAll: (() -> Void)?) -> [MenuBox] {
        guard !users.isEmpty else { return [] }
        // A button for one or two more would take as much room as they do.
        let isCut = showAll != nil && users.count > Self.mostAtFirst + 2
        let shown = isCut ? Array(users.prefix(Self.mostAtFirst)) : users
        var rows = [MenuFurnitureLayout.chipFlow(shown.map(chip), width: layout.inside, gap: 6)]
        if isCut, let showAll {
            let title = String(localized: .Catalog.catUsersAll(count: String(users.count)))
            rows.append(layout.words(title, width: layout.inside, weight: .semibold, color: PaperPalette.info)
                .inset(top: 6, bottom: 6).action(title, perform: showAll))
        }
        return rows
    }

    private func chip(_ user: User) -> MenuBox {
        let font = PaperText.font(.footnote, category: layout.category, weight: .medium)
        let side = InlineCreature.scaled(20, .footnote, layout.category)
        let image = user.agentID.flatMap(creature)
        let picture = image.map { layout.creature($0, side: side) }
        let taken = 20 + (picture.map { $0.size.width + 6 } ?? 0)
        let name = MenuBox.text(user.label, font, PaperPalette.ink, width: max(1, layout.inside - taken))
        let content = MenuBox.line([picture, name].compactMap { $0 }, gap: 6)
        let height = max(content.size.height, side)
        let gap = (height - content.size.height) / 2
        return content.inset(x: 10, top: 5 + gap, bottom: 5 + gap)
            .card(.init(radius: min(15, height / 2 + 5), fill: PaperPalette.paper, border: .init(width: 0, color: .clear), shadow: nil))
            .combined(user.label)
    }
}
