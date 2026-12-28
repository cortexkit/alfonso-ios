import Foundation
import SwiftUI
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
        problem: SendProblem(
            kind: .waiting, title: "Can't reach home-mac",
            explanation: "The phone can't connect to home-mac right now. It keeps trying.",
            detail: "no dialable candidates", since: Date()),
        note: nil,
        actions: [
            .init(id: "try", title: "Try now", role: nil, isProminent: true) {},
            .init(id: "delete", title: "Delete", role: .destructive, isProminent: false) {},
        ])

    @Test func unknownRefusalCardRendersWithDetailsOpen() throws {
        let problem = try #require(SendProblem.forOutcome(.terminalFailure(
            code: "conversation_sealed", message: "This conversation is sealed."), at: .distantPast))
        let card = SendProblemCard(problem: problem, note: nil, actions: [
            .init(id: "edit", title: "Edit", role: nil, isProminent: true) {},
            .init(id: "delete", title: "Delete", role: .destructive, isProminent: false) {},
        ])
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
        let image = ComponentSnapshots.render(host.view, style: .light, margin: 12, scale: 3)
        let data = try #require(image.pngData())
        if let folder = try TestRenders.folder("send-refusal") {
            try data.write(to: folder.appendingPathComponent("card.png"))
        }
    }

    @Test func codedSendFailuresKeepTheTitleAndPutOnlyTheCodeInDetails() throws {
        let words = "COMPUTER WORDS"
        let replyCode = "attachment_expired"
        let errorCode = "fed_target_unavailable"
        let reply = try #require(SendProblem.forOutcome(.terminalFailure(code: replyCode, message: words), at: .distantPast))
        let error = SendProblem.forError(ManagementCallError(message: words, code: errorCode),
                                         phoneIsOnline: true, at: .distantPast)
        for (problem, title, code) in [(reply, "Upload interrupted", replyCode), (error, "The computer isn't ready", errorCode)] {
            let card = SendProblemCard(problem: problem, note: nil, actions: [])
            func layout() {
                card.frame.size = card.measuredSize(category: .large)
                card.layoutIfNeeded()
            }
            layout()
            let closed = UIKitComparison.visibleTexts(in: card)
            #expect(closed.contains(title))
            #expect(!closed.contains { $0.contains(words) || $0.contains(code) })

            let disclosure = try #require(descendants(of: card).compactMap { $0 as? UIControl }
                .first { $0.accessibilityLabel == "Details" })
            disclosure.sendActions(for: .touchUpInside)
            layout()
            #expect(card.showsDetail)
            let open = UIKitComparison.visibleTexts(in: card)
            #expect(open.contains(title))
            #expect(open.contains(code))
            #expect(!open.contains { $0.contains(words) })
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
        let card = SendProblemCard(problem: Self.card.problem, note: nil, actions: actions)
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
        let kinds: [(SendProblem.Kind, UIColor)] = [
            (.refused, PaperPalette.brick), (.waiting, PaperPalette.amber), (.notDelivered, PaperPalette.amber),
            (.agentMoving, PaperPalette.amber), (.agentMoved, PaperPalette.amber), (.uncertain, PaperPalette.amber),
        ]
        for (kind, expected) in kinds {
            let problem = SendProblem(kind: kind, title: "Couldn't be sent", explanation: "The message was not confirmed.",
                                      detail: nil, since: .distantPast)
            let card = SendProblemCard(problem: problem, note: nil, actions: [])
            card.frame.size = card.sizeThatFits(.zero)
            card.layoutIfNeeded()
            let mark = SendProblemMarkButton(problem: problem)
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
        let problems: [(SendProblem.Kind, String)] = [
            (.waiting, "Waiting for the Fonso"), (.refused, "Couldn't be sent"), (.notDelivered, "Didn't reach Ada"),
            (.agentMoving, "Couldn't be sent"), (.agentMoved, "Couldn't be sent"), (.uncertain, "May have arrived"),
        ]
        let contentWidth = SendProblemCard.width - 32
        for category in categories {
            window.traitOverrides.preferredContentSizeCategory = category
            for (kind, title) in problems {
                let problem = SendProblem(kind: kind, title: title, explanation: "The message was not confirmed.",
                                          detail: "Confirmation was not returned.", since: .distantPast)
                for sendingAgainAllowed in [false, true] {
                    let actions = SendProblemCard.ActionKind.offered(for: kind, sendingAgainAllowed: sendingAgainAllowed).map { action in
                        let label = switch action { case .tryNow: "Try now"; case .edit: "Edit"; case .sendAgain: "Send again"; case .delete: "Delete" }
                        return SendProblemCard.Action(id: label, title: label, role: action == .delete ? .destructive : nil,
                                                      isProminent: action == .tryNow || action == .edit) {}
                    }
                    for expanded in [false, true] {
                        let context = "\(category.rawValue), \(kind), resend: \(sendingAgainAllowed), expanded: \(expanded)"
                        let note = "Check before sending again."
                        let card = SendProblemCard(problem: problem, note: note, actions: actions)
                        root.view.addSubview(card)
                        defer { card.removeFromSuperview() }
                        window.layoutIfNeeded()
                        try #require(card.traitCollection.preferredContentSizeCategory == category)
                        let views = descendants(of: card)
                        let details = try #require(views.compactMap { $0 as? UIControl }.first { $0.accessibilityLabel == "Details" })
                        if expanded { details.sendActions(for: .touchUpInside) }
                        let height = SendProblemCard.height(problem: problem, note: note, actions: actions,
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

                        let noteLabel = try #require(views.compactMap { $0 as? UILabel }.first { $0.text == note })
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
