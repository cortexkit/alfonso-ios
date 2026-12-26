import Foundation
import Testing

/// Work that redraws something waits while a scroll view follows a finger or
/// decelerates (`ScrollQuiet`). On the home screen a chat redraw, a board read
/// and the agent list each took 20 to 120 ms of the main thread, and the dock
/// stuttered whenever one landed during a scrub. The waits sit in a view's
/// redraw and in asynchronous paths that no test here runs while a scroll is
/// under way, so the source is checked. The check is first run on samples that
/// each drop one wait, to show it would catch that.
struct ScrollQuietTests {
    /// Each place that waits, by file, as the code reads with every run of
    /// whitespace made one space.
    private static let waits: [(file: String, code: String)] = [
        ("Alfonso/Live/ScrollQuiet.swift",
         "static var isScrolling: Bool { RunLoop.main.currentMode == .tracking }"),
        ("Alfonso/Live/ScrollQuiet.swift",
         "RunLoop.main.perform(inModes: [.default]) { continuation.resume() }"),
        ("Alfonso/Projects/AlfonChatView+Rendering.swift",
           "func refreshScreen(_ cause: RefreshCause = .structural) { #if DEBUG defer { onTranscriptRedrawForTesting?() } #endif guard isViewLoaded else { return } if ScrollQuiet.isScrolling, !collectionView.isTracking, !collectionView.isDecelerating {"),
        ("Alfonso/Boards/BoardDetailViewModel.swift",
         "await ScrollQuiet.wait() adopt(state, reply: reply, version: version)"),
        ("Alfonso/Home/HomeShellLiveHost.swift",
         "await ScrollQuiet.wait() guard !Task.isCancelled, drawSequence == sequence else { return false }"),
        ("Alfonso/Home/HomeShellLiveHost.swift",
         "await ScrollQuiet.wait() guard (holders[agentID] ?? 0) == board.computer else { return } if let model = pageBoard(for: board) {"),
        ("Alfonso/Home/HomeShellLiveHost.swift",
         "await ScrollQuiet.wait() self?.adoptAttention()"),
    ]

    private static func wired(_ sources: [String: String]) -> Bool {
        waits.allSatisfy { sources[$0.file]?.contains($0.code) == true }
    }

    @Test func redrawsWaitForScrollsToStop() throws {
        var sample: [String: String] = [:]
        for wait in Self.waits { sample[wait.file, default: ""] += wait.code + " " }
        #expect(Self.wired(sample))
        for wait in Self.waits {
            var dropped = sample
            dropped[wait.file] = dropped[wait.file]?.replacingOccurrences(of: wait.code, with: "")
            #expect(!Self.wired(dropped), "the check passes without: \(wait.code)")
        }

        var sources: [String: String] = [:]
        for file in Set(Self.waits.map(\.file)) { sources[file] = try Self.source(file) }
        #expect(Self.wired(sources))
    }

    /// The file's text with every run of whitespace made one space, so a scan
    /// matches the code whatever its line breaks and indentation.
    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
