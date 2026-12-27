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
        for folder in [Self.asleep, Self.holds, Self.ends, Self.restoring, Self.uploads] { try folder.checkManifest() }
    }

    /// The state of the recorded message, and what stands below it.
    private static func message(_ folder: ServedSampleFolder, _ file: String) throws -> (ChatListEntry.State, HeldSendPresentation?) {
        let raw = try #require(folder.object(file)["entries"] as? [[String: Any]])
        try #require(raw.count == 1)
        let entry = try #require(ChatListEntry(raw[0])), queued = try #require(entry.queued)
        return (entry.state, TranscriptQueuedSends(entries: [queued]).presentation(
            for: queued.clientMessageId, agentName: "Cedar", computerName: "Studio", storedIDs: [], retried: []))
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
}
