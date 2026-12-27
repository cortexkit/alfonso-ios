import Foundation
import Testing
import UIKit
@testable import Alfonso

/// A module that is off: Approvals serves the permissions it read last and
/// accepts their removal now. Replayed from its own recorded answers.
@MainActor @Suite(.serialized)
struct PermissionsLastReadTests {
    private static let now = Date(timeIntervalSince1970: 1_120)
    private static let readAt = Date(timeIntervalSince1970: 1_060)
    private static let off = "Service Connections can't be reached right now."
    /// "at 18:05", or "on 21 Dec at 18:05" for another day.
    private static func moment(now: Date) -> String {
        let time = PermissionsPresentation.clock(readAt)
        return PermissionsPresentation.otherDay(readAt, now: now).map { "on \($0) at \(time)" } ?? "at \(time)"
    }
    private static var note: String {
        "\(off) These are its permissions as read \(moment(now: now))."
            + " What you revoke now takes effect when it's back."
    }

    private func step(_ name: String, in file: String) throws -> [String: Any] {
        let folder = ConfigConsentSamples.fixtures.appendingPathComponent("permissions-last-read-v1")
        return try #require(ConfigConsentSamples.json(folder, file + ".json")[name] as? [String: Any])
    }

    private func reply(_ name: String, in file: String, _ method: FedOperation = .permissionsListAll) throws -> SecretFakeVault.Reply {
        .body(try ServedFleetPermissionSamples.served(step(name, in: file)["reply"], method: method))
    }

    private func page(_ client: SecretFakeVault, cache: PermissionsCache? = nil) -> PermissionsFleetViewModel {
        PermissionsFleetViewModel(computers: [.init(id: "home", name: "Studio", client: client)],
                                  resolveAgentNames: { _ in ["agent-river": "Ada", "agent-dune": "Bram"] },
                                  cache: cache, now: { Self.now })
    }

    private func rows(_ page: PermissionsFleetViewModel) -> [LocatedPermissionGrant] { page.sections.flatMap(\.grants) }

    private func row(_ id: String, on page: PermissionsFleetViewModel) throws -> LocatedPermissionGrant {
        try #require(rows(page).first { $0.grant.id == id })
    }

    @Test func theRowsStayWithTheirAgeAndRevoke() async throws {
        let client = SecretFakeVault(computerID: "home")
        await client.script(.permissionsListAll, try reply("stopped", in: "stopped-phone"))
        let page = page(client)
        await page.reload()
        #expect(await client.calls(.permissionsListAll).first?.clientFeatures?.contains("last-read-permissions") == true)
        #expect(page.lastReadNotes == [TroubleNote(Self.note)] && page.unreadableModules.isEmpty)
        #expect(Set(rows(page).map(\.grant.id)) == ["mail-allow", "mail-deny", "mail-pending", "mail-shared"])
        let old = PermissionsPresentation.notChecked(Self.readAt, now: Self.now)
        for row in rows(page) {
            let shown = page.rowPresentation(row, now: Self.now)
            #expect(shown.stale == old)
            #expect(shown.canRevoke == (row.grant.id != "mail-pending") && shown.revokePending == (row.grant.id == "mail-pending"))
        }
        #expect(page.lastReadNotes(for: [try row("mail-allow", on: page)]) == [TroubleNote(Self.note)])
        #expect(page.lastReadNotes(for: []).isEmpty)
    }

    @Test func otherAnswersKeepTodaysPage() async throws {
        for (step, file, line, note) in [
            ("stopped", "empty", nil, "\(Self.off) It had no permissions when it was read \(Self.moment(now: Self.now))."),
            ("stopped", "never-read", "Couldn't check Service Connections: not reachable", nil),
            ("stopped", "non-durable", "Couldn't check Service Connections: not reachable", nil),
            ("stopped_without_feature", "stopped-phone", "Couldn't check Service Connections: not reachable", nil),
        ] as [(String, String, String?, String?)] {
            let client = SecretFakeVault(computerID: "home")
            await client.script(.permissionsListAll, try reply(step, in: file))
            let page = page(client)
            await page.reload()
            #expect(rows(page).isEmpty, "\(file)")
            #expect(page.unreadableModules.map(\.text) == [line].compactMap { $0 } && page.lastReadNotes.map(\.text) == [note].compactMap { $0 }, "\(file)")
        }
    }

