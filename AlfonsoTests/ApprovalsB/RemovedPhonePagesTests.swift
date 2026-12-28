import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The sheet that asks before a phone removes itself, and the sign-in page
/// afterwards.
@MainActor @Suite(.serialized)
struct RemovedPhonePagesTests {
    private static let one = AccountLosses(lost: [.message(to: "Moss", text: "The bridge is closed until Friday, so take the long way", files: 0)])
    private static let some = AccountLosses(lost: [
        .message(to: "Moss", text: "The bridge is closed until Friday, so take the long way", files: 0),
        .draft(to: "Juniper", text: "Please book the hall for the 9th.", files: 0), .answer,
    ], onTheWay: [.approval, .approval, .answer])
    private static let many = AccountLosses(
        lost: (1...30).map { .message(to: "Moss", text: "Message number \($0) about the bridge", files: 0) } + [.voiceMessages(2)],
        onTheWay: [.approval, .approval, .answer, .notes(to: "Juniper", count: 3), .creatingRoom, .creatingRoom])

    // MARK: The sheet

    @Test func theSheetGrowsWithItsListAndKeepsItsHeightWithoutOne() throws {
        func height(_ losses: AccountLosses) throws -> CGFloat { try withSheet(losses) { $0.neededHeight } }
        #expect(try height(AccountLosses()) == 300, "as it was before it had a list")
        #expect(try height(Self.some) > height(Self.one))
        #expect(try height(Self.many) > 700)
    }

    @Test(arguments: [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func aFullSheetScrollsItsListAndKeepsItsButtons(_ category: UIContentSizeCategory) throws {
        try withSheet(Self.many, category: category) { sheet in
            let scroll = try #require(sheet.view.subviews.compactMap { $0 as? UIScrollView }.first)
            #expect(scroll.frame.height > 60 && scroll.contentSize.height > scroll.frame.height)
            // The list fades out only at the end where it goes on.
            let fades = sheet.view.subviews.compactMap { $0 as? PaperScrollFade }
            #expect(fades.map(\.alpha) == [0, 1])
            scroll.contentOffset.y = scroll.contentSize.height - scroll.bounds.height
            #expect(fades.map(\.alpha) == [1, 0])
            let buttons = sheet.view.subviews.compactMap { $0 as? DeviceApprovalCapsule }
            #expect(buttons.map(\.accessibilityLabel) == ["Remove this phone", "Keep it"])
            for button in buttons {
                #expect(button.frame.minY >= scroll.frame.maxY && button.frame.maxY <= sheet.view.bounds.maxY)
                #expect(button.frame.height >= (button.titleLabel?.font.lineHeight ?? 0))
            }
            let words = words(in: sheet.view)
            #expect(words.contains("Remove this phone from your account?"))
            #expect(words.count { $0.hasPrefix("To Moss: Message number") } == 30, "every one is listed")
            #expect(words.contains("2 voice messages that aren't text yet"))
        }
    }

    @Test func nothingToLoseShowsNoBox() throws {
        let words = try withSheet(AccountLosses()) { words(in: $0.view) }
        #expect(words.filter { $0 != "Remove this phone" && $0 != "Keep it" } == [
            "Remove this phone from your account?", "It stops getting asks and notifications until it's added again.",
        ])
    }

    // MARK: The sign-in page

