import UIKit

@MainActor
enum QuotaGlanceStrip {
    static func box(_ groups: [QuotasPresentation.ProviderGroup], width: CGFloat,
                    jump: @escaping (String) -> Void) -> MenuBox {
        let tiles = groups.map { group in tile(group).action(label(group)) { jump(group.provider) } }
        let content = MenuBox.line(tiles, gap: 10).inset(x: 2, top: 4, bottom: 4)
        return MenuBox(size: CGSize(width: width, height: content.size.height)) {
            let scroll = UIScrollView()
            scroll.showsHorizontalScrollIndicator = false
            scroll.clipsToBounds = false
            scroll.contentSize = content.size
            let strip = content.make()
            strip.frame = CGRect(origin: .zero, size: content.size)
            scroll.addSubview(strip)
            scroll.accessibilityElements = [strip]
            return scroll
        }
    }

    private static func label(_ group: QuotasPresentation.ProviderGroup) -> String {
        let name = QuotasPresentation.providerName(group.provider)
        guard let headline = QuotasPresentation.headline(group) else {
            if let unmetered = QuotasPresentation.unmeteredHeadline(group) { return "\(name), \(unmetered.lowercased())" }
            return String(localized: .Quotas.quotaTileCredit(provider: name))
        }
        return String(localized: .Quotas.quotaTileUsed(provider: name, percent: Int((headline.usedFraction * 100).rounded()), limit: headline.usedName))
    }

    private static func tile(_ group: QuotasPresentation.ProviderGroup) -> MenuBox {
        let headline = QuotasPresentation.headline(group)
        let unmetered = headline == nil ? QuotasPresentation.unmeteredHeadline(group) : nil
        // A provider that measures none of its pools has no figure; the gauge
        // the page shows when no quota readings are shared stands in for one.
        let emptySymbol = unmetered == nil ? "creditcard" : "gauge.with.dots.needle.33percent"
        let amount = headline.map {
            MenuBox.text(SentenceValues().percent($0.usedFraction * 100),
                         PaperText.font(15, weight: .semibold, design: .rounded, monoDigits: true),
                         $0.tone == .plenty ? PaperPalette.ink : $0.tone.text, width: 54, lines: 1)
        } ?? .icon(emptySymbol, size: 15, weight: .medium, color: PaperPalette.inkSoft)
        let ring = MenuBox(size: CGSize(width: 54, height: 54)) {
            let view = QuotaRing(headline: headline)
            let foreground = amount.make()
            foreground.frame = CGRect(x: (54 - amount.size.width) / 2, y: (54 - amount.size.height) / 2,
                                      width: amount.size.width, height: amount.size.height)
            view.addSubview(foreground)
            return view
        }
        let name = fittedText(QuotasPresentation.providerName(group.provider), size: 13, weight: .semibold, color: PaperPalette.ink)
        let detail = fittedText(headline.map { $0.usedName } ?? unmetered ?? String(localized: .Quotas.quotaCredit), size: 11, weight: .medium, color: PaperPalette.inkFaint)
        return MenuBox.column([ring, .column([name, detail], gap: 2, centered: true, width: 108)],
            gap: 10, centered: true, width: 108).inset(top: 14, bottom: 14).card(.warm(radius: 18))
    }

    private static func fittedText(_ text: String, size: CGFloat, weight: UIFont.Weight, color: UIColor) -> MenuBox {
        let font = MenuFurnitureLayout.rounded(size, weight)
        let base = MenuBox.text(text, font, color, width: 96, lines: 1, alignment: .center)
        return MenuBox(size: base.size) {
            let view = base.make()
            (view as? UILabel)?.adjustsFontSizeToFitWidth = true
            (view as? UILabel)?.minimumScaleFactor = 0.75
            return view
        }
    }
}

private final class QuotaRing: UIView {
    private let headline: QuotasPresentation.Pooled?
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()

