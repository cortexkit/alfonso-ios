import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct AccountDeletionRequestTests {
    @Test func emailStepUsesDeletionIntentAndDoesNotSendTheRequest() async throws {
        let rig = try makeFlow()
        await rig.flow.begin()
        #expect(rig.flow.step == .code)
        await rig.flow.editCode("8946")
        #expect(EnrollFlowStub.sent(rig.host).count == 1)
        await rig.flow.editCode("89464549")
        #expect(rig.flow.step == .hold)
        let requests = EnrollFlowStub.sent(rig.host)
        #expect(requests.map(\.path) == ["/v1/login/email/start", "/v1/login/verify"])
        #expect(requests[0].bodyObject as? [String: String] == ["email": "person@example.com", "intent": "account_delete"])
        #expect(requests[1].bodyObject as? [String: String] == ["login_handle": "code-login", "code": "89464549"])
    }

    @Test func recordedPendingReplyReturnsToTheFreshDeviceRead() async throws {
        let pending = try AccountDeletionVectors.sample("request-pending", from: "account")
        let rig = try makeFlow(result: pending.http())
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .finished)
        #expect(rig.refreshes.value == 1)
        let remembered = try #require(rig.refreshes.remembered)
        #expect(try FedAccountDeletionRequest.read.decodeReply(remembered, statusCode: 200)?.state == .pending)
        let post = try #require(EnrollFlowStub.sent(rig.host).last)
        #expect(post.method == "POST")
        #expect(post.path == "/v1/account/deletion")
        #expect(post.body == Data("{}".utf8))
        #expect(post.authorization == pending.request?.headers["Authorization"])
        #expect(post.stepUp == pending.request?.headers["CK-Step-Up"])
    }

    @Test func disabledRouteShowsOnlyTheApprovedSentenceAndNeverRetries() async throws {
        let rig = try makeFlow(result: reply(status: 404, code: "not_found"))
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        await rig.flow.confirmHold()
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .finished)
        #expect(rig.flow.failureSentence == nil)
        #expect(rig.toasts.current?.text == "Deleting an account isn't available right now.")
        #expect(EnrollFlowStub.sent(rig.host).filter { $0.path == "/v1/account/deletion" }.count == 1)
        #expect(rig.refreshes.value == 0)
    }

    @Test func anExpiredAttestationRequestsANewCodeInsteadOfResending() async throws {
        let fresh = EnrollFlowSamples.Case(name: "fresh-code", method: "POST", path: "/v1/login/email/start",
            authorization: nil, requestBody: nil, status: 200, headers: [:],
            body: Data(#"{"status":"pending","login_handle":"fresh-handle"}"#.utf8))
        let rig = try makeFlow(result: reply(status: 403, code: "step_up_required"), afterwards: [fresh])
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        await rig.flow.confirmHold()
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .code)
        #expect(rig.flow.code.isEmpty)
        #expect(EnrollFlowStub.sent(rig.host).map(\.path) == [
            "/v1/login/email/start", "/v1/login/verify", "/v1/account/deletion", "/v1/login/email/start",
        ])
    }

    @Test func refusalUsesOnlyCodeAndTheOnlyAdminPageReturnsToSettings() async throws {
        let failure = try AccountDeletionVectors.sample("request-org-admin-required", from: "account").http()
        let rig = try makeFlow(result: failure)
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .onlyAdmin)
        #expect(rig.flow.failureSentence == nil)
        rig.flow.acknowledgeOnlyAdmin()
        #expect(rig.flow.step == .finished)
    }

    // MARK: Failures are sentences

    nonisolated static let refused = "The account service refused this. Nothing was deleted. Try again later."
    nonisolated static let unreachable = "Couldn't reach the account service. Nothing was deleted. Try again."
    nonisolated static let unanswered = "The account service didn't answer. Your account may be waiting to be deleted. "
        + "Try again, or look in Settings."

    @Test(arguments: [
        (429, "rate_limited", refused), (409, "a_code_of_tomorrow", refused), (400, "bad_request", refused),
        (503, "approval_unavailable", "Your account is changing how it approves new devices. Try again in a minute."),
        (409, "account_deletion_pending",
         "This account is waiting to be deleted. No device can join it until the deletion is cancelled."),
    ])
    func aRefusedRequestIsASentenceAndNeverItsCode(_ status: Int, _ code: String, _ sentence: String) async throws {
        let rig = try makeFlow(result: reply(status: status, code: code))
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .hold)
        #expect(rig.refreshes.value == 0)
        try await expectOnPage(sentence, code: code, rig.flow)
    }

    @Test(arguments: [
        (200, #"{"status":"invalid"}"#, "That code didn’t match. Check the digits and try again.", "invalid", true),
        (200, #"{"status":"expired"}"#, "That code expired. Request a new one.", "expired\"", false),
        (200, #"{"status":"too_many_attempts"}"#, "Too many attempts. Request a new code.", "too_many_attempts", false),
        (200, #"{"status":"status_of_tomorrow"}"#, "Couldn’t verify the code.", "status_of_tomorrow", true),
        (429, #"{"error":"rate_limited"}"#, refused, "rate_limited", true),
        (400, #"{"error":"a_code_of_tomorrow"}"#, refused, "a_code_of_tomorrow", true),
        (200, #"{"status":"complete","account_jwt":"<other>","attestation":"proof"}"#,
         "That’s a different account. This phone is still linked to the original one.", "account_mismatch", true),
        (200, #"{"status":"complete","account_jwt":"<own>"}"#, "Couldn’t verify the code.", "step_up_required", true),
    ])
    func aFailedCodeIsASentenceAndNeverItsCode(_ status: Int, _ body: String, _ sentence: String, _ code: String,
                                               _ staysOnTheCode: Bool) async throws {
        let request = try #require(AccountDeletionVectors.sample("request-pending", from: "account").request)
        let own = String(try #require(request.headers["Authorization"]).dropFirst("Bearer ".count))
        let filled = body.replacingOccurrences(of: "<own>", with: own)
            .replacingOccurrences(of: "<other>", with: EnrollFlowSamples.accountJWT("01K00000000000000000000E05"))
        let rig = try makeFlow(verify: (status, filled))
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        // A code that is used up leads back to where the next one is asked for.
        #expect(rig.flow.step == (staysOnTheCode ? .code : .overview))
        try await expectOnPage(sentence, code: code, rig.flow)
        await rig.flow.confirmHold()
        #expect(EnrollFlowStub.sent(rig.host).count == 2)
    }

    @Test(arguments: [URLError.Code.notConnectedToInternet, .timedOut])
    func anUnreachableServiceBeforeTheRequestDeletedNothing(_ code: URLError.Code) async throws {
        let flow = try unreachableFlow(code)
        await flow.begin()
        #expect(flow.step == .overview)
        try await expectOnPage(Self.unreachable, code: "request_failed", flow)
    }

    @Test(arguments: [(422, "We can't send email to this address."), (400, refused)])
    func anAddressThatTakesNoEmailIsSaidWithoutAdvice(_ status: Int, _ sentence: String) async throws {
        let rig = try makeFlow(start: .undeliverableEmail(status: status))
        await rig.flow.begin()
        #expect(rig.flow.step == .overview)
        try await expectOnPage(sentence, code: "email_undeliverable", rig.flow)
    }

    /// The service answers 200 here, but sends no code.
    @Test func tooManyCodesForTheAddressDontOpenTheCodePage() async throws {
        let rig = try makeFlow(start: .rateLimitedCode)
        await rig.flow.begin()
        #expect(rig.flow.step == .overview)
        await rig.flow.editCode("89464549")
        #expect(EnrollFlowStub.sent(rig.host).map(\.path) == ["/v1/login/email/start"])
        try await expectOnPage("Couldn’t email you a code.", code: "rate_limited", rig.flow)
    }

    @Test func tooManyCodesAfterAnExpiredProofLeadBackToTheOverview() async throws {
        let rig = try makeFlow(result: reply(status: 403, code: "step_up_required"), afterwards: [.rateLimitedCode])
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .overview)
        try await expectOnPage("Couldn’t email you a code.", code: "rate_limited", rig.flow)
    }

    /// Only a request that never left the phone allows "Nothing was deleted".
    /// Any other lost answer is settled by reading the state again.
    @Test(arguments: [URLError.Code.cannotConnectToHost, .networkConnectionLost, .timedOut], [false, true])
    func aLostAnswerToTheRequestIsSettledByReadingAgain(_ code: URLError.Code, _ isWaiting: Bool) async throws {
        let rig = try makeFlow(isWaiting: isWaiting)
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        try #require(rig.flow.step == .hold)
        EnrollFlowStub.failNextCall(rig.host, path: "/v1/account/deletion", with: code)
        await rig.flow.confirmHold()
        let neverLeft = code == .cannotConnectToHost
        #expect(rig.refreshes.value == (neverLeft ? 0 : 1))
        #expect(rig.flow.step == (isWaiting && !neverLeft ? .finished : .hold))
        guard rig.flow.step == .hold else {
            #expect(rig.flow.failureSentence == nil)
            return
        }
        try await expectOnPage(neverLeft ? Self.unreachable : Self.unanswered, code: "request_failed", rig.flow)

        // Asking again sends the same proof, for which the service returns the same deletion.
        EnrollFlowStub.script(rig.host, [try AccountDeletionVectors.sample("request-repeat-same-attestation", from: "account").http()])
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .finished && rig.flow.failureSentence == nil)
        let requests = EnrollFlowStub.sent(rig.host).filter { $0.path == "/v1/account/deletion" }
        #expect(requests.count == 2)
        #expect(requests.first?.stepUp != nil && requests.first?.stepUp == requests.last?.stepUp)
    }

    @Test func aRefusalAfterALostAnswerDoesntSayThatNothingWasDeleted() async throws {
        let rig = try makeFlow()
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        EnrollFlowStub.failNextCall(rig.host, path: "/v1/account/deletion", with: .timedOut)
        await rig.flow.confirmHold()
        #expect(rig.flow.failureSentence == Self.unanswered)
        // The first request may have been accepted, whatever happens to the second.
        EnrollFlowStub.script(rig.host, [reply(status: 429, code: "rate_limited")])
        await rig.flow.confirmHold()
        try await expectOnPage(Self.unanswered, code: "rate_limited", rig.flow)
        EnrollFlowStub.failNextCall(rig.host, path: "/v1/account/deletion", with: .notConnectedToInternet)
        await rig.flow.confirmHold()
        #expect(rig.flow.failureSentence == Self.unanswered)
    }

    @Test(arguments: [(200, "{}"), (200, "not an answer"), (502, "<html>Bad gateway</html>")])
    func anUnreadableAnswerToTheRequestDoesntSayThatNothingWasDeleted(_ status: Int, _ body: String) async throws {
        let unreadable = EnrollFlowSamples.Case(name: "unreadable", method: "POST", path: "/v1/account/deletion", authorization: nil,
            requestBody: nil, status: status, headers: [:], body: Data(body.utf8))
        let rig = try makeFlow(result: unreadable)
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        await rig.flow.confirmHold()
        #expect(rig.flow.step == .hold && rig.refreshes.value == 1)
        try await expectOnPage(Self.unanswered, code: "malformed_reply", rig.flow)
    }

    @Test func aDeletionThatHasBegunClosesThePageAlthoughTheAnswerWasLost() async throws {
        let gate = try AccountDeletionVectors.gate()
        let generation = try gate.activeGeneration()
        let rig = try makeFlow(gate: gate, onRead: {
            gate.reportDeleted(accountID: "01KDY02188DE1E710000000001", generation: generation)
        })
        await rig.flow.begin()
        await rig.flow.editCode("89464549")
        EnrollFlowStub.failNextCall(rig.host, path: "/v1/account/deletion", with: .timedOut)
        await rig.flow.confirmHold()
        #expect(gate.isDeleted)
        #expect(rig.flow.step == .finished && rig.flow.failureSentence == nil)
    }

    @Test(arguments: [("device-read-pending", true), ("device-read-cancelled", false), ("device-read-null", false)])
    func readingAgainKnowsADeletionThatWaits(_ sample: String, _ isWaiting: Bool) async throws {
        let (client, _) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(),
                                                        cases: [try AccountDeletionVectors.sample(sample).http()])
        let center = AccountDeletionCenter(calls: AccountDeletionCalls(transport: client, bearer: { "test-credential" }))
        #expect(await center.isWaitingAfterReading() == isWaiting)
        // The next read gets no usable answer, which changes nothing that is known.
        #expect(await center.isWaitingAfterReading() == isWaiting)
    }

    private func expectOnPage(_ sentence: String, code: String, _ flow: AccountDeletionRequestFlow) async throws {
        #expect(flow.failureSentence == sentence)
        let page = AccountDeletionRequestPage(flow: flow, close: {})
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.keyWindow != nil })
        try await AppearanceProbe.withWindow(in: scene, make: { page }) { window, _ in
            // The overview is longer than the screen, and the sentence stands at its end.
            let bottom = max(0, page.scroll.contentSize.height + page.scroll.adjustedContentInset.bottom - page.scroll.bounds.height)
            page.scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            window.layoutIfNeeded()
            let labels = UIKitComparison.accessibility(in: window).compactMap(\.label)
            #expect(labels.contains(sentence))
            #expect(!labels.contains { $0.contains(code) || $0.contains("_") })
        }
    }

    private func unreachableFlow(_ code: URLError.Code) throws -> AccountDeletionRequestFlow {
        let (client, host) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(), cases: [])
        EnrollFlowStub.failNextCall(host, path: "/v1/login/email/start", with: code)
        return AccountDeletionRequestFlow(email: "person@example.com", accountID: "01K00000000000000000000E04", client: client,
                                          toasts: ToastCenter(), readAgain: { false })
    }

    @Test func verifyAttestationAndErasingReplyUseProductionDecoders() async throws {
        let completed = try AccountDeletionVectors.sample("completed-verify", from: "account").http()
        let erasing = try AccountDeletionVectors.sample("request-erasing", from: "account").http()
        let (client, _) = AccountDeletionVectors.client(gate: try AccountDeletionVectors.gate(), cases: [completed])
        let verified = try await client.verifyEmailLogin(loginHandle: "test-handle", code: "89464549")
        #expect(verified.attestation?.isEmpty == false)
        let result = try AccountDeletionRequestReply(erasing.body)
        #expect(result.status == .erasing)
        #expect(result.deletion.state == .erasing)
        #expect(result.appleRevocation == .none)
    }

    @Test func accountServiceRefusalClosesTheAccountBeforeAnotherRequest() async throws {
        let refusal = try AccountDeletionVectors.sample("request-account-deleted", from: "account")
        let recorded = try refusal.http()
        let token = try #require(recorded.bearer)
        let proof = try #require(refusal.request?.headers["CK-Step-Up"])
        let gate = try AccountDeletionVectors.gate()
        var (client, host) = AccountDeletionVectors.client(gate: gate, cases: [recorded])
        let accountID = try AccountClient.accountID(fromJWT: token)
        client.pinnedAccountID = { accountID }
        let login = AccountClient.VerifiedLogin(accountJWT: token, signinContext: nil, attestation: proof)
        await #expect(throws: FedPushServiceRefusal.accountDeleted) {
            try await client.requestAccountDeletion(authorization: login)
        }
        #expect(gate.isDeleted)
        await #expect(throws: FedFailure.accountDeleted) {
            try await client.requestAccountDeletion(authorization: login)
        }
        #expect(EnrollFlowStub.sent(host).count == 1)
    }

    /// Someone who signed in with a passkey, or with an Apple account that shares no address, can delete the account, too.
    @Test(arguments: ["person@example.com", ""])
    func settingsOfferItWithAndWithoutAnAddress(_ email: String) throws {
        let page = try AccountDeletionRenderTests().settings(AccountDeletionRenderTestsHelpers.approvalScreen(), showsDeletionRequest: true, email: email)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 3_000))
        defer { window.isHidden = true }
        window.rootViewController = page
        window.isHidden = false
        window.layoutIfNeeded()
        #expect(UIKitComparison.visibleTexts(in: window).contains("Delete account"))
    }

    @Test func rendersTheRequestScreens() async throws {
        guard let folder = try TestRenders.folder("") else { return }
        let render = AccountDeletionRenderTests()
        let approval = try AccountDeletionRenderTestsHelpers.approvalScreen()
        try await render.draw("01-settings-row", page: render.settings(approval, showsDeletionRequest: true), into: folder)
        func overview() throws -> AccountDeletionRequestPage {
            AccountDeletionRequestPage(flow: try makeFlow().flow, close: {})
        }
        try await render.draw("02-page", page: try overview(), into: folder)
        try await render.draw("02-page-dark", page: try overview(), style: .dark, into: folder)
        let end = try overview()
        try await render.draw("02-page-end", page: end, into: folder) { _ in
            let scroll = end.scroll
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            try #require(bottom > 0)
            scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        }
        let large = try overview()
        try await render.draw("02-page-ax5", page: large, category: .accessibilityExtraExtraExtraLarge, into: folder) { page in
            let window = try #require(page.view.window)
            let scroll = large.scroll
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            let strideSize = max(1, scroll.bounds.height / 2)
            for offset in Array(stride(from: 0 as CGFloat, to: bottom, by: strideSize)) + [bottom] {
                scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
                scroll.layoutIfNeeded()
                #expect(UIKitComparison.truncations(in: window).isEmpty)
            }
            scroll.setContentOffset(.zero, animated: false)
        }
        let refusal = try AccountDeletionVectors.sample("request-org-admin-required", from: "account").http()
        let rig = try makeFlow(result: refusal)
        await rig.flow.begin()
        try await render.draw("03-code", page: AccountDeletionRequestPage(flow: rig.flow, close: {}), into: folder)
        await rig.flow.editCode("89464549")
        try await render.draw("05-hold", page: AccountDeletionRequestPage(flow: rig.flow, close: {}), into: folder)
        try await render.draw("05-hold-mid", page: AccountDeletionRequestPage(flow: rig.flow, close: {}), into: folder) { page in
            func hold(_ view: UIView) -> PaperHoldButton? {
                if let button = view as? PaperHoldButton { return button }
                return view.subviews.lazy.compactMap(hold).first
            }
            try #require(hold(page.view)).setProgressForRendering(0.5)
        }
        let hold = AccountDeletionRequestPage(flow: rig.flow, close: {})
        try await render.draw("09-only-admin", page: hold, into: folder) { _ in
            await hold.submitFromHold()
            #expect(rig.flow.step == .onlyAdmin)
            for _ in 0..<100 where hold.presentedViewController?.viewIfLoaded?.window == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(hold.presentedViewController?.viewIfLoaded?.window != nil)
        }
    }

    private final class Counter {
        var value = 0
        var remembered: Data?
    }

    private func makeFlow(result: EnrollFlowSamples.Case? = nil, afterwards: [EnrollFlowSamples.Case] = [],
                          verify verifyReply: (status: Int, body: String)? = nil, isWaiting: Bool = false,
                          start: EnrollFlowSamples.Case? = nil, gate: AccountDeletionGate? = nil, onRead: @escaping () -> Void = {}) throws
        -> (flow: AccountDeletionRequestFlow, host: String, toasts: ToastCenter, refreshes: Counter)
    {
        let requests = try #require(AccountDeletionVectors.sample("request-pending", from: "account").request)
        let token = try #require(requests.headers["Authorization"]).dropFirst("Bearer ".count)
        let stepUp = try #require(requests.headers["CK-Step-Up"])
        let body = try JSONSerialization.data(withJSONObject: ["status": "complete", "account_jwt": String(token), "attestation": stepUp])
        let accepted = EnrollFlowSamples.Case(name: "email-start", method: "POST", path: "/v1/login/email/start",
            authorization: nil, requestBody: nil, status: 200, headers: [:],
            body: Data(#"{"status":"pending","login_handle":"code-login"}"#.utf8))
        let verify = EnrollFlowSamples.Case(name: "email-verify", method: "POST", path: "/v1/login/verify",
            authorization: nil, requestBody: nil, status: verifyReply?.status ?? 200, headers: [:],
            body: verifyReply.map { Data($0.body.utf8) } ?? body)
        let (client, host) = AccountDeletionVectors.client(gate: try gate ?? AccountDeletionVectors.gate(), cases: [start ?? accepted, verify] + [result].compactMap { $0 } + afterwards)
        let toasts = ToastCenter()
        let refreshes = Counter()
        let flow = AccountDeletionRequestFlow(email: "person@example.com", accountID: try AccountClient.accountID(fromJWT: String(token)),
            client: client, toasts: toasts, rememberPending: { refreshes.remembered = $0 },
            readAgain: {
                refreshes.value += 1
                onRead()
                return isWaiting
            })
        return (flow, host, toasts, refreshes)
    }

    private func reply(status: Int, code: String) -> EnrollFlowSamples.Case {
        .init(name: code, method: "POST", path: "/v1/account/deletion", authorization: nil,
              requestBody: nil, status: status, headers: [:], body: Data("{\"error\":\"\(code)\"}".utf8))
    }
}

private extension EnrollFlowSamples.Case {
    static var rateLimitedCode: Self {
        emailStart.replying(with: Data(#"{"login_handle":"unused-handle","status":"rate_limited","expires_in":600}"#.utf8))
    }
}
