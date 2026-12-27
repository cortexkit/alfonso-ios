import UIKit

/// Asks before a computer installs a program that a sign-in or a chat needs, and shows how the installation
/// goes. Closing it ends nothing: opened again, on this phone or another device, it shows the same state.
@MainActor
final class ProgramInstallSheet: MenuScrollPage {
    private let program: HarnessProgram
    private let programs: ComputerPrograms
    private let computer: String
    private let watch: ProgramWatch
    private let openURL: @MainActor (URL) -> Void
    private var measuredHeight: CGFloat = 340
    private(set) var page: ProgramPage?
    /// Runs once the sheet is gone.
    var onClosed: (@MainActor () -> Void)?

    /// `computer` is the name the person knows the computer by, which every page says.
    init(_ program: HarnessProgram, of programs: ComputerPrograms, on computer: String,
         openURL: @escaping @MainActor (URL) -> Void = { UIApplication.shared.open($0) }) {
        self.program = program
        self.programs = programs
        self.computer = computer
        self.openURL = openURL
        watch = ProgramWatch(programs, program)
        super.init()
        PaperSheetStyle.apply(to: self, detents: [PaperSheetStyle.fittedDetent { [weak self] in self?.measuredHeight ?? 340 }])
        // A form in a regular width, where a sheet's own height doesn't count.
        modalPresentationStyle = .formSheet
        preferredContentSize = CGSize(width: Self.confirmationForm.width, height: measuredHeight)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 22 }
    override var topPadding: CGFloat { 30 }
    override var bottomPadding: CGFloat { 16 }
    override var scrollsUnderBottomSafeArea: Bool { false }

    /// Opens the sheet over `presenter`, unless something stands over it already.
    @discardableResult
    static func present(_ program: HarnessProgram, of programs: ComputerPrograms, on computer: String,
                        from presenter: UIViewController) -> ProgramInstallSheet? {
        guard presenter.presentedViewController == nil else { return nil }
        let sheet = ProgramInstallSheet(program, of: programs, on: computer)
        presenter.present(sheet, animated: true)
        return sheet
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.alwaysBounceVertical = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        watch.start(in: view.window?.windowScene)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        watch.stop()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isBeingDismissed else { return }
        programs.forgetTrouble(program)
        let closed = onClosed
        onClosed = nil
        closed?()
    }

    override func refresh() {
        super.refresh()
        let height = scroll.contentSize.height
        guard height > 0, abs(height - measuredHeight) > 0.5 else { return }
        measuredHeight = height
        preferredContentSize.height = height
        sheetPresentationController?.invalidateDetents()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let page = ProgramPage(program, on: computer, .init(
            row: programs.rows[program], isSending: programs.isSending(program), trouble: programs.troubles[program],
            offersInstalling: programs.offersInstalling, isUnanswered: programs.isUnanswered, isChecked: watch.isChecked))
        turned(to: page)
        let body = PaperText.font(.subheadline, category: category)
        var boxes = [MenuBox.text(page.title, PaperSheetStyle.titleFont(category), PaperPalette.ink, width: width, header: true)]
        if page.kind == .waits {
            boxes.append(MenuBox.spinner(category: category).inset(top: 20, width: width, centered: true))
        }
        if page.kind == .runs {
            boxes.append(ProgramProgressView.box(program, of: programs, on: computer, width: width, category: category).inset(top: 18))
        }
        for (index, paragraph) in page.paragraphs.enumerated() {
            let box = if let terms = page.terms, index == page.paragraphs.count - 1 {
                LinkedParagraph.box(paragraph, terms: terms, font: body, width: width, openURL: openURL)
            } else {
                MenuBox.text(paragraph, body, PaperPalette.inkSoft, width: width)
            }
            boxes.append(box.inset(top: 12))
        }
        if let served = page.served {
            boxes.append(MenuBox.text(served, PaperText.font(.footnote, category: category), PaperPalette.inkFaint, width: width)
                .inset(top: 10))
        }
        if let notice = page.notice {
            boxes.append(MenuBox.text(notice, PaperText.font(.subheadline, category: category, weight: .semibold),
                                      PaperPalette.warning, width: width).inset(top: 14))
        }
        for (index, button) in page.buttons.enumerated() {
            let style = PaperButton.Style(kind: button.isMain ? .primary : .quiet)
            let height = max(44, PaperButton.height(for: button.title, width: width, category: category, style: style))
            let box = MenuBox(size: CGSize(width: width, height: height)) { [weak self] in
                PaperButton(button.title, style: style) { self?.perform(button.action) }
            }
            boxes.append(box.inset(top: index == 0 ? 22 : 10))
        }
        return boxes
    }

