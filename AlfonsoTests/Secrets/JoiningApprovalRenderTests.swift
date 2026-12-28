import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
import SubcFed
@testable import AlfonsoTestSupport

/// Compares the native waiting screen against the original using recorded account replies.
@MainActor
@Suite(.serialized)
struct JoiningApprovalRenderTests {

    /// A request just sent, waiting for another device.
    @Test func freshRequest() async throws {
        let (view, code) = try Self.request(enroll: "joining: enroll", device: "joining")
        let now = deviceApprovalDate(view.createdAtMS).addingTimeInterval(20)
        try await render("01-fresh-request", .make(
            phase: .waiting, notice: nil, view: view, code: code,
            nextPollAt: now.addingTimeInterval(60), clock: Self.clock(now)))
    }

    @Test func lockedWaitShowsOneUnlockNoticeAndNoComparisonOrWithdraw() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let presentation = JoiningApprovalPresentation.gated(locked: true, previous: nil, withdrawFailed: false)
        #expect(presentation.code == nil)
        #expect(presentation.actions.isEmpty)
        try await AppearanceProbe.withWindow(in: scene, category: .large) {
            JoiningApprovalScreen(presentation: presentation)
        } capture: { window, _ in
            let labels = try UIKitComparison.capture(window).accessibility.map(\.label)
            #expect(labels.filter { $0 == "Unlock this phone to continue waiting for approval." }.count == 1)
            #expect(!labels.contains(JoiningApprovalPresentation.withdrawTitle))
            #expect(!labels.contains("CODE"))
        }
    }

    @Test func joiningCodeInstructionFitsAtTheLargestTextSize() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let (view, code) = try Self.request(enroll: "joining: enroll", device: "joining")
        let now = deviceApprovalDate(view.createdAtMS).addingTimeInterval(20)
        try await AppearanceProbe.withWindow(in: scene, category: .accessibilityExtraExtraExtraLarge) {
            JoiningApprovalScreen(presentation: .make(
                phase: .waiting, notice: nil, view: view, code: code,
                nextPollAt: now.addingTimeInterval(60), clock: Self.clock(now)))
        } capture: { window, _ in
            let capture = try UIKitComparison.capture(window)
            let instruction = "Type this code on the device that approves this phone."
            let frame = try #require(capture.accessibility.first { $0.label == instruction }?.frame)
            #expect(window.bounds.contains(frame))
            #expect(UIKitComparison.truncations(in: window).isEmpty)
            if ProcessInfo.processInfo.environment["ALFONSO_PAIRING_REVIEW"] == "1" {
                let folder = UIKitComparison.ReviewArtifacts(area: "pairing").folder
                    .appendingPathComponent("after", isDirectory: true)
                let geometry = "\(Int(window.bounds.width))x\(Int(window.bounds.height))"
                try UIKitComparison.ReviewArtifacts(folder: folder)
                    .writeReferencePNG(capture.png, named: "joining-instruction-largest-\(geometry)")
            }
        }
    }

    /// The 48-hour path, a day and a half in: nobody can approve, so the
    /// phone waits for the time it joins by itself.
    @Test func fortyEightHourPath() async throws {
        let (view, code) = try Self.request(enroll: "48h: enroll", device: "timer")
        let now = deviceApprovalDate(view.createdAtMS).addingTimeInterval(36 * 3_600)
        try await render("02-48-hour-path", .make(
            phase: .waiting, notice: nil, view: view, code: code,
            nextPollAt: now.addingTimeInterval(60), clock: Self.clock(now)))
    }

    /// The last poll got no usable answer.
    @Test func failedPoll() async throws {
        let (view, code) = try Self.request(enroll: "joining: enroll", device: "joining")
        let now = deviceApprovalDate(view.createdAtMS).addingTimeInterval(5 * 60)
        try await render("03-failed-poll", .make(
            phase: .waiting, notice: .checkFailed, view: view, code: code,
            nextPollAt: now.addingTimeInterval(60), clock: Self.clock(now)))
    }

    /// The account is changing its approval settings.
    @Test func accountPreparing() async throws {
        let now = try EnrollFlowSamples.clock()
        try await render("04-account-preparing", .preparing(retryAt: now.addingTimeInterval(60), clock: Self.clock(now)))
    }

    /// Approved, but the account's key isn't the one this phone recorded.
    @Test func keyMismatch() async throws {
        let (view, code) = try Self.request(enroll: "joining: enroll", device: "joining")
        let now = deviceApprovalDate(view.createdAtMS).addingTimeInterval(10 * 60)
        try await render("05-key-mismatch", .make(
            phase: .keyMismatch, notice: nil, view: view, code: code,
            nextPollAt: now.addingTimeInterval(60), clock: Self.clock(now)))
    }

    @Test func missingNotificationKeyShowsWithdrawalWithoutAccountKeyRecovery() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let (view, code) = try Self.request(enroll: "joining: enroll", device: "joining")
        let now = try EnrollFlowSamples.clock()
        let presentation = JoiningApprovalPresentation.make(
            phase: .missingPushKey, notice: .missingPushKey, view: view, code: code,
            nextPollAt: now, clock: Self.clock(now))
        #expect(presentation.progress == nil)
        #expect(presentation.actions.map(\.button) == [.withdraw])
        try await AppearanceProbe.withWindow(in: scene, category: .large) {
            JoiningApprovalScreen(presentation: presentation)
        } capture: { window, _ in
            let elements = UIKitComparison.accessibility(in: window)
            let failure = "This phone no longer has the notification key for this request. Withdraw the request to sign in again."
            #expect(elements.filter { $0.label == failure }.count == 1)
            #expect(elements.filter { $0.label == "Withdraw request" }.count == 1)
            let buttons = elements.filter { UIAccessibilityTraits(rawValue: $0.traits).contains(.button) }
            #expect(buttons.map(\.label) == ["Withdraw request"])
            #expect(!elements.contains { ($0.label ?? "").contains("signing key") || ($0.label ?? "").contains("Trying again") })
        }
    }

    /// Withdrawn.
    @Test func withdrawn() async throws {
        let (view, code) = try Self.request(enroll: "withdrawing: enroll", device: "withdrawing")
        let now = deviceApprovalDate(view.createdAtMS).addingTimeInterval(60)
        try await render("06-withdrawn", .make(
            phase: .ended(.withdrawn), notice: nil, view: view, code: code,
            nextPollAt: now, clock: Self.clock(now)))
    }

    @Test func otherRequestStates() async throws {
        let (view, code) = try Self.request(enroll: "joining: enroll", device: "joining")
        let now = deviceApprovalDate(view.createdAtMS).addingTimeInterval(300)
        let states: [(String, JoiningApprovalModel.Phase, JoiningApprovalModel.Notice?)] = [
            ("approved", .approved, nil), ("completed", .completed, nil),
            ("cancelled", .ended(.cancelled), nil), ("unavailable", .ended(.unavailable), nil),
            ("changing", .waiting, .accountChanging), ("withdraw-failed", .waiting, .withdrawFailed),
        ]
        for (name, phase, notice) in states {
            try await render(name, .make(phase: phase, notice: notice, view: view, code: code,
                                         nextPollAt: now, clock: Self.clock(now)))
        }
    }

    @Test func forgetKeyConfirmation() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await DeviceApprovalReferenceCapture.compare("joining-forget-key", scene: scene) {
            JoiningConfirmationFixtureController()
        }
    }

    @Test func referenceCaptureLeavesTheLiveWindowIntact() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // Stand in for a window with an existing text-size override. Neither
        // the capture nor the regression test should change the app's window.
        let previous = try #require(scene.keyWindow)
        let liveWindow = UIWindow(windowScene: scene)
        let liveRoot = AppearanceProbe()
        liveWindow.rootViewController = liveRoot
        liveWindow.overrideUserInterfaceStyle = .dark
        liveWindow.traitOverrides.preferredContentSizeCategory = .extraSmall
        liveWindow.makeKeyAndVisible()
        defer {
            liveWindow.isHidden = true
            previous.makeKey()
        }
        try await readTestProgress { liveRoot.hasAppeared && scene.keyWindow === liveWindow }

        func checkLiveWindow() {
            #expect(liveWindow.rootViewController === liveRoot)
            #expect(liveWindow.overrideUserInterfaceStyle == .dark)
            let hasCategoryOverride = liveWindow.traitOverrides.contains(UITraitPreferredContentSizeCategory.self)
            #expect(hasCategoryOverride)
            if hasCategoryOverride {
                #expect(liveWindow.traitOverrides.preferredContentSizeCategory == .extraSmall)
            }
        }

        try await DeviceApprovalReferenceCapture.compare("joining-forget-key", scene: scene) {
            checkLiveWindow()
            return JoiningConfirmationFixtureController()
        }
        checkLiveWindow()
        #expect(scene.keyWindow === liveWindow)
    }

    @Test(arguments: ["Keep it", "swipe dismissal", "Escape", "VoiceOver escape", "Forget the key"])
    func onlyConfirmForgetsTheRecordedKey(_ exit: String) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let presenter = UIViewController()
        window.rootViewController = presenter
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        var forgetCalls = 0
        let sheet = JoiningApprovalScreen.forgetKeyConfirmation { forgetCalls += 1 }
        sheet.present(from: presenter, animated: false)
        try await Task.sleep(for: .milliseconds(150))
        switch exit {
        case "Escape":
            let command = try #require(sheet.keyCommands?.first { $0.input == UIKeyCommand.inputEscape })
            let action = try #require(command.action)
            #expect(UIApplication.shared.sendAction(action, to: sheet, from: command, for: nil))
        case "VoiceOver escape":
            let content = try #require(sheet.view.subviews.compactMap { $0 as? UIScrollView }.first?.subviews
                .compactMap { $0 as? PaperConfirmationContent }.first)
            #expect(content.accessibilityPerformEscape())
        case "swipe dismissal":
            // Check the adaptive sheet can dismiss, then simulate dismissal without tapping a choice.
            #expect(!sheet.isModalInPresentation)
            presenter.dismiss(animated: false)
        default:
            let control = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                .first { $0.accessibilityLabel == exit })
            control.sendActions(for: .touchUpInside)
            if exit == "Forget the key" { control.sendActions(for: .touchUpInside) }
        }
        #expect(await WatchTestSupport.eventually { presenter.presentedViewController == nil })
        #expect(forgetCalls == (exit == "Forget the key" ? 1 : 0))
    }

    // MARK: Samples

    private static func request(enroll: String, device: String) throws -> (DeviceApprovalEnrollmentView, String) {
        let reply = try PendingEnrollmentReply.decode(try EnrollFlowSamples.case(enroll).body)
        let sample = try EnrollFlowSamples.device(device)
        let record = try PendingEnrollment(
            reply: reply,
            keys: AccountClient.EnrollingKeys(
                x25519PublicHex: sample.x25519PublicHex, ed25519PublicHex: sample.ed25519PublicHex,
                pushSealPublicHex: EnrollFlowHarness.pushSealKeyHex),
            now: try EnrollFlowSamples.clock())
        return (try record.view(), try record.comparisonCode())
    }

    private static func clock(_ now: Date) -> DeviceApprovalClock {
        DeviceApprovalClock(now: now, locale: Locale(identifier: "en_US"), timeZone: TimeZone(identifier: "UTC")!)
    }

    // MARK: Drawing

    /// Draws the screen in a phone-sized window once in each appearance.
    private func render(_ name: String, _ presentation: JoiningApprovalPresentation) async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "no window scene to draw in")
        try await DeviceApprovalReferenceCapture.compare("joining-\(name)", scene: scene) {
            let screen = JoiningApprovalScreen(presentation: presentation)
            screen.navigationItem.title = "Add this phone"
            return UINavigationController(rootViewController: screen)
        }
    }
}

