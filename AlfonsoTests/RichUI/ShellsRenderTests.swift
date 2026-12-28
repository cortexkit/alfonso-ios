import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The Shells tab and the shell screen drawn in light and dark, for review.
/// Each picture is written to /private/tmp/shells-renders.
@MainActor
@Suite(.serialized)
struct ShellsRenderTests {
    private static let folder = URL(fileURLWithPath: "/private/tmp/shells-renders", isDirectory: true)
    private static let tint = CreatureTint.neutral

    // MARK: The tab

    @Test func theTabWithRunningQuietAndEndedRows() async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let rows = [
            Self.row("bash-a", title: "Run focused tests", command: "TOKEN=<REDACTED_SECRET> cargo test -p api",
                     startedAgo: 134, lastOutputAgo: 2, now: nowMs),
            Self.row("bash-b", title: "Build the Linux release", command: "cargo build --release",
                     kind: "remote", remote: ["job_id": "job-1", "phase": "running"],
                     startedAgo: 420, lastOutputAgo: 1, now: nowMs, holder: "worker"),
            Self.row("bash-c", title: "Watch the dev server", command: "npm run dev -- --port 4173",
                     startedAgo: 1_500, lastOutputAgo: 250, now: nowMs),
            Self.row("bash-d", title: "Check the API package", command: "cargo check -p api",
                     startedAgo: 900, now: nowMs, endedAgo: 600, exit: 0),
            Self.row("bash-e", title: "Run integration tests", command: "cargo test --test integration",
                     startedAgo: 1_400, now: nowMs, endedAgo: 1_200, exit: 101),
        ]
        try await renderTab("tab-rows", rows: rows)
    }

    @Test func theEmptyTab() async throws {
        try await renderTab("tab-empty", rows: [])
    }

    @Test func theDetailsTabBarAtBothPhoneWidths() async throws {
        for width in [CGFloat(390), 375] {
            for offered in [true, false] {
                let tabs = AgentHistoryTab.shown(shellsOffered: offered)
                for style in [UIUserInterfaceStyle.light, .dark] {
                    var operations: Set<String> = [FedOperation.agentDetails.rawValue]
                    if offered { operations.insert(FedOperation.shellsList.rawValue) }
                    let reply = Data(#"{"runningCounts":{"mason":3},"timeline":{"events":[]}}"#.utf8)
                    let source = try await AgentDetailsTestPage.source(client: ShellsStubClient(available: operations, detailsReply: reply))
                    await source.shells.checkOffered()
                    source.update(row: source.row, needsYou: (0..<2).map { index in
                        .init(source: .ask(requestID: "ask-\(index)"), question: "Ship this?", options: [],
                              isBlocking: false, isHardToUndo: false, raisedAtMs: nil)
                    }, creature: nil)
                    let (preferences, cleanup) = AgentDetailsTestPage.preferences()
                    defer { cleanup() }
                    preferences.tab = offered ? .shells : .work
                    let page = AgentDetailsPageController(source: source, preferences: preferences)
                    let name = "details-\(tabs.count)-tabs-\(Int(width))-\(style == .dark ? "dark" : "light")"
                    try await draw(page, name: name, style: style, width: width)
                    #expect(page.preparedRow(.tabs)?.pieces.compactMap(\.action).count == tabs.count)
                }
            }
        }
    }

    // MARK: One shell

    @Test func aShellFollowingItsOutput() async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let row = try Self.decode(Self.row("bash-a", title: "Run focused tests",
                                           command: "TOKEN=<REDACTED_SECRET> cargo test -p api",
                                           startedAgo: 74, lastOutputAgo: 1, now: nowMs))
        var text = "   Compiling api v0.4.1 (/work/project/api)\n    Finished `test` profile in 41.2s\n"
        text += "     Running unittests src/lib.rs\n\nrunning 48 tests\n"
        for index in 0..<42 { text += "test routes::case_\(index) ... ok\n" }
        let entries: [ShellOutputEntry] = [
            .start(ShellOutputStart(taskId: "bash-a", ansi: "strip", truncatedBefore: nil)),
            .chunk(ShellOutputChunk(stream: "stdout", offset: 0, endOffset: 200, text: text)),
            .chunk(ShellOutputChunk(stream: "stdout", offset: 200, endOffset: 290, text: ShellsWire.withheldText)),
            .chunk(ShellOutputChunk(stream: "stdout", offset: 290, endOffset: 330, text: "test routes::auth_token ... ok\n")),
        ]
        try await renderShell("shell-following", row: row, entries: entries)
    }

    @Test func aPTYScreen() async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let row = try Self.decode(Self.row("bash-p", title: "Inspect terminal progress",
                                           command: "watch cargo test -p terminal", kind: "pty",
                                           startedAgo: 95, lastOutputAgo: 3, now: nowMs))
        let lines = [
            "Every 2.0s: cargo test -p terminal",
            "",
            "running 12 tests",
            "test grid::wraps ... ok",
            "test grid::scrolls ... ok",
            "test cursor::moves ... ok",
            "test cursor::hides ... ok",
            "",
            "test result: ok. 12 passed; 0 failed",
        ]
        let entries: [ShellOutputEntry] = [
            .start(ShellOutputStart(taskId: "bash-p", ansi: "strip", truncatedBefore: nil)),
            .screen(ShellScreen(rows: 12, cols: 40, lines: lines, cursor: .init(row: 9, col: 0))),
        ]
        try await renderShell("shell-pty", row: row, entries: entries)
    }

    @Test func anEndedShell() async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let row = try Self.decode(Self.row("bash-d", title: "Check the API package", command: "cargo check -p api",
                                           startedAgo: 300, now: nowMs, endedAgo: 166, exit: 0))
        var text = ""
        for crate in ["serde", "tokio", "hyper", "axum", "sqlx", "tracing", "api-types", "api"] {
            text += "    Checking \(crate) v1.0.0\n"
        }
        text += "    Finished `dev` profile [unoptimized + debuginfo] target(s) in 2m 14s\n"
        let entries: [ShellOutputEntry] = [
            .start(ShellOutputStart(taskId: "bash-d", ansi: "strip", truncatedBefore: ShellOffsets(stdout: 4_096, stderr: 0))),
            .chunk(ShellOutputChunk(stream: "stdout", offset: 4_096, endOffset: 4_500, text: text)),
            .end(row),
        ]
        try await renderShell("shell-ended", row: row, entries: entries)
    }

    // MARK: Hosting

    private func renderTab(_ name: String, rows: [[String: Any]]) async throws {
        let reply = try JSONSerialization.data(withJSONObject: ["rows": rows])
        let detailsReply = try JSONSerialization.data(withJSONObject: [
            "work": [["kind": "mason", "id": "bg_worker_cedar", "title": "Release build", "status": "running"]],
            "timeline": ["events": []],
        ])
        for style in [UIUserInterfaceStyle.light, .dark] {
            let client = ShellsStubClient(listReplies: [reply], detailsReply: detailsReply)
            let row = try JSONDecoder().decode(AgentFleetRow.self, from: Data(#"""
                {"agentId":"agent-alf","displayName":"Alfonso","activity":"busy",
                 "residence":{"harness":"opencode","state":"active","session":"s"}}
                """#.utf8))
            let source = AgentPageSource(row: row, client: client, computerName: "Studio")
            await source.shells.checkOffered()
            if rows.contains(where: { ($0["holder"] as? [String: String])?["kind"] == "worker" }) {
                source.shells.filter = .withWorkers
            }
            await source.shells.refresh()
            await source.details.refresh()
            for worker in source.shells.rows where worker.holder.kind == "worker" {
                #expect(ShellsWording.work(for: worker, in: source.details.work)?.title == "Release build")
            }
            let suite = "shells-render-\(UUID().uuidString)"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let preferences = AgentHistoryPreferences(defaults: defaults)
            preferences.tab = .shells
            let view = AgentDetailsPageController(source: source, preferences: preferences)
            try await draw(view, name: "\(name)-\(style == .dark ? "dark" : "light")", style: style, width: 390)
        }
    }

    private func renderShell(_ name: String, row: ShellRow, entries: [ShellOutputEntry]) async throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let client = ShellsStubClient()
            let list = ShellsTabModel(agentID: "agent-alf", client: client)
            let output = ShellOutputModel(taskID: row.taskId, client: client)
            output.receive(entries)
            output.drawNow()
            let view = ShellScreenView(row: row, list: list, output: output, tint: Self.tint,
                                       who: "Alfonso", place: "Studio", sceneState: .foregroundInactive)
            try await draw(view, name: "\(name)-\(style == .dark ? "dark" : "light")", style: style)
        }
    }

    private func draw(_ view: some View, name: String, style: UIUserInterfaceStyle, width: CGFloat = 390) async throws {
        try await draw(UIHostingController(rootView: view), name: name, style: style, width: width)
    }

    private func draw(_ controller: UIViewController, name: String, style: UIUserInterfaceStyle, width: CGFloat = 390) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 844)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1.5))
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = window.screen.scale
        let data = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        #expect(data.count > 10_000, "\(name) drew almost nothing")
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let url = Self.folder.appendingPathComponent("\(name).png")
        try data.write(to: url, options: .atomic)
        print("shells render: \(url.path)")
    }

    // MARK: Rows

    private static func row(
        _ id: String, title: String, command: String, kind: String = "background", remote: [String: Any]? = nil,
        startedAgo: Int64, lastOutputAgo: Int64? = nil, now: Int64, endedAgo: Int64? = nil, exit: Int64? = nil,
        holder: String = "agent"
    ) -> [String: Any] {
        var row: [String: Any] = [
            "task_id": id, "revision": 1, "title": title, "command": command, "cwd": "/work/project",
            "kind": kind, "state": endedAgo == nil ? "running" : "ended",
            "started_at_ms": now - startedAgo * 1000, "output_bytes": ["stdout": 4_500, "stderr": 0],
            "holder": holder == "agent" ? ["kind": "agent", "agent_id": "agent-alf"]
                : ["kind": "worker", "agent_id": "agent-alf", "execution_id": "bg_worker_cedar"],
        ]
        if let remote { row["remote"] = remote }
        if let lastOutputAgo { row["last_output_at_ms"] = now - lastOutputAgo * 1000 }
        if let endedAgo {
            row["ended_at_ms"] = now - endedAgo * 1000
            row["end_reason"] = "exited"
            if let exit { row["exit"] = ["code": exit] }
        }
        return row
    }

    private static func decode(_ row: [String: Any]) throws -> ShellRow {
        try ShellsWire.decoder().decode(ShellRow.self, from: JSONSerialization.data(withJSONObject: row))
    }
}
