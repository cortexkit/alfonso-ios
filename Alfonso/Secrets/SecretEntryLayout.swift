import UIKit

/// A plan contains only measured geometry and bindings. In particular it never
/// copies the entered values into a render token or a cache of form rows.
@MainActor
struct SecretEntryLayout {
    typealias Model = SecretEntryModel
    private typealias Palette = AgentPagePalette.UIColors

    enum FieldID: Hashable {
        case name, host, path, location, key, site, username, password, code
        case additionalHost(UUID), additionalPath(UUID), additionalSite(UUID)
    }

    struct Field {
        let id: FieldID
        let prompt: String
        var secure = false
        var contentType: UITextContentType? = nil
        let read: () -> String
        let write: (String) -> Void
        /// Called when the person goes on to something else.
        var leave: (() -> Void)? = nil
    }

    struct Part {
        enum Content {
            case view(MenuBox, decoration: Bool)
            case field(Field)
        }
        var frame: CGRect
        let content: Content
    }

    struct Piece {
        let size: CGSize
        let parts: [Part]

        init(_ box: MenuBox, decoration: Bool = false) {
            size = box.size
            parts = [Part(frame: CGRect(origin: .zero, size: box.size), content: .view(box, decoration: decoration))]
        }

        init(size: CGSize, parts: [Part]) { self.size = size; self.parts = parts }

        init(_ field: Field, width: CGFloat, category: UIContentSizeCategory) {
            let insets = PaperSecretField.insets
            let hasPlainValue = !field.secure && !field.read().isEmpty
            let growth: CGFloat = category.isAccessibilityCategory ? (hasPlainValue ? 2 : 0.33) : (field.secure ? 0.67 : 1.67)
            size = CGSize(width: width, height: PaperSecretField.height(category: category) + growth)
            parts = [Part(frame: CGRect(origin: .zero, size: size).inset(by: insets), content: .field(field))]
        }

        func inset(x: CGFloat = 0, top: CGFloat = 0, bottom: CGFloat = 0, width: CGFloat? = nil) -> Self {
            Self(size: CGSize(width: width ?? size.width + 2 * x, height: size.height + top + bottom),
                 parts: offset(x: x, y: top))
        }

        func offset(x: CGFloat, y: CGFloat) -> [Part] {
            parts.map { Part(frame: $0.frame.offsetBy(dx: x, dy: y), content: $0.content) }
        }

        static func column(_ pieces: [Piece], gap: CGFloat, width: CGFloat) -> Self {
            var bottom: CGFloat = 0
            var parts: [Part] = []
            for (index, piece) in pieces.enumerated() {
                if index > 0 { bottom += gap }
                parts += piece.offset(x: 0, y: bottom)
                bottom += piece.size.height
            }
            return Self(size: CGSize(width: width, height: bottom), parts: parts)
        }
    }

    let model: Model
    let width: CGFloat
    let category: UIContentSizeCategory
    let fingerprint: String?
    let store: () -> Void
    private var style: SecretLayout { SecretLayout(category: category) }
    private var enabled: Bool { !model.areFieldsFrozen }
    private var nameWidth: CGFloat { max(1, width - 4) }
    private var sealed: String { String(localized: .Secrets.secretSealedOne(computer: model.computerLabel)) }

    func form() -> Piece {
        var parts = [Piece(style.text(String(localized: .Secrets.secretAdd), .title, width: width, header: true))]
        let kinds = style.chips(String(localized: .Secrets.secretKind), choices: Model.Kind.allCases, selected: model.kind, title: {
            $0 == .sudoPassword ? String(localized: .Secrets.secretSudoTitle(computer: model.computerLabel)) : $0.label
        }, width: width, enabled: enabled) { kind in
            guard !model.areFieldsFrozen else { return }
            if model.kind != kind { Haptics.play(.selection) }
            model.kind = kind
        }
        parts.append(Piece(kinds))
        parts.append(block(String(localized: .Secrets.secretName), invalid: [.name],
            fields: [input(.name, String(localized: .Secrets.secretNamePrompt), \.name)],
            footers: [footer(.name, String(localized: .Secrets.secretNameHint))]))
        switch model.kind {
        case .apiKey: parts += apiKeySections()
        case .siteLogin: parts += loginSections()
        case .sudoPassword:
            parts.append(block(String(localized: .Secrets.secretSudoTitle(computer: model.computerLabel)), invalid: [.password],
                fields: [input(.password, String(localized: .Secrets.secretPassword), \.password, secure: true, contentType: .password)],
                footers: [footer(.password), caption(sealed)]))
        }
        if let status = status() { parts.append(Piece(status)) }
        return .column(parts, gap: 22, width: width)
    }

