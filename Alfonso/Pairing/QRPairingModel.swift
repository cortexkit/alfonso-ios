import CryptoKit
import Foundation
import Observation
import SubcFed

/// The computer's decision on a QR pairing, once the dial has reached it.
enum QRPairingDecision: Equatable, Sendable {
    /// The computer put this phone on its list and said so.
    case granted
    /// The computer's operator refused, or typed words that didn't match.
    case declined
    /// The operator didn't decide within the time the computer allows, or a
    /// newer code replaced this one.
    case expired
    /// The computer closed the session without a decision.
    case noAnswer
    case accountDeletionPending
    /// The computer broke the pairing protocol, or the session failed some
    /// other way.
    case failed
}

/// One pairing dial that the computer answered.
protocol QRPairingAttempt: Sendable {
    /// The four words both screens show. They come from the finished
    /// handshake, so the same words on both screens mean the phone and the
    /// computer hold the same session.
    var words: [String] { get }
    /// Waits for the computer's decision.
    func decision() async -> QRPairingDecision
    /// Stores the App Attest key this attempt attested during the handshake as
    /// the reference later sessions with this computer assert. Call it only
    /// after the computer granted the pairing.
    func commitAttestation() async throws
    /// Forgets that key, leaving any stored reference as it was.
    func discardAttestation() async
    /// Ends the attempt without pairing.
    func close() async
}

/// Dials a computer from its pairing code, with proof of the code's secret.
protocol QRPairingDialer: Sendable {
    /// Throws when the computer doesn't answer. A wrong, used or expired code
    /// gets no answer either, because the computer sends nothing to a dialer
    /// that can't prove the secret, so the phone can't tell these apart.
    func dial(_ code: FedPairingQR) async throws -> any QRPairingAttempt
}

/// Keeps spent codes across scanner presentations and launches. Only digests
/// and expiration times survive a dial; the one-time secrets are never saved.
@MainActor
final class SpentPairingCodes {
    static var live: SpentPairingCodes { AppStores.current.spentPairingCodes }
    private static let key = "alfonso.pairing.spent-codes"
    private let defaults: UserDefaults?
    private var expirations: [String: Double]

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        expirations = defaults?.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
    }

    func contains(_ digest: String, now: Date) -> Bool {
        let current = now.timeIntervalSince1970
        let retained = expirations.filter { $0.value > current }
        if retained.count != expirations.count { save(retained) }
        return expirations[digest] != nil
    }

    func spend(_ digest: String, until expiration: UInt32, now: Date) -> Bool {
        guard !contains(digest, now: now) else { return false }
        var updated = expirations
        updated[digest] = Double(expiration)
        save(updated)
        return true
    }

    func forgetAll() {
        expirations = [:]
        defaults?.removeObject(forKey: Self.key)
    }

    private func save(_ updated: [String: Double]) {
        expirations = updated
        defaults?.set(updated, forKey: Self.key)
    }
}

/// Pairs the phone with a computer from the computer's QR code.
///
/// The steps: read the code; refuse it before dialing if it is damaged,
/// expired, or not from a computer on the person's account;
/// dial with the code's secret; show the four words for the person to type on
/// the computer; wait for the computer's decision; and save the computer only
/// after the person confirms the computer accepted. A grant alone isn't
/// enough, because a fake code leads the phone to the faker's computer, which
/// grants anything; the person's own computer shows no words to type then.
///
/// A code from a computer that this phone has paired already changes nothing
/// that the phone keeps about it. The same dial and words prove to the
/// computer that this phone runs the official app. A computer that opened the
/// code for that (`ck callosum pair --qr --attest`) records the phone's App
/// Attest key on the pairing it has; one that adds a phone pairs it anew,
/// which also helps when it never heard that the first pairing worked. The
/// answer doesn't say which. A grant needs no confirmation from the person,
/// because the handshake only completes with the computer that holds the
/// paired key, so no fake code can lead the phone elsewhere.
///
/// A computer that has ended its pairing with this phone is still in the list.
/// Its code goes through every step of a new pairing all the same.
///
/// The App Attest key an attempt attests is stored only after the computer
/// grants, so a refused attempt keeps the key reference the computer knows.
@MainActor
@Observable
final class QRPairingModel: Identifiable {
    /// Presentation and authorization for one attempt, with no pairing secret.
    struct Computer: Equatable, Sendable {
        let key: String
        let computerName: String
        let token: UUID
        /// The computer is already paired, and this attempt only proves the
        /// app to it.
        var proving = false
    }

