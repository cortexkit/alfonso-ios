import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Hosts the production card, including its native secure field, at phone width.
/// TEST_RUNNER_MOCK_RENDER_DIR keeps the ten light/dark review images.
@MainActor @Suite(.serialized)
struct SealedTextRenderTests {
    private func host(_ page: ElicitationScreen, style: UIUserInterfaceStyle = .light) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 1_300)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = page
        window.makeKeyAndVisible()
        return window
    }

    private func field(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        return view.subviews.lazy.compactMap { field(in: $0) }.first
    }

    @Test func emptyFilledOverLimitUnreadableAndSettledInLightAndDark() async throws {
        for name in ["empty", "filled", "over-limit", "unreadable", "settled"] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                var wire = try SealedTextSamples.card(name == "settled" ? "phone-read-back-reply" : "phone-card-reply", live: true)
                wire["title"] = "Type the password for sudo on home-mac?"
                wire["prompt"] = "Runs as root, outside AFT's sandbox."
                wire["target"] = ["kind": "machine", "label": "home-mac"]
                wire["facts"] = [
                    ["label": "Command", "value": "sudo mkdir -p /opt/example"],
                    ["label": "Folder", "value": "/Users/root/example"],
                    ["label": "Agent", "value": "PINE"],
                    ["label": "The agent says", "value": "Create the deployment folder."],
                    ["label": "The agent expects", "value": "The deployment folder exists."],
                    ["label": "The agent says it can be undone", "value": "yes"],
                ]
                var input = try SealedTextSamples.input()
                input["label"] = "Password for root on home-mac"
                wire["inputs"] = [input]
                wire["options"] = [
                    ["id": "allow_once", "label": "Send", "effect": "grant"],
                    ["id": "deny", "label": "Decline", "effect": "decline"],
                ]
                if name == "unreadable" { wire["inputs"] = [["kind": "unknown"]] }
                let record = try ElicitationRecord(wire: wire)
                let client = ScriptedConsentClient()
                await client.setGet(ConsentFixture.data(wire))
                let store = ElicitationStore(client: client)
                await store.loadRecord(id: record.id)
                let entry = SealedTextEntry()
                let page = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], factsExpanded: true, sealedText: entry)
                let window = try host(page, style: style)
                defer { window.isHidden = true }
                try #require(await WatchTestSupport.eventually { store.desk.showing.page?.what != nil })
                window.layoutIfNeeded()
                if ["empty", "filled", "over-limit"].contains(name) {
                    try #require(await WatchTestSupport.eventually { field(in: window) != nil })
                    let field = try #require(field(in: window))
                    if name == "filled" { field.text = "invented-sudo-password" }
                    if name == "over-limit" { field.text = String(repeating: "🔐", count: 17) }
                    field.sendActions(for: .editingChanged)
                    let state = name == "empty" ? "empty" : name == "filled" ? "ready" : "too_long"
                    try #require(await WatchTestSupport.eventually { store.desk.showing.page?.what?.field?.state.rawValue == state })
                    #expect(field.isSecureTextEntry)
                    #expect(field.borderStyle == .none)
                    #expect(field.placeholder == "Type it here")
                    #expect(field.backgroundColor == .clear)
                    #expect(field.textColor == AgentPagePalette.UIColors.ink)
                    #expect(field.tintColor == AgentPagePalette.UIColors.ink)
                    #expect(field.font?.fontDescriptor.object(forKey: .textStyle) as? String == UIFont.TextStyle.body.rawValue)
                    #expect(field.adjustsFontForContentSizeCategory)
                    #expect(field.text == entry.text)
                    let bounds = field.convert(field.bounds, to: window)
                    #expect(bounds.minX >= 0 && bounds.maxX <= window.bounds.width)
                    #expect(field.autocorrectionType == .no)
                    #expect(field.spellCheckingType == .no)
                    #expect(field.smartQuotesType == .no)
                    #expect(field.smartDashesType == .no)
                    #expect(field.smartInsertDeleteType == .no)
                    #expect(field.textContentType == nil)
                    #expect(field.accessibilityLabel == "Password for root on home-mac")
                    #expect(field.rightView == nil)
                } else {
                    #expect(field(in: window) == nil)
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 3
                let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                #expect(png.count > 10_000)
                let env = ProcessInfo.processInfo.environment
                if let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty {
                    let folder = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let file = folder.appendingPathComponent("sealed-text-\(name)-\(style == .dark ? "dark" : "light").png")
                    try png.write(to: file, options: .atomic)
                    print("sealed text render: \(file.path)")
                }
            }
        }
    }

    /// Without room for the keyboard, Send lay below it and no scrolling brought it up.
    @Test func theKeyboardGoesAwayAndNeverCoversTheButtons() async throws {
        let wire = try SealedTextSamples.card(live: true)
        let record = try ElicitationRecord(wire: wire)
        let client = ScriptedConsentClient()
        await client.setGet(ConsentFixture.data(wire))
        let store = ElicitationStore(client: client)
        await store.loadRecord(id: record.id)
        let entry = SealedTextEntry()
        let screen = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], factsExpanded: true, sealedText: entry)
        let window = try host(screen)
        window.frame.size.height = 600
        defer { window.isHidden = true }
        try #require(await WatchTestSupport.eventually { field(in: window) != nil })
        let nativeField = try #require(field(in: window))
        window.layoutIfNeeded()
        var above = nativeField.superview
        while let view = above, !(view is ApprovalPageView) { above = view.superview }
        let page = try #require(above as? ApprovalPageView)
        #expect(page.keyboardDismissMode == .interactive)
        #expect(nativeField.returnKeyType == .done)

        #expect(nativeField.becomeFirstResponder())
        func moveKeyboard(to top: CGFloat) {
            let frame = window.convert(CGRect(x: 0, y: top, width: 402, height: 300), to: window.screen.coordinateSpace)
            NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                                            userInfo: [UIResponder.keyboardFrameEndUserInfoKey: frame, UIResponder.keyboardAnimationDurationUserInfoKey: 0.0])
        }
        moveKeyboard(to: 300)
        #expect(page.contentInset.bottom == 300)
        #expect(nativeField.convert(nativeField.bounds, to: window).maxY <= 300)
        // Scrolled to its end, the page has its last line above the keyboard.
        let end = page.contentSize.height + page.contentInset.bottom - page.bounds.height
        #expect(page.convert(CGPoint(x: 0, y: page.contentSize.height), to: window).y + page.contentOffset.y - end <= 300.5)

        nativeField.text = "invented"
        nativeField.sendActions(for: .editingChanged)
        #expect(nativeField.delegate?.textFieldShouldReturn?(nativeField) == true)
        #expect(!nativeField.isFirstResponder)
        #expect(entry.text == "invented")
        moveKeyboard(to: 600)
        #expect(page.contentInset.bottom == window.safeAreaInsets.bottom)
    }

    @Test func withdrawalSettlementAndLeavingScreenWipeTheNativeField() async throws {
        for end in ["withdrawn", "answered", "leave-screen"] {
            let wire = try SealedTextSamples.card(live: true)
            let record = try ElicitationRecord(wire: wire)
            let client = ScriptedConsentClient()
            await client.setGet(ConsentFixture.data(wire))
            let store = ElicitationStore(client: client)
            await store.loadRecord(id: record.id)
            let entry = SealedTextEntry()
            let window = try host(ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], factsExpanded: true, sealedText: entry))
            defer { window.isHidden = true }
            try #require(await WatchTestSupport.eventually { field(in: window) != nil })
            let nativeField = try #require(field(in: window))
            nativeField.text = "invented"
            nativeField.sendActions(for: .editingChanged)
            try #require(entry.text == "invented")
            if end == "leave-screen" {
                window.rootViewController = UIViewController()
            } else {
                var settled = wire; settled["state"] = end
                if end == "answered" {
                    settled["input_supplied"] = true
                    settled["answeredChoiceId"] = "allow_once"
                }
                await client.setGet(ConsentFixture.data(settled))
                await store.refresh()
            }
            #expect(await WatchTestSupport.eventually { entry.text.isEmpty && nativeField.text == "" }, "\(end) kept the field")
            #expect(entry.text.isEmpty, "\(end) retained the value")
            #expect(nativeField.text == "", "\(end) retained native text")
        }
    }

    @Test func expiryWipesTheNativeField() async throws {
        let phone = try ApprovalPageTestsHelpers.Phone(ConsentFixture.data(SealedTextSamples.card()))
        let window = UIWindow(frame: .init(x: 0, y: 0, width: 402, height: 874))
        defer { window.isHidden = true }
        try await AppearanceProbe().show(ApprovalCardTestHost(phone.view), in: window)
        let nativeField = try #require(field(in: window))
        nativeField.text = "invented"
        nativeField.sendActions(for: .editingChanged)
        #expect(phone.page?.what?.field?.state == .ready)
        phone.advance(61_000)
        // The computer still has the request open here, so the page keeps a field, and it's empty.
        #expect(await WatchTestSupport.eventually { nativeField.text == "" })
        #expect(phone.page?.what?.field?.cleared == true)
    }
}
