import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What another computer says that it allows, and this vault can't check: a group of its own, never a permission here.
@MainActor @Suite(.serialized)
struct SecretReportedGrantsTests {
    private typealias Rows = OneComputerRows
    private typealias Object = [String: Any]
    private static let samples = ServedSampleFolder(name: "shown-grants-v1", manifest: "28ae4c52e8114d1f1a9c5b185d3b36a1daedbcd1e1fceaca78bc98b1a999c9e0")

    private static func inventory(_ path: [String]) throws -> SecretInventory {
        try SecretReply.inventory(from: ServedSampleFolder.bytes(samples.object("routes", path + ["result"])))
    }

    @Test func theRecordedListKeepsReportsApartFromThisVaultsOwnPermissions() throws {
        try Self.samples.checkManifest()
        for (path, isEnding) in [(["phone", "list", "phone"], false), (["phone", "list", "desktop"], false), (["phone", "removing"], true)] {
            let inventory = try Self.inventory(path)
            #expect(inventory.secrets.map(\.name) == ["deploy-key"], "\(path)")
            #expect(inventory.secrets.allSatisfy { $0.fleetGrants.isEmpty && $0.grants.isEmpty && $0.flowGrants.isEmpty }, "\(path)")
            #expect(inventory.fleet?.otherComputers.isEmpty == true, "\(path)")
            let reported = try #require(inventory.fleet?.reported)
            #expect(reported.map(\.secretName) == ["deploy-key", "deploy-key", "studio-login"], "\(path)")
            #expect(reported.map(\.isSignIn) == [false, false, true], "\(path)")
            #expect(reported.allSatisfy { $0.canRevoke != isEnding && $0.grant.isBeingRemoved == isEnding }, "\(path)")
            #expect(reported[1].grant.flowSummary?.methods == ["GET"], "\(path)")
        }
    }

    /// The vault keeps what was pressed until the other computer has reported the revoke as applied, also over a restart.
    @Test func theRecordedRevokesStayUntilTheOtherComputerHasThem() throws {
        for (page, isWaiting) in [("offline_page", true), ("restarted_page", true), ("confirmed_page", false)] {
            let reported = try #require(Self.inventory(["phone_checked_revoke", page]).fleet?.reported)
            #expect(reported.isEmpty != isWaiting, "\(page)")
            #expect(reported.allSatisfy { $0.grant.isBeingRemoved && !$0.canRevoke }, "\(page)")
        }
        let incomplete = try SecretReply.inventory(from: ServedSampleFolder.bytes(
            Self.samples.object("routes", ["incomplete_kept_revocations", "reply", "result"])))
        #expect(incomplete.fleet?.hasUnknownRevokes == true)
    }

    /// Each revoke names the computer, the permission and its record, as the vault recorded it, and never the plain id.
    @Test func aRevokeIsTheRecordedRequest() throws {
        let phone = try Self.samples.object("routes", ["phone"])
        let revokes = try #require(phone["revokes"] as? [Object])
        let list = try ServedSampleFolder.bytes(Self.samples.object("routes", ["phone", "removing", "result"]))
        let reported = try #require(try SecretReply.inventory(from: list).fleet?.reported)
        let sent = Set(reported.map { OneComputerRequest($0.reference.revokeRequest) })
        #expect(sent == Set(try revokes.map { OneComputerRequest(try #require($0["request"] as? Object)) }) && sent.count == 3)
        for revoke in revokes {
            let reply = try #require((revoke["reply"] as? Object)?["result"])
            #expect(try SecretReply.revokeOutcome(from: ServedSampleFolder.bytes(reply)))
        }
        let stale = try ServedSampleFolder.bytes(Self.samples.object("routes", ["phone", "stale_target", "reply", "result"]))
        #expect(try SecretReply.revokeOutcome(from: stale) == false)
    }

    /// One that can't be read doesn't take the others or the vault's own secrets with it.
    @Test func aReportThatCannotBeReadIsLeftOut() throws {
        var list = try Self.samples.object("routes", ["phone", "list", "phone", "result"])
        var rows = try #require(list["shown_grants"] as? [Object])
        rows[0]["computer"] = "Studio"
        rows[1]["can_revoke"] = nil
        list["shown_grants"] = rows + ["later"]
        let inventory = try SecretReply.inventory(from: ServedSampleFolder.bytes(list))
        #expect(inventory.secrets.count == 1)
        #expect(inventory.fleet?.reported.map(\.canRevoke) == [false, true])
        #expect(inventory.fleet?.unreadReports == 2)
    }