    enum Step: Equatable {
        /// Waiting for a scanned or pasted code.
        case scanning
        /// Reading the account's computers, to check the code's key.
        case checking
        /// The code was turned down before dialing; the text says why.
        case refused(String)
        /// A paired computer has this name but a different key. Pairing goes
        /// on only if the person says so, and never replaces that computer.
        case sameName(Computer)
        case dialing(Computer)
        /// The computer answered; the person types these words on it.
        case words(Computer, [String])
        /// The computer said it accepted; the person confirms it did.
        case confirming(Computer, [String])
        case saving(Computer)
        case paired(Computer)
        /// The code is from a computer already paired with this phone. Going
        /// on proves to it that this phone runs the official app.
        case prove(Computer)
        /// As `prove`, on a device without App Attest, so there is no proof
        /// to send.
        case cannotProve(Computer)
        /// The computer recorded the proof.
        case proved(Computer)
        /// The computer didn't take the proof: wrong words, somebody there
        /// declined, the proof failed, or an older one had opened the code for
        /// phones it doesn't know.
        case proofDeclined(Computer)
        case cancelled
        /// The attempt ended without pairing; the text says why.
        case failed(String)
    }

    private(set) var step: Step = .scanning {
        didSet {
            if case .failed = step { Haptics.play(.error) }
        }
    }
    /// Changes each time the scanner should look for a new code.
    private(set) var scanToken = 0

    @ObservationIgnored private let dialer: any QRPairingDialer
    @ObservationIgnored private let accountRows: @Sendable () async throws -> [RdvRegistryRow]
    @ObservationIgnored private let paired: @MainActor () -> [PairedComputer]
    @ObservationIgnored private let endedPairings: @MainActor () -> Set<String>
    @ObservationIgnored private let save: @MainActor (PairedComputer) async -> Void
    @ObservationIgnored private let reconnectAfterProof: @MainActor (String) async -> Void
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let spentCodes: SpentPairingCodes
    /// Counts attempts. Each await checks it afterwards, so a result that
    /// arrives after the person scanned again or left changes nothing.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempt: (any QRPairingAttempt)?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var decisionTask: Task<Void, Never>?
    /// The person's answer to the same-name warning or the prove step.
    @ObservationIgnored private var pendingChoice: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private let activity: any QRPairingActivity
    @ObservationIgnored private let appAttestSupported: Bool

    var isSaving: Bool {
        if case .saving = step { return true }
        return false
    }

    var confirmationToken: UUID? {
        if case let .confirming(computer, _) = step { return computer.token }
        return nil
    }

    private let phoneClock: PhoneClockCheck

    /// What to say of a code that is past its time by this phone's clock.
    private var expiredMessage: String {
        phoneClock.runsAhead(phoneTime: now()) ? Self.wrongTime : Self.expiredCode
    }

    /// - Parameters:
    ///   - accountRows: reads the account's signed device list.
    ///   - paired: the computers this phone has paired.
    ///   - endedPairings: the ids of those that have ended the pairing.
    ///   - save: adds a computer to the paired list, in the place of an entry
    ///     from an earlier pairing, and connects to it.
    ///   - reconnectAfterProof: drops the old session after this phone stores its new proof key.
    ///   - appAttestSupported: whether this device can prove the app to an
    ///     already-paired computer. The simulator can't.
    init(
        dialer: any QRPairingDialer,
        accountRows: @escaping @Sendable () async throws -> [RdvRegistryRow],
        paired: @escaping @MainActor () -> [PairedComputer],
        endedPairings: @escaping @MainActor () -> Set<String> = { EndedPairings.computers() },
        save: @escaping @MainActor (PairedComputer) async -> Void,
        reconnectAfterProof: @escaping @MainActor (String) async -> Void = { _ in },
        now: @escaping @Sendable () -> Date = { Date() },
        spentCodes: SpentPairingCodes = .live,
        activity: any QRPairingActivity = SystemQRPairingActivity(),
        appAttestSupported: Bool = AppleAppAttestService().isSupported,
        phoneClock: PhoneClockCheck = .shared
    ) {
        self.dialer = dialer
        self.accountRows = accountRows
        self.paired = paired
        self.endedPairings = endedPairings
        self.save = save
        self.reconnectAfterProof = reconnectAfterProof
        self.now = now
        self.spentCodes = spentCodes
        self.activity = activity
        self.appAttestSupported = appAttestSupported
        self.phoneClock = phoneClock
    }

    #if DEBUG
    func setFixtureStep(_ step: Step) { self.step = step }
    #endif

