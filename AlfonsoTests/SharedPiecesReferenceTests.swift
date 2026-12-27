import AvatarKit
import Testing
import UIKit
@testable import Alfonso

// The shared pieces were captured in a 402 × 874 window on the phone idiom.
// Shrinking an iPad window doesn't give it phone metrics; each screen's own
// reference suite covers the pieces it uses on iPad.
@MainActor @Suite(.serialized, .enabled { await MainActor.run { UIDevice.current.userInterfaceIdiom == .phone } })
struct SharedPiecesReferenceTests {
    static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/uikit-port/shared", isDirectory: true)
    static let artifacts = UIKitComparison.ReviewArtifacts(area: "shared").folder
    static let replay = ProcessInfo.processInfo.environment["ALFONSO_WRITE_SHARED_REPLAY"] == "1"
    static let prose = "**Ready** to review the draft."
    static let mention = "Ask @ALF to review the draft."
    static let confirmationMessage = "The saved draft will be removed from this list."

    static var avatar: ResolvedAgentAvatar {
        ResolvedAgentAvatar(agentId: "ALF", fingerprint: "shared-reference-alf",
            genome: String(repeating: "9874ac90a64ce488cbf0ac1a21a3ce95", count: 64), type: classicAvatarType, version: 2)
    }

    enum Sample: String, CaseIterable {
        case pageBar, cards, buttons, countPills, chips, sectionHeader, emptyState, avatar, markdown
        case mentionProse, mentionBox, sheetBar, confirmation, secretField
        var scales: Bool { [.buttons, .chips, .emptyState, .sheetBar, .confirmation, .secretField].contains(self) }
    }

    @Test func piecesMatchReferences() async throws {
        let fleet = try await MentionRenderTests.fleet()
        let target = fleet.target("ALF", detail: "Studio")
        let mentions = MentionDisplaySnapshot(items: [.init(target: target, agentID: "alf")])
        for style in [UIUserInterfaceStyle.light, .dark] {
            for sample in Sample.allCases {
                for category in sample.scales ? [UIContentSizeCategory.large, .accessibilityExtraLarge] : [.large] {
                    let name = Self.name(sample.rawValue, style, category)
                    try await Self.inWindow(style, category: category) { window in
                        let host = NativePieceController(sample: sample, mentions: mentions)
                        window.rootViewController = host
                        window.makeKeyAndVisible()
                        // Let the gallery finish laying out its controls.
                        try await Self.settle(window)
                        try Self.check(window, name: name)
                        try Self.checkHitTargets(in: host.view, window: window, sample: sample)
                    }
                }
            }
        }
    }

