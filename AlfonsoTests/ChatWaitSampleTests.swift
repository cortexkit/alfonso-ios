import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// What a chat or a message waits for, from Chat Views' recorded answers: each through the readers that the app uses.
struct ChatWaitSampleTests {
    private static let asleep = ServedSampleFolder(
        name: "chat-list-asleep-v1", manifest: "70ab6ad39aeebbc5704a1c031e78809df33f886e451081c158e7343ea2216db6")
    private static let holds = ServedSampleFolder(
        name: "chat-list-holds-v1", manifest: "20c05eab43f7ccdc52d8aa4ab62ee5fefe71bf21e8b908530b7e290c19929507")
    private static let ends = ServedSampleFolder(
        name: "chat-list-kept-ends-v1", manifest: "94d902d2566c5d0ac588c6127c4877317641f902ebfad8b89593f5a0543eb61c")
    private static let restoring = ServedSampleFolder(
        name: "chat-list-restoring-v1", manifest: "829948f50e105243a1e86be7381275a32dcf0da2972e1c18bb1b6daba85d1d44")
    private static let uploads = ServedSampleFolder(
        name: "phone-uploads-folder-gone-v1", manifest: "1828bc324f3b2daff6ba3662a3bf796d2a420a5fb7197d70cab98b3b00321bec")

    private static let refusals = ServedSampleFolder(
        name: "chat-list-queued-refusals-v1", manifest: "f4a70866aeea60989f66f3fc5185ce1bc752d874b8c663a2e92853177d956f97")

    private static let spendingChanged = ServedSampleFolder(
        name: "chat-list-spending-placement-v1", manifest: "25e297eb7fba156f2e129be9dd34e12556879f1c40e33ba788ae36f3310130c2")

    private static let keyRefused = ServedSampleFolder(
        name: "chat-list-key-refused-v1", manifest: "f143127bf482d061d02a82eeccfb38b801a940150d8353d30dacc450b4252266")

    private static let accountWait = ServedSampleFolder(
        name: "chat-list-account-wait-v1", manifest: "a80aed89f2b11639d193a662c4603f1711260b93601c627f176860f9a4115969")

    /// Answers every call with one recorded reply, as the transport hands it on: a refusal is thrown.
    private struct Computer: ManagementClient {
        let reply: Data

        private func answer() throws -> Data {
            struct Refusal: Decodable { let code: String; let message: String?; let detail: FedJSONValue? }
            if let refusal = try? JSONDecoder().decode(Refusal.self, from: reply) {
                throw FedFailure.moduleError(code: refusal.code, message: refusal.message, detail: refusal.detail)
            }
            return reply
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try FedManagementClient.decodeReply(body: answer(), method: method)
        }

        func uploadCall(method: String, params: [String: any Sendable], payload: Data?, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
            try answer()
        }

        func failure(_ method: FedOperation) async -> (any Error)? {
            do { _ = try await call(method: method.rawValue, params: [:]); return nil } catch { return error }
        }
    }

    private static func computer(_ folder: ServedSampleFolder, _ file: String) throws -> Computer {
        Computer(reply: try Data(contentsOf: folder.url.appendingPathComponent("\(file).json")))
    }

    @Test func theFilesAreAsRecorded() throws {
        for folder in [Self.asleep, Self.holds, Self.ends, Self.restoring, Self.uploads, Self.refusals, Self.spendingChanged, Self.keyRefused,
                       Self.accountWait] { try folder.checkManifest() }
    }

    /// The state of the recorded message, and what stands below it.
    private static func message(_ folder: ServedSampleFolder, _ file: String) throws -> (ChatListEntry.State, HeldSendPresentation?) {
        let recorded = try folder.object(file)
        let raw = recorded["entries"] as? [[String: Any]] ?? [recorded]
        try #require(raw.count == 1)
        let entry = try #require(ChatListEntry(raw[0])), queued = try #require(entry.queued)
        return (entry.state, TranscriptQueuedSends(entries: [queued]).presentation(
            for: queued.clientMessageId, agentName: "Cedar", computerName: "Studio", storedIDs: [], retried: []))
    }

