import Foundation
import Testing
@testable import Alfonso

/// That a tapped notification is actually WIRED to navigation.
///
/// The push happens inside a SwiftUI view body, which no unit test can
/// evaluate, so the hand-offs are read from the source. The behaviour itself,
/// a tap ending on the right screen, is driven end to end in
/// `NotificationTapNavigationTests`.
struct DeepLinkWiringTests {

    /// A held request is pushed only once no sheet covers home.
    ///
    /// A screen pushed onto home's stack while a sheet over it is still
    /// animating away can land without ever appearing: CI caught a tap made
    /// with a sheet open over home (Rooms, when it still opened as one)
    /// leaving an untitled screen whose read never started.
    /// So each pushing loop skips while the cover is up, and each sheet over
    /// home raises the cover when its content appears and lowers it in its
    /// dismissal callback. The race shows only with a slow machine's timing,
    /// so this scan keeps the guard in place where the tap test cannot.
    @Test func aHeldRequestWaitsUntilNothingCoversHome() throws {
        // Controls: the check passes a guarded loop and fails an unguarded one.
        #expect(Self.waitsForCover("for await (id, covered) in Observations({ @MainActor in (link.value, cover.isCovered) }) { guard let id, !covered else { continue }"))
        #expect(!Self.waitsForCover("for await id in Observations({ @MainActor in link.value }) { guard let id else { continue }"))

        let root = try source("Alfonso/Navigation/RootRouter.swift")
        for (marker, push) in [
            ("let link = links.ask", "openOverHome(.ask(AskRoute(requestID: requestID)))"),
            ("let link = links.elicitation", "openOverHome(.elicitation(ElicitationRoute("),
            ("let link = links.room", "openOverHome(.room(route))"),
        ] {
            let section = try #require(root.components(separatedBy: marker).dropFirst().first,
                                       "no pending-link loop for \(marker)")
            #expect(section.contains(push), "no Observations loop makes \(push)")
            #expect(Self.waitsForCover(String(section.prefix(1_200))),
                    "\(push) does not wait for the sheet over home to finish closing")
        }
        let controller = try source("Alfonso/Navigation/RootViewController.swift")
        #expect(controller.contains("homeCover.isCovered = true"))
        let dismissal = try #require(controller.range(of: "private func finishDismissal"))
        #expect(controller[dismissal.lowerBound...].contains("homeCover.isCovered = false"),
                "a root sheet no longer waits for its dismissal completion before releasing links")
    }

    private static func waitsForCover(_ loop: String) -> Bool {
        loop.contains("cover.isCovered") && loop.contains("!covered")
    }

    /// A request to open a screen is never handed from one view to the next by
    /// `onChange`: not a tapped ask, consent request or room mention.
    ///
    /// SwiftUI can lose an `onChange`: a value that changes in the first frames
    /// after a navigation push is recorded as seen while the action never runs,
    /// and nothing fires for it again. A tap published in that window opened
    /// nothing and stayed unclaimed. The hand-offs are watched with
    /// `Observations` instead, which reports every change; this keeps the lossy
    /// form from coming back, since the race it loses is too narrow to
    /// reproduce on demand.
    @Test func aNavigationRequestIsNeverHandedOffThroughOnChange() throws {
        #expect(!Self.handsOffRequestThroughOnChange(try source("Alfonso/Navigation/RootLinkQueue.swift")), """
            the root view observes a navigation request with onChange, which \
            SwiftUI can skip, leaving the tap unopened; watch it with Observations
            """)
    }

    /// The matcher the scan above uses still catches every hop of every
    /// hand-off, however it is spaced, and leaves the `onChange` uses that
    /// carry no request alone.
    @Test func theMatcherCatchesAPlantedOnChangeHandOff() {
        // The tapped ask: published by the app delegate, then held by the root.
        #expect(Self.handsOffRequestThroughOnChange(".onChange(of: pushReport.pendingTaps) { _, taps in"))
        #expect(Self.handsOffRequestThroughOnChange(".onChange(of:pendingAskDeepLink) { _, id in"))
        #expect(Self.handsOffRequestThroughOnChange(".onChange( of : pendingAskDeepLink.value ) { _, id in"))
        // The tapped consent request, at the same two hops.
        #expect(Self.handsOffRequestThroughOnChange(".onChange(of:pendingElicitationDeepLink) { _, id in"))
        // The tapped room mention, at the same two hops.
        #expect(Self.handsOffRequestThroughOnChange(".onChange(of:pendingRoomDeepLink) { _, route in"))
        // The onChange uses that remain carry no request, and names that only
        // begin like a request's are not one.
        #expect(!Self.handsOffRequestThroughOnChange(".onChange(of: pairingModel?.state) { _, newState in"))
        #expect(!Self.handsOffRequestThroughOnChange(".onChange(of: scenePhase) { _, phase in"))
        #expect(!Self.handsOffRequestThroughOnChange(".onChange(of: pushReport.pendingTapsCount) { _, count in"))
        #expect(!Self.handsOffRequestThroughOnChange(".onChange(of: pendingAskDeepLinks) { _, links in"))
    }

    /// Whether `source` observes any hop of a navigation hand-off with
    /// `onChange`: an id the app delegate publishes, or a request the root
    /// view holds.
    private static func handsOffRequestThroughOnChange(_ source: String) -> Bool {
        source.range(
            of: #"onChange\s*\(\s*of\s*:\s*(pushReport\.pendingTaps|pendingAskDeepLink|pendingElicitationDeepLink|pendingRoomDeepLink)\b"#,
            options: .regularExpression) != nil
    }

    /// The `Observations` loop whose body makes `call`, from the last
    /// `Observations` before that call up to it, or nil if no loop makes it.
    private static func loop(in source: String, opening call: String) -> String? {
        guard let end = source.range(of: call),
              let start = source.range(of: "in Observations({", options: .backwards,
                                       range: source.startIndex..<end.lowerBound)
        else { return nil }
        return String(source[start.lowerBound..<end.upperBound])
    }

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
