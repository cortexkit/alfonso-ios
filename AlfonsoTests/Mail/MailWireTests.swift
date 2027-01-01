import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

struct MailWireTests {
    @Test func aRefusalAlwaysHasTheServicesMessageAndDetail() throws {
        let bytes = try MailSamples.registry("prepare-refused-direct")
        let expected = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let refusal = try #require(expected["error"] as? [String: Any])
        let error = try #require(refusal["code"] as? String)
        let message = refusal["message"] as? String
        let detail = ManagementCallError.decodeDetail(refusal["detail"])
        for value in [message ?? "", ""] {
            let failure = FedFailure.moduleError(code: error, message: value, detail: detail)
            guard case .body(let text) = MailWire.answer(failure) else { Issue.record("Expected the recorded refusal"); return }
            let actual = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            let fields = try #require(actual["error"] as? [String: Any])
            #expect(fields["message"] as? String == value)
            #expect(fields["code"] as? String == error)
            #expect(ManagementCallError.decodeDetail(fields["detail"]) == detail)
        }
    }

    @Test func mailOperationsKeepServedKeysAndDoNotAddCallerIdentity() throws {
        let served = try MailSamples.registry("prepare-assign")
        for operation in MailWire.registry + MailWire.provider {
            let method = operation.rawValue
            #expect(FedManagementClient.keepsServedKeys(method))
            let answer = try FedManagementClient.decodeReply(body: served, method: method)
            #expect(answer == served)
            let envelope = try #require(JSONSerialization.jsonObject(with: answer) as? [String: Any])
            let body = try #require(envelope["result"] as? [String: Any])
            #expect(body["review_id"] != nil)
            #expect(body["reviewId"] == nil)
            let params = try FedManagementClient.wireParams([:], harness: "x", sessionID: "x", callerDirectory: "x", method: method)
            #expect(params.dictionary.isEmpty)
        }
    }

    @Test func aRecordedRefusalInAReplyIsHandedToTheRulesWithoutCreatingAnAppError() throws {
        let body = try MailSamples.taped(#""error":{"code":"source_unavailable","message":"For developers.""#, #""reason":"mail_closed""#)
        let delivered = try FedManagementClient.decodeReply(body: body, method: FedOperation.mailSourceAddresses.rawValue)
        #expect(MailWire.answer(delivered) == .body(text: String(decoding: body, as: UTF8.self)))
    }

    @Test func gmailOpensOnlyAnEncodedAuthuserOnTheFixedHost() throws {
        let url = try #require(MailWire.gmailURL("bill+tag@example.com&other=bad"))
        #expect(url.absoluteString == "https://mail.google.com/mail/?authuser=bill%2Btag%40example.com%26other%3Dbad")
    }

    @Test func noMailAddressCanReachAnAppOrConnectionLogLine() throws {
        let root = TestFolders.repository
        let folder = root.appending(path: "Alfonso/Mail")
        let paths = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(paths.count >= 8)
        let logger = #"\b(?:Logger|print|debugPrint|os_log|NSLog|connectionLog|fault|notice)\s*\("#
        for file in paths {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(source.range(of: logger, options: .regularExpression) == nil, "Mail code must not log private payloads")
        }
        let fed = try String(contentsOf: root.appending(path: "Alfonso/Fed/FedManagementClient.swift"), encoding: .utf8)
        let start = try #require(fed.range(of: "private func logCall("))
        let body = fed[start.lowerBound...].prefix(950)
        #expect(body.contains("!MailWire.contains(method) else { return }"))
    }
}
