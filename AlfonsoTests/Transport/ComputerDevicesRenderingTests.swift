import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ComputerDevicesRenderingTests {
    @Test func nothingMovesWhenTheComputerSaysHowItIsConnected() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let model = ComputersModel(), answer = ConnectionLatch()
        model.update([.init(key: "home", name: "Studio", state: .answering, agentCount: 1)])
        let page = ComputerScreen(computerKey: "home", model: model, attention: AttentionModel(), readSnapshot: {
            await answer.wait()
            return .init(isReady: true, connectedVia: .lanDirect)
        }, canRemove: { true }, appAttestSupported: false)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = page
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        func top(_ start: String) -> CGFloat? {
            window.layoutIfNeeded()
            func labels(_ view: UIView) -> [UILabel] { view.subviews.flatMap { [$0 as? UILabel].compactMap(\.self) + labels($0) } }
            return labels(window).first { $0.text?.hasPrefix(start) == true }.map { $0.convert($0.bounds, to: window).minY }
        }

        let before = try #require(top("When this is off"))
        #expect(top("Local network") == nil)
        await answer.release()
        try #require(await WatchTestSupport.eventually { top("Local network") != nil })
        #expect(top("When this is off") == before)
    }

    @Test func rendersListOfflineCheckedQuestionAndOutcome() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = try TestRenders.folder("computer-devices")
        for (appearance, category, suffix) in [
            (UIUserInterfaceStyle.light, UIContentSizeCategory.large, "light"),
            (.dark, .large, "dark"), (.light, .accessibilityExtraExtraExtraLarge, "axxxl"),
        ] {
            let body = try DevicePageRecording.body(DevicePageRecording.unpair, 2) { page in
                var rows = page["devices"] as? [[String: Any]] ?? []
                rows[0]["name"] = "The phone that used to sit in the studio upstairs"
                page["devices"] = rows
                page["main"] = ["fingerprint": DevicePageRecording.computer]
            }
            let computer = DevicePageTestComputer(page: body)
            let signer = try SecretSoftwareSigner(seed: Data(repeating: 3, count: 32))
            let visit = ComputerDevicesVisit(computerID: "test", fingerprint: DevicePageRecording.computer, name: "Studio", client: computer,
                phone: { DevicePageRecording.phone }, languages: ["en"], signingKey: { _ in signer })
            let model = ComputersModel()
            model.update([.init(key: "home", name: "Studio", state: .answering, agentCount: 1)])
            let page = ComputerScreen(computerKey: "home", model: model, attention: AttentionModel(), canRemove: { true },
                                      appAttestSupported: false, devices: visit)
            let window = UIWindow(windowScene: scene)
            window.frame = scene.screen.bounds
            window.overrideUserInterfaceStyle = appearance
            window.traitOverrides.preferredContentSizeCategory = category
            window.rootViewController = page
            window.makeKeyAndVisible()
            defer { window.isHidden = true; window.rootViewController = nil }
            window.layoutIfNeeded()
            try #require(await WatchTestSupport.eventually { visit.section?.rows.first?.button?.key != nil })
            window.layoutIfNeeded()
            try capture(window, page: page, named: "list-\(suffix)", folder: folder)

            await computer.setSession(nil)
            try #require(await WatchTestSupport.eventually { visit.section?.rows.first?.button?.key == nil && visit.section?.rows.isEmpty == false })
            try capture(window, page: page, named: "not-connected-\(suffix)", folder: folder)

            await computer.setSession(20)
            try #require(await WatchTestSupport.eventually { visit.section?.rows.first?.button?.key != nil })
            let target = try #require(visit.section?.rows.first { $0.id == DevicePageRecording.target })
            visit.press(try #require(target.button?.key), row: .device(target.id))
            let question = try #require(visit.confirmation)
            try #require(await WatchTestSupport.eventually { page.presentedViewController is PaperConfirmationController })
            try await Task.sleep(for: .milliseconds(350))
            let questionWords = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
            #expect(questionWords.contains { $0.contains("can approve requests on this computer") })
            try save(UIKitComparison.capture(window), named: "checked-question-\(suffix)", folder: folder)

            page.dismiss(animated: false)
            await computer.result(.lost)
            visit.confirm(question.ticket, yes: true)
            try #require(await WatchTestSupport.eventually { visit.outcome != nil && page.presentedViewController == nil })
            try capture(window, page: page, named: "outcome-\(suffix)", folder: folder)
        }
    }

    private func capture(_ window: UIWindow, page: ComputerScreen, named: String, folder: URL?) throws {
        page.refresh()
        window.layoutIfNeeded()
        let scroll = page.scroll
        let bottom = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        window.layoutIfNeeded()
        let labels = WindowAccessibilityTree.elements(in: window).compactMap(\.accessibilityLabel)
        if named.hasPrefix("outcome") { #expect(labels.contains("It isn’t known whether this worked.")) }
        else if !named.hasSuffix("axxxl") { #expect(labels.contains("Devices")) }
        try save(UIKitComparison.capture(window), named: named, folder: folder)
    }

    private func save(_ captured: UIKitComparison.Capture, named: String, folder: URL?) throws {
        #expect(!captured.png.isEmpty)
        guard let folder else { return }
        try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(captured.png, named: named)
        try captured.writeAccessibility(to: folder, named: named)
    }
}