    /// Starts an owned operation before returning to the scanner callback.
    func startScan(_ text: String) {
        guard step == .scanning else { return }
        generation += 1
        let current = generation
        step = .checking
        scanTask = Task { [weak self] in
            guard let self else { return }
            // End the task holding the scan text before waiting for a grant.
            if let (computer, started) = await self.acquire(text, generation: current), current == self.generation {
                self.decisionTask = Task {
                    await self.waitForDecision(started, computer: computer, generation: current)
                    if current == self.generation { self.decisionTask = nil }
                }
            }
            if current == self.generation { self.scanTask = nil }
        }
    }

    /// Waits for the owned scan operation, for callers that need its outcome.
    func scanned(_ text: String) async {
        startScan(text)
        let current = generation
        await scanTask?.value
        guard current == generation else { return }
        await decisionTask?.value
    }

    private func acquire(_ text: String, generation current: Int) async -> (Computer, any QRPairingAttempt)? {
        guard current == generation, !Task.isCancelled else { return nil }
        // Terminal copies often include whitespace around the code.
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let code: FedPairingQR
        do {
            code = try FedPairingQR.parse(text, now: now())
        } catch {
            let refusal = error as? FedPairingQR.Refusal
            step = .refused(refusal == .pastExpiry ? expiredMessage : Self.refusalMessage(for: refusal, scanned: text))
            return nil
        }
        let digest = Data(SHA256.hash(data: code.secret)).base64EncodedString()
        guard !spentCodes.contains(digest, now: now()) else {
            step = .refused(Self.usedCode)
            return nil
        }
        if let known = paired().first(where: { $0.id == code.computerKeyHex }), !endedPairings().contains(known.id) {
            // The name is the one the phone already shows for this computer.
            let computer = Computer(
                key: code.computerKeyHex, computerName: Self.displayName(known.name), token: UUID(), proving: true)
            guard appAttestSupported else {
                step = .cannotProve(computer)
                return nil
            }
            step = .prove(computer)
            let accepted = await withCheckedContinuation { pendingChoice = $0 }
            guard current == generation, accepted else { return nil }
            return await dial(code, digest: digest, computer: computer, generation: current)
        }
        let rows: [RdvRegistryRow]
        do {
            rows = try await accountRows()
        } catch {
            guard current == generation else { return nil }
            step = .refused((error as? FedPushServiceRefusal) == .accountDeletionPending
                ? AccountDeletionPresentation.joinRefused : Self.accountUnreadable)
            return nil
        }
        guard current == generation else { return nil }
        guard let row = rows.first(where: {
            $0.servesFed && $0.x25519PubkeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == code.computerKeyHex
        }) else {
            step = .refused(Self.notOnAccount)
            return nil
        }
        let computer = Computer(key: code.computerKeyHex, computerName: Self.displayName(row.name), token: UUID())
        if paired().contains(where: {
            $0.id != computer.key && Self.comparisonName($0.name) == Self.comparisonName(computer.computerName)
        }) {
            step = .sameName(computer)
            let accepted = await withCheckedContinuation { pendingChoice = $0 }
            guard current == generation, accepted else { return nil }
        }
        return await dial(code, digest: digest, computer: computer, generation: current)
    }

    private static let usedCode = "This code was already used. Make a new one on the computer."

    private func dial(
        _ code: FedPairingQR, digest: String, computer: Computer, generation current: Int
    ) async -> (Computer, any QRPairingAttempt)? {
        guard current == generation, !Task.isCancelled else { return nil }
        let now = now()
        guard Double(code.expiryUnix) > now.timeIntervalSince1970 else {
            step = .refused(expiredMessage)
            return nil
        }
        // Consume before calling the dialer, even if the connection fails.
        // Re-check after the account read or confirmation, which can suspend.
        guard spentCodes.spend(digest, until: code.expiryUnix, now: now) else {
            step = .refused(Self.usedCode)
            return nil
        }
        step = .dialing(computer)
        activity.setAwake(true)
        let started: any QRPairingAttempt
        do {
            started = try await dialer.dial(code)
        } catch {
            guard current == generation else { return nil }
            activity.setAwake(false)
            if (error as? FedPushServiceRefusal) == .accountDeletionPending {
                step = .refused(AccountDeletionPresentation.joinRefused)
            } else {
                step = .failed(Self.noAnswer(computer.computerName))
            }
            return nil
        }
        guard current == generation else {
            await started.close()
            return nil
        }
        attempt = started
        return (computer, started)
    }

    /// The person chose to pair a computer that shares a paired one's name.
    func pairAnyway() async {
        guard case .sameName = step else { return }
        await choose()
    }

    /// The person chose to prove the app to an already-paired computer.
    func proveApp() async {
        guard case .prove = step else { return }
        await choose()
    }

