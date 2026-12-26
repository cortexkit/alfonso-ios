import Foundation

enum CingulateWire {
    // The computer identifies the phone from its authenticated connection.
    // Vault cards reject extra chat fields. Keep the same operations together
    // for replies, where the original spelling of card keys matters.
    static let moduleOverrides = [
        FedOperation.consentListPending.rawValue: "cingulate",
        FedOperation.consentGet.rawValue: "cingulate",
        FedOperation.consentAnswer.rawValue: "cingulate",
        FedOperation.consentWatchPending.rawValue: "cingulate",
        FedOperation.consentPreviewOpen.rawValue: "cingulate",
        // Its selections are keyed by the card's own words, and its reply holds signed bytes.
        FedOperation.consentPickedGrants.rawValue: "cingulate",
        // The names in the reply about what has to be signed are keyed by id, and those that go back with the signature, too.
        // Both calls refuse a member that they don't know.
        FedOperation.permissionsPrepare.rawValue: "cingulate",
        FedOperation.fleetRecordPublish.rawValue: "cingulate",
        // The history's `agent_id` names the Fonso it's read for, and the names in its reply are keyed by Fonso id.
        FedOperation.consentHistory.rawValue: "cingulate",
        FedOperation.consentHistoryDelete.rawValue: "cingulate",
    ]
    static let operations = Set(moduleOverrides.keys)
}

/// The list revision identifies the whole pending set. Save it only after all
/// pages have been read, because page traversal is not a frozen snapshot.
struct CingulateListReply: Sendable {
    let revision: String
    let page: ElicitationListPage?
    let continuation: [String: any Sendable]?

    /// `vault` is as in `ElicitationRecord.init(wire:vault:)`.
    init(raw: Any, hidingKinds: Set<String> = CingulateClientFeatures.hiddenKinds, vault: String? = nil) throws {
        guard let object = raw as? [String: Any], let revision = object["revision"] as? String else {
            throw ManagementCallError(message: "consent list reply had no revision")
        }
        self.revision = revision
        if object["unchanged"] as? Bool == true {
            guard object["records"] == nil, object["continuation"] == nil else {
                throw ManagementCallError(message: "consent unchanged reply carried a page")
            }
            page = nil
            continuation = nil
        } else {
            page = try ElicitationReplyParser.page(from: raw, hidingKinds: hidingKinds, vault: vault)
            if let cursor = object["continuation"] {
                guard let cursor = cursor as? [String: Any] else {
                    throw ManagementCallError(message: "consent continuation was not an object")
                }
                continuation = try cursor.mapValues(Self.sendableJSON)
            } else {
                continuation = nil
            }
        }
    }

    /// Send the continuation object back with every key as received, including
    /// keys a future producer adds, without renaming any of them.
    static func sendableJSON(_ value: Any) throws -> any Sendable {
        if let object = value as? [String: Any] { return try object.mapValues(sendableJSON) }
        if let array = value as? [Any] { return try array.map(sendableJSON) }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number }
        if value is NSNull { return NSNull() }
        throw ManagementCallError(message: "consent continuation contained a non-JSON value")
    }
}

/// Lists, opened cards and the watch declare the same features. Only a device
/// can sign with the Secure Enclave, so a simulator requests ordinary cards only.
enum CingulateClientFeatures {
    private static let ordinary = [ElicitationWireKeys.featureOptionGroup, ElicitationWireKeys.featureServedTime]
    private static let deviceAnswer = ordinary + [ElicitationWireKeys.featureSecretUseApproval,
        ElicitationWireKeys.featureManifestBindingApproval, ConfigPlanCard.feature, ConfigPlanCard.filesFeature,
        FlowSecretsCard.grantsFeature]
    static let device = deviceAnswer + [ElicitationWireKeys.featureSecretUseEnvelope, SandboxEscapeCard.feature,
        SandboxEscapeCard.alwaysProgramsFeature, VaultAccessCard.feature, RecoveryPasskeyPhoneCard.feature,
        FlowSecretsCard.entryStatementsFeature, FlowSecretsCard.fleetStatementsFeature]
        + GrantAnswer.features + [ElicitationWireKeys.featureOptionPresence, ElicitationWireKeys.featureOptionGrant]
    /// The features specific to a fleet-mode `secret_use` answer.
    static let fleetSecretUseAnswer = [ElicitationWireKeys.featureSecretUseApproval,
        ElicitationWireKeys.featureSecretUseEnvelope]
    /// The computer refuses `consent.preview_open` from a simulator, so only
    /// device builds ask for cards with a temporary preview. Answers declare
    /// it only for a card that carries a preview.
    static let preview = [ElicitationWireKeys.featureTransientPreview, ElicitationWireKeys.featureTransientPreviewOnce]
    static let declared = ConfigConsentBuild.canSign ? device + preview : ordinary