private final class JoiningConfirmationFixtureController: UIViewController {
    private let confirmation = PaperConfirmationContent(JoiningApprovalScreen.forgetKeyPrompt, onConfirm: {}, onCancel: {})

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        view.addSubview(confirmation)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        confirmation.frame = view.safeAreaLayoutGuide.layoutFrame
    }
}

extension StoredFedSettingsTests {
    @MainActor
    struct FailureDetailsScreenTests {
        nonisolated private static let diagnostic = "storage_checker: refused test payload"
        nonisolated private static let serviceMessage = "The account service wrote this private refusal for the test."

        @Test func eachEmailActionIsSingleFlight() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = EnrollFlowHarness.storage()
            defer { EnrollFlowStub.releaseReply(host); try? storage.clear() }
            let client = try EnrollFlowHarness.client(host: host, device: EnrollFlowSamples.device("joining"))
            let login = LoginModel(client: client, pendingStorage: storage)
            let start = "/v1/login/email/start"
            let verify = "/v1/login/verify"
            let response = { (path: String, body: String) in
                EnrollFlowSamples.Case(name: path, method: "POST", path: path, authorization: nil, requestBody: nil,
                    status: 200, headers: [:], body: Data(body.utf8))
            }
            let started = response(start, #"{"login_handle":"fixture-handle","status":"sent"}"#)
            login.email = "reader@example.com"
            EnrollFlowStub.script(host, [started, started])
            EnrollFlowStub.holdNextReply(host, path: start)
            let sending = Task { await login.sendCode() }
            try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(host) }
            await login.sendCode()
            #expect(login.isBusy)
            EnrollFlowStub.releaseReply(host)
            await sending.value
            #expect(EnrollFlowStub.sent(host).filter { $0.path == start }.count == 1)
            try #require(login.step == .code(email: login.email))

