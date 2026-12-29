import UIKit

extension CatalogReviewContent {
    static let usageCardTag = 9157

    /// The person's tick on what an updated flow may do from now on.
    struct AccessTick {
        let isOn: Bool
        let set: (Bool) -> Void
    }

    /// What a flow's card says about its access. New access that the person can allow stands at the top of the review instead.
    func flowUpdateAccess(_ access: CatalogReview.FlowUpdateAccess?, saysNoMore: Bool = true) -> [MenuBox] {
        guard let access else {
            return [warning(String(localized: .Catalog.pkgAccessUnchecked), width: layout.inside)]
        }
        var boxes: [MenuBox] = []
        if access.clearsValues {
            boxes.append(warning(String(localized: .Catalog.pkgAccessErases),
                                 width: layout.inside))
        }
        if access.wider {
            boxes.append(layout.words(String(localized: .Catalog.pkgAccessNew), width: layout.inside, weight: .semibold))
            boxes += access.growth.map { growth($0, width: layout.inside) }
        } else if saysNoMore {
            boxes.append(layout.words(String(localized: .Catalog.pkgAccessNoMore), width: layout.inside))
        }
        return boxes
    }

    func noAdditionalAccess() -> MenuBox {
        let row = leading("checkmark", width: layout.inside, color: PaperPalette.moss) {
            layout.words(String(localized: .Catalog.pkgAccessNoMore), width: $0)
        }
        return layout.group([row])
    }

    /// The operation's exact name stands below a sentence that its publisher wrote.
    private func growth(_ change: CatalogReview.FlowUpdateAccess.Growth, width: CGFloat) -> MenuBox {
        let line = change.line(agentName: agentName) ?? String(localized: .Catalog.pkgGrowsUnknown)
        let words = layout.words(line, width: width)
        guard change.text != nil else { return words }
        let name = MenuBox.text(change.item, PaperText.font(.caption1, category: layout.category, design: .monospaced),
                                PaperPalette.inkSoft, width: width)
        return .column([words, name], gap: 3, width: width)
    }

    /// An updated flow's new access, with the tick that allows it.
    func allowAccess(_ access: CatalogReview.FlowUpdateAccess, title: String, tick: AccessTick) -> MenuBox {
        let width = layout.inside
        let label = CatalogReviewTicksWords.allowAccess(title)
        let button = leading(tick.isOn ? "checkmark.circle.fill" : "circle", width: width) {
            layout.words(label, width: $0, weight: .semibold)
        }.inset(top: 12, bottom: 12).action(label) { tick.set(!tick.isOn) }
        let control = MenuBox(size: button.size) {
            let view = button.make()
            if tick.isOn { view.accessibilityTraits.insert(.selected) }
            return view
        }
        let rule = MenuBox(size: CGSize(width: width, height: 1 / layout.scale)) {
            let line = UIView()
            line.backgroundColor = PaperPalette.amberLine
            return line
        }
        let heading = layout.words(CatalogReviewTicksWords.canDoMore(title), width: width, weight: .semibold)
        let words = MenuBox.column([heading] + access.growth.map { growth($0, width: width) }, gap: 6, width: width)
        return .column([words.inset(top: 14, bottom: 12), rule, control.inset(bottom: 2)], gap: 0, width: width)
            .inset(x: layout.cardInset, width: layout.width)
            .card(.init(radius: 16, fill: PaperPalette.amberWash,
                        border: .init(width: 1, color: PaperPalette.amberLine), shadow: nil))
    }

    func section(_ title: String, _ rows: [MenuBox]) -> MenuBox {
        .column([heading(title), layout.group(rows, ruleStart: layout.cardInset)], gap: 6, width: layout.width)
    }

    func heading(_ title: String) -> MenuBox {
        MenuBox.text(title, PaperText.font(.caption1, category: layout.category, weight: .semibold),
                     PaperPalette.inkSoft, width: layout.width, header: true)
    }

    func leading(_ symbol: String, width: CGFloat, color: UIColor = PaperPalette.ink,
                 logoHash: CatalogLogoHash? = nil, body: (CGFloat) -> MenuBox) -> MenuBox {
        let icon = MenuBox.catalogLogo(logoHash, symbol: symbol, size: 16, color: color)
        let y = max(0, (PaperText.font(.subheadline, category: layout.category).lineHeight - icon.size.height) / 2)
        let x = icon.size.width + layout.leadingGap
        let text = body(max(1, width - x))
        return .positioned([(icon, CGPoint(x: 0, y: y)), (text, CGPoint(x: x, y: 0))],
                           width: width, height: max(y + icon.size.height, text.size.height))
    }

    func fact(_ label: String, _ value: String) -> MenuBox { fact(label, [value]) }

