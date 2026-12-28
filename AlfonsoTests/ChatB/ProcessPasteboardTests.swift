import Testing
@testable import AlfonsoTestSupport

/// Pasteboard-related suites use private named boards, never the general board.
/// Ordinary text paste is intercepted before UIKit can read the general board.
/// The `.serialized` suite keeps these UIKit view lifecycle tests from running
/// concurrently; it is not permission to use the shared clipboard.
@Suite("process pasteboard", .serialized)
enum ProcessPasteboardTests {}
