import Darwin
import Foundation
import Testing
@testable import EnrollmentCLI
@testable import UploaderEnrollment

struct CommandTests {
    @Test func acceptsExactlyTheDocumentedCommands() {
        #expect(Command(arguments: ["status"]) == .status)
        #expect(Command(arguments: ["propose"]) == .enroll(.propose))
        #expect(Command(arguments: ["collect"]) == .enroll(.collect))
        #expect(Command(arguments: ["token", "3"]) == .token(descriptor: 3))
        #expect(Command(arguments: ["rehearse"]) == .rehearse)
    }

    @Test(arguments: [
        [], [""], ["Status"], ["status "], ["--status"], ["status", "status"], ["status", ""], ["propose", "now"],
        ["collect", "3"], ["rehearse", "3"], ["token"], ["token", ""], ["token", "3", "4"], ["token", "+3"],
        ["token", "03"], ["token", " 3"], ["token", "-1"], ["token", "3.0"], ["token", "0x3"], ["token", "three"],
        ["token", "2147483648"], ["token", "/dev/fd/3"], ["token", "--connection-file=/x"], ["reset"], ["help"], ["--help"],
    ])
    func refusesAnythingElseBeforeTouchingState(arguments: [String]) async {
        let store = StoredState(nil, failure: .missingEntitlement)
        let source = CountingSource()
        let outcome = await runner(store: store, lock: RefusingLock(), source: source).run(arguments: arguments)
        #expect(outcome == statusLine("invalid_arguments"))
        #expect(source.asked == 0)
    }

    private struct RefusingLock: EnrollmentLock {
        func acquire() throws -> any EnrollmentLockHandle { throw EnrollmentStoreError.unavailable }
    }

    static let states: [(EnrollmentState?, String, String?)] = [
        (nil, "missing", nil),
        (.prepared(secret: String(repeating: "a4", count: 32)), "prepared", nil),
        (.pending(secret: String(repeating: "a4", count: 32), requestID: publicRequestID), "pending", publicRequestID),
        (.collecting(requestID: publicRequestID), "recovery_required", publicRequestID),
        (.denied(requestID: publicRequestID), "denied", publicRequestID),
        (approvedState, "approved", publicRequestID),
    ]

    @Test(arguments: states.indices)
    func statusNamesTheStoredStateAndNothingSecret(index: Int) async throws {
        let (state, word, id) = Self.states[index]
        let folder = try LockFolder()
        defer { folder.remove() }
        let store = StoredState(storedState(state))
        let source = CountingSource()
        let outcome = await runner(store: store, lock: folder.lock(), source: source).run(arguments: ["status"])
        let line = id.map { #"{"status":"\#(word)","requestId":"\#($0)"}"# } ?? #"{"status":"\#(word)"}"#
        #expect(outcome == CommandOutcome(lines: [line], succeeded: true))
        #expect(store.writes == 0 && source.asked == 0)
    }

    @Test func statusFailsWhenTheStateCannotBeRead() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        let stores = [(StoredState(nil, failure: .missingEntitlement), "keychain_entitlement_missing"),
                      (StoredState(nil, failure: .locked), "keychain_locked"),
                      (StoredState(nil, failure: .unavailable), "failed"), (StoredState(Data("{}".utf8)), "failed")]
        for (store, word) in stores {
            let outcome = await runner(store: store, lock: folder.lock(), source: CountingSource()).run(arguments: ["status"])
            #expect(outcome == statusLine(word))
        }
        let held = try folder.lock().acquire()
        defer { held.release() }
        let busy = await runner(store: StoredState(nil), lock: folder.lock(), source: CountingSource()).run(arguments: ["status"])
        #expect(busy == statusLine("failed"))
    }

    @Test func rehearsalRunsInMemory() async {
        let id = String(repeating: "ac", count: 32)
        let outcome = await runner(store: StoredState(nil, failure: .unavailable), lock: RefusingLock(),
                                   source: CountingSource()).run(arguments: ["rehearse"])
        #expect(outcome == CommandOutcome(lines: ["proposed", "pending", "approved"].map {
            #"Simulation: {"status":"\#($0)","requestId":"\#(id)"}"#
        }, succeeded: true))
    }

    /// Runs in a process of its own, because it changes the environment and
    /// the working directory.
    @Test func connectionFileIgnoresTheEnvironment() async {
        await #expect(processExitsWith: .success) {
            for name in ["HOME", "SUBC_CONNECTION_FILE", "CFFIXED_USER_HOME", "XDG_RUNTIME_DIR", "XDG_DATA_HOME"] {
                setenv(name, "/private/tmp/elsewhere", 1)
            }
            chdir("/")
            let home = String(cString: getpwuid(geteuid()).pointee.pw_dir)
            guard try InstalledService.connectionFile() == home + "/.local/share/cortexkit/run/subc-connection.json",
                  !home.contains("elsewhere") else { exit(EXIT_FAILURE) }
            exit(EXIT_SUCCESS)
        }
    }
}