    private func choose() async {
        step = .checking
        pendingChoice?.resume(returning: true)
        pendingChoice = nil
        let current = generation
        await scanTask?.value
        guard current == generation else { return }
        await decisionTask?.value
    }

    /// Revokes the confirmation before starting a save that may suspend.
    @discardableResult
    func confirmAccepted(token: UUID) -> Task<Void, Never> {
        guard case let .confirming(computer, _) = step, computer.token == token, let accepted = attempt else {
            return Task {}
        }
        step = .saving(computer)
        let committing = Task {
            // The computer recorded the key this attempt attested, so store it
            // before the computer is saved and its sessions start asserting it.
            do {
                try await accepted.commitAttestation()
            } catch {
                step = .failed(Self.keyNotKept(computer.computerName))
                _ = stop()
                return
            }
            // The save callback also advances first-run setup. Its storage
            // operation deduplicates by key, even if another route saved it.
            await save(PairedComputer(peerPublicKeyHex: computer.key, name: computer.computerName))
            activity.setAwake(false)
            await endAttempt()
            step = .paired(computer)
            Haptics.play(.success)
        }
        // A caller can stop waiting, but the committed key must have a paired entry.
        return Task { await committing.value }
    }

    /// The person's No revokes this attempt's confirmation immediately.
    @discardableResult
    func confirmNotAccepted(token: UUID) -> Task<Void, Never> {
        guard case let .confirming(computer, _) = step, computer.token == token else { return Task {} }
        step = .failed("Pairing stopped. \(computer.computerName) wasn't saved on this phone.")
        return stop()
    }

    /// Back to the camera, without allowing a second action during saving.
    @discardableResult
    func scanAgain() -> Task<Void, Never> {
        guard !isSaving else { return Task {} }
        step = .scanning
        scanToken += 1
        return stop()
    }

    /// Leaving revokes every action before any network cleanup can suspend.
    @discardableResult
    func cancel() -> Task<Void, Never> {
        guard !isSaving else { return Task {} }
        step = .cancelled
        return stop()
    }

    private func stop() -> Task<Void, Never> {
        generation += 1
        scanTask?.cancel()
        scanTask = nil
        decisionTask?.cancel()
        decisionTask = nil
        pendingChoice?.resume(returning: false)
        pendingChoice = nil
        activity.endWaiting()
        activity.setAwake(false)
        let ending = attempt
        attempt = nil
        return Task {
            await ending?.discardAttestation()
            await ending?.close()
        }
    }

    private func waitForDecision(_ started: any QRPairingAttempt, computer: Computer, generation current: Int) async {
        guard current == generation else { return }
        step = .words(computer, started.words)
        activity.beginWaiting { [weak self] in
            guard let self, self.generation == current,
                  case let .words(waitingComputer, _) = self.step,
                  waitingComputer.token == computer.token else { return }
            self.step = .failed(Self.noAnswer(computer.computerName))
            self.stop()
        }
        let decision = await started.decision()
        guard current == generation else { return }
        activity.endWaiting()
        if decision == .granted, computer.proving {
            activity.setAwake(false)
            step = .checking
            do {
                try await started.commitAttestation()
            } catch {
                guard current == generation else { return }
                step = .failed(Self.keyNotKept(computer.computerName))
                _ = stop()
                return
            }
            // The old session needs to go now that the new key is stored,
            // even if the person left the pairing screen during the write.
            await reconnectAfterProof(computer.key)
            guard current == generation else { return }
            await endAttempt()
            guard current == generation else { return }
            step = .proved(computer)
            return
        }
        if decision == .granted {
            step = .confirming(computer, started.words)
            return
        }
        activity.setAwake(false)
        step = .checking
        await endAttempt()
        guard current == generation else { return }
        let name = computer.computerName
        switch decision {
        case .granted: return
        case .declined where computer.proving:
            step = .proofDeclined(computer)
        case .declined:
            step = .failed("\(name) didn't accept this phone. Look there for the reason.")
        case .expired:
            step = .failed("\(name) didn't confirm in time. Show a new code on it and scan again.")
        case .noAnswer:
            step = .failed(Self.noAnswer(name))
        case .accountDeletionPending:
            step = .refused(AccountDeletionPresentation.joinRefused)
        case .failed:
            step = .failed("Pairing with \(name) didn't finish. Show a new code on it and scan again.")
        }
    }

    /// Ends the attempt. A key it attested and nobody committed is forgotten.
    private func endAttempt() async {
        let ending = attempt
        attempt = nil
        await ending?.discardAttestation()
        await ending?.close()
    }

