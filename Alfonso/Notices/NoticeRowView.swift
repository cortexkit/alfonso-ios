import Observation
import UIKit

/// Models each attachment check and open for the notice row that owns it.
/// Leaving that row cancels an in-flight open.
@MainActor
final class NoticeAttachmentActions {
    let row: LocatedNotice
    private weak var model: AttentionModel?
    private var artifactScope: ChatLinkScope?
    private var opening: Task<Void, Never>?
    private var checked = false
    private(set) var problem: String?
    var didChange: (() -> Void)?

    init(row: LocatedNotice, model: AttentionModel) {
        self.row = row
        self.model = model
    }

    func presentation(for attachment: UserNotice.Attachment) -> NoticeAttachmentPresentation {
        NoticeAttachmentPresentation(attachment: attachment, scope: artifactScope)
    }

    func appear() {
        guard !checked else { return }
        checked = true
        let targets = (row.notice.attachments ?? []).filter { $0.kind == .artifactID }.compactMap { presentation(for: $0).target }
        guard !targets.isEmpty else { return }
        let scope = artifactScope ?? model?.notices?.attachmentScope(for: row.id)
        artifactScope = scope
        observeTitles(for: targets)
        scope?.check(targets)
    }

    private func observeTitles(for targets: [ChatLinkTarget]) {
        withObservationTracking {
            for target in targets { _ = artifactScope?.artifactTitle(for: target) }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.checked else { return }
                self.observeTitles(for: targets)
                self.didChange?()
            }
        }
    }

    func disappear() {
        opening?.cancel()
        opening = nil
        didChange = nil
    }

    func open(_ attachment: UserNotice.Attachment) {
        if attachment.kind == .url {
            if let target = presentation(for: attachment).target { ChatLinks.shared.open(target, words: presentation(for: attachment).title) }
            return
        }
        guard opening == nil else { return }
        if problem != nil { problem = nil; didChange?() }
        opening = Task { [weak self] in
            guard let self else { return }
            let opened = await openFile(attachment)
            guard !Task.isCancelled else { return }
            opening = nil
            if !opened { problem = openFailure(attachment); didChange?() }
        }
    }

    private func openFailure(_ attachment: UserNotice.Attachment) -> String {
        let presentation = presentation(for: attachment)
        guard let unconfirmed = model?.problems.first(where: {
            $0.kind == .unconfirmed && $0.computerKey == row.id.computer
        }) else { return presentation.openFailure }
        return presentation.refusal + " \(unconfirmed.title)."
    }

    private func openFile(_ attachment: UserNotice.Attachment) async -> Bool {
        let scope: ChatLinkScope?
        switch attachment.kind {
        case .path:
            scope = model?.noticeFileScope(for: row)
        case .artifactID:
            // Page bundles and reviews accept only a question's attachment or a session's file, not a bare artifact id.
            scope = artifactScope ?? model?.notices?.attachmentScope(for: row.id)
            artifactScope = scope
        case .url:
            return false
        }
        let presentation = presentation(for: attachment)
        guard let scope, let target = presentation.target else { return false }
        var readerPresented = false
        scope.openDocument = { [weak scope] document, link in
            guard !Task.isCancelled, let scope, let top = ReviewOpening.topController(),
                  !top.isBeingDismissed, top.presentedViewController == nil else { return }
            ChatDocumentReaderController.open(document, scope: scope, from: link, over: top)
            readerPresented = true
        }
        let confirmed = await presentation.confirmAndOpen(in: scope)
        return confirmed && (readerPresented || scope.webPage(of: target) != nil)
    }
}

@MainActor
struct NoticeRowLayout {
    private typealias Ink = AgentPagePalette.UIColors
    private enum Part {
        case label(String, UIFont, UIColor)
        case prose(NSAttributedString, UIFont, Int, Bool, layoutWidth: CGFloat)
        case symbol(String, UIFont, UIColor, String?)
        case face(UIImage)
        case dot
        case divider
        case attachment(UserNotice.Attachment, NoticeAttachmentPresentation)
        case dismiss, mute
    }