            // Use a new script so an unused start response cannot mask a verify request.
            let verifyHost = EnrollFlowStub.newHost()
            defer { EnrollFlowStub.releaseReply(verifyHost) }
            let verifyingClient = try EnrollFlowHarness.client(host: verifyHost, device: EnrollFlowSamples.device("joining"))
            let verifyingLogin = LoginModel(client: verifyingClient, pendingStorage: storage)
            let refused = response(verify, #"{"status":"incorrect_code"}"#)
            EnrollFlowStub.script(verifyHost, [started, refused, refused])
            verifyingLogin.email = login.email
            await verifyingLogin.sendCode()
            verifyingLogin.code = "12345678"
            EnrollFlowStub.holdNextReply(verifyHost, path: verify)
            let checking = Task { await verifyingLogin.verifyCode() }
            try await PairingReferenceTestsHelpers.wait { EnrollFlowStub.hasHeldReply(verifyHost) }
            await verifyingLogin.verifyCode()
            #expect(verifyingLogin.isBusy)
            EnrollFlowStub.releaseReply(verifyHost)
            await checking.value
            #expect(EnrollFlowStub.sent(verifyHost).filter { $0.path == verify }.count == 1)
        }

        @Test func attachmentReaderHidesFetchErrors() async throws {
            for (name, code, sentence, canRetry) in [
                ("attachment-reader", "store_busy", "The computer didn't send it.", true),
                ("attachment-reader-refusal", "artifact_scope_unresolved", "The computer refused to send this file.", false),
            ] {
                let client = AttachmentFailureClient(error: ManagementCallError(message: Self.diagnostic, code: code))
                try await check(name, makeController: {
                    AskAttachmentReaderController(
                        model: AskListViewModel(client: client), requestID: "ask_reader",
                        item: OpenAskAttachment(ref: .inline(0), title: "Before Build 496", mime: "image/png", digest: "image/png • 53 KB"),
                        close: {})
                }, sentence: sentence, code: code, forbidden: Self.diagnostic, attachmentCanRetry: canRetry)
            }
        }

