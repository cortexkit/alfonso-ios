import CryptoKit
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

private enum PermissionHolderSamples {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    static func reply(folder: String, file: String) throws -> [String: Any] {
        let data = try Data(contentsOf: fixtures.appendingPathComponent(folder).appendingPathComponent(file))
        let vector = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(vector["reply"] as? [String: Any])
    }

    static func cingulate() throws -> [String: Any] {
        try reply(folder: "permissions-v1", file: "list-all-holder-labels.json")
    }

    /// Cingulate relays provider rows unchanged inside the list_all module envelope.
    static func federatedDenial(grants: [[String: Any]]? = nil) throws -> [String: Any] {
        let provider = try reply(folder: "permissions-v1", file: "provider-list-federated-deny.json")
        let rows = try grants ?? #require(provider["grants"] as? [[String: Any]])
        return ["version": "federated-denial-sample", "modules": [
            ["module": "plexus", "status": "ok", "grants": rows],
        ]]
    }

    static func federatedRows() throws -> [[String: Any]] {
        let provider = try reply(folder: "permissions-v1", file: "provider-list-federated-deny.json")
        return try #require(provider["grants"] as? [[String: Any]])
    }

    /// The vault's own `permissions.list` reply for its unfiltered list,
    /// copied byte for byte from claustrum's tagged sample (see the folder's
    /// README for the tag).
    static func vaultGrants() throws -> [[String: Any]] {
        let url = fixtures.appendingPathComponent("permissions-credential-grants-vectors-v1")
            .appendingPathComponent("permissions-credential-grants-v1.json")
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "a19eab58680abbf53945d3bceaeb2403f8c5517b1ca1bffcce05e687eb92b3e8")
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cases = try #require(root["cases"] as? [[String: Any]])
        let listed = try #require(cases.first { $0["case"] as? String == "unfiltered_list" })
        let result = try #require((listed["reply"] as? [String: Any])?["result"] as? [String: Any])
        return try #require(result["grants"] as? [[String: Any]])
    }

    /// The vault's rows as cingulate's `list_all` would aggregate them.
    static func vault() throws -> [String: Any] {
        ["version": "vault-sample", "modules": [
            ["module": "claustrum", "status": "ok", "grants": try vaultGrants()],
        ]]
    }

    static func plexusGrants() throws -> [[String: Any]] {
        let provider = try reply(folder: "PlexusModuleSearch", file: "plexus-module-search-list.json")
        return try #require(provider["grants"] as? [[String: Any]])
    }

    // The provider sample is the inner reply; list_all adds the provider status and version.
    static func plexus() throws -> [String: Any] {
        ["version": "plexus-sample", "modules": [
            ["module": "plexus", "status": "ok", "grants": try plexusGrants()],
        ]]
    }

    static func envelope(_ result: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["result": result])
    }

    static func client(_ result: [String: Any]) throws -> PermissionHolderClient {
        PermissionHolderClient(try envelope(result))
    }
}

/// Replays the transport envelope through the same key normalization as a live connection.
private actor PermissionHolderClient: ManagementClient {
    struct Revoke: Equatable, Sendable {
        let module: String?
        let id: String?
    }

    private let list: Data
    private(set) var revokes: [Revoke] = []

    init(_ list: Data) {
        self.list = list
    }

    func isOperationAvailable(_ method: String) async -> Bool { true }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let body: Data
        if method == FedOperation.permissionsRevoke.rawValue {
            revokes.append(Revoke(module: params["module"] as? String, id: params["id"] as? String))
            body = try PermissionHolderSamples.envelope(["outcome": "revoked"])
        } else {
            #expect(method == FedOperation.permissionsListAll.rawValue)
            #expect(params["agent_id"] == nil)
            body = list
        }
        return try FedManagementClient.decodeReply(body: body, method: method)
    }
}

@MainActor
@Suite(.serialized)
struct PermissionsHolderTests {
    private func fleet(_ first: PermissionHolderClient, _ second: PermissionHolderClient? = nil) -> PermissionsFleetViewModel {
        var computers = [PermissionsComputer(id: "studio", name: "Studio", client: first)]
        if let second { computers.append(PermissionsComputer(id: "travel", name: "Travel", client: second)) }
        return PermissionsFleetViewModel(computers: computers, resolveAgentNames: { _ in
            ["agent-all": "All bot", "agent-speak": "Speak bot"]
        })
    }

