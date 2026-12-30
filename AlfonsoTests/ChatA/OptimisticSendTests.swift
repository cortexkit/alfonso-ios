import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor
struct OptimisticSendTests {
    private let enqueue = "session.enqueue_user_message"

    private func ready(_ rig: SendingRig) async throws -> ChatScreenSupport.Screen {
        rig.studio.chat = ChatListComputer([.chat(isWorking: false)])
        rig.studio.comes()
        let screen = try ChatScreenSupport.makeScreen(client: rig.studio, session: "ses_1", fonso: "mila", outbox: rig.driver)
        try #require(await rig.eventually { screen.controller.isReadyForSubmitTesting })
        return screen
    }

    private func close(_ screen: ChatScreenSupport.Screen) {
        screen.controller.invalidateSessionRoute()
        screen.window.isHidden = true
        screen.window.rootViewController = nil
    }

    private func write(_ text: String, in chat: AlfonChatViewController) {
        chat.composerField.text = text
        chat.textViewDidChange(chat.composerField)
    }

    @Test func anEmptyMessageNeverReachesTheDaemon() async throws {
        let rig = SendingRig()
        let screen = try await ready(rig)
        defer { close(screen) }
        write(" \n ", in: screen.controller)
        #expect(screen.controller.submitForTesting() == nil)
        #expect(screen.controller.sentMessages.isEmpty)
        #expect(rig.studio.asked(enqueue).isEmpty)
    }

    @Test func aTappedMessageStandsBeforeItsAnswer() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, .held(then: #"{"ok":true}"#))
        let screen = try await ready(rig)
        defer { close(screen); rig.studio.letGo() }
        let chat = screen.controller
        write("Ship it", in: chat)
        let task = try #require(chat.submitForTesting())
        #expect(chat.sentMessages.map(\.text) == ["Ship it"])
        #expect(chat.draft.isEmpty)
        await task.value
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
        #expect(await rig.eventually { chat.drawnRows.compactMap(\.sentRecord).map(\.text) == ["Ship it"] })
    }

    @Test(arguments: [false, true])
    func aFailedRequestKeepsOneRowAndDoesNotRestoreTheDraft(_ refused: Bool) async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, refused ? .refused("invalid_request") : .lost)
        let screen = try await ready(rig)
        defer { close(screen) }
        let chat = screen.controller
        write("Ship it", in: chat)
        let task = try #require(chat.submitForTesting())
        await task.value
        try #require(await rig.eventually { rig.studio.asked(enqueue).count == 1 })
        if refused {
            try #require(await rig.eventually { chat.sentMessages.first?.standing?.trouble?.isStopped == true })
        } else {
            // A page says that a message waits only once it has done so for six seconds.
            rig.clock.turn(by: 6_000)
            try #require(await rig.eventually {
                guard let id = chat.sentMessages.first?.id, case .waiting? = rig.driver.message(id)?.state else { return false }
                return true
            })
            #expect(chat.sentMessages.first?.standing?.trouble?.isStopped != true)
        }
        #expect(chat.drawnRows.compactMap(\.sentRecord).map(\.text) == ["Ship it"])
        #expect(chat.draft.isEmpty)
    }

    @Test func failingToKeepOneMessageRestoresOnlyItsWords() async throws {
        let rig = SendingRig(protectedDataAvailable: false)
        let screen = try await ready(rig)
        defer { close(screen) }
        let chat = screen.controller
        chat.own.show(SentMessage(id: "other", text: "Other words"))
        write("Ship it", in: chat)
        let task = try #require(chat.submitForTesting())
        await task.value
        #expect(chat.sentMessages.map(\.id) == ["other"])
        #expect(chat.draft == "Ship it")
        #expect(rig.studio.asked(enqueue).isEmpty)
    }
}

struct SendFailureDispositionTests {
    @Test func codedServiceRefusalAndMissingAnswerHaveDifferentEnds() {
        let refusal = ManagementCallError(message: "no", code: "invalid_request")
        #expect(CallEnd(refusal) == .refused(code: "invalid_request", detail: nil, message: "no"))
        #expect(CallEnd(ManagementCallError(message: "unreadable result")) == .unknown)
    }

    @Test func connectionEvidenceDistinguishesAdmissionFromAnUnansweredCall() {
        #expect(CallEnd(FedFailure.catalogTargetUnavailable, hasLeft: false) == .didNotRun(.notReady))
        #expect(CallEnd(FedFailure.admissionQueueFull, hasLeft: false) == .didNotRun(.notReady))
        #expect(CallEnd(FedFailure.allCandidatesFailed([]), hasLeft: false) == .didNotRun(.noConnection))
        #expect(CallEnd(FedFailure.indeterminateMutation) == .unknown)
        #expect(CallEnd(CancellationError()) == .unknown)
    }

    @Test func aConnectionThatCannotDialReturnsProofThatTheCallDidNotRun() async throws {
        let client = try FedManagementClient(computer: PairedComputer(peerPublicKeyHex: "", name: "Studio"), account: FedSettings())
        let calls = SendingCalls(client: { _ in client })
        let end = await calls.run(.init(computer: "studio", service: "occipital", operation: "session.enqueue_user_message",
            params: Data(#"{"session":"s","harness":"opencode","text":"hi"}"#.utf8)))
        guard case .didNotRun = end else { Issue.record("a call without a peer key was not proven unsent"); return }
    }
}

/// The marker for a call that failed before being sent changes nothing a retry
/// classifier sees.
struct UndispatchedCallErrorTransparencyTests {

    private let samples: [Error] = [
        FedFailure.moduleError(code: "unauthorized", message: "not a member"),
        FedFailure.moduleError(code: "busy"),
        FedFailure.catalogTargetUnavailable,
        FedFailure.allCandidatesFailed([]),
        ManagementCallError(message: "refused for good", isPermanent: true),
        ManagementCallError(message: "session.enqueue_user_message: invalid_request: no",
                            code: "invalid_request"),
        ManagementCallError(message: "Could not reach your computer."),
        AttachmentUploadError.expired,
        AttachmentUploadError.rejected("attachment_digest_mismatch"),
    ]

    @Test func permanentRefusalIsClassifiedAsTheBareError() {
        for error in samples {
            #expect(ManagementCallError.isPermanentRefusal(UndispatchedCallError(error))
                == ManagementCallError.isPermanentRefusal(error), "\(error)")
        }
        // Both answers occur in the samples, so the comparison is not trivially
        // equal on a classifier that always answers the same.
        #expect(samples.contains { ManagementCallError.isPermanentRefusal($0) })
        #expect(samples.contains { !ManagementCallError.isPermanentRefusal($0) })
    }

    @Test func cancellationAndCodeLookThroughTheMarker() {
        #expect(UndispatchedCallError(CancellationError()).isCancellation)
        #expect(UndispatchedCallError(ManagementCallError(message: "x", code: "busy")).code == "busy")
        let twice = UndispatchedCallError(UndispatchedCallError(FedFailure.disconnected))
        #expect(twice.underlying as? FedFailure == .disconnected, "the marker nested itself")
    }
}
