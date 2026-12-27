import Foundation
import Testing
@testable import Alfonso

/// Passwords for `sudo` of the person's other computers on the Secrets page.
@MainActor
struct SecretProgramsElsewhereTests {
    private typealias Rows = OneComputerRows

    @Test(arguments: ["before_the_switch_to_fleet_permissions", "fleet_permissions"])
    func theVaultsRecordedListNamesTheComputer(_ name: String) throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/secret-list-other-computers-v1-pretag/samples.json")
        let samples = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let reply = try #require((samples["replies"] as? [String: Any])?[name])
        let inventory = try SecretReply.inventory(from: JSONSerialization.data(withJSONObject: reply))
        #expect(inventory.secrets.map(\.name) == ["sudo"])
        #expect(inventory.programsElsewhere == [.init(
            memberID: "fed-computer:" + String(repeating: "a", count: 32), name: "sudo", scope: .root)])
    }

    /// One that can't be read is left out, and a program from a newer vault still shows its name.
    @Test func anEntryThatCannotBeReadDoesNotHideTheOthers() {
        let member = SecretHomesMember.id("2")
        #expect(SecretProgramElsewhere.list([
            ["computer": "Laptop", "secrets": [["name": "sudo"]]],
            ["computer": member, "secrets": [["kind": "local_program"], ["name": "doas", "program": "doas"]]],
        ]) == [.init(memberID: member, name: "doas", scope: nil)])
        #expect(SecretProgramElsewhere.list(nil).isEmpty)
    }

    /// Studio's vault knows of Laptop's password. While Laptop doesn't answer, its card has no buttons. Then it's Laptop's own card,
    /// and Delete goes to Laptop.
    @Test func aPasswordStandsUnderItsComputerAndIsDeletedOnlyThere() async throws {
        let rig = OneComputerRig()
        let sudo: [String: Any] = ["name": "sudo", "kind": "local_program", "program": "sudo", "use": "sudo_password",
                                   "targets": [["user": "root"]]]
        let own: [String: Any] = ["state": "active", "grants": [], "flow_grants": [], "fleet_grants": [], "sync": Rows.sync([("item", 1)])]
        try await rig.studio.setRows([sudo.merging(own) { $1 }.merging(["incarnation": "studio-1"]) { $1 }])
        try await rig.laptop.setRows([sudo.merging(own) { $1 }.merging(["incarnation": "laptop-1"]) { $1 }])
        try await rig.studio.setPrograms([["computer": SecretHomesMember.id("2"), "secrets": [sudo]],
                                          ["computer": SecretHomesMember.id("9"), "secrets": [sudo]]])
        await rig.laptop.setSilent(true)
        await rig.open()
        let screen = rig.screen()
        let texts = DrawnPage.texts(screen)
        #expect(texts.contains("Only on other computers") && texts.contains("Only on Laptop"))
        #expect(texts.contains("Only on a computer that isn't paired here"))
        #expect(texts.contains { $0.contains("For sudo as root") })
        #expect(DrawnPage.titles(screen).filter { $0 == "Delete sudo" }.count == 1, "only Studio's own password can be deleted")
        #expect(!DrawnPage.titles(screen).contains { $0.hasPrefix("Keep") || $0.hasPrefix("Share") })

        // The page takes the list of whoever answers first, so Laptop waits for Studio.
        let gate = SecretTestGate()
        await rig.laptop.holdHome(on: gate)
        await rig.laptop.setSilent(false)
        let asked = await rig.studio.calls(.secretHome).count
        let reload = Task { await rig.page.reload() }
        try await readTestProgress { await rig.studio.calls(.secretHome).count > asked }
        await WatchTestSupport.settle()
        await gate.release()
        await reload.value
        await rig.model.readAll()
        #expect(rig.model.cards.map(\.entry.name) == ["sudo"] && rig.model.cards.map(\.place.name) == ["Laptop"])
        #expect(rig.model.programsWithoutCard.map(\.memberID) == [SecretHomesMember.id("9")])
        #expect(DrawnPage.titles(screen).filter { $0 == "Delete sudo" }.count == 2)
    }
}
