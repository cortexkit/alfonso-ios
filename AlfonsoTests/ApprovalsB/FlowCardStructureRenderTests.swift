import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Full-height images of the shipped card content at phone width. The same
/// views are hosted during tests even when no image output folder is requested.
@MainActor
@Suite(.serialized)
struct FlowCardStructureRenderTests {
    private static var folder: URL? {
        let environment = ProcessInfo.processInfo.environment
        return (environment["MOCK_RENDER_DIR"] ?? environment["TEST_RUNNER_MOCK_RENDER_DIR"])
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    @Test(arguments: ["update", "install", "update-with-warning"])
    func fullHeightCard(_ variant: String) async throws {
        var object = try FlowCardStructureSamples.object(variant == "install" ? "install" : "update")
        if variant == "update" { object.removeValue(forKey: "warnings") }
        let record = try ElicitationRecord(wire: object)
        let store = ElicitationStore(clients: [FlowCardStructureReplayClient(Data())])
        #expect(store.canAnswer(record))
        let phone = try ApprovalPageTestsHelpers.Phone(record, at: 1_800_000_000_000)
        try await render(variant, content: phone.view)
    }


    private func render(_ name: String, content: UIScrollView) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let host = ApprovalCardTestHost(content)
            host.overrideUserInterfaceStyle = style
            let height: CGFloat
            if let card = content as? ApprovalCardBody {
                card.refreshContent()
                height = ceil(card.sizeThatFits(CGSize(width: 402, height: 12_000)).height)
            } else {
                content.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
                content.layoutIfNeeded()
                height = ceil(content.contentSize.height)
            }
            #expect(height > 700 && height < 12_000)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 3
            let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(png.count > 10_000)
            guard let folder = Self.folder else { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(name)-\(style == .dark ? "dark" : "light").png")
            try png.write(to: file, options: .atomic)
            print("flow card structure render: \(file.path)")
        }
    }
}