    func perform(_ action: ProgramPage.Action) {
        switch action {
        case .install: programs.install(program)
        case .close: dismiss(animated: true)
        case .readAgain: watch.start(in: view.window?.windowScene)
        }
    }

    /// Another page takes the place of this one, so VoiceOver starts at its title. The progress on a page
    /// changes without this.
    private func turned(to page: ProgramPage) {
        let previous = self.page
        self.page = page
        guard let previous, previous.kind != page.kind || previous.title != page.title, viewIfLoaded?.window != nil else { return }
        Task { @MainActor in UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }
}

/// Shows how much of `program` has arrived, now and after each change, as long as `view` lives. A view that
/// counts up this way changes in place, so the page around it isn't drawn again, and a finger or VoiceOver on
/// that page isn't interrupted.
@MainActor
private func follow<View: UIView>(_ program: HarnessProgram, of programs: ComputerPrograms, in view: View,
                                  _ show: @escaping @MainActor (View, UInt64?) -> Void) {
    show(view, programs.receivedBytesUnobserved[program])
    // Not while the page that makes the view is being drawn: what is observed then counts for the page too.
    Task { @MainActor [weak view] in if let view { observe(program, of: programs, in: view, show) } }
}

@MainActor
private func observe<View: UIView>(_ program: HarnessProgram, of programs: ComputerPrograms, in view: View,
                                   _ show: @escaping @MainActor (View, UInt64?) -> Void) {
    withObservationTracking { show(view, programs.receivedBytes[program]) } onChange: { [weak view] in
        Task { @MainActor in if let view { observe(program, of: programs, in: view, show) } }
    }
}

/// A bar and "84 of 231 MB". To VoiceOver it's one element that says how far the installation is when it's
/// asked, and stays silent while the number changes.
@MainActor
final class ProgramProgressView: UIView {
    private static let barHeight: CGFloat = 6
    private static let gap: CGFloat = 10
    private let track = UIView()
    private let fill = UIView()
    private let words: UILabel
    private(set) var share: Double = 0

    static func box(_ program: HarnessProgram, of programs: ComputerPrograms, on computer: String, width: CGFloat,
                    category: UIContentSizeCategory) -> MenuBox {
        let font = PaperText.font(.subheadline, category: category)
        let total = programs.rows[program]?.totalBytes
        // Room for the longest words it can come to, because the page isn't laid out again for them.
        let longest = [ProgramWords.waiting(for: computer), ProgramWords.starting, ProgramWords.checking,
                       ProgramWords.progress(received: total.map { max($0, 1) - 1 }, total: total).words]
            .map { PaperText.size($0, font: font, width: width).height }.max() ?? font.lineHeight
        return MenuBox(size: CGSize(width: width, height: barHeight + gap + ceil(longest))) {
            ProgramProgressView(program, of: programs, on: computer, font: font)
        }
    }

    init(_ program: HarnessProgram, of programs: ComputerPrograms, on computer: String, font: UIFont) {
        words = PaperText.label("", color: PaperPalette.inkSoft)
        super.init(frame: .zero)
        track.backgroundColor = PaperPalette.hairline
        fill.backgroundColor = PaperPalette.ink
        for bar in [track, fill] { bar.layer.cornerRadius = Self.barHeight / 2 }
        track.clipsToBounds = true
        words.font = font
        words.numberOfLines = 0
        words.isAccessibilityElement = false
        addSubview(track)
        track.addSubview(fill)
        addSubview(words)
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
        accessibilityLabel = ProgramWords.installs(program, on: computer, setsUp: programs.setsUp(program))
        follow(program, of: programs, in: self) { view, received in
            guard let row = programs.rows[program], row.state == .installing else {
                view.show(ProgramWords.waiting(for: computer), share: 0)
                return
            }
            let progress = ProgramWords.progress(received: received, total: row.totalBytes)
            view.show(progress.words, share: progress.share ?? 0)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func show(_ text: String, share: Double) {
        guard words.text != text || self.share != share else { return }
        words.text = text
        accessibilityValue = text
        self.share = share
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.barHeight)
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * min(1, max(0, share)), height: Self.barHeight)
        let top = Self.barHeight + Self.gap
        words.frame = CGRect(x: 0, y: top, width: bounds.width,
                             height: words.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height)
        if effectiveUserInterfaceLayoutDirection == .rightToLeft { fill.frame.origin.x = bounds.width - fill.frame.width }
    }
}

/// The words of a line that follow a running installation in place.
@MainActor
final class ProgramInstallingLabel: UILabel {
    let program: HarnessProgram