    /// Several values stand below each other with room between them, so it
    /// shows where one ends and the next begins.
    func fact(_ label: String, _ values: [String]) -> MenuBox {
        let width = layout.inside
        let values = values.filter { !$0.isEmpty }
        func column(_ width: CGFloat) -> MenuBox { .column(values.map { layout.words($0, width: width) }, gap: 8, width: width) }
        if label.isEmpty { return column(width) }
        if values.isEmpty { return layout.words(label, width: width) }
        let stacked = layout.category.isAccessibilityCategory
        let left = stacked ? width : width * 0.36
        let label = layout.words(label, width: left, color: PaperPalette.inkSoft)
        if stacked { return .column([label, column(width)], gap: 4, width: width) }
        let value = column(max(1, width - left - 12))
        return .positioned([(label, .zero), (value, CGPoint(x: left + 12, y: 0))],
                           width: width, height: max(label.size.height, value.size.height))
    }

    /// A small line with the seal of a verified CortexKit version before it.
    func sealed(_ line: String, spoken: String, width: CGFloat) -> MenuBox {
        let font = PaperText.font(.caption1, category: layout.category)
        let icon = MenuBox.icon("checkmark.seal.fill", size: font.pointSize, color: PaperPalette.inkSoft)
        let text = layout.note(line, width: max(1, width - icon.size.width - 5))
        let y = max(0, (font.lineHeight - icon.size.height) / 2)
        return .positioned([(icon, CGPoint(x: 0, y: y)), (text, CGPoint(x: icon.size.width + 5, y: 0))],
                           width: width, height: max(y + icon.size.height, text.size.height))
            .combined(spoken)
    }

    func warning(_ text: String, width: CGFloat? = nil, details: [String] = []) -> MenuBox {
        let width = width ?? layout.width
        return leading("exclamationmark.triangle.fill", width: width - 2 * layout.cardInset, color: PaperPalette.amber) {
            let textWidth = $0
            if details.isEmpty { return layout.words(text, width: textWidth) }
            return .column(([text] + details).map { layout.words($0, width: textWidth) }, gap: 6, width: textWidth)
        }.inset(x: layout.cardInset, top: 14, bottom: 14, width: width)
            .card(.init(radius: 16, fill: PaperPalette.amberWash,
                        border: .init(width: 1, color: PaperPalette.amberLine), shadow: nil))
    }

    func action(_ title: String, perform: @escaping () -> Void) -> MenuBox {
        layout.row(title, trailing: layout.chevron()).action(title, perform: perform)
    }

    func capsule(_ title: String, symbol: String? = nil, primary: Bool = false, enabled: Bool = true,
                 perform: @escaping () -> Void) -> MenuBox {
        let button = PaperButton(title, symbol: symbol, style: .init(kind: primary ? .primary : .quiet), action: perform)
        button.isEnabled = enabled
        button.traitOverrides.preferredContentSizeCategory = layout.category
        return layout.box(button, width: layout.width,
                          height: max(44, button.measuredSize(width: layout.width, category: layout.category).height))
    }

    /// A source file or diff can exceed the height UIKit can paint as one
    /// label. Use TextKit 1 from construction, as in the attachment reader,
    /// so the text view lays out the last line even before it scrolls into view.
    func listing(_ text: String) -> MenuBox {
        plainText(text, font: PaperText.font(.caption1, category: layout.category, design: .monospaced),
                  color: PaperPalette.ink, width: layout.inside)
    }

    func plainText(_ text: String, font: UIFont, color: UIColor, width: CGFloat, heading: Bool = false) -> MenuBox {
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = false
        view.isScrollEnabled = false
        view.dataDetectorTypes = []
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.textContainer.heightTracksTextView = false
        view.textContainer.lineBreakMode = .byWordWrapping
        view.backgroundColor = .clear
        view.font = font
        view.textColor = color
        view.text = text
        view.isAccessibilityElement = true
        view.accessibilityTraits = heading ? [.staticText, .header] : .staticText
        let size = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return layout.box(view, width: width, height: ceil(size.height))
    }

    func code(_ text: String, width: CGFloat, selectable: Bool = false) -> MenuBox {
        .text(text, PaperText.font(.caption1, category: layout.category, design: .monospaced),
              PaperPalette.ink, width: width, selectable: selectable)
    }

    /// A long value under its own label, to select and compare with the one on GitHub.
    func code(_ label: String, _ value: String) -> MenuBox {
        .column([layout.words(label, width: layout.inside, color: PaperPalette.inkSoft), code(value, width: layout.inside, selectable: true)],
                gap: 4, width: layout.inside)
    }

    func packageVersion(_ package: CatalogReview.PackageVersion) -> String {
        "\(CatalogPackageLabel.reviewed(package.name)) · \(CatalogPackageLabel.reviewed(version: package.version, of: package.name))"
    }

