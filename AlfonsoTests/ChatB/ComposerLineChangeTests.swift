import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A chat long enough to scroll, so the conversation is on screen and its
/// clearance under the bar is live.
private func scrollingChat() -> ChatListComputer {
    ChatListComputer((1...30).map { number in
        let text = "Transcript row \(number), long enough to wrap onto a second line on a phone."
        return number.isMultiple(of: 3) ? .person(text, message: number) : .passage(text, message: number)
    } + [.chat(isWorking: false)])
}

private actor AcceptingSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome { .delivered }
}

/// Runs a closure right after every Core Animation commit on the main run
/// loop: once per frame the app hands to the screen, with the geometry that
/// frame shows. Core Animation commits at order 2,000,000 before the run loop
/// sleeps and when it exits; this observer is ordered just after it.
@MainActor
private final class CommitProbe {
    private var observer: CFRunLoopObserver?

    init(_ sample: @escaping @MainActor () -> Void) {
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_001) { _, _ in
            MainActor.assumeIsolated { sample() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    func stop() {
        guard let observer else { return }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = nil
    }
}

/// Where a view's model layer puts it in its window, which spans the screen.
@MainActor
private func screenFrame(of view: UIView) -> CGRect? {
    guard view.window != nil else { return nil }
    return view.convert(view.bounds, to: nil)
}

/// The top of the page's keyboard layout guide, in its window: where the bar
/// must stand, the keyboard's top while one is up and the top of the home
/// indicator's inset while none is.
@MainActor
private func keyboardGuideTop(of page: UIView) -> CGFloat {
    page.convert(page.keyboardLayoutGuide.layoutFrame, to: nil).minY
}

/// Lets the main actor run for a while: the screen's own tasks, its
/// display-link follower and every commit in between.
@MainActor
private func spin(_ seconds: Double) async {
    try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
}

@MainActor
private func descendant<T: UIView>(_ type: T.Type, in root: UIView) -> T? {
    if let match = root as? T { return match }
    for child in root.subviews {
        if let match = descendant(type, in: child) { return match }
    }
    return nil
}

/// The composer's parts, found in the bar standing in the screen's page.
@MainActor
private struct ComposerParts {
    let bar: ScreenComposerContainer
    let field: ComposerTextField
    let capsule: UIView
    let send: UIView

    init?(_ controller: AlfonChatViewController) {
        guard let bar = descendant(ScreenComposerContainer.self, in: controller.view),
              let field = descendant(ComposerTextField.self, in: bar),
              // The field sits in the capsule's content view.
              let capsule = field.superview?.superview,
              let send = Self.view(identified: "message-composer-send", in: bar)
        else { return nil }
        self.bar = bar
        self.field = field
        self.capsule = capsule
        self.send = send
    }

    private static func view(identified identifier: String, in root: UIView) -> UIView? {
        if root.accessibilityIdentifier == identifier { return root }
        for child in root.subviews {
            if let match = view(identified: identifier, in: child) { return match }
        }
        return nil
    }
}

/// Everything that must move together when the draft changes line count, as
/// one committed frame shows it.
private struct LineChangeFrame: CustomStringConvertible {
    var draftLines: Int
    /// Between the capsule's bottom and the top of the page's keyboard layout
    /// guide, where the bar stands.
    var capsuleToKeyboardGap: CGFloat
    /// The capsule's height less what the field's current frame calls for.
    var capsuleHeightError: CGFloat
    /// The text's own laid-out height less the field's frame height.
    var textHeightError: CGFloat
    /// Where the conversation's clear area ends, less the capsule's top.
    var clearanceError: CGFloat
    /// The bar's drawn height less the height its constraint holds.
    var barHeightError: CGFloat

    var description: String {
        "lines \(draftLines): gap \(capsuleToKeyboardGap), capsule \(capsuleHeightError), "
            + "text \(textHeightError), clearance \(clearanceError), bar \(barHeightError)"
    }
}

/// The draft growing and shrinking by a line moves the capsule, the bar's
/// height and the conversation's clearance as ONE change.
///
/// Sampled after every commit rather than after the test's own steps: the
/// defect this guards was a sequence of single frames in which one of the
/// three had moved and the others had not, and a check made only once things
/// settle sees nothing wrong.
///
/// Run with no keyboard up: a unit test can't raise one, and the page's
/// keyboard layout guide follows only the real keyboard. The bar grows upward
/// from the guide wherever the guide stands, so the same schedule holds above
/// a keyboard.
@MainActor
@Suite(.serialized)
struct ComposerLineChangeFrameTests {
    private func open() async throws -> (UIWindow, AlfonChatViewController) {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = AlfonChatViewController(
            agentLabel: "Line change", session: "ses_line_change_\(UUID().uuidString)",
            sender: AcceptingSender(), client: scrollingChat(),
            harness: ConversationHarness.chat, levelWiring: .fixture(),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)),
            copies: ChatListCopies(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)))
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        controller.viewDidAppear(false)
        // The chat is served at once; give it time to be drawn.
        for _ in 0..<40 {
            await spin(0.05)
            if let collection = descendant(TranscriptCollectionView.self, in: controller.view),
               collection.numberOfSections > 0, collection.numberOfItems(inSection: 0) > 0 { break }
        }
        return (window, controller)
    }

    private func frame(
        _ parts: ComposerParts, collection: UICollectionView, page: UIView
    ) -> LineChangeFrame? {
        guard let capsule = screenFrame(of: parts.capsule),
              let transcript = screenFrame(of: collection)
        else { return nil }
        let keyboardTop = keyboardGuideTop(of: page)
        let fieldHeight = parts.field.bounds.height
        let fitted = ceil(parts.field.sizeThatFits(CGSize(
            width: parts.field.bounds.width, height: .greatestFiniteMagnitude)).height)
        let clearTop = transcript.maxY
            - (collection.contentInset.bottom - TranscriptCollectionMetrics.edgePadding)
        return LineChangeFrame(
            draftLines: Int((fitted / ComposerMetrics.lineHeight).rounded()),
            capsuleToKeyboardGap: keyboardTop - capsule.maxY,
            capsuleHeightError: capsule.height
                - (ComposerMetrics.rowHeight(textHeight: fieldHeight, stacked: false)
                    + ComposerMetrics.capsuleVerticalInset * 2),
            textHeightError: min(fitted, ceil(ComposerMetrics.lineHeight * CGFloat(ComposerMetrics.maximumLines))) - fieldHeight,
            clearanceError: clearTop - capsule.minY,
            barHeightError: parts.bar.bounds.height
                - (ComposerPageBarTestsHelpers.heightConstant(of: parts.bar) ?? .nan))
    }

    /// Replaces the draft the way the keyboard does: the text changes, then
    /// the field tells its delegate, in one main-actor turn.
    private func type(
        _ text: String, into parts: ComposerParts, of controller: AlfonChatViewController
    ) async {
        parts.field.text = text
        controller.textViewDidChange(parts.field)
        // Two display frames: long enough for any follow-up pass to land.
        await spin(1.0 / 30)
    }

    /// A line change moves the bar and the conversation's clearance, and
    /// rebuilds nothing in the conversation: every line wrap while typing used
    /// to pay for a whole transcript update.
    @Test func aLineChangeLeavesTheConversationsRowsAlone() async throws {
        let (window, controller) = try await open()
        let parts = try #require(ComposerParts(controller), "the composer was not built")
        defer {
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
        }
        let collection = try #require(descendant(TranscriptCollectionView.self, in: controller.view))
        let transcript = try #require(collection.delegate as? TranscriptCollectionController)
        await spin(0.5)
        try #require(!collection.isHidden && collection.numberOfItems(inSection: 0) > 0,
            "the conversation isn't drawn, so this checks nothing")
        let before = collection.contentInset.bottom
        var updates = 0
        transcript.didUpdateForTesting = { updates += 1 }
        defer { transcript.didUpdateForTesting = nil }
        // The keyboard's order: the text changes, then the field tells its
        // delegate, and the height applies within that call.
        parts.field.text = "one\ntwo\nthree"
        controller.textViewDidChange(parts.field)
        #expect(updates == 0, "a line change updated the conversation \(updates) times")
        #expect(collection.contentInset.bottom > before, "the clearance didn't follow the taller bar")
    }

    @Test func aKeyboardGuideStepOnlyUpdatesTranscriptClearance() async throws {
        let (window, controller) = try await open()
        defer {
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
        }
        let list = try #require(controller.collectionView)
        let transcript = try #require(controller.collectionController)
        try #require(await ChatScreenSupport.eventually {
            window.layoutIfNeeded()
            return list.allowsOlderLoading && !list.isHidden && controller.list.hasAnswered
        })
        window.layoutIfNeeded()
        let before = list.contentInset.bottom
        let beforeGuide = ComposerPagePlacement.bottomInset(of: controller.view)
        var transcriptUpdates = 0
        transcript.didUpdateForTesting = { transcriptUpdates += 1 }
        defer { transcript.didUpdateForTesting = nil }

        // With no software keyboard up, the guide is pinned to the safe area.
        // Lift that edge by one step and take the same controller layout path.
        controller.additionalSafeAreaInsets.bottom += 4
        controller.view.setNeedsLayout()
        window.layoutIfNeeded()

        #expect(abs(ComposerPagePlacement.bottomInset(of: controller.view) - beforeGuide - 4) < 0.5)
        #expect(abs(list.contentInset.bottom - before - 4) < 0.5)
        #expect(transcriptUpdates == 0, "moving the bar must not render another transcript snapshot")
    }

    /// A keystroke that leaves the controls beside the field where they were
    /// lays the draft out once, not once before and once after they settle,
    /// and with the caret not after an "@" the closed list of names is left
    /// alone.
    @Test func aPlainKeystrokeMeasuresTheDraftOnceAndLeavesTheNamesAlone() async throws {
        let (window, controller) = try await open()
        let parts = try #require(ComposerParts(controller), "the composer was not built")
        defer {
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
        }
        await spin(0.5)
        controller.textViewDidBeginEditing(parts.field)
        parts.field.text = "one"
        controller.textViewDidChange(parts.field)
        let measured = controller.composerFieldMeasurements
        let names = controller.mentionListUpdates
        parts.field.text = "one t"
        controller.textViewDidChange(parts.field)
        #expect(controller.composerFieldMeasurements == measured + 1,
            "a keystroke measured the draft \(controller.composerFieldMeasurements - measured) times")
        #expect(controller.mentionListUpdates == names, "a keystroke away from any \"@\" rebuilt the names")
    }

    @Test func aLineChangeMovesEverythingOnOneFrameAtRest() async throws {
        let (window, controller) = try await open()
        let parts = try #require(ComposerParts(controller), "the composer was not built")
        defer {
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
        }
        let collection = try #require(descendant(TranscriptCollectionView.self, in: controller.view))
        await spin(0.5)

        let three = "one\ntwo\nthree"
        await type(three, into: parts, of: controller)
        await spin(0.5)

        var frames: [LineChangeFrame] = []
        let probe = CommitProbe {
            if let sample = frame(parts, collection: collection, page: controller.view) {
                frames.append(sample)
            }
        }
        // By newline, both ways.
        for _ in 0..<2 {
            await type(three + "\n", into: parts, of: controller)
            await type(three + "\nfour", into: parts, of: controller)
            await type(three + "\n", into: parts, of: controller)
            await type(three, into: parts, of: controller)
        }
        // By wrapping: the third line grows one character at a time until it
        // spills onto a fourth, then shrinks back.
        var third = "three"
        for _ in 0..<60 {
            third += "x"
            await type("one\ntwo\n" + third, into: parts, of: controller)
        }
        for _ in 0..<60 {
            third.removeLast()
            await type("one\ntwo\n" + third, into: parts, of: controller)
        }
        await spin(0.3)
        probe.stop()

        let lineCounts = Set(frames.map(\.draftLines))
        #expect(lineCounts.isSuperset(of: [3, 4]),
            "the sequence never showed both three and four lines: \(lineCounts)")
        #expect(frames.count > 60, "too few frames were sampled to see a stutter: \(frames.count)")
        let gap = ComposerMetrics.bottomGap
        let broken = frames.enumerated().filter { _, sample in
            abs(sample.capsuleToKeyboardGap - gap) > 0.5
                || abs(sample.capsuleHeightError) > 0.5
                || abs(sample.textHeightError) > 0.5
                || abs(sample.clearanceError) > 0.5
                || abs(sample.barHeightError) > 0.5
        }
        #expect(broken.isEmpty, """
            \(broken.count) of \(frames.count) frames drew the capsule, its text, its place \
            on the keyboard guide and the conversation's clearance out of step; first: \
            \(broken.prefix(4).map { "#\($0.offset) \($0.element)" }.joined(separator: " | "))
            """)
    }
}

/// Everything that must agree when a photo's thumbnail row appears or goes, as
/// one committed frame shows it.
private struct PhotoRowFrame: CustomStringConvertible {
    var photoTiles: Int
    /// Photo tiles on screen with no picture drawn in them.
    var blankTiles: Int
    var capsuleToKeyboardGap: CGFloat
    /// The capsule's height less what the field and the staged row call for.
    var capsuleHeightError: CGFloat
    /// Where the conversation's clear area ends, less the capsule's top.
    var clearanceError: CGFloat

    var description: String {
        "tiles \(photoTiles) (blank \(blankTiles)): gap \(capsuleToKeyboardGap), "
            + "capsule \(capsuleHeightError), clearance \(clearanceError)"
    }
}

/// A photo staged from the grid grows the capsule by the thumbnail row on the
/// same frame the thumbnail appears, already drawn, and removing it shrinks
/// the capsule back on the frame the thumbnail goes.
///
/// Sampled after every commit, like the line-change test above: a capsule that
/// adopts its new height a frame after the row appears (or the conversation's
/// clearance a frame after that) looks right once things settle and jumps on
/// screen.
@MainActor
@Suite(.serialized)
struct ComposerPhotoRowFrameTests {
    private func open() async throws -> (UIWindow, AlfonChatViewController) {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let controller = AlfonChatViewController(
            agentLabel: "Photo row", session: "ses_photo_row_\(UUID().uuidString)",
            sender: AcceptingSender(), client: scrollingChat(),
            harness: ConversationHarness.chat, levelWiring: .fixture(),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)),
            copies: ChatListCopies(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)))
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        controller.viewWillAppear(false)
        controller.viewDidAppear(false)
        for _ in 0..<40 {
            await spin(0.05)
            if let collection = descendant(TranscriptCollectionView.self, in: controller.view),
               collection.numberOfSections > 0, collection.numberOfItems(inSection: 0) > 0 { break }
        }
        return (window, controller)
    }

    private func photoTiles(in bar: UIView) -> [AttachmentTrayChip] {
        func collect(_ view: UIView) -> [AttachmentTrayChip] {
            view.subviews.flatMap { child -> [AttachmentTrayChip] in
                let own = (child as? AttachmentTrayChip).map { [$0] } ?? []
                return own + collect(child)
            }
        }
        return collect(bar).filter(\.isPhotoTile)
    }

    private func frame(
        _ parts: ComposerParts, collection: UICollectionView, page: UIView
    ) -> PhotoRowFrame? {
        guard let capsule = screenFrame(of: parts.capsule),
              let transcript = screenFrame(of: collection)
        else { return nil }
        let tiles = photoTiles(in: parts.bar)
        let keyboardTop = keyboardGuideTop(of: page)
        let clearTop = transcript.maxY
            - (collection.contentInset.bottom - TranscriptCollectionMetrics.edgePadding)
        let row: ComposerAttachmentRow = tiles.isEmpty ? .none : .photos
        return PhotoRowFrame(
            photoTiles: tiles.count,
            blankTiles: tiles.filter { $0.displayedImage == nil }.count,
            capsuleToKeyboardGap: keyboardTop - capsule.maxY,
            capsuleHeightError: capsule.height
                - (ComposerMetrics.rowHeight(textHeight: parts.field.bounds.height, stacked: false)
                    + ComposerMetrics.capsuleVerticalInset * 2
                    + ComposerMetrics.attachmentRowHeight(for: row)),
            clearanceError: clearTop - capsule.minY)
    }

    private func pick(_ color: UIColor) -> PhotoGridPick {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 90), format: format)
            .image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 90, height: 90))
            }
        // The full bytes never arrive during the test: the thumbnail must not
        // depend on them.
        return PhotoGridPick(
            identifier: UUID().uuidString, image: image, isDegraded: false,
            loadFullImage: {
                try? await Task.sleep(for: .seconds(30))
                return nil
            })
    }

    /// Run with no keyboard up: a unit test can't raise one, and the bar grows
    /// upward from the page's keyboard layout guide wherever the guide stands,
    /// so the same schedule holds above a keyboard.
    @Test func thePhotoRowMovesEverythingOnOneFrameAtRest() async throws {
        let (window, controller) = try await open()
        let parts = try #require(ComposerParts(controller), "the composer was not built")
        defer {
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
        }
        let collection = try #require(descendant(TranscriptCollectionView.self, in: controller.view))
        await spin(0.5)

        var frames: [PhotoRowFrame] = []
        let probe = CommitProbe {
            if let sample = frame(parts, collection: collection, page: controller.view) {
                frames.append(sample)
            }
        }
        for round in 0..<3 {
            let picks = round == 1
                ? [pick(.systemRed), pick(.systemBlue)]
                : [pick(.systemGreen)]
            controller.stageGridPhotos(picks)
            await spin(0.2)
            // Removed by the tiles' own badges, one at a time.
            while let tile = photoTiles(in: parts.bar).first {
                tile.removeButton.sendActions(for: .touchUpInside)
                await spin(0.2)
            }
        }
        await spin(0.3)
        probe.stop()

        #expect(frames.contains { $0.photoTiles == 0 } && frames.contains { $0.photoTiles == 2 },
            "the sequence never showed both an empty row and two thumbnails")
        #expect(frames.count > 20, "too few frames were sampled to see a jump: \(frames.count)")
        let gap = ComposerMetrics.bottomGap
        let broken = frames.enumerated().filter { _, sample in
            sample.blankTiles > 0
                || abs(sample.capsuleToKeyboardGap - gap) > 0.5
                || abs(sample.capsuleHeightError) > 0.5
                || abs(sample.clearanceError) > 0.5
        }
        #expect(broken.isEmpty, """
            \(broken.count) of \(frames.count) frames drew the thumbnail row, the capsule, its \
            place on the keyboard guide and the conversation's clearance out of step; first: \
            \(broken.prefix(4).map { "#\($0.offset) \($0.element)" }.joined(separator: " | "))
            """)
    }
}

/// A draft of several lines keeps the vertical room a single line has.
@MainActor
struct ComposerMultilinePaddingTests {
    private struct Padding {
        let top: CGFloat
        let bottom: CGFloat
        let sendBottom: CGFloat
    }

    private func padding(for text: String) -> Padding {
        let width: CGFloat = 402
        let field = ComposerTextField()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        let bar = ScreenComposerContainer(field: field)
        bar.setChrome(
            attachOffered: true, attachEnabled: true, attachmentSources: .photos,
            hasSendControl: true, isSending: false, attachments: [])
        bar.setLayout(editing: false, stacked: false, hasSendControl: true, hasAttachments: false)
        field.text = text
        let textWidth = width
            - ComposerMetrics.textLeading(editing: false, stacked: false, attachOffered: true)
            - ComposerMetrics.textTrailing(editing: false, stacked: false, hasSendControl: true)
        bar.setTextHeight(field.heightThatFits(width: textWidth))
        bar.frame = CGRect(x: 0, y: 0, width: width, height: bar.requiredHeight)
        bar.layoutIfNeeded()
        let capsule = field.superview!.superview!
        let fieldFrame = field.convert(field.bounds, to: bar)
        let capsuleFrame = capsule.convert(capsule.bounds, to: bar)
        let send = descendant(UIButton.self, in: capsule).map { $0.convert($0.bounds, to: bar) }
        return Padding(
            top: fieldFrame.minY - capsuleFrame.minY,
            bottom: capsuleFrame.maxY - fieldFrame.maxY,
            sendBottom: capsuleFrame.maxY - (send?.maxY ?? .nan))
    }

    @Test func twoAndFourLinesKeepTheSingleLinePadding() {
        let one = padding(for: "Test")
        #expect(abs(one.top - one.bottom) <= 1, "a single line is not centred: \(one)")
        for text in ["Test\nTest2", "Test\nTest2\nTest3\nTest4"] {
            let many = padding(for: text)
            #expect(abs(many.top - one.top) <= 1, """
                \(text.split(separator: "\n").count) lines sit \(many.top)pt below the capsule's \
                top; one line sits \(one.top)pt
                """)
            #expect(abs(many.bottom - one.bottom) <= 1, """
                \(text.split(separator: "\n").count) lines sit \(many.bottom)pt above the \
                capsule's bottom; one line sits \(one.bottom)pt
                """)
            #expect(abs(many.sendBottom - ComposerMetrics.capsuleVerticalInset) < 0.5,
                "the send control left the capsule's bottom: \(many.sendBottom)")
        }
    }
}

/// Every way the keyboard closes ends in one resting layout: the narrow
/// resting capsule, and a conversation that reaches the display's bottom edge
/// with its clearance given by insets alone.
@MainActor
@Suite(.serialized)
struct ComposerRestingStateTests {
    private struct Resting: Equatable, CustomStringConvertible {
        var capsule: CGRect
        var transcriptBottom: CGFloat
        var clearance: CGFloat

        var description: String {
            "capsule \(capsule), transcript bottom \(transcriptBottom), clearance \(clearance)"
        }
    }

    private enum Closing: CaseIterable {
        /// The field gives up focus, as it does when a drag takes the keyboard
        /// down or anything else resigns it.
        case fieldResigns
        /// Editing ends while the field still reports itself as first
        /// responder, then it lets go: the order an interactive drag uses.
        case editingEndsBeforeTheResponderLetsGo
        /// Whatever holds focus is told to give it up without being named,
        /// as a presented sheet or picker does.
        case firstResponderIsToldToResign
    }

    private func hostScreen() async throws -> (UIWindow, UIViewController) {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // The conversation's own screen inside a stack with a control above
        // it, as the agent detail shows it.
        let screen = ConversationScreenController(label: "Resting", session: "ses_resting_\(UUID().uuidString)",
            sender: AcceptingSender(), client: scrollingChat(),
            store: SentMessageStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            copies: ChatListCopies(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            levelWiring: .fixture())
        let host = UIViewController()
        let sections = UILabel()
        sections.text = "Sections"
        sections.textAlignment = .center
        sections.translatesAutoresizingMaskIntoConstraints = false
        host.addChild(screen)
        screen.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(sections)
        host.view.addSubview(screen.view)
        NSLayoutConstraint.activate([
            sections.topAnchor.constraint(equalTo: host.view.safeAreaLayoutGuide.topAnchor),
            sections.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            sections.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            sections.heightAnchor.constraint(equalToConstant: 36),
            screen.view.topAnchor.constraint(equalTo: sections.bottomAnchor),
            screen.view.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            screen.view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            screen.view.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
        ])
        screen.didMove(toParent: host)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        await spin(1.5)
        return (window, host)
    }

    private func controller(in host: UIViewController) -> AlfonChatViewController? {
        var stack: [UIViewController] = [host]
        while let next = stack.popLast() {
            if let match = next as? AlfonChatViewController { return match }
            stack.append(contentsOf: next.children)
        }
        return nil
    }

    private func resting(
        _ controller: AlfonChatViewController, window: UIWindow
    ) throws -> Resting {
        let parts = try #require(ComposerParts(controller))
        let collection = try #require(descendant(TranscriptCollectionView.self, in: controller.view))
        let capsule = try #require(screenFrame(of: parts.capsule))
        let transcript = try #require(screenFrame(of: collection))
        func rounded(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }
        return Resting(
            capsule: CGRect(
                x: rounded(capsule.minX), y: rounded(capsule.minY),
                width: rounded(capsule.width), height: rounded(capsule.height)),
            transcriptBottom: rounded(transcript.maxY),
            clearance: rounded(collection.contentInset.bottom))
    }

    /// Announces a keyboard the way UIKit does, on the center UIKit listens
    /// to for the keyboard's safe area. The page's keyboard layout guide
    /// follows only the real keyboard, so the bar stays at rest throughout.
    private func announce(show: Bool, keyboardHeight: CGFloat, screen: CGRect) {
        let end = CGRect(
            x: 0, y: show ? screen.maxY - keyboardHeight : screen.maxY,
            width: screen.width, height: keyboardHeight)
        let info: [AnyHashable: Any] = [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: end),
            UIResponder.keyboardAnimationDurationUserInfoKey: 0.25,
            UIResponder.keyboardAnimationCurveUserInfoKey: 7,
            UIResponder.keyboardIsLocalUserInfoKey: true,
        ]
        let names: [Notification.Name] = show
            ? [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillChangeFrameNotification,
               UIResponder.keyboardDidShowNotification, UIResponder.keyboardDidChangeFrameNotification]
            : [UIResponder.keyboardWillHideNotification, UIResponder.keyboardWillChangeFrameNotification,
               UIResponder.keyboardDidHideNotification, UIResponder.keyboardDidChangeFrameNotification]
        for name in names {
            NotificationCenter.default.post(name: name, object: nil, userInfo: info)
        }
    }

    @Test func everyWayTheKeyboardClosesEndsInOneRestingLayout() async throws {
        let (window, hosting) = try await hostScreen()
        // Called through self: a local named like the helper shadows it inside
        // its own initialiser on some compiler versions.
        let controller = try #require(self.controller(in: hosting), "the conversation screen is not hosted")
        let parts = try #require(ComposerParts(controller))
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        // The resting layout to return to is the one with the conversation on
        // screen and its clearance under the bar applied. Waited for rather than
        // assumed after a fixed pause: on a loaded machine the first read can
        // land later, and a snapshot taken before it records no clearance.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline, (try? resting(controller, window: window))?.clearance ?? 0 <= 0 {
            await spin(0.1)
        }
        await spin(0.5)
        let screen = window.screen.bounds
        let keyboardHeight: CGFloat = 336

        let initial = try resting(controller, window: window)
        try #require(initial.clearance > 0, "the conversation never came on screen, so there is no resting layout to compare with")
        #expect(initial.transcriptBottom == screen.maxY, """
            before any keyboard the conversation stops \(screen.maxY - initial.transcriptBottom)pt \
            above the display's edge
            """)
        // The resting capsule ends the resting margin from the display's edge.
        #expect(
            abs(initial.capsule.maxX - (screen.maxX - ComposerMetrics.sideMargin(editing: false))) <= 0.5,
            "the capsule does not start out at its resting width: \(initial.capsule)")

        var closings: [Resting] = []
        for closing in Closing.allCases {
            parts.field.becomeFirstResponder()
            announce(show: true, keyboardHeight: keyboardHeight, screen: screen)
            await spin(1.0)
            #expect(parts.field.isFirstResponder, "\(closing): the field could not take focus")
            let writing = try resting(controller, window: window)
            #expect(writing.capsule.width > initial.capsule.width,
                "\(closing): the capsule did not widen while writing, so the check proves nothing")

            switch closing {
            case .fieldResigns:
                parts.field.resignFirstResponder()
            case .editingEndsBeforeTheResponderLetsGo:
                controller.textViewDidEndEditing(parts.field)
                await spin(0.5)
                let ended = try resting(controller, window: window)
                #expect(abs(ended.capsule.width - initial.capsule.width) <= 0.5, """
                    editing ended but the capsule stayed \(ended.capsule.width)pt wide because \
                    the field still reported focus; the resting capsule is \(initial.capsule.width)pt
                    """)
                parts.field.resignFirstResponder()
            case .firstResponderIsToldToResign:
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            announce(show: false, keyboardHeight: keyboardHeight, screen: screen)
            await spin(1.5)

            let after = try resting(controller, window: window)
            // Compared with where the bar is meant to rest rather than with the
            // first snapshot: before anything has moved, a freshly opened screen
            // may not yet have learnt its window's home-indicator inset.
            let restingBottom = screen.maxY - window.safeAreaInsets.bottom - ComposerMetrics.bottomGap
            #expect(abs(after.capsule.maxY - restingBottom) <= 0.5
                && abs(after.capsule.width - initial.capsule.width) <= 0.5
                && abs(after.capsule.minX - initial.capsule.minX) <= 0.5
                && after.clearance == initial.clearance, """
                \(closing) ended in \(after), not at rest: capsule bottom \(restingBottom), \
                width \(initial.capsule.width), clearance \(initial.clearance)
                """)
            if let first = closings.first {
                #expect(after == first, "\(closing) ended in \(after), another way in \(first)")
            }
            closings.append(after)
            #expect(after.transcriptBottom == screen.maxY, """
                \(closing): the conversation stops \(screen.maxY - after.transcriptBottom)pt \
                above the display's edge, leaving a blank strip
                """)
        }
    }
}

extension ComposerLineChangeFrameTests {
    @Test func inlineQuoteBlocksUseTheSameCommittedHeightAndLineCapAsComments() async throws {
        let (window, controller) = try await open()
        let parts = try #require(ComposerParts(controller))
        defer {
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
        }
        let collection = try #require(descendant(TranscriptCollectionView.self, in: controller.view))
        parts.field.becomeFirstResponder()
        await spin(0.4)
        var frames: [LineChangeFrame] = []
        let probe = CommitProbe {
            if let sample = frame(parts, collection: collection, page: controller.view) { frames.append(sample) }
        }
        for index in 1...3 {
            controller.appendQuote("Selected passage \(index), long enough to show the two-line quote preview.")
            let height = try #require(ComposerPageBarTestsHelpers.heightConstant(of: parts.bar))
            #expect(parts.bar.bounds.height == height, "the page must lay out the new height in the editing turn")
            #expect(controller.view.keyboardLayoutGuide.keyboardDismissPadding == height)
            #expect(ComposerPageBarTestsHelpers.standsOnKeyboardGuide(parts.bar, in: controller.view))
            #expect(parts.field.textLayoutManager != nil, "view attachments must stay on TextKit 2")
            let fitted = ceil(parts.field.sizeThatFits(CGSize(width: parts.field.bounds.width, height: .greatestFiniteMagnitude)).height)
            let capped = min(fitted, ceil(ComposerMetrics.lineHeight * CGFloat(ComposerMetrics.maximumLines)))
            #expect(abs(parts.field.bounds.height - capped) <= 0.5)
            #expect(fitted >= CGFloat(index) * ComposerMetrics.quoteCardHeight)
            parts.field.insertText("Comment \(index)\n\nAnother line of ordinary text.")
            await spin(0.1)
            let cards = ChatQuoteTestsHelpers.views(ComposerQuoteCard.self, in: parts.field)
            #expect(cards.count == index)
            #expect(cards.allSatisfy { $0.bounds.height == ComposerMetrics.quoteCardHeight })
        }
        #expect(parts.field.isScrollEnabled)
        #expect(parts.field.contentSize.height > parts.field.bounds.height)
        await spin(0.2)
        probe.stop()
        #expect(!frames.isEmpty)
        let broken = frames.filter {
            abs($0.capsuleToKeyboardGap - ComposerMetrics.bottomGap) > 0.5
                || abs($0.capsuleHeightError) > 0.5 || abs($0.textHeightError) > 0.5
                || abs($0.clearanceError) > 0.5 || abs($0.barHeightError) > 0.5
        }
        #expect(broken.isEmpty, "quote insertion drew mismatched committed frames: \(broken.prefix(4))")
    }
}

extension ComposerLineChangeFrameTests {
    @Test func aNoticeSitsDirectlyAboveTheBarWithOrWithoutTheJumpControl() async throws {
        let (window, controller) = try await open()
        defer {
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
        }
        await spin(0.5)
        let bar = controller.composerContainer
        let barBefore = bar.convert(bar.bounds, to: window)
        let jumpBefore = controller.jumpBand.convert(controller.jumpBand.bounds, to: window)
        let thinkingBefore = controller.thinkingClearance
        try #require(!controller.isAwayFromNewest)
        controller.stopHoldHint = "Hold to stop"
        controller.updateComposerBanner()
        window.layoutIfNeeded()

        let banner = controller.composerBanner
        try #require(!banner.isHidden && banner.bounds.height > 0)
        let bannerFrame = banner.convert(banner.bounds, to: window)
        let barFrame = bar.convert(bar.bounds, to: window)
        #expect(abs(bannerFrame.maxY - (barFrame.minY - ComposerMetrics.overlaySpacing)) < 0.5,
            "the notice ends at \(bannerFrame.maxY), not directly above the bar at \(barFrame.minY)")
        #expect(barFrame == barBefore, "showing a notice moved the message bar")
        #expect(controller.thinkingClearance == thinkingBefore)

        ComposerControlStyle.setJumpButton(controller.jumpButton, shown: true)
        window.layoutIfNeeded()
        let jumpFrame = controller.jumpBand.convert(controller.jumpBand.bounds, to: window)
        #expect(abs(jumpFrame.maxY - (bannerFrame.minY - ComposerMetrics.overlaySpacing)) < 0.5,
            "the jump control does not stand above the notice")
        #expect(banner.convert(banner.bounds, to: window) == bannerFrame)

        controller.stopHoldHint = nil
        controller.updateComposerBanner()
        window.layoutIfNeeded()
        #expect(controller.jumpBand.convert(controller.jumpBand.bounds, to: window) == jumpBefore,
            "removing a notice changed the jump control's ordinary spacing")
    }

    @Test func theNewestRowClearsANoticeAndSettlesBackWhenItGoesAway() async throws {
        let (window, controller) = try await open()
        defer {
            controller.viewWillDisappear(false)
            window.isHidden = true
            window.rootViewController = nil
        }
        await spin(0.5)
        let collection = try #require(controller.collectionView)
        let count = collection.numberOfItems(inSection: 0)
        try #require(count > 0 && collection.sticksToBottom)
        func newestFrame() throws -> CGRect {
            let attributes = try #require(collection.layoutAttributesForItem(
                at: IndexPath(item: count - 1, section: 0)))
            return collection.convert(attributes.frame, to: window)
        }
        let before = try newestFrame()
        let insetBefore = collection.contentInset.bottom
        let scrollRequestsBefore = controller.scrollToNewestRequest
        controller.stopHoldHint = "Hold to stop"
        controller.updateComposerBanner()
        window.layoutIfNeeded()

        let banner = controller.composerBanner
        let bannerFrame = banner.convert(banner.bounds, to: window)
        #expect(try newestFrame().maxY <= bannerFrame.minY,
            "the newest row is covered by the notice")
        let clearTop = collection.convert(collection.bounds, to: window).maxY
            - (collection.contentInset.bottom - TranscriptCollectionMetrics.edgePadding)
        #expect(abs(clearTop - bannerFrame.minY) < 0.5,
            "the transcript clearance does not end at the notice's top")
        #expect(abs(controller.edgeScrim.convert(controller.edgeScrim.bounds, to: window).minY
            - bannerFrame.minY) < 0.5, "the fade does not reach the notice's top")
        #expect(collection.sticksToBottom)

        controller.stopHoldHint = nil
        controller.updateComposerBanner()
        window.layoutIfNeeded()
        #expect(collection.contentInset.bottom == insetBefore)
        #expect(try newestFrame() == before, "the newest row did not settle back to its original position")
        #expect(collection.sticksToBottom)
        #expect(controller.scrollToNewestRequest == scrollRequestsBefore,
            "a notice issued a new scroll command rather than following the existing bottom anchor")
    }
}
