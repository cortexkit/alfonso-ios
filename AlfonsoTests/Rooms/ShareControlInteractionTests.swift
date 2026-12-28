import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

extension ShareSheetRenderTests {
    @Test func cancelAndDoneLeaveThePresentedPicker() async throws {
        for done in [false, true] {
            let (model, folder) = try fixture()
            defer { try? FileManager.default.removeItem(at: folder) }
            if done {
                model.toggle("profile-agent-1")
                let shares = model.plannedShares()
                model.finish(shares, results: [try #require(shares.first?.item.id): .sent])
            }
            let presenter = UIViewController()
            let window = try host(presenter)
            defer { window.isHidden = true; window.rootViewController = nil }
            var cancellations = 0
            var completions = 0
            let picker = SharePickerController(model: model, picture: { _ in nil }, onCancel: {
                cancellations += 1
                presenter.dismiss(animated: false)
            }, onSend: { Issue.record("Done must not start another send") }, onDone: {
                completions += 1
                presenter.dismiss(animated: false)
            })
            let navigation = picker.inNavigationController()
            navigation.modalPresentationStyle = .fullScreen
            presenter.present(navigation, animated: false)
            try await Task.sleep(for: .milliseconds(150))
            try #require(presenter.presentedViewController === navigation)
            let control = try #require(allViews(in: navigation.view).compactMap { $0 as? UIControl }
                .first { done ? $0 is ShareSendControl : $0 is ShareCancelControl })
            try requireTap(control, in: window)
            control.sendActions(for: .touchUpInside)
            for _ in 0..<20 where presenter.presentedViewController != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(presenter.presentedViewController == nil)
            #expect(navigation.view.window == nil)
            #expect(cancellations == (done ? 0 : 1))
            #expect(completions == (done ? 1 : 0))
        }
    }

    @Test func visibleRowsAndInputsTakeTapsAndTheListReachesTheBottom() async throws {
        let (model, folder) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picker = SharePickerController(model: model, picture: { _ in nil }, onCancel: {}, onSend: {})
        let navigation = picker.inNavigationController()
        let window = try host(navigation)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for: .milliseconds(150))
        try requireTap(try #require(allViews(in: navigation.view).first { $0 is ShareCancelControl }), in: window)
        for id in ["share-note", "share-search"] {
            let field = try #require(allViews(in: picker.view).first { $0.accessibilityIdentifier == id })
            try requireTap(field, in: window)
        }
        let row = try #require(allViews(in: picker.view).compactMap { $0 as? ShareTargetRow }
            .first { $0.targetID == "profile-agent-1" })
        try requireTap(row, in: window)
        row.sendActions(for: .touchUpInside)
        #expect(model.isPicked("profile-agent-1"))
        try await Task.sleep(for: .milliseconds(30))
        try requireTap(try #require(allViews(in: navigation.view).first { $0 is ShareSendControl }), in: window)
        let scroll = try #require(allViews(in: picker.view).compactMap { $0 as? UIScrollView }
            .first { $0.contentSize.height > $0.bounds.height })
        #expect(abs(scroll.convert(scroll.bounds, to: window).maxY - window.bounds.maxY) < 1)
        let rows = allViews(in: scroll).compactMap { $0 as? ShareTargetRow }
        try #require(rows.count == 20)
        var checked = Set<String>()
        let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        let start = -scroll.adjustedContentInset.top
        for offset in Array(stride(from: start, to: end, by: 300)) + [end] {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            window.layoutIfNeeded()
            let visible = scroll.convert(scroll.bounds, to: window).inset(by: scroll.adjustedContentInset)
            for row in rows {
                let point = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: window)
                guard visible.contains(point), let id = row.targetID else { continue }
                try requireTap(row, in: window)
                checked.insert(id)
            }
        }
        #expect(checked.count == rows.count)
    }

    @Test func typingDoesNotResignOrReparentNoteSearchOrRefusedDraft() async throws {
        for input in ["share-note", "share-search", "draft"] {
            let (model, folder) = try fixture()
            defer { try? FileManager.default.removeItem(at: folder) }
            if input == "draft" { model.refusedDraft = "Draft: " }
            let picker = SharePickerController(model: model, picture: { _ in nil }, onCancel: {}, onSend: {})
            let window = try host(picker.inNavigationController())
            defer { window.isHidden = true; window.rootViewController = nil }
            try await Task.sleep(for: .milliseconds(120))
            let field = try #require(allViews(in: picker.view).first { view in
                if input == "draft" { return (view as? UITextView)?.text == "Draft: " }
                return view.accessibilityIdentifier == input
            })
            try requireTap(field, in: window)
            let parent = try #require(field.superview)
            if let path = ProcessInfo.processInfo.environment["ALFONSO_SHARE_KEYBOARD_REVIEW_DIR"] {
                let review = URL(fileURLWithPath: path)
                try Data().write(to: review.appendingPathComponent("\(input).ready"), options: .atomic)
                let typed = review.appendingPathComponent("\(input).typed").path
                for _ in 0..<900 {
                    if FileManager.default.fileExists(atPath: typed) { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                try #require(FileManager.default.fileExists(atPath: typed), "No software-keyboard input for \(input)")
                #expect(field.isFirstResponder)
                #expect(field.superview === parent)
                let text = input == "share-note" ? model.note : input == "share-search" ? model.query : model.refusedDraft ?? ""
                // The note starts a sentence. Search disables capitalization,
                // and the refused draft already has text before the insertion point.
                let expected = switch input {
                case "share-note": "A new note"
                case "share-search": "a new note"
                default: "Draft: a new note"
                }
                #expect(text == expected)
                continue
            }
            try #require(field.becomeFirstResponder())
            if let textView = field as? UITextView {
                textView.selectedRange = NSRange(location: textView.text.utf16.count, length: 0)
            }
            let keyboard = try #require(field as? UIKeyInput)
            for character in "A new note" {
                keyboard.insertText(String(character))
                (field as? UITextField)?.sendActions(for: .editingChanged)
                try await Task.sleep(for: .milliseconds(20))
                #expect(field.isFirstResponder)
                #expect(field.superview === parent)
                #expect(field.window === window)
            }
            #expect((input == "share-note" ? model.note : input == "share-search" ? model.query : model.refusedDraft) ==
                    (input == "draft" ? "Draft: A new note" : "A new note"))
            if input == "draft" {
                for _ in "Draft: A new note" { keyboard.deleteBackward() }
                try await Task.sleep(for: .milliseconds(50))
                window.layoutIfNeeded()
                #expect(model.refusedDraft == "")
                #expect(field.isFirstResponder)
                #expect(allViews(in: field).compactMap { $0 as? UILabel }.contains { $0.text == "Share text" && !$0.isHidden })
            }
        }
    }

    @Test func changingTextSizeRelaysOutTheVisiblePickerAndConfirmation() async throws {
        let (model, folder) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        model.toggle("profile-agent-1")
        let shares = model.plannedShares()
        let picker = SharePickerController(model: model, picture: { _ in nil }, onCancel: {}, onSend: {})
        let window = try host(picker.inNavigationController())
        defer { window.isHidden = true; window.rootViewController = nil }
        window.traitOverrides.preferredContentSizeCategory = .large
        model.sendingStarted()
        try await Task.sleep(for: .milliseconds(100))
        let note = try #require(allViews(in: picker.view).compactMap { $0 as? UITextView }
            .first { $0.accessibilityIdentifier == "share-note" })
        let progress = try #require(allViews(in: picker.view).compactMap { $0 as? UILabel }
            .first { $0.text == model.sendingLine })
        let noteHeight = note.bounds.height
        let progressHeight = progress.bounds.height
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        #expect(note.bounds.height > noteHeight)
        #expect(progress.bounds.height > progressHeight)
        #expect(note.window === window)
        model.finish(shares, results: [try #require(shares.first?.item.id): .willSend])
        try await Task.sleep(for: .milliseconds(100))
        let confirmation = try #require(allViews(in: picker.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "share-success-line" })
        let confirmationHeight = confirmation.bounds.height
        window.traitOverrides.preferredContentSizeCategory = .large
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        #expect(confirmation.bounds.height < confirmationHeight)
        #expect(confirmation.window === window)
    }

    private func fixture() throws -> (ShareSheetModel, URL) {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try ShareProfileLaunchFixture.targets.save(to: folder)
        return (ShareSheetModel(content: SharedContent(text: "This is the share."), root: folder), folder)
    }

    private func host(_ controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    private func allViews(in view: UIView) -> [UIView] { [view] + view.subviews.flatMap { allViews(in: $0) } }

    private func requireTap(_ view: UIView, in window: UIWindow) throws {
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: window)
        let hit = try #require(window.hitTest(point, with: nil))
        #expect(hit === view || hit.isDescendant(of: view),
                "\(view.accessibilityIdentifier ?? view.accessibilityLabel ?? "draft") is covered at \(point)")
    }
}