    static func keyOriginNames(_ packages: [CatalogReview.PackageVersion], in review: CatalogReview) -> [String] {
        let rows = packages.map { package -> String in
            for section in review.sections {
                switch section.content {
                case .flows(let facts):
                    if let fact = facts.first(where: { $0.package == package }) { return fact.fields.title }
                case .plugins(let facts):
                    if let name = facts.first(where: { $0.package == package })?.connector?.name { return name }
                case .text: break
                }
            }
            return package == review.subject.package ? (review.subject.title ?? package.name) : package.name
        }
        let counts = Dictionary(grouping: rows, by: { $0 }).mapValues(\.count)
        return zip(packages, rows).map { package, title in
            counts[title] == 1 ? title : "\(title) (\(package.name) · \(package.version))"
        }
    }

    func access(_ values: [String]) -> [String] { values.isEmpty ? [String(localized: .Catalog.pkgNothingValue)] : values }

    func agentName(_ id: String) -> String {
        guard let index = names.agents.index(forKey: id), names.agents[index].key.utf8.elementsEqual(id.utf8) else { return id }
        return names.agents[index].value
    }

    /// The Fonsos that use what the update changes. `showAll` is there while the list stands cut.
    func usageCard(_ usage: CatalogReview.Usage?, showAll: (() -> Void)? = nil) -> MenuBox {
        guard let usage else { return section(String(localized: .Catalog.pkgUsedBy), [layout.note(String(localized: .Catalog.pkgUsageNotReported), width: layout.inside)]) }
        // One Fonso can use several of the updated packages, and stands here once.
        let users = CatalogUserChips.User.agents(usageUsers(usage), name: agentName)
        var rows = CatalogUserChips(layout: layout, creature: creature).rows(users, showAll: showAll)
        let missing = usage.total - usage.entries.count
        if missing > 0 { rows.append(layout.note(String(localized: .Catalog.pkgUsesUnlisted(count: missing)), width: layout.inside)) }
        if rows.isEmpty { rows.append(layout.note(String(localized: .Catalog.pkgUsedByNobody), width: layout.inside)) }
        let title = usage.isPartial || users.isEmpty ? String(localized: .Catalog.pkgUsedBy) : String(localized: .Catalog.pkgUsedByFonsos(count: users.count))
        return section(title, [.column(rows, gap: 8, width: layout.inside)])
    }

    private func usageUsers(_ usage: CatalogReview.Usage) -> [String] {
        var seen: Set<Data> = []
        return usage.entries.map(\.user.id).filter { seen.insert(Data($0.utf8)).inserted }
    }

    func usageLink(_ usage: CatalogReview.Usage, show: @escaping () -> Void) -> MenuBox {
        let users = usageUsers(usage)
        let title = usage.isPartial || users.isEmpty ? String(localized: .Catalog.pkgUsedBy) : String(localized: .Catalog.pkgUsedByFonsos(count: users.count))
        return layout.group([action(title, perform: show)])
    }

    func comparison(_ comparison: CatalogReviewCompareReader.Comparison, showAllUsers: (() -> Void)? = nil) -> [MenuBox] {
        var boxes: [MenuBox] = []
        if case .incomplete(let filesArePartial) = comparison.completeness {
            boxes.append(warning(filesArePartial ? String(localized: .Catalog.pkgCompareCut) : String(localized: .Catalog.pkgCompareIncomplete)))
        }
        if !comparison.files.isEmpty {
            boxes.append(heading(String(localized: .Catalog.pkgFileChanges)))
            for file in comparison.files {
                func side(_ value: CatalogReviewCompareReader.FileChange.File?) -> String {
                    value.map { "\(String(localized: .Catalog.pkgFileSize(size: String($0.size), count: $0.size)))\n\($0.sha256)" } ?? "—"
                }
                let change = switch file.kind {
                case .added: String(localized: .Catalog.pkgChangeAdded)
                case .removed: String(localized: .Catalog.pkgChangeRemoved)
                case .changed: String(localized: .Catalog.pkgChangeChanged)
                }
                var rows = [layout.words(file.path, width: layout.inside, weight: .semibold),
                            fact(String(localized: .Catalog.pkgChangeLabel), change),
                            fact(String(localized: .Catalog.pkgBefore), side(file.oldFile)),
                            fact(String(localized: .Catalog.pkgAfter), side(file.newFile))]
                if let diff = file.textDiff { rows.append(listing(diff)) }
                boxes.append(layout.group(rows, ruleStart: layout.cardInset))
            }
        }
        boxes.append(usageCard(comparison.usage, showAll: showAllUsers))
        return boxes
    }
}
