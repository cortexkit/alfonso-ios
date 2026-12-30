import Foundation
import SignedKit

/// What the shared rules of an approval can't do themselves: calls, the person's check, keys and the clock.
///
/// Each of these ends once. A task that is cancelled closes the system's prompt.
protocol ApprovalHands: Sendable {
    /// The moment on two clocks. The steady one also runs while the phone sleeps.
    func now() -> ApprovalMachine.Now
    func sleep(_ duration: Duration) async throws
    /// Whether the device was locked at any time after this steady moment. It's asked right before an answer goes out, on another thread.
    func wasLocked(since moment: Int64) -> Bool

    func read(_ call: ApprovalMachine.Call) async -> ApprovalMachine.Reading
    /// What comes back is never written down.
    func openText(_ call: ApprovalMachine.Call) async -> ApprovalMachine.TextEnd
    /// Sends an answer once. `mayLeave` is asked right before its bytes go out, after any wait for the computer.
    func answer(_ call: ApprovalMachine.Call, mayLeave: @escaping @Sendable () -> Bool) async -> ApprovalMachine.Answered

    /// `at` is the steady moment at which the device has said it.
    func check(saying words: ApprovalWords.Prompt) async -> (checked: ApprovalMachine.Checked, at: Int64)
    /// Signs with the key that counts there, for which the device asks whether it's the person. `at` is the steady moment at which the
    /// signature was there.
    func sign(_ bytes: Data, saying words: ApprovalWords.Prompt, for about: ApprovalMachine.SignsFor) async -> (end: ApprovalMachine.SignEnd, at: Int64)
    /// Signs with the second key, which asks nobody.
    func signByTap(_ bytes: Data, with key: Data) async -> ApprovalMachine.SignEnd
    /// Writes the second key's introduction down and brings it to the request's computer. False if it couldn't.
    func introduce(_ key: Data, statement: Data, signature: Data, to computer: String?) async -> Bool
    /// Whether this phone may sign there, now and after every change, until the calling task ends. `couldTakeATap` says that a second key
    /// would be of use for this request, so it's worth making one.
    func signing(for about: ApprovalMachine.SignsFor, couldTakeATap: Bool) -> AsyncStream<ApprovalMachine.Signing>
    /// Every yes to a recovery key whose end isn't known yet. It throws if one can't be read, and then nothing may be answered.
    func unsettledRecoveryKeys() throws -> [ApprovalMachine.TransferAttempt]
    /// Returns once the entry stands on the disk.
    func keep(_ entry: ApprovalMachine.TransferAttempt) throws
    /// Deletes this very entry, and not a newer one for the same request.
    func forget(_ entry: ApprovalMachine.TransferAttempt) throws
    /// Hands over a signed yes that goes to a vault first. `handed` says once whether it's on its way.
    func bringToAVault(_ yes: SignedYes, handed: @escaping @Sendable (ApprovalMachine.Handed) -> Void)
    /// Seals what stands in the page's field, or gives nil. The text itself never gets to the rules.
    func seal(to publicKey: Data, info: Data, maxBytes: Int) async -> ApprovalMachine.Sealed?

    /// For the app's own record. Neither holds a word of a request.
    func note(_ failure: ApprovalMachine.Failure)
    func note(_ note: ApprovalMachine.Note)
}

/// A yes that was just signed and goes to a vault before its request hears of it. Both texts go out as they are.
struct SignedYes: Sendable {
    let card: SignedAnswers.Card
    /// The vault's id. Nil if it's the one of the request's computer.
    let vault: String?
    let call: VaultCalls.Call
    let params: String, requests: [String], allOrNothing: Bool, answer: String
    /// The steady moment whose time was signed, and the end of the requests by this phone's time of day.
    let tapped: Int64, until: Int64
}
