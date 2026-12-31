import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What Approvals recorded for allowed requests: some of the services that ask report what became of it, and most never do.
@MainActor @Suite(.serialized)
struct AwaitedReportCardTests {
    private static let samples = ServedSampleFolder(name: "consent-awaits-execution-v1-pretag",
                                                    manifest: "1716f9c12452c4e260f875160d8536d7a7bd642776f5bc876ee8add6643a4e49")
    private static let waiting = "Waiting for the Fonso to act on it."

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    @Test(arguments: [("reported", true), ("command_outside_the_sandbox", true), ("session_ended_before_a_report", true),
                      ("programs_always_allowed", false), ("declined", false), ("a_service_that_never_reports", false)])
    func onlyAReportThatCanStillComeIsWaitedFor(_ name: String, _ waits: Bool) throws {
        let card = try ServedSampleFolder.card(get: Self.samples.object("cases", [name, "answered", "reply"]))
        let phone = try ApprovalPageTestsHelpers.Phone(card, computer: "studio", at: 10_000)
        #expect(Self.texts(of: phone).contains { $0.contains(Self.waiting) } == waits)
        // The computer sends nothing new when the half hour is over, so the page has to notice it by itself.
        phone.advance(30 * 60 * 1_000)
        #expect(!Self.texts(of: phone).contains { $0.contains(Self.waiting) }, "\(Self.texts(of: phone))")
    }

    @Test(arguments: [("reported", "after_the_report", "Done"), ("command_outside_the_sandbox", "after_the_report", "It has started.")])
    func whatBecameOfItIsSaid(_ name: String, _ step: String, _ sentence: String) throws {
        let card = try ServedSampleFolder.card(get: Self.samples.object("cases", [name, step, "reply"]))
        let texts = Self.texts(of: try ApprovalPageTestsHelpers.Phone(card, computer: "studio", at: 10_000))
        #expect(texts.contains { $0.contains(sentence) }, "\(texts)")
    }

    private static func texts(of phone: ApprovalPageTestsHelpers.Phone) -> [String] {
        guard let view = phone.view else { return [] }
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        return UIKitComparison.visibleTexts(in: view)
    }
}