    /// The runner keeps a message whose Fonso has no account to answer it. The time it gives is that of its next try, not that of the limit's end.
    @Test func aMessageWaitsForAnAccountOrASignIn() throws {
        func kept(_ file: String) throws -> TranscriptQueuedSend {
            let entries = try #require(try Self.accountWait.object(file)["entries"] as? [[String: Any]])
            return try #require(entries.compactMap { ChatListEntry($0)?.queued }.first { $0.clientMessageId == "c-1" })
        }
        let limit = try #require(try kept("limit").awaits), next = Date(timeIntervalSince1970: 2_000)
        #expect(limit.sentence(agentName: "Cedar", computerName: "Studio", now: Date(timeIntervalSince1970: 1_000))
            == "Waiting for the Fonso's account. Trying again at \(SendProblem.accountTime(next, now: Date(timeIntervalSince1970: 1_000))).")
        #expect(limit.sentence(agentName: "Cedar", computerName: "Studio", now: next) == "Waiting for the Fonso's account.")
        #expect(try kept("sign-in").awaits?.sentence(agentName: "Cedar", computerName: "Studio") == "Waiting for you to sign in to “person@example.invalid”.")
        for file in ["limit", "sign-in"] {
            let shown = TranscriptQueuedSends(entries: [try kept(file)]).presentation(for: "c-1", agentName: "Cedar", computerName: "Studio", storedIDs: [], retried: [])
            #expect(shown?.canSendAgain == false && shown?.stillGoes == true)
        }

