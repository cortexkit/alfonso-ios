import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A sign-in with an address whose account another way opens.
@MainActor @Suite(.serialized)
struct AddressHasAccountTests {
    typealias Reply = EnrollFlowSamples.Case

    nonisolated static let providers: [LoginMethod] = [.apple, .google, .github, .passkey]
    static let link = "Open a second account anyway"
    static let account = "This address already has a CortexKit account."
    static let twoWays = account + " Sign in with GitHub or a passkey, as you did before."

    // MARK: The reply

    @Test(arguments: LoginMethod.allCases)
    func everyCallThatFinishesASignInReadsTheRefusal(_ method: LoginMethod) async throws {
        let refusal = try AddressReplies.refusal(finishing: method)
        // The same code with another status is an ordinary refusal.
        let rig = try FirstUseSignInRig(availability: .all)
        let client = try EnrollFlowHarness.client(host: rig.host, device: EnrollFlowSamples.device("joining"))
        rig.script(try AddressReplies.attempt(method, ending: refusal)
            + AddressReplies.attempt(method, ending: refusal.replying(with: refusal.body, status: 400)))
        func finish() async throws {
            if method == .email {
                _ = try await client.startOrdinaryEmailLogin(email: rig.address)
                _ = try await client.verifyOrdinaryEmailLogin(loginHandle: AddressReplies.handle, code: AddressReplies.code)
            } else {
                _ = try await client.signIn(with: AddressReplies.prompt(method, host: rig.host), checkAttempt: {})
            }
        }
        do {
            try await finish()
            Issue.record("The refused sign-in finished")
        } catch let error as PhoneLogin.AddressHasAccount {
            #expect(error.methods == [.github, .passkey])
        }
        await #expect(throws: EnrollmentError.refused(code: PhoneLogin.AddressHasAccount.code,
                                                      message: PhoneLogin.AddressHasAccount.code, httpStatus: 400)) {
            try await finish()
        }
        #expect(rig.requests.allSatisfy { $0.bodyObject["second_account"] == nil })
        rig.expectNoLeftoverRequests()
    }

    @Test(arguments: [
        (#"["github"]"#, " Sign in with GitHub, as you did before."),
        (#"["github","passkey"]"#, " Sign in with GitHub or a passkey, as you did before."),
        (#"["passkey","github"]"#, " Sign in with a passkey or GitHub, as you did before."),
        (#"["google","apple","email"]"#, " Sign in with Google, Apple, or a code by email, as you did before."),
        (#"["github","carrier_pigeon","github","GitHub"]"#, " Sign in with GitHub, as you did before."),
        (#"["carrier_pigeon"]"#, ""), ("[]", ""), ("null", ""), (#""github""#, ""), ("[1,2]", ""), (#"{"github":true}"#, ""),
    ])
    func theSentenceNamesOnlyTheWaysThisAppKnows(_ methods: String, _ ways: String) throws {
        #expect(PhoneLogin.AddressHasAccount(reply: try AddressReplies.body(methods)).sentence == Self.account + ways)
    }

    /// Replays the recorded refusal of each way that has a recording, and compares the call with the recorded one.
    @Test(arguments: [LoginMethod.email, .apple, .google])
    func theRecordedRefusalsAndTheirCallsAreTheOnesThisAppKnows(_ method: LoginMethod) async throws {
        let refusal = try AddressReplies.refusalSample(AddressReplies.refusalName(method))
        let rig = try FirstUseSignInRig(availability: .all)
        let client = try EnrollFlowHarness.client(host: rig.host, device: EnrollFlowSamples.device("joining"))
        rig.script(method == .email ? [refusal] : try AddressReplies.attempt(method, ending: refusal))
        await #expect(throws: PhoneLogin.AddressHasAccount(reply: refusal.body)) {
            if method == .email {
                _ = try await client.verifyOrdinaryEmailLogin(loginHandle: AddressReplies.handle, code: AddressReplies.code)
            } else {
                _ = try await client.signIn(with: AddressReplies.prompt(method, host: rig.host), checkAttempt: {})
            }
        }
        #expect(PhoneLogin.AddressHasAccount(reply: refusal.body).methods == (method == .google ? [.github, .email] : [.github]))
        let recorded = try #require(refusal.requestBody.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any])
        #expect(Set(try #require(rig.requests.last).bodyObject.keys) == Set(recorded.keys))
        rig.expectNoLeftoverRequests()
    }

    @Test func theRecordedSecondAccountIsAskedForAsThisAppAsksForIt() async throws {
        let rig = try FirstUseSignInRig()
        let opened = try AddressReplies.refusalSample("verify-second-account",
                                                      ["<account_jwt>": EnrollFlowSamples.accountJWT(rig.account)])
        rig.script([opened])
        let client = try EnrollFlowHarness.client(host: rig.host, device: EnrollFlowSamples.device("joining"))
        let result = try await client.verifyOrdinaryEmailLogin(loginHandle: AddressReplies.handle, code: AddressReplies.code,
                                                               secondAccount: true)
        guard case .complete = result else { Issue.record("The second account was not opened"); return }
        let recorded = try #require(opened.requestBody).replacingOccurrences(of: "<login_handle>", with: AddressReplies.handle)
            .replacingOccurrences(of: "<email_code>", with: AddressReplies.code)
        let expected = try #require(JSONSerialization.jsonObject(with: Data(recorded.utf8)) as? NSDictionary)
        #expect(try #require(rig.requests.last).bodyObject as NSDictionary == expected)
    }

    @Test func aReplyWithoutTheListNamesNoWay() {
        #expect(PhoneLogin.AddressHasAccount(reply: Data(#"{"error":"address_has_account"}"#.utf8)).sentence == Self.account)
    }

    // MARK: The page

    @Test(arguments: LoginMethod.allCases)
    func onlyThePressOnTheLinkAsksForASecondAccountAndOnlyOnce(_ method: LoginMethod) async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        let refusal = try AddressReplies.refusal(finishing: method)
        // The attempt with the wish fails in another way, and the next one starts from the list.
        let failure = method == .email ? refusal.replying(with: Data(#"{"status":"expired"}"#.utf8))
            : refusal.replying(with: Data(#"{"error":"bad_request"}"#.utf8), status: 400)
        let notice = method == .email ? "That code expired. Request a new one." : "Couldn’t sign in with \(method == .passkey ? "your passkey" : method.name). Try again."
        rig.script(try AddressReplies.attempt(method, ending: refusal) + AddressReplies.attempt(method, ending: failure)
            + AddressReplies.attempt(method, ending: refusal))
        try await rig.withPages(makePrompt: { AddressReplies.prompt($0, host: rig.host) }) { navigation, window in
            try await startFromList(method, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            #expect(secondAccountMembers(rig, method) == [nil])

            try await rig.press(Self.link, in: navigation)
            if method == .email { try await rig.verify(in: navigation) }
            do {
                try await readTestProgress("Expected the list of ways with the failure") {
                    navigation.viewControllers.count == 1 && rig.labels(in: window).contains(notice)
                }
            } catch {
                Issue.record("Instead of the list with \"\(notice)\": \(rig.state(of: navigation)), labels \(rig.labels(in: window))")
                throw error
            }
            #expect(rig.login.step == .methods)
            #expect(secondAccountMembers(rig, method) == [nil, true])

            try await startFromList(method, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            #expect(secondAccountMembers(rig, method) == [nil, true, nil])
            #expect(rig.requests.filter { $0.path == AddressReplies.finishingPath(method) }.allSatisfy {
                $0.bodyObject["second_account"] == nil || $0.bodyObject["second_account"] as? Bool == true
            })
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func aPressCountsAsSoonAsTheAttemptBeforeItHasEnded() async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        let refusal = try AddressReplies.refusal(finishing: .passkey)
        rig.script(try AddressReplies.attempt(.passkey, ending: refusal) + AddressReplies.attempt(.passkey, ending: refusal))
        try await rig.withPages(makePrompt: { AddressReplies.prompt($0, host: rig.host) }) { navigation, _ in
            let section = PairingLoginSection(login: rig.login, recovery: .gear, deviceName: { "iPhone" })
            @MainActor func press(secondAccount: Bool) {
                section.startProvider(.passkey, from: navigation, secondAccount: secondAccount,
                                      makePrompt: { AddressReplies.prompt($0, host: rig.host) }, isOwner: { true })
            }
            @MainActor func isRefused() -> Bool { if case .addressHasAccount = rig.login.step { true } else { false } }
            press(secondAccount: false)
            press(secondAccount: false) // in the same moment, so it doesn't count
            // Each turn looks before the task of the ended attempt goes on.
            let deadline = ContinuousClock.now + .seconds(60)
            while !isRefused(), ContinuousClock.now < deadline { await Task.yield() }
            try #require(isRefused())
            #expect(secondAccountMembers(rig, .passkey) == [nil])
            press(secondAccount: true)
            try await readTestProgress("Expected the second attempt") { secondAccountMembers(rig, .passkey) == [nil, true] && isRefused() }
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func leavingTheSecondCodePageGoesToTheListAndForgetsTheWish() async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        let refusal = try AddressReplies.refusal(finishing: .email)
        rig.script([.emailStart, refusal, .emailStart, .emailStart, refusal])
        try await rig.withPages(makePrompt: { AddressReplies.prompt($0, host: rig.host) }) { navigation, window in
            try await startFromList(.email, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            try await rig.press(Self.link, in: navigation)
            try await rig.waitFor("Check your email", in: navigation)
            #expect(rig.requests.last?.bodyObject["email"] as? String == rig.address)
            #expect(navigation.viewControllers.count == 2)
            try await rig.press("Back", in: navigation)
            try await rig.waitFor("Sign in to CortexKit", in: navigation)
            #expect(navigation.viewControllers.count == 1)
            #expect(rig.login.step == .methods && !rig.login.opensSecondAccount)

            try await startFromList(.email, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            #expect(secondAccountMembers(rig, .email) == [nil, nil])
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func closingTheSecondWindowForgetsTheWish() async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        let refusal = try AddressReplies.refusal(finishing: .apple)
        rig.script(try AddressReplies.attempt(.apple, ending: refusal) + [AddressReplies.start(.apple)]
            + AddressReplies.attempt(.apple, ending: refusal))
        var windows = 0
        try await rig.withPages(makePrompt: { method in
            windows += 1
            return AddressReplies.prompt(method, host: rig.host, cancels: windows == 2)
        }) { navigation, window in
            try await startFromList(.apple, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            try await rig.press(Self.link, in: navigation)
            try await readTestProgress { windows == 2 && navigation.viewControllers.count == 1 && rig.login.canChooseMethod }
            #expect(rig.login.message == nil)
            try await startFromList(.apple, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            #expect(secondAccountMembers(rig, .apple) == [nil, nil])
        }
        rig.expectNoLeftoverRequests()
    }

    @Test(arguments: LoginMethod.allCases)
    func nothingIsFinishedAgainAfterTheRefusal(_ method: LoginMethod) async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        rig.script(try AddressReplies.attempt(method, ending: AddressReplies.refusal(finishing: method)))
        try await rig.withPages(makePrompt: { AddressReplies.prompt($0, host: rig.host) }) { navigation, window in
            try await startFromList(method, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            let sent = rig.requests
            #expect(sent.last?.path == AddressReplies.finishingPath(method))
            let page = try #require(navigation.topViewController)
            #expect(!PairingReferenceTestsHelpers.controls(in: page.view).contains { $0 is UITextField || $0.accessibilityLabel == "Sign in" })
            rig.login.code = AddressReplies.code
            await rig.login.verifyCode()
            await rig.login.sendCode()
            await rig.login.retryPreparedEnrollment()
            // The wish is for the way that was refused, not for any other.
            let other: LoginMethod = method == .google ? .apple : .google
            await rig.login.signIn(with: AddressReplies.prompt(other, host: rig.host), secondAccount: true) { true }
            #expect(navigation.viewControllers.count == 2 && rig.login.canChooseMethod)
            await rig.login.enrollNow()
            #expect(rig.requests == sent)
            #expect(rig.store.snapshot.events.isEmpty)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test(arguments: [LoginMethod.email, .github], [false, true])
    func theRefusalKeepsThePhonesNameAndTheWayBack(_ method: LoginMethod, _ swipes: Bool) async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        let name = "Alex’s traveling phone"
        rig.script(try AddressReplies.attempt(method, ending: AddressReplies.refusal(finishing: method)))
        try await rig.withPages(makePrompt: { AddressReplies.prompt($0, host: rig.host) }) { navigation, window in
            try await rig.rename(name, in: navigation)
            try await readTestProgress { rig.labels(in: window).contains("This phone: \(name)") }
            let before = rig.labels(in: window)
            try await startFromList(method, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            #expect(navigation.topViewController?.navigationItem.title == "Sign in to CortexKit")
            if swipes { navigation.popViewController(animated: false) } else { try await rig.press("Back", in: navigation) }
            try await rig.waitFor("Sign in to CortexKit", in: navigation)
            try await readTestProgress { navigation.viewControllers.count == 1 && rig.login.step == .methods }
            #expect(rig.model.deviceName == name)
            try await readTestProgress("The list is not as it was") { rig.labels(in: window) == before }
            #expect(rig.login.canChooseMethod && rig.login.message == nil)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func aKnownWayStartsFromThePageAsFromTheList() async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        rig.script([.emailStart, try AddressReplies.refusal(finishing: .email)]
            + (try AddressReplies.attempt(.github, ending: AddressReplies.completion(.github, account: rig.account)))
            + [rig.challenge, try rig.direct()])
        try await rig.withPages(makePrompt: { AddressReplies.prompt($0, host: rig.host) }) { navigation, window in
            try await startFromList(.email, rig, navigation)
            try await waitForPage(Self.twoWays, rig, navigation, window)
            try await rig.press("Sign in with GitHub", in: navigation)
            try await rig.waitFor("Phone added", in: navigation)
            #expect(navigation.viewControllers.count == 1)
            #expect(secondAccountMembers(rig, .github) == [nil, nil])
            #expect(rig.store.snapshot.credential == rig.token)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test func aCodeByEmailStartsFromThePageAtTheEmailPage() async throws {
        let rig = try FirstUseSignInRig(availability: .all)
        rig.script(try AddressReplies.attempt(.apple, ending: AddressReplies.refusal(finishing: .apple, methods: #"["email"]"#)))
        try await rig.withPages(makePrompt: { AddressReplies.prompt($0, host: rig.host) }) { navigation, window in
            try await startFromList(.apple, rig, navigation)
            try await waitForPage(Self.account + " Sign in with a code by email, as you did before.", rig, navigation, window)
            try await rig.press("Sign in with email", in: navigation)
            try await rig.waitFor("Sign in with email", in: navigation)
            #expect(rig.login.step == .email)
            #expect(navigation.viewControllers.count == 2)
        }
        rig.expectNoLeftoverRequests()
    }

    @Test(arguments: [(#"["carrier_pigeon","github","google"]"#, " Sign in with GitHub or Google, as you did before."),
                      (#"["carrier_pigeon"]"#, ""), (#""carrier_pigeon""#, "")])
    func thePageShowsNoCodeNoUnknownNameAndNoWayThisPhoneLacks(_ methods: String, _ ways: String) async throws {
        // This phone offers only the code by email, so no named way has a button.
        let rig = try FirstUseSignInRig()
        rig.script([.emailStart, try AddressReplies.refusal(finishing: .email, methods: methods)])
        try await rig.withPages(makePrompt: { AddressReplies.prompt($0, host: rig.host) }) { navigation, window in
            try await startFromList(.email, rig, navigation)
            try await waitForPage(Self.account + ways, rig, navigation, window)
            #expect(Set(rig.labels(in: window)) == ["Back", "Sign in to CortexKit", Self.account + ways, Self.link])
        }
        rig.expectNoLeftoverRequests()
    }

    @Test(arguments: [false, true])
    func aPhoneLinkedToAnAccountIsOfferedNoSecondOne(_ linked: Bool) async throws {
        let rig = try ReturningSignInRig(availability: .all)
        rig.setPin(linked ? rig.fixture.account : "")
        rig.fixture.script([.emailStart, try AddressReplies.refusal(finishing: .email)])
        try await rig.withDiagnostics { navigation, _, window in
            try await rig.openChoices(in: navigation)
            try await rig.sendCode(in: navigation)
            try await rig.verify(in: navigation)
            try await readTestProgress { rig.labels(in: window).contains(Self.twoWays) }
            #expect(navigation.viewControllers.map(\.navigationItem.title) == ReturningSignInRig.choicesStack + ["Sign in again"])
            #expect(rig.labels(in: window).contains(Self.link) != linked)
            if linked {
                let sent = rig.fixture.sent
                await rig.login.sendCode(secondAccount: true)
                #expect(rig.fixture.sent == sent)
            }
            try rig.press("Back", in: navigation)
            try await readTestProgress { navigation.topViewController is ReturningSignInController && navigation.transitionCoordinator == nil }
            #expect(rig.login.step == .methods && rig.login.canChooseMethod)
        }
        rig.expectNoLeftoverRequests()
    }

    // MARK: Before "Delete account"

    @Test func aRefusedCodeProvesNothingAndNothingIsDeleted() async throws {
        let rig = try AddressDeletionRig(then: [])
        try await rig.refuseTheCode()
        #expect(rig.flow.failureSentence == nil && rig.flow.code.isEmpty)
        await rig.flow.editCode(AddressReplies.code)
        await rig.flow.confirmHold()
        #expect(rig.paths == ["/v1/login/email/start", "/v1/login/verify"])
        #expect(rig.flow.step == .addressHasAccount(rig.refusal))
        #expect(rig.refreshes == 0)
        try await rig.withPage { page, window in
            #expect(Set(UIKitComparison.accessibility(in: window).compactMap(\.label)) ==
                    ["Back", "Delete account", "Confirm it's you", Self.twoWays, "Sign in with GitHub", "Use a passkey"])
            #expect(!PairingReferenceTestsHelpers.controls(in: page.view).contains { $0 is PaperHoldButton || $0 is UITextField })
        }
    }

    @Test(arguments: providers)
    func aKnownWayGivesTheProofForTheAccountOfThisPhone(_ method: LoginMethod) async throws {
        let pending = try AccountDeletionVectors.sample("request-pending", from: "account")
        let proof = try AddressDeletionRig.signIn(method, account: nil)
        let rig = try AddressDeletionRig(methods: #"["\#(method)"]"#, then: proof + [pending.http()])
        try await rig.refuseTheCode()
        try await rig.withPage { page, _ in
            let title = method == .passkey ? "Use a passkey" : "Sign in with \(method.name)"
            let button = try #require(PairingReferenceTestsHelpers.controls(in: page.view).first { $0.accessibilityLabel == title })
            button.sendActions(for: .touchUpInside)
            try await readTestProgress { rig.flow.step == .hold }
        }
        let sent = EnrollFlowStub.sent(rig.host).dropFirst(2)
        for (request, recorded) in zip(sent, proof) {
            let body = try #require(recorded.requestBody.flatMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] })
            #expect(request.path == recorded.path)
            #expect(Set(request.bodyObject.keys) == Set(body.keys))
            #expect(request.bodyObject["intent"] as? String == body["intent"] as? String)
        }
        #expect(sent.first?.bodyObject["intent"] as? String == "account_delete")
        #expect(!rig.paths.contains("/v1/account/deletion"), "The proof alone must not delete anything")

        await rig.flow.confirmHold()
        #expect(rig.flow.step == .finished)
        let deletion = try #require(EnrollFlowStub.sent(rig.host).last)
        #expect(deletion.path == "/v1/account/deletion")
        #expect(deletion.stepUp == pending.request?.headers["CK-Step-Up"])
        #expect(EnrollFlowStub.remaining(rig.host) == 0 && EnrollFlowStub.unscripted(rig.host).isEmpty)
    }

    /// An account made with Apple may have no address. The service would refuse to send its code, so the page goes straight to
    /// the ways that people sign in with.
    @Test func anAccountWithoutAnAddressIsProvedByTheWayItSignsIn() async throws {
        let pending = try AccountDeletionVectors.sample("request-pending", from: "account")
        let again = EnrollFlowSamples.Case(name: "step-up", method: "POST", path: "/v1/account/deletion", authorization: nil,
                                           requestBody: nil, status: 403, headers: [:], body: Data(#"{"error":"step_up_required"}"#.utf8))
        let proof = try AddressDeletionRig.signIn(.apple, account: nil)
        let rig = try AddressDeletionRig(withoutAddress: proof + [again] + proof + [pending.http()])
        try await rig.withPage { page, window in
            @MainActor func press(_ title: String) throws {
                let control = try #require(PairingReferenceTestsHelpers.controls(in: page.view).first { $0.accessibilityLabel == title })
                control.sendActions(for: .touchUpInside)
            }
            #expect(!UIKitComparison.accessibility(in: window).compactMap(\.label).contains { $0.contains("email") })
            try press("Continue")
            try await readTestProgress { rig.flow.step == .chooseWay }
            page.view.layoutIfNeeded()
            let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
            #expect(labels.contains("Sign in with Apple") && labels.contains("Sign in with GitHub") && labels.contains("Use a passkey"), "\(labels)")
            #expect(!labels.contains("Sign in with email"), "\(labels)")
            try press("Sign in with Apple")
            try await readTestProgress { rig.flow.step == .hold }
        }
        // A proof that has expired leads back to the same ways, not to a code.
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .chooseWay)
        await rig.flow.prove(with: AddressReplies.prompt(.apple, host: rig.host))
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .finished)
        #expect(!rig.paths.contains("/v1/login/email/start"))
        #expect(EnrollFlowStub.remaining(rig.host) == 0 && EnrollFlowStub.unscripted(rig.host).isEmpty)
    }

    @Test(arguments: providers)
    func aProofOfAnotherAccountCountsForNothing(_ method: LoginMethod) async throws {
        let rig = try AddressDeletionRig(then: try AddressDeletionRig.signIn(method, account: "01K00000000000000000000E05"))
        try await rig.refuseTheCode()
        await rig.flow.prove(with: AddressReplies.prompt(method, host: rig.host))
        #expect(rig.flow.step == .addressHasAccount(rig.refusal))
        #expect(rig.flow.failureSentence == FirstUseSignInRig.mismatch)
        await rig.flow.confirmHold()
        #expect(!rig.paths.contains("/v1/account/deletion"))
        #expect(EnrollFlowStub.remaining(rig.host) == 0 && EnrollFlowStub.unscripted(rig.host).isEmpty)
    }

    @Test func aClosedWindowAndARefusedProofStayOnTheKnownWays() async throws {
        let start = try AddressReplies.recorded("Apple deletion start")
        let refused = try AddressReplies.refusal(finishing: .apple, methods: #"["passkey"]"#)
        let rig = try AddressDeletionRig(then: [start, start, refused])
        try await rig.refuseTheCode()
        await rig.flow.prove(with: AddressReplies.prompt(.apple, host: rig.host, cancels: true))
        #expect(rig.flow.step == .addressHasAccount(rig.refusal))
        #expect(rig.flow.failureSentence == nil && !rig.flow.isWorking)
        await rig.flow.prove(with: AddressReplies.prompt(.apple, host: rig.host))
        #expect(rig.flow.step == .addressHasAccount(PhoneLogin.AddressHasAccount(reply: refused.body)))
        await rig.flow.confirmHold()
        #expect(!rig.paths.contains("/v1/account/deletion"))
    }

    @Test func anExpiredProofLeadsBackToTheKnownWaysWithoutAnotherCode() async throws {
        let expired = Reply(name: "expired proof", method: "POST", path: "/v1/account/deletion", authorization: nil,
                            requestBody: nil, status: 403, headers: [:], body: Data(#"{"error":"step_up_required"}"#.utf8))
        let rig = try AddressDeletionRig(then: try AddressDeletionRig.signIn(.github, account: nil) + [expired])
        try await rig.refuseTheCode()
        await rig.flow.prove(with: AddressReplies.prompt(.github, host: rig.host))
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .addressHasAccount(rig.refusal))
        await rig.flow.confirmHold()
        #expect(rig.paths.filter { $0 == "/v1/account/deletion" }.count == 1)
        #expect(rig.paths.filter { $0 == "/v1/login/email/start" }.count == 1)
    }

    // MARK: Pictures

    @Test(arguments: ["one-way", "two-ways", "no-known-way", "before-deletion"], ["light", "dark", "largest"])
    func drawsThePage(_ name: String, _ look: String) async throws {
        let methods = ["one-way": #"["github"]"#, "no-known-way": "[]"][name] ?? #"["github","passkey"]"#
        let refusal = PhoneLogin.AddressHasAccount(reply: try AddressReplies.body(methods))
        let page: UIViewController
        let deletion = try AddressDeletionRig(methods: methods, then: [])
        let rig = try FirstUseSignInRig(availability: .all)
        if name == "before-deletion" {
            try await deletion.refuseTheCode()
            page = deletion.page()
        } else {
            rig.login.useMethodChooserForFirstUse()
            rig.login.setFixtureStep(.addressHasAccount(.init(method: .email, refusal: refusal, offersSecondAccount: true)))
            let navigation = UINavigationController(rootViewController: PairingSignInController(model: rig.model, login: rig.login))
            navigation.setNavigationBarHidden(true, animated: false)
            page = navigation
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        try await AppearanceProbe.withWindow(in: scene, style: look == "dark" ? .dark : .light,
            category: look == "largest" ? .accessibilityExtraExtraExtraLarge : .large, make: { page }) { window, _ in
            try await readTestProgress { rig.labels(in: window).contains(refusal.sentence) }
            let shown = try #require(((page as? UINavigationController)?.topViewController ?? page) as? MenuScrollPage)
            let bottom = max(0, shown.scroll.contentSize.height - shown.scroll.bounds.height)
            for offset in Array(stride(from: 0, to: bottom, by: max(1, shown.scroll.bounds.height * 0.8))) + [bottom] {
                shown.scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                window.layoutIfNeeded()
                let cuts = UIKitComparison.truncations(in: window)
                #expect(cuts.isEmpty, "\(name): \(cuts.map(\.description))")
                guard offset == 0 || offset == bottom, let folder = try TestRenders.folder("address-has-account") else { continue }
                let file = "\(name)-\(look)\(offset == 0 ? "" : "-end").png"
                try UIKitComparison.capture(window).png.write(to: folder.appendingPathComponent(file), options: .atomic)
            }
        }
    }

    // MARK: Steps

    private func startFromList(_ method: LoginMethod, _ rig: FirstUseSignInRig, _ navigation: UINavigationController) async throws {
        let title = switch method {
        case .passkey: "Use a passkey"
        case .email: "Sign in with email"
        default: "Sign in with \(method.name)"
        }
        // The list draws its buttons again after the attempt before has ended. Until then the button of that attempt is enabled for its
        // look, but takes no touch and does nothing.
        try await readTestProgress("Expected \(title) on the list") {
            // The page above it can still show, and nobody can press anything while iOS has something else in front.
            guard navigation.transitionCoordinator == nil, let page = navigation.topViewController?.viewIfLoaded,
                  page.window?.windowScene?.activationState == .foregroundActive else { return false }
            return PairingReferenceTestsHelpers.controls(in: page).contains { $0.accessibilityLabel == title && $0.isEnabled && $0.isUserInteractionEnabled }
        }
        guard method == .email else {
            return try await rig.press(title, in: navigation)
        }
        try await rig.sendCode(in: navigation)
        try await rig.verify(in: navigation)
    }

    /// The page has the same title as the list, so its sentence tells them apart.
    private func waitForPage(_ sentence: String, _ rig: FirstUseSignInRig, _ navigation: UINavigationController,
                             _ window: UIWindow) async throws {
        let scene = window.windowScene
        try await readTestProgress(describing: { """
            Expected the page of the refusal; step \(rig.login.step), busy \(rig.login.isBusy), can choose \(rig.login.canChooseMethod), \
            attempts and their ends \(rig.login.signInGeneration), requests \(rig.requests.map(\.path)), pages \(navigation.viewControllers.count), moving \(navigation.transitionCoordinator != nil), \
            scene \(scene.map { "\($0.activationState.rawValue)" } ?? "none"), message \(String(describing: rig.login.message)); the last press: \(rig.lastPress)
            """ }) {
            navigation.viewControllers.count == 2 && navigation.transitionCoordinator == nil && !rig.login.isBusy
                && rig.labels(in: window).contains(sentence)
        }
    }

    private func secondAccountMembers(_ rig: FirstUseSignInRig, _ method: LoginMethod) -> [Bool?] {
        rig.requests.filter { $0.path == AddressReplies.finishingPath(method) }.map { $0.bodyObject["second_account"] as? Bool }
    }
}

/// The account service's recorded replies for this case.
@MainActor
enum AddressReplies {
    typealias Reply = EnrollFlowSamples.Case

    static let handle = String(repeating: "A", count: 43)
    static let code = "01234567"
    private static let nonce = String(repeating: "N", count: 43)
    private static let recordedMethods = #"["github"]"#

    /// The recorded refusal of a code by email, with other ways in it.
    static func body(_ methods: String = #"["github","passkey"]"#) throws -> Data {
        let recorded = String(decoding: try refusalSample("verify-address-has-account").body, as: UTF8.self)
        try #require(recorded.contains(recordedMethods))
        return Data(recorded.replacingOccurrences(of: recordedMethods, with: methods).utf8)
    }

    static func refusal(finishing method: LoginMethod, methods: String = #"["github","passkey"]"#) throws -> Reply {
        let recorded = try refusalSample(refusalName(method))
        try #require(recorded.path == finishingPath(method))
        return recorded.replying(with: try body(methods), status: recorded.status)
    }

    static func refusalName(_ method: LoginMethod) -> String {
        switch method {
        case .apple: "apple-native-address-has-account"
        case .google: "google-native-address-has-account"
        case .github, .passkey, .email: "verify-address-has-account"
        }
    }

    static func refusalSample(_ name: String, _ values: [String: String] = [:]) throws -> Reply {
        try recorded(name, in: "account-login-v3/address-has-account.json", values)
    }

    static func finishingPath(_ method: LoginMethod) -> String {
        switch method {
        case .apple: "/v1/login/apple/native/complete"
        case .google: "/v1/login/google/native/complete"
        case .github, .passkey, .email: "/v1/login/verify"
        }
    }

    static func start(_ method: LoginMethod) throws -> Reply {
        switch method {
        case .apple: try recorded("Apple returning start")
        case .google: try recorded("Google native start")
        case .github: try recorded("GitHub phone start")
        case .passkey: try recorded("Passkey phone start")
        case .email: .emailStart
        }
    }

    static func attempt(_ method: LoginMethod, ending last: Reply) throws -> [Reply] {
        [try start(method)] + (method == .passkey ? [try recorded("Passkey phone callback")] : []) + [last]
    }

    static func completion(_ method: LoginMethod, account: String) throws -> Reply {
        try recorded("\(method.name) phone sign-in", ["<account_jwt>": EnrollFlowSamples.accountJWT(account)])
    }

    /// One of the service's recorded replies, with its placeholders filled.
    static func recorded(_ name: String, in file: String = "account-login-v3/phone-replies.json",
                         _ values: [String: String] = [:]) throws -> Reply {
        struct Vector: Decodable {
            struct Request: Decodable { let method: String; let path: String; let body: String? }
            let name: String
            let request: Request
            let status: Int
            let headers: [String: String]
            let body: String
        }
        let source = TestFolders.fixtures
            .appendingPathComponent("\(file)")
        let vector = try #require(JSONDecoder().decode([Vector].self, from: Data(contentsOf: source)).first { $0.name == name },
                                  "No recorded reply \(name)")
        let fields = ["<login_handle>": handle, "<nonce>": nonce, "<signin_context>": "test-context", "<code>": code,
                      "<email_code>": code, "<webauthn_challenge>": "AA"].merging(values) { $1 }
        let body = fields.reduce(vector.body) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        return Reply(name: name, method: vector.request.method, path: vector.request.path, authorization: nil,
                     requestBody: vector.request.body, status: vector.status, headers: vector.headers, body: Data(body.utf8))
    }

    static func prompt(_ method: LoginMethod, host: String, cancels: Bool = false) -> LoginProviderPrompt {
        func act() throws { if cancels { throw CancellationError() } }
        switch method {
        case .apple:
            return .apple(ClosurePhoneLoginPrompt { _ in try act(); return .init(identityToken: "apple-proof", authorizationCode: "apple-code") })
        case .google:
            return .google(ClosurePhoneLoginPrompt { _ in try act(); return .init(idToken: "google-proof") })
        case .github:
            return .github(ClosurePhoneLoginPrompt { start in
                try act()
                let code = String(repeating: "X", count: 43)
                return try #require(URL(string: "https://\(host)/v1/login/app-return?login_handle=\(start.loginHandle)&code=\(code)"))
            })
        case .passkey:
            return .passkey(ClosurePhoneLoginPrompt { _ in
                try act()
                return .init(credentialID: Data([1]), clientDataJSON: Data([2]), authenticatorData: Data([3]), signature: Data([4]))
            })
        case .email:
            preconditionFailure("A code by email has no window")
        }
    }
}

/// The proof before "Delete account", whose code by email is refused.
@MainActor
private final class AddressDeletionRig {
    typealias Reply = EnrollFlowSamples.Case

    let host: String
    let refusal: PhoneLogin.AddressHasAccount
    private(set) var refreshes = 0
    private let client: AccountClient
    private let accountID: String
    private let email: String
    lazy var flow = AccountDeletionRequestFlow(email: email, accountID: accountID, client: client,
                                               toasts: ToastCenter(), readAgain: { [weak self] in
                                                   self?.refreshes += 1
                                                   return false
                                               })

    /// An account without an address: the service is asked for no code.
    init(withoutAddress replies: [Reply]) throws {
        email = ""
        refusal = PhoneLogin.AddressHasAccount(reply: Data())
        accountID = try AccountClient.accountID(fromJWT: Self.credentials().jwt)
        (client, host) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(), cases: replies)
    }

    init(methods: String = #"["github","passkey"]"#, then replies: [Reply]) throws {
        email = "person@example.com"
        let refused = try AddressReplies.refusal(finishing: .email, methods: methods)
        refusal = PhoneLogin.AddressHasAccount(reply: refused.body)
        accountID = try AccountClient.accountID(fromJWT: Self.credentials().jwt)
        (client, host) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(), cases: [.emailStart, refused] + replies)
    }

    /// The token and the proof that the recorded deletion request was made with.
    private static func credentials() throws -> (jwt: String, proof: String) {
        let request = try #require(AccountDeletionVectors.sample("request-pending", from: "account").request)
        return (String(try #require(request.headers["Authorization"]).dropFirst("Bearer ".count)),
                try #require(request.headers["CK-Step-Up"]))
    }

    /// The recorded sign-in with `method` that proves a deletion, for the
    /// account of this phone or for another one.
    static func signIn(_ method: LoginMethod, account: String?) throws -> [Reply] {
        let (jwt, proof) = try credentials()
        let values = ["<account_jwt>": account.map(EnrollFlowSamples.accountJWT) ?? jwt, "<attestation>": proof]
        let calls = method == .passkey ? ["start", "callback", "sign-in"] : ["start", "sign-in"]
        return try calls.map { try AddressReplies.recorded("\(method.name) deletion \($0)", values) }
    }

    var paths: [String] { EnrollFlowStub.sent(host).map(\.path) }

    func refuseTheCode() async throws {
        await flow.begin()
        try #require(flow.step == .code)
        await flow.editCode(AddressReplies.code)
        try #require(flow.step == .addressHasAccount(refusal))
    }

    func page() -> AccountDeletionRequestPage {
        AccountDeletionRequestPage(flow: flow, availability: .all,
                                   makePrompt: { [host] in AddressReplies.prompt($0, host: host) }, close: {})
    }

    func withPage(_ body: @MainActor (AccountDeletionRequestPage, UIWindow) async throws -> Void) async throws {
        let page = page()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in try await body(page, window) }
    }
}
