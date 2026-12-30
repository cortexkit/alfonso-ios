import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Where the card that explains an unsent message appears. It used to point
/// an arrow at the mark beside the message; the mark sits near the screen's
/// left edge, so the arrow met the card in its bottom-left corner and the
/// system squared that corner. The card now has no arrow and sits just above
/// the mark.
@MainActor @Suite struct SendProblemCardTests {
    private static let card = SendProblemCard(
        trouble: MessageTrouble(title: "Can't reach Studio",
            text: "The phone can't connect to Studio right now. It keeps trying.",
            detail: "no dialable candidates", isStopped: false),
        actions: [
            .init(id: "try", title: "Try now", role: nil, isProminent: true) {},
            .init(id: "delete", title: "Delete", role: .destructive, isProminent: false) {},
        ])

    @Test func unknownRefusalCardRendersWithDetailsOpen() async throws {
        let rig = SendingRig(), operation = "session.enqueue_user_message"
        rig.studio.answers(operation, .body(#"{"ok":false,"code":"conversation_sealed","message":"This conversation is sealed.","terminal":true}"#))
        rig.studio.comes()
        let letter = SendingRig.letter("Is it ready?")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })
        let trouble = try #require(rig.driver.message(letter.id)?.trouble())
        let card = SendProblemCard(trouble: trouble, actions: [])
        let disclosure = try #require(descendants(of: card).compactMap { $0 as? UIControl }
            .first { $0.accessibilityLabel == "Details" })
        disclosure.sendActions(for: .touchUpInside)
        #expect(card.showsDetail)
        let host = SendProblemCardHost(card: card)
        host.overrideUserInterfaceStyle = .light
        host.view.frame = CGRect(origin: .zero, size: card.measuredSize(category: .large))
        host.view.backgroundColor = .secondarySystemBackground
        host.view.layer.cornerRadius = 16
        host.view.clipsToBounds = true
        host.view.layoutIfNeeded()
        let detail = try #require(descendants(of: card).compactMap { $0 as? UITextView }.first)
        #expect(detail.text == "conversation_sealed")
        #expect(!detail.isHidden && card.bounds.contains(detail.convert(detail.bounds, to: card)))
        #expect(!UIKitComparison.visibleTexts(in: card).contains { $0.contains("This conversation is sealed.") })
        let image = ComponentSnapshots.render(host.view, style: .light, margin: 12, scale: 3)
        let data = try #require(image.pngData())
        if let folder = try TestRenders.folder("send-refusal") {
            try data.write(to: folder.appendingPathComponent("card.png"))
        }
    }

    @Test func theCardSitsJustAboveTheMarkWithNoArrow() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            root.dismiss(animated: false)
            window.isHidden = true
        }
        // Placed in the upper half and with nothing being edited: a popover
        // keeps clear of the keyboard, and in the full suite an earlier test
        // can leave one up, which lifted the card off the mark there.
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for other in scene.windows { other.endEditing(true) }
        }
        let mark = UIView(frame: CGRect(x: 14, y: 420, width: 22, height: 22))
        root.view.addSubview(mark)
        window.layoutIfNeeded()

        let delegate = SendProblemPopoverDelegate()
        Self.card.present(from: root, at: mark, delegate: delegate)
        let host = try #require(root.presentedViewController as? SendProblemCardHost)
        #expect(host.popoverPresentationController?.permittedArrowDirections == [])
        let tint = try #require(host.card.backgroundColor)
        for (style, opacity) in [(UIUserInterfaceStyle.light, CGFloat(0.5)), (.dark, 0.12)] {
            let resolved = tint.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            #expect(resolved.cgColor == UIColor.white.withAlphaComponent(opacity).cgColor)
        }

        let markFrame = mark.convert(mark.bounds, to: window)
        func cardFrame() -> CGRect { host.view.convert(host.view.bounds, to: window) }
        // The presentation animates, and the card is placed again once its
        // height is measured: wait, up to five seconds, for it to end above
        // the mark.
        var frame = CGRect.null
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(50))
            frame = cardFrame()
            if host.view.window != nil, frame.height > 50,
               frame.maxY <= markFrame.minY + 1, frame.maxY >= markFrame.minY - SendProblemCardHost.gap - 24 { break }
        }
        #expect(frame.maxY <= markFrame.minY + 1, "the card covers the mark: \(frame) over \(markFrame)")
        #expect(frame.maxY >= markFrame.minY - SendProblemCardHost.gap - 24, "the card floats far above the mark")
        _ = delegate
    }

    /// The point a card is centred on keeps its bottom edge the gap above the
    /// mark, for any height, so the card grows upward when Details opens.
    @Test func theCardsCentreKeepsItsBottomAboveTheMark() {
        let mark = CGRect(x: 0, y: 0, width: 22, height: 22)
        // CGFloat throughout: comparing a Double sum with a CGFloat inside
        // #expect reported -8.0 == -8.0 as false.
        for height: CGFloat in [200, 320] {
            let rect = SendProblemCardHost.sourceRect(above: mark, cardHeight: height)
            #expect(rect.midX == mark.midX)
            #expect(rect.midY + height / 2 == mark.minY - SendProblemCardHost.gap)
        }
    }

    @Test func tappingEachPaperActionAtItsCentreRunsOnlyThatAction() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        window.traitOverrides.preferredContentSizeCategory = .large
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }

        var performed: [String] = []
        let actions: [SendProblemCard.Action] = [
            .init(id: "again", title: "Send again", role: nil, isProminent: false) { performed.append("again") },
            .init(id: "edit", title: "Edit", role: nil, isProminent: true) { performed.append("edit") },
            .init(id: "delete", title: "Delete", role: .destructive, isProminent: true) { performed.append("delete") },
        ]
        let card = SendProblemCard(trouble: Self.card.trouble, actions: actions)
        root.view.addSubview(card)
        card.frame = CGRect(origin: CGPoint(x: 16, y: 96), size: card.measuredSize(category: .large))
        window.layoutIfNeeded()

        let buttons = descendants(of: card).compactMap { $0 as? PaperButton }
        let kinds: [PaperButton.Kind] = [.quiet, .primary, .danger]
        try #require(buttons.count == actions.count)
        #expect(buttons.compactMap(\.accessibilityLabel) == actions.map(\.title))
        #expect(buttons.map(\.style.kind) == kinds)
        for (index, button) in buttons.enumerated() {
            #expect(button.style.compact)
            #expect(button.isAccessibilityElement)
            #expect(button.accessibilityTraits.contains(.button))
            let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
            let hit = try #require(window.hitTest(center, with: nil) as? PaperButton)
            try #require(hit === button)
            hit.sendActions(for: .touchUpInside)
            #expect(performed == Array(actions.prefix(index + 1).map(\.id)))
        }
    }

    @Test func theMarkAndSymbolUseTheSameProblemColour() throws {
        let states: [(stopped: Bool, mayHaveArrived: Bool, color: UIColor)] = [
            (true, false, PaperPalette.brick), (false, false, PaperPalette.amber), (true, true, PaperPalette.amber),
        ]
        for (stopped, mayHaveArrived, expected) in states {
            var trouble = MessageTrouble(title: "Couldn't be sent", text: "The message was not confirmed.", isStopped: stopped)
            trouble.mayHaveArrived = mayHaveArrived
            let card = SendProblemCard(trouble: trouble, actions: [])
            card.frame.size = card.sizeThatFits(.zero)
            card.layoutIfNeeded()
            let mark = SendProblemMarkButton(trouble: trouble)
            let symbol = try #require(descendants(of: card).compactMap { $0 as? UIImageView }.first { !$0.frame.isEmpty })
            for style in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                #expect(symbol.tintColor.resolvedColor(with: traits) == expected.resolvedColor(with: traits))
                #expect(mark.tintColor.resolvedColor(with: traits) == expected.resolvedColor(with: traits))
            }
        }
    }

    @Test func accessibilityCardsStackActionsWithoutBreakingWords() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = scene.effectiveGeometry.coordinateSpace.bounds
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let categories: [UIContentSizeCategory] = [.accessibilityMedium, .accessibilityLarge, .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge, .accessibilityExtraExtraExtraLarge]
        let offers: [(String, [String])] = [
            ("Waiting for the Fonso", ["Try now", "Delete"]), ("Couldn't be sent", ["Edit", "Delete"]),
            ("Didn't reach Ada", ["Send again", "Edit", "Delete"]), ("May have arrived", ["Delete"]),
        ]
        let contentWidth = SendProblemCard.width - 32
        for category in categories {
            window.traitOverrides.preferredContentSizeCategory = category
            for (title, labels) in offers {
                let trouble = MessageTrouble(title: title, text: "The message was not confirmed.",
                                             detail: "Confirmation was not returned.", isStopped: false)
                let actions = labels.map { label in
                    SendProblemCard.Action(id: label, title: label, role: label == "Delete" ? .destructive : nil,
                                           isProminent: label != "Delete") {}
                }
                for expanded in [false, true] {
                    let context = "\(category.rawValue), \(title), expanded: \(expanded)"
                    let card = SendProblemCard(trouble: trouble, actions: actions)
                    root.view.addSubview(card)
                    defer { card.removeFromSuperview() }
                    window.layoutIfNeeded()
                    try #require(card.traitCollection.preferredContentSizeCategory == category)
                    let views = descendants(of: card)
                    let details = try #require(views.compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == "Details" })
                    if expanded { details.sendActions(for: .touchUpInside) }
                    let height = SendProblemCard.height(trouble: trouble, actions: actions,
                                                        expanded: expanded, category: category)
                    card.frame.size = card.sizeThatFits(.zero)
                    card.layoutIfNeeded()
                    #expect(card.bounds.height == height, "\(context)")

                    let titleLabel = try #require(views.compactMap { $0 as? UILabel }.first { $0.text == title })
                    let mark = try #require(views.compactMap { $0 as? UIImageView }.first { $0.superview === titleLabel.superview })
                    let markSide = titleLabel.font.pointSize * 1.18
                    #expect(abs(mark.frame.minX - 16) < 0.001 && abs(mark.frame.minY - 16) < 0.001, "\(context): mark origin")
                    #expect(mark.frame.size == CGSize(width: markSide, height: markSide), "\(context): mark size")
                    #expect(titleLabel.frame.minX == 16 && titleLabel.frame.width == contentWidth, "\(context): title frame \(titleLabel.frame)")
                    #expect(abs(titleLabel.frame.minY - (mark.frame.maxY + 8)) < 0.001, "\(context): title below mark")
                    expectWordsToFit(title, font: titleLabel.font, width: titleLabel.bounds.width, context: context)

                    let noteLabel = try #require(views.compactMap { $0 as? UILabel }.first { $0.text == trouble.text })
                    let buttons = views.compactMap { $0 as? PaperButton }
                    #expect(buttons.map(\.title) == actions.map(\.title), "\(context)")
                    var rowY = noteLabel.frame.maxY + 12
                    for button in buttons {
                        let font = PaperButton.font(category, style: button.style)
                        let width = button.bounds.width - 2 * button.style.horizontal
                        expectWordsToFit(button.title, font: font, width: width, context: context)
                        #expect(button.frame.minX == 16 && button.frame.width == contentWidth,
                                "\(context): \(button.title) frame \(button.frame)")
                        #expect(abs(button.frame.minY - rowY) < 0.001,
                                "\(context): \(button.title) starts at \(button.frame.minY), expected \(rowY)")
                        rowY = button.frame.maxY + 8
                    }
                }
            }
        }
    }

    private func expectWordsToFit(_ title: String, font: UIFont, width: CGFloat, context: String) {
        for word in title.split(whereSeparator: \.isWhitespace) {
            let measured = PaperText.size(String(word), font: font, width: .greatestFiniteMagnitude, wraps: false).width
            #expect(measured <= width, "\(context): '\(word)' in '\(title)' needs \(measured) pt but has \(width) pt")
        }
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