    private var parts: [(CGRect, Part)] = []
    private let quiet: Bool
    private let disabled: Bool
    private(set) var height: CGFloat = 0

    init(content: NoticeCard, width: CGFloat, disabled: Bool, actions: NoticeAttachmentActions?,
         category: UIContentSizeCategory = .large) {
        quiet = content.quiet
        self.disabled = disabled
        let expanded = content.expanded
        let notice = content.notice
        let pad: CGFloat = expanded ? 18 : 12
        let gap: CGFloat = expanded ? 18 : 8
        let w = max(1, width - 2 * pad)
        let ink = content.quiet ? Ink.inkSoft : Ink.ink
        let nameFont = UIFont.systemFont(ofSize: 14, weight: .semibold)
        let ageFont = UIFont.systemFont(ofSize: 11)
        let headerHeight = (content.face != nil || content.neutralSenderIcon != nil) ? 28 : BellDrawing.line(nameFont)
        var y = pad
        var x = pad

        if let icon = content.neutralSenderIcon {
            let iconFont = PaperText.font(.body, category: category)
            parts.append((CGRect(x: x, y: y, width: 28, height: 28), .symbol(icon, iconFont, Ink.inkSoft, icon)))
            x += 36
        } else if let face = content.face {
            parts.append((CGRect(x: x, y: y, width: 28, height: 28), .face(face)))
            x += 36
        }
        let age = content.age(notice.updatedAt)
        let ageSize = BellDrawing.size(age, ageFont, w)
        let name = BellDrawing.size(content.name, nameFont, max(1, width - pad - x - ageSize.width - 40))
        func centeredY(_ height: CGFloat) -> CGFloat { y + (headerHeight - height) / 2 }
        parts.append((CGRect(x: x, y: centeredY(name.height), width: name.width, height: name.height), .label(content.name, nameFont, ink)))
        if notice.severity == "urgent" {
            parts.append((CGRect(x: x + name.width + 9, y: centeredY(12), width: 12, height: 12),
                          .symbol("exclamationmark.circle.fill", .systemFont(ofSize: 12), Ink.warning, String(localized: .Notices.noticesIsUrgent))))
        }
        if content.unread && !expanded {
            parts.append((CGRect(x: width - pad - ageSize.width - 13, y: centeredY(5), width: 5, height: 5), .dot))
        }
        parts.append((CGRect(x: width - pad - ageSize.width, y: centeredY(ageSize.height), width: ageSize.width, height: ageSize.height),
                      .label(age, ageFont, Ink.inkSoft)))
        y += headerHeight + gap

        func prose(_ text: String, font: UIFont, color: UIColor, lines: Int = 0, spacing: CGFloat = 0, selection: Bool = false) {
            let attributed = BellDrawing.prose(text, project: content.referenceProject, font: font, color: color, spacing: spacing)
            let size = BellDrawing.proseSize(attributed, width: w, font: font, lines: lines, spacing: spacing)
            parts.append((CGRect(x: pad, y: y, width: size.width, height: size.height), .prose(attributed, font, lines, selection, layoutWidth: w)))
            y += size.height + gap
        }
        func label(_ text: String, font: UIFont, color: UIColor, centered: Bool = false, after: CGFloat? = nil) {
            let size = BellDrawing.size(text, font, w)
            parts.append((CGRect(x: centered ? (width - size.width) / 2 : pad, y: y, width: size.width, height: size.height),
                          .label(text, font, color)))
            y += size.height + (after ?? gap)
        }
        if !notice.hasMessage {
            prose(notice.title, font: .systemFont(ofSize: expanded ? 22 : 17, weight: .semibold), color: ink)
        }
        if let body = notice.body, !body.isEmpty {
            if notice.hasMessage && !expanded {
                prose(NoticeCard.excerpt(body), font: .systemFont(ofSize: 17, weight: .semibold), color: ink, lines: 3)
            } else {
                prose(expanded ? body : NoticeCard.excerpt(body), font: .systemFont(ofSize: expanded ? 17 : 14),
                      color: expanded ? ink : Ink.inkSoft, lines: expanded ? 0 : 2, spacing: expanded ? 5 : 2, selection: true)
            }
        }
        if notice.state == "resolved" {
            label(notice.resolution.map { String(localized: .Notices.noticesResolvedWith(resolution: $0)) } ?? String(localized: .Notices.noticesResolved), font: .systemFont(ofSize: 13), color: Ink.inkSoft)
        }
        if let attachments = notice.attachments, !attachments.isEmpty {
            var x = pad
            var lineHeight: CGFloat = 0
            let font = UIFont.systemFont(ofSize: 12, weight: .medium)
            for attachment in attachments {
                let presentation = actions?.presentation(for: attachment) ?? NoticeAttachmentPresentation(attachment: attachment)
                let title = BellDrawing.size(presentation.title, font, max(1, w - 38))
                let symbol = BellDrawing.image(presentation.symbol, font: font)
                let size = CGSize(width: min(w, title.width + 28 + (symbol?.size.width ?? 12)),
                                  height: max(title.height, symbol?.size.height ?? 0) + 10)
                if x > pad, x + size.width > width - pad { y += lineHeight + 6; x = pad; lineHeight = 0 }
                parts.append((CGRect(origin: CGPoint(x: x, y: y), size: size), .attachment(attachment, presentation)))
                x += size.width + 6
                lineHeight = max(lineHeight, size.height)
            }
            y += lineHeight + 0.667 + (actions?.problem == nil ? gap : 6)
            if let problem = actions?.problem { label(problem, font: .systemFont(ofSize: 12), color: Ink.inkSoft) }
        }
        if expanded {
            label(String(localized: .Notices.noticesCreatedUpdated(created: content.age(notice.createdAt), updated: age)), font: ageFont, color: Ink.inkSoft)
            parts.append((CGRect(x: pad, y: y + 2, width: w, height: 0.5), .divider))
            y += gap + 4.5
            if content.model.notices != nil {
                let dismissHeight = PaperButton.height(for: String(localized: .Notices.noticesDismiss), width: w, category: category)
                parts.append((CGRect(x: pad, y: y, width: w, height: dismissHeight), .dismiss))
                y += dismissHeight + 10
                if !notice.muteScopes.isEmpty {
                    let style = PaperButton.Style()
                    let font = PaperButton.font(category, style: style)
                    let imageWidth = BellDrawing.image("bell.slash", font: font)?.size.width ?? 0
                    let title = BellDrawing.size(String(localized: .Notices.noticesMuteLike), font, max(1, w - 36 - 6 - imageWidth))
                    let wrappedLineSpace = title.height > BellDrawing.line(font) ? 1.333 : 0.0
                    let height = max(title.height + 24 + wrappedLineSpace, PaperButton.height(for: String(localized: .Notices.noticesMuteLike), width: w,
                        category: category, symbol: "bell.slash"))
                    parts.append((CGRect(x: pad, y: y, width: w, height: height), .mute))
                    y += height + 10
                    label(NoticeMuteCopy.opened(notice, senderName: content.name), font: .systemFont(ofSize: 12),
                          color: Ink.inkSoft, centered: true, after: 10)
                }
                y += gap - 10
            }
        }
        height = y - gap + pad
    }

