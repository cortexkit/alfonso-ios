import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// Renders the original phone replies at the time the requests were filed.
@MainActor
@Suite(.serialized)
struct ElicitationLocalSecretServedV13RenderTests {
    @Test func servedCardsInLightAndDark() async throws {
        for name in LocalSecretServedV13Samples.all + [LocalSecretServedV13Samples.worker] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let (store, record) = try await LocalSecretServedV13Samples.loaded(name)
                store.secretUseModel(for: record).ownerCheck = .faceID
                let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 390, height: 1_900)
                window.overrideUserInterfaceStyle = style
                let screen = ElicitationScreen(
                    elicitationID: record.id, store: store, computerNames: ["Studio"], directory: ChoicePhone.directory(["agent-A": "Build coordinator"]),
                    clock: { LocalSecretServedV13Samples.now }, factsExpanded: true,
                    sleep: { _ in try? await Task.sleep(for: .seconds(60)) })
                window.rootViewController = screen
                window.makeKeyAndVisible()
                defer { window.isHidden = true }
                let expectedHeading: String
                if record.isSecretUse {
                    let items = SecretUseCard.items(record, members: store.secretVaultMembers)
                    let local = try #require(items.first?.statement?.localUse)
                    expectedHeading = local.title(computer: "Studio")
                    #expect(store.secretUseModel(for: record).allowBlocker(
                        record, items: items, nowMillis: LocalSecretServedV13Samples.filedAt) == nil)
                } else {
                    expectedHeading = record.prompt
                }
                #expect(await WatchTestSupport.eventually {
                    SecretUseSamples.accessibilityLabels(in: window).contains(expectedHeading)
                })
                if record.sealedTextInput != nil { try #require(await WatchTestSupport.eventually { secureField(in: window) != nil }) }
                window.layoutIfNeeded()
                let labels = SecretUseSamples.accessibilityLabels(in: window)
                let visible = (labels + nativeText(in: window)).joined(separator: "\n")
                #expect(labels.contains("Expires in 10 min"))
                #expect(!visible.contains(SecretUseCard.unreadableLine))
                if record.isSecretUse {
                    let allow = try #require(accessibilityElement(named: "Verify it’s you to approve", in: window))
                    #expect(allow.accessibilityTraits.contains(.button))
                    #expect(!allow.accessibilityTraits.contains(.notEnabled))
                    #expect(labels.contains("Decline"))
                    let local = try #require(SecretUseCard.items(record, members: store.secretVaultMembers).first?.statement?.localUse)
                    for fact in local.factLines { #expect(visible.contains(fact)) }
                    for claim in local.agentLines { #expect(visible.contains(claim)) }
                    if name == LocalSecretServedV13Samples.worker {
                        #expect(labels.contains("Build coordinator asks"))
                        #expect(labels.contains("A worker asked: ‹Update packages›."))
                        #expect(visible.contains("A worker"))
                        #expect(!visible.contains("No Fonso was named"))
                        #expect(!visible.contains("The request calls itself"))
                    }
                    if local.program == "ssh" {
                        #expect(local.agentLines.isEmpty)
                        #expect(!visible.contains("The Fonso says"))
                    }
                    #expect(secureField(in: window) == nil)
                } else {
                    for fact in record.facts { #expect(visible.contains(fact.label) && visible.contains(fact.value)) }
                    if name == "sudo-typed" { #expect(labels.filter { $0 == "The Fonso says" }.count == 1) }
                    if let input = record.sealedTextInput {
                        let field = try #require(secureField(in: window))
                        #expect(field.isSecureTextEntry)
                        #expect(field.isEnabled)
                        #expect(field.accessibilityLabel == input.label)
                        #expect(field.text?.isEmpty == true)
                        #expect(labels.contains(try #require(record.title)))
                        let bounds = field.convert(field.bounds, to: window)
                        #expect(bounds.minX >= 0 && bounds.maxX <= window.bounds.width)
                    } else {
                        #expect(secureField(in: window) == nil)
                        // A question that fits two headline lines stands alone;
                        // a longer prompt goes under the title in body text.
                        let prompt = try #require(approvalPrompt(in: window))
                        #expect(labels.contains(try #require(record.title)) == prompt.showsTitle)
                    }
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                #expect(png.count > 10_000, "\(name) drew almost nothing")
                let environment = ProcessInfo.processInfo.environment
                if let path = environment["LOCAL_SECRET_RENDER_DIR"] ?? environment["TEST_RUNNER_LOCAL_SECRET_RENDER_DIR"], !path.isEmpty {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let file = directory.appendingPathComponent("served-\(name)-\(style == .dark ? "dark" : "light").png")
                    try png.write(to: file, options: .atomic)
                    print("served v1.3 local-secret render: \(file.path)")
                }
            }
        }
    }

    private func secureField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        return view.subviews.lazy.compactMap { secureField(in: $0) }.first
    }

    /// The command is a selectable UITextView, whose text is not an accessibility label.
    private func approvalPrompt(in view: UIView) -> ApprovalPrompt? {
        (view as? ApprovalPrompt) ?? view.subviews.lazy.compactMap { approvalPrompt(in: $0) }.first
    }

    private func nativeText(in view: UIView) -> [String] {
        if let field = view as? UITextView, let text = field.text { return [text] }
        return view.subviews.flatMap { nativeText(in: $0) }
    }

    private func accessibilityElement(named label: String, in root: NSObject) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func find(_ element: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(element)).inserted else { return nil }
            if element.accessibilityLabel == label { return element }
            if let view = element as? UIView {
                for child in view.subviews { if let found = find(child) { return found } }
            }
            let count = element.accessibilityElementCount()
            if count > 0 && count < 1_000 {
                for index in 0..<count {
                    if let child = element.accessibilityElement(at: index) as? NSObject,
                       let found = find(child) { return found }
                }
            }
            return nil
        }
        return find(root)
    }
}