    init(headline: QuotasPresentation.Pooled?) {
        self.headline = headline
        super.init(frame: .zero)
        for shape in [track, arc] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineWidth = 6
            shape.lineCap = .round
            layer.addSublayer(shape)
        }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (ring: QuotaRing, _) in ring.updateColors() }
        updateColors()
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = UIBezierPath(arcCenter: center, radius: bounds.width / 2, startAngle: -.pi / 2,
                                endAngle: .pi * 3 / 2, clockwise: true).cgPath
        track.path = path
        arc.path = path
        // A stroke of length zero with round caps would still draw a dot.
        arc.isHidden = (headline?.usedFraction ?? 0) <= 0
        arc.strokeEnd = headline?.usedFraction ?? 0
    }

    private func updateColors() {
        track.strokeColor = PaperPalette.ink.withAlphaComponent(0.07).resolvedColor(with: traitCollection).cgColor
        let tone = headline?.tone.fill ?? .clear
        arc.strokeColor = tone.resolvedColor(with: traitCollection).cgColor
    }
}

@MainActor
enum QuotaProviderCard {
    /// `computers` are the names of the computers that the entries come from.
    static func box(_ group: QuotasPresentation.ProviderGroup, now: Date, width: CGFloat,
                    computerLines: [String?]? = nil, computers: [String?]? = nil, open: @escaping (Int) -> Void) -> MenuBox {
        let inside = width - 32
        let font = MenuFurnitureLayout.rounded(19, .semibold)
        let title = MenuBox.text(QuotasPresentation.providerName(group.provider), font, PaperPalette.ink, width: inside)
        let count = MenuBox.text(QuotasPresentation.countLine(group), MenuFurnitureLayout.meta,
                                 PaperPalette.inkFaint, width: inside)
        let header = group.entries.count > 1 ? MenuFurnitureLayout.trailing(title, font: font, count,
            rightFont: MenuFurnitureLayout.meta, width: inside) : title
        let pooled = QuotasPresentation.pooled(group)
        var rows = [header.inset(x: 16, top: 16, bottom: pooled.isEmpty ? 6 : 12, width: width)]
        if !pooled.isEmpty {
            rows.append(MenuBox.column(pooled.map { pooledRow($0, width: inside) }, gap: 10, width: inside)
                .inset(x: 16, bottom: 14))
        }
        for (index, (entry, personLine)) in zip(group.entries, QuotasPresentation.personLines(in: group)).enumerated() {
            let leading: CGFloat = index == 0 ? 0 : 16
            let divider = MenuFurnitureLayout.rule(width - leading).inset(x: leading, width: width)
            let account = QuotaAccountBlock.box(entry, now: now, width: width,
                showsName: group.entries.count > 1 || QuotasPresentation.accountName(entry) != nil,
                personLine: personLine, computerLine: computerLines?[index],
                trouble: entry.trouble(on: computers?[index])) { open(index) }
            rows.append(.column([divider, account], gap: 0, width: width))
        }
        return .scrollGroup(rows, width: width, top: 0, style: .warm(radius: 22))
    }

    private static func pooledRow(_ pooled: QuotasPresentation.Pooled, width: CGFloat) -> MenuBox {
        let font = MenuFurnitureLayout.rounded(13, .semibold)
        let amount = String(localized: .Quotas.quotaOfUsed(used: pooled.usedFigure(), accounts: pooled.accounts))
        let left = MenuBox.text(pooled.name, font, PaperPalette.inkSoft, width: width, lines: 1)
        let right = MenuBox.text(amount, MenuFurnitureLayout.meta, pooled.tone == .plenty ? PaperPalette.inkSoft : pooled.tone.text,
                                 width: width, lines: 1)
        let top = MenuFurnitureLayout.trailing(left, font: font, right, rightFont: MenuFurnitureLayout.meta, width: width)
        let segments = CGFloat(pooled.segments.count)
        let barWidth = max(0, (width - 3 * (segments - 1)) / segments)
        let bar = MenuBox.line(pooled.segments.map { QuotaRow.bar($0, width: barWidth, height: 8) }, gap: 3)
        return MenuBox.column([top, bar], gap: 6, width: width).combined("\(pooled.name), \(amount)")
    }
}

