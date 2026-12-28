import Foundation
import SubcFed

/// The programs some sign-ins work only through, and installing one on a paired computer: the two
/// operations of Third-Party Harnesses (module `thalamus-harness`) that it serves to a phone, as its
/// `thalamus-harness-install-v1.6` samples record them.
///
/// The module refuses a request with members it doesn't know, and it tells which phone is asking from the
/// connection. So the requests go out without the identity fields this app adds to others
/// (`FedManagementClient.identityFreeOperations`). The replies are read in the
/// snake_case they are served in (`FedManagementClient.verbatimReplyOperations`).
///
/// Removing a program stays with the computer: it refuses `harness.remove` from a phone.
package enum HarnessInstallWire {
    package static let moduleID = "thalamus-harness"
    package static let operations = Set([FedOperation.harnessStatus, .harnessInstall].map(\.rawValue))
    package static let moduleOverrides = [
        FedOperation.harnessStatus.rawValue: moduleID,
        FedOperation.harnessInstall.rawValue: moduleID,
    ]

    package static func installParams(_ program: HarnessProgram) -> [String: any Sendable] { ["harness": program.rawValue] }
}

/// The programs this app has a name for and a computer can install. The raw value is the name
/// `harness.status` and `harness.install` use.
package enum HarnessProgram: String, CaseIterable, Sendable {
    case claudeCode = "claude-code"
    case antigravity
    case openCode = "opencode"
    /// Always the person's own. "Installing" it adds what CortexKit needs beside it.
    case pi

    /// The program a chat runs in, by the name chats and their refusals carry (`detail.subject.harness`).
    /// It differs from the name above for OpenCode 2. Nil for a program this app doesn't know.
    package init?(chatHarness: String) {
        switch chatHarness {
        case "claude-code": self = .claudeCode
        case "antigravity": self = .antigravity
        case "opencode2": self = .openCode
        case "pi": self = .pi
        default: return nil
        }
    }
}

/// How one program stands on one computer. A word this app doesn't know, in any member, never makes the row
/// unreadable. The members it has no use for (`path`, `label`, `update_available`) aren't read.
package struct ProgramRow: Equatable, Sendable {
    package enum State: Equatable, Sendable {
        case notInstalled, installing, ready, needsUpdate, failed
        /// A state newer than this app. It says nothing and offers nothing.
        case unknown

        package init(wire: String) {
            self = switch wire {
            case "not_installed": .notInstalled
            case "installing": .installing
            case "ready": .ready
            case "needs_update": .needsUpdate
            case "failed": .failed
            default: .unknown
            }
        }
    }

    /// Why an installation failed.
    package enum FailureReason: Equatable, Sendable {
        case downloadFailed, checksumMismatch, diskFull, doesntStart, tookTooLong, unsafePath, other
        /// The computer gives only its own sentence. For a copy of the person's own that is the whole answer.
        case unnamed

        package init(wire: String?) {
            self = switch wire {
            case "download_failed": .downloadFailed
            case "checksum_mismatch": .checksumMismatch
            case "disk_full": .diskFull
            case "doesnt_start": .doesntStart
            case "took_too_long": .tookTooLong
            case "unsafe_path": .unsafePath
            case nil: .unnamed
            default: .other
            }
        }
    }

    /// Why a download found no connection. The words are those of a failed reply's `provider_code`.
    package enum ConnectionTrouble: String, Sendable {
        case proxyUnreachable = "proxy_unreachable"
        case proxyRefused = "proxy_refused"
        case proxyWantsSignIn = "proxy_wants_sign_in"
        case untrusted = "tls_untrusted"
        case expired = "tls_expired"
        case wrongHost = "tls_wrong_host"
    }

    package let program: HarnessProgram
    package let state: State
    /// Whether the computer's current list has a version of the program for it. A computer that doesn't say
    /// so can't be asked to install one.
    package let canInstall: Bool
    /// The sign-ins that work only through the program. Nil from a computer that doesn't say.
    package let signIns: [String]?
    package let version: String?
    /// Whose copy it is: `person`, `thalamus` (CortexKit's own), `config` or a newer word.
    package let source: String?
    /// What CortexKit's list of tested versions says of that copy: `verified`, `known_broken` or another word.
    package let label: String?
    /// The computer's own words. They come from another program or a file there, so they are only shown
    /// after `ProgramWords.served`.
    package let reason: String?
    /// What `reason` says as codes, which the app puts into the person's language. Nil from an older computer.
    package let causes: FedJSONValue?
    package let failure: FailureReason
    /// Nil if the computer doesn't say, or says it with a word newer than this app.
    package let connection: ConnectionTrouble?
    /// The person switched the program off in the computer's settings, so no chat runs in it, however it stands.
    package let isSwitchedOff: Bool
    package let downloadBytes: UInt64?
    package let receivedBytes: UInt64?
    package let totalBytes: UInt64?

    /// The computer's settings name this copy, and it doesn't work. Installing another one doesn't help,
    /// because the settings go on naming this one.
    package var settingsCopyFails: Bool { source == "config" && (state == .needsUpdate || state == .failed) }

    /// The program is there, the person's own, and CortexKit doesn't use it yet. Installing adds only what CortexKit needs
    /// beside it.
    package var isOwnUnused: Bool { state == .notInstalled && source == "person" }

    /// CortexKit is adding that right now. Beside a copy of the person's that is known to be broken it installs one of its own
    /// instead, and the row names the person's until that one is there.
    package var isSettingUp: Bool { state == .installing && source == "person" && label != "known_broken" }

    /// Whether a press on Install can do something. A program that is switched off could be installed, but wouldn't be used.
    package var isInstallable: Bool {
        guard canInstall, !settingsCopyFails, !isSwitchedOff else { return false }
        return switch state {
        case .notInstalled, .needsUpdate, .failed: true
        case .installing, .ready, .unknown: false
        }
    }

    /// Whether the sign-in the vault keeps as `id` works only through this program. `oauth:anthropic` names
    /// that row and those of further accounts, such as `oauth:anthropic:work`.
    package func serves(signIn id: String) -> Bool {
        (signIns ?? []).contains { name in
            !name.isEmpty && (id.utf8.elementsEqual(name.utf8) || id.utf8.starts(with: "\(name):".utf8))
        }
    }

    package init(program: HarnessProgram, state: State, canInstall: Bool, signIns: [String]?, version: String?, source: String?, label: String?, reason: String?, causes: FedJSONValue?, failure: FailureReason, connection: ConnectionTrouble?, isSwitchedOff: Bool, downloadBytes: UInt64?, receivedBytes: UInt64?, totalBytes: UInt64?) {
        self.program = program
        self.state = state
        self.canInstall = canInstall
        self.signIns = signIns
        self.version = version
        self.source = source
        self.label = label
        self.reason = reason
        self.causes = causes
        self.failure = failure
        self.connection = connection
        self.isSwitchedOff = isSwitchedOff
        self.downloadBytes = downloadBytes
        self.receivedBytes = receivedBytes
        self.totalBytes = totalBytes
    }
}

