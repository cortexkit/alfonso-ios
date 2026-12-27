import UIKit

@MainActor
final class RecoveryWordsPage: SettingsMenuSurfacePage {
    private let shortKeyID: String
    private let notifications: NotificationCenter
    private let cover = UIView()
    private var words: [String]
    private var sceneActive = false
    private var visible = false
    private var captured = false
    private var tookScreenshot = false

    init(words: [String], keyID: Data, notifications: NotificationCenter = .default) {
        precondition(words.count == 24)
        self.words = words
        self.shortKeyID = RecoveryPageLayout.shortKeyID(keyID)
        self.notifications = notifications
        super.init(title: "")
        close = { [weak self] in self?.finish() }
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 20 }
    override var bottomPadding: CGFloat { 28 }

    override func viewDidLoad() {
        super.viewDidLoad()
        cover.backgroundColor = PaperPalette.paper
        cover.isOpaque = true
        cover.accessibilityElementsHidden = true
        view.addSubview(cover)
        updateCover()
        notifications.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        notifications.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        notifications.addObserver(self, selector: #selector(screenshotTaken), name: UIApplication.userDidTakeScreenshotNotification, object: nil)
        view.registerForTraitChanges([UITraitSceneCaptureState.self]) { [weak self] (_: UIView, _) in
            self?.updateCaptureState()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        cover.frame = view.bounds
    }

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        updateCaptureState()
        sceneActive = view.window?.windowScene?.activationState == .foregroundActive
        visible = true
        updateCover()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        updateCover()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        discardWords()
    }

    @objc private func sceneDidActivate(_ note: Notification) {
        guard let scene = view.window?.windowScene, note.object as? UIScene === scene else { return }
        updateCaptureState()
        sceneActive = true
        updateCover()
    }

    @objc private func sceneWillDeactivate(_ note: Notification) {
        guard let scene = view.window?.windowScene, note.object as? UIScene === scene else { return }
        sceneActive = false
        updateCover()
    }

    @objc private func screenshotTaken() {
        guard visible, sceneActive, !captured, !words.isEmpty, !tookScreenshot else { return }
        tookScreenshot = true
        refresh()
    }

    private func updateCaptureState() {
        let captured = view.traitCollection.sceneCaptureState == .active
        guard self.captured != captured else { return }
        self.captured = captured
        refresh()
    }

    private func updateCover() {
        // Cover the snapshot and hide the accessibility tree before the scene resigns active.
        let covered = !visible || !sceneActive || words.isEmpty
        cover.isHidden = !covered
        scroll.accessibilityElementsHidden = covered
    }

    private func discardWords() {
        words.removeAll()
        updateCover()
        // Replacing the rows releases the labels and the closures that build them.
        refresh()
    }

    private func finish() {
        discardWords()
        navigationController?.popViewController(animated: true)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        guard !words.isEmpty else { return [] }
        let titleFont = PaperText.font(.largeTitle, category: category, weight: .semibold, design: .rounded)
        let bylineFont = PaperText.font(.subheadline, category: category)
        var rows: [MenuBox] = [
            .text(String(localized: .VaultRecovery.yourRecoveryWords), titleFont, PaperPalette.ink, width: width, header: true),
            SettingsRows.text(String(localized: .VaultRecovery.recoveryKey(key: shortKeyID)), font: bylineFont, color: PaperPalette.inkSoft, width: width).inset(top: 6),
        ]
        if tookScreenshot {
            rows.append(RecoveryPageLayout.note(String(localized: .VaultRecovery.screenshotWarning),
                symbol: "exclamationmark.triangle.fill", width: width, category: category,
                style: .warm(radius: 18, fill: PaperPalette.amberWash,
                             border: PaperBorder(width: 0.75, color: PaperPalette.amberLine))).inset(top: 16))
        }
        if captured {
            rows.append(RecoveryPageLayout.note(String(localized: .VaultRecovery.wordsHidden), symbol: "lock.fill",
                width: width, category: category, style: SettingsRows.cardStyle).inset(top: 18))
        } else {
            rows.append(wordGrid(width: width, category: category).inset(top: 18))
            rows.append(instructions(width: width, font: PaperText.font(.body, category: category)).inset(top: 16))
        }
        rows.append(RecoveryPageLayout.note(String(localized: .VaultRecovery.wordsWarning),
            symbol: "exclamationmark.triangle", width: width, category: category).inset(top: 12))
        rows.append(RecoveryPageLayout.button(String(localized: .VaultRecovery.doneCommand), width: width, category: category) { [weak self] in
            self?.finish()
        }.inset(top: 16))
        return rows
    }

    private func wordGrid(width: CGFloat, category: UIContentSizeCategory) -> MenuBox {
        let inner = width - 32
        let gap: CGFloat = 18
        let half = (inner - gap) / 2
        let font = PaperText.font(.body, category: category, weight: .medium)
        let digits = UIFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
        let numberWidth = ceil(("24" as NSString).size(withAttributes: [.font: digits]).width) + 2
        let longestWord = words.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let twoColumnsFit = !category.isAccessibilityCategory && numberWidth + 9 + ceil(longestWord) <= half

        func column(_ indices: Range<Int>, width: CGFloat) -> MenuBox {
            let rows = indices.map { index in
                let number = String(index + 1)
                let word = words[index]
                let label = MenuBox.text(word, font, PaperPalette.ink, width: width - numberWidth - 9)
                let ordinal = MenuBox.text(number, digits, PaperPalette.inkSoft, width: numberWidth)
                return MenuBox.positioned([
                    (ordinal, CGPoint(x: numberWidth - ordinal.size.width, y: 0)),
                    (label, CGPoint(x: numberWidth + 9, y: 0)),
                ], width: width, height: max(label.size.height, ordinal.size.height)).combined("\(number), \(word)")
            }
            return .column(rows, gap: 4, width: width)
        }

        let grid: MenuBox
        if twoColumnsFit {
            let left = column(0..<12, width: half)
            let right = column(12..<24, width: half)
            grid = .positioned([(left, .zero), (right, CGPoint(x: half + gap, y: 0))],
                               width: inner, height: max(left.size.height, right.size.height))
        } else {
            grid = column(0..<24, width: inner)
        }
        return grid.inset(x: 16, top: 14, bottom: 14, width: width).card(SettingsRows.cardStyle)
    }

    /// The words open only the recovery key. Restoring the vault on a new
    /// computer also needs its backup, and the desktop can't restore yet, so
    /// the page names what is needed rather than a place to type them.
    private func instructions(width: CGFloat, font: UIFont) -> MenuBox {
        .text(String(localized: .VaultRecovery.wordsUse), font, PaperPalette.ink,
              width: width)
    }
}