    /// The vault lost its list of revokes that wait for the other computer. What it reports stays as it is.
    @Test func revokesThatTheVaultCannotListAreSaid() throws {
        var list = try Self.samples.object("routes", ["phone", "list", "phone", "result"])
        #expect(try SecretReply.inventory(from: ServedSampleFolder.bytes(list)).fleet?.hasUnknownRevokes == false)
        list["shown_grants_incomplete"] = true
        let inventory = try SecretReply.inventory(from: ServedSampleFolder.bytes(list))
        #expect(inventory.fleet?.hasUnknownRevokes == true)
        #expect(inventory.fleet?.reported.count == 3 && inventory.fleet?.unreadReports == 0)
    }

    // MARK: The page

    /// Laptop reports the recorded permissions; the page shows Studio's vault, which has a key of the same name.
    private func rig(reports change: ([Object]) -> [Object] = { $0 }) async throws -> OneComputerRig {
        let rig = OneComputerRig()
        try await rig.studio.setRows([Rows.secret("deploy-key", incarnation: "studio-1", items: [("item", 1)])])
        await rig.studio.setReports(try Rows.data(change(Self.reports())))
        await rig.open()
        return rig
    }

    /// The page finds a paired computer's name by the member id that its key gives.
    private static let laptop = ComputerFingerprint.vaultMember(computerID: String(repeating: "b", count: 64)) ?? ""

    private static func reports(_ path: [String] = ["phone", "list", "phone"], from member: String = laptop) throws -> [Object] {
        let rows = try #require(samples.object("routes", path + ["result"])["shown_grants"] as? [Object])
        return rows.map { row in row.merging(["computer": member]) { $1 } }
    }

    private static func page(_ rig: OneComputerRig) -> SecretsScreen {
        SecretsScreen(model: rig.page, directory: PretendDirectory.make(), sceneState: .foregroundInactive, observesScene: false)
    }

    @Test func theGroupNamesTheComputerAndStaysApartFromTheKeyOfTheSameName() async throws {
        let rig = try await rig()
        let texts = DrawnPage.texts(Self.page(rig))
        let heading = try #require(texts.firstIndex(of: "Reported by Laptop"))
        #expect(texts.contains("Laptop says that it allowed these. Studio can't check them, because it doesn't know the device they were approved on."))
        #expect(texts.firstIndex { $0.hasPrefix("No Fonso on Studio may use it yet.") }.map { $0 < heading } == true)
        #expect(texts[heading...].contains("Cedar") && texts[heading...].contains("Until revoked"))
        #expect(texts[heading...].contains("Version 2 · GET only") && texts[heading...].contains("studio-login"))
        #expect(!texts.contains { $0.contains("Not used") || $0.contains("Allowed on") })
        #expect(DrawnPage.titles(Self.page(rig)).filter { $0 == "Revoke" }.count == 3)
    }

    @Test func aComputerThatIsntPairedHereIsCalledSo() async throws {
        let rig = try await rig { rows in rows.map { $0.merging(["computer": SecretHomesMember.id("9")]) { $1 } } }
        let texts = DrawnPage.texts(Self.page(rig))
        #expect(texts.contains("Reported by a computer that isn't paired here"))
        #expect(texts.contains { $0.hasPrefix("That computer says that it allowed these. Studio can't check them") })
    }

    /// Laptop's own list already shows its permission, on the card of the secret that it keeps alone.
    @Test func whatTheComputerShowsItselfIsNotShownTwice() async throws {
        let rig = OneComputerRig()
        let reports = try Self.reports(from: SecretHomesMember.id("2"))
        let login = try #require(reports.last?["grant"] as? Object)
        try await rig.studio.setRows([])
        await rig.studio.setReports(try Rows.data(reports))
        try await rig.laptop.setRows([Rows.secret("studio-login", incarnation: "laptop-1", only: true, ["fleet_grants": [login]])])
        await rig.open()
        #expect(rig.page.reports.flatMap(\.secrets).map(\.name) == ["deploy-key"])
    }