    @Test func cingulateLabelsAndBareIDsBecomeNamedHolderGroups() async throws {
        let client = try PermissionHolderSamples.client(PermissionHolderSamples.cingulate())
        let decoded = try await client.permissionsListAll()
        guard case let .inventory(_, modules, _) = decoded else {
            Issue.record("Expected the producer inventory")
            return
        }
        #expect(modules.flatMap(\.grants).count == 3)
        for reading in modules {
            guard case let .listed(_, unreadable) = reading.state else {
                Issue.record("Expected readable producer rows")
                return
            }
            #expect(unreadable == 0)
        }
        let model = fleet(client)
        await model.reload()
        #expect(model.sections.map(\.holder) == [.modules, .enrolled])
        #expect(model.sections.map(\.title) == ["Modules", "Programs"])
        let moduleGroups = try #require(model.sections.first).programGroups
        #expect(moduleGroups.map(\.title) == ["Unnamed", "Web Indexer"])
        #expect(moduleGroups.map(\.id) == ["unnamed", "indexer"])
        let enrolled = try #require(model.sections.last?.programGroups.first)
        #expect(enrolled.id == "kitchen-tablet")
        #expect(enrolled.title == "Kitchen tablet")
        let labeledModule = try #require(moduleGroups.last?.grants.first)
        #expect(labeledModule.grant.programHolderTitle == "Web Indexer")
        #expect(model.holderPhrase(for: labeledModule) == "Web Indexer")
        for section in model.sections {
            for row in section.grants {
                #expect(row.grant.agentID == nil)
                #expect(row.grant.holderAgentID == nil)
                #expect(row.grant.subjectLabel == "Search API")
                #expect(row.grant.scopeLabel == "the search API key")
                #expect(row.computerName == "Studio")
                #expect(model.holderPhrase(for: row) == row.grant.programHolderTitle)
                #expect(model.leftoverLine(for: row) == nil)
            }
        }
    }

    @Test func plexusProviderRowsKeepAgentsAndGroupSearchGrantsUnderTheBareModuleID() async throws {
        let client = try PermissionHolderSamples.client(PermissionHolderSamples.plexus())
        let model = fleet(client)
        await model.reload()
        #expect(model.sections.map(\.holder) == [.agent("agent-all"), .agent("agent-speak"), .modules])
        #expect(model.sections.map(\.title) == ["All bot", "Speak bot", "Modules"])
        #expect(model.sections.flatMap(\.grants).count == 6)
        let group = try #require(model.sections.last?.programGroups.first)
        #expect(group.id == "broca")
        #expect(group.title == "Model Runner")
        #expect(group.grants.map(\.grant.subjectLabel) == ["Code search", "Web search"])
        #expect(group.grants.map(\.grant.scopeLabel) == ["Can search public code on GitHub.", "Can search the web."])
        for row in group.grants {
            #expect(row.grant.holderModuleID == "broca")
            #expect(row.grant.holderLabel == nil)
            #expect(row.grant.programHolderTitle == "Model Runner")
            #expect(model.holderPhrase(for: row) == "Model Runner")
        }
    }

    /// The vault's credential grants: modules under their display names, an approved
    /// program under the name the person approved, a single credential's long
    /// id kept whole as the subject, and agent and flow rows where they were.
    @Test func vaultCredentialGrantsJoinTheModuleAndProgramSections() async throws {
        let client = try PermissionHolderSamples.client(PermissionHolderSamples.vault())
        let model = fleet(client)
        await model.reload()
        let holders = model.sections.map(\.holder)
        #expect(holders.contains(.agent("agent-A")))
        #expect(holders.contains(.flows))
        #expect(!holders.contains(.other))
        let modules = try #require(model.sections.first { $0.holder == .modules })
        #expect(modules.programGroups.map(\.title) == ["Exact reader", "Model Runner", "Remote Builds"])
        let programs = try #require(model.sections.first { $0.holder == .enrolled })
        #expect(programs.programGroups.map(\.title) == ["Claude sign-in for Pi", "claustrum-auth-pi"])
        #expect(programs.programGroups.map(\.id) == ["approved-plugin", "claustrum-auth-pi"])
        let single = try #require(modules.programGroups.first { $0.id == "exact-reader" }?.grants.first)
        #expect(single.grant.subjectLabel.hasPrefix("apikey:provider-account-for-phone-permission-layout-a-single-long-"))
        #expect(single.grant.subjectLabel.hasSuffix("-without-hiding-the-revoke-action"))
        for row in modules.grants + programs.grants {
            #expect(row.grant.module == "claustrum")
            #expect(model.canRevoke(row))
            #expect(!model.holderPhrase(for: row).isEmpty)
        }
    }