extension ProgramRow: Decodable {
    private enum CodingKeys: String, CodingKey {
        case harness, state, canInstall = "can_install", signIns = "sign_ins", version, source, label, reason, causes
        case connection, isSwitchedOff = "switched_off"
        case reasonCode = "reason_code", downloadBytes = "download_bytes", receivedBytes = "received_bytes"
        case totalBytes = "total_bytes"
    }

    package struct UnknownProgram: Error {
        package init() {}
    }

    package init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let program = HarnessProgram(rawValue: try fields.decode(String.self, forKey: .harness)) else {
            throw UnknownProgram()
        }
        self.program = program
        state = State(wire: try fields.decode(String.self, forKey: .state))
        canInstall = try fields.decodeIfPresent(Bool.self, forKey: .canInstall) ?? false
        signIns = try fields.decodeIfPresent([String].self, forKey: .signIns)
        version = try fields.decodeIfPresent(String.self, forKey: .version)
        source = try fields.decodeIfPresent(String.self, forKey: .source)
        label = try fields.decodeIfPresent(String.self, forKey: .label)
        reason = try fields.decodeIfPresent(String.self, forKey: .reason)
        causes = try? fields.decodeIfPresent(FedJSONValue.self, forKey: .causes)
        failure = FailureReason(wire: try fields.decodeIfPresent(String.self, forKey: .reasonCode))
        connection = try fields.decodeIfPresent(String.self, forKey: .connection).flatMap(ConnectionTrouble.init(rawValue:))
        isSwitchedOff = try fields.decodeIfPresent(Bool.self, forKey: .isSwitchedOff) ?? false
        downloadBytes = try fields.decodeIfPresent(UInt64.self, forKey: .downloadBytes)
        receivedBytes = try fields.decodeIfPresent(UInt64.self, forKey: .receivedBytes)
        totalBytes = try fields.decodeIfPresent(UInt64.self, forKey: .totalBytes)
    }
}

package enum HarnessInstallReplies {
    private struct Status: Decodable {
        /// Each row is read on its own, so one this app can't read costs only that row.
        struct Entry: Decodable {
            let row: ProgramRow?
            init(from decoder: any Decoder) { row = try? ProgramRow(from: decoder) }
        }

        let harnesses: [Entry]
    }

    /// Reads a `harness.status` reply. A program named twice contradicts itself, so neither row counts.
    package static func status(_ data: Data) throws -> [HarnessProgram: ProgramRow] {
        guard let reply = try? JSONDecoder().decode(Status.self, from: data) else {
            throw ManagementCallError(message: "The computer's list of programs could not be read.", malformedReply: true)
        }
        return Dictionary(grouping: reply.harnesses.compactMap(\.row), by: \.program).compactMapValues { rows in
            rows.count == 1 ? rows[0] : nil
        }
    }

    /// Reads a `harness.install` reply: the row of the program that was asked for.
    package static func install(_ data: Data, of program: HarnessProgram) throws -> ProgramRow {
        guard let row = try? JSONDecoder().decode(ProgramRow.self, from: data), row.program == program else {
            throw ManagementCallError(message: "The computer's answer about the program could not be read.", malformedReply: true)
        }
        return row
    }
}

extension ManagementClient {
    /// Whether the computer lists both operations for this phone. True as well while that can't be told
    /// (`isOperationAvailable`), so only an answered status proves that a phone may ask.
    package func mayOfferInstallingPrograms() async -> Bool {
        guard await isOperationAvailable(FedOperation.harnessStatus.rawValue) else { return false }
        return await isOperationAvailable(FedOperation.harnessInstall.rawValue)
    }

    package func harnessStatus() async throws -> [HarnessProgram: ProgramRow] {
        try HarnessInstallReplies.status(try await call(method: FedOperation.harnessStatus.rawValue, params: [:]))
    }

    /// Sends one installation, or joins the one that runs. The computer may first ask the person to verify
    /// it's them, there or on one of their devices, so the answer can take as long as they do.
    package func installHarness(_ program: HarnessProgram,
                        dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> ManagementTrackedReply {
        try await callTracked(method: FedOperation.harnessInstall.rawValue, params: HarnessInstallWire.installParams(program),
                              dispatchAllowed: dispatchAllowed)
    }
}