        @Test func signInFailureShowsNeitherTheCodeNorTheServiceMessage() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = EnrollFlowHarness.storage()
            defer { try? storage.clear() }
            let reply = try JSONSerialization.data(withJSONObject: [
                "code": "test_refusal", "message": Self.serviceMessage,
            ])
            EnrollFlowStub.script(host, [EnrollFlowSamples.Case(
                name: "email login refused", method: "POST", path: "/v1/login/email/start",
                authorization: nil, requestBody: nil, status: 502, headers: [:], body: reply)])
            let login = LoginModel(client: try EnrollFlowHarness.client(host: host, device: EnrollFlowSamples.device("joining")),
                                   pendingStorage: storage)
            login.email = "reader@example.com"
            await login.sendCode()
            #expect(EnrollFlowStub.remaining(host) == 0)
            try await check("sign-in-footer", makeController: { pairing(login) },
                            sentence: "Couldn’t email you a code.", code: "test_refusal", forbidden: Self.serviceMessage)
        }

        @Test func enrollmentCompletionHidesNotificationErrors() async throws {
            let storage = EnrollFlowHarness.storage()
            defer { try? storage.clear() }
            let login = try await collect(storage: storage, persistToken: { _ in })
            try #require(login.step == .done)
            let report = PushRegistrationReport.shared
            let savedToken = report.deviceTokenHex
            report.deviceTokenHex = nil
            await login.retryPushRoute()
            report.deviceTokenHex = savedToken
            try await check("notification-setup", makeController: { pairing(login) },
                            sentence: "Couldn’t finish setting up notifications.", code: "missing_apns_token",
                            forbidden: "no APNs token is available")
        }

