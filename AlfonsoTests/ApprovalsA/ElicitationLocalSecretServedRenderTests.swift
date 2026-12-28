import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Draws the production card from Cingulate's served `consent.get` response, without changing its fields.
@MainActor
@Suite(.serialized)
struct ElicitationLocalSecretServedRenderTests {
    @Test func existingOrdinaryCardHeaderComparisons() async throws {
        let folder = LocalSecretServedSamples.folder.deletingLastPathComponent().appendingPathComponent("consent-phone-v1")
        for name in ["flow-install", "browser", "package"] {
            let bytes = try Data(contentsOf: folder.appendingPathComponent(name + "-get-pending.json"))
            for style in [UIUserInterfaceStyle.light, .dark] {
                let client = HeaderServedReplyClient(bytes: bytes)
                let store = ElicitationStore(client: client)
                let id = name == "browser" ? "el_3" : "el_1"
                let record = try #require(await store.loadRecord(id: id))
                #expect(!record.isSecretUse && !record.isConfigPlan && !record.isFlowInstallSecrets)
                _ = try await drawHeaderComparison(store: store, record: record, name: "existing-" + name, style: style)
            }
        }
    }

    @Test func ordinaryAndTypedCardsInLightAndDark() async throws {
        for name in LocalSecretServedSamples.ordinary {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let (store, record) = try await LocalSecretServedSamples.loaded(name)
                let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 390, height: 1_900)
                window.overrideUserInterfaceStyle = style
                let host = ElicitationScreen(elicitationID: record.id, store: store, computerNames: ["Studio"], factsExpanded: true)
                window.rootViewController = host
                window.makeKeyAndVisible()
                defer { window.isHidden = true }
                try await Task.sleep(for: .milliseconds(400))
                window.layoutIfNeeded()
                if let input = record.sealedTextInput {
                    let hasField = await WatchTestSupport.eventually { secureField(in: window) != nil }
                    try #require(hasField, "\(UIKitComparison.visibleTexts(in: window))")
                    let field = try #require(secureField(in: window))
                    #expect(field.isSecureTextEntry)
                    #expect(field.accessibilityLabel == input.label)
                    #expect(field.text?.isEmpty == true)
                    let bounds = field.convert(field.bounds, to: window)
                    #expect(bounds.minX >= 0 && bounds.maxX <= window.bounds.width)
                } else {
                    #expect(secureField(in: window) == nil)
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                #expect(png.count > 10_000, "\(name) drew almost nothing")
                let environment = ProcessInfo.processInfo.environment
                if let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let file = directory.appendingPathComponent("served-\(name)-\(style == .dark ? "dark" : "light").png")
                    try png.write(to: file, options: .atomic)
                    print("served local-secret render: \(file.path)")
                }
            }
        }
    }

    private func secureField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField { return field }
        return view.subviews.lazy.compactMap { secureField(in: $0) }.first
    }

    private func drawHeaderComparison(
        store: ElicitationStore, record: ElicitationRecord, name: String, style: UIUserInterfaceStyle
    ) async throws -> [String] {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 1_300)
        window.overrideUserInterfaceStyle = style
        let phone = try ApprovalPageTestsHelpers.Phone(record)
        let host = ApprovalCardTestHost(phone.view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try #require(await WatchTestSupport.eventually {
            SecretUseSamples.accessibilityLabels(in: window).contains(record.prompt)
        })
        window.layoutIfNeeded()
        let labels = SecretUseSamples.accessibilityLabels(in: window)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(png.count > 10_000)
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
            try png.write(to: file, options: .atomic)
            print("header comparison render: \(file.path)")
        }
        return labels
    }
}

private actor HeaderServedReplyClient: ManagementClient {
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try FedManagementClient.decodeReply(body: bytes, method: method)
    }
}
