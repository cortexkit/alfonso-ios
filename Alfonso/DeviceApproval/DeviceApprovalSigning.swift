import Foundation
import SubcFed

/// Creates the phone's action key and signs device-approval decisions.
///
/// Production signs in the Secure Enclave through SubcFed, which builds the
/// R, A, D and M transcripts from the checked challenge, asks for Face ID or
/// the passcode with a fresh authentication context for every signature, and
/// normalizes each signature to low-S. The protocol exists because the
/// simulator has no Secure Enclave: tests sign with a software P-256 key
/// instead.
protocol DeviceApprovalSigning: Sendable {
    /// Makes a new action key. Called only when this phone holds none.
    func createActionKey() throws -> DeviceApprovalActionKey

    /// Restores a saved reference without signing or asking for user presence.
    func restoreActionKey(dataRepresentation: Data) throws -> DeviceApprovalActionKey

    /// Signs one decision and returns the request SubcFed built from it.
    /// Each action-key signature asks for user presence once; registration
    /// also signs with the phone's existing Ed25519 companion key, which asks
    /// for nothing.
    func sign(_ decision: DeviceApprovalDecision, actionKeyData: Data, reason: String) async throws
        -> DeviceApprovalDecisionRequest
}

/// Signs with the Secure Enclave action key and the Keychain companion key.
struct SecureEnclaveDeviceApprovalSigner: DeviceApprovalSigning {
    func createActionKey() throws -> DeviceApprovalActionKey {
        try DeviceApprovalActionSigner.createKey()
    }

    func restoreActionKey(dataRepresentation: Data) throws -> DeviceApprovalActionKey {
        try DeviceApprovalActionKey(dataRepresentation: dataRepresentation)
    }

    func sign(_ decision: DeviceApprovalDecision, actionKeyData: Data, reason: String) async throws
        -> DeviceApprovalDecisionRequest
    {
        // The companion key is the Ed25519 key this phone enrolled with
        // (`DeviceKeys`); only registration signs with it.
        try await DeviceApprovalRequests.sign(
            decision,
            credentials: DeviceApprovalSigningCredentials(
                actionKeyData: actionKeyData, companionKeyStore: AppStores.current.keychain.phoneKeys()),
            reason: reason)
    }
}

/// The app's words for each Face ID or passcode prompt. A computer name comes
/// from the page the person agreed to, not from the signing challenge.
enum DeviceApprovalPromptReason {
    static let approve = String(localized: .DeviceApproval.reasonApprove)
    static let cancel = String(localized: .DeviceApproval.reasonCancel)
    static let authorizeRemoval = String(localized: .DeviceApproval.reasonRemove)
    static let replaceToken = String(localized: .DeviceApproval.reasonReplaceToken)
    static let cancelRemoval = String(localized: .DeviceApproval.reasonKeep)
    static let vetoMerge = String(localized: .DeviceApproval.reasonStopMerge)
    static let removeThisPhone = String(localized: .DeviceApproval.reasonRemoveThis)
    static func removeComputer(_ name: String) -> String {
        String(localized: .DeviceApproval.reasonRemoveComputer(name: VisibleCodes.display(name)))
    }
    static let register = String(localized: .DeviceApproval.reasonSetUp)
}
