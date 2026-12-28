import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension SharedPiecesReferenceTests {
    @Test func theCloseSymbolStaysInsideItsFixedBoxAsTheTitleGrows() async throws {
        try await SharedPiecesReferenceTestsHelpers.inWindow(.light) { window in
            let host = AppearanceProbe()
            let bar = PaperSheetBarView(title: "ALE’s next plan", leading: .init(
                title: "Close", symbol: "xmark", style: .init(compact: true), perform: {}))
            window.rootViewController = host
            host.view.addSubview(bar)
            window.makeKeyAndVisible()
            try await readTestProgress { host.hasAppeared }
            for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                window.traitOverrides.preferredContentSizeCategory = category
                window.updateTraitsIfNeeded()
                let size = bar.sizeThatFits(CGSize(width: 350, height: CGFloat.greatestFiniteMagnitude))
                bar.frame = CGRect(x: 0, y: 80, width: 350, height: size.height)
                try await SharedPiecesReferenceTestsHelpers.settle(window)
                let button = try #require(bar.subviews.compactMap { $0 as? PaperButton }.first)
                let icon = try #require(button.subviews.compactMap { $0 as? UIImageView }.first)
                try #require(button.traitCollection.preferredContentSizeCategory == category)
                #expect(button.bounds.size == CGSize(width: 44, height: 32))
                #expect(icon.bounds.size == CGSize(width: 20, height: 20))
                #expect(button.accessibilityLabel == "Close")
                let width = try UIKitComparison.darkInkWidth(of: button, in: window)
                #expect(width >= 8 && width <= icon.bounds.width + 1, "\(category.rawValue): \(width) pt of ink")
            }
        }
    }

    @Test func thePageBarLeavesBothBackGesturesWithTheStack() async throws {
        try await SharedPiecesReferenceTestsHelpers.inWindow(.light) { window in
            let root = UIViewController()
            let navigation = UINavigationController(rootViewController: root)
            navigation.setNavigationBarHidden(true, animated: false)
            window.rootViewController = navigation
            window.makeKeyAndVisible()
            try await SharedPiecesReferenceTestsHelpers.settle(window)
            let edge = try #require(navigation.interactivePopGestureRecognizer)
            let content = try #require(navigation.interactiveContentPopGestureRecognizer)
            let delegate = EdgeSwipeBackDelegate.shared
            for gesture in [edge, content] { gesture.delegate = delegate; gesture.isEnabled = true }
            let page = UIViewController()
            let bar = PaperPageTopBar(title: "Reference page") { [weak navigation] in
                navigation?.popViewController(animated: false)
            }
            page.view.addSubview(bar)
            navigation.pushViewController(page, animated: false)
            try await SharedPiecesReferenceTestsHelpers.settle(window)
            bar.frame = CGRect(x: 0, y: page.view.safeAreaInsets.top, width: page.view.bounds.width,
                height: PaperPageTopBar.height(category: .large))
            page.view.layoutIfNeeded()
            #expect(edge.delegate === delegate && content.delegate === delegate)
            #expect(delegate.gestureRecognizerShouldBegin(edge))
            #expect(delegate.gestureRecognizerShouldBegin(content))
            let back = try #require(bar.subviews.compactMap { $0 as? UIButton }.first)
            let centre = back.convert(CGPoint(x: back.bounds.midX, y: back.bounds.midY), to: window)
            let hit = window.hitTest(centre, with: nil)
            #expect(hit === back || hit?.isDescendant(of: back) == true)
            back.sendActions(for: .touchUpInside)
            #expect(navigation.topViewController === root)
            #expect(!delegate.gestureRecognizerShouldBegin(edge))
        }
    }

    @Test func hapticTriggerPlaysOnlyForAcceptedChanges() {
        var played: [Haptics.Pattern] = []
        var trigger = HapticTrigger(.success, initial: false, when: { $0 }, play: { played.append($0) })
        #expect(played.isEmpty)
        trigger.update(false)
        #expect(played.isEmpty)
        trigger.update(true)
        trigger.update(true)
        trigger.update(false)
        #expect(played == [.success])
        trigger.update(true)
        #expect(played == [.success, .success])
    }

    @Test func theCardButtonAndChipEdgesFollowAppearanceInPlace() async throws {
        try await SharedPiecesReferenceTestsHelpers.inWindow(.light) { window in
            let host = UIViewController()
            window.rootViewController = host
            window.makeKeyAndVisible()
            let warm = PaperSurface(style: .warm())
            let paper = PaperSurface(style: .paper)
            let primary = PaperButton("Go", style: .init(kind: .primary)) {}
            let quiet = PaperButton("Later") {}
            let danger = PaperButton("Remove", style: .init(kind: .danger)) {}
            let hold = PaperHoldButton("Hold to reset now", symbol: "arrow.counterclockwise", action: {})
            let chip = PaperChip("Once") {}
            let chosen = PaperChip("Always", selected: true) {}
            let bar = PaperSheetBarView(title: "Add a secret")
            for (index, view) in [warm, paper, primary, quiet, danger, hold, chip, chosen, bar].enumerated() {
                view.frame = CGRect(x: 20, y: 62 + 60 * CGFloat(index), width: 300, height: 44)
                host.view.addSubview(view)
            }
            for appearance in [UIUserInterfaceStyle.light, .dark] {
                window.overrideUserInterfaceStyle = appearance
                try await SharedPiecesReferenceTestsHelpers.settle(window)
                let traits = UITraitCollection(userInterfaceStyle: appearance)
                func edge(_ view: UIView, width: CGFloat, color: UIColor, opacity: CGFloat = 1) throws {
                    #expect(view.layer.borderWidth == width)
                    let edge = try #require(view.layer.borderColor)
                    let actual = try #require(edge.components)
                    let expected = try #require(color.resolvedColor(with: traits).cgColor.components)
                    try #require(actual.count == 4 && expected.count == 4)
                    #expect(zip(actual.prefix(3), expected.prefix(3)).allSatisfy { abs($0.0 - $0.1) <= 0.000001 })
                    #expect(abs(edge.alpha - opacity) <= 0.000001)
                    #expect(view.layer.shadowOpacity == 0)
                }
                #expect(warm.layer.borderWidth == 0.75)
                #expect(warm.layer.borderColor == PaperPalette.hairline.resolvedColor(with: traits).cgColor)
                #expect(warm.layer.cornerRadius == 20 && warm.layer.cornerCurve == .continuous)
                #expect(warm.layer.shadowColor == UIColor.black.cgColor)
                #expect(warm.layer.shadowOpacity == 0.045)
                #expect(warm.layer.shadowRadius == 10)
                #expect(warm.layer.shadowOffset == CGSize(width: 0, height: 3))
                try edge(paper, width: 0.75, color: PaperPalette.hairline)
                #expect(paper.layer.cornerRadius == 18 && paper.layer.cornerCurve == .circular)
                #expect(primary.layer.borderWidth == 0)
                try edge(quiet, width: 1, color: PaperPalette.inkFaint, opacity: 0.6)
                try edge(danger, width: 1, color: PaperPalette.brick, opacity: 0.45)
                try edge(hold, width: 1, color: PaperPalette.amberLine)
                try edge(chip, width: 0.75, color: PaperPalette.hairline)
                try edge(chosen, width: 1, color: PaperPalette.ink, opacity: 0.4)
                for capsule in [primary, quiet, danger, hold, chip, chosen] {
                    #expect(capsule.layer.cornerRadius == 22)
                }
                #expect(bar.hairline.frame.height == 0.75)
                #expect(bar.hairline.backgroundColor == PaperPalette.hairline.resolvedColor(with: traits).cgColor)
            }
        }
    }

    @Test func presentedConfirmationGrowsWithoutReopeningAndItsChoicesTakeTaps() async throws {
        let prompt = PaperConfirmationContent.Prompt(title: "Remove this draft?",
            message: SharedPiecesReferenceTestsHelpers.confirmationMessage, confirmTitle: "Remove")
        let controller = PaperConfirmationController(prompt, onConfirm: { Issue.record("Layout must not confirm") })
        try await SharedPiecesReferenceTestsHelpers.inWindow(.light) { window in
            let host = UIViewController()
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await SharedPiecesReferenceTestsHelpers.settle(window)
            host.present(controller, animated: false)
            try await SharedPiecesReferenceTestsHelpers.settle(window)
            let scroll = try #require(controller.view.subviews.compactMap { $0 as? UIScrollView }.first)
            let initial = scroll.contentSize.height
            let width = scroll.bounds.width
            #expect(initial == PaperConfirmationContent.height(for: prompt, width: width, category: .large))
            #expect(controller.sheetPresentationController?.detents.map(\.identifier) == [PaperSheetStyle.contentDetent])
            #expect(controller.sheetPresentationController?.prefersGrabberVisible == true)
            let initialViewportHeight = scroll.bounds.height
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            // The content grows before UIKit finishes animating the sheet's hittable bounds.
            let resizeDeadline = ContinuousClock.now + .seconds(2)
            func sheetResizeFinished() -> Bool {
                window.layoutIfNeeded()
                return scroll.bounds.height > initialViewportHeight
                    && sequence(first: scroll.layer, next: { $0.superlayer }).allSatisfy {
                        $0.animationKeys()?.isEmpty != false
                    }
            }
            while !sheetResizeFinished() {
                try #require(ContinuousClock.now < resizeDeadline, "The confirmation sheet did not finish resizing")
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(window.isKeyWindow)
            #expect(host.presentedViewController === controller)
            #expect(scroll.contentSize.height == PaperConfirmationContent.height(for: prompt,
                width: scroll.bounds.width, category: .accessibilityExtraLarge))
            #expect(scroll.contentSize.height > initial)
            let choices = scroll.subviews.flatMap(\.subviews).compactMap { $0 as? PaperButton }
            #expect(choices.compactMap(\.accessibilityLabel) == ["Remove", "Cancel"])
            for choice in choices {
                let point = choice.convert(CGPoint(x: choice.bounds.midX, y: choice.bounds.midY), to: window)
                let hit = window.hitTest(point, with: nil)
                #expect(hit === choice || hit?.isDescendant(of: choice) == true)
            }
            controller.dismiss(animated: false)
        }
    }

    @Test func confirmationSpacingOnlyChangesWrappedTextWhenRequested() {
        let title = "Remove the draft from the room that discussed this review?"
        let message = "The conversation remains available to read after the draft is removed."
        let regular = PaperConfirmationContent.Prompt(title: title, message: message, confirmTitle: "Remove")
        var spaced = regular
        spaced.multilineTextSpacing = 2.2
        #expect(PaperConfirmationContent.height(for: spaced, width: 280, category: .large)
            > PaperConfirmationContent.height(for: regular, width: 280, category: .large))
        #expect(PaperConfirmationContent.height(for: spaced, width: 1000, category: .large)
            == PaperConfirmationContent.height(for: regular, width: 1000, category: .large))
    }

    @Test func wrappedTextPiecesMeasureWithAnExplicitCategory() {
        let text = "Long words that wrap onto the next line as the type gets larger."
        let width: CGFloat = 180
        #expect(PaperButton.height(for: text, width: width, category: .accessibilityExtraLarge)
            > PaperButton.height(for: text, width: width, category: .large))
        #expect(PaperEmptyState.height(for: text, width: width, category: .accessibilityExtraLarge)
            > PaperEmptyState.height(for: text, width: width, category: .large))
        #expect(PaperSectionHeader.height(for: text, width: width, category: .accessibilityExtraLarge, scales: true)
            > PaperSectionHeader.height(for: text, width: width, category: .large, scales: true))
        #expect(PaperSecretField.height(category: .accessibilityExtraLarge) > PaperSecretField.height(category: .large))
        #expect(PaperChipGroup.height(titles: ["Forever", "Only once", "Every day"], width: width, category: .accessibilityExtraLarge)
            > PaperChipGroup.height(titles: ["Forever", "Only once", "Every day"], width: width, category: .large))
        #expect(PaperCountPill.height(for: 9, category: .accessibilityExtraLarge) == PaperCountPill.height(for: 9, category: .large))
    }

    @Test func theEditorReturnsPlainTextAndTheSuggestionReceivesTaps() async throws {
        let target = MentionTarget.agent("Finch", detail: "Studio", creature: nil)
        var draft: String?
        try await SharedPiecesReferenceTestsHelpers.inWindow(.light) { window in
            let host = UIViewController()
            window.rootViewController = host
            window.makeKeyAndVisible()
            let box = MentionTextBoxView(placeholder: "Add a note", text: "Ask @Fi", source: { _ in [.target(target)] })
            box.onChange = { draft = $0 }
            host.view.addSubview(box)
            box.frame = CGRect(x: 16, y: 300, width: 370, height: 40)
            try await SharedPiecesReferenceTestsHelpers.settle(window)
            try #require(box.editor.becomeFirstResponder())
            defer { box.editor.resignFirstResponder() }
            box.editor.selectedRange = NSRange(location: 7, length: 0)
            box.textViewDidChangeSelection(box.editor)
            try await SharedPiecesReferenceTestsHelpers.settle(window)
            #expect(!box.suggestions.isHidden)
            let point = box.suggestions.convert(CGPoint(x: box.suggestions.bounds.midX, y: box.suggestions.bounds.midY), to: window)
            #expect(window.hitTest(point, with: nil)?.isDescendant(of: box.suggestions) == true)
            box.suggestions.onPick?(target)
            #expect(draft == "Ask @Finch ")
            #expect(box.text == draft)
            #expect(box.editor.attributedText.string == "Ask \u{FFFC} ")
        }
    }
}
