import UIKit

enum ProfileCopy {
    static let notSet = String(localized: .Personalization.projectNotSet)
    static let saving = String(localized: .Personalization.connSaving)
    static let offline = String(localized: .Personalization.profileLocked)

    static let rows: [(field: ProfileField, title: String, detail: String)] = [
        (.name, String(localized: .Personalization.profileName), String(localized: .Personalization.profileNameText)),
        (.addressAs, String(localized: .Personalization.profileCalled), String(localized: .Personalization.profileCalledText)),
        (.pronouns, String(localized: .Personalization.profilePronouns), String(localized: .Personalization.profilePronounsText)),
        (.computerSavviness, String(localized: .Personalization.profileTechnical), String(localized: .Personalization.profileTechnicalText)),
        (.verbosity, String(localized: .Personalization.profileLength), String(localized: .Personalization.profileLengthText)),
        (.timeZone, String(localized: .Personalization.profileZone), String(localized: .Personalization.profileZoneText)),
        (.expertise, String(localized: .Personalization.profileKnows), String(localized: .Personalization.expertiseText)),
    ]

    static func choices(_ field: ProfileField) -> [(String, ProfileValue)] {
        switch field {
        case .computerSavviness: [(String(localized: .Personalization.profileEveryday), .number(1)), (String(localized: .Personalization.profileSavvy), .number(2)),
                                  (String(localized: .Personalization.profileHacker), .number(3))]
        case .verbosity: [(String(localized: .Personalization.profileConcise), .text("concise")), (String(localized: .Personalization.profileBalanced), .text("balanced")), (String(localized: .Personalization.profileDetailed), .text("detailed"))]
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
        default: String(localized: .Personalization.expertiseLines(count: count))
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