    @Test func theCardStandsAboveTheFirstSentence() throws {
        let gate = removedGate(.removedElsewhere, .init(messages: 2))
        let boxes = signIn(gate).render(width: 370, category: .large)
        #expect(words(in: boxes[0].make()) == [
            "This phone was removed from your account on another device. Not sent, and now lost: 2 messages."])
        #expect(words(in: boxes[1].make()).first?.hasPrefix("Sign in the same way") == true)
        #expect(signIn(AccountDeletionGate(defaults: MemorySettings())).render(width: 370, category: .large).count == boxes.count - 1)
    }

    @Test func theCardGoesWithTheFirstPressOnAWayToSignIn() async throws {
        let gate = removedGate(.removedHere, .init(messages: 1))
        let page = signIn(gate)
        let navigation = UINavigationController(rootViewController: page)
        navigation.setNavigationBarHidden(true, animated: false)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        try await AppearanceProbe.withWindow(in: scene, make: { navigation }) { _, _ in
            @MainActor func card() -> Bool { words(in: page.view).contains { $0.hasPrefix("This phone was removed") } }
            // Only on the top page: the one below has a hidden "Back" of its own.
            @MainActor func control(_ label: String) -> UIControl? {
                navigation.topViewController?.viewIfLoaded.map(controls(in:))?.first { $0.accessibilityLabel == label && $0.isEnabled }
            }
            try await readTestProgress("the page didn't appear") { card() && control("Sign in with email") != nil }
            #expect(gate.removalToShow != nil, "looking at the page doesn't take the card away")

            try #require(control("Sign in with email")).sendActions(for: .touchUpInside)
            #expect(gate.removalToShow == nil)
            try await readTestProgress("the email page didn't open") {
                navigation.viewControllers.count == 2 && navigation.transitionCoordinator == nil && control("Back") != nil
            }
            try #require(control("Back")).sendActions(for: .touchUpInside)
            try await readTestProgress("the card came back") { navigation.viewControllers.count == 1 && !card() }
        }
    }

    // MARK: Pictures

    @Test func pictures() async throws {
        guard let folder = try TestRenders.folder("removed-phone") else { return }
        let looks: [(String, UIUserInterfaceStyle, UIContentSizeCategory)] = [
            ("light", .light, .large), ("dark", .dark, .large), ("largest-text", .light, .accessibilityExtraExtraExtraLarge),
        ]
        let renders = AccountDeletionRenderTests()
        for (look, style, category) in looks {
            for (name, losses) in [("nothing", AccountLosses()), ("one", Self.one), ("some", Self.some), ("many", Self.many)] {
                let host = UIViewController()
                host.view.backgroundColor = PaperPalette.paper
                try await renders.draw("sheet-\(name)-\(look)", page: host, style: style, category: category, into: folder) { page in
                    await withCheckedContinuation { continuation in
                        page.present(RemoveThisPhoneSheet(losses: losses, confirm: {}), animated: false) { continuation.resume() }
                    }
                }
            }
            for (name, reason) in [("removed-here", AccountDeletionGate.Reason.removedHere), ("removed-elsewhere", .removedElsewhere)] {
                let gate = removedGate(reason, .init(messages: 2, answers: reason == .removedHere ? 1 : 0))
                try await renders.draw("sign-in-\(name)-\(look)", page: signIn(gate), style: style, category: category, into: folder)
            }
            try await renders.draw("leaving-failed-\(look)", page: AccountDeletedPage(words: .removed, signIn: {}),
                                   style: style, category: category, into: folder)
        }
    }

    // MARK: Support

    private func withSheet<Result>(_ losses: AccountLosses, category: UIContentSizeCategory = .large,
                                   _ body: (RemoveThisPhoneSheet) throws -> Result) throws -> Result {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 760)
        window.traitOverrides.preferredContentSizeCategory = category
        let sheet = RemoveThisPhoneSheet(losses: losses, confirm: {})
        window.rootViewController = sheet
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        return try body(sheet)
    }

    private func removedGate(_ reason: AccountDeletionGate.Reason, _ losses: AccountLossCounts) -> AccountDeletionGate {
        let gate = AccountDeletionGate(defaults: MemorySettings())
        gate.reportRemoved(reason)
        gate.keepLosses(losses)
        gate.finishSigningOut()
        return gate
    }

    private func signIn(_ gate: AccountDeletionGate) -> PairingSignInController {
        let model = PairingFlowModel(
            enrollmentService: FixtureEnrollmentService(scenario: .enrolled), localNetworkWarmer: FixtureLocalNetworkPermissionWarmer(),
            stateStore: InMemoryPairingStateStore(paired: false), deviceName: "Ada's iPhone")
        model.continueFromWelcome()
        let login = LoginModel(pendingStorage: EnrollFlowHarness.storage(), availability: .all)
        login.useMethodChooserForFirstUse()
        return PairingSignInController(model: model, login: login, removals: gate)
    }

    private func words(in view: UIView) -> [String] {
        ((view as? UILabel)?.text.map { [$0] } ?? []) + view.subviews.flatMap(words(in:))
    }

    private func controls(in view: UIView) -> [UIControl] {
        ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap(controls(in:))
    }
}
