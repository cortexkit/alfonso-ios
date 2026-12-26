import UIKit

enum ProfileCopy {
    static let notSet = "Not set"
    static let saving = "Saving…"
    static let offline = "You can change these when a paired computer answers."

    static let rows: [(field: ProfileField, title: String, detail: String)] = [
        (.name, "Your name", "Your full name, as your Fonsos write it."),
        (.addressAs, "What Fonsos call you", "The name they use when they speak to you."),
        (.pronouns, "Pronouns", "Used when a Fonso writes about you."),
        (.computerSavviness, "How technical you are", "How much detail your Fonsos and the apps show you."),
        (.verbosity, "Reply length", "How long your Fonsos' replies are."),
        (.timeZone, "Time zone", "The zone your Fonsos use for your times and dates."),
        (.expertise, "What you know", "What you know in each workspace or project, so explanations fit it."),
    ]

    static func choices(_ field: ProfileField) -> [(String, ProfileValue)] {
        switch field {
        case .computerSavviness: [("Everyday", .number(1)), ("Computer-savvy", .number(2)), ("Hacker", .number(3))]
        case .verbosity: [("Concise", .text("concise")), ("Balanced", .text("balanced")), ("Detailed", .text("detailed"))]
        default: []
        }
    }

    static func label(for value: ProfileValue?, field: ProfileField) -> String {
        guard let value else { return notSet }
        let choices = choices(field)
        if !choices.isEmpty { return choices.first { $0.1 == value }?.0 ?? notSet }
        if case let .text(text) = value { return text }
        return notSet
    }

    static func expertiseCount(_ count: Int) -> String {
        switch count {
        case 0: notSet
        case 1: "1 line"
        default: "\(count) lines"
        }
    }

    static func scopes(saved: [ProfileExpertise], inventory: [ProfileScope]?, knownProjects: [ProfileScope]) -> [ProfileScope] {
        var scopes: [ProfileScope: ProfileScope] = [:]
        for scope in saved.map(\.scope) + (inventory ?? knownProjects) {
            if scopes[scope]?.name == nil || scope.name != nil { scopes[scope] = scope }
        }
        return scopes.values.sorted {
            if $0.kind != $1.kind { return $0.kind == .workspace }
            let order = ($0.name ?? $0.id).localizedStandardCompare($1.name ?? $1.id)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

@MainActor
enum ProfileStyle {
    static func surface(radius: CGFloat) -> UIView {
        let view = UIView()
        view.backgroundColor = PaperPalette.card
        view.layer.cornerRadius = radius
        view.layer.cornerCurve = .continuous
        view.layer.borderWidth = 0.75
        view.layer.borderColor = PaperPalette.hairline.resolvedColor(with: view.traitCollection).cgColor
        view.registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance) { (view: UIView, _) in
            view.layer.borderColor = PaperPalette.hairline.resolvedColor(with: view.traitCollection).cgColor
        }
        return view
    }

    static func label(color: UIColor = PaperPalette.ink) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.lineBreakStrategy = []
        label.textColor = color
        return label
    }

    @discardableResult
    static func place(_ label: UILabel, text: String, font: UIFont, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let width = max(1, width)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = label.textAlignment
        let content = NSMutableAttributedString(string: text, attributes: [.font: font, .paragraphStyle: paragraph])
        // A scope ID or a supplied name can be wider than the whole measure.
        // Scale only those tokens rather than splitting them across two lines.
        for word in text.split(whereSeparator: \.isWhitespace) {
            let natural = (String(word) as NSString).size(withAttributes: [.font: font]).width
            guard natural > width - 1 else { continue }
            content.addAttribute(.font, value: font.withSize(max(1, font.pointSize * (width - 1) / natural)),
                                 range: NSRange(word.startIndex..<word.endIndex, in: text))
        }
        label.attributedText = content
        let height = ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        label.frame = CGRect(x: x, y: y, width: width, height: height)
        return height
    }
}
