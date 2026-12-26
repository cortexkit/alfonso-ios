import Foundation
import UploaderEnrollment

@main
struct EnrollmentCommand {
    static func main() async {
        let outcome = await CommandRunner.live.run(arguments: Array(CommandLine.arguments.dropFirst()))
        for line in outcome.lines { print(line) }
        exit(outcome.succeeded ? EXIT_SUCCESS : EXIT_FAILURE)
    }
}

/// Everything a run may show: status lines and whether it succeeded.
struct CommandOutcome: Equatable {
    var lines: [String] = []
    var succeeded: Bool

    init(lines: [String] = [], succeeded: Bool) {
        self.lines = lines
        self.succeeded = succeeded
    }

    init(_ result: EnrollmentResult, succeeded: Bool) {
        self.init(lines: [result.jsonLine], succeeded: succeeded)
    }

    init(_ failure: CommandFailure) {
        self.init(lines: [#"{"status":"\#(failure.rawValue)"}"#], succeeded: false)
    }
}

/// The failures that are not a state of the enrollment.
enum CommandFailure: String, Error, CaseIterable {
    case invalidArguments = "invalid_arguments"
    /// The given descriptor is not a pipe this program may write to.
    case invalidPipe = "invalid_pipe"
    /// No usable answer: the service is missing or stopped, or it did not
    /// answer in time.
    case vaultUnavailable = "vault_unavailable"
    /// The vault answered, but not with the token that was asked for.
    case vaultRefused = "vault_refused"
    /// The reader closed the pipe or did not empty it.
    case pipeClosed = "pipe_closed"
}

/// The exact arguments the program accepts. Anything else is refused before
/// the lock, the Keychain or the vault is touched.
enum Command: Equatable {
    case status
    case enroll(EnrollmentMode)
    case token(descriptor: Int32)
    case rehearse

    init?(arguments: [String]) {
        if arguments == ["status"] {
            self = .status
        } else if arguments == ["rehearse"] {
            self = .rehearse
        } else if let mode = EnrollmentMode(arguments: arguments) {
            self = .enroll(mode)
        } else if arguments.count == 2, arguments[0] == "token", let descriptor = Int32(arguments[1]),
                  descriptor >= 0, String(descriptor) == arguments[1] {
            self = .token(descriptor: descriptor)
        } else {
            return nil
        }
    }
}

struct CommandRunner {
    var enrollment: UploaderEnrollment
    var reader: EnrollmentReader
    var appleTokens: any AppleTokenSource
    var pipeTimeout: Duration = .seconds(5)

    /// The Keychain item, the lock file and the installed service. Nothing is
    /// opened until a command needs it.
    static var live: CommandRunner {
        CommandRunner(enrollment: .live(transport: InstalledVault()), reader: .live(), appleTokens: InstalledVault())
    }

    func run(arguments: [String]) async -> CommandOutcome {
        switch Command(arguments: arguments) {
        case nil:
            return CommandOutcome(.invalidArguments)
        case .status?:
            let result = reader.status()
            // Any state that could be read is an answer, even a denied one.
            return CommandOutcome(result, succeeded: ![.failed, .keychainEntitlementMissing, .keychainLocked].contains(result.status))
        case .enroll(let mode)?:
            let result = await enrollment.run(mode)
            return CommandOutcome(result, succeeded: result.succeeded)
        case .token(let descriptor)?:
            return await deliverToken(to: descriptor)
        case .rehearse?:
            return await RehearsalRun.outcome()
        }
    }

    private func deliverToken(to descriptor: Int32) async -> CommandOutcome {
        guard let pipe = TokenPipe(descriptor: descriptor) else { return CommandOutcome(.invalidPipe) }
        let enrollmentToken: EnrollmentToken
        switch reader.approvedToken() {
        case .success(let token): enrollmentToken = token
        case .failure(let refusal):
            return CommandOutcome(lines: [#"{"status":"\#(refusal.result.status.rawValue)"}"#], succeeded: false)
        }
        do {
            let token = try await appleTokens.appleToken(enrollmentToken: enrollmentToken)
            try pipe.write(token, within: pipeTimeout)
            return CommandOutcome(succeeded: true)
        } catch let failure as CommandFailure {
            return CommandOutcome(failure)
        } catch is VaultWire.Failure {
            return CommandOutcome(.vaultRefused)
        } catch {
            return CommandOutcome(.vaultUnavailable)
        }
    }
}
