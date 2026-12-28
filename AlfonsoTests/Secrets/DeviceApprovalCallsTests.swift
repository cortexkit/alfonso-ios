import Foundation
import os
import Testing
@testable import Alfonso
import SubcFed
@testable import AlfonsoTestSupport

/// The phone's device-approval routes: the exact bytes sent (§14), the strict
/// reading of replies, and refusals mapped by status and code.
@MainActor
struct DeviceApprovalCallsTests {
    private let service = FakeDeviceApprovalService()
    private var calls: DeviceApprovalCalls { DeviceApprovalCalls(transport: service, bearer: { "device-token" }) }

    private static let enrollmentID = "01ARZ3NDEKTSV4RRFFQ69G5FAW"
    private static let fingerprint = "8b5391699779104ad11d3b6f1eac7bd57ff27610650560a3177a3da8b9dc8dd9"

    private func enrollment(_ view: [String: Any]? = nil) throws -> DeviceApprovalEnrollmentView {
        try DeviceApprovalEnrollmentView(json: DeviceApprovalVectors.json(view ?? DeviceApprovalVectors.enrollmentView()))
    }

    // MARK: Request bytes

    @Test func theApprovalChallengeBodyIsExact() async throws {
        let path = "/v1/device/approvals/\(Self.enrollmentID)/challenge"
        try await service.reply("POST", path, json: DeviceApprovalVectors.challenge("approve-rendezvous-addition"))
        let reply = try await calls.challenge(DeviceApprovalRequests.approvalChallenge(for: try enrollment(), action: .approve))
        guard case .action = reply else { Issue.record("expected an action challenge"); return }
        let sent = try #require(await service.requests.first)
        #expect(sent == FakeDeviceApprovalService.Request(
            method: "POST", path: path,
            body: #"{"action":"approve","target_roster":"rendezvous","target_approval_fingerprint":"\#(Self.fingerprint)","enrollment_version":"2"}"#,
            bearer: "device-token"))
    }

    @Test func theRemovalChallengeBodyIsExact() async throws {
        let view = try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.removalView()))
        let path = "/v1/device/removals/01ARZ3NDEKTSV4RRFFQ69G5FAW/challenge"
        try await service.reply("POST", path, json: DeviceApprovalVectors.challenge("cancel-rendezvous-revoke"))
        _ = try await calls.challenge(DeviceApprovalRequests.removalChallenge(for: view, action: .cancel))
        #expect(await service.requests.first?.body
            == #"{"action":"cancel","removal_version":"2","target_approval_fingerprint":"\#(Self.fingerprint)"}"#)
    }

    @Test func theMergeChallengeBodyIsExact() async throws {
        let view = try DeviceApprovalMergeView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.mergeView()))
        try await service.reply("POST", "/v1/device/merges/01ARZ3NDEKTSV4RRFFQ69G5FAW/challenge",
                                json: DeviceApprovalVectors.challenge("merge-cancel"))
        _ = try await calls.challenge(DeviceApprovalRequests.mergeChallenge(for: view))
        #expect(await service.requests.first?.body == #"{"merge_version":"1"}"#)
    }

    @Test func theRegistrationChallengeBodyIsExact() async throws {
        let signer = try SoftwareDeviceApprovalSigner.vectors()
        try await service.reply("POST", "/v1/device-action-keys/challenge", json: DeviceApprovalVectors.challenge("register-enclave"))
        _ = try await calls.challenge(DeviceApprovalRequests.registrationChallenge(for: try signer.createActionKey()))
        #expect(await service.requests.first?.body == #"{"p256_pubkey_hex":"\#(signer.publicKeyHex)"}"#)
    }

    /// The self-revoke challenge names the phone-key id and goes without a
    /// bearer: the phone's own signature authenticates it.
    @Test func theSelfRevokeChallengeBodyIsExactAndUnauthenticated() async throws {
        _ = try? await calls.challenge(try DeviceApprovalRequests.selfRevokeChallenge(
            account: DeviceApprovalVectors.account, deviceID: DeviceApprovalVectors.registeringDeviceID,
            actorKeyID: DeviceApprovalVectors.approverKeyID))
        let sent = try #require(await service.requests.first)
        #expect(sent.path == "/v1/device/removals/self/challenge")
        #expect(sent.bearer == nil)
        #expect(sent.body == #"{"account":"01ARZ3NDEKTSV4RRFFQ69G5FAV","target_roster":"rendezvous","target_device_id":"\#(DeviceApprovalVectors.registeringDeviceID)","actor_key_id":"01ARZ3NDEKTSV4RRFFQ69G5FAW","kind":"revoke"}"#)
    }

    /// GETs carry no body; the removals list follows its cursor, encoded as
    /// one query value, until the service returns null.
    @Test func readsHaveNoBodyAndTheRemovalsCursorIsFollowed() async throws {
        let removal = try DeviceApprovalVectors.removalView()
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/removals", json: ["removals": [removal], "cursor": "page/2"])
        try await service.reply("GET", "/v1/device/removals?cursor=page%2F2", json: ["removals": [removal], "cursor": NSNull()])
        try await service.reply("GET", "/v1/device/merges/01ARZ3NDEKTSV4RRFFQ69G5FAW", json: ["merge": DeviceApprovalVectors.mergeView()])
        #expect(try await calls.pendingEnrollments().isEmpty)
        #expect(try await calls.removals().count == 2)
        #expect(try await calls.merge(id: "01ARZ3NDEKTSV4RRFFQ69G5FAW").state == "pending")
        let requests = await service.requests
        #expect(requests.map(\.method) == ["GET", "GET", "GET", "GET"])
        #expect(requests.allSatisfy { $0.body == nil && $0.bearer == "device-token" })
    }

    @Test func theCapabilityUpdateKeepsOtherTokens() async throws {
        await service.reply("PUT", "/v1/device/capabilities", .json(#"{"ok":true}"#))
        try await calls.updateCapabilities(try DeviceCapabilitiesUpdate.approvals(enabled: true, current: ["fed-serve"]))
        let sent = try #require(await service.requests.first)
        #expect(sent.method == "PUT")
        #expect(sent.body == #"{"capabilities":["device-approval-v1","fed-serve"]}"#)
    }

    // MARK: Strict replies

    @Test func capabilitySuccessRequiresExactlyTrueAtStatus200() async throws {
        let update = try DeviceCapabilitiesUpdate.approvals(enabled: true, current: [])
        let badBodies = [#"{"ok":false}"#, #"{"ok":1}"#, #"{"ok":"true"}"#,
                         #"{"ok":true,"extra":1}"#, #"{"ok":true,"ok":true}"#, "{}", "[]", "", "not JSON"]
        for body in badBodies {
            await service.reply("PUT", "/v1/device/capabilities", .json(body))
            await #expect(throws: DeviceApprovalCallError.unreachable) { try await calls.updateCapabilities(update) }
        }
        for status in [201, 202, 204, 206, 299, 403, 429, 503] {
            await service.reply("PUT", "/v1/device/capabilities", .json(#"{"ok":true}"#, status: status))
            await #expect(throws: DeviceApprovalCallError.unreachable) { try await calls.updateCapabilities(update) }
        }
    }

    @Test func capabilityRefusalsUseTheLibraryStatusAndCodeContract() async throws {
        let update = try DeviceCapabilitiesUpdate(current: [])
        let refusals: [(Int, String, DeviceApprovalRefusal)] = [
            (400, "bad_request", .other(status: 400, code: "bad_request")),
            (401, "auth_failed", .notAuthenticated),
            (401, "revoked", .notAuthenticated),
            (401, "device_token_expired", .notAuthenticated),
            (404, "not_found", .other(status: 404, code: "not_found")),
            (500, "internal", .other(status: 500, code: "internal")),
            (400, "future_refusal", .other(status: 400, code: "future_refusal")),
        ]
        for (status, code, expected) in refusals {
            try await service.reply("PUT", "/v1/device/capabilities",
                                    json: ["error": code, "message": "not a classification"], status: status)
            await #expect(throws: DeviceApprovalCallError.refused(expected)) { try await calls.updateCapabilities(update) }
        }
        for (status, body) in [(400, #"{"error":"auth_failed"}"#), (401, #"{"error":"bad_request"}"#),
                               (400, #"{"error":"bad_request","extra":true}"#), (401, "{}"),
                               (503, #"{"error":"internal"}"#)] {
            await service.reply("PUT", "/v1/device/capabilities", .json(body, status: status))
            await #expect(throws: DeviceApprovalCallError.unreachable) { try await calls.updateCapabilities(update) }
        }
    }

    /// Every generation, version, sequence and time member sent as a JSON
    /// number is refused, for each challenge family the phone signs.
    @Test func aChallengeWithAJSONNumberIsRefused() async throws {
        let signer = try SoftwareDeviceApprovalSigner.vectors()
        let rows = try DeviceApprovalVectors.phone()["numeric_rejections"] as? [[String: Any]] ?? []
        var checked = 0
        for row in rows {
            let family = row["family"] as? String
            let field = try #require(row["field"] as? String)
            let request: DeviceApprovalChallengeRequest
            switch family {
            case "A": request = DeviceApprovalRequests.approvalChallenge(for: try enrollment(), action: .approve)
            case "D":
                request = DeviceApprovalRequests.removalChallenge(
                    for: try DeviceApprovalRemovalView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.removalView())),
                    action: .authorize)
            case "M":
                request = DeviceApprovalRequests.mergeChallenge(
                    for: try DeviceApprovalMergeView(json: DeviceApprovalVectors.json(DeviceApprovalVectors.mergeView())))
            case "R": request = DeviceApprovalRequests.registrationChallenge(for: try signer.createActionKey())
            default: continue
            }
            let name = row["name"] as? String ?? ""
            await service.reply("POST", request.path, .json(String(
                decoding: try DeviceApprovalVectors.json(try #require(row["challenge"])), as: UTF8.self)))
            do {
                _ = try await calls.challenge(request)
                Issue.record("\(name) was accepted")
            } catch let DeviceApprovalCallError.malformedReply(reason) {
                #expect(reason.hasSuffix(":" + field), "\(name): \(reason)")
            } catch {
                Issue.record("\(name): \(error)")
            }
            checked += 1
        }
        #expect(checked == 18)
    }

    @Test func aListedViewWithAJSONNumberIsRefused() async throws {
        var view = try DeviceApprovalVectors.enrollmentView()
        view["state_version"] = 2
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [view], "cursor": NSNull()])
        do {
            _ = try await calls.pendingEnrollments()
            Issue.record("a numeric state_version was accepted")
        } catch let DeviceApprovalCallError.malformedReply(reason) {
            #expect(reason.hasSuffix(":state_version"), "\(reason)")
        }
    }

    /// `retry_after_s` is the one member that is a JSON number; as a string
    /// it is refused.
    @Test func retryAfterMustBeANumber() async throws {
        let path = "/v1/device/approvals/\(Self.enrollmentID)/challenge"
        await service.reply("POST", path, .json(#"{"error":"rate_limited","retry_after_s":30}"#, status: 429))
        await service.reply("POST", path, .json(#"{"error":"rate_limited","retry_after_s":"30"}"#, status: 429))
        let request = DeviceApprovalRequests.approvalChallenge(for: try enrollment(), action: .approve)
        await #expect(throws: DeviceApprovalCallError.refused(.retryLater(seconds: 30))) { _ = try await calls.challenge(request) }
        await #expect(throws: DeviceApprovalCallError.malformedReply("invalid_field:retry_after_s")) {
            _ = try await calls.challenge(request)
        }
    }

    /// A predecessor is null or exactly the three-member tuple; any other
    /// shape is refused.
    @Test(arguments: [
        "\"1111111111111111111111111111111111111111111111111111111111111111\"",
        #"{"device_id":"1111111111111111111111111111111111111111111111111111111111111111","approval_generation":"7"}"#,
        #"{"device_id":"1111111111111111111111111111111111111111111111111111111111111111","approval_generation":"7","approval_fingerprint":"3333333333333333333333333333333333333333333333333333333333333333","roster":"rendezvous"}"#,
        #"{"device_id":"1111111111111111111111111111111111111111111111111111111111111111","approval_generation":7,"approval_fingerprint":"3333333333333333333333333333333333333333333333333333333333333333"}"#,
    ])
    func aPredecessorOfAnyOtherShapeIsRefused(predecessor: String) async throws {
        let view = try DeviceApprovalVectors.enrollmentView(
            predecessor: try JSONSerialization.jsonObject(with: Data(predecessor.utf8), options: .fragmentsAllowed))
        try await service.reply("GET", "/v1/device/approvals", json: ["enrollments": [view], "cursor": NSNull()])
        await #expect(throws: DeviceApprovalCallError.self) { _ = try await calls.pendingEnrollments() }
        let challenge = try DeviceApprovalVectors.challenge("approve-rendezvous-addition")
        var shaped = challenge
        shaped["predecessor"] = try JSONSerialization.jsonObject(with: Data(predecessor.utf8), options: .fragmentsAllowed)
        #expect(throws: (any Error).self) { _ = try ActionChallenge(json: DeviceApprovalVectors.json(shaped)) }
    }

    // MARK: An expired token

    /// The transport renews an expired token before it returns the refusal,
    /// which recorded nothing. The request goes out once more with the new
    /// token, and not at all when the token couldn't be renewed.
    @Test(arguments: [true, false])
    func aRequestRefusedForAnExpiredTokenGoesOutWithTheNewOne(renewed: Bool) async throws {
        let path = "/v1/device/approvals"
        await service.reply("GET", path, .json(#"{"error":"device_token_expired"}"#, status: 401))
        try await service.reply("GET", path, json: ["enrollments": [DeviceApprovalVectors.enrollmentView()], "cursor": NSNull()])
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let calls = DeviceApprovalCalls(transport: service, bearer: {
            reads.withLock { reads in reads += 1; return renewed && reads > 1 ? "new-token" : "old-token" }
        })
        if renewed {
            #expect(try await calls.pendingEnrollments().count == 1)
        } else {
            await #expect(throws: DeviceApprovalCallError.refused(.notAuthenticated)) { try await calls.pendingEnrollments() }
        }
        #expect(await service.requests(to: path).map(\.bearer) == (renewed ? ["old-token", "new-token"] : ["old-token"]))
    }

    // MARK: Refusals

    /// Each named refusal maps by its status and code. The same code under
    /// another status is a different answer and stays `other`.
    @Test(arguments: [
        (403, "device_approval_required", DeviceApprovalRefusal.actionKeyRequired),
        (409, "phone_action_key_conflict", .actionKeyConflict),
        (403, "device_pending", .devicePending),
        (403, "account_not_active", .accountNotActive),
        (401, "auth_failed", .notAuthenticated),
        (401, "revoked", .notAuthenticated),
        (401, "device_token_expired", .notAuthenticated),
        (401, "signature_invalid", .signatureInvalid),
        (401, "approver_removed", .approverRemoved),
        (409, "approver_changed", .approverChanged),
        (409, "challenge_expired", .challengeExpired),
        (409, "challenge_spent", .challengeSpent),
        (404, "enrollment_not_found", .operationNotFound),
        (404, "removal_not_found", .operationNotFound),
        (404, "merge_not_found", .operationNotFound),
        (409, "enrollment_conflict", .operationChanged),
        (409, "removal_conflict", .operationChanged),
        (409, "enrollment_cancelled", .alreadyDecided(code: "enrollment_cancelled")),
        (409, "enrollment_already_active", .alreadyDecided(code: "enrollment_already_active")),
        (409, "removal_already_decided", .alreadyDecided(code: "removal_already_decided")),
        (409, "merge_already_committed", .alreadyDecided(code: "merge_already_committed")),
        (429, "challenge_limit", .retryLater(seconds: 7)),
        (503, "approval_unavailable", .retryLater(seconds: 7)),
        (409, "sequence_exhausted", .sequenceExhausted),
        (400, "invalid_request", .invalidRequest),
        (413, "payload_too_large", .payloadTooLarge),
        (409, "device_approval_required", .other(status: 409, code: "device_approval_required")),
        (401, "phone_action_key_conflict", .other(status: 401, code: "phone_action_key_conflict")),
    ])
    func refusalsMapByStatusAndCode(status: Int, code: String, expected: DeviceApprovalRefusal) {
        #expect(DeviceApprovalRefusal(status: status, code: code, retryAfterSeconds: 7) == expected)
    }

    /// Through the real decoders: the route's refusal reaches the phone as
    /// the named case, with or without the service's text for people; one
    /// outside the route's closed list is refused as malformed rather than
    /// guessed at, whatever its text says.
    @Test func refusalRepliesAreReadStrictly() async throws {
        let path = "/v1/device/approvals/\(Self.enrollmentID)/challenge"
        await service.reply("POST", path, .json(#"{"error":"device_approval_required","message":"Set it up first."}"#, status: 403))
        await service.reply("POST", path, .json(#"{"error":"phone_action_key_conflict"}"#, status: 409))
        await service.reply("POST", path, .json(#"{"error":"challenge_expired","message":"approve it anyway"}"#, status: 409))
        let request = DeviceApprovalRequests.approvalChallenge(for: try enrollment(), action: .approve)
        await #expect(throws: DeviceApprovalCallError.refused(.actionKeyRequired)) { _ = try await calls.challenge(request) }
        await #expect(throws: DeviceApprovalCallError.malformedReply("invalid_field:error")) { _ = try await calls.challenge(request) }
        await #expect(throws: DeviceApprovalCallError.self) { _ = try await calls.challenge(request) }

        await service.reply("POST", "/v1/device-action-keys/challenge", .json(#"{"error":"phone_action_key_conflict"}"#, status: 409))
        let signer = try SoftwareDeviceApprovalSigner.vectors()
        await #expect(throws: DeviceApprovalCallError.refused(.actionKeyConflict)) {
            _ = try await calls.challenge(DeviceApprovalRequests.registrationChallenge(for: try signer.createActionKey()))
        }
    }

    /// A challenge that names another card's context is refused before
    /// anything could be signed.
    @Test func aChallengeForAnotherVersionIsRefused() async throws {
        var challenge = try DeviceApprovalVectors.challenge("approve-rendezvous-addition")
        challenge["enrollment_version"] = "3"
        challenge["transcript"] = (challenge["transcript"] as? String)?
            .replacingOccurrences(of: "|\(Self.enrollmentID)|2|", with: "|\(Self.enrollmentID)|3|")
        try await service.reply("POST", "/v1/device/approvals/\(Self.enrollmentID)/challenge", json: challenge)
        await #expect(throws: DeviceApprovalCallError.malformedReply("invalid_field:enrollment_version")) {
            _ = try await calls.challenge(DeviceApprovalRequests.approvalChallenge(for: try enrollment(), action: .approve))
        }
    }

    // MARK: Transport

    /// Only failures before any byte is written count as not sent.
    @Test func onlyPreSendFailuresCountAsNotSent() {
        #expect(AccountClient.deviceApprovalTransportError(URLError(.notConnectedToInternet)) == .notSent)
        #expect(AccountClient.deviceApprovalTransportError(URLError(.cannotConnectToHost)) == .notSent)
        #expect(AccountClient.deviceApprovalTransportError(URLError(.timedOut)) == .outcomeUnknown)
        #expect(AccountClient.deviceApprovalTransportError(URLError(.networkConnectionLost)) == .outcomeUnknown)
    }
}
