import Darwin
import Foundation
import Testing
@testable import EnrollmentCLI
@testable import UploaderEnrollment

/// The `token` command from its descriptor to the pipe, with an invented
/// enrollment and either a counting stand-in or a local fake vault.
struct TokenCommandTests {
    /// A pipe whose descriptors are closed at the end of `body`.
    private func withPipe<T>(_ body: (_ reader: Int32, _ writer: Int32) async throws -> T) async throws -> T {
        var ends: [Int32] = [-1, -1]
        try #require(pipe(&ends) == 0)
        let result: Result<T, any Error>
        do { result = .success(try await body(ends[0], ends[1])) } catch { result = .failure(error) }
        close(ends[0])
        close(ends[1])
        return try result.get()
    }

    /// Everything already in the pipe, without waiting for more.
    private func contents(_ reader: Int32) -> String {
        _ = fcntl(reader, F_SETFL, O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = read(reader, &buffer, buffer.count)
        return String(decoding: buffer[..<max(count, 0)], as: UTF8.self)
    }

    private func approved(_ folder: LockFolder, _ source: any AppleTokenSource, store: StoredState? = nil,
                          pipeTimeout: Duration = .seconds(5)) -> CommandRunner {
        runner(store: store ?? StoredState(storedState(approvedState)), lock: folder.lock(waitUpTo: .seconds(5)),
               source: source, pipeTimeout: pipeTimeout)
    }

    @Test func theTokenGoesOnlyIntoThePipe() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        let store = StoredState(storedState(approvedState))
        let vault = try FakeVault { _ in .response(["result": (try? servedResult()) ?? [:]]) }
        defer { vault.stop() }
        try await withPipe { reader, writer in
            let outcome = await approved(folder, DirectVault(connectionFile: vault.connectionFile), store: store)
                .run(arguments: ["token", "\(writer)"])
            #expect(outcome == CommandOutcome(succeeded: true))
            #expect(contents(reader) == syntheticToken)
            #expect(fcntl(writer, F_GETFL) & O_NONBLOCK == 0)
        }
        #expect(store.writes == 0)
        #expect(vault.connections == 1 && vault.requests.count == 1)
        let request = try #require(vault.requests.first)
        #expect(request.module == "claustrum" && request.method == "credential.get_scoped")
        #expect((request.params as NSDictionary).isEqual(to: VaultWire.tokenRead(enrollmentToken)))
    }

    @Test func everyRecordedRefusalLeavesThePipeEmpty() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        let cases = try #require(try sample("scoped-refusals")["cases"] as? [String: [String: Any]])
        for (name, refusal) in cases {
            let body = try JSONSerialization.data(withJSONObject: try #require(refusal["body"]))
            let isError = refusal["frame"] as? String == "Error"
            let vault = try FakeVault { _ in
                let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
                return isError ? .error(object) : .response(object)
            }
            defer { vault.stop() }
            try await withPipe { reader, writer in
                let outcome = await approved(folder, DirectVault(connectionFile: vault.connectionFile))
                    .run(arguments: ["token", "\(writer)"])
                #expect(outcome == statusLine(isError ? "vault_unavailable" : "vault_refused"), "\(name)")
                #expect(contents(reader).isEmpty)
            }
            #expect(vault.requests.count == 1)
        }
    }

