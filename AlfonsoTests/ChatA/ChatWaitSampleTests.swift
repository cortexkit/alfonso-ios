import Foundation
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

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

    /// A project folder that isn't there: refused at once, and after the runner had taken the message.
    private static let folderGone = ServedSampleFolder(
        name: "chat-list-folder-gone-v2", manifest: "588d319b3babaec663defb2ebd08e180e0b537636d84c3fd422139fcfeaeac5e")
    private static let laterEnds = ServedSampleFolder(
        name: "chat-list-kept-ends-v2", manifest: "21feed4bc56864c368f6c76d86a3ce7ae4cbb21fd02cd30ff3108bc29191d4be")

    /// CortexKit can't say yet whether the person's spending limits allow the next step.
    private static let spendCheck = ServedSampleFolder(
        name: "chat-list-spend-check-v1", manifest: "47405c2f53fd9486a357c86dcf8e8f809c15ef0f2c724b98ba9075d78407002b")
    private static let spendCheckEnds = ServedSampleFolder(
        name: "chat-list-spend-check-end-v1", manifest: "5f95fb616a12a6da0616dafa28d3d662679c56a23f36ce9094369b82b6c08c8c")
    private static let unsettled = ServedSampleFolder(
        name: "chat-list-spending-unsettled-v1", manifest: "2754b590031bb846150057f5122fa9c6f8d429418dcccfa5aedda6313ec85720")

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
                       Self.accountWait, Self.folderGone, Self.laterEnds,
                       Self.spendCheck, Self.spendCheckEnds, Self.unsettled] { try folder.checkManifest() }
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
        for folder in [Self.ends, Self.laterEnds] {
            let (state, shown) = try Self.message(folder, file)
            #expect(state == .refused)
            #expect(shown == HeldSendPresentation(text: "Didn't reach Cedar\n\(words)", canSendAgain: true, isUnsent: true))
        }
    }

    /// The runner took the message and found at its start that the folder is gone. The refusal's own name differs then, but not what to do.
    @Test func aMissingFolderIsSaidWhereverItStops() async throws {
        for file in ["queued", "without-path"] {
            let entries = try #require(try Self.folderGone.object(file)["entries"] as? [[String: Any]])
            let queued = try #require(entries.compactMap { ChatListEntry($0)?.queued }.first { $0.clientMessageId == "c-1" })
            let shown = TranscriptQueuedSends(entries: [queued]).presentation(for: "c-1", agentName: "Cedar", computerName: "Studio", storedIDs: [], retried: [])
            #expect(shown == HeldSendPresentation(
                text: "Didn't reach Cedar\nThis chat's folder on Studio isn't there any more. Put it back, then send again.", canSendAgain: true, isUnsent: true))
        }
        let error = try #require(await Self.computer(Self.folderGone, "direct").failure(.sessionEnqueueUserMessage))
        let problem = SendProblem.forError(error, phoneIsOnline: true, at: Date(), computerName: "Studio")
        #expect(problem.kind == .triesEnded && problem.isFolderMissing && problem.explanation.contains("/example/project-moved"))
        #expect(error.transientRunnerRefusal(on: .occipital) == nil)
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

    private static func chat(_ folder: ServedSampleFolder, _ file: String) throws -> (run: TranscriptLastRun?, message: HeldSendPresentation?) {
        let raw = try #require(try folder.object(file)["entries"] as? [[String: Any]])
        let queued = raw.compactMap { ChatListEntry($0)?.queued }.first { $0.clientMessageId == "c-1" }
        return (raw.first { $0["kind"] as? String == "chat" }.flatMap { ChatListState($0).lastRun }, queued.flatMap {
            TranscriptQueuedSends(entries: [$0]).presentation(for: "c-1", agentName: "Cedar", computerName: "Studio", storedIDs: [], retried: [])
        })
    }

    /// A minute's wait names no time, and nothing here says that a limit was reached.
    @Test func whatWaitsForTheSpendingCheckSaysSo() throws {
        let checking = "Waiting to check your spending limits.", adding = "Waiting until earlier spending is added up."
        for (folder, file, words) in [(Self.spendCheck, "queued", checking), (Self.unsettled, "queued", adding)] {
            #expect(try Self.chat(folder, file).message == HeldSendPresentation(text: words, canSendAgain: false, stillGoes: true), "\(file)")
        }
        for (folder, file, words) in [(Self.spendCheck, "paused", checking), (Self.spendCheck, "bounded", checking), (Self.unsettled, "paused", adding)] {
            let run = try #require(try Self.chat(folder, file).run)
            #expect(run.isWorthReporting && run.reportingText(now: Date(timeIntervalSince1970: 0), computerName: "Studio") == words, "\(file)")
        }
    }

    /// Someone who would rather not wait can stop the reply.
    @MainActor @Test func aReplyThatWaitsForTheSpendingCheckCanBeStopped() throws {
        for (folder, file) in [(Self.spendCheck, "paused"), (Self.unsettled, "paused")] { #expect(SessionStop.canStop(try Self.chat(folder, file).run)) }
    }

    /// Only a message that never began can go again. One that is in the chat already has a reply that stopped.
    @Test func aSpendingCheckThatTookTooLongSaysWhatDidNotHappen() throws {
        for (folder, unsent, stored, words) in [
            (Self.spendCheckEnds, "unstarted", "started", "Your spending limits couldn't be checked"),
            (Self.unsettled, "unsent", "stored", "Earlier spending wasn't added up in time"),
        ] {
            #expect(try Self.chat(folder, unsent).message == HeldSendPresentation(
                text: "Didn't reach Cedar\n\(words), so this wasn't sent.", canSendAgain: true, isUnsent: true), "\(unsent)")
            let kept = try Self.chat(folder, stored)
            #expect(kept.message == nil && kept.run?.reportingText(computerName: "Studio") == "\(words), so the reply stopped.", "\(stored)")
        }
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