@MainActor
private enum QuotaAccountBlock {
    static func box(_ entry: QuotaEntry, now: Date, width: CGFloat, showsName: Bool,
                    personLine: String?, computerLine: String?, trouble: Trouble?, open: @escaping () -> Void) -> MenuBox {
        let inside = width - 32
        var rows: [MenuBox] = []
        var labels: [String] = []
        if showsName {
            let name = QuotasPresentation.rowName(entry)
            let dot = MenuBox.dot(8, color: entry.connected ? QuotasPresentation.tone(of: entry).fill : PaperPalette.inkFaint,
                                  ring: entry.connected ? 0 : 1.5)
            var chips: [MenuBox] = []
            labels.append(name)
            if let plan = entry.plan.map(QuotasPresentation.plan) { chips.append(chip(plan)); labels.append(plan) }
            if let count = entry.savedResets?.availableCount, count > 0 {
                let saved = String(localized: .Quotas.quotaSaved(count: count))
                chips.append(chip(saved, symbol: "arrow.counterclockwise"))
                labels.append(saved)
            }
            let chevron = MenuBox.icon("chevron.right", size: 11, weight: .semibold)
            let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            let available = inside - 8 - 8 - (8 + 4 + 8) - chevron.size.width - chips.reduce(0) { $0 + $1.size.width + 8 }
            let title = MenuBox.text(name, font, PaperPalette.ink,
                width: MenuFurnitureLayout.middleTruncatedWidth(name, font: font, limit: available), lines: 1, middle: true)
            let leading = MenuBox.line([dot, title] + chips, gap: 8)
            let height = max(leading.size.height, chevron.size.height)
            rows.append(.positioned([(leading, CGPoint(x: 0, y: (height - leading.size.height) / 2)),
                (chevron, CGPoint(x: inside - chevron.size.width, y: (height - chevron.size.height) / 2))], width: inside, height: height))
            for line in [personLine, computerLine].compactMap({ $0 }) {
                rows.append(.text(line, MenuFurnitureLayout.meta, PaperPalette.inkSoft, width: inside - 16)
                    .inset(x: 16, width: inside))
                labels.append(line)
            }
        }
        let troubleLine = trouble.map { TroubleLine($0, after: lead(entry, now: now), text: CauseText(now: now)) }
        if let line = troubleLine?.text ?? freshness(entry, now: now) {
            let warning = MenuBox.icon("exclamationmark.arrow.triangle.2.circlepath", size: 12, color: PaperPalette.amber)
            rows.append(.line([warning, .text(line, MenuFurnitureLayout.meta, PaperPalette.amber,
                                             width: inside - warning.size.width - 5, lines: troubleLine == nil && entry.advice == nil ? 2 : 0)], gap: 5))
            labels.append(line)
        }
        for window in entry.windows {
            let row = QuotaWindowRow.row(window, now: now, width: inside)
            rows.append(row.box); labels.append(row.label)
        }
        for pool in entry.unmeteredPools {
            let row = QuotaUnmeteredRow.row(pool, width: inside)
            rows.append(row.box); labels.append(row.label)
        }
        for pool in entry.pools {
            let row = QuotaPoolRow.row(pool, now: now, width: inside)
            rows.append(row.box); labels.append(row.label)
        }
        let body = MenuBox.column(rows, gap: 10, width: inside).inset(x: 16, top: 14, bottom: 14)
        let action = body.action(labels.joined(separator: ", "), perform: open)
        return MenuBox(size: action.size) {
            let view = action.make()
            view.accessibilityHint = String(localized: .Quotas.quotaAccountHint)
            if let troubleLine { view.accessibilityAttributedLabel = Self.spoken(labels, troubleLine) }
            return view
        }
    }

    /// The row's label with the language of the reason, which can be another one than the app's.
    private static func spoken(_ labels: [String], _ line: TroubleLine) -> NSAttributedString {
        let label = NSMutableAttributedString()
        for (index, part) in labels.enumerated() {
            if index > 0 { label.append(NSAttributedString(string: ", ")) }
            label.append(part == line.text ? line.spoken : NSAttributedString(string: part))
        }
        return label
    }

    /// What stands before the reason. A reason beside a fresh reading, which isn't about its age, stands alone.
    private static func lead(_ entry: QuotaEntry, now: Date) -> String? {
        if entry.stale != nil { return lastReading(entry, now: now) }
        return entry.hasFigures ? nil : String(localized: .Quotas.quotaNoReadingYet)
    }