    func makeView(attachments: NoticeAttachmentActions?, open: (() -> Void)?, mute: @escaping () -> Void,
                  dismiss: @escaping () -> Void = {}) -> UIView {
        let surface = PaperSurface(style: .init(radius: 18, fill: quiet ? Ink.paper : Ink.card, border: .hairline,
            shadow: PaperShadow(color: .black, opacity: 0.035, radius: 12, offset: CGSize(width: 0, height: 6))))
        if let open { surface.addGestureRecognizer(NoticeTapRecognizer(open)) }
        for (frame, part) in parts {
            let view: UIView
            switch part {
            case let .label(text, font, color):
                view = BellDrawing.label(text, font: font, color: color, frame: frame)
            case let .prose(text, font, lines, selection, layoutWidth):
                if selection || BellDrawing.hasLinks(text) {
                    view = BellProseView(text: text, frame: frame, lines: lines, allowsSelection: selection, layoutWidth: layoutWidth)
                } else {
                    let label = BellProseLabel(text: text, font: font, measuredFrame: frame, layoutWidth: layoutWidth, lines: lines)
                    // The attributed text resets the label's line break mode.
                    if lines > 0 { label.lineBreakMode = .byTruncatingTail }
                    view = label
                }
            case let .symbol(name, font, ink, label):
                let icon = BellDrawing.symbol(name, font: font, color: ink, frame: frame)
                if name == "sparkle" {
                    let circle = UIView(frame: frame)
                    circle.backgroundColor = Ink.paper
                    circle.layer.cornerRadius = 14
                    circle.isUserInteractionEnabled = false
                    surface.content.addSubview(circle)
                    let side = BellDrawing.snap(font.pointSize * 23 / 24)
                    icon.contentMode = .scaleAspectFit
                    icon.frame = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                }
                if let label {
                    let marker = UIView(frame: icon.frame)
                    icon.frame = marker.bounds
                    marker.addSubview(icon)
                    marker.accessibilityLabel = label
                    marker.accessibilityTraits = .image
                    marker.isAccessibilityElement = true
                    view = marker
                } else { view = icon }
            case let .face(image):
                let face = UIImageView(image: image)
                face.frame = frame
                view = face
            case .dot:
                let dot = UIView(frame: frame)
                dot.backgroundColor = Ink.info
                dot.layer.cornerRadius = 2.5
                dot.isAccessibilityElement = true
                dot.accessibilityLabel = String(localized: .Notices.noticesIsUnread)
                view = dot
            case .divider:
                view = UIView(frame: frame)
                view.backgroundColor = .separator
            case let .attachment(attachment, presentation):
                let font = UIFont.systemFont(ofSize: 12, weight: .medium)
                let control = BellDrawing.button(presentation.title, font: font, color: presentation.target == nil ? Ink.inkSoft : Ink.info,
                    frame: frame, symbol: presentation.symbol, action: { attachments?.open(attachment) })
                control.titleEdgeInsets.left = 6
                control.layer.cornerRadius = frame.height / 2
                control.backgroundColor = Ink.info.withAlphaComponent(0.06)
                PaperBorder(width: 0.75, color: Ink.info.withAlphaComponent(0.2)).apply(to: control.layer, traits: surface.traitCollection)
                control.accessibilityLabel = presentation.accessibilityTitle
                if presentation.target == nil { control.isUserInteractionEnabled = false; control.accessibilityTraits = .staticText }
                view = control
            case .dismiss:
                let button = PaperButton(String(localized: .Notices.noticesDismiss), action: dismiss)
                button.frame = frame
                button.isEnabled = !disabled
                view = button
            case .mute:
                let button = PaperButton(String(localized: .Notices.noticesMuteLike), symbol: "bell.slash", action: mute)
                button.frame = frame
                button.isEnabled = !disabled
                view = button
            }
            if view.isAccessibilityElement, let open {
                view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: String(localized: .Notices.noticeOpen)) { _ in open(); return true }]
            }
            surface.content.addSubview(view)
        }
        return surface
    }
}

private final class NoticeTapRecognizer: UITapGestureRecognizer {
    private let perform: () -> Void
    init(_ perform: @escaping () -> Void) {
        self.perform = perform
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        addTarget(self, action: #selector(tapped))
    }
    @objc private func tapped() {
        guard let view, let hit = view.hitTest(location(in: view), with: nil) else { return }
        var current: UIView? = hit
        while let subview = current, subview !== view {
            if let prose = subview as? BellProseView, prose.link(at: location(in: prose)) { return }
            if subview is UIControl { return }
            current = subview.superview
        }
        perform()
    }
}
