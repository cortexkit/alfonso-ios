import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A busy chat redraws every few seconds while its agent works. Each redraw
/// must link and check only the rows that changed, however long the chat is:
/// a redraw that linked every row looked every row's whole text up in the
/// shared reference cache, and a long chat stalled the main thread for half a
/// second at a time.
@Suite("Transcript reference refresh")
@MainActor
struct TranscriptReferenceRefreshTests {
    static let project = ProjectInformation(
        id: "pj-refresh", repository: .init(host: "github.com", owner: "cortexkit", name: "occipital"))
    static let width: CGFloat = 393
    static let count = 2_000
    static let stamp = RichReplyStamp(dialect: "1.0", catalogDigest: "refresh-fixture")

    static func message(_ index: Int, nonce: String, text: String? = nil) -> AgentTranscriptMessage {
        AgentTranscriptMessage(
            ordinal: Int64(index), role: "assistant", messageID: "refresh-\(nonce)-\(index)",
            text: text ?? "Turn \(index) (\(nonce)) follows Issue \(index + 1) and PR #\(index + 2).",
            blockSummaries: [], richUi: stamp, network: "unknown",
            createdAtMs: Int64(Date().timeIntervalSince1970 * 1000))
    }

    static func version(_ entries: [AlfonChatEntry], revision: Int) -> ChatDrawVersion {
        ChatDrawVersion(number: entries.count * 1_000 + revision)
    }

    /// Stands in for the engine: files a measured preparation for the turn's
    /// linked words, as a finished preparation would.
    static func prepare(_ entry: AlfonChatEntry, in store: RichReplyStore) {
        guard case let .turn(message) = entry else { return }
        let linked = message.referenceLinked(project: project).text
        _ = store.preparePlainText(
            "Prepared turn", text: linked, entryID: entry.id,
            width: width, network: .unknown, expectedDigest: stamp.catalogDigest)
    }

    @Test func redrawingALongChatLinksAndChecksOnlyChangedTurns() throws {
        let (controller, _, _) = ReplyPreparationTestsHelpers.controller(width: Self.width)
        controller.richReplies.projectInformation = Self.project
        let store = controller.richReplies
        let nonce = UUID().uuidString
        var entries = (0..<Self.count).map { AlfonChatEntry.turn(Self.message($0, nonce: nonce)) }
        for entry in entries { Self.prepare(entry, in: store) }

        var revision = 0
        /// One redraw, in the order the chat screen runs it
        /// (`AlfonChatViewController.refreshScreen`): the check for turns
        /// still to prepare, and then, only when every turn is prepared, the
        /// snapshot.
        func redraw(_ probe: TextReferenceLinks.Probe) -> [AlfonChatEntry] {
            revision += 1
            return TextReferenceLinks.$probe.withValue(probe) {
                let unprepared = store.unpreparedTurns(in: entries, width: Self.width)
                guard unprepared.isEmpty else { return unprepared }
                controller.update(
                    entries: entries, version: Self.version(entries, revision: revision),
                    topInset: 0, bottomInset: 0,
                    scrollToNewestRequest: 0)
                return []
            }
        }

        // The first redraw links every turn once.
        #expect(redraw(TextReferenceLinks.Probe()).isEmpty)

        // A redraw with no changed words links, looks up and checks nothing.
        var links = store.referenceLinkCount
        var checks = store.preparedTurnChecks
        let quiet = TextReferenceLinks.Probe()
        #expect(redraw(quiet).isEmpty)
        #expect(quiet.lookups == 0)
        #expect(quiet.resolutions == 0)
        #expect(store.referenceLinkCount == links)
        #expect(store.preparedTurnChecks == checks)

        // One turn's words change and one turn arrives: each is linked
        // exactly once, and only those two are checked.
        let changedIndex = Self.count / 2
        entries[changedIndex] = .turn(Self.message(
            changedIndex, nonce: nonce, text: "Turn \(changedIndex) (\(nonce)) now also closes Issue 7."))
        entries.append(.turn(Self.message(Self.count, nonce: nonce)))
        links = store.referenceLinkCount
        checks = store.preparedTurnChecks
        let waiting = redraw(TextReferenceLinks.Probe())
        #expect(Set(waiting.map(\.id)) == [entries[changedIndex].id, entries[Self.count].id])
        #expect(store.preparedTurnChecks - checks == 2)
        // The turns handed to preparation carry their linked words.
        for turn in waiting {
            guard case let .turn(message) = turn else { continue }
            #expect(message.text.contains("](https://github.com/cortexkit/occipital/issues/"))
        }
        for index in [changedIndex, Self.count] { Self.prepare(entries[index], in: store) }
        #expect(redraw(TextReferenceLinks.Probe()).isEmpty)
        #expect(store.referenceLinkCount - links == 2)

        // Settled again: the next redraw does no link work at all.
        links = store.referenceLinkCount
        checks = store.preparedTurnChecks
        let settled = TextReferenceLinks.Probe()
        #expect(redraw(settled).isEmpty)
        #expect(settled.lookups == 0)
        #expect(store.referenceLinkCount == links)
        #expect(store.preparedTurnChecks == checks)
        #expect(controller.richPrepared(for: entries[changedIndex], width: Self.width) != nil)
    }
}