    static func box(_ program: HarnessProgram, of programs: ComputerPrograms, on computer: String?, font: UIFont, width: CGFloat,
                    made: @escaping @MainActor (ProgramInstallingLabel) -> Void) -> MenuBox {
        let total = programs.rows[program]?.totalBytes
        let longest = [nil, total.map { max($0, 1) - 1 }, total].map { received in
            let words = ProgramLine.installing(program, on: computer, received: received, total: total, setsUp: programs.setsUp(program))
            return PaperText.size(words, font: font, width: width).height
        }.max() ?? font.lineHeight
        return MenuBox(size: CGSize(width: width, height: ceil(longest))) {
            let label = ProgramInstallingLabel(program, of: programs, on: computer, font: font)
            made(label)
            return label
        }
    }

    private init(_ program: HarnessProgram, of programs: ComputerPrograms, on computer: String?, font: UIFont) {
        self.program = program
        super.init(frame: .zero)
        self.font = font
        textColor = PaperPalette.inkSoft
        numberOfLines = 0
        isAccessibilityElement = true
        accessibilityTraits = [.staticText, .updatesFrequently]
        follow(program, of: programs, in: self) { label, received in
            let words = ProgramLine.installing(program, on: computer, received: received, total: programs.rows[program]?.totalBytes,
                                               setsUp: programs.setsUp(program))
            if label.text != words { label.text = words }
        }
    }

    required init?(coder: NSCoder) { nil }

    /// Whether any of it can be seen inside `area`, a view it stands in.
    func isSeen(in area: UIView) -> Bool {
        guard window != nil, isDescendant(of: area) else { return false }
        return convert(bounds, to: area).intersects(area.bounds)
    }
}

/// A paragraph that ends "Anthropic’s terms apply.", with the terms as a link that leaves the app.
private final class LinkedParagraph: UITextView, UITextViewDelegate {
    private var openURL: (@MainActor (URL) -> Void)?

    static func box(_ text: String, terms: ProgramWords.Terms, font: UIFont, width: CGFloat,
                    openURL: @escaping @MainActor (URL) -> Void) -> MenuBox {
        let height = make(text, terms, font, openURL).sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return MenuBox(size: CGSize(width: width, height: ceil(height))) { make(text, terms, font, openURL) }
    }

    private static func make(_ text: String, _ terms: ProgramWords.Terms, _ font: UIFont,
                             _ openURL: @escaping @MainActor (URL) -> Void) -> LinkedParagraph {
        let view = LinkedParagraph(usingTextLayoutManager: true)
        view.openURL = openURL
        view.delegate = view
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.isEditable = false
        view.textDragInteraction?.isEnabled = false
        view.linkTextAttributes = [.foregroundColor: PaperPalette.inkSoft, .underlineStyle: NSUnderlineStyle.single.rawValue]
        let words = NSMutableAttributedString(string: "\(text) \(terms.sentence)",
                                              attributes: [.font: font, .foregroundColor: PaperPalette.inkSoft])
        let sentence = NSRange(location: words.length - terms.sentence.utf16.count, length: terms.sentence.utf16.count)
        let name = (words.string as NSString).range(of: terms.name, options: .backwards, range: sentence)
        // A translation may bend the words inside its sentence. The whole sentence is the link then.
        words.addAttribute(.link, value: terms.url, range: name.location == NSNotFound ? sentence : name)
        view.attributedText = words
        view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: terms.name) { _ in
            openURL(terms.url)
            return true
        }]
        return view
    }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content else { return defaultAction }
        return UIAction { [openURL] _ in openURL?(url) }
    }
}