    @Test func everyProgramRevokeUsesTheRowsComputerAndProviderNotItsHolder() async throws {
        let first = try PermissionHolderSamples.client(PermissionHolderSamples.cingulate())
        let second = try PermissionHolderSamples.client(PermissionHolderSamples.plexus())
        let model = fleet(first, second)
        await model.reload()
        let rows = model.sections.filter { $0.holder == .modules || $0.holder == .enrolled }.flatMap(\.grants)
        #expect(rows.count == 5)
        for row in rows {
            #expect(model.canRevoke(row))
            let details = model.rowPresentation(row, now: Date(timeIntervalSince1970: 1060)).details.joined(separator: " · ")
            #expect(details.contains(row.computerName))
            let phrase: String
            switch row.grant.id {
            case "module-named": phrase = "Web Indexer"
            case "module-unnamed": phrase = "Unnamed"
            case "enrolled": phrase = "Kitchen tablet"
            default: phrase = "Model Runner"
            }
            #expect(model.holderPhrase(for: row) == phrase)
            #expect("\(model.holderPhrase(for: row)) will have to ask again." == "\(phrase) will have to ask again.")
            #expect(!details.contains("reserved:"))
            #expect(!details.contains("enrolled:"))
            await model.revoke(row)
        }
        #expect(await first.revokes == [
            .init(module: "claustrum", id: "module-named"),
            .init(module: "claustrum", id: "module-unnamed"),
            .init(module: "claustrum", id: "enrolled"),
        ])
        #expect(await second.revokes == [
            .init(module: "plexus", id: "plx_757c37f46ebb97924a8cd9b4"),
            .init(module: "plexus", id: "plx_9ad04e1970940be248d38e27"),
        ])
    }

    @Test func unknownHolderStillUsesOtherHoldersAndEnrolledFallsBackToItsBareName() async throws {
        var reply = try PermissionHolderSamples.cingulate()
        var modules = try #require(reply["modules"] as? [[String: Any]])
        var grants = try #require(modules[0]["grants"] as? [[String: Any]])
        var unknown = grants[0]
        unknown["id"] = "future-holder"
        unknown["holder"] = ["kind": "future-kind", "label": "Do not guess", "name": "future-program"]
        grants.append(unknown)
        grants[1]["holder"] = ["kind": "enrolled", "name": "kitchen-tablet"]
        modules[0]["grants"] = grants
        reply["modules"] = modules
        let client = try PermissionHolderSamples.client(reply)
        let model = fleet(client)
        await model.reload()
        #expect(model.sections.map(\.title) == ["Modules", "Programs", "Other holders"])
        let enrolled = try #require(model.sections.first { $0.holder == .enrolled }?.programGroups.first)
        #expect(enrolled.title == "kitchen-tablet")
        #expect(enrolled.grants.first?.grant.programHolderTitle == "kitchen-tablet")
        #expect(model.holderPhrase(for: try #require(enrolled.grants.first)) == "kitchen-tablet")
        let other = try #require(model.sections.last)
        #expect(other.holder == .other)
        #expect(other.grants.map(\.grant.id) == ["future-holder"])
        #expect(other.programGroups.isEmpty)
        #expect(model.holderPhrase(for: try #require(other.grants.first)) == "Its holder")
    }

    @Test func holderIdentityDoesNotMergeProgramsWithTheSameLabel() async throws {
        var reply = try PermissionHolderSamples.cingulate()
        var modules = try #require(reply["modules"] as? [[String: Any]])
        var grants = try #require(modules[0]["grants"] as? [[String: Any]])
        grants[2]["holder"] = ["kind": "module", "module_id": "another", "label": "Web Indexer"]
        modules[0]["grants"] = grants
        reply["modules"] = modules
        let model = fleet(try PermissionHolderSamples.client(reply))
        await model.reload()
        #expect(model.sections.first?.programGroups.map(\.id) == ["another", "indexer"])
        #expect(model.sections.first?.programGroups.map(\.title) == ["Web Indexer", "Web Indexer"])
    }

    @Test func publishedProducerSampleDigestsMatch() throws {
        for (folder, file, expected) in [
            ("permissions-v1", "list-all-holder-labels.json", "d046ea5cca0684441ab2a0f7f38a1e059cab0c757c0f4ee6d047172380ef0c8f"),
            ("permissions-v1", "list-all-holder-labels.jcs", "eb5aec267f8c2f55ca78fbfa1fd740eb6ecf86a130ef81596c1bb82803a8e4fd"),
            ("PlexusModuleSearch", "plexus-module-search-list.json", "2c96612af739e24df31d190f752007f86ea7d6f677466af1bcef943ac85ee355"),
            ("PlexusModuleSearch", "plexus-module-search-list.jcs", "886a20ed62033564dfc5b0b3a0c161b9b59bc3e241829c824218959a2291a31b"),
        ] {
            let bytes = try Data(contentsOf: PermissionHolderSamples.fixtures.appendingPathComponent(folder).appendingPathComponent(file))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == expected)
        }
    }
}

