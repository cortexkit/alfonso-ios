import CryptoKit
import Foundation
import LocalAuthentication
import os
import SignedKit
import Synchronization
import UIKit

/// The hands of the shared approval rules in this app.
final class AppApprovalHands: ApprovalHands {
    typealias Rules = ApprovalMachine

    #if DEBUG
    @TaskLocal static var checkForTest: (@Sendable (String) async -> Rules.Checked)?
    #endif

    /// Counts from the app's start and runs on while the phone sleeps.
    private static let start = ContinuousClock.now
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "approvals")

    private let calls: ApprovalCalls
    private let keys: ApprovalKeys
    private let field: ApprovalField
    private let moment: @Sendable () -> Rules.Now
    private let answers: VaultAnswers?
    private let recoveryKeys: RecoveryKeyLog
    private let canCheckOwner: Bool
    private let deviceLock = DeviceLock()

    init(calls: ApprovalCalls, keys: ApprovalKeys, field: ApprovalField, answers: VaultAnswers? = nil, recoveryKeys: RecoveryKeyLog,
         canCheckOwner: Bool = true, now: @escaping @Sendable () -> Rules.Now) {
        (self.calls, self.keys, self.answers) = (calls, keys, answers)
        (self.field, moment) = (field, now)
        (self.canCheckOwner, self.recoveryKeys) = (canCheckOwner, recoveryKeys)
    }

    static func steady(_ moment: ContinuousClock.Instant) -> Int64 { Int64(((moment - start) / .milliseconds(1)).rounded(.down)) }

    /// This moment, with `date` as the phone's own time of day.
    @Sendable static func moment(_ date: Date = Date()) -> Rules.Now {
        .init(steady: steady(.now), real: Int64((date.timeIntervalSince1970 * 1_000).rounded(.down)))
    }

    func now() -> Rules.Now { moment() }
    func sleep(_ duration: Duration) async throws { try await Task.sleep(for: duration, clock: .continuous) }
    func wasLocked(since moment: Int64) -> Bool { deviceLock.last.map { $0 >= moment } ?? false }

    func read(_ call: Rules.Call) async -> Rules.Reading { await calls.read(call) }
    func openText(_ call: Rules.Call) async -> Rules.TextEnd { await calls.openText(call) }
    func unsettledRecoveryKeys() throws -> [Rules.TransferAttempt] { try recoveryKeys.entries() }
    func keep(_ entry: Rules.TransferAttempt) throws { try recoveryKeys.write(entry) }
    func forget(_ entry: Rules.TransferAttempt) throws { try recoveryKeys.delete(entry) }
    func answer(_ call: Rules.Call, mayLeave: @escaping @Sendable () -> Bool) async -> Rules.Answered { await calls.answer(call, mayLeave: mayLeave) }

    func check(saying words: ApprovalWords.Prompt) async -> (checked: Rules.Checked, at: Int64) {
        guard canCheckOwner else { return (.notPossible(why: .other), now().steady) }
        let reason = ApprovalText.prompt(words, now: now())
        #if DEBUG
        if let check = Self.checkForTest { return (await check(reason), now().steady) }
        #endif
        return await OwnerPrompt.ask(reason)
    }

    /// Ask with a reason already formatted for the system prompt. Keep the system's answer time even if the caller resumes later.
    static func checkOwner(reason: String) async -> (checked: Rules.Checked, at: Int64) { await OwnerPrompt.ask(reason) }

    func sign(_ bytes: Data, saying words: ApprovalWords.Prompt, for about: Rules.SignsFor) async -> (end: Rules.SignEnd, at: Int64) {
        await keys.sign(bytes, reason: ApprovalText.prompt(words, now: now()), for: about)
    }

    func bringToAVault(_ yes: SignedYes, handed: @escaping @Sendable (Rules.Handed) -> Void) {
        Task { [answers, keys] in
            guard let answers, let vault = await keys.checker(vault: yes.vault, computer: yes.card.computer) else { return handed(.notSent) }
            answers.take(.init(card: yes.card, vault: vault, call: yes.call, params: yes.params, requests: yes.requests, allOrNothing: yes.allOrNothing,
                               answer: yes.answer, tapped: yes.tapped, until: yes.until), handed: handed)
        }
    }

    func signByTap(_ bytes: Data, with key: Data) async -> Rules.SignEnd { await keys.signByTap(bytes, with: key) }

    func introduce(_ key: Data, statement: Data, signature: Data, to computer: String?) async -> Bool {
        await keys.introduce(key, statement: statement, signature: signature, to: computer)
    }

    func signing(for about: Rules.SignsFor, couldTakeATap: Bool) -> AsyncStream<Rules.Signing> {
        let (news, more) = AsyncStream<Rules.Signing>.makeStream()
        let following = Task { [keys] in
            await keys.follow(about, couldTakeATap: couldTakeATap) { more.yield($0) }
            more.finish()
        }
        more.onTermination = { _ in following.cancel() }
        return news
    }

    func seal(to publicKey: Data, info: Data, maxBytes: Int) async -> Rules.Sealed? {
        await field.seal(to: publicKey, info: info, maxBytes: maxBytes)
    }

    func note(_ failure: Rules.Failure) {
        switch failure {
        case let .badRequest(part): Self.log.error("the approval rules refused a \(part, privacy: .public)")
        case .notStarted, .panicked, .ended, .unreadableReply: Self.log.fault("the approval rules have failed on a request")
        }
    }

    func note(_ note: Rules.Note) {
        switch note {
        case .cannotBeWritten: Self.log.error("an answer couldn't be written")
        case let .wrongSignature(why): Self.log.error("this phone's signature was refused: \(why.rawValue, privacy: .public)")
        }
    }
}