    nonisolated static func displayName(_ name: String) -> String {
        let visible = String(name.unicodeScalars.filter {
            !isHidden($0) && $0.properties.generalCategory != .control
        }).trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.isEmpty ? "Unnamed computer" : visible
    }

    nonisolated private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        let category = scalar.properties.generalCategory
        return scalar.properties.isDefaultIgnorableCodePoint || category == .format
            || category == .lineSeparator || category == .paragraphSeparator
    }

    nonisolated static func comparisonName(_ name: String) -> String {
        let folded = name.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter { !isHidden($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static let notOnAccount = "This code isn't from a computer on your account."
    nonisolated static let accountUnreadable = "Couldn't check your account, so this code wasn't used. Scan it again."
    nonisolated static let notAPairingCode = "This isn't a computer's pairing code."
    nonisolated static let newerCode = "This pairing code is newer than this app. Update Alfonso and scan again."
    nonisolated static let expiredCode = "This code has expired. Show a new one on the computer you're adding and scan again."
    nonisolated static let wrongTime = "Check this phone's time. It's ahead, so every code looks expired."
    nonisolated static let unreadableCode = "This pairing code couldn't be read. Show a new one on the computer you're adding and scan again."

    /// The computer accepted, but the Keychain wouldn't store the App Attest
    /// key reference, so this phone couldn't prove itself to it later.
    nonisolated static func keyNotKept(_ name: String) -> String {
        "\(name) accepted, but this phone couldn't store its App Attest key. Show a new code on \(name) and scan again."
    }

    // What the prove-the-app steps say. The command is in backticks, which
    // the screen shows as code.
    nonisolated static func proveTitle(_ name: String) -> String {
        "\(name) is already paired with this phone"
    }

    nonisolated static func phoneFingerprint(
        loadKey: @Sendable () async throws -> Data = { try await DeviceKeys.x25519PrivateKey().publicKey.rawRepresentation }
    ) async -> String? {
        guard let key = try? await loadKey(), key.count == 32 else { return nil }
        return SHA256.hash(data: key).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func attestCommand(_ fingerprint: String?) -> String {
        "ck callosum pair --qr --attest \(fingerprint ?? "<this phone's fingerprint>")"
    }

    nonisolated static func proveExplanation(_ name: String) -> String {
        "If you go on, \(name) checks again that this is the official Alfonso app."
    }

    nonisolated static let cannotProveTitle = "This device can't prove that it runs the official Alfonso app"

    nonisolated static func cannotProveExplanation(_ name: String) -> String {
        "\(name) is already paired with it, and stays paired. Only the check that this is the official app can't be done here."
    }

    nonisolated static func provedTitle(_ name: String) -> String {
        "\(name) has checked this phone"
    }

    nonisolated static let provedExplanation =
        "It knows now that this is the official Alfonso app. The two stay paired."

    nonisolated static func notRecordedTitle(_ name: String) -> String {
        "\(name) didn't confirm this phone"
    }

    nonisolated static func notRecordedHint(_ name: String, fingerprint: String?) -> String {
        "Look there for the reason. The two stay paired. To try again, run `\(attestCommand(fingerprint))` on \(name), then scan the code it shows."
    }

    nonisolated static func noAnswer(_ name: String) -> String {
        "Couldn't reach \(name). Check that it's online, show a new code on it, and scan again."
    }

    /// What the person is told about a code the library refused. The library
    /// names one reason per fault; the person only needs to know whether the
    /// scan wasn't a pairing code, came from a newer app, has expired, or
    /// can't be read.
    nonisolated static func refusalMessage(for refusal: FedPairingQR.Refusal?, scanned text: String) -> String {
        guard text.hasPrefix("ckpair:") else { return notAPairingCode }
        switch refusal {
        case .wrongPrefix:
            // `ckpair:<number>/` names a layout this build doesn't read; any
            // other text after the scheme is damage.
            let tag = text.dropFirst("ckpair:".count).prefix { $0 != "/" }
            let namesVersion = !tag.isEmpty && tag.allSatisfy { $0.isASCII && $0.isNumber }
                && text.dropFirst("ckpair:".count + tag.count).hasPrefix("/")
            return namesVersion ? newerCode : unreadableCode
        case .pastExpiry:
            return expiredCode
        default:
            return unreadableCode
        }
    }
}

extension FedPairingQR {
    /// The computer's key as the paired list stores it: 64 lowercase hex
    /// characters.
    var computerKeyHex: String {
        computerStaticPublicKey.map { String(format: "%02x", $0) }.joined()
    }

    /// The computer's name as the phone shows it. The library has already
    /// removed control and direction-changing characters from it.
    var computerName: String {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Unnamed computer" : name
    }
}