@MainActor
extension PermissionsHolderTests {
    @Test func federatedDenySampleReplaysThroughTheReaderAndPage() async throws {
        let client = try PermissionHolderSamples.client(PermissionHolderSamples.federatedDenial())
        let decoded = try await client.permissionsListAll()
        guard case let .inventory(_, modules, _) = decoded,
              case let .listed(grants, unreadableRows) = try #require(modules.first).state else {
            Issue.record("Expected the provider's two readable rows")
            return
        }
        #expect(grants.count == 2)
        #expect(unreadableRows == 0)
        #expect(grants.first { $0.id == "grt_09" }?.effect == "deny")

        let model = fleet(client)
        await model.reload()
        #expect(model.sections.map(\.holder) == [.other])
        #expect(model.sections.map(\.title) == ["Other holders"])
        let rows = try #require(model.sections.first).grants
        let allowed = try #require(rows.first { $0.grant.id == "invented-federated-all" })
        let denied = try #require(rows.first { $0.grant.id == "grt_09" })
        #expect(allowed.grant.effect == nil)
        #expect(allowed.grant.grantsAccess)
        #expect(allowed.grant.effectStatusLine == nil)
        #expect(allowed.grant.scopeLabel == "read your mail")
        #expect(!denied.grant.grantsAccess)
        #expect(denied.grant.effectStatusLine == "Not allowed")
        #expect(denied.grant.scopeLabel == "never read your mail")
        #expect(allowed.grant.holderLabel == "Juniper · everything on it")
        #expect(denied.grant.holderLabel == "Juniper · Sage")
        #expect(rows.allSatisfy { $0.grant.owningAgentID == nil })
        let now = Date(timeIntervalSince1970: 1060)
        #expect(model.rowPresentation(allowed, now: now).details == ["Juniper · everything on it", "read your mail"])
        #expect(model.rowPresentation(denied, now: now).details == ["Not allowed", "Juniper · Sage", "never read your mail"])
        #expect(model.revokeConfirmationMessage(for: denied)
            == "This removes the refusal on Studio. Juniper · Sage can then do again what you allowed before, unless another refusal covers it.")
        #expect(model.revokeConfirmationMessage(for: allowed)
            == "This revokes it on Studio. Juniper · everything on it will have to ask again.")
        for row in [allowed, denied] {
            #expect(model.canRevoke(row))
            await model.revoke(row)
        }
        let revokes = await client.revokes
        #expect(revokes == [
            .init(module: "plexus", id: "invented-federated-all"),
            .init(module: "plexus", id: "grt_09"),
        ])
    }

    @Test func unknownEffectsStayVisibleQuietAndRevocable() async throws {
        var rows = try PermissionHolderSamples.federatedRows()
        rows[1]["effect"] = "future-effect"
        rows[1]["methods"] = ["GET"]
        let client = try PermissionHolderSamples.client(PermissionHolderSamples.federatedDenial(grants: rows))
        let model = fleet(client)
        await model.reload()
        let row = try #require(model.sections.flatMap(\.grants).first { $0.grant.id == "grt_09" })
        #expect(model.sections.flatMap(\.grants).count == 2)
        #expect(model.unreadableModules.isEmpty)
        #expect(row.grant.effect == "future-effect")
        #expect(row.grant.effectStatusLine == "This app can't tell what this allows")
        #expect(!row.grant.grantsAccess)
        #expect(row.grant.scopeLabel == "never read your mail")
        let details = model.rowPresentation(row, now: Date(timeIntervalSince1970: 1060)).details
        #expect(details == ["This app can't tell what this allows", "Juniper · Sage", "never read your mail"])
        #expect(model.canRevoke(row))
        await model.revoke(row)
        #expect(await client.revokes == [.init(module: "plexus", id: "grt_09")])
    }

    @Test func nonGrantEffectsNeverHaveBroadAccessWarnings() async throws {
        var rows = try PermissionHolderSamples.federatedRows()
        var unknown = rows[1]
        unknown["id"] = "unknown-effect"
        unknown["effect"] = "future-effect"
        rows.append(unknown)
        for index in rows.indices { rows[index]["group"] = "danger" }
        let model = fleet(try PermissionHolderSamples.client(PermissionHolderSamples.federatedDenial(grants: rows)))
        await model.reload()
        let displayed = model.sections.flatMap(\.grants)
        #expect(displayed.count == 3)
        #expect(displayed.filter { $0.grant.grantsAccess }.map(\.grant.id) == ["invented-federated-all"])
        #expect(displayed.filter { $0.grant.isBroad }.map(\.grant.id) == ["invented-federated-all"])
        #expect(displayed.first?.grant.id == "invented-federated-all")
    }

    @Test func existingSamplesWithoutEffectStillGrantAccess() async throws {
        for sample in [try PermissionHolderSamples.cingulate(), try PermissionHolderSamples.plexus(),
                       try PermissionHolderSamples.vault()] {
            let model = fleet(try PermissionHolderSamples.client(sample))
            await model.reload()
            let grants = model.sections.flatMap(\.grants).map(\.grant)
            #expect(!grants.isEmpty)
            #expect(grants.allSatisfy { $0.effect == nil && $0.grantsAccess && $0.effectStatusLine == nil })
        }
    }

    @Test func rendersFederatedGrantAndDenialInLightAndDark() async throws {
        guard let path = ProcessInfo.processInfo.environment["PERMISSIONS_DENY_RENDER_DIR"] else { return }
        let client = try PermissionHolderSamples.client(PermissionHolderSamples.federatedDenial())
        let model = PermissionsFleetViewModel(
            computers: [PermissionsComputer(id: "juniper", name: "Juniper", client: client)],
            resolveAgentNames: { _ in [:] })
        await model.reload()
        #expect(model.sections.flatMap(\.grants).count == 2)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let host = PermissionsScreen(model: model, route: .holder(.other), sceneState: .foregroundInactive)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.frame = window.bounds
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(700))
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            let bytes = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            #expect(bytes.count > 10_000)
            let file = folder.appendingPathComponent("permissions-deny-\(style == .dark ? "dark" : "light").png")
            try bytes.write(to: file, options: .atomic)
            print("permissions denial render: \(file.path)")
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    @Test func longModuleSubjectWrapsInsteadOfTruncating() async throws {
        let client = try PermissionHolderSamples.client(PermissionHolderSamples.cingulate())
        let model = fleet(client)
        await model.reload()
        var grant = try #require(model.sections.first?.grants.first).grant
        func height(_ grant: PermissionGrant, _ category: UIContentSizeCategory = .large) -> CGFloat {
            let row = LocatedPermissionGrant(computerID: "fixture", computerName: "Studio", grant: grant)
            return PermissionsLayout(width: 280, category: category).grant(model.rowPresentation(row, now: .distantPast)).size.height
        }
        let shortHeight = height(grant)
        let longSubject = "Read the shared research calendar, upcoming project milestones, and the team's detailed planning notes for the next quarter"
        var reply = try PermissionHolderSamples.cingulate()
        var modules = try #require(reply["modules"] as? [[String: Any]])
        var grants = try #require(modules[0]["grants"] as? [[String: Any]])
        grants[0]["subject_label"] = longSubject
        modules[0]["grants"] = grants
        reply["modules"] = modules
        let longModel = fleet(try PermissionHolderSamples.client(reply))
        await longModel.reload()
        grant = try #require(longModel.sections.first?.grants.first { $0.grant.id == "module-named" }).grant
        #expect(grant.subjectLabel == longSubject)
        let longHeight = height(grant)
        #expect(longHeight > shortHeight + 30)
        #expect(height(grant, .accessibilityExtraLarge) > longHeight)
    }

    @Test func unlabeledModuleHeadingAndRevokeMessageFitAtBothTextSizes() async throws {
        var reply = try PermissionHolderSamples.cingulate()
        var modules = try #require(reply["modules"] as? [[String: Any]])
        let grants = try #require(modules[0]["grants"] as? [[String: Any]])
        var grant = try #require(grants.first { $0["id"] as? String == "module-unnamed" })
        grant["holder"] = ["kind": "module", "module_id": "magic-context"]
        modules[0]["grants"] = [grant]
        reply["modules"] = modules
        let model = fleet(try PermissionHolderSamples.client(reply))
        await model.reload()
        let row = try #require(model.sections.first?.grants.first)
        try await ModuleNameRender.checkScreen("08-permissions-holder-heading", label: { $0 == "Context and Memory Manager" }) {
            PermissionsScreen(model: model, route: .holder(.modules), sceneState: .foregroundInactive)
        }
        try await ModuleNameRender.checkScreen("09-permissions-holder-revoke", label: {
            $0 == "This revokes it on Studio. Context and Memory Manager will have to ask again."
        }) {
            PermissionsScreen(model: model, route: .holder(.modules), pendingRevoke: row, sceneState: .foregroundInactive)
        }
    }

    @Test func rendersProducerModuleAndEnrolledGrantsInLightAndDark() async throws {
        guard let path = ProcessInfo.processInfo.environment["PERMISSIONS_MODULES_RENDER_DIR"] else { return }
        let renderNowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let first = try PermissionHolderSamples.client(renderCingulate(at: renderNowMs))
        let searchRows = try PermissionHolderSamples.plexusGrants().filter {
            ($0["holder"] as? [String: Any])?["kind"] as? String == "module"
        }.enumerated().map { index, row in
            var rendered = row
            // These sample grants use synthetic epoch dates; only the render gets illustrative timing.
            rendered["granted_at_ms"] = renderNowMs - Int64(index + 2) * 60_000
            if row["expires_at_ms"] != nil { rendered["expires_at_ms"] = renderNowMs + 30 * 60_000 }
            return rendered
        }
        let secondResult: [String: Any] = ["version": "plexus-modules", "modules": [
            ["module": "plexus", "status": "ok", "grants": searchRows],
        ]]
        let model = fleet(first, try PermissionHolderSamples.client(secondResult))
        await model.reload()
        #expect(model.sections.flatMap(\.grants).count == 5)
        let renderNow = Date(timeIntervalSince1970: Double(renderNowMs) / 1000 + 1)
        for row in model.sections.flatMap(\.grants) where row.grant.module == "claustrum" {
            #expect(PermissionsViewModel.timing(for: row.grant, now: renderNow).granted == "granted 1m ago")
        }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (suffix, height, offset) in [("", CGFloat(1800), CGFloat(0)), ("-labels", CGFloat(852), CGFloat(400))] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let host = PermissionsScreen(model: model, route: .holder(suffix.isEmpty ? .enrolled : .modules),
                                             sceneState: .foregroundInactive)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 393, height: height)
                window.overrideUserInterfaceStyle = style
                window.rootViewController = host
                window.makeKeyAndVisible()
                host.view.frame = window.bounds
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(700))
                window.layoutIfNeeded()
                if offset > 0 {
                    let scroll = try #require(renderScrollView(in: host.view))
                    // Show Web Indexer beside the grant whose holder has no display label.
                    let maximum = max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
                    scroll.setContentOffset(CGPoint(x: 0, y: min(offset, maximum)), animated: false)
                    window.layoutIfNeeded()
                }
                let format = UIGraphicsImageRendererFormat()
                format.scale = 2
                let bytes = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                #expect(bytes.count > 10_000)
                let file = folder.appendingPathComponent("permissions-modules\(suffix)-\(style == .dark ? "dark" : "light").png")
                try bytes.write(to: file, options: .atomic)
                print("permissions module render: \(file.path)")
                window.isHidden = true
                window.rootViewController = nil
            }
        }
    }

    private func renderCingulate(at renderNowMs: Int64) throws -> [String: Any] {
        let url = PermissionHolderSamples.fixtures.appendingPathComponent("permissions-v1/list-all-holder-labels.json")
        let vector = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let sampleNowMs = try #require(vector["now_ms"] as? NSNumber).int64Value
        var result = try PermissionHolderSamples.cingulate()
        var modules = try #require(result["modules"] as? [[String: Any]])
        for moduleIndex in modules.indices {
            var grants = try #require(modules[moduleIndex]["grants"] as? [[String: Any]])
            for grantIndex in grants.indices {
                let grantedAtMs = try #require(grants[grantIndex]["granted_at_ms"] as? NSNumber).int64Value
                // Translate the sample's clock to render time while preserving its one-minute grant ages.
                grants[grantIndex]["granted_at_ms"] = renderNowMs - (sampleNowMs - grantedAtMs)
            }
            modules[moduleIndex]["grants"] = grants
        }
        result["modules"] = modules
        return result
    }

    private func renderScrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.renderScrollView(in: $0) }.first
    }

    @Test func broadProgramGrantsKeepTheirAccessWarning() async throws {
        let ordinary = fleet(try PermissionHolderSamples.client(PermissionHolderSamples.cingulate()))
        await ordinary.reload()
        var reply = try PermissionHolderSamples.cingulate()
        var modules = try #require(reply["modules"] as? [[String: Any]])
        var grants = try #require(modules[0]["grants"] as? [[String: Any]])
        for index in grants.indices { grants[index]["group"] = "danger" }
        modules[0]["grants"] = grants
        reply["modules"] = modules
        let broad = fleet(try PermissionHolderSamples.client(reply))
        await broad.reload()
        for id in ["module-named", "enrolled"] {
            let normal = try #require(ordinary.sections.flatMap(\.grants).first { $0.grant.id == id }).grant
            let danger = try #require(broad.sections.flatMap(\.grants).first { $0.grant.id == id }).grant
            #expect(danger.isBroad)
            func height(_ grant: PermissionGrant) -> CGFloat {
                let row = LocatedPermissionGrant(computerID: "fixture", computerName: "Studio", grant: grant)
                return PermissionsLayout(width: 280, category: .accessibilityExtraExtraExtraLarge)
                    .grant(broad.rowPresentation(row, now: .distantPast)).size.height
            }
            #expect(height(danger) > height(normal) + 15)
        }
    }
}