/// The hands of the shared rules that bring a signed yes to its vault, and signed records to their computer.
struct AppVaultAnswerHands: VaultAnswerHands {
    private static let log = Logger(subsystem: "io.cortexkit.alfonso", category: "approvals")

    let calls: ApprovalCalls
    let keys: ApprovalKeys
    let moment: @Sendable () -> ApprovalMachine.Now

    func now() -> ApprovalMachine.Now { moment() }
    func sleep(_ duration: Duration) async throws { try await Task.sleep(for: duration, clock: .continuous) }
    func send(_ call: ApprovalMachine.Call, within milliseconds: Int64) async -> SignedAnswers.Outcome {
        // The computer checks who has signed records. Before it knows this phone's key, it would refuse them for good.
        if call.operation == FedOperation.fleetRecordPublish.rawValue, await !keys.isKnown(on: call.computer) { return .didNotRun(updating: false) }
        return await calls.send(call, within: milliseconds)
    }
    func register(on computer: String) async { await keys.registerAgain(on: computer) }

    func note(_ failure: ApprovalMachine.Failure) {
        switch failure {
        case let .badRequest(part): Self.log.error("the rules for signed answers refused a \(part, privacy: .public)")
        case .notStarted, .panicked, .ended, .unreadableReply: Self.log.fault("the rules for signed answers have failed")
        }
    }

    func note(_ said: SignedAnswers.Said) {
        switch said {
        case let .code(code): Self.log.error("a vault left it open whether it has allowed something: \(code, privacy: .public)")
        case .unreadable: Self.log.error("a vault's answer couldn't be read")
        }
    }
}

/// When the device was locked last. The system says it on the main thread, and an answer that is about to leave asks on another one.
private final class DeviceLock: Sendable {
    private final class Moment: Sendable { let last = Synchronization.Mutex<Int64?>(nil) }
    /// NotificationCenter allows removing an observer from any thread.
    private struct Observer: @unchecked Sendable { let token: any NSObjectProtocol }

    private let moment: Moment
    private let observer: Observer

    var last: Int64? { moment.last.withLock { $0 } }

    init() {
        let moment = Moment()
        self.moment = moment
        observer = Observer(token: NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: nil
        ) { _ in moment.last.withLock { $0 = AppApprovalHands.steady(.now) } })
    }

    deinit { NotificationCenter.default.removeObserver(observer.token) }
}

/// Asks the device whether it's the person. Cancelling the calling task closes the prompt.
private enum OwnerPrompt {
    /// The system allows closing a prompt from another thread than the one that waits for it.
    private final class Asked: @unchecked Sendable { let context = LAContext() }

    /// The time is taken when the system says it. The app can be asleep before its own code goes on, and then an old answer would look new.
    static func ask(_ reason: String) async -> (checked: ApprovalMachine.Checked, at: Int64) {
        let asked = Asked()
        // A finger from a moment ago was for something else.
        asked.context.touchIDAuthenticationAllowableReuseDuration = 0
        return await withTaskCancellationHandler {
            if Task.isCancelled { return (.cancelled, AppApprovalHands.steady(.now)) }
            return await withCheckedContinuation { waiting in
                asked.context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { isThePerson, error in
                    waiting.resume(returning: (isThePerson ? .verified : said(error), AppApprovalHands.steady(.now)))
                }
            }
        } onCancel: { asked.context.invalidate() }
    }

    private static func said(_ error: (any Error)?) -> ApprovalMachine.Checked {
        switch (error as? LAError)?.code {
        case .passcodeNotSet: .notPossible(why: .noScreenLock)
        case .userCancel, .systemCancel, .appCancel, .userFallback, .authenticationFailed: .cancelled
        default: .notPossible(why: .other)
        }
    }
}

/// What stands in the page's field. It's sealed here, and the shared rules only ever learn how long it is.
@MainActor
final class ApprovalField {
    weak var entry: SealedTextEntry?

    /// Takes the text out of the field, whatever comes of it.
    func seal(to publicKey: Data, info: Data, maxBytes: Int) -> ApprovalMachine.Sealed? {
        guard let entry else { return nil }
        defer { entry.wipe() }
        var plain = Data(entry.text.utf8)
        defer { plain.resetBytes(in: 0..<plain.count) }
        guard (1...max(1, maxBytes)).contains(plain.count), let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey),
              var sender = try? HPKE.Sender(recipientKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: info),
              let sealed = try? sender.seal(plain, authenticating: Data()) else { return nil }
        return .init(enc: Base64URL.encode(sender.encapsulatedKey), ciphertext: Base64URL.encode(sealed))
    }
}
