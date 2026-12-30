import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// Every list surface must distinguish "nothing here" from "could not read".
///
/// The two states arrive identically — an empty collection — and mean opposite
/// things: one is a fact about the fleet, the other a fact about this app's
/// reach. Announcing the first over the second states the wrong one as settled,
/// and the headline is the part a reader believes, so a failure relegated to
/// grey text under a confident "none yet" reads as confirmation that there is
/// nothing there.
///
/// This is a SOURCE SCAN because the branch lives inside a SwiftUI view body,
/// which no unit test can evaluate — the same structural blindness that let a
/// room render "the transcript is empty" over a failed read for weeks.
struct EmptyStateHonestyTests {

    /// Each surface's failure headline must exist, and the reassuring headline
    /// must be reachable only when there is no failure.
    @Test func eachListSurfaceHasAFailureHeadline() throws {
        for surface in Surface.all {
            let source = try read(surface.path)
            #expect(source.contains(surface.failureHeadline), """
                \(surface.path) has no distinct headline for a failed read: a \
                failure would be announced as \(surface.emptyHeadline)
                """)
            #expect(source.contains(surface.errorCheck), """
                \(surface.path) must branch on the failure before choosing a \
                headline, using \(surface.errorCheck)
                """)
        }
    }

    /// The reassuring headline must not be the unconditional first thing in the
    /// empty state.
    ///
    /// Mutating the branch away leaves the "none yet" label sitting directly
    /// under the function, which is precisely the shipped defect: the check
    /// below is what distinguishes a guarded headline from a decorated one.
    @Test func theReassuringHeadlineSitsBehindTheFailureCheck() throws {
        for surface in Surface.all {
            let source = try read(surface.path)
            guard let emptyIndex = source.range(of: surface.emptyHeadline)?.lowerBound,
                  let checkIndex = source.range(of: surface.errorCheck)?.lowerBound
            else {
                Issue.record("\(surface.path): expected both the headline and the check")
                continue
            }
            #expect(checkIndex < emptyIndex, """
                \(surface.path) reaches \(surface.emptyHeadline) before testing \
                for a failure, so a failed read renders as an empty fleet
                """)
        }
    }

    /// The scan must be reading the real sources, or every check above passes
    /// over an empty string.
    @Test func theScanReachesTheRealViews() throws {
        for surface in Surface.all {
            let source = try read(surface.path)
            #expect(source.count > 800,
                    "\(surface.path): read \(source.count) characters, expected the real view")
            #expect(source.contains(surface.emptyView),
                    "\(surface.path): expected an empty-state view")
        }
    }

    /// A chat can have something to show even when it can't be read: the
    /// messages this phone sent. Without a word about it, the person sees their
    /// own message alone and in silence, which reads as a Fonso that never
    /// replied rather than a chat that couldn't be read.
    @MainActor @Test func aChatThatCannotBeReadSaysSoAboveThePersonsOwnMessage() async throws {
        let rig = SendingRig()
        rig.studio.comes()
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: ConversationHarness.chat, session: "ses_1"))
        let letter = SendingRig.letter("Are you there?")
        try #require(await rig.driver.send(letter, from: .init()) == .done(id: letter.id))
        try #require(await rig.eventually { if case .taken? = rig.driver.message(letter.id)?.state { true } else { false } })
        let computer = ChatListComputer()
        computer.refuse("timeout")
        rig.studio.chat = computer
        let screen = try ChatScreenSupport.makeScreen(client: rig.studio, session: "ses_1", fonso: "mila", outbox: rig.driver)
        defer { screen.window.isHidden = true }
        try #require(await ChatScreenSupport.eventually { ChatScreenSupport.rowTexts(in: screen.window).joined(separator: "\n").contains("Are you there?") })
        let sentence = ChatLoadProblem.notReachable.sentence(computerName: nil)
        #expect(await ChatScreenSupport.eventually {
            !screen.controller.unreadableBanner.isHidden
                && ChatScreenSupport.words(in: screen.controller.unreadableBanner).joined().contains(sentence)
        })
        #expect(ChatScreenSupport.rowTexts(in: screen.window).joined(separator: "\n").contains("Are you there?"))
    }

    private struct Surface {
        let path: String
        /// The headline shown when the collection is genuinely empty.
        let emptyHeadline: String
        /// The headline shown when the read failed.
        let failureHeadline: String
        /// The expression that must be tested before choosing between them.
        let errorCheck: String
        let emptyView: String

        static let all = [
            Surface(
                path: "Alfonso/Rooms/RoomsListView.swift",
                emptyHeadline: "No rooms yet",
                failureHeadline: "Rooms unavailable",
                errorCheck: "if let message = model.status.message",
                emptyView: "RoomsEmptyContent"),
        ]
    }

    private func read(_ relativePath: String) throws -> String {
        let url = TestFolders.repository
            .appendingPathComponent(relativePath)
        return try UserFacingCopyTestsHelpers.sourceWithCatalogCopy(at: url)
    }
}