    @Test func extractionDoesNotChangeDockOrChat() async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            try await Self.inWindow(style) { window in
                let pages = HomeFixturePages()
                let home = HomeShellFixtureHost().makeContainer(provider: pages)
                window.rootViewController = home
                window.makeKeyAndVisible()
                window.layoutIfNeeded()
                let phone = try #require(home.shell as? HomeViewController)
                let board = try #require(phone.children.compactMap { $0 as? AgentBoardPageController }.first)
                // Hold the dark board's reply until its first read reaches the fixture.
                let delayedRead = try style == .dark ? Self.holdBoardRead(on: board) : nil
                defer { delayedRead?.release() }
                if let delayedRead {
                    try #require(await WatchTestSupport.eventually { await delayedRead.didStart })
                    try #require(board.source.board?.board == nil)
                    delayedRead.release()
                }
                // A reply alone isn't enough: the board still has to prepare and apply its rows.
                try #require(await WatchTestSupport.eventually {
                    board.preparationSettled && board.rowIDs.contains(.lane("ln_layout"))
                        && board.rowIDs.contains(.lane("ln_notes"))
                })
                try #require(await WatchTestSupport.stands(window))
                try Self.check(window, name: Self.name("dock", style))
                // The dock preloads neighbouring pages into its own parent.
                // Use a separate provider so the chat can be its own root.
                let chatPages = HomeFixturePages()
                chatPages.prepare(items: [DockItem(agentID: "agent-0", displayName: "Alfonso 0",
                    avatar: pages.attention.faces["agent-0"], waitingCount: 0, isBlocking: false)])
                let chat = try #require(chatPages.chatController(for: "agent-0") as? AlfonChatViewController)
                window.rootViewController = chat
                chat.loadViewIfNeeded()
                // The chat's rows are worked out off the main thread; wait for
                // them to be drawn, not only read.
                try #require(await ChatScreenSupport.eventually {
                    window.layoutIfNeeded()
                    return chat.collectionController.drawnEntriesForTesting.contains { $0.replyTurn != nil }
                        && chat.list.drawing.look == chat.look.number
                })
                try #require(await WatchTestSupport.stands(window))
                try Self.check(window, name: Self.name("chat", style))
            }
        }
    }

    private static func holdBoardRead(on page: AgentBoardPageController) throws -> HeldBoardRead {
        let source = page.source
        let board = try #require(source.board)
        let held = HeldBoardRead(client: board.client)
        source.update(row: source.row, needsYou: source.needsYou, creature: source.creature, client: held)
        return held
    }

    static func inWindow(_ style: UIUserInterfaceStyle, category: UIContentSizeCategory = .large,
                         body: (UIWindow) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.traitOverrides.preferredContentSizeCategory = category
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKey()
        }
        try await body(window)
    }

    static func settle(_ window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(120))
        try layout(window)
    }

    private static func layout(_ window: UIWindow) throws {
        window.layoutIfNeeded()
        try #require(window.isKeyWindow)
    }

    static func name(_ stem: String, _ style: UIUserInterfaceStyle, _ category: UIContentSizeCategory = .large) -> String {
        "\(stem)-\(style == .light ? "light" : "dark")\(category == .large ? "" : "-ax-xl")"
    }

    static func check(_ window: UIWindow, name: String) throws {
        let capture = try UIKitComparison.capture(window)
        let before = artifacts.appendingPathComponent("before")
        let review = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("diff"), referencePNGFolder: before)
        let differences = try UIKitComparison.compare(window, referenceIn: folder, named: name, review: review, capture: capture)
        if replay || !differences.isEmpty {
            let after = UIKitComparison.ReviewArtifacts(folder: artifacts.appendingPathComponent("after"))
            try after.writeReferencePNG(capture.png, named: name)
            try capture.writeAccessibility(to: after.folder, named: name)
        }
        #expect(differences.isEmpty, "\(name): \(differences.joined(separator: "; "))")
    }

    private static func checkHitTargets(in root: UIView, window: UIWindow, sample: Sample) throws {
        var controls: [UIControl] = []
        func visit(_ view: UIView) {
            guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { return }
            if let control = view as? UIControl, control.isAccessibilityElement, control.isEnabled {
                controls.append(control)
                return
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        let count: Int = switch sample {
        case .pageBar, .chips, .sheetBar, .confirmation: 2
        case .buttons: 4
        case .secretField: 1
        default: 0
        }
        #expect(controls.count == count)
        for control in controls {
            let centre = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: window)
            let hit = window.hitTest(centre, with: nil)
            #expect(hit === control || hit?.isDescendant(of: control) == true,
                    "\(sample.rawValue): \(control.accessibilityLabel ?? "field") did not receive a tap at \(centre)")
        }
        if sample == .mentionBox {
            let textBox = try #require(root.subviews.compactMap { $0 as? MentionTextBoxView }.first)
            let editor = textBox.editor
            let centre = editor.convert(CGPoint(x: editor.bounds.midX, y: editor.bounds.midY), to: window)
            let hit = window.hitTest(centre, with: nil)
            #expect(hit === editor || hit?.isDescendant(of: editor) == true)
        }
    }
}

