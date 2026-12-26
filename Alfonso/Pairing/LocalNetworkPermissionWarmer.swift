/// Warms the iOS Local Network permission prompt. On iOS 14+ the first LAN dial
/// triggers a system prompt; if it fires mid-ceremony (right after the scan, on
/// the first dial) it stalls pairing behind a modal the user must read, and the
/// rotating pairing window can expire underneath it. The design note mandates
/// warming the prompt on scan-screen ENTRY — before any dial — so the real dial
/// is immediate once a QR is scanned.
///
/// Fixture: a no-op that records it was called. A real conformer performs the
/// cheap warm-up dial (or the API's proactive trigger) that raises the prompt.
protocol LocalNetworkPermissionWarmer: Sendable {
    func warm() async

    /// Whether a warm-up has already run to its end on this install. From then
    /// on iOS has raised the prompt, so a dial no longer needs to wait for it.
    func hasFinishedBefore() async -> Bool
}

// MARK: - Fixture

/// No-op warmer for UI development and tests. Records the call count so a test
/// can assert the prompt was warmed on scan-screen entry.
actor FixtureLocalNetworkPermissionWarmer: LocalNetworkPermissionWarmer {
    private(set) var warmCallCount = 0

    func warm() async {
        warmCallCount += 1
    }

    func hasFinishedBefore() async -> Bool { warmCallCount > 0 }
}
