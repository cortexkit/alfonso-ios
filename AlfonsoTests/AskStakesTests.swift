import Foundation
import SubcChatAskSupport
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

/// What an ask costs the reader: a stopped agent, a decision that is hard to
/// undo, and the prose sentence for what the decision touches. Each fact
/// renders when present and draws nothing when absent — absence is a producer
/// that never emitted the field, not a placeholder waiting for one.
@MainActor
struct AskStakesTests {

    /// Built by decoding, because `AskRequest` has no public initializer and
    /// decoding is how every real record arrives: a field the decoder cannot
    /// see is absent here too.
    private func ask(
        reversibility: Double? = nil,
        scope: String? = nil,
        blocking: Bool? = nil
    ) throws -> AskRequest {
        var object: [String: Any] = [
            "requestID": "ask_stakes",
            "question": "Ship it?",
            "askedAt": 1_700_000_000_000,
        ]
        if let reversibility { object["reversibility"] = reversibility }
        if let scope { object["scope"] = scope }
        if let blocking { object["blocking"] = blocking }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(AskRequest.self, from: data)
    }

    // MARK: Reversibility
    //
    // The ceiling is the boundary between the bands measured in the live
    // store. Both sides of it are pinned separately, so a shifted or
    // inverted comparison has a named test that reddens.