    private func apiKeySections() -> [Piece] {
        var first = input(.host, String(localized: .Secrets.secretHostPrompt), \.host)
        first.leave = { model.tidyAddress() }
        var hosts = [hostEntry(host: first,
                               path: input(.path, String(localized: .Secrets.secretPathPrompt), \.pathPrefix))]
        for id in model.additionalHosts.map(\.id) {
            let host = Field(id: .additionalHost(id), prompt: String(localized: .Secrets.secretHostPrompt), read: {
                model.additionalHosts.first { $0.id == id }?.host ?? ""
            }, write: { value in
                if let index = model.additionalHosts.firstIndex(where: { $0.id == id }) { model.additionalHosts[index].host = value }
            }, leave: { model.tidyAddress(of: id) })
            let path = Field(id: .additionalPath(id), prompt: String(localized: .Secrets.secretPathPrompt), read: {
                model.additionalHosts.first { $0.id == id }?.pathPrefix ?? ""
            }, write: { value in
                if let index = model.additionalHosts.firstIndex(where: { $0.id == id }) { model.additionalHosts[index].pathPrefix = value }
            })
            hosts.append(hostEntry(host: host, path: path) { model.additionalHosts.removeAll { $0.id == id } })
        }
        var destination = [section(String(localized: .Secrets.secretUsedHeading)), Piece.column(hosts, gap: 12, width: width)]
        if model.additionalHosts.count < 7 {
            destination.append(action(String(localized: .Secrets.secretAddHost)) { model.additionalHosts.append(.init()) }.inset(x: 2))
        }
        if let footer = footers([footer(.host), footer(.pathPrefix, String(localized: .Secrets.secretPathHint))]) {
            destination.append(footer)
        }
        var placement = [section(String(localized: .Secrets.secretPlaceHeading)), Piece(style.chips(String(localized: .Secrets.secretPlace),
            choices: Model.LocationChoice.allCases, selected: model.locationChoice, title: \.label, width: width, enabled: enabled) { choice in
                guard !model.areFieldsFrozen else { return }
                if model.locationChoice != choice { Haptics.play(.selection) }
                model.locationChoice = choice
            })]
        if let prompt = model.locationChoice.valuePrompt {
            if model.locationChoice == .basic { placement.append(section(String(localized: .Secrets.secretSignInAs))) }
            placement.append(card([field(input(.location, prompt, \.locationValue))], invalid: [.location]).inset(top: 2))
        }
        placement.append(footers([footer(.location)]) ?? Piece(.empty(0)))
        return [.column(destination, gap: 8, width: width), .column(placement, gap: 8, width: width),
                block(String(localized: .Secrets.secretKey), invalid: [.key],
                      fields: [input(.key, String(localized: .Secrets.secretKey), \.apiKey, secure: true)], footers: [footer(.key, sealed)])]
    }

    private func loginSections() -> [Piece] {
        var sites = [card([field(input(.site, "https://example.com", \.origin))], invalid: [.origin])]
        for id in model.additionalSites.map(\.id) {
            let site = Field(id: .additionalSite(id), prompt: "https://example.com", read: {
                model.additionalSites.first { $0.id == id }?.origin ?? ""
            }, write: { value in
                if let index = model.additionalSites.firstIndex(where: { $0.id == id }) { model.additionalSites[index].origin = value }
            })
            sites.append(card([fieldWithRemove(site) { model.additionalSites.removeAll { $0.id == id } }], invalid: [.origin]))
        }
        var siteBlock = [section(String(localized: .Secrets.secretSites)), Piece.column(sites, gap: 12, width: width)]
        if model.additionalSites.count < 3 {
            siteBlock.append(action(String(localized: .Secrets.secretAddSite)) { model.additionalSites.append(.init()) }.inset(x: 2))
        }
        let hint = model.additionalSites.isEmpty ? String(localized: .Secrets.secretSitesOne) : String(localized: .Secrets.secretSitesMany)
        if let footer = footers([footer(.origin, hint)]) { siteBlock.append(footer) }
        let signIn = block(String(localized: .Secrets.secretSignIn), invalid: [.username, .password, .otpauth],
            fields: [input(.username, String(localized: .Secrets.secretUsername), \.username, contentType: .username),
                     input(.password, String(localized: .Secrets.secretPassword), \.password, secure: true, contentType: .password),
                     input(.code, String(localized: .Secrets.secretLink), \.otpauth, secure: true)],
            footers: [footer(.username), footer(.password),
                      footer(.otpauth, String(localized: .Secrets.secretLinkNote)), caption(sealed)])
        return [.column(siteBlock, gap: 8, width: width), signIn]
    }

