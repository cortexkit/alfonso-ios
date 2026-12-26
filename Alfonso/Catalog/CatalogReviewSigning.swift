import Foundation
import Observation
import SignedKit

// Ticks in the review of an installation can allow something on all computers of the person. The computer that installs says
// which permissions stand behind them, the person reads the library's sentences about them, and one check signs them all. The
// signed permissions then go with the installation.

/// What the computer says stands behind these ticks of this review, and no others.
struct PickedReviewGrants: BehindTicks {
    let review: CatalogReview.Identity
    let selections: [String: [String]]
    let read: ReviewGrants

    var grants: ChoiceGrants { read.grants }
    var count: Int { grants.all.count }

    /// `reply` is the answer of `catalog.review_picked_grants` as it came. Throws if anything in it isn't clear or belongs to another
    /// review or other ticks.
    init(reply: Data, on review: CatalogReview, selections: [String: [String]]) throws(Refusal) {
        guard let promises = review.promises else { throw .badRequest(part: "review") }
        read = try ReviewGrants(picked: reply, on: promises.read, ticked: ChoiceGrants.Ticked.all(selections),
                                place: .init(thisComputer: nil, fonsos: .judgedByApp))
        self.review = review.identity
        self.selections = selections
    }

    static func == (one: Self, other: Self) -> Bool {
        one.review == other.review && one.selections == other.selections && (try? one.read.isSame(as: other.read)) == true
    }

    /// The most bytes that the call that installs can have with all of it.
    var callSize: Int {
        let empty = grants.all.map { SignedReviewGrants.Container(section: $0.behind, grantID: String(repeating: "0", count: 32), container: "") }
        let around = CatalogReviewRequest.Apply(reviewID: review.id, digest: review.digest, selections: selections, signed: empty).params
        guard let bytes = try? JSONSerialization.data(withJSONObject: around) else { return .max }
        return bytes.count + read.containersSize
    }

    /// The first moment at which it can't be signed any more. The end of a delivery still counts, a permission's own doesn't.
    var cutoffMs: Int64 {
        grants.all.compactMap(\.grant).flatMap(\.permission.records).map(\.cutoffMs).min() ?? 0
    }
}

extension ChoiceGrants.Ticked {
    static func all(_ selections: [String: [String]]) -> [Self] {
        selections.sorted { $0.key < $1.key }.map { .init(key: $0.key, options: $0.value) }
    }
}

extension CatalogReview {
    /// To how many permissions these ticks lead. With none they need no signature.
    func permissions(behind selections: [String: [String]]) throws(Refusal) -> Int {
        try promises?.read.permissions(ChoiceGrants.Ticked.all(selections)) ?? 0
    }

    /// The ticked Fonsos for whom this section promises nothing. What they're allowed counts on the computer that installs alone.
    func allowedOnlyHere(_ votes: [String], in section: PickSection) -> Set<String> {
        guard section.kind == .alfonso else { return [] }
        let promised = promises?.read.sections.first { $0.key == section.key }?.options ?? []
        return Set(votes).subtracting(promised)
    }

    /// Whether the computer asks the person once more after they've signed. It does for everything that isn't certified as
    /// CortexKit's own.
    var asksOnceMore: Bool { packages.contains { $0.publisher?.firstParty != true } }
}

/// Signed permissions for exactly one review and its ticks. They live in memory until the installation has gone out.
struct SignedReviewGrants: Sendable {
    struct Container: Equatable, Sendable {
        let section: String
        let grantID: String
        /// The signed record, base64url.
        let container: String

        var params: [String: any Sendable] { ["section": section, "grant_id": grantID, "container_b64url": container] }
    }

    let review: CatalogReview.Identity
    let selections: [String: [String]]
    /// In the order of the computer's answer.
    let containers: [Container]
    let cutoffMs: Int64

    /// Nil unless `signature` is one over these bytes by the key that they name.
    init?(_ picked: PickedReviewGrants, _ toSign: RecordsToSign, signature: Data, publicKey: Data) {
        let behind = picked.grants.all
        guard let signed = try? toSign.publish(signature: signature, publicKey: publicKey), !behind.isEmpty,
              signed.containers.count == behind.count,
              signed.ids == behind.compactMap({ $0.grant?.permission.records.first?.grantID }) else { return nil }
        review = picked.review
        selections = picked.selections
        containers = behind.indices.map { .init(section: behind[$0].behind, grantID: signed.ids[$0], container: signed.containers[$0]) }
        cutoffMs = picked.cutoffMs
    }
}

/// Everything that one yes on the page of a review signs, as it stood there when the button was drawn.
struct ReviewToSign: Equatable {
    /// The page that was drawn. Another review or another tick makes another one.
    let displayed: UUID
    let picked: PickedReviewGrants
}

/// What stands behind the ticks of an open review: the question to the computer, and the one signature.
@MainActor @Observable
final class CatalogReviewSigning {
    /// As long as a card waits before it asks, so that several ticks in a row are one question.
    static let pause: Duration = .milliseconds(300)

    @ObservationIgnored let keys: PermissionSigningKeys
    @ObservationIgnored private let nowMs: @MainActor () -> Int64
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    private(set) var review = TicksReview<PickedReviewGrants>()
    /// The system asks the person who they are.
    private(set) var isVerifying = false
    /// Why nothing was signed at the last press, or what has changed since.
    private(set) var problem: String?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var question = UUID()

