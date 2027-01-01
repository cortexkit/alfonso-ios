import AuthenticationServices
import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized) struct PhoneSignInPageTests {
@Test func firstUseShowsEveryMethodAndItsCopy() async throws {
        let available = AppEnvironment.makeLiveSignIn().0.availability
        #expect(available.methods == [.apple, .google, .github, .passkey, .email])
        let rig = try FirstUseSignInRig(availability: available)
        try await rig.withFlow { navigation, window in
            let methods = ["Sign in with Apple", "Sign in with Google", "Sign in with GitHub", "Use a passkey", "Sign in with email"]
            let page = try #require(navigation.topViewController)
            let labels = rig.labels(in: window)
            #expect(labels.contains("Sign in to CortexKit"))
            #expect(labels.contains("This phone: Test iPhone"))
            #expect(labels.filter { methods.contains($0) } == methods)
            let controls = PairingReferenceTestsHelpers.controls(in: page.view).filter { methods.contains($0.accessibilityLabel ?? "") }
            #expect(controls.compactMap(\.accessibilityLabel) == methods)
            #expect(controls.allSatisfy { $0.isEnabled && $0.isAccessibilityElement && $0.accessibilityTraits.contains(.button) })
            #expect(controls.contains { $0 is ASAuthorizationAppleIDButton })
            let footnote = "New to CortexKit? Your first sign-in creates an account."
            #expect(labels.contains("Sign in the same way you did on the computer. Another method can create a separate account."))
            #expect(labels.contains(footnote + " Use a passkey if you already have one."))
            #expect(!labels.contains("Continue to pairing"))
            #expect(await rig.warmer.warmCallCount == 0)
            try await rig.press("Sign in with email", in: navigation)
            try await rig.waitFor("Sign in with email", in: navigation)
            let emailLabels = rig.labels(in: window)
            #expect(emailLabels.contains("Enter the address you use for email sign-in."))
            #expect(emailLabels.contains("Email me a code"))
            #expect(!emailLabels.contains { $0.hasPrefix("This phone:") })
            #expect(emailLabels.contains { $0.hasPrefix("If you usually sign in another way") })
            #expect(try rig.field(in: navigation).keyboardType == .emailAddress)
            #expect(rig.requests.isEmpty)
        }
    }

@Test func aBlankRenameCannotLeaveTheEditorOrStartAnEnrollment() async throws {
        let rig = try FirstUseSignInRig()
        try await rig.withFlow { navigation, window in
            try await rig.press("This phone: Test iPhone", in: navigation)
            try await rig.waitFor("Device name", in: navigation)
            #expect(try rig.field(in: navigation).text == "Test iPhone")
            try rig.fill("  \t ", in: navigation)
            try await rig.press("Done", in: navigation)
            try await readTestProgress { rig.labels(in: window).contains(PairingFlowModel.deviceNameRequiredMessage) }
            #expect(try rig.field(in: navigation).text == "  \t ")
            #expect(rig.model.deviceName == "Test iPhone")
            #expect(rig.login.step == .methods)
            #expect(rig.requests.isEmpty)
            #expect(rig.store.snapshot.events.isEmpty)
        }
    }

@Test(arguments: [false, true])
    func emailEnrollmentFailureReopensTheExactAddressWithoutResending(_ afterPreparing: Bool) async throws {
        let rig = try FirstUseSignInRig()
        let failure = rig.pending.replying(with: Data(#"{"error":"enrollment_refused"}"#.utf8), status: 409)
        let preparing = afterPreparing ? [rig.challenge, try EnrollFlowSamples.case("preparing: enroll")] : []
        let first = [.emailStart, rig.emailVerify()] + preparing + [rig.challenge, failure]
        rig.script(first)
        try await rig.withFlow { navigation, window in
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            if afterPreparing {
                let flow = try #require(navigation as? PairingFlowController)
                try await readTestProgress { flow.route == .approvalWait && flow.topViewController is JoiningApprovalScreen }
                rig.clock.advance(seconds: 901)
                await rig.login.retryPreparedEnrollment()
            }
            try await rig.waitFor("Sign in with email", in: navigation)
            try await readTestProgress { rig.labels(in: window).contains("Couldn’t finish adding this phone.") }
            #expect(navigation.viewControllers.count == 2)
            #expect(navigation.viewControllers.first is PairingSignInController)
            #expect(try rig.field(in: navigation).text == rig.address)
            #expect(rig.login.code.isEmpty)
            #expect(rig.requests.map(\.path) == first.map(\.path))
            #expect(!rig.labels(in: window).contains("Check your email"))
            #expect(!rig.labels(in: window).contains("Signing in"))
            try await rig.press("Back", in: navigation)
            try await rig.waitFor("Sign in to CortexKit", in: navigation)
            #expect(navigation.viewControllers.count == 1)
            #expect(rig.requests.map(\.path) == first.map(\.path))
            rig.script([.emailStart])
            try await rig.press("Sign in with email", in: navigation)
            try await rig.waitFor("Sign in with email", in: navigation)
            #expect(try rig.field(in: navigation).text == rig.address)
            try await rig.press("Email me a code", in: navigation)
            try await rig.waitFor("Check your email", in: navigation)
            #expect(try rig.field(in: navigation).text == "")
            #expect(rig.requests.last?.bodyObject["email"] as? String == rig.address)
            #expect(rig.requests.map(\.path) == first.map(\.path) + [EnrollFlowSamples.Case.emailStart.path])
        }
        rig.expectNoLeftoverRequests()
    }

@Test(arguments: [false, true])
    func anAddressThatTakesNoEmailStaysForCorrection(_ offersOtherWays: Bool) async throws {
        let rig = try FirstUseSignInRig(availability: offersOtherWays ? .all : .emailOnly)
        let sentence = "We can’t send email to this address. Check the spelling" + (offersOtherWays ? ", or sign in another way." : ".")
        rig.script([.undeliverableEmail(), .emailStart])
        try await rig.withFlow { navigation, window in
            try await rig.sendCode(in: navigation)
            try await readTestProgress { rig.labels(in: window).contains(sentence) }
            try await rig.waitFor("Sign in with email", in: navigation)
            #expect(rig.login.step == .email)
            #expect(try rig.field(in: navigation).text == rig.address)
            #expect(!rig.labels(in: window).contains { $0.contains("email_undeliverable") })

            try rig.fill("corrected@example.com", in: navigation)
            try await readTestProgress { !rig.labels(in: window).contains(sentence) }
            try await rig.press("Email me a code", in: navigation)
            try await rig.waitFor("Check your email", in: navigation)
            #expect(rig.requests.map { $0.bodyObject["email"] as? String } == [rig.address, "corrected@example.com"])
        }
        rig.expectNoLeftoverRequests()
    }

@Test func theSameCodeWithAnotherStatusIsNoWordAboutTheAddress() async throws {
        let rig = try FirstUseSignInRig()
        rig.script([.undeliverableEmail(status: 400)])
        try await rig.withFlow { navigation, window in
            try await rig.sendCode(in: navigation)
            try await readTestProgress { rig.labels(in: window).contains("Couldn’t email you a code.") }
            #expect(try rig.field(in: navigation).text == rig.address)
        }
        rig.expectNoLeftoverRequests()
    }

enum SuspendedPage: CaseIterable { case email, code, progress }

@Test(arguments: SuspendedPage.allCases)
    func aRealPopDiscardsLateWorkAndAllowsAnotherSend(_ stage: SuspendedPage) async throws {
        let rig = try FirstUseSignInRig()
        let start = EnrollFlowSamples.Case.emailStart
        let verify = rig.emailVerify()
        let first: [EnrollFlowSamples.Case] = switch stage {
        case .email: [start]
        case .code: [start, verify]
        case .progress: [start, verify, rig.challenge, try rig.direct()]
        }
        rig.script(first)
        EnrollFlowStub.holdNextReply(rig.host, path: try #require(first.last).path)
        defer { EnrollFlowStub.releaseReply(rig.host) }
        try await rig.withFlow { navigation, _ in
            try await rig.openEmail(in: navigation)
            try await rig.press("Email me a code", in: navigation)
            if stage != .email {
                try await rig.verify(in: navigation)
                if stage == .progress { try await rig.waitFor("Signing in", in: navigation) }
            }
            try await readTestProgress { EnrollFlowStub.hasHeldReply(rig.host) }
            let previous = try #require(navigation.topViewController)
            #expect(navigation.popViewController(animated: false) === previous)
            let landing = stage == .email ? "Sign in to CortexKit" : "Sign in with email"
            try await rig.waitFor(landing, in: navigation)
            #expect(rig.login.step == (stage == .email ? .methods : .email))
            #expect(navigation.viewControllers.count == (stage == .email ? 1 : 2))
            EnrollFlowStub.releaseReply(rig.host)
            rig.script([start])
            if stage == .email {
                try await rig.press("Sign in with email", in: navigation)
                try await rig.waitFor("Sign in with email", in: navigation)
            }
            try await rig.press("Email me a code", in: navigation)
            try await rig.waitFor("Check your email", in: navigation)
            #expect(rig.requests.map(\.path) == first.map(\.path) + [start.path])
            #expect(rig.store.snapshot.credential == nil)
            #expect(rig.store.snapshot.file == nil)
            #expect(rig.login.code.isEmpty)
        }
        rig.expectNoLeftoverRequests()
    }

@Test(arguments: [false, true])
    func theEditedNameReachesEnrollmentAndPairingWaitsForSuccess(_ needsApproval: Bool) async throws {
        let rig = try FirstUseSignInRig()
        let name = "Alex’s traveling phone"
        rig.script([.emailStart, rig.emailVerify(), rig.challenge, needsApproval ? rig.pending : try rig.direct()])
        try await rig.withFlow { navigation, window in
            await rig.model.signInContinue()
            #expect(rig.model.state == .signIn)
            #expect(await rig.warmer.warmCallCount == 0)
            try await rig.rename(name, in: navigation)
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            if needsApproval {
                try await readTestProgress { navigation.topViewController is JoiningApprovalScreen }
                #expect(!rig.labels(in: window).contains("Continue to pairing"))
                #expect(await rig.warmer.warmCallCount == 0)
                rig.clock.advance(seconds: 901)
                rig.script(try rig.collect())
                await rig.login.runApprovalWait()
            }
            try await rig.waitFor("Phone added", in: navigation)
            #expect(rig.requests.first { $0.path == rig.challenge.path }?.bodyObject["device_name"] as? String == name)
            #expect(rig.labels(in: window).contains("\(name) is now on your account."))
            #expect(rig.store.snapshot.credential == rig.token)
            #expect(await rig.warmer.warmCallCount == 0)
            try await rig.press("Continue to pairing", in: navigation)
            try await readTestProgress { rig.model.state == .pairComputer }
            #expect(await rig.warmer.warmCallCount == 1)
        }
        rig.expectNoLeftoverRequests()
    }

@Test func aSystemPresentationKeepsThePromptAndTheEditedNameAlive() async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        let name = "Alex’s spare phone"
        rig.script([rig.appleStart, rig.appleCompletion(), rig.challenge, try rig.direct()])
        try await rig.withPromptFlow { navigation, window, prompt in
            try await rig.rename(name, in: navigation)
            try await rig.press("Sign in with Apple", in: navigation)
            try await readTestProgress { prompt.release != nil }
            #expect(rig.login.step == .provider(.apple))
            let page = try #require(navigation.topViewController)
            let systemPage = UIViewController()
            systemPage.modalPresentationStyle = .fullScreen
            await withCheckedContinuation { done in page.present(systemPage, animated: false) { done.resume() } }
            #expect(rig.login.step == .provider(.apple))
            await withCheckedContinuation { done in systemPage.dismiss(animated: false) { done.resume() } }
            prompt.release?()
            try await rig.waitFor("Phone added", in: navigation)
            #expect(rig.requests.first { $0.path == rig.challenge.path }?.bodyObject["device_name"] as? String == name)
            #expect(rig.labels(in: window).contains("\(name) is now on your account."))
        }
        rig.expectNoLeftoverRequests()
    }

    /// The pressed button shows by itself that its way is under way, and a
    /// failed attempt speaks below the buttons: none of them moves.
    @Test func theButtonsStayInPlaceWhileAndAfterOneIsAtWork() async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        rig.script([rig.appleStart])
        var end: CheckedContinuation<Void, Never>?
        defer { end?.resume() }
        let folder = try TestRenders.folder("sign-in-at-work")
        func picture(_ name: String, _ window: UIWindow) throws {
            guard let folder else { return }
            try UIKitComparison.ReviewArtifacts(folder: folder).writeReferencePNG(UIKitComparison.capture(window).png, named: name)
        }
        try await rig.withPages(makePrompt: { _ in .apple(ClosurePhoneLoginPrompt { _ in
            await withCheckedContinuation { end = $0 }
            throw PhoneLogin.Failure.refused
        }) }) { navigation, window in
            @MainActor func buttons() throws -> [(name: String?, frame: CGRect)] {
                let page = try #require(navigation.topViewController)
                return PairingReferenceTestsHelpers.controls(in: page.view)
                    .filter { $0.accessibilityLabel.map { $0.hasPrefix("Sign") || $0 == "Use a passkey" } == true }
                    .map { ($0.accessibilityLabel, $0.convert($0.bounds, to: window)) }
            }
            let before = try buttons()
            try #require(before.count == 5)
            try await rig.press("Sign in with Apple", in: navigation)
            try await readTestProgress { end != nil }
            window.layoutIfNeeded()
            let working = try buttons()
            #expect(working.map(\.frame) == before.map(\.frame))
            let labels = rig.labels(in: window)
            #expect(labels.contains("Signing in with Apple…") && !labels.contains("Sign in with Apple"))
            #expect(before.dropFirst().allSatisfy { button in labels.contains { $0 == button.name } })
            try picture("working", window)
            end?.resume()
            end = nil
            // The page draws it a moment after the step has changed.
            try await readTestProgress { rig.labels(in: window).contains("Couldn’t sign in with Apple. Try again.") }
            window.layoutIfNeeded()
            let after = try buttons()
            #expect(rig.login.step == .methods)
            #expect(after.map(\.frame) == before.map(\.frame) && after.map(\.name) == before.map(\.name))
            try picture("failed", window)
            for method in LoginMethod.allCases where folder != nil && method != .email {
                rig.login.setFixtureStep(.provider(method))
                try await readTestProgress { rig.labels(in: window).contains("Signing in with \(method.name)…") }
                try picture("working-\(method)", window)
            }
        }
        rig.expectNoLeftoverRequests()
    }

@Test(arguments: [false, true], PhoneSignInPageTestsHelpers.Refusal.allCases)
    func anEmailIdentityRefusalShowsItsNoticeOnChoices(_ fiveMethods: Bool, _ refusal: PhoneSignInPageTestsHelpers.Refusal) async throws {
        let rig = try FirstUseSignInRig(availability: fiveMethods ? .all : .emailOnly)
        let expected = rig.setUpRefusal(refusal)
        let first = refusal == .unreadable ? [] : [.emailStart, rig.emailVerify(account: refusal == .mismatch ? rig.account : "bad-claim")]
        rig.script(first)
        try await rig.withFlow { navigation, window in
            try await rig.openEmail(in: navigation)
            try await rig.press("Email me a code", in: navigation)
            if refusal != .unreadable { try await rig.verify(in: navigation) }
            try await rig.expectRefusal(expected, in: navigation, window: window)
            if refusal != .mismatch { #expect(!rig.labels(in: window).contains(FirstUseSignInRig.mismatch)) }
            #expect(rig.requests.map(\.path) == first.map(\.path))
        }
        rig.expectNoLeftoverRequests()
    }

@Test(arguments: PhoneSignInPageTestsHelpers.Refusal.allCases)
    func aPromptIdentityRefusalShowsItsNoticeOnChoices(_ refusal: PhoneSignInPageTestsHelpers.Refusal) async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        let expected = rig.setUpRefusal(refusal, provider: true)
        let first = refusal == .unreadable ? [] : [rig.appleStart, rig.appleCompletion(account: refusal == .mismatch ? rig.account : "bad-claim")]
        rig.script(first)
        try await rig.withPromptFlow { navigation, window, prompt in
            try await rig.press("Sign in with Apple", in: navigation)
            if refusal != .unreadable {
                try await readTestProgress { prompt.release != nil }
                prompt.release?()
            }
            try await rig.expectRefusal(expected, in: navigation, window: window)
            if refusal != .mismatch { #expect(!rig.labels(in: window).contains(FirstUseSignInRig.mismatch)) }
            #expect(rig.requests.map(\.path) == first.map(\.path))
        }
        rig.expectNoLeftoverRequests()
    }

@Test func aColdGateLeavesForMethodsButARefusedCollectStaysOnTheWait() async throws {
        let rig = try FirstUseSignInRig()
        rig.store.edit { $0.locked = true }
        try await rig.withFlow { navigation, window in
            try await readTestProgress { navigation.topViewController is JoiningApprovalScreen }
            #expect(!rig.labels(in: window).contains("Sign in with email"))
            rig.store.edit { $0.locked = false }
            rig.login.approvalStorageDidBecomeAvailable()
            try await rig.waitFor("Sign in to CortexKit", in: navigation)
            #expect(navigation.viewControllers.count == 1)
            #expect(rig.requests.isEmpty)
            rig.script([.emailStart, rig.emailVerify(), rig.challenge, rig.pending])
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            try await readTestProgress { navigation.topViewController is JoiningApprovalScreen }
            let screen = try #require(navigation.topViewController)
            guard case .resumable(var saved, let token) = rig.store.storage.observe().state else {
                Issue.record("Expected the pending request to be saved before polling")
                return
            }
            let eventCount = rig.store.snapshot.events.count
            rig.clock.advance(seconds: 901)
            let replies = try rig.collect(token: AccountPinTestsHelpers.token(account: rig.otherAccount))
            let status = try #require(replies.first).object
            let enrollment = try #require(status["enrollment"] as? [String: Any])
            let retrySeconds = try #require(status["retry_after_s"] as? UInt64)
            let nextPoll = (Int64(rig.clock.now.timeIntervalSince1970) + Int64(retrySeconds)) * 1_000
            let originalEnrollment = saved.enrollmentID
            let originalAccount = try saved.view().account.rawValue
            // A valid status refresh advances only the view and poll timing.
            saved.viewJSON = String(decoding: try JSONSerialization.data(withJSONObject: enrollment, options: [.sortedKeys]), as: UTF8.self)
            saved.retryAfterSeconds = retrySeconds
            saved.nextPollAtMS = nextPoll
            rig.script(replies)
            await rig.login.runApprovalWait()
            #expect(navigation.topViewController === screen)
            #expect(rig.login.step == .waitingForApproval)
            #expect(rig.login.joining?.notice == .couldNotFinish(EnrollmentFailureNotice(EnrollmentError.accountUnverifiable, while: .enroll)))
            guard case let .resumable(after, afterToken) = rig.store.storage.observe().state else {
                Issue.record("The refused collection did not keep a resumable request")
                return
            }
            let view = try after.view()
            #expect(view.state == "active")
            #expect(view.enrollmentID.rawValue == originalEnrollment)
            #expect(view.account.rawValue == originalAccount)
            #expect(after == saved)
            #expect(afterToken == token)
            let events = rig.store.snapshot.events.dropFirst(eventCount)
            #expect(events.contains(.writeFile))
            #expect(events.allSatisfy { $0 == .writeFile })
            #expect(rig.store.snapshot.credential == nil)
            #expect(!rig.labels(in: window).contains("Continue to pairing"))
        }
        rig.expectNoLeftoverRequests()
    }
}