    /// A card visible to this reader must remain answerable with the same
    /// features. Preserve any extra features required by the answer path.
    static func answer(adding features: [String] = []) -> [String] {
        var seen = Set(declared)
        return declared + features.filter { seen.insert($0).inserted }
    }

    static let hiddenKinds: Set<String> = {
        let gated = [VaultAccessCard.kind: VaultAccessCard.feature, RecoveryPasskeyPhoneCard.kind: RecoveryPasskeyPhoneCard.feature]
        return Set(gated.compactMap { declared.contains($0.value) ? nil : $0.key })
    }()
}

/// One item of Cingulate's card watch (`consent.watch_pending`). The phone
/// reads its type and the computer's time on its card (`ServedClock`), never
/// the card itself: every item starts a fresh read of that computer's card
/// list, so the list changes only through reads.
struct ConsentWatchNotice: Decodable, Sendable {
    let type: String

    /// Read the whole list: the first item of a watch opened without a
    /// resume point, and the item sent in place of a card too large to carry.
    static let reread = "reread"
    /// A card was created, answered, withdrawn or otherwise changed.
    static let changed = "changed"
    /// A settled card left the phone's view.
    static let removed = "removed"
    static let known: Set<String> = [reread, changed, removed]
}

/// Each call that returns cards takes the `ServedClock` of the computer it
/// goes to and sets it from the reply.
extension ManagementClient {
    func pendingConsents(ifRevision: String? = nil, continuation: [String: any Sendable]? = nil,
                         clock: ServedClock? = nil) async throws -> CingulateListReply {
        // A list read with the feature declared has its own revision token, so
        // a revision saved by a build that didn't declare it never matches.
        var params: [String: any Sendable] = [
            ElicitationWireKeys.paramClientFeatures: CingulateClientFeatures.declared,
        ]
        if let ifRevision { params["if_revision"] = ifRevision }
        if let continuation { params["continuation"] = continuation }
        let sent = clock?.moment()
        let data = try await call(method: FedOperation.consentListPending.rawValue, params: params)
        let raw = try JSONSerialization.jsonObject(with: data)
        if let clock, let sent {
            clock.set(from: (raw as? [String: Any])?[ElicitationWireKeys.listRows] as? [Any] ?? [], at: sent)
        }
        return try CingulateListReply(raw: raw, vault: vaultMemberID)
    }

    func elicitation(id: String, clock: ServedClock? = nil) async throws -> ElicitationRecord? {
        let sent = clock?.moment()
        do {
            let data = try await call(method: FedOperation.consentGet.rawValue, params: [
                ElicitationWireKeys.paramElicitationID: id,
                ElicitationWireKeys.paramClientFeatures: CingulateClientFeatures.declared,
            ])
            let raw = try JSONSerialization.jsonObject(with: data)
            if let clock, let sent { clock.set(from: [raw], at: sent) }
            if let object = raw as? [String: Any], !ElicitationRecord.hasGrantBatchMarker(object),
               object[ElicitationWireKeys.kind] as? String == RecoveryPasskeyPhoneCard.kind,
               CingulateClientFeatures.hiddenKinds.contains(RecoveryPasskeyPhoneCard.kind) { return nil }
            return try ElicitationRecord(wire: raw, vault: vaultMemberID)
        } catch where error.managementCode == "elicitation_not_found" {
            return nil
        }
    }

