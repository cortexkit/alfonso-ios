import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Words that a build before the shared rules for sending has left unsent. The records are written here as those builds wrote them.
@MainActor
struct OutboxFromBeforeTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "before-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var old: OutboxFromBefore {
        .init(messages: root.appending(path: "Outbox"), posts: root.appending(path: "Posts"), shares: root.appending(path: "shares.json"))
    }

    private static let day = "2027-01-15T08:00:00Z"

    /// `lost` files stand in the record and aren't there any more.
    private func message(_ id: String, _ phase: String, text: String, extra: String = "", file: String? = nil, lost: Int = 0) throws {
        let folder = old.messages.appending(path: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let one = #"{"filename":"notes.txt","mime":"text/plain","byteCount":5}"#
        let files = Array(repeating: one, count: (file == nil ? 0 : 1) + lost).joined(separator: ",")
        try Data("""
            {"recordID":"\(id)","session":"ses_1","text":"\(text)","createdAt":"\(Self.day)","attachments":[\(files)],
             "phase":"\(phase)","computer":"studio"\(extra)}
            """.utf8).write(to: folder.appending(path: "entry.json"))
        if let file { try Data(file.utf8).write(to: folder.appending(path: "0.bin")) }
    }

    private func post(_ id: String, _ phase: String, text: String) throws {
        let folder = old.posts.appending(path: id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
            {"request":{"destination":{"computer":"studio","roomId":"rm_1"},"sendId":"\(id)","text":"\(text)","urgent":true},
             "createdAt":821692800,"position":0,"phase":"\(phase)","respectsRetryHint":false}
            """.utf8).write(to: folder.appending(path: "post.json"))
    }

    private func bring(to rig: SendingRig, chat: (String, String)? = ("mila", "opencode2"), putBack: @escaping (UnsentDraftStore.ComesBack, WrittenStore.Place) async -> Bool = { _, _ in false }) async {
        await rig.driver.start()
        await old.bring(to: rig.driver, chat: { _ in chat }, putBack: putBack)
    }

    @Test func whatWaitedGoesOnAndWhatHadStoppedStaysStopped() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let fonso = #","agentID":"mila""#, refused = #","problem":{"kind":"refused","title":"x","explanation":"x","since":"2027-01-15T08:00:10Z","reason":"invalid_request"}"#
        try message("m1", "pending", text: "Waits", extra: fonso, file: "words")
        try message("m2", "held", text: "Refused", extra: fonso + refused)
        try message("m3", "accepted", text: "Has arrived", extra: fonso)
        try post("p1", "queued", text: "To the room")
        let rig = SendingRig()
        await bring(to: rig)

        let messages = Dictionary(uniqueKeysWithValues: rig.driver.messages().map { ($0.id, $0) })
        #expect(Set(messages.keys) == ["m1", "m2", "p1"])
        #expect(messages["m1"]?.files.count == 1)
        if case .stopped(why: .unknown, code: "invalid_request", _)? = messages["m2"]?.state {} else { Issue.record("\(String(describing: messages["m2"]))") }
        #expect(messages["p1"]?.to == .room(room: .init(computer: "studio", room: "rm_1"), urgent: true, answers: nil))
        // The next start finds nothing left over, and a second takeover brings nothing twice.
        #expect(!FileManager.default.fileExists(atPath: old.messages.path) && !FileManager.default.fileExists(atPath: old.posts.path))
        try message("m1", "pending", text: "Waits", extra: fonso, file: "words")
        await bring(to: rig)
        #expect(rig.driver.messages().count == 3)
        #expect(!FileManager.default.fileExists(atPath: old.messages.path))
    }

    @Test func oneThatMayHaveArrivedGoesAgainOnlyUnderItsID() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try message("m1", "dispatching", text: "In doubt", extra: #","agentID":"mila","clientMessageID":"own-1""#)
        let rig = SendingRig()
        rig.studio.comes()
        await bring(to: rig)
        try #require(await rig.eventually { rig.studio.asked("session.enqueue_user_message").count == 1 })
        #expect(rig.studio.asked.first?["clientMessageId"] as? String == "own-1")
    }

    @Test func aLegacyDispatchWithoutItsRouteNeverLeavesAfterASecondLaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let rig = SendingRig()
        rig.studio.comes()
        try message("interrupted", "dispatching", text: "Did this arrive?", extra: #","agentID":"mila""#)
        await rig.driver.start()
        await old.bring(to: rig.driver, chat: { _ in nil }, putBack: { _, _ in false })
        await rig.endAndOpenAgain()
        let kept = try #require(rig.driver.message("interrupted"))
        if case .stopped(why: .mayHaveArrived, _, _) = kept.state {} else {
            Issue.record("a dispatch without its original route was not held in doubt")
        }
        #expect(kept.text == "Did this arrive?")
        #expect(rig.studio.asked("session.enqueue_user_message").isEmpty)
    }

    @Test func olderWordsKeepTheirWrittenOrderAfterAnotherLaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let first = #","agentID":"mila","writtenAt":"2027-01-15T08:00:01Z""#
        let second = #","agentID":"mila","writtenAt":"2027-01-15T08:00:02Z""#
        try message("a-second", "pending", text: "Second", extra: second)
        try message("z-first", "pending", text: "First", extra: first)
        let rig = SendingRig()
        await bring(to: rig)
        #expect(rig.driver.messages(.fonso(fonso: "mila")).map(\.id) == ["z-first", "a-second"])
        await rig.endAndOpenAgain()
        #expect(rig.driver.messages(.fonso(fonso: "mila")).map(\.id) == ["z-first", "a-second"])
    }

    @Test func aPreSwitchRecordWithoutAFonsoGivesItsWordsBackToTheOriginalChat() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = old.messages.appending(path: "pre-switch-message")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fixture = TestFolders.fixtures.appending(path: "pre-occipital-outbox/entry.json")
        try FileManager.default.copyItem(at: fixture, to: folder.appending(path: "entry.json"))
        let rig = SendingRig()
        var drafts: [(String, WrittenStore.Place)] = []
        await bring(to: rig, chat: nil) { words, place in drafts.append((words.text, place)); return true }
        #expect(drafts.count == 1)
        let write = try #require(drafts.first)
        #expect(write.0 == "saved before the reader switch")
        #expect(write.1 == .init(computer: "route-computer", place: .chat, id: "s"))
        #expect(rig.driver.messages().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// Without a Fonso nobody can say where it lives now, so the words go back to the field of their chat.
    @Test func wordsThatCanNotGoAreGivenBack() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try message("m1", "pending", text: "Whose was it?")
        try FileManager.default.createDirectory(at: old.messages.appending(path: "strange"), withIntermediateDirectories: true)
        try Data("not a record".utf8).write(to: old.messages.appending(path: "strange/entry.json"))
        let rig = SendingRig()
        var back: [String] = []
        await bring(to: rig, chat: nil) { words, place in
            back.append("\(words.text) \(place.id)")
            return true
        }
        #expect(back == ["Whose was it? ses_1"])
        #expect(rig.driver.messages().isEmpty)
        // What can't be read may be somebody's words, so it's left alone.
        #expect(try FileManager.default.contentsOfDirectory(atPath: old.messages.path) == ["strange"])
    }

    /// The storage can't take it now. The old copy is the only one, and stays.
    @Test func anOldCopyGoesOnlyAfterTheNewOneIsStored() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try message("m1", "pending", text: "Waits", extra: #","agentID":"mila""#)
        let rig = SendingRig(protectedDataAvailable: false)
        await bring(to: rig)
        #expect(FileManager.default.fileExists(atPath: old.messages.appending(path: "m1/entry.json").path))
    }

    /// Without the file it's another message than the person has sent, so it doesn't go by itself. The words and the other file are kept.
    @Test func aMessageThatHasLostAFileStopsWithEverythingThatIsLeft() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let fonso = #","agentID":"mila""#
        try message("waits", "pending", text: "Two files", extra: fonso, file: "words", lost: 1)
        try message("doubt", "dispatching", text: "Perhaps there", extra: fonso, file: "words", lost: 1)
        let rig = SendingRig()
        rig.studio.comes()
        await bring(to: rig)
        let waits = try #require(rig.driver.message("waits")), doubt = try #require(rig.driver.message("doubt"))
        if case .stopped(why: .file(.lost), _, _) = waits.state {} else { Issue.record("\(waits.state)") }
        if case .stopped(why: .mayHaveArrived, _, _) = doubt.state {} else { Issue.record("\(doubt.state)") }
        #expect(waits.files.count == 1 && doubt.files.count == 1 && waits.text == "Two files")
        #expect(rig.studio.asked.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: old.messages.path))
    }

    @Test func aFileThatCanNotBeReadNowKeepsItsMessageForTheNextStart() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try message("m1", "pending", text: "Later", extra: #","agentID":"mila""#, file: "words")
        let file = old.messages.appending(path: "m1/0.bin").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
        let rig = SendingRig()
        await bring(to: rig)
        #expect(rig.driver.messages().isEmpty && FileManager.default.fileExists(atPath: file))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        await bring(to: rig)
        #expect(rig.driver.message("m1")?.files.count == 1)
    }

    /// The old copy goes only when the draft is on the disk with the words and the files.
    @Test func wordsToNobodyKnownAreStoredWithTheirFilesBeforeTheirCopyGoes() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try message("m1", "pending", text: "Whose was it?", file: "words")
        let locked = SendingRig(protectedDataAvailable: false)
        await bring(to: locked, chat: nil) { await locked.drafts.keep($0, for: $1) }
        #expect(FileManager.default.fileExists(atPath: old.messages.appending(path: "m1/0.bin").path))

        let rig = SendingRig(), place = WrittenStore.Place(computer: "studio", place: .chat, id: "ses_1")
        await bring(to: rig, chat: nil) { await rig.drafts.keep($0, for: $1) }
        #expect(!FileManager.default.fileExists(atPath: old.messages.path))
        #expect(rig.drafts.text(for: place) == "Whose was it?")
        #expect(try rig.drafts.attachments(for: place).map { try #require($0.preparedAttachment?.file).read() } == [Data("words".utf8)])
        await rig.endAndOpenAgain()
        #expect(rig.drafts.text(for: place) == "Whose was it?" && rig.drafts.attachments(for: place).count == 1)
    }

    /// All shares stand in one file. The one that couldn't be stored must not go with the others.
    @Test func aShareThatCouldNotBeStoredStaysAlone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        func share(_ id: String, _ second: Int) -> String {
            #"{"roomId":"rm_1","computer":"studio","text":"\#(id)","sendId":"\#(id)","sharedAt":"2027-01-15T08:00:0\#(second)Z"}"#
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("[\(share("first", 1)),\(share("second", 2))]".utf8).write(to: old.shares)
        let rig = SendingRig(), failures = LockedValue(1)
        let storage = WrittenStore(directory: rig.folder) { step in
            if case .beforeCommit = step, failures.withLock({ left in left -= 1; return left >= 0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let driver = OutboxDriver(store: storage, drafts: UnsentDraftStore(storage: storage), computers: rig.computers)
        await driver.start()
        await old.bring(to: driver, chat: { _ in nil }, putBack: { _, _ in false })
        #expect(driver.messages().map(\.id) == ["second"])
        #expect(String(decoding: try Data(contentsOf: old.shares), as: UTF8.self).contains("first"))
        await old.bring(to: driver, chat: { _ in nil }, putBack: { _, _ in false })
        #expect(Set(driver.messages().map(\.id)) == ["first", "second"])
        #expect(!FileManager.default.fileExists(atPath: old.shares.path))
        await driver.stop()
    }

    /// The rules forget an id some days after its message has arrived. The old copy is still there because it couldn't be deleted.
    @Test func aCopyThatStayedIsNotTakenInAgainWhenItsMessageIsForgotten() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let fonso = #","agentID":"mila""#
        try message("m1", "pending", text: "Once", extra: fonso)
        let rig = SendingRig()
        await bring(to: rig)
        #expect(rig.driver.message("m1") != nil)
        await rig.driver.stop()
        try #require(await rig.store.write([.forget(id: "m1")]))
        await rig.endAndOpenAgain()
        try message("m1", "pending", text: "Once", extra: fonso)
        await bring(to: rig)
        #expect(rig.driver.messages().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: old.messages.path))
    }
}
