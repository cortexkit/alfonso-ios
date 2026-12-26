import Foundation
import Testing
@testable import Alfonso

/// When a dial installs a new session, the client remembers the computer's
/// machine ID from its hello before handing the session to its caller, and a
/// hello without an ID leaves what was remembered. Both rules live in the
/// client actor's private dial path, which a unit test can't reach without a
/// live computer, so the source is checked instead.
struct MachineIDRecordingTests {
    /// Inside the install branch, in this order: recording which dial produced
    /// the session for the connection log (`liveDialID`, optional, awaits
    /// nothing); remembering the machine ID (required); remembering whether the
    /// computer serves share sessions (`rememberShareSupport`, optional, reads
    /// the same hello); announcing the new session (`sessionInstalled`,
    /// optional); then returning. So the ID is always remembered before any
    /// caller gets the session.
    private static let installRemembers =
        #"let states = await fed\.states\(\)\s*if installedSessions == dial\.sessionsAtStart, install\(fed, generation: generation, states: states\) \{\s*(?:liveDialID = dial\.id\s*)?await rememberMachineID\(of: fed\)\s*(?:await rememberShareSupport\(of: fed\)\s*)?(?:if (?:!alreadyInstalled|client === fed, generation == dialGeneration) \{ sessionInstalled\.yield\(\) \}\s*)?return fed\s*\}"#

    private static func remembersOnInstall(_ source: String) -> Bool {
        source.range(of: installRemembers, options: .regularExpression) != nil
    }

    /// The matcher accepts the install that remembers the ID first, and
    /// refuses one that remembers nothing or remembers after returning.
    @Test func theMatcherTellsTheRecordingFromItsAbsence() {
        #expect(Self.remembersOnInstall("""
            let states = await fed.states()
            if installedSessions == dial.sessionsAtStart, install(fed, generation: generation, states: states) {
                await rememberMachineID(of: fed)
                return fed
            }
            """))
        #expect(Self.remembersOnInstall("""
            let states = await fed.states()
            if installedSessions == dial.sessionsAtStart, install(fed, generation: generation, states: states) {
                await rememberMachineID(of: fed)
                if !alreadyInstalled { sessionInstalled.yield() }
                return fed
            }
            """), "the matcher refused an install that announces the session after remembering")
        #expect(!Self.remembersOnInstall("""
            let states = await fed.states()
            if installedSessions == dial.sessionsAtStart, install(fed, generation: generation, states: states) { return fed }
            """),
                "the matcher accepted an install that remembers nothing")
        #expect(!Self.remembersOnInstall("""
            let states = await fed.states()
            if installedSessions == dial.sessionsAtStart, install(fed, generation: generation, states: states) {
                return fed
                await rememberMachineID(of: fed)
            }
            """), "the matcher accepted remembering after the return")
    }

    @Test func theDialRemembersTheMachineIDWhenItInstallsASession() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Alfonso/Fed/FedManagementClient.swift"),
            encoding: .utf8)
        #expect(Self.remembersOnInstall(source),
                "the dial no longer remembers the machine ID when it installs a session")
        #expect(source.contains("guard let machineID = await fed.peerMachineID else { return }"),
                "a hello without an ID would overwrite the one remembered")
    }
}
