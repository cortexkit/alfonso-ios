import Foundation

/// The paired computers as the Secrets page's resolver asks them.
struct SecretHomeComputer: Sendable {
    /// The paired computer's key (`PairedComputer.id`).
    let key: String
    /// The name the person saved for it.
    let name: String?
    let client: any ManagementClient
}

/// Asks every paired computer where the account's agent secrets live.
///
/// Both the page and the wrong-vault recovery go through this one type, so the
/// rule for which computer may be written to is written once and checked
/// against the vault's own samples (`SecretHome`).
enum SecretHomeProbe {
    /// Allows a relay connection's 15-second authentication budget, without
    /// waiting out a longer transport dial for a computer that cannot be reached.
    static let computerTimeout: Duration = .seconds(15)
    typealias Deadline = @Sendable (String) async throws -> Void
    /// How long the computer whose list the page already showed may take to
    /// answer before another one that answered sooner takes its place. Without
    /// it, each refresh could move the page to another vault's list, and what
    /// it had just said about a change would be gone.
    static let headStart: Duration = .milliseconds(1_500)

    static func waitForDeadline(_ computerKey: String) async throws {
        try await Task.sleep(for: computerTimeout)
    }

    /// What one check read from the paired computers.
    struct Reading: Sendable {
        var reports: [SecretHome.Report] = []
        var dropouts: [SecretHome.Dropout] = []
        var unoffered: [SecretHome.Dropout] = []
        var pending: [SecretHome.Dropout] = []
        /// Every paired computer's member id, in `computers` order, as each
        /// computer's own client states it, so a home named by a member id
        /// maps back to the computer paired with this phone.
        var pairedMemberIDs: SecretVaultMembers
    }

    /// Resolves after each answer or deadline, counting pending computers as
    /// unanswered. Returns the final reading after every computer has settled.
    static func resolve(
        _ computers: [SecretHomeComputer], remembered: SecretHome.Home?,
        deadline: @escaping Deadline = waitForDeadline, headStart: Duration = headStart,
        progress: @escaping @Sendable (SecretHome.Resolution, Reading) async -> Void = { _, _ in }
    ) async -> (resolution: SecretHome.Resolution, reading: Reading) {
        // The home an earlier reading of this check found. Switched vaults are
        // equivalent, so a later answer from another one never moves the page
        // off a home it may already be reading from.
        var held: SecretHome.Home?
        let reading = await read(computers, deadline: deadline, headStart: remembered == nil ? nil : headStart) { reading, isEarly in
            let resolution = resolve(reading, remembered: remembered, held: held)
            if case let .found(home, _) = resolution {
                if isEarly, held == nil, let remembered, home.computerKey != remembered.computerKey,
                   reading.pending.contains(where: { $0.computerKey == remembered.computerKey }) { return }
                held = home
            }
            await progress(resolution, reading)
        }
        return (resolve(reading, remembered: remembered, held: held), reading)
    }

    private static func resolve(
        _ reading: Reading, remembered: SecretHome.Home?, held: SecretHome.Home?
    ) -> SecretHome.Resolution {
        SecretHome.resolve(
            reports: reading.reports, dropouts: reading.dropouts + reading.pending,
            unoffered: reading.unoffered, pairedMemberIDs: reading.pairedMemberIDs, remembered: remembered,
            held: held)
    }