    /// Just below the ceiling: the band the line exists for, so it draws.
    @Test func aReversibilityBelowTheCeilingIsHardToUndo() throws {
        #expect(AskDetailView.isHardToUndo(try ask(reversibility: 0.39)), """
            a reversibility below the ceiling must draw: this is the band \
            the line exists for
            """)
    }

    /// At the ceiling: still the undoable-at-a-cost band, so it stays
    /// unmentioned.
    @Test func aReversibilityAtTheCeilingIsNotHardToUndo() throws {
        #expect(!AskDetailView.isHardToUndo(try ask(reversibility: 0.4)), """
            the ceiling itself is still undoable enough to stay unmentioned
            """)
    }

    /// Trivially undoable: the common case, which the line must not touch.
    @Test func aHighReversibilityIsNotHardToUndo() throws {
        #expect(!AskDetailView.isHardToUndo(try ask(reversibility: 0.95)))
    }

    /// Absent draws nothing — not a placeholder.
    @Test func anAbsentReversibilityIsNotHardToUndo() throws {
        #expect(!AskDetailView.isHardToUndo(try ask()))
    }

    // MARK: Blocking

    @Test func aBlockingAskSaysAnAgentIsStopped() throws {
        #expect(AskDetailView.isBlocking(try ask(blocking: true)))
    }

    /// The false side never draws: a line saying the agent is NOT stopped
    /// would be a footnote on nearly every ask.
    @Test func anAskMarkedNotBlockingDoesNotDraw() throws {
        #expect(!AskDetailView.isBlocking(try ask(blocking: false)), """
            blocking draws only when true; rendering the false side would \
            put a footnote on nearly every ask
            """)
    }

    /// The record of an ask that's over still says `blocking`, but nobody waits any more.
    @Test(arguments: ["answeredAt", "canceledAt", "autoProceededAt"])
    func anAskThatIsOverStopsNobody(_ ended: String) throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "requestID": "ask_stakes", "question": "Ship it?", "askedAt": 1_700_000_000_000, "blocking": true,
            ended: 1_700_000_060_000,
        ])
        #expect(!AskDetailView.isBlocking(try JSONDecoder().decode(AskRequest.self, from: data)))
    }

    /// Absent draws nothing, the same as false.
    @Test func anAbsentBlockingFlagDoesNotDraw() throws {
        #expect(!AskDetailView.isBlocking(try ask()))
    }

    // MARK: Scope

    /// The sentence arrives intact and reads as prose.
    @Test func aScopeReadsAsItsProse() throws {
        let sentence = "One comment on a public issue in cortexkit/claustrum"
        #expect(AskDetailView.scopeText(try ask(scope: sentence)) == sentence)
    }

    @Test func anAbsentScopeHasNoLine() throws {
        #expect(AskDetailView.scopeText(try ask()) == nil)
    }

    /// An empty string is a label with nothing after it — absent, not blank.
    @Test func anEmptyScopeHasNoLine() throws {
        #expect(AskDetailView.scopeText(try ask(scope: "")) == nil)
    }
}

/// The rules in AskStakesTests decide what draws; the SwiftUI body renders
/// it. A rule nobody calls would pass every test above while the screen shows
/// nothing, and a view body cannot be exercised from a unit test — so these
/// read the source instead, the way NavigationRegistrationTests does.
struct AskStakesWiringTests {

    /// The file under test, located relative to this test file so the scan
    /// does not depend on a working directory or a bundled resource.
    private func askDetailSource() throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // AlfonsoTests
            .deletingLastPathComponent()   // repository root
            .appendingPathComponent("Alfonso")
            .appendingPathComponent("Asks")
            .appendingPathComponent("AskDetailView.swift")
        return try UserFacingCopyTests.sourceWithCatalogCopy(at: url) + "\n" +
            UserFacingCopyTests.sourceWithCatalogCopy(at: url.deletingLastPathComponent().appendingPathComponent("AskDetailContent.swift"))
    }

    /// The scan must actually reach the file. A path that silently resolved
    /// to nothing would let every fence below pass forever without reading a
    /// line — the failure mode this whole approach exists to avoid.
    @Test func theScanReachesTheAskDetailSource() throws {
        let source = try askDetailSource()
        #expect(source.contains("final class AskDetailView: UIViewController"))
        #expect(source.contains("final class AskOpeningSections: UIView"))
    }

    /// The opening region is actually in the list. Delete it from the body
    /// and every rule above still passes while the screen loses its question.
    @Test func theOpeningSectionsAreInTheList() throws {
        let source = try askDetailSource()
        #expect(source.contains("AskOpeningSections(ask: ask, model: model"))
    }

    /// Blocking draws behind its flag, not unconditionally.
    @Test func theBlockingLineIsGuardedByTheFlag() throws {
        let source = try askDetailSource()
        #expect(source.contains("if AskDetailView.isBlocking(ask)"), """
            the blocking section must sit behind the flag: drawn \
            unconditionally, it would state a stopped agent on every ask
            """)
    }

    /// The hard-to-undo tag draws behind the ceiling, not on every ask.
    @Test func theHardToUndoTagIsGuardedByTheCeiling() throws {
        let source = try askDetailSource()
        #expect(source.contains("if AskDetailView.isHardToUndo(ask)"))
        #expect(source.contains("reversibility < hardToUndoCeiling"))
    }

    /// The scope line draws only when the producer sent prose.
    @Test func theScopeLineIsGuardedByTheProse() throws {
        let source = try askDetailSource()
        #expect(source.contains("(\"Scope\", AskDetailView.scopeText(ask))"))
        #expect(source.contains("guard let text, !text.isEmpty else { continue }"))
    }

    /// The wire field naming what kind of decision an ask is stays off the
    /// screen: it carries one value 97% of the time, which is vocabulary for
    /// the pipeline rather than something a reader acts on.
    @Test func theDecisionKindFieldStaysOffTheScreen() throws {
        let source = try askDetailSource()
        #expect(!source.contains("purpose"), """
            AskDetailView names the ask's decision-kind field; it is routing \
            vocabulary, not reader-facing information, and stays undrawn
            """)
    }
}

/// The opening region rendered to PNGs for visual review.
///
/// The region is pure SwiftUI — no List, which is UIKit-backed and opaque to
/// ImageRenderer — so the renderer can snapshot it directly. Each PNG is
/// written to the sandbox temp directory, which lives on the host disk, and
/// also offered at /tmp; both paths are printed so the run's log says where
/// the renders went.
@MainActor
struct AskStakesRenderExportTests {

    private func export(_ ask: AskRequest, name: String) throws {
        let image = try renderAskSubview(AskOpeningSections(ask: ask), width: 390, background: .systemGroupedBackground)
        let data = try #require(image.pngData(), "no PNG data for \(name)")

        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("alfonso-ask-stakes", isDirectory: true)
        try FileManager.default.createDirectory(
            at: sandbox, withIntermediateDirectories: true)
        try data.write(to: sandbox.appendingPathComponent("\(name).png"))
        print("stakes render: \(sandbox.appendingPathComponent("\(name).png").path)")

        let tmp = URL(fileURLWithPath: "/tmp/alfonso-ask-stakes", isDirectory: true)
        if (try? FileManager.default.createDirectory(
            at: tmp, withIntermediateDirectories: true)) != nil {
            try? data.write(to: tmp.appendingPathComponent("\(name).png"))
            print("stakes render: \(tmp.appendingPathComponent("\(name).png").path)")
        }
    }

    /// Built by decoding with a recent askedAt, the way every real record
    /// arrives, so the relative age renders as a reader meets it.
    private func ask(_ fields: [String: Any]) throws -> AskRequest {
        var object = fields
        object["requestID"] = "ask_render"
        object["askedAt"] = Int64(Date().timeIntervalSince1970 * 1_000) - 2 * 3_600_000
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(AskRequest.self, from: data)
    }

    /// All three facts present: a stopped agent, prose for what the decision
    /// touches, and a reversibility low enough to draw.
    @Test func exportsAnAskWithAllThreeStakes() throws {
        try export(try ask([
            "question": "Ship the verified ingestion fix to production now? This replaces the prod binary and restarts the service.",
            "urgency": "high",
            "blocking": true,
            "reversibility": 0.2,
            "scope": "One comment on a public issue in cortexkit/claustrum",
            "context": "The fix covers the traced failure mode; canary has been quiet for 2 hours.",
            "whyItMatters": "Production stays broken for affected users until this ships.",
        ]), name: "stakes-all-three")
    }

    /// None of the three: the ordinary ask, which the new lines must leave
    /// untouched.
    @Test func exportsAnAskWithNoneOfTheStakes() throws {
        try export(try ask([
            "question": "Which size should the audit panel run?",
            "urgency": "low",
            "context": "Seats add coverage; the audit is release-gating.",
        ]), name: "stakes-none")
    }

    /// Blocking and hard to undo together: the heaviest combination a reader
    /// meets.
    @Test func exportsAnAskThatIsBlockingAndHardToUndo() throws {
        try export(try ask([
            "question": "Delete the reclaimed worktree's branch, losing its 2 unmerged commits?",
            "urgency": "normal",
            "blocking": true,
            "reversibility": 0.15,
        ]), name: "stakes-blocking-hard-to-undo")
    }
}
