import Foundation
import Testing

@testable import Alfonso

/// What a tapped notification and a foreground arrival are wired to do.
///
/// Both rules live where a unit test cannot reach them — a delegate callback and
/// a SwiftUI modifier — so they are scanned. The rules matter more than the
/// mechanism, and both have already shipped broken in ways their absence
/// explains exactly.
@MainActor
@Suite("foreground push")
struct ForegroundPushTests {
    /// The whole body of the method that follows a marker, by matching braces.
    ///
    /// A fixed character window was tried first and quietly failed: the body grew
    /// past it, the assertion stopped seeing the line it was about, and the test
    /// reported the rule missing when it was present. A window is a guess about
    /// length; the braces are the actual extent.
    static func methodBody(after marker: String, in source: String) -> String? {
        guard let marker = source.range(of: marker),
              let open = source[marker.upperBound...].firstIndex(of: "{")
        else { return nil }
        var depth = 0
        var index = open
        while index < source.endIndex {
            if source[index] == "{" { depth += 1 }
            if source[index] == "}" {
                depth -= 1
                if depth == 0 { return String(source[open...index]) }
            }
            index = source.index(after: index)
        }
        return nil
    }

    private func source(_ relative: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(relative),
            encoding: .utf8)
    }

    /// A tap that arrives before the root view exists is still honoured.
    ///
    /// Tapping while the app is not running publishes the ask id during launch,
    /// so by the time the view appears the value is already there, unchanged. A
    /// change observer alone never fires for that, which is why the tap opened
    /// the app and went nowhere while the same tap with the app running worked.
    /// The root view watches the id with `Observations`, whose first value is
    /// the one already there and whose later values are the later taps, so one
    /// loop that claims every value it is given covers both.
    @Test func theRootViewClaimsAnAskThatArrivedBeforeItExisted() throws {
        let root = try source("Alfonso/Navigation/RootRouter.swift")
        let queue = try source("Alfonso/Navigation/RootLinkQueue.swift")

        let loop = root.components(separatedBy: "in Observations({ @MainActor in report.pendingTaps })")
        try #require(loop.count > 1, """
            nothing watches the published ask id, so neither a notification tapped \
            while the app was not running nor one tapped while it runs opens
            """)
        #expect(loop[1].prefix(240).contains("for tap in report.takeTaps() { claimNotificationTap(tap) }"), """
            the loop watching published taps never claims what it sees
            """)
        #expect(queue.contains("ask.value = tap"))
        #expect(root.contains("guard canRoute(tap), case let .ask(requestID) = tap.claim else { continue }"))
    }

    /// A foreground arrival the pipeline handled shows no system banner.
    ///
    /// The delegate callback cannot be driven from a test (a notification cannot
    /// be constructed), so its wiring is scanned; the decision it defers to is
    /// tested directly below.
    @Test func aHandledForegroundArrivalIsNotAlsoBannered() throws {
        let delegate = try source("Alfonso/Push/PushAppDelegate.swift")
        let body = try #require(Self.methodBody(after: "willPresent notification", in: delegate))

        #expect(body.contains("let accepted = await MainActor.run { LiveUpdateBridge.shared.deliver(event) }"), """
            the foreground path does not ask the pipeline whether it took the event
            """)
        #expect(body.contains("complete(Self.foregroundPresentation(pipelineAccepted: accepted))"), """
            the foreground path decides its banner without the pipeline's answer, so \
            it either always banners (the same news twice) or never does (no news at \
            all when nothing in the app is listening)
            """)
        #expect(PushAppDelegate.foregroundPresentation(pipelineAccepted: true) == [])
        // The suppression must be the DELIVERED case only. A payload nothing can
        // open has no in-app notice standing in for it, so it keeps its banner.
        #expect(body.contains("complete([.banner, .sound])"), """
            an unopenable payload is silenced along with the handled ones, leaving \
            the reader with no sign of it at all
            """)
    }

    /// An event nothing in the app will act on keeps its system banner.
    ///
    /// The pipeline is created the first time a surface needs it, so during pairing
    /// there is none; and until the asks surface attaches its store, a pipeline that
    /// exists applies and announces nothing. Suppressing the banner in either case
    /// means a new ask arrives while the app is open with no sign at all.
    @Test func anEventThePipelineCannotTakeKeepsItsBanner() {
        let event = LiveEvent.askAppeared(requestID: "ask_a", eventAtMs: 1_000)

        let noPipeline = LiveUpdateBridge()
        #expect(noPipeline.deliver(event) == false, "no pipeline exists, yet the event was reported taken")

        let client = LiveUpdateTestClient()
        let storeless = LiveUpdateHub(
            toasts: ToastCenter(lifetime: .seconds(600)))
        let unattached = LiveUpdateBridge()
        unattached.hub = storeless
        #expect(unattached.deliver(event) == false, """
            the pipeline has no store to apply into, yet the event was reported taken
            """)

        let hub = LiveUpdateHub(
            toasts: ToastCenter(lifetime: .seconds(600)))
        let store = AskListViewModel(client: client)
        hub.attach(store: store)
        let attached = LiveUpdateBridge()
        attached.hub = hub
        #expect(attached.deliver(event) == true, "a pipeline with a store refused the event")

        #expect(PushAppDelegate.foregroundPresentation(pipelineAccepted: false) == [.banner, .sound])
    }
}