    /// The vault only starts it. The row says so and stays without Revoke, and when the list leaves it out, the page says nothing.
    @Test func aRevokeThatStartedDoesNotSayThatItIsDone() async throws {
        let rig = try await rig()
        let page = Self.page(rig)
        let report = try #require(rig.page.reports.first?.secrets.first?.grants.first)
        await rig.studio.answer(Data(#"{"outcome":"revoked"}"#.utf8))
        await rig.page.revoke(report, on: rig.page.session)
        #expect(await rig.studio.calls(.secretRevokeGrant) == [OneComputerRequest(report.reference.revokeRequest)])
        #expect(await rig.laptop.changes.isEmpty)
        let ending = "Revoking… Access may still work on Laptop."
        #expect(DrawnPage.texts(page).contains(ending) && DrawnPage.titles(page).filter { $0 == "Revoke" }.count == 2)
        #expect(rig.page.notice == nil)

        await rig.page.revoke(report, on: rig.page.session)
        #expect(await rig.studio.calls(.secretRevokeGrant).count == 1, "a revoke under way went out again")

        await rig.studio.setReports(try Rows.data(Self.reports(["phone", "removing"])))
        await rig.page.reload()
        #expect(rig.page.reports.flatMap(\.secrets).flatMap(\.grants).count == 3)
        #expect(DrawnPage.texts(page).contains(ending) && !DrawnPage.titles(page).contains("Revoke"))

        await rig.studio.setReports(try Rows.data([]))
        await rig.page.reload()
        #expect(!DrawnPage.texts(page).contains { $0.contains("Laptop") || $0.contains("Revok") } && rig.page.notice == nil)
    }

    @Test func aRevokeSaysThatItDidNotStartOnlyWhenTheVaultHasProvedIt() async throws {
        let gone = #"{"outcome":"not_found"}"#, unsure = "It isn't known whether this was revoked. Pull down to check."
        for (reply, stays, says) in [(gone, true, "Not revoked."), (gone, false, nil),
                                     (#"{"error":{"class":"transient","code":"pairing_unavailable"}}"#, true,
                                      "The computer couldn't check this phone's pairing just now. Try again."),
                                     // Any other answer proves nothing, because the vault may have written the request down already.
                                     (#"{"error":{"class":"permanent","code":"pairing_unavailable"}}"#, true, unsure),
                                     (#"{"error":{"code":"pairing_unavailable"}}"#, true, unsure),
                                     (#"{"error":{"class":"transient","code":"pairing_unavailable","detail":{"causes":[{"code":"later","started":"unknown"}]}}}"#, true, unsure),
                                     (#"{"error":{"class":"transient","code":"store_error"}}"#, true, unsure),
                                     (#"{"error":{"class":"transient","code":"something_new"}}"#, true, unsure),
                                     ("{}", true, unsure)] {
            let rig = try await rig()
            let report = try #require(rig.page.reports.first?.secrets.first?.grants.first)
            await rig.studio.answer(Data(reply.utf8))
            if !stays { await rig.studio.setReports(try Rows.data([])) }
            await rig.page.revoke(report, on: rig.page.session)
            #expect(rig.page.notice?.text == says, "\(reply)")
            #expect(DrawnPage.titles(Self.page(rig)).filter { $0 == "Revoke" }.count == (stays ? 3 : 0), "\(reply)")
        }
    }

    /// The vault has said that it started nothing. A list that proves nothing about the permission must not make it look over.
    @Test func aRevokeThatDidNotStartIsSaidAlsoWhenTheListKnowsNothing() async throws {
        for isBehind in [true, false] {
            let rig = try await rig()
            let report = try #require(rig.page.reports.first?.secrets.first?.grants.first)
            await rig.studio.answer(Data(#"{"outcome":"not_found"}"#.utf8))
            if isBehind { await rig.studio.setCatchUp(false) } else { await rig.studio.setReports(Data(#"["later"]"#.utf8)) }
            await rig.page.revoke(report, on: rig.page.session)
            #expect(rig.page.reports.isEmpty)
            #expect(rig.page.notice?.text == "Not revoked.", "behind: \(isBehind)")
            #expect(DrawnPage.texts(Self.page(rig)).contains("Some permissions that other computers report can't be shown here.") != isBehind)
        }
    }

    @Test func aStartedRevokeIsStillEndingAfterAListThatKnewNothing() async throws {
        let rig = try await rig()
        let report = try #require(rig.page.reports.first?.secrets.first?.grants.first)
        await rig.studio.answer(Data(#"{"outcome":"revoked"}"#.utf8))
        await rig.studio.setCatchUp(false)
        await rig.page.revoke(report, on: rig.page.session)
        #expect(rig.page.reports.isEmpty)
        await rig.studio.setCatchUp(true)
        await rig.page.reload()
        #expect(rig.page.revokedReports == [report.id] && rig.page.reports.count == 1)
    }

    /// Two computers that this phone isn't paired with have no names. The start of their ids tells them apart, above their permissions
    /// and in the question.
    @Test func computersOfOneNameAreToldApart() async throws {
        let first = "fed-computer:" + String(repeating: "a", count: 32), second = "fed-computer:aaaab" + String(repeating: "c", count: 27)
        let rig = try await rig { rows in
            rows.prefix(2).enumerated().map { index, row in row.merging(["computer": index == 0 ? first : second]) { $1 } }
        }
        let reports = rig.page.reports
        #expect(reports.map(\.heading) == ["aaaaa", "aaaab"].map { "Reported by a computer that isn't paired here · " + $0 })
        let grant = try #require(reports.last?.secrets.first?.grants.first)
        let asked = SecretReport.question(grant, by: reports.last, here: "Studio", hasOwnSecret: false) { _ in nil }
        #expect(asked.message.hasSuffix("\n\nReported by a computer that isn't paired here · aaaab"))
    }

    @Test func theQuestionNamesTheComputerTheHolderAndTheKeyThatStays() async throws {
        let rig = try await rig()
        func question(_ secret: Int, _ grant: Int, own: Bool) throws -> PaperConfirmationContent.Prompt {
            let report = try #require(rig.page.reports.first?.secrets[secret].grants[grant])
            return SecretReport.question(report, by: rig.page.reports.first, here: "Studio", hasOwnSecret: own) { PretendDirectory.make().entry(agentID: $0) }
        }
        let first = try question(0, 0, own: true)
        let asks = "This asks Laptop, and every other computer with this permission, to end the access of"
        #expect(first.title == "Revoke access to deploy-key?" && first.confirmTitle == "Revoke")
        #expect(first.message == "\(asks) Cedar. deploy-key on Studio isn't affected.")
        #expect(try question(0, 1, own: true).message == "\(asks) deploy. deploy-key on Studio isn't affected.")
        #expect(try question(1, 0, own: false).message == "\(asks) Cedar.")
    }

    // MARK: In a window

    /// From the button over the question to the request, in light, dark and at the largest text. With `MOCK_RENDER_DIR` set, each
    /// state is saved as a picture under `reported/`.
    @Test func theGroupAndItsQuestionInEveryLook() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        for (name, style, category) in [("light", UIUserInterfaceStyle.light, UIContentSizeCategory.large), ("dark", .dark, .large),
                                        ("largest", .light, .accessibilityExtraExtraExtraLarge)] {
            // The recorded sign-in ends years from now.
            let rig = try await rig { rows in
                rows.map { row in
                    var row = row, grant = row["grant"] as? Object ?? [:]
                    if grant["expires_at_ms"] != nil { grant["expires_at_ms"] = Int64(Date().timeIntervalSince1970 * 1_000) + 44 * 60_000 }
                    row["grant"] = grant
                    return row
                }
            }
            window.overrideUserInterfaceStyle = style
            window.traitOverrides.preferredContentSizeCategory = category
            let screen = Self.page(rig)
            window.rootViewController = SecretsScreen.navigation(screen)
            window.makeKeyAndVisible()
            func revokes() -> [UIControl] { controls(in: screen.view).filter { $0.accessibilityLabel == "Revoke" } }
            try await readTestProgress { revokes().count == 3 }
            screen.scroll.contentOffset.y = max(0, screen.scroll.contentSize.height - screen.scroll.bounds.height)
            window.layoutIfNeeded()
            for button in revokes() {
                let frame = button.convert(button.bounds, to: window)
                #expect(frame.minX >= 0 && frame.maxX <= window.bounds.width, "\(name)")
            }
            try save(window, "page-\(name)")

            try #require(revokes().first).sendActions(for: .touchUpInside)
            try await readTestProgress { screen.presentedViewController != nil }
            let sheet = try #require(screen.presentedViewController)
            try #require(await ChatScreenSupport.eventually(seconds: 10) { !sheet.isBeingPresented && sheet.transitionCoordinator == nil })
            try save(window, "question-\(name)")
            await rig.studio.answer(Data(#"{"outcome":"revoked"}"#.utf8))
            try #require(controls(in: sheet.view).first { $0.accessibilityLabel == "Revoke" }).sendActions(for: .touchUpInside)
            try await readTestProgress { rig.page.revokedReports.count == 1 && rig.page.revoking.isEmpty }
            try #require(await ChatScreenSupport.eventually(seconds: 10) { screen.presentedViewController == nil && revokes().count == 2 })
            screen.scroll.contentOffset.y = max(0, screen.scroll.contentSize.height - screen.scroll.bounds.height)
            try save(window, "revoking-\(name)")
        }
    }

    private func controls(in view: UIView) -> [UIControl] {
        ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap(controls)
    }

    private func save(_ window: UIWindow, _ name: String) throws {
        guard let folder = try TestRenders.folder("reported") else { return }
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: folder.appendingPathComponent("\(name).png"))
    }
}

/// The recorded holder, by the name the phone has for it.
@MainActor
private enum PretendDirectory {
    static func make() -> AgentCreatureDirectory {
        let directory = AgentCreatureDirectory()
        directory.update([.init(agentID: "build-agent", name: "Cedar", harness: "opencode", session: "ses_cedar", creature: nil)])
        return directory
    }
}