    private static func lastReading(_ entry: QuotaEntry, now: Date) -> String {
        entry.fetchedAt.map { String(localized: .Quotas.quotaLastReading(age: QuotasPresentation.age(of: $0, now: now))) } ?? String(localized: .Quotas.quotaRefreshFailing)
    }

    private static func freshness(_ entry: QuotaEntry, now: Date) -> String? {
        if let stale = entry.stale {
            var line = lastReading(entry, now: now)
            if let reason = QuotasPresentation.staleReason(stale.reason) { line += " · \(reason)" }
            return line
        }
        if let error = entry.errorClass, !entry.hasFigures {
            return entry.advice ?? QuotasPresentation.noReading(error)
        }
        return nil
    }

    private static func chip(_ title: String, symbol: String? = nil) -> MenuBox {
        let text = MenuBox.text(title, MenuFurnitureLayout.rounded(11, .semibold), PaperPalette.inkSoft, width: 140, lines: 1)
        let icon = symbol.map { MenuBox.icon($0, size: 9, weight: .bold, color: PaperPalette.inkSoft) }
        let body = MenuBox.line((icon.map { [$0] } ?? []) + [text], gap: 3).inset(x: 7, top: 3, bottom: 3)
        return body.card(MenuFurnitureLayout.edge(0, radius: body.size.height / 2,
                                                  fill: PaperPalette.ink.withAlphaComponent(0.06), shadow: false))
    }
}

@MainActor
struct QuotaRow {
    let box: MenuBox
    let label: String
    var combined: MenuBox { box.combined(label) }

    static func bar(_ usedFraction: Double, width: CGFloat, height: CGFloat = 6) -> MenuBox {
        MenuBox(size: CGSize(width: width, height: height)) {
            let track = UIView()
            track.backgroundColor = PaperPalette.ink.withAlphaComponent(0.07)
            track.layer.cornerRadius = height / 2
            track.clipsToBounds = true
            if usedFraction > 0 {
                let fill = UIView(frame: CGRect(x: 0, y: 0, width: max(height, width * min(1, usedFraction)), height: height))
                fill.backgroundColor = QuotasPresentation.tone(usedPercent: usedFraction * 100).fill
                fill.layer.cornerRadius = height / 2
                track.addSubview(fill)
            }
            return track
        }
    }
}

@MainActor
enum QuotaWindowRow {
    static func row(_ window: QuotaWindow, now: Date, width: CGFloat) -> QuotaRow {
        let tone = QuotasPresentation.tone(usedPercent: window.usedPercent)
        let name = QuotasPresentation.windowName(window)
        let amount = tone == .usedUp ? String(localized: .Quotas.quotaUsedUp) : String(localized: .Quotas.quotaUsed(percent: SentenceValues().percent(window.usedPercent, decimals: 0...1)))
        let amountFont = PaperText.font(13, weight: .semibold, design: .rounded, monoDigits: true)
        let value = MenuBox.text(amount, amountFont, tone == .plenty ? PaperPalette.ink : tone.text, width: width, lines: 1)
        let figures: MenuBox
        let detail: String
        if let countdown = window.resetsAt.flatMap({ QuotasPresentation.countdown(to: $0, now: now) }) {
            detail = " · " + (tone == .usedUp ? String(localized: .Quotas.quotaBack(countdown: countdown)) : countdown)
            let font = PaperText.font(12, weight: tone == .usedUp ? .semibold : .medium, design: .rounded, monoDigits: true)
            let when = MenuBox.text(detail, font, tone == .usedUp ? tone.text : PaperPalette.inkFaint,
                                    width: width - value.size.width, lines: 1)
            let y = MenuFurnitureLayout.align(amountFont.ascender - font.ascender)
            figures = .positioned([(value, .zero), (when, CGPoint(x: value.size.width, y: y))],
                width: value.size.width + when.size.width, height: max(value.size.height, when.size.height + y))
        } else {
            detail = ""
            figures = value
        }
        let font = UIFont.systemFont(ofSize: 13, weight: .medium)
        let title = MenuBox.text(name, font, PaperPalette.inkSoft, width: width - figures.size.width - 8, lines: 1)
        let line = MenuFurnitureLayout.trailing(title, font: font, figures, rightFont: amountFont, width: width)
        return QuotaRow(box: .column([line, QuotaRow.bar(window.usedPercent / 100, width: width)], gap: 6, width: width),
                        label: "\(name), \(amount)\(detail)")
    }
}