        @Test func approvalWaitShowsNeitherTheCodeNorTheServiceMessage() async throws {
            let storage = EnrollFlowHarness.storage()
            defer { try? storage.clear() }
            let login = try await collect(storage: storage, persistToken: { _ in
                throw EnrollmentError.refused(code: "storage_checker", message: Self.serviceMessage, httpStatus: 409)
            })
            try #require(login.joining?.phase == .approved)
            try await check("approval-wait", makeController: { pairing(login) },
                            sentence: "Couldn't finish adding this phone.", code: "storage_checker", forbidden: Self.serviceMessage)
        }

        @Test func pairingSignInHoldsTheNativeWaitAndTheStopButtonWorks() async throws {
            let host = EnrollFlowStub.newHost()
            let storage = EnrollFlowHarness.storage()
            defer { try? storage.clear() }
            let challenge = try EnrollFlowSamples.case("preparing: enroll challenge")
            EnrollFlowStub.script(host, [challenge, try EnrollFlowSamples.case("preparing: enroll")])
            let login = LoginModel(client: try EnrollFlowHarness.client(host: host, device: EnrollFlowSamples.device("preparing")),
                                   pendingStorage: storage)
            let clock = try EnrollFlowSamples.clock()
            login.now = { clock }
            login.deviceName = "Vector phone (preparing)"
            await login.enrollForTesting(
                accountJWT: EnrollFlowSamples.accountJWT(try EnrollFlowSamples.account(of: challenge)), signinContext: "signin-context")
            try #require(login.step == .accountPreparing)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let key = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.rootViewController = pairing(login)
            window.makeKeyAndVisible()
            defer { window.isHidden = true; key?.makeKey() }
            try await Task.sleep(for: .milliseconds(350))
            let stop = try #require(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? UIControl }
                .first { $0.accessibilityLabel == "Stop and sign in later" })
            let center = stop.convert(CGPoint(x: stop.bounds.midX, y: stop.bounds.midY), to: window)
            try #require(window.hitTest(center, with: nil) === stop)
            stop.sendActions(for: .touchUpInside)
            #expect(login.step == .methods)
            #expect(EnrollFlowStub.sent(host).count == 2)
        }

        private func collect(
            storage: PendingEnrollmentStorage, persistToken: @escaping @Sendable (String) throws -> Void
        ) async throws -> LoginModel {
            let host = EnrollFlowStub.newHost()
            let clock = try EnrollFlowSamples.clock()
            let device = try EnrollFlowSamples.device("joining")
            let reply = try PendingEnrollmentReply.decode(try EnrollFlowSamples.case("joining: enroll").body)
            var record = try PendingEnrollment(
                reply: reply, keys: AccountClient.EnrollingKeys(
                    x25519PublicHex: device.x25519PublicHex, ed25519PublicHex: device.ed25519PublicHex,
                    pushSealPublicHex: EnrollFlowHarness.pushSealKeyHex), now: clock)
            // No notification key is stored when the test finishes the request.
            record.pushSealPublicKeyHex = nil
            try storage.save(record, token: reply.enrollmentToken)
            EnrollFlowStub.script(host, [
                try EnrollFlowSamples.case("joining: status after collect"),
                try EnrollFlowSamples.case("joining: after approval: collect challenge"),
                try EnrollFlowSamples.case("joining: collect retried after installation"),
            ])
            let login = LoginModel(client: try EnrollFlowHarness.client(host: host, device: device), pendingStorage: storage)
            login.now = { clock.addingTimeInterval(60) }
            login.persistDeviceToken = persistToken
            let joining = try #require(login.joining)
            await joining.poll()
            #expect(EnrollFlowStub.remaining(host) == 0)
            return login
        }

        private func pairing(_ login: LoginModel) -> UIViewController {
            let environment = AppEnvironment(
                managementClient: FixtureManagementClient(), transportDescription: "Test connection",
                enrollmentService: FixtureEnrollmentService(scenario: .enrolled),
                localNetworkWarmer: LiveLocalNetworkPermissionWarmer(), pairingStateStore: InMemoryPairingStateStore(),
                loginModel: login)
            let model = PairingFlowModel(
                enrollmentService: environment.enrollmentService, localNetworkWarmer: environment.localNetworkWarmer,
                stateStore: environment.pairingStateStore, deviceName: "My phone")
            model.continueFromWelcome()
            return PairingFlowController(model: model, environment: environment, sceneState: .foregroundInactive)
        }

        /// Checks the screen says the app's sentence and nothing else about the failure: no Details control,
        /// no refusal code and no text the computer or service wrote.
        private func check(
            _ screen: String, makeController: () -> UIViewController, sentence: String, code: String,
            forbidden: String? = nil, attachmentCanRetry: Bool? = nil
        ) async throws {
            let folder = try TestRenders.folder("screens")
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let styles: [UIUserInterfaceStyle] = folder == nil ? [.light] : [.light, .dark]
            for style in styles {
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
                window.overrideUserInterfaceStyle = style
                window.rootViewController = makeController()
                window.makeKeyAndVisible()
                defer { window.isHidden = true; window.rootViewController = nil }
                try await Task.sleep(for: .milliseconds(350))
                window.layoutIfNeeded()
                if let folder {
                    let image = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    let appearance = style == .dark ? "dark" : "light"
                    try image.write(to: folder.appendingPathComponent("\(screen)-\(appearance).png"), options: .atomic)
                }
                let labels = accessibleText(in: window)
                #expect(labels.contains(sentence), "Missing app sentence: \(labels)")
                #expect(!labels.contains(code), "The screen shows the refusal code: \(labels)")
                if let forbidden { #expect(!labels.contains(forbidden), "The screen shows the original error: \(labels)") }
                #expect(!WindowAccessibilityTree.elements(in: window).contains { $0.accessibilityLabel == "Details" },
                        "The screen still offers a Details control: \(labels)")
                if let attachmentCanRetry {
                    #expect(labels.contains("Couldn't load this picture"))
                    #expect(labels.contains("Try again") == attachmentCanRetry)
                    #expect(WindowAccessibilityTree.elements(in: window).compactMap { $0 as? AskAttachmentTextView }.isEmpty)
                }
            }
        }

        private func accessibleText(in view: UIView) -> String {
            var seen: [ObjectIdentifier: NSObject] = [:]
            func labels(_ element: NSObject) -> [String] {
                let id = ObjectIdentifier(element)
                guard seen[id] == nil else { return [] }
                seen[id] = element
                if let view = element as? UIView, view.isHidden || view.alpha < 0.01 { return [] }
                var result = element.accessibilityLabel.map { [$0] } ?? []
                if let children = element.accessibilityElements as? [NSObject] { result += children.flatMap(labels) }
                if let view = element as? UIView { result += view.subviews.flatMap(labels) }
                let count = element.accessibilityElementCount()
                if count > 0 && count < 1_000 {
                    for index in 0..<count {
                        if let child = element.accessibilityElement(at: index) as? NSObject { result += labels(child) }
                    }
                }
                return result
            }
            return labels(view).joined(separator: "\n")
        }
    }
}

private struct AttachmentFailureClient: ManagementClient {
    let error: ManagementCallError

    func isOperationAvailable(_ method: String) async -> Bool { method == FedOperation.artifactReadRange.rawValue }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw error
    }
}
