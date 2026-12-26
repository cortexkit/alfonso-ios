import Foundation
import Testing
@testable import Alfonso

/// The mirror trace names which peer was queried, not only how many came back.
///
/// An empty mirror has two unrelated causes in different components: the peer
/// genuinely publishes nothing, or the wrong key was queried. A count alone cannot
/// separate them, and the message the reader forwards is all a remote diagnostician
/// gets.
struct MirrorTraceTests {

    /// A truncated key must not render the same as the real one.
    ///
    /// Keys are padded or cut at the tail, so they share their opening characters.
    /// A prefix-only label makes a wrong key indistinguishable from a right one —
    /// while querying that wrong key returns exactly the empty mirror being
    /// diagnosed.
    @Test func atruncatedKeyIsDistinguishableFromTheRealOne() throws {
        let real = "a1b2c3d4dd12ebc55d466698944367482fc8c6f1747cc1cd76e15c96b6f35a5a"
        let truncated = "a1b2c3d400000000000000000000000000000000000000000000000000000000"

        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        #expect(source.contains("\\(peerHex.prefix(8))\\u{2026}\\(peerHex.suffix(4))"), """
            the mirror trace labels the key by prefix alone, so a truncated key renders \
            identically to the real one
            """)

        // The label rule itself, applied to both keys: they must differ.
        func label(_ key: String) -> String { "\(key.prefix(8))…\(key.suffix(4))" }
        #expect(label(real) != label(truncated), """
            head-and-tail still collides for these two keys, so the label cannot expose \
            a truncated key
            """)
        #expect(label(real) == "a1b2c3d4…5a5a")
        #expect(label(truncated) == "a1b2c3d4…0000")
    }

    /// The candidate kinds are reported when a row exists.
    ///
    /// A row that exists but carries no relay marker is a different fault from a row
    /// that is absent, and both render as "no relay route" without this.
    @Test func thekindsArereportedForANonEmptyMirror() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        #expect(source.contains("timing.noteDiagnostic(\"kinds \\(kinds)\")"), """
            a non-empty mirror without a relay marker reports the same as an empty one, \
            so a present-but-incomplete row is invisible
            """)
        #expect(source.contains("if mirror.isEmpty == false {"), """
            the kinds line is not guarded to a non-empty mirror, so an empty one would \
            report an empty kind list as though it were a finding
            """)
    }

    private static func read(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing at \(path)")
        return source
    }
}

/// The trace says which side an empty result implicates.
///
/// A count for one key cannot distinguish a snapshot that lacked that peer from a
/// mirror that was never populated: both render as zero. The whole-mirror size and
/// whether the socket was reused are what separate them, and the person forwarding
/// the message cannot go back and ask.
struct MirrorProvenanceTraceTests {

    /// Reuse and total rows are both reported.
    @Test func thetraceReportsReuseAndTotalRows() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        #expect(source.contains("reusedRendezvous ? \"reused\" : \"fresh\""), """
            the trace does not say whether the socket was reused, so a mirror left over \
            from an earlier session reads the same as a freshly served one
            """)
        #expect(source.contains("mirror holds \\(rows) rows"), """
            the trace reports only the queried key's count, so an unpopulated mirror \
            reads the same as a snapshot that omitted this peer
            """)
    }

    /// The size comes from the whole mirror, not the queried row.
    ///
    /// Counting the queried row would restate the number already printed and answer
    /// nothing — the question is whether the mirror holds anything AT ALL.
    @Test func thesizeIsOfTheWholeMirror() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        #expect(source.contains("await rdv.currentMirror().count"), """
            the row count is not taken from the whole mirror, so it cannot show that \
            the mirror is empty rather than missing one peer
            """)
    }

    private static func read(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing at \(path)")
        return source
    }
}

/// An absent row is reported differently from an empty one.
///
/// The lookup returns nil for a peer the snapshot does not contain and an empty list
/// for a peer it contains with nothing published. Those are answered by different
/// people — one is a delivery or identity question, the other a publication question
/// — so a report that collapses them cannot be acted on by either.
struct RowPresenceTraceTests {

    /// Row presence is read and printed, not inferred from the count.
    @Test func rowPresenceIsReportedSeparately() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        #expect(source.contains("await rdv.deviceRow(forPubkey: peerHex) != nil"), """
            row presence is never queried, so an absent row and a published-nothing \
            row are indistinguishable in the report
            """)
        #expect(source.contains("rowPresent ? \"row present\" : \"NO ROW\""), """
            row presence is queried but not printed, which is the same blindness with \
            an extra call
            """)
    }

    /// The coalesce is not the only reader of the lookup.
    ///
    /// `?? []` is fine for iterating, but if it is the ONLY use then the nil case has
    /// already been erased before anything can report it.
    @Test func thenilCaseSurvivesTheCoalesce() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        let queriedFirst = source.range(of: "let queried = await rdv.candidates(forPubkey: peerHex)")
        let coalesced = source.range(of: "let mirror = queried ?? []")
        #expect(queriedFirst != nil && coalesced != nil, """
            the lookup result is coalesced inline, so nil is erased at the point of \
            the call and cannot be reported
            """)
    }

    private static func read(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing at \(path)")
        return source
    }
}

/// The relay breadcrumbs reach the connection screen, and stay out of the message a
/// reader sees when a screen cannot load.
///
/// They answer "which side owns this failure" rather than "what happened to me", so
/// the reader who needs them is diagnosing, not blocked. Putting them in the error
/// text puts a paragraph of internals in front of everyone to serve the rarer case.
struct DiagnosticPlacementTests {

    /// The trace carries them, and its report renders them.
    @Test func thereportRendersTheDiagnostics() {
        var recorder = DialTraceRecorder()
        recorder.noteDiagnostic("rdv ready")
        recorder.noteDiagnostic("mirror(a1b2c3d4…5a5a) NO ROW, 0 candidates")
        let report = recorder.finish(outcome: "failed").report()

        #expect(report.contains("relay path:"), """
            the diagnostics section is absent from the report, so the breadcrumbs are \
            recorded and never shown anywhere
            """)
        #expect(report.contains("mirror(a1b2c3d4…5a5a) NO ROW, 0 candidates"))
    }

    /// A trace with no breadcrumbs does not render an empty section.
    @Test func anemptyDiagnosticListRendersNothing() {
        let report = DialTraceRecorder().finish(outcome: "connected").report()
        #expect(!report.contains("relay path:"), """
            a successful dial renders an empty diagnostics heading, which reads as a \
            fault with no detail
            """)
    }

    /// The user-facing relay failure is one sentence, carrying no trace.
    ///
    /// Scanned because the string is built inside an actor method that needs a live
    /// rendezvous socket to reach.
    @Test func theuserFacingFailureCarriesNoTrace() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        #expect(!source.contains("[trace: \\(trace.joined"), """
            a diagnostic trace is appended to the message shown when a screen cannot \
            load, putting internals in front of every reader
            """)
    }

    /// Relay availability is asked of the service, never inferred from the mirror.
    ///
    /// The service grants or refuses with a reason it alone knows. This client used
    /// to refuse first, on the absence of a marker in the mirror row — declining to
    /// ask the only party that could answer, then reporting a cause it had guessed.
    ///
    /// The absence was not evidence either: the marker is written once at
    /// enrollment and stored like an address, so it expires a day later while relay
    /// itself keeps working. That is why the fault returned days after every
    /// re-enrollment appeared to cure it.
    @Test func theMirrorCannotVetoARelayGrant() throws {
        let source = try Self.read("Alfonso/Fed/FedManagementClient.swift")
        #expect(!source.contains("guard hasRelayMarker"), """
            the client refuses to request a relay grant when the mirror holds no \
            marker, which is a precondition the service does not have and an \
            absence that expiry alone can produce
            """)
        #expect(!source.contains("your computer is not offering a relay route"), """
            the client still reports relay unavailability from its own inference \
            rather than from the service's refusal
            """)
        #expect(source.contains("mirror kinds"), """
            what the mirror held no longer reaches the dial trace, so a failed dial \
            cannot be diagnosed from a screenshot
            """)
    }

    private static func read(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        let source = try String(contentsOf: url, encoding: .utf8)
        try #require(!source.isEmpty, "scanned nothing at \(path)")
        return source
    }
}