    /// Answers one card. A vault-approved allow carries the exact envelope
    /// bytes already accepted by the vault. A fleet-mode `secret_use` allow
    /// carries the envelope this phone signed and its `signature`, which
    /// Cingulate keeps for the vault to read. A settings-change approval
    /// carries its signed statement and signature, exactly as signed. A yes to
    /// an ordinary card with a permission behind it carries `approval`.
    /// An approve of a card with a temporary preview carries `previewChallenge`,
    /// the challenge this device's open of its text returned.
    ///
    /// Sent as a tracked call: a failed call throws
    /// `ManagementTrackedCallError`, which carries the transport's effect id
    /// when the transport assigned one, so a lost reply can then be read later
    /// with `settledMutation` and `ElicitationReplyParser.answerOutcome(data:)`
    /// instead of being guessed at or sent again.
    func answerElicitation(
        id: String, choiceID: String, envelope: Data? = nil, signature: Data? = nil,
        signed: ConfigConsentSignedAnswer? = nil, expectedRound: UInt64? = nil, features: [String]? = nil,
        inputs: [SealedTextAnswer]? = nil,
        presenceVerified: Bool = false, includeWorktrees: Bool? = nil, picks: ElicitationPicksAnswer? = nil,
        previewChallenge: String? = nil, approval: ChoiceApproval? = nil,
        clock: ServedClock? = nil, dispatchAllowed: (@Sendable () -> Bool)? = nil
    ) async throws -> ElicitationAnswerOutcome {
        // What a signature on an ordinary card adds. The answer's own members always win.
        var params: [String: any Sendable] = approval?.members ?? [:]
        params.merge([
            ElicitationWireKeys.paramElicitationID: id,
            ElicitationWireKeys.paramChoiceID: choiceID,
        ]) { $1 }
        if let features { params[ElicitationWireKeys.paramClientFeatures] = features }
        if let envelope { params[ElicitationWireKeys.paramEnvelope] = Base64URL.encode(envelope) }
        if let signature { params[ElicitationWireKeys.paramSignature] = Base64URL.encode(signature) }
        if let expectedRound { params[ElicitationWireKeys.paramExpectedRound] = expectedRound }
        if let inputs { params["inputs"] = inputs.map(\.wire) }
        if let picks {
            params["selections"] = picks.selections
            params[ElicitationWireKeys.picksDigest] = picks.digest
        }
        if presenceVerified { params[ElicitationWireKeys.paramUserPresence] = "verified" }
        if let includeWorktrees { params[ElicitationWireKeys.paramIncludeWorktrees] = includeWorktrees }
        if let previewChallenge { params[ElicitationWireKeys.paramPreviewChallenge] = previewChallenge }
        if let signed {
            params["statement"] = Base64URL.encode(signed.statement)
            params["signature_b64url"] = Base64URL.encode(signed.signature)
        }
        return try await submitAnswer(params, clock: clock, dispatchAllowed: dispatchAllowed)
    }

    /// What stands behind these ticks (`consent.picked_grants`). The computer checks them as it checks those of an answer,
    /// and stores nothing. Returns the reply as it came, for SignedKit.
    func pickedGrants(id: String, picks: ElicitationPicksAnswer) async throws -> Data {
        try await call(method: FedOperation.consentPickedGrants.rawValue, params: [
            ElicitationWireKeys.paramElicitationID: id,
            ElicitationWireKeys.picksDigest: picks.digest,
            "selections": picks.selections,
            ElicitationWireKeys.paramClientFeatures: CingulateClientFeatures.answer(adding: [ElicitationWireKeys.featureOptionGrant]),
        ])
    }

    /// Approvals accepts only the choice, card ID, features and, on Approve,
    /// the card's one signature. Other cards' answer fields would invalidate it.
    func answerGrant(id: String, answer: GrantAnswer, clock: ServedClock? = nil,
                     dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> ElicitationAnswerOutcome {
        var params = answer.params
        params[ElicitationWireKeys.paramElicitationID] = id
        return try await submitAnswer(params, clock: clock, dispatchAllowed: dispatchAllowed)
    }

    /// Sends the card's one signature. The vault has already granted any
    /// connections, so its envelope isn't sent here.
    func answerFlowInstallGrants(id: String, answer: FlowInstallGrantsAnswer, clock: ServedClock? = nil,
                                 dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> ElicitationAnswerOutcome {
        var params = answer.params
        params[ElicitationWireKeys.paramElicitationID] = id
        return try await submitAnswer(params, clock: clock, dispatchAllowed: dispatchAllowed)
    }

    private func submitAnswer(_ params: [String: any Sendable], clock: ServedClock?,
                              dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ElicitationAnswerOutcome {
        var params = params
        params[ElicitationWireKeys.paramClientFeatures] = CingulateClientFeatures.answer(
            adding: params[ElicitationWireKeys.paramClientFeatures] as? [String] ?? [])
        let sent = clock?.moment()
        let reply = try await callTracked(method: FedOperation.consentAnswer.rawValue, params: params, dispatchAllowed: dispatchAllowed)
        if let clock, let sent { ElicitationReplyParser.set(clock, fromAnswer: reply.body, sentAt: sent) }
        return try ElicitationReplyParser.answerOutcome(data: reply.body, vault: vaultMemberID)
    }
}

extension ElicitationReplyParser {
    /// Reads a `consent.answer` reply's bytes, as it came back or as the
    /// transport recorded it after the connection lost it.
    static func answerOutcome(data: Data, vault: String? = nil) throws -> ElicitationAnswerOutcome {
        try answerOutcome(from: JSONSerialization.jsonObject(with: data), vault: vault)
    }

    /// Sets the computer's clock from the card in its `consent.answer` reply.
    /// Only for a reply that came back to its own call: one the transport
    /// recorded can be read long after it was sent.
    static func set(_ clock: ServedClock, fromAnswer data: Data, sentAt sent: ServedClock.Moment) {
        let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let card = reply?[ElicitationWireKeys.replyRecord] { clock.set(from: [card], at: sent) }
    }
}