/// A module the person installed isn't one of CortexKit's own. The label is
/// only what the module says about itself, so its id stands beside it wherever
/// a row is shown.
@MainActor
extension PermissionsHolderTests {
    private func installedRow(_ id: String, module: String?, label: String? = nil, kind: String = "installed_module",
                              effect: String? = nil) -> [String: Any] {
        var holder: [String: Any] = ["kind": kind]
        holder["module_id"] = module
        holder["label"] = label
        var row: [String: Any] = ["id": id, "module": "prefrontal", "holder": holder, "subject_label": "Your chats",
                                  "scope": "chat_module", "scope_label": "Can stop tool calls", "granted_at_ms": 1_000_000]
        row["effect"] = effect
        return row
    }

    private func installed(_ rows: [[String: Any]]) async throws -> (model: PermissionsFleetViewModel, client: PermissionHolderClient) {
        let client = try PermissionHolderSamples.client(["version": "installed", "modules": [
            ["module": "prefrontal", "status": "ok", "grants": rows],
        ]])
        let model = fleet(client)
        await model.reload()
        #expect(model.unreadableModules.isEmpty)
        return (model, client)
    }

    @Test func anInstalledModuleIsNamedByItsIDBesideItsOwnClaim() async throws {
        let rows: [(row: [String: Any], title: String)] = [
            (installedRow("plain", module: "key-guard"), "key-guard, a module you installed"),
            (installedRow("labelled", module: "key-guard", label: "Key Guard"), "Key Guard (key-guard), a module you installed"),
            (installedRow("same", module: "echo", label: "echo"), "echo, a module you installed"),
            (installedRow("blank", module: "blank", label: " "), "blank, a module you installed"),
            // Neither an own module's id nor its name makes it one of ours.
            (installedRow("own-id", module: "broca"), "broca, a module you installed"),
            (installedRow("own-name", module: "other", label: "Model Runner"), "Model Runner (other), a module you installed"),
            // A character that turns the text around could hide the id.
            (installedRow("hidden", module: "turned", label: "Safe\u{202E}"), "Safe\\u{202E} (turned), a module you installed"),
            (installedRow("ours", module: "broca", kind: "module"), "Model Runner"),
        ]
        let model = try await installed(rows.map(\.row)).model
        let section = try #require(model.sections.first)
        #expect(model.sections.map(\.holder) == [.modules])
        for (row, title) in rows {
            let id = try #require(row["id"] as? String)
            let group = try #require(section.programGroups.first { $0.grants.contains { $0.grant.id == id } }, "\(id)")
            #expect(group.title == title)
            #expect(group.grants.map(\.grant.id) == [id], "\(id) shares its heading")
            #expect(model.holderPhrase(for: try #require(group.grants.first)) == title)
        }
    }

