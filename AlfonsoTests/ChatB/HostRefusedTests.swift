import CryptoKit
import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum HostRefusedSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("phone-reader-send-host-refused-v2")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ name: String) throws -> [String: Any] {
        let envelope = try #require(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
        return envelope["result"] as? [String: Any] ?? envelope
    }

    static func directAnswer() throws -> PretendSendingComputer.Answer {
        try RecordedSendAnswer.decode(data("01-send-refused.json"))
    }
}

@MainActor @Suite(.serialized)
struct HostRefusedTests {
    private let enqueue = "session.enqueue_user_message"

    @Test func directAndListedHostRefusalsShowTheSameReason() async throws {
        let rig = SendingRig()
        rig.studio.answers(enqueue, try HostRefusedSamples.directAnswer())
        rig.studio.comes()
        let letter = SendingRig.letter("Summarize the attached report.", id: "c-unsent")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })

        let direct = try #require(rig.driver.message(letter.id)?.trouble())
        let samples = try ChatTranscriptFixture.waitingSamples(from: HostRefusedSamples.object("02-newest-page.json"), text: letter.text)
        let rows = try await ChatScreenSupport.drawnRows(samples, sent: [], outbox: .scratch(), until: { chat in
            chat.drawnRows.contains { if case .heldSend = $0 { true } else { false } }
        })
        let listed = try #require(rows.compactMap { row -> HeldSendPresentation? in
            guard case .heldSend(let message, let presentation) = row, message.id == letter.id else { return nil }
            return presentation
        }.first)
        #expect(!direct.text.isEmpty)
        #expect(listed.text == direct.line)
    }

    @Test func aReopenedHostRefusalStillReturnsItsFileAndWordsToTheDraft() async throws {
        let rig = SendingRig(), bytes = Data((0..<300).map { UInt8($0 % 251) })
        let photo = SendingRig.photo(bytes)
        rig.studio.answers(enqueue, try HostRefusedSamples.directAnswer())
        rig.studio.answers("upload.begin", .body(#"{"upload_id":"up1","chunk_bytes":100,"destination":"prompt"}"#))
        rig.studio.answers("upload.chunk", .body(#"{"committed":100}"#), .body(#"{"committed":200}"#), .body(#"{"committed":300}"#))
        rig.studio.answers("upload.finish", .body(#"{"attachment_id":"up1","size":300}"#))
        rig.studio.comes()
        let letter = SendingRig.letter("Summarize the attached report.", files: [photo.file])
        try #require(await rig.driver.send(letter, from: .init(files: [photo.new])) == .done(id: letter.id))
        try #require(await rig.eventually { rig.driver.message(letter.id)?.hasStopped == true })
        try #require(await rig.eventually {
            guard case .value(let messages) = await rig.store.messages(), let saved = messages.first,
                  case .value(let files) = await rig.store.files(ofMessages: [letter.id]),
                  let savedFile = files[letter.id]?.first else { return false }
            let file = SendingRules.File(id: photo.file.id, storedAs: savedFile.storedAs, name: photo.file.name,
                                         mime: photo.file.mime, size: photo.file.size, sha256: photo.file.sha256, longSide: photo.file.longSide)
            let disk = SendingRules(start: .init(now: rig.clock.sending.now(),
                messages: [.init(id: saved.id, record: saved.record)],
                files: [.init(owner: letter.id, file: file, record: savedFile.upload)], follow: false))
            return (try? disk.messages().first?.hasStopped) == true
        })

        await rig.endAndOpenAgain()
        let stopped = try #require(rig.driver.message(letter.id))
        let trouble = try #require(stopped.trouble())
        let chat = AlfonChatViewController(agentLabel: "Ada", session: "ses_1", fonso: "mila", client: rig.studio,
                                          harness: "opencode2", levelWiring: .fixture(),
                                          store: SentMessageStore(directory: rig.folder.appendingPathComponent("looks")), outbox: rig.driver,
                                          compositions: ChatCompositionCache(savedDrafts: rig.drafts))
        chat.own.open()
        defer { chat.own.close() }
        let record = try #require(chat.sentMessages.first { $0.id == letter.id })
        let actions = chat.cardActions(for: record, trouble)
        #expect(actions.map(\.id) == ["edit", "delete"])
        #expect(actions.map(\.title) == ["Edit", "Delete"])
        let card = SendProblemCard(trouble: trouble, actions: actions)
        card.frame.size = card.sizeThatFits(.zero)
        card.layoutIfNeeded()
        let buttons = ToolRowSamples.descendants(card, PaperButton.self)
        #expect(buttons.map(\.title) == ["Edit", "Delete"])
        let edit = try #require(buttons.first { $0.title == "Edit" })
        rig.clock.turn(by: 600_000)

        let place = WrittenStore.Place(computer: "studio", place: .chat, id: "ses_1")
        edit.sendActions(for: .touchUpInside)
        try #require(await rig.eventually { rig.driver.message(letter.id) == nil })
        #expect(rig.studio.asked(enqueue).count == 1)
        guard case .value(let draft?) = rig.store.draft(place) else { Issue.record("The restored draft was not saved"); return }
        #expect(draft.words == letter.text)
        #expect(draft.attachments.map(\.filename) == [photo.file.name])
        #expect(draft.attachments.compactMap(\.preparedAttachment?.data) == [bytes])
    }

    @Test func producerFilesMatchThePinnedManifest() throws {
        func digest(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let manifest = try HostRefusedSamples.data("SHA256SUMS")
        #expect(digest(manifest) == "26f7b54bc9f407b814cd10d015fe0c99c8ea70b9763abcfab4139ce128109632")
        let lines = String(decoding: manifest, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 4)
        for line in lines {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            try #require(fields.count == 2)
            #expect(digest(try HostRefusedSamples.data(String(fields[1]))) == String(fields[0]))
        }
    }
}