private actor HeldBoardRead: ManagementClient {
    private let client: any ManagementClient
    private let gate = AsyncStream<Void>.makeStream()
    private(set) var didStart = false

    init(client: any ManagementClient) { self.client = client }

    func isOperationAvailable(_ method: String) async -> Bool {
        await client.isOperationAvailable(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.boardState.rawValue {
            didStart = true
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        }
        return try await client.call(method: method, params: params)
    }

    nonisolated func release() { gate.continuation.finish() }
}

@MainActor
private final class NativePieceController: UIViewController {
    typealias Sample = SharedPiecesReferenceTests.Sample
    private let sample: Sample
    private let mentions: MentionDisplaySnapshot
    private var place: ((CGRect, UIContentSizeCategory) -> Void)?

    init(sample: Sample, mentions: MentionDisplaySnapshot) {
        self.sample = sample
        self.mentions = mentions
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in controller.view.setNeedsLayout() }
        switch sample {
        case .pageBar:
            let bar = PaperPageTopBar(title: "Reference page", trailing: .init(title: "Edit", perform: {}), onBack: {})
            view.addSubview(bar)
            place = { area, category in
                bar.paperExtensionAbove = area.minY
                bar.frame = area.withHeight(PaperPageTopBar.height(category: category))
            }
        case .cards:
            let insets = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
            let labels = [PaperText.label("Warm card"), PaperText.label("Paper card")]
            let cards = zip(labels, [PaperSurface.Style.warm(), .paper]).map { label, style in
                let container = UIView()
                container.addSubview(label)
                let card = PaperSurface(style: style, content: container, insets: insets)
                view.addSubview(card)
                return card
            }
            place = { area, category in
                var y = area.minY
                for (label, card) in zip(labels, cards) {
                    label.font = PaperText.font(16)
                    let height = PaperSurface.height(width: area.width, category: category, insets: insets) { width, _ in
                        PaperText.size(label.text ?? "", font: label.font, width: width).height
                    }
                    card.frame = CGRect(x: area.minX, y: y, width: area.width, height: height)
                    label.frame = CGRect(origin: .zero, size: PaperText.size(label.text ?? "", font: label.font, width: area.width - insets.left - insets.right))
                    y += height + 16
                }
            }
        case .buttons:
            let buttons = [PaperButton("Continue", style: .init(kind: .primary)) {}, PaperButton("Later") {},
                           PaperButton("Remove", style: .init(kind: .danger)) {}]
            let hold = PaperHoldButton("Hold to reset now", symbol: "arrow.counterclockwise",
                accessibilityLabel: "Reset this Codex account's usage limit now",
                hint: "Hold for a second and a half. Uses one saved reset, and can't be undone.", action: {})
            buttons.forEach(view.addSubview)
            view.addSubview(hold)
            place = { area, category in
                var y = area.minY
                for button in buttons {
                    let height = button.measuredSize(width: area.width, category: category).height
                    button.frame = CGRect(x: area.minX, y: y, width: area.width, height: height)
                    y += height + 10
                }
                hold.frame = CGRect(x: area.minX, y: y, width: area.width, height: PaperHoldButton.height(width: area.width, category: category))
            }
        case .countPills:
            let pills = [PaperCountPill(count: 2, kind: .mentions), PaperCountPill(count: 105, kind: .unread)]
            pills.forEach(view.addSubview)
            place = { area, _ in
                var x = area.minX
                for pill in pills {
                    pill.frame = CGRect(origin: CGPoint(x: x, y: area.minY), size: pill.intrinsicContentSize)
                    x = pill.frame.maxX + 6
                }
            }
        case .chips:
            let titles = ["Once", "Always"]
            let group = PaperChipGroup(label: "Scope", chips: titles.enumerated().map { index, title in
                PaperChip(title, selected: index == 0) {}
            })
            view.addSubview(group)
            place = { area, category in group.frame = area.withHeight(PaperChipGroup.height(titles: titles, width: area.width, category: category)) }
        case .sectionHeader:
            let header = PaperSectionHeader("AGENTS")
            view.addSubview(header)
            place = { area, category in header.frame = CGRect(origin: area.origin,
                size: PaperSectionHeader.size(for: "AGENTS", width: area.width, category: category)) }
        case .emptyState:
            let empty = PaperEmptyState(message: "No agents to share with yet.")
            fit(empty)
        case .avatar:
            let avatar = AgentAvatarImageView()
            view.addSubview(avatar)
            place = { [weak self] area, _ in
                let size = CGSize(width: 64, height: 64)
                avatar.configure(avatar: SharedPiecesReferenceTests.avatar, size: size,
                    scale: self?.traitCollection.displayScale ?? 3, mood: .neutral, renderer: .shared)
                avatar.frame = CGRect(origin: area.origin, size: size)
            }
        case .markdown:
            fit(MarkdownProseView(markdown: SharedPiecesReferenceTests.prose, mentions: mentions))
        case .mentionProse:
            fit(MentionProseView(text: SharedPiecesReferenceTests.mention, mentions: mentions))
        case .mentionBox:
            fit(MentionTextBoxView(placeholder: "Add a note"))
        case .sheetBar:
            fit(PaperSheetBarView(title: "Add a secret", leading: .init(title: "Back", symbol: "chevron.left", perform: {}),
                                  trailing: .init(title: "Save", style: .init(kind: .primary), perform: {})))
        case .confirmation:
            let prompt = PaperConfirmationContent.Prompt(title: "Remove this draft?",
                message: SharedPiecesReferenceTests.confirmationMessage, confirmTitle: "Remove")
            let confirmation = PaperConfirmationContent(prompt, onConfirm: {}, onCancel: {})
            view.addSubview(confirmation)
            place = { area, category in confirmation.frame = area.withHeight(PaperConfirmationContent.height(for: prompt,
                width: area.width, category: category)) }
        case .secretField:
            let secret = PaperSecretField(placeholder: "Secret value")
            view.addSubview(secret)
            place = { area, category in secret.frame = area.withHeight(PaperSecretField.height(category: category)) }
        }
    }

    private func fit(_ piece: UIView) {
        view.addSubview(piece)
        place = { area, _ in piece.frame = area.withHeight(piece.sizeThatFits(area.size).height) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let area = view.safeAreaLayoutGuide.layoutFrame
        let margins: CGFloat = [.pageBar, .sheetBar, .confirmation].contains(sample) ? 0 : 16
        place?(area.insetBy(dx: margins, dy: 0), traitCollection.preferredContentSizeCategory)
    }
}

private extension CGRect {
    func withHeight(_ height: CGFloat) -> CGRect { CGRect(origin: origin, size: CGSize(width: width, height: height)) }
}