    private func status() -> MenuBox? {
        switch model.phase {
        case .editing, .stored: return nil
        case .storing:
            let spinner = MenuBox.spinner(category: category)
            let copy = style.text(String(localized: .Secrets.secretStoring(computer: model.computerLabel)), .body, width: width - 40 - spinner.size.width)
            return MenuBox.line([spinner, copy], gap: 12).inset(x: 14, top: 14, bottom: 14, width: width).card(.warm(radius: 16))
        case let .failed(line, canRetry):
            let inside = max(1, width - 32)
            var pieces: [MenuBox]
            if let hold = model.vaultHold {
                pieces = [RemotePairingVaultHoldNotice.box(hold, fingerprint: fingerprint, width: inside, category: category)]
            } else {
                pieces = [style.noted("exclamationmark.triangle.fill", line, color: Palette.brick, width: inside)]
            }
            if canRetry, model.pending != nil {
                let half = max(1, (inside - 10) / 2)
                let retry = style.button(String(localized: .Secrets.tryAgain), .primary, width: half, fullWidth: true, perform: store)
                let reset = style.button(String(localized: .Secrets.secretStartOver), .destructive, width: half, fullWidth: true) { model.startOver() }
                pieces.append(.line([retry, reset], gap: 10))
                pieces.append(style.text(String(localized: .Secrets.secretRetryNote),
                                        .detail, Palette.inkSoft, width: inside))
            }
            let edge = model.vaultHold == nil ? Palette.brick.withAlphaComponent(0.45) : Palette.hairline
            return MenuBox.column(pieces, gap: 12, width: inside).inset(x: 16, top: 16, bottom: 16, width: width)
                .card(.warm(radius: 18, border: .init(width: 0.75, color: edge)))
        }
    }

    private func section(_ title: String) -> Piece {
        Piece(fieldCopy(style.text(title.uppercased(), .section, Palette.inkSoft, width: nameWidth, tracking: 1.1)))
            .inset(x: 2, width: width)
    }

    private func footer(_ field: Model.Field, _ hint: String? = nil) -> MenuBox? {
        if let error = model.error(for: field) { return caption(error, color: Palette.brick) }
        return hint.map { caption($0) }
    }

    private func caption(_ text: String, color: UIColor = Palette.inkSoft) -> MenuBox {
        fieldCopy(style.text(text, .detail, color, width: max(1, width - 8)))
    }

    private func fieldCopy(_ box: MenuBox) -> MenuBox {
        let frozen = !enabled
        return box.modifyingSecretView { if frozen { $0.accessibilityTraits.insert(.notEnabled) } }
    }

    private func footers(_ footers: [MenuBox?]) -> Piece? {
        let boxes = footers.compactMap { $0 }
        guard !boxes.isEmpty else { return nil }
        return Piece(.column(boxes, gap: 4, width: width - 8)).inset(x: 4, width: width)
    }

    private func block(_ title: String, invalid: [Model.Field], fields: [Field], footers: [MenuBox?]) -> Piece {
        var rows: [Piece] = []
        for field in fields {
            if !rows.isEmpty { rows.append(divider()) }
            rows.append(self.field(field))
        }
        var pieces = [section(title), card(rows, invalid: invalid)]
        if let footer = self.footers(footers) { pieces.append(footer) }
        return .column(pieces, gap: 8, width: width)
    }

    private func card(_ fields: [Piece], invalid: [Model.Field]) -> Piece {
        let group = Piece.column(fields, gap: 0, width: width)
        let hasError = invalid.contains { model.error(for: $0) != nil }
        let edge = hasError ? Palette.brick.withAlphaComponent(0.55) : Palette.hairline
        let background = Piece(MenuBox(size: group.size) { UIView() }
            .card(.warm(radius: 16, border: .init(width: 0.75, color: edge))), decoration: true)
        return Piece(size: group.size, parts: background.parts + group.parts)
    }

    private func divider() -> Piece {
        Piece(style.divider(width: width - 14), decoration: true).inset(x: 14, width: width)
    }

    private func hostEntry(host: Field, path: Field, remove: (() -> Void)? = nil) -> Piece {
        card([fieldWithRemove(host, remove), divider(), field(path)], invalid: [.host, .pathPrefix])
    }

    private func fieldWithRemove(_ field: Field, _ remove: (() -> Void)? = nil) -> Piece {
        guard let remove else { return self.field(field) }
        let button = action(String(localized: .Secrets.secretRemove), compact: true, perform: remove)
        let rowWidth = max(29, width - button.size.width - 14)
        let input = Piece(field, width: rowWidth, category: category)
        let height = max(input.size.height, button.size.height)
        return Piece(size: CGSize(width: width, height: height), parts:
            input.offset(x: 0, y: (height - input.size.height) / 2) +
            button.offset(x: width - button.size.width - 14, y: (height - button.size.height) / 2))
    }

    private func field(_ field: Field) -> Piece { Piece(field, width: width, category: category) }

    private func input(_ id: FieldID, _ prompt: String, _ key: ReferenceWritableKeyPath<Model, String>,
                       secure: Bool = false, contentType: UITextContentType? = nil) -> Field {
        Field(id: id, prompt: prompt, secure: secure, contentType: contentType, read: { model[keyPath: key] },
              write: { model[keyPath: key] = $0 })
    }

    private func action(_ title: String, compact: Bool = false, perform: @escaping () -> Void) -> Piece {
        Piece(style.button(title, .plain, width: width, compact: compact, enabled: enabled) {
            guard !model.areFieldsFrozen else { return }
            perform()
        })
    }
}
