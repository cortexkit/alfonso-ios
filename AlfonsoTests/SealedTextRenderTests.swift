import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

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
                    ["label": "Agent", "value": "PLEX"],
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
                if name == "filled" { entry.text = "invented-sudo-password" }
                if name == "over-limit" { entry.text = String(repeating: "🔐", count: 17) }
                let page = ElicitationScreen(elicitationID: record.id, store: store, factsExpanded: true, sealedText: entry)
                let window = try host(page, style: style)
                defer { window.isHidden = true }
                try await Task.sleep(for: .milliseconds(400))
                window.layoutIfNeeded()
                if ["empty", "filled", "over-limit"].contains(name) {
                    let field = try #require(field(in: window))
                    #expect(field.isSecureTextEntry)
                    #expect(field.borderStyle == .none)
                    #expect(field.placeholder == nil)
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

    @Test func withdrawalSettlementAndLeavingScreenWipeTheNativeField() async throws {
        for end in ["withdrawn", "answered", "leave-screen", "list-withdrawal"] {
            let wire = try SealedTextSamples.card(live: true)
            let record = try ElicitationRecord(wire: wire)
            let client = ScriptedConsentClient()
            await client.setGet(ConsentFixture.data(wire))
            let store = ElicitationStore(client: client)
            await store.loadRecord(id: record.id)
            let entry = SealedTextEntry(); entry.text = "invented"
            let window = try host(ElicitationScreen(elicitationID: record.id, store: store, factsExpanded: true, sealedText: entry))
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(150))
            let nativeField = try #require(field(in: window))
            #expect(nativeField.text == "invented")
            if end == "leave-screen" {
                window.rootViewController = UIViewController()
            } else if end == "list-withdrawal" {
                store.apply(page: ElicitationListPage(records: [record], unreadable: []))
                store.apply(page: ElicitationListPage(records: [], unreadable: []))
            } else {
                var settled = wire; settled["state"] = end
                if end == "answered" { settled["input_supplied"] = true }
                await client.setGet(ConsentFixture.data(settled))
                await store.loadRecord(id: record.id)
            }
            try await Task.sleep(for: .milliseconds(150))
            #expect(entry.text.isEmpty, "\(end) retained the value")
            #expect(nativeField.text == "", "\(end) retained native text")
        }
    }

    @Test func expiryWipesTheNativeField() async throws {
        var wire = try SealedTextSamples.card(live: true)
        wire["expiresAtMs"] = Int64(Date().timeIntervalSince1970 * 1_000) + 500
        let record = try ElicitationRecord(wire: wire)
        let client = ScriptedConsentClient()
        await client.setGet(ConsentFixture.data(wire))
        let store = ElicitationStore(client: client)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let entry = SealedTextEntry(); entry.text = "invented"
        let window = try host(ElicitationScreen(elicitationID: record.id, store: store, factsExpanded: true, sealedText: entry))
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(100))
        let nativeField = try #require(field(in: window))
        try await Task.sleep(for: .milliseconds(600))
        #expect(entry.text.isEmpty)
        #expect(nativeField.text == "")
    }
}