        // Once it's delivered, the stored message has the same id and no copy waits.
        let delivered = try #require(try Self.accountWait.object("delivered")["entries"] as? [[String: Any]]).filter { $0["id"] as? String == "c-1" }
        #expect(delivered.count == 1 && delivered.allSatisfy { ChatListEntry($0)?.queued == nil })
    }

    @Test(arguments: [
        ("asleep", "This waits until Cedar wakes up."), ("an-hour-later", "This waits until Cedar wakes up."), ("awake", nil),
    ] as [(String, String?)])
    func aMessageWaitsWhileItsFonsoSleeps(_ file: String, words: String?) throws {
        let (state, shown) = try Self.message(Self.asleep, file)
        #expect(state == .waiting)
        #expect(shown == words.map { HeldSendPresentation(text: $0, canSendAgain: false, stillGoes: true) })
    }

    /// Chat Views holds these without an end, so no time stands beside them.
    @Test(arguments: [
        ("from-the-backup", "This chat comes back once its folder is chosen on Studio. It was /home/mara/meadow. Your message goes out when the chat is back."),
        ("paused-for-a-sign-in", "Cedar's last reply is paused until you sign in again. Your message goes out when the reply goes on."),
        ("paused-at-a-limit", "Cedar's last reply is paused until its account has room. Your message goes out when the reply goes on."),
        ("locked-vault", "The Credential Vault on Studio is locked or still starting. Your message goes out when the vault is ready."),
    ])
    func aMessageHeldWithoutAnEndNamesWhatEndsTheWait(_ file: String, words: String) throws {
        let (state, shown) = try Self.message(Self.holds, file)
        #expect(state == .waiting)
        #expect(shown == HeldSendPresentation(text: words, canSendAgain: false, stillGoes: true))
    }

    @Test(arguments: [
        ("nobody-there", "Cedar was restarting and didn't come back in time."),
        ("moving", "Cedar was moving, so this wasn't sent."),
        ("folder-gone", "This chat's folder on Studio isn't there any more. Put it back, then send again."),
    ])
    func aMessageThatEndedSaysWhatHeldItUp(_ file: String, words: String) throws {
        let (state, shown) = try Self.message(Self.ends, file)
        #expect(state == .refused)
        #expect(shown == HeldSendPresentation(text: "Didn't reach Cedar\n\(words)", canSendAgain: true, isUnsent: true))
    }

    /// The runner took these and then couldn't start on them.
    @Test(arguments: [
        ("provider-not-signed-in", UnusableModel(runnerCode: "provider_not_signed_in")?.sentence(computerName: "Studio")),
        ("model-unknown", UnusableModel(runnerCode: "model_unknown")?.sentence(computerName: "Studio")),
        ("off", "This chat needs its program, and it's switched off on Studio. "
            + "Switch it on in Alfonso there, in the settings under Third-Party Harnesses, then send again."),
    ] as [(String, String?)])
    func aMessageThatCouldNotStartSaysWhatToDo(_ file: String, words: String?) throws {
        let (state, shown) = try Self.message(Self.refusals, file)
        #expect(state == .refused)
        #expect(try shown == HeldSendPresentation(text: "Didn't reach Cedar\n\(#require(words))", canSendAgain: true, isUnsent: true))
    }

    /// The approval for an earlier cost doesn't fit any more. Only the person can start it again, so nothing waits.
    @Test func aSpendingApprovalThatNoLongerFitsIsSaidWhereverItStops() async throws {
        let error = try #require(await Self.computer(Self.spendingChanged, "direct").failure(.sessionEnqueueUserMessage))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "Studio")
        #expect(problem.kind == .triesEnded && problem.explanation == SpendingChanged.unsent)
        #expect(error.transientRunnerRefusal(on: .occipital) == nil)

        let (state, shown) = try Self.message(Self.spendingChanged, "queued")
        #expect(state == .refused)
        #expect(shown == HeldSendPresentation(text: "Didn't reach Cedar\n\(SpendingChanged.unsent)", canSendAgain: true, isUnsent: true))

        let run = try #require(AgentTranscriptDecoder.lastRun(from: try Self.spendingChanged.object("resumed")["lastRun"]))
        #expect(run.reportingText(now: Date()) == SpendingChanged.stoppedReply)
    }

    private static let comesBack = "This chat is being brought back from the backup."
    private static let sentences = [
        "restoring": comesBack, "no-reason": comesBack,
        "needs-folder": "This chat comes back once its folder is chosen on Studio. It was /home/mara/meadow.",
        "still-used": "The computer that the backup is from still uses this chat. It comes back on Studio a few minutes after CortexKit stops there.",
        "failing": "This chat couldn't be brought back from the backup yet. CortexKit keeps trying.",
        "not-backed-up": "This chat's messages are missing on Studio, and the backup doesn't hold them.",
        "needs-owner": "You can read this chat, but it takes no messages: nobody on Studio answers for its account yet.",
    ]

    @Test(arguments: ["restoring", "no-reason", "needs-folder", "still-used", "failing", "not-backed-up"])
    func aChatThatIsNotBackSaysWhy(_ name: String) async throws {
        let error = try #require(await Self.computer(Self.restoring, "read-\(name)").failure(.sessionChatRead))
        #expect(ChatLoadProblem(error).sentence(computerName: "Studio") == Self.sentences[name])
    }

    /// A message to it waits as long as the chat does, and says so. Only what waiting can't end is refused.
    @Test(arguments: ["restoring", "no-reason", "needs-folder", "still-used", "failing", "not-backed-up", "needs-owner"])
    func aMessageToAChatThatIsNotBackSaysWhy(_ name: String) async throws {
        let error = try #require(await Self.computer(Self.restoring, "send-\(name)").failure(.sessionEnqueueUserMessage))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "Studio")
        let sentence = try #require(Self.sentences[name])
        if ["not-backed-up", "needs-owner"].contains(name) {
            #expect(problem.kind == .refused && problem.explanation == sentence)
        } else {
            #expect(problem.kind == .waiting)
            #expect(problem.explanation == sentence + " This message goes out when the chat is back and Alfonso is open.")
            #expect(error.transientRunnerRefusal(on: .occipital)?.waitsWithoutEnd == true)
        }
    }

    /// A photo for the prompt needs no folder. A file for the folder is refused before it's on its way, and the message names the folder.
    @Test func aFileForAFolderThatIsGoneIsRefusedAtOnce() async throws {
        let begun = try await ChatUpload(client: Self.computer(Self.uploads, "01-for-the-prompt")).request(.uploadBegin, params: [:])
        #expect(begun["upload_id"] as? String != nil)
        do {
            _ = try await ChatUpload(client: Self.computer(Self.uploads, "02-for-the-folder")).request(.uploadBegin, params: [:])
            Issue.record("The upload began")
        } catch {
            let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "Studio")
            #expect(problem.isFolderMissing && problem.kind == .triesEnded)
            #expect(problem.explanation == "This chat works in /path/to/project on Studio, and that folder isn't there any more. "
                + "Put it back, then send again. Your message stays here.")
        }
    }

    /// A key that was refused needs a new key on the computer, and no sign-in helps. A login that ended still asks for the sign-in.
    @Test(arguments: ["api-key-live", "api-key-reopened", "gateway-live", "gateway-reopened", "login-live", "login-reopened"])
    func aRefusedKeyAsksForANewOne(_ name: String) throws {
        let run = try #require(AgentTranscriptDecoder.lastRun(from: try Self.keyRefused.object(name)["lastRun"]))
        #expect(run.isWorthReporting)
        #expect(run.reportingText(computerName: "Studio") == (name.hasPrefix("login")
            ? "Waiting for you to sign in to the model's provider."
            : "Waiting for a new key: the model's provider refused the one on Studio."))
    }
}