    @Test func aVaultThatNeverAnswersEndsTheCommand() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        let vault = try FakeVault { _ in .silence }
        defer { vault.stop() }
        let source = DirectVault(connectionFile: vault.connectionFile, timeout: .milliseconds(300))
        try await withPipe { reader, writer in
            let outcome = await approved(folder, source).run(arguments: ["token", "\(writer)"])
            #expect(outcome == statusLine("vault_unavailable"))
            #expect(contents(reader).isEmpty)
        }
        #expect(vault.requests.count == 1)
    }

    @Test func aMissingServiceEndsTheCommand() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        try await withPipe { _, writer in
            let outcome = await approved(folder, DirectVault(connectionFile: folder.path + "/none"))
                .run(arguments: ["token", "\(writer)"])
            #expect(outcome == statusLine("vault_unavailable"))
        }
    }

    @Test func onlyThePipeOfTheCallerIsAccepted() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        let source = CountingSource()
        let command = approved(folder, source)
        let file = open(folder.path + "/file", O_CREAT | O_RDWR, 0o600)
        let named = folder.path + "/named"
        try #require(mkfifo(named, 0o600) == 0)
        let namedReader = open(named, O_RDONLY | O_NONBLOCK)
        let namedWriter = open(named, O_WRONLY | O_NONBLOCK)
        let device = open("/dev/null", O_WRONLY)
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        let opened = [file, namedReader, namedWriter, device, pair[0], pair[1]]
        defer { opened.forEach { close($0) } }
        try #require(opened.allSatisfy { $0 >= 3 })
        try await withPipe { reader, _ in
            // No process has a descriptor this high, so it is always closed.
            for descriptor in [0, 1, 2, Int32.max, file, namedWriter, device, pair[0], reader] {
                let outcome = await command.run(arguments: ["token", "\(descriptor)"])
                #expect(outcome == statusLine("invalid_pipe"))
            }
        }
        #expect(source.asked == 0)
    }

    /// 0, 1 and 2 are refused even when they are pipes. This needs a process of
    /// its own, whose standard descriptors can be replaced.
    @Test func standardDescriptorsAreRefusedEvenAsPipes() async {
        await #expect(processExitsWith: .success) {
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0, TokenPipe(descriptor: ends[1]) != nil else { exit(EXIT_FAILURE) }
            for descriptor: Int32 in 0...2 {
                guard dup2(ends[1], descriptor) == descriptor, TokenPipe(descriptor: descriptor) == nil else {
                    exit(EXIT_FAILURE)
                }
            }
            exit(EXIT_SUCCESS)
        }
    }

    @Test func aReaderThatClosesEarlyIsAFailureNotACrash() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        var ends: [Int32] = [-1, -1]
        try #require(pipe(&ends) == 0)
        close(ends[0])
        defer { close(ends[1]) }
        let outcome = await approved(folder, CountingSource()).run(arguments: ["token", "\(ends[1])"])
        #expect(outcome == statusLine("pipe_closed"))
    }

    @Test func aReaderThatNeverReadsEndsTheCommand() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        try await withPipe { _, writer in
            _ = fcntl(writer, F_SETFL, O_NONBLOCK)
            let filler = [UInt8](repeating: 0, count: 512)
            while write(writer, filler, filler.count) > 0 {}
            _ = fcntl(writer, F_SETFL, 0)
            let outcome = await approved(folder, CountingSource(), pipeTimeout: .milliseconds(200))
                .run(arguments: ["token", "\(writer)"])
            #expect(outcome == statusLine("pipe_closed"))
        }
    }

    @Test func withoutAnApprovalTheVaultIsNotAsked() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        var cases = CommandTests.states.filter { $0.1 != "approved" }.map { (StoredState(storedState($0.0)), $0.1) }
        cases.append((StoredState(nil, failure: .missingEntitlement), "keychain_entitlement_missing"))
        cases.append((StoredState(nil, failure: .locked), "keychain_locked"))
        cases.append((StoredState(nil, failure: .unavailable), "failed"))
        cases.append((StoredState(Data("not a state".utf8)), "failed"))
        #expect(cases.count == 9)
        for (store, word) in cases {
            let source = CountingSource()
            try await withPipe { reader, writer in
                let outcome = await approved(folder, source, store: store).run(arguments: ["token", "\(writer)"])
                #expect(outcome == statusLine(word))
                #expect(contents(reader).isEmpty)
            }
            #expect(source.asked == 0 && store.writes == 0)
        }
    }

    @Test func theLockIsFreeWhileTheVaultIsAsked() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        let source = CountingSource { _ in
            // Throws if the command still holds the lock.
            try folder.lock().acquire().release()
            return Array(syntheticToken.utf8)
        }
        try await withPipe { reader, writer in
            let outcome = await approved(folder, source).run(arguments: ["token", "\(writer)"])
            #expect(outcome.succeeded)
            #expect(contents(reader) == syntheticToken)
        }
    }

    @Test func parallelUploadsDoNotFailEachOther() async throws {
        let folder = try LockFolder()
        defer { folder.remove() }
        let vault = try FakeVault { _ in
            Thread.sleep(forTimeInterval: 0.1)
            return .response(["result": (try? servedResult()) ?? [:]])
        }
        defer { vault.stop() }
        // Hold the lock at the start, so every command meets it taken once.
        let held = try folder.lock().acquire()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { held.release() }
        let command = approved(folder, DirectVault(connectionFile: vault.connectionFile))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try await withPipe { reader, writer in
                        let outcome = await command.run(arguments: ["token", "\(writer)"])
                        #expect(outcome == CommandOutcome(succeeded: true))
                        #expect(contents(reader) == syntheticToken)
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(vault.requests.count == 8)
    }
}