    init(keys: PermissionSigningKeys, nowMs: @escaping @MainActor () -> Int64,
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.keys = keys
        self.nowMs = nowMs
        self.sleep = sleep
    }

    isolated deinit { reading?.cancel() }

    /// Lets go of everything about the ticks and of the last press. A signature that is still being made then counts for nothing.
    func clear() {
        reading?.cancel()
        reading = nil
        question = UUID()
        if review.ticks != .nothing { review.ticks = .nothing }
        if problem != nil { problem = nil }
    }

    func say(_ line: String) { problem = line }

    func open(_ grants: [ChoiceGrants.Grant]) { review.open(grants) }

    /// Asks the computer what these ticks allow. Until it has answered for exactly them, nothing can be signed. `refused` hears a
    /// refusal that is about the review itself.
    func read(_ review: CatalogReview, selections: [String: [String]], after pause: Duration?, from client: any ManagementClient,
              refused: @escaping @MainActor (CatalogReviewRefusal) -> Void) {
        clear()
        let question = question
        self.review.ticks = .reading
        reading = Task { [weak self, sleep] in
            if let pause { do { try await sleep(pause) } catch { return } }
            guard !Task.isCancelled else { return }
            let reply: Result<Data, any Error>
            do {
                reply = .success(try await CatalogReviewClient(management: client)
                    .read(CatalogReviewRequest.pickedGrants(review.identity, selections: selections)))
            } catch { reply = .failure(error) }
            // Another tick has asked its own question.
            guard let self, !Task.isCancelled, self.question == question else { return }
            reading = nil
            switch reply {
            case let .success(body):
                if let picked = try? PickedReviewGrants(reply: body, on: review, selections: selections) {
                    self.review.ticks = .read(picked)
                } else { self.review.ticks = .unreadable }
            case let .failure(error):
                self.review.ticks = .failed
                if let refusal = CatalogReviewRefusal(error), refusal.isAboutTheReview { refused(refusal) }
            }
        }
    }

    /// Why this can't be signed on this phone now, or nil if it can.
    func blocker(_ picked: PickedReviewGrants, computerID: String) -> ChoiceBlocker? {
        guard picked.count <= ChoiceGrants.mostPicked, picked.callSize <= CatalogReviewRequest.Apply.mostBytes else { return .tooMany }
        guard picked.count < 2 || picked.read.takesAList else { return .computerTooOld }
        guard let state = try? picked.read.timing(nowMs: nowMs(), clock: .phone).state else { return .unreadable }
        guard state == .open else { return .time(state) }
        guard keys.hasPasscode() else { return .noPasscode }
        return keys.registry.registration(computerID: computerID) == nil ? .keyNotKnown : nil
    }

    /// Brings this phone's key to the computer again, because the person asks for it.
    func registerKey(computerID: String, client: any ManagementClient) async {
        await keys.registry.sessionReady(computerID: computerID, client: client)
    }

    /// A signature, and whether its key is still the one that the computer knows.
    struct Signed: Sendable {
        let grants: SignedReviewGrants
        let isKeyCurrent: @Sendable () -> Bool
    }

    /// Asks the person who they are and signs with that. `stillAsks` says whether the page still shows exactly this: before they're
    /// asked it also has to be in front. Nil if nothing was signed, and then `problem` says why.
    func sign(_ picked: PickedReviewGrants, reason: String, computerID: String, client: any ManagementClient,
              isInFront: @MainActor () -> Bool, stillAsks: @MainActor () -> Bool) async -> Signed? {
        guard !isVerifying else { return nil }
        problem = nil
        isVerifying = true
        defer { isVerifying = false }
        let registry = keys.registry
        // Made before the person is asked, from what is on the page.
        guard let registration = await registry.current(computerID: computerID, client: client),
              let validity = registry.validity(for: registration, computerID: computerID),
              let session = client as? any GrantBatchSessionSnapshot, session.presenceSessionSerial() == registration.session,
              let signer = registry.signer(for: registration), let publicKey = try? signer.publicKeyX963(),
              let toSign = try? picked.read.prepare(nowMs: nowMs(), clock: .phone, key: registration.keyFingerprint) else {
            problem = PermissionSigningWords.keyFailed
            return nil
        }
        // Nobody is asked about a page that has gone or changed meanwhile.
        guard !Task.isCancelled, stillAsks(), isInFront() else { return nil }
        let signature: Data
        do { signature = try await signer.sign(toSign.bytes, reason: reason) } catch {
            if case .signingKeyUnavailable(.authenticationRefused) = error {
                problem = VerificationWords.incomplete
            } else { problem = PermissionSigningWords.keyFailed }
            return nil
        }
        // The check can have taken minutes. What was signed counts only if the page still says the same, for the same key and in time.
        let isSameKey = await registry.current(computerID: computerID, client: client) == registration
        guard !Task.isCancelled, isSameKey, validity.isValid, stillAsks() else {
            problem = PermissionSigningWords.changed
            return nil
        }
        guard let signed = SignedReviewGrants(picked, toSign, signature: signature, publicKey: publicKey) else {
            problem = PermissionSigningWords.keyFailed
            return nil
        }
        return Signed(grants: signed) { validity.isValid && session.presenceSessionSerial() == registration.session }
    }
}

extension CatalogReviewRefusal {
    /// The review isn't the one any more that is on the page, so asking about its ticks again can't help.
    var isAboutTheReview: Bool { CatalogReviewReadFailure.refused(self).invalidatesReview }
}
