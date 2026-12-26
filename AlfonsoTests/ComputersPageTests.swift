import Foundation
import Testing
@testable import Alfonso

/// The Computers page: each paired computer's status from the home screen's
/// polls, the line its card shows, and its Permissions page reaching that
/// computer.
@MainActor
struct ComputersPageTests {
    private static let keyA = String(repeating: "a", count: 64)
    private static let keyB = String(repeating: "b", count: 64)

    /// Before the first poll every computer is being checked. After one, each
    /// answers or not, with how many agents it runs. One with no name is "Your
    /// computer", and one with no key yet is keyed by its place in the list
    /// ("computer-1"), the same key the bell's list files that computer's
    /// problems under (`ComputerProblem.key`).
    @Test func eachComputerSaysWhetherItAnswers() {
        let computers: [(key: String?, name: String)] = [(key: Self.keyA, name: " Studio "), (key: nil, name: "")]
        let seen = Date(timeIntervalSince1970: 1_000)
        let before = ComputerStatus.statuses(
            computers: computers, polled: false, unreachable: [], lastAnswered: [:], holders: [:])
        #expect(before.map(\.state) == [.checking, .checking])
        let after = ComputerStatus.statuses(
            computers: computers, polled: true, unreachable: [1], lastAnswered: [1: seen],
            holders: ["ada": 0, "kim": 0, "lea": 1])
        #expect(after.map(\.state) == [.answering, .notAnswering(lastAnswered: seen)])
        #expect(after.map(\.key) == [Self.keyA, "computer-1"])
        #expect(after.map(\.title) == ["Studio", "The computer"])
        #expect(after.map(\.agentCount) == [2, 1])
    }

    /// A card's line says whether its computer answers, in the words an
    /// agent's page uses, how many agents it runs once a poll has said, and
    /// when its alerts are off.
    @Test func aCardsLineSaysWhatIsKnown() {
        let now = Date(timeIntervalSince1970: 100_000)
        func line(_ state: ComputerStatus.State, agents: Int, alertsOff: Bool = false) -> String {
            ComputerStatus(key: Self.keyA, name: "Studio", state: state, agentCount: agents)
                .line(alertsOff: alertsOff, now: now)
        }
        #expect(line(.checking, agents: 0) == "Checking…")
        #expect(line(.answering, agents: 1) == "Connected · 1 Fonso")
        #expect(line(.notAnswering(lastAnswered: nil), agents: 2) == "Not answering · 2 Fonsos")
        #expect(line(.notAnswering(lastAnswered: now.addingTimeInterval(-300)), agents: 3, alertsOff: true)
            == "Not answering · last seen 5m ago · 3 Fonsos · Alerts off")
    }

    @Test func permissionsHaveOneTitleAcrossComputers() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Alfonso/Permissions/PermissionsScreen.swift"), encoding: .utf8)
        #expect(source.contains("setBar(\"Permissions\")"))
        #expect(!source.contains("permissionsTitle"))
    }

    /// A computer can be removed only while another stays paired, since with
    /// none the app falls back to sample data, and only if it is saved.
    @Test func onlyAComputerWithAnotherBesideItCanBeRemoved() {
        let studio = PairedComputer(peerPublicKeyHex: Self.keyA, name: "Studio")
        let vm = PairedComputer(peerPublicKeyHex: Self.keyB, name: "Test VM")
        #expect(ComputerScreen.canRemove(computerKey: Self.keyA, saved: [studio, vm]))
        #expect(!ComputerScreen.canRemove(computerKey: Self.keyA, saved: [studio]), "the last computer could be removed")
        #expect(!ComputerScreen.canRemove(computerKey: "computer-0", saved: [studio, vm]),
                "a computer that isn't saved could be removed")
    }

    /// A computer's pages reach the client of the computer they were opened
    /// for. A key no paired computer has, such as one made up for a client
    /// with no key, reaches the fallback.
    @Test func aComputersPagesReachItsClient() {
        let home = NamedClient(name: "home")
        let studio = NamedClient(name: "studio")
        let fallback = NamedClient(name: "fallback")
        let computers: [(id: String, client: any ManagementClient)] = [(Self.keyA, home), (Self.keyB, studio)]
        func reached(_ key: String) -> String {
            let client = ComputerRoute.client(forComputerKey: key, among: computers, fallback: fallback)
            return (client as? NamedClient)?.name ?? "?"
        }
        #expect(reached(Self.keyB) == "studio")
        #expect(reached(Self.keyA) == "home")
        #expect(reached("computer-0") == "fallback")
    }

    /// The single home menu entry reads the fleet. Computer pages must not
    /// retain a second entry or a route that could open a partial inventory.
    @Test func homeMenuOpensAllPermissionsAndComputerRoutesDoNot() throws {
        func wired(menu: String, computer: String, routes: String, root: String) -> Bool {
            menu.components(separatedBy: "Entry(title: \"Permissions\"").count == 2
                && !computer.contains("SettingsCardRow(title: \"Permissions\"")
                && !routes.contains("case permissions(computerKey:")
                && !root.contains("case let .permissions(computerKey):")
                && root.contains("open(.permissions(.holders))")
                && root.contains("computers: permissionComputers,")
                && root.contains("environment.computerClients.map")
                && root.contains("fleet: permissionsFleet")
        }
        let menu = "Entry(title: \"Permissions\""
        let root = "open(.permissions(.holders)) computers: permissionComputers, environment.computerClients.map fleet: permissionsFleet"
        #expect(wired(menu: menu, computer: "", routes: "", root: root))
        #expect(!wired(menu: "", computer: "", routes: "", root: root))
        #expect(!wired(menu: menu + menu, computer: "", routes: "", root: root))
        #expect(!wired(menu: menu, computer: "", routes: "case permissions(computerKey:", root: root))
        #expect(!wired(menu: menu, computer: "SettingsCardRow(title: \"Permissions\"", routes: "", root: root))
        #expect(!wired(menu: menu, computer: "", routes: "", root: "case let .permissions(computerKey):"))
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: directory.appendingPathComponent(path), encoding: .utf8)
        }
        #expect(try wired(menu: source("Alfonso/Home/HomeDrawers.swift"),
                          computer: source("Alfonso/Computers/ComputerScreen.swift"),
                          routes: source("Alfonso/Navigation/Routes.swift"), root: source("Alfonso/Navigation/RootRouter.swift")))
    }
}

/// A client that only says which computer it stands for.
private actor NamedClient: ManagementClient {
    nonisolated let name: String

    init(name: String) { self.name = name }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "\(method) isn't served here")
    }
}