@MainActor
enum QuotaUnmeteredRow {
    /// A pool the provider doesn't measure, drawn like a limit's line without
    /// its bar: the pool's name, if the provider sent one, and how it is
    /// charged where a limit shows its percentage.
    static func row(_ pool: QuotaUnmeteredPool, width: CGFloat) -> QuotaRow {
        let charge = QuotasPresentation.charge(pool)
        let chargeFont = PaperText.font(13, weight: .semibold, design: .rounded)
        let value = MenuBox.text(charge, chargeFont, PaperPalette.ink, width: width, lines: 1)
        guard let name = QuotasPresentation.poolTitle(pool) else { return QuotaRow(box: value, label: charge) }
        let font = UIFont.systemFont(ofSize: 13, weight: .medium)
        let title = MenuBox.text(name, font, PaperPalette.inkSoft, width: width - value.size.width - 8, lines: 1)
        return QuotaRow(box: MenuFurnitureLayout.trailing(title, font: font, value, rightFont: chargeFont, width: width),
                        label: "\(name), \(charge)")
    }
}

@MainActor
enum QuotaPoolRow {
    static func row(_ pool: QuotaPool, now: Date, width: CGFloat) -> QuotaRow {
        let left = leftText(pool)
        let font = PaperText.font(13, weight: .semibold, design: .rounded, monoDigits: true)
        let short = MenuBox.text(left, font, (pool.remaining?.value ?? 1) <= 0 ? PaperPalette.brick : PaperPalette.ink,
                                 width: width, lines: 1)
        let amount = MenuBox(size: short.size) {
            let view = short.make()
            (view as? UILabel)?.adjustsFontSizeToFitWidth = true
            (view as? UILabel)?.minimumScaleFactor = 0.8
            return view
        }
        let titleFont = UIFont.systemFont(ofSize: 13, weight: .medium)
        let title = MenuBox.text(pool.label, titleFont, PaperPalette.inkSoft, width: width - amount.size.width - 8, lines: 1)
        var rows = [MenuFurnitureLayout.trailing(title, font: titleFont, amount, rightFont: font, width: width)]
        var labels = [pool.label, left]
        if let remaining = pool.remaining, let total = pool.total, total.value > 0 {
            let all = NSDecimalNumber(decimal: total.value).doubleValue
            let held = NSDecimalNumber(decimal: remaining.value).doubleValue
            rows.append(QuotaRow.bar(min(1, max(0, 1 - held / all)), width: width))
        }
        if let detail = note(pool, now: now) {
            rows.append(.text(detail, MenuFurnitureLayout.rounded(11, .medium), PaperPalette.inkFaint, width: width))
            labels.append(detail)
        }
        return QuotaRow(box: .column(rows, gap: 6, width: width), label: labels.joined(separator: ", "))
    }

    private static func leftText(_ pool: QuotaPool) -> String {
        guard let remaining = pool.remaining else { return "–" }
        let left = QuotasPresentation.amount(remaining)
        guard let total = pool.total else { return String(localized: .Quotas.quotaCreditLeft(amount: left)) }
        return String(localized: .Quotas.quotaCreditOf(left: left, total: QuotasPresentation.amount(total)))
    }

    private static func note(_ pool: QuotaPool, now: Date) -> String? {
        var parts: [String] = []
        switch pool.funding {
        case "subscription": parts.append(String(localized: .Quotas.quotaFundingPlan))
        case "purchased": parts.append(String(localized: .Quotas.quotaFundingBought))
        case "granted": parts.append(String(localized: .Quotas.quotaFundingGranted))
        default: break
        }
        if let expires = pool.expiresAt { parts.append(String(localized: .Quotas.quotaExpires(day: QuotasPresentation.date(expires, now: now)))) }
        if let resets = pool.resetsAt, let countdown = QuotasPresentation.countdown(to: resets, now: now) { parts.append(String(localized: .Quotas.quotaTopsUp(countdown: countdown))) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