    /// A kind this build doesn't know, or an installed module without an id,
    /// names nobody.
    @Test func aHolderWithoutAKnownIdentityStaysUnnamed() async throws {
        let model = try await installed([installedRow("no-id", module: nil, label: "Key Guard"),
                                         installedRow("future", module: "key-guard", label: "Key Guard", kind: "future_module")]).model
        #expect(model.sections.map(\.title) == ["Other holders"])
        for row in model.sections.flatMap(\.grants) {
            #expect(model.holderPhrase(for: row) == "Its holder")
            #expect(model.rowPresentation(row, now: .distantPast, namesHolder: true).details == ["Can stop tool calls"])
        }
    }

    @Test func anInstalledModulesPermissionAndRuleAreRemovedLikeEveryOther() async throws {
        let (model, client) = try await installed([
            installedRow("allow", module: "key-guard"),
            installedRow("deny", module: "key-guard", label: "Key Guard", effect: "deny"),
        ])
        let rows = model.sections.flatMap(\.grants)
        let allow = try #require(rows.first { $0.grant.id == "allow" }), deny = try #require(rows.first { $0.grant.id == "deny" })
        #expect(model.revokeConfirmationMessage(for: allow)
            == "This revokes it on Studio. key-guard, a module you installed, will have to ask again.")
        #expect(model.revokeConfirmationMessage(for: deny)
            == "This removes the refusal on Studio. Key Guard (key-guard), a module you installed, can then do again what you allowed before, unless another refusal covers it.")
        #expect(model.revokeConfirmButtonTitle(for: allow) == "Revoke" && model.revokeConfirmButtonTitle(for: deny) == "Remove")
        // Under its heading a row needs no name of its own.
        #expect(model.rowPresentation(deny, now: .distantPast).details == ["Not allowed", "Can stop tool calls"])
        for row in [allow, deny] {
            #expect(model.canRevoke(row))
            await model.revoke(row)
        }
        #expect(await client.revokes == [.init(module: "prefrontal", id: "allow"), .init(module: "prefrontal", id: "deny")])
    }

    /// Search results stand under "Modules", without the heading that names
    /// the module on the page itself.
    @Test func aSearchResultNamesTheInstalledModule() async throws {
        var ours = installedRow("ours", module: "broca", kind: "module")
        ours["subject_label"] = "Web search"
        let model = try await installed([installedRow("allow", module: "key-guard"), ours]).model
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        let screen = PermissionsScreen(model: model, sceneState: .foregroundInactive)
        window.rootViewController = screen
        window.makeKeyAndVisible()
        func field(in view: UIView) -> UITextField? {
            (view as? UITextField) ?? view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return field(in: screen.view) != nil
        })
        let search = try #require(field(in: screen.view))
        search.text = "key-guard"
        search.sendActions(for: .editingChanged)
        #expect(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            let texts = UIKitComparison.visibleTexts(in: screen.view)
            return texts.contains("key-guard, a module you installed") && texts.contains("Your chats") && !texts.contains("Web search")
        })
    }
}