    /// The removal waits for the module. Its row leaves the remembered list only
    /// when the module confirmed the removal, which can be before it lists itself.
    @Test func aRemovalWaitsUntilTheModuleConfirmsIt() async throws {
        let client = SecretFakeVault(computerID: "home")
        let stopped = try reply("stopped", in: "stopped-phone")
        let waiting = try reply("while_pending", in: "revoke-allow-phone")
        await client.script(.permissionsListAll, stopped, stopped, waiting,
                            try reply("confirmed_before_read", in: "revoke-allow-phone"),
                            try reply("back_online", in: "revoke-allow-phone"))
        await client.script(.permissionsRevoke, try reply("revoke", in: "revoke-allow-phone", .permissionsRevoke))
        let page = page(client)
        await page.reload()
        await page.revoke(try row("mail-allow", on: page))
        let sent = await client.calls(.permissionsRevoke)
        #expect(sent.map(\.params) == [["module": "plexus", "id": "mail-allow"]])
        #expect(await client.calls(.permissionsListAll).allSatisfy { $0.clientFeatures?.contains("last-read-permissions") == true })
        let pending = try row("mail-allow", on: page)
        #expect(pending.grant.revokePending && !page.canRevoke(pending))

        await page.reload()
        #expect(!rows(page).contains { $0.grant.id == "mail-allow" })
        #expect(page.revokeNotices.isEmpty && !page.lastReadNotes.isEmpty)
        await page.reload()
        #expect(page.revokeNotices.isEmpty && page.lastReadNotes.isEmpty)
        #expect(!rows(page).contains { $0.grant.id == "mail-allow" })
        #expect(await client.calls(.permissionsRevoke).count == 1)
    }

    /// The same page kept on disk says that the rows are old when it opens again,
    /// and never saves a rule's address.
    @Test func theSavedListKeepsItsAgeButNoRules() async throws {
        let data = try JSONSerialization.data(withJSONObject: #require(step("stopped", in: "stopped-phone")["reply"]))
        guard case let .inventory(_, modules, _) = try PermissionsReplyParser.listReply(from: data) else {
            Issue.record("Expected a list"); return
        }
        let plain = PermissionGrant(id: "calendar", module: "calendar", agentID: "agent-river", holderKind: "agent",
            holderAgentID: "agent-river", holderScopeRef: nil, holderFlowID: nil, subjectLabel: "Read calendar events", scope: "read",
            scopeLabel: "", group: nil, grantedAtMs: 1, expiresAtMs: nil, cardRef: nil, methods: nil)
        let all = modules + [.init(module: "calendar", state: .lastRead(grants: [plain], unreadableRows: 0, atMs: 1_060_000))]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = PermissionsCache(directory: folder)
        await cache.write(.init(version: "v", modules: all, checkedAt: Self.now, agentNames: [:]), computerID: "home")
        let kept = try #require(await cache.read(computerID: "home"))
        #expect(kept.modules.map(\.lastReadAt) == [Self.readAt, Self.readAt])
        #expect(kept.modules.map { $0.grants.map(\.id) } == [[], ["calendar"]])
        #expect(kept.modules.map(\.unreadableRows) == [4, 0])
    }

    @Test func anotherDayIsNamed() throws {
        let later = Self.readAt.addingTimeInterval(3 * 86_400)
        for (hadNone, words) in [(false, "These are its permissions as read"), (true, "It had no permissions when it was read")] {
            #expect(PermissionsPresentation.lastRead(Self.readAt, hadNone: hadNone, now: Self.now).hasPrefix("\(words) at "))
            let old = PermissionsPresentation.lastRead(Self.readAt, hadNone: hadNone, now: later)
            #expect(old.hasPrefix("\(words) on 1 Jan at ") || old.hasPrefix("\(words) on Jan 1 at "))
            #expect(old == "\(words) \(Self.moment(now: later)).")
        }
        #expect(PermissionsPresentation.notChecked(Self.readAt, now: later) != PermissionsPresentation.notChecked(Self.readAt, now: Self.now))
    }

    @Test func thePagesSayItAboveTheRows() async throws {
        let client = SecretFakeVault(computerID: "home")
        await client.script(.permissionsListAll, try reply("stopped", in: "stopped-phone"))
        let page = page(client)
        await page.reload()
        for (name, route) in [("page", PermissionsRoute.holders), ("fonso", .holder(.agent("agent-river")))] {
            try await ModuleNameRender.checkScreen("last-read-\(name)", label: { $0 == Self.note }) {
                PermissionsScreen(model: page, route: route, sceneState: .foregroundInactive, clock: MenuPageClock(now: { Self.now },
                    sleep: { _ in try await Task.sleep(for: .seconds(60)) }))
            }
        }
    }
}
