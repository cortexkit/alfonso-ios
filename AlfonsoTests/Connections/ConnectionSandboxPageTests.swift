import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct ConnectionSandboxPageTests {
    enum Recorded: CaseIterable, Sendable {
        case running, ready, disabled, workingFolderRefused, windows, windowsRefused, empty, callerRefused

        var server: String {
            switch self {
            case .running, .windows: "issue-tracker"
            case .disabled: "old-calendar"
            case .workingFolderRefused: "scratchpad"
            default: "notes"
            }
        }

        var file: String {
            switch self {
            case .windows, .windowsRefused: "list-windows.json"
            case .empty: "list-no-servers.json"
            case .callerRefused: "caller-refused.json"
            default: "list.json"
            }
        }

        var lines: [String] {
            let heading = "Sandbox on Studio"
            let read = ["Can read", "Everything except keys, logins and CortexKit’s data.", "Can write to"]
            switch self {
            case .running, .disabled:
                return [heading, "No sandbox · runs as you",
                        "The program can read and change files and use the internet with your permissions."]
            case .ready:
                return [heading, "Write to selected folders · internet on"] + read + [
                    "/Users/sam/Projects/notes, /Users/sam/Projects/journal, its temporary folder and its package cache."
                ]
            case .workingFolderRefused:
                return ["The server didn’t start. Its working folder is outside the folders it can write to.",
                        "Working folder", "/Users/sam/Projects/scratch", heading,
                        "Write to selected folders · internet off"] + read + ["Its temporary folder and package cache only."]
            case .windows:
                return [heading, "No sandbox · runs as you",
                        "Studio doesn’t limit the program. It can read and change files and use the internet with your permissions."]
            case .windowsRefused:
                return ["Studio can’t use this server’s sandbox right now, so the server didn’t start.", heading,
                        "Write to selected folders · internet on"] + read + [
                    #"C:\Users\sam\Projects\notes, its temporary folder and its package cache."#
                ]
            case .empty, .callerRefused:
                return []
            }
        }
    }

    @Test(arguments: Recorded.allCases)
    func recordedSandboxStatesReadInOrderBetweenStateAndSettings(_ sample: Recorded) async throws {
        let body = try ConnectionSandboxTestsHelpers.sample(sample.file)
        let computer = SandboxComputer("Studio", reply: sample == .callerRefused ? .refusal(body) : .body(body),
                                       server: sample.server, state: "disabled")
        let model = makeModel(for: [computer])
        let page = makePage(for: computer, in: model)
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        try await readFinished(computer, in: model, count: 1)
        _ = host.texts()
        let labels = spoken(in: page.scroll)
        let start = try #require(labels.firstIndex(of: "Off"))
        let end = try #require(labels.firstIndex(of: "What Fonsos may do"))
        try #require(start < end)
        let tail = sample.lines.isEmpty ? [] : ["You can change the sandbox on Studio."]
        #expect(Array(labels[(start + 1)..<end]) == sample.lines + tail)
    }

    @Test func failedRefreshKeepsFactsWhileWaitingThenReplacesThemAndCanRetry() async throws {
        let body = try ConnectionSandboxTestsHelpers.sample("list.json")
        let computer = SandboxComputer("Studio", reply: .body(body), offersWatch: true)
        let model = makeModel(for: [computer])
        let page = makePage(for: computer, in: model)
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        try await readFinished(computer, in: model, count: 1)
        try await readTestProgress { await computer.openedWatch != nil }
        let watch = try #require(await computer.openedWatch)
        let gate = ConnectionLatch()
        defer { Task { await gate.release() } }
        await computer.setReply(.offline)
        await computer.holdNextRead(gate)
        model.refresh()
        try await readTestProgress { await computer.listModules.count == 2 }
        #expect(host.texts().contains("Write to selected folders · internet on"))
        #expect(!watch.readerStopped)
        await gate.release()
        try await readFinished(computer, in: model, count: 2)
        let failed = host.texts()
        #expect(failed.contains("Couldn't load the sandbox."))
        #expect(!failed.contains("Write to selected folders · internet on"))
        #expect(!failed.contains("You can change the sandbox on Studio."))
        #expect(host.view("connection-sandbox-retry")?.accessibilityLabel == "Try again")

        await computer.setReply(.body(body))
        try host.tap("connection-sandbox-retry")
        try await readFinished(computer, in: model, count: 3)
        #expect(host.texts().contains("Write to selected folders · internet on"))
        #expect(!host.texts().contains("Couldn't load the sandbox."))
        #expect(await computer.watchModules == ["mcp-stdio-adapter"])
    }

    @Test(arguments: [false, true])
    func longFolderPathsWrapAndCanBeSelectedAtLargestType(_ multiple: Bool) async throws {
        let segment = String(repeating: "unbroken", count: 22)
        let path = "/\(segment)/\u{202E}notes"
        let other = "/\(segment)/journal"
        let computer = SandboxComputer("Stu\u{202E}dio", reply: .body(Self.reply(folders: multiple ? [path, other] : [path])))
        let model = makeModel(for: [computer])
        let page = makePage(for: computer, in: model)
        let host = try ConnectionsPageHost(page, category: .accessibilityExtraExtraExtraLarge)
        defer { host.close(); model.close() }
        host.window.overrideUserInterfaceStyle = .dark
        try await readFinished(computer, in: model, count: 1)
        let folders = "/\(segment)/\\u{202E}notes" + (multiple ? ", \(other)" : "")
        let text = "\(folders), its temporary folder and its package cache."
        #expect(host.texts().contains(#"Sandbox on Stu\u{202E}dio"#))
        let field = try #require(host.descendants(page.scroll).compactMap { $0 as? UITextView }.first)
        #expect(field.text == text)
        #expect(field.accessibilityLabel == text)
        #expect(field.isSelectable && !field.isEditable && !field.isScrollEnabled)
        #expect(field.textContainer.maximumNumberOfLines == 0)
        #expect(field.textContainer.lineBreakMode == .byWordWrapping)
        let line = try #require(field.font)
        #expect(field.bounds.height > line.lineHeight)
        let fitting = field.sizeThatFits(CGSize(width: field.bounds.width, height: .greatestFiniteMagnitude))
        #expect(field.bounds.height >= fitting.height)
        let frame = field.convert(field.bounds, to: page.scroll)
        #expect(frame.minX >= page.sides && frame.maxX <= page.scroll.bounds.width - page.sides)
    }

    enum Additional: CaseIterable, Sendable {
        case sandboxFailed, unknownReason, noReason, unknownAccess, noAccess, unavailable, remote
    }

    @Test(arguments: Additional.allCases)
    func warningsAndMissingOrUnknownFacts(_ sample: Additional) async throws {
        let folders = ["/home/ada/Notes"]
        let body: Data
        let lines: [String]
        switch sample {
        case .sandboxFailed:
            body = Self.reply(status: "failed", reason: "sandbox_failed", folders: folders)
            lines = ["Studio can’t use this server’s sandbox right now, so the server didn’t start."]
        case .unknownReason, .noReason:
            body = Self.reply(status: "refused", reason: sample == .unknownReason ? "future_reason" : nil, folders: folders)
            lines = ["The server didn’t start."]
        case .unknownAccess:
            body = Self.reply(effective: "future_access", folders: folders)
            lines = ["Sandbox on Studio", "Couldn't load the sandbox.", "Try again"]
        case .noAccess, .unavailable, .remote:
            body = Self.reply(effective: sample == .noAccess ? nil : "folders_offline", folders: folders)
            lines = []
        }
        let computer = SandboxComputer("Studio", reply: .body(body), kind: sample == .remote ? "remote" : "local")
        if sample == .unavailable { await computer.setAvailability(vault: true, adapter: false) }
        let model = makeModel(for: [computer])
        let page = makePage(for: computer, in: model)
        let host = try ConnectionsPageHost(page)
        defer { host.close(); model.close() }
        if sample == .remote {
            try await readTestProgress { model.presentation?.key == computer.key }
            await WatchTestSupport.settle()
            #expect(await computer.listProbeModules.isEmpty)
        } else if sample == .unavailable {
            try await readTestProgress { await computer.listProbeModules == ["mcp-stdio-adapter"] && model.sandboxReadInProgress == nil }
            #expect(await computer.listModules.isEmpty)
        } else {
            try await readFinished(computer, in: model, count: 1)
        }
        let text = host.texts()
        for line in lines { #expect(text.contains(line)) }
        if lines.isEmpty {
            #expect(!text.contains("Sandbox on Studio"))
            #expect(host.view("connection-sandbox-retry") == nil)
        } else if sample == .unknownAccess {
            #expect(!text.contains("Write to selected folders · internet off"))
            #expect(!text.contains("No sandbox · runs as you"))
            #expect(host.view("connection-sandbox-retry") != nil)
        } else {
            #expect(text.contains("/home/ada/Notes, its temporary folder and its package cache."))
        }
    }

    /// UIKit doesn't tell a page that it disappeared if it was still covered
    /// when it left. If it was covered so briefly that nothing was drawn, it
    /// isn't told that it moved.
    @Test(arguments: [true, false])
    func aPageThatWasCoveredStopsItsWatchWhenItLeaves(drawsTheCover: Bool) async throws {
        let studio = SandboxComputer("Studio", reply: .body(try ConnectionSandboxTestsHelpers.sample("list.json")), offersWatch: true)
        let model = makeModel(for: [studio])
        let navigation = UINavigationController(rootViewController: UIViewController())
        let host = try ConnectionsPageHost(navigation)
        defer { host.close(); model.close() }
        navigation.pushViewController(makePage(for: studio, in: model), animated: false)
        try await readFinished(studio, in: model, count: 1)
        try await readTestProgress("the page opened no watch") { await studio.openedWatch != nil }
        let watch = try #require(await studio.openedWatch)

        navigation.pushViewController(UIViewController(), animated: false)
        if drawsTheCover { host.window.layoutIfNeeded() }
        navigation.popViewController(animated: false)
        navigation.popViewController(animated: false)
        try await readTestProgress("the page that left still follows its watch") { watch.readerStopped }
        #expect(model.selectedKey == nil)
    }

    @Test func poppingThePageStopsItsWatchAndDropsALateReplyForThePreviousSelection() async throws {
        let notice = try ConnectionSandboxTestsHelpers.sample("watch-notice.json")
        let studio = SandboxComputer("Studio", reply: .body(try ConnectionSandboxTestsHelpers.sample("list.json")), offersWatch: true)
        let office = SandboxComputer("Office", reply: .body(try ConnectionSandboxTestsHelpers.sample("list-windows.json")),
                                     server: "issue-tracker")
        let model = makeModel(for: [studio, office])
        let navigation = UINavigationController(rootViewController: UIViewController())
        let host = try ConnectionsPageHost(navigation)
        defer { host.close(); model.close() }
        let first = makePage(for: studio, in: model)
        navigation.pushViewController(first, animated: false)
        try await readFinished(studio, in: model, count: 1)
        try await readTestProgress("the page opened no watch") { await studio.openedWatch != nil }
        let watch = try #require(await studio.openedWatch)

        let above = UIViewController()
        navigation.pushViewController(above, animated: false)
        #expect(!watch.readerStopped)
        navigation.popViewController(animated: false)
        #expect(await studio.watchModules.count == 1)

        let gate = ConnectionLatch()
        defer { Task { await gate.release() } }
        await studio.holdNextRead(gate)
        watch.send(.notice(notice))
        try await readTestProgress("the notice started no read") { await studio.listModules.count == 2 }
        let oldRead = try #require(model.sandboxReadInProgress)
        navigation.popViewController(animated: false)
        try await readTestProgress("the page that left still follows its watch") { watch.readerStopped }
        #expect(oldRead.isCancelled)

        navigation.pushViewController(makePage(for: office, in: model), animated: false)
        try await readFinished(office, in: model, count: 1)
        await gate.release()
        await oldRead.value
        let text = host.texts()
        #expect(text.contains("Sandbox on Office"))
        #expect(text.contains("Office doesn’t limit the program. It can read and change files and use the internet with your permissions."))
        #expect(!text.contains("Sandbox on Studio"))
        #expect(!text.contains("Write to selected folders · internet on"))
    }

    private static func reply(status: String = "ready", reason: String? = nil, effective: String? = "folders_offline",
                              folders: [String]) -> Data {
        var statusFields = ["state": status]
        statusFields["reason"] = reason
        var row: [String: Any] = ["id": "mcp:notes", "status": statusFields]
        if let effective { row["access"] = ["effective": effective, "folders": folders] }
        return ConnectionsFixture.data(["version": "test", "rows": [row]])
    }

    private func makeModel(for computers: [SandboxComputer]) -> ConnectionsModel {
        let model = ConnectionsModel()
        model.updateComputers(computers.map(\.source), accountID: "test-account")
        return model
    }

    private func makePage(for computer: SandboxComputer, in model: ConnectionsModel) -> ConnectionPage {
        ConnectionPage(model: model, key: computer.key, openHistory: { _ in }, openEntry: { _, _ in }, close: {})
    }

    private func readFinished(_ computer: SandboxComputer, in model: ConnectionsModel, count: Int) async throws {
        try await readTestProgress("\(computer.id) wasn't read \(count) times") {
            await computer.listModules.count == count && model.sandboxReadInProgress == nil
        }
    }

    private func spoken(in view: UIView) -> [String] {
        if view.accessibilityElementsHidden { return [] }
        if let text = view.accessibilityLabel ?? (view as? UILabel)?.text { return [text] }
        let children = view.accessibilityElements?.compactMap { $0 as? UIView } ?? view.subviews
        return children.flatMap { spoken(in: $0) }
    }
}