    /// Each computer checks its own catalog and then answers independently.
    /// `progress` runs after each answer and once `headStart` is over, one at a
    /// time, before this returns; its flag is true during the head start.
    static func read(
        _ computers: [SecretHomeComputer], deadline: @escaping Deadline = waitForDeadline, headStart: Duration? = nil,
        progress: (Reading, Bool) async -> Void = { _, _ in }
    ) async -> Reading {
        // An event without an answer is the end of the head start.
        let (events, continuation) = AsyncStream.makeStream(of: (Int, ComputerAnswer)?.self)
        var workers: [Task<Void, Never>] = []
        for (index, computer) in computers.enumerated() {
            workers.append(Task {
                let answer = await ask(computer)
                if !Task.isCancelled { continuation.yield((index, answer)) }
            })
            workers.append(Task {
                do { try await deadline(computer.key) } catch { return }
                if !Task.isCancelled {
                    continuation.yield((index, ComputerAnswer(
                        memberID: computer.client.vaultMemberID, result: .unanswered)))
                }
            })
        }
        if let headStart {
            workers.append(Task {
                do { try await Task.sleep(for: headStart) } catch { return }
                continuation.yield(nil)
            })
        }
        // A cancelled connection may not return promptly. Finishing the stream
        // bounds this check without waiting for that connection to cooperate.
        defer {
            workers.forEach { $0.cancel() }
            continuation.finish()
        }
        var answers: [Int: ComputerAnswer] = [:]
        var reading = Self.reading(computers, answers: answers)
        var isEarly = headStart != nil
        guard !computers.isEmpty else { return reading }
        for await event in events {
            guard let (index, answer) = event else {
                isEarly = false
                await progress(reading, isEarly)
                continue
            }
            guard answers[index] == nil else { continue }
            answers[index] = answer
            workers[index * 2].cancel()
            workers[index * 2 + 1].cancel()
            reading = Self.reading(computers, answers: answers)
            await progress(reading, isEarly)
            if answers.count == computers.count { break }
        }
        return reading
    }

    private static func reading(_ computers: [SecretHomeComputer], answers: [Int: ComputerAnswer]) -> Reading {
        var reading = Reading(pairedMemberIDs: SecretVaultMembers(
            memberIDs: computers.map { $0.client.vaultMemberID }))
        for (index, computer) in computers.enumerated() {
            let dropout = SecretHome.Dropout(computerKey: computer.key, computerName: computer.name)
            guard let answer = answers[index] else {
                reading.pending.append(dropout)
                continue
            }
            switch answer.result {
            case let .answered(value):
                reading.reports.append(SecretHome.Report(
                    computerKey: computer.key, computerName: computer.name,
                    memberID: answer.memberID, result: .answer(value)))
            case let .refused(refusal):
                reading.reports.append(SecretHome.Report(
                    computerKey: computer.key, computerName: computer.name,
                    memberID: answer.memberID, result: .refused(refusal)))
            case .unanswered:
                reading.dropouts.append(dropout)
            case .unoffered:
                reading.unoffered.append(dropout)
            }
        }
        return reading
    }

    /// One computer's `secret.home` answer, with what the vault says about the
    /// computer itself. Value type, so it crosses out of the worker task.
    private struct ComputerAnswer: Sendable {
        enum Result: Sendable {
            case answered(SecretHomeAnswer)
            case refused(SecretRefusal)
            /// No answer, or one this build couldn't read.
            case unanswered
            case unoffered
        }

        let memberID: String?
        let result: Result
    }

    private static func ask(_ computer: SecretHomeComputer) async -> ComputerAnswer {
        let client = computer.client
        let memberID = client.vaultMemberID
        let offered = await SecretVaultSession.offersHome(by: client)
        // Don't start the query if this check was cancelled while reading the operation list.
        guard !Task.isCancelled else { return ComputerAnswer(memberID: memberID, result: .unanswered) }
        guard offered else { return ComputerAnswer(memberID: memberID, result: .unoffered) }
        do {
            return ComputerAnswer(
                memberID: memberID,
                result: .answered(try await client.secretHome()))
        } catch {
            // The refusal code tells SecretHome whether the vault declined
            // the phone's query or found a problem with its home setting.
            if case let .refused(refusal) = error {
                return ComputerAnswer(
                    memberID: memberID, result: .refused(refusal))
            }
            return ComputerAnswer(memberID: memberID, result: .unanswered)
        }
    }
}
