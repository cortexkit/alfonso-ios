import Testing
import UIKit
@testable import Alfonso

/// Asks and approval cards opened from the home screen's attention list
/// fill that sheet, under its drag handle, so the header starts lower there
/// than full screen, where the status bar
/// above the page leaves that room.
@MainActor
struct AttentionSheetPageTests {
    @Test func theAskPagesBarStartsBelowASheetsHandle() {
        func geometry(_ underHandle: Bool) -> (top: CGFloat, height: CGFloat) {
            let bar = AskPageHeader(underSheetHandle: underHandle, close: {})
            bar.frame = CGRect(x: 0, y: 0, width: 402, height: bar.contentHeight)
            bar.layoutIfNeeded()
            return (bar.closeButton.frame.minY, bar.bounds.height)
        }
        let underHandle = geometry(true)
        let fullScreen = geometry(false)
        #expect(underHandle.top == 20 && fullScreen.top == 6)
        #expect(underHandle.height - fullScreen.height == underHandle.top - fullScreen.top)
    }

    /// The sheet tells both kinds of page it opens, asks and approval cards,
    /// that they sit under its handle. The wiring is in its page factories, so
    /// its source is read; first on a sample that leaves one page out, to show
    /// the check would catch it.
    @Test func theBellsSheetTellsEveryPageItOpens() throws {
        func wired(_ ask: String, _ approval: String) -> Bool {
            ask.contains("underSheetHandle: true") && approval.contains("underSheetHandle: true")
        }
        let marker = "underSheetHandle: true"
        #expect(wired("underSheetHandle: true", marker))
        #expect(!wired("underSheetHandle: true", "ElicitationScreen(store: store)"))
        #expect(!wired("AskRecordScreen(engine: engine)", marker))

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let sheet = try String(contentsOf: root.appendingPathComponent("Alfonso/Navigation/AttentionSheetController.swift"), encoding: .utf8)
        let ask = try #require(sheet.range(of: "case .ask(let ask):"))
        let approval = try #require(sheet.range(of: "case .elicitation(let elicitation):"))
        let next = try #require(sheet.range(of: "target.controller = page"))
        let approvalBranch = String(sheet[approval.lowerBound..<next.lowerBound])
        #expect(wired(String(sheet[ask.lowerBound..<approval.lowerBound]), approvalBranch))
        #expect(!approvalBranch.contains("verifiedComputerID:"))
    }

    @Test func approvalSheetInTheBellReceivesSceneState() async throws {
        let app = try #require(UIApplication.shared.delegate as? PushAppDelegate)
        let client = ScriptedConsentClient()
        var wire = ConsentFixture.record()
        wire[ElicitationWireKeys.kind] = ElicitationWireKeys.kindSecretUse
        await client.setGet(ConsentFixture.data(wire))
        let environment = app.environment
        let activity = UserActivityMonitor()
        let bell = AttentionSheetController(model: AttentionModel(), environment: environment,
                                            activity: activity, sceneState: .foregroundActive)
        var sleeps = 0
        var cancelled = 0
        let clock: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_700_000_100) }
        let page = ElicitationScreen(elicitationID: "eli_1", store: ElicitationStore(client: client, now: clock),
             clock: clock,
            underSheetHandle: true, sleep: { _ in
                sleeps += 1
                do { try await Task.sleep(for: .seconds(60)) }
                catch { cancelled += 1 }
            })
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        bell.setViewControllers([UIViewController(), page], animated: false)
        window.rootViewController = bell
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        try #require(await WatchTestSupport.eventually { sleeps == 1 })
        bell.setSceneState(.background)
        try #require(await WatchTestSupport.eventually { cancelled == 1 })
        #expect(sleeps == 1)
        bell.setSceneState(.foregroundActive)
        #expect(await WatchTestSupport.eventually { sleeps == 2 })
    }
}
