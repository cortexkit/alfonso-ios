import CryptoKit
import Foundation
import Testing
import UserNotifications
@testable import Alfonso

/// Withdrawing a notification whose question no longer needs an answer.
///
/// A withdrawal arrives as a silent push: no visible text, so the notification
/// extension is never invoked and the app itself opens the payload. The alternative
/// — waiting for the app to be opened and reconciling against a fleet snapshot —
/// leaves a withdrawn question on the lock screen for as long as the phone is
/// closed, which overnight is the whole night.
@MainActor
struct RetractPushTests {
    private let harness = AuthenticatedPushHarness()

    /// Seals a withdrawal with an isolated, stored sender key.
    private func sealed(_ payload: [String: Any]) throws -> String {
        try harness.seal(harness.plaintext(payload)).base64EncodedString()
    }

    private func plaintext(_ payload: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: payload)
    }

    /// A withdrawal is recognised from inside the seal, as an ask withdrawal
    /// because it names an ask.
    @Test func awithdrawalIsRecognised() throws {
        let data = try plaintext([
            PushPayloadKeys.kind: PushPayloadKeys.kindRetraction,
            PushPayloadKeys.askID: "ask_gone",
        ])
        #expect(PushPayloadReader.retraction(inPlaintext: data) == .ask("ask_gone"))
    }

    /// The withdrawal exactly as prefrontal's push sender writes it.
    ///
    /// Written out as a literal rather than through `PushPayloadKeys`, because a
    /// test built from the app's own constant agrees with any spelling: the
    /// phone read "retract" for weeks while every withdrawal the computer sent said
    /// "retraction", and nothing failed.
    @Test func theMacsWithdrawalIsRecognised() {
        let data = Data(#"{"askId":"ask_x","kind":"retraction","eventAtMs":1790000000000}"#.utf8)
        #expect(PushPayloadReader.retraction(inPlaintext: data) == .ask("ask_x"))
    }

    /// A payload with NO kind is a delivery, not a withdrawal.
    ///
    /// Every payload proven on hardware so far carries no kind at all. A reader that
    /// required one would treat each of them as malformed, so absence has to mean
    /// the original behaviour rather than an error.
    @Test func apayloadWithoutAKindIsADelivery() throws {
        let data = try plaintext([PushPayloadKeys.askID: "ask_live"])
        #expect(PushPayloadReader.retraction(inPlaintext: data) == nil, """
            a payload carrying no kind was read as a withdrawal, so every delivery \
            from the current sender would clear itself on arrival
            """)
    }

    /// An unrecognised kind is not a withdrawal.
    ///
    /// A future sender may add kinds this build has never heard of. Removing a
    /// notification on one would discard a question on the strength of not
    /// understanding it.
    @Test func anunknownKindIsNotAWithdrawal() throws {
        let data = try plaintext([
            PushPayloadKeys.kind: "escalate", PushPayloadKeys.askID: "ask_live",
        ])
        #expect(PushPayloadReader.retraction(inPlaintext: data) == nil)
    }

    /// A withdrawal names its question, and the id survives the seal.
    ///
    /// The id is sealed rather than sent in the clear: the relay service cannot read
    /// what it carries, and a plaintext withdrawal would hand it the ids of every
    /// question that gets withdrawn, plus the timing tying each to its delivery.
    @Test func awithdrawalSurvivesTheSeal() throws {
        let blob = try sealed([
            PushPayloadKeys.kind: PushPayloadKeys.kindRetraction,
            PushPayloadKeys.askID: "ask_sealed",
        ])
        let data = try #require(
            PushPayloadReader.sealedBlob(in: [PushPayloadKeys.sealedBlob: blob]))
        let opened = try harness.open(data)

        #expect(PushPayloadReader.retraction(inPlaintext: opened) == .ask("ask_sealed"))
    }

    /// A withdrawal with no question named removes nothing.
    ///
    /// Without an id there is nothing to match, and removing on that basis would
    /// clear the whole lock screen from a malformed payload.
    @Test func awithdrawalWithoutAnIDNamesNothing() throws {
        let data = try plaintext([PushPayloadKeys.kind: PushPayloadKeys.kindRetraction])
        #expect(PushPayloadReader.retraction(inPlaintext: data) == nil)
    }

    /// The host's ask withdrawal, byte for byte as prefrontal's push sender
    /// seals it, goes through the silent-push decision and removes the ask's
    /// notification — and only that one.
    ///
    /// The payload is a literal rather than built from this app's constants on
    /// purpose: a kind spelled the same wrong way on both sides would pass a
    /// test built from the constant, which is how a withdrawal word the host
    /// never sent went unnoticed.
    @Test func theHostsAskRetractionClearsItsNotification() throws {
        let hostPlaintext = Data(
            #"{"askId": "ask_x", "kind": "retraction", "eventAtMs": 1790000000000}"#.utf8)
        let blob = try sealed(try #require(
            try JSONSerialization.jsonObject(with: hostPlaintext) as? [String: Any]))
        let opened = try harness.open(
            #require(PushPayloadReader.sealedBlob(in: [PushPayloadKeys.sealedBlob: blob])))

        let route = SilentPushRoute(plaintext: opened)
        #expect(route == .retraction(.ask("ask_x")),
            "the host's withdrawal was not read as one, so it clears nothing")
        guard case let .retraction(retraction) = route else { return }
        let delivered = [
            DeliveredNotification(id: "n_ask_x", askID: "ask_x", verifiedComputerID: "sender"),
            DeliveredNotification(id: "n_ask_y", askID: "ask_y", verifiedComputerID: "sender"),
            DeliveredNotification(id: "n_card_x", askID: nil, elicitationID: "ask_x", verifiedComputerID: "sender"),
        ]
        #expect(NotificationReconcile.notificationIDs(clearedBy: retraction, delivered: delivered, computerID: "sender")
            == ["n_ask_x"])
    }
}

/// The silent-push path is wired, not merely implemented.
///
/// Every piece above is reachable only if the system delivers a silent push to this
/// app and a delegate method receives it — and both live where no unit test can
/// look: one in the generated bundle configuration, the other in a UIKit callback.
/// A source scan is what binds the capability to its caller.
@MainActor
struct RetractWiringTests {

    private func read(_ relativePath: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(relativePath),
            encoding: .utf8)
    }

    /// The app declares the background mode a silent push requires.
    ///
    /// Without it the system discards such a push before any app code runs, so the
    /// handler below would be correct and never invoked — and a sender waiting for
    /// acknowledgement would wait forever.
    @Test func thebackgroundModeIsDeclared() throws {
        let project = try read("project.yml")
        #expect(project.contains("UIBackgroundModes:"),
                "the scan did not find the background modes list")
        #expect(project.contains("- remote-notification"), """
            the remote-notification background mode is not declared, so iOS will \
            discard every withdrawal before this app can act on it
            """)
    }

    /// The delegate implements the callback a silent push arrives on.
    @Test func thesilentPushHandlerExists() throws {
        let delegate = try read("Alfonso/Push/PushAppDelegate.swift")
        #expect(delegate.contains("didReceiveRemoteNotification userInfo:"), """
            no handler receives a silent push, so a withdrawal reaches the app and \
            is dropped
            """)
        #expect(delegate.contains("NotificationReconcileRunner.remove(askID:"), """
            the handler does not remove the named notification, so a withdrawal is \
            received and does nothing
            """)
    }

    /// The handler reports no-data when it removed nothing.
    ///
    /// The system decides how willingly to wake an app from what it reports, so
    /// claiming new data for a wake that changed nothing spends future wakes — and
    /// those wakes are the mechanism this depends on.
    @Test func thehandlerReportsHonestly() throws {
        let body = try silentPushHandlerBody(read("Alfonso/Push/PushAppDelegate.swift"))
        #expect(body.contains(".noData"), "no path reports an unproductive wake")
        #expect(body.contains(".newData"), "no path reports a productive one")
    }

    /// The body of the silent-push handler.
    ///
    /// Bounded by the next member's documentation rather than by a character
    /// count: a fixed window stops covering the code it checks the moment the
    /// handler grows, and the assertion then passes or fails on the length of
    /// something unrelated.
    func silentPushHandlerBody(_ delegate: String) throws -> String {
        let afterMarker = try #require(
            delegate.components(separatedBy: "didReceiveRemoteNotification userInfo:").last,
            "the handler is not present at all")
        // The next member starts at its own doc comment; the handler ends before it.
        guard let end = afterMarker.range(of: "\n    /// ") else { return afterMarker }
        return String(afterMarker[..<end.lowerBound])
    }

}
