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

/// The fixed text iOS shows with each Face ID or passcode prompt. Always the
/// app's own words for the action, never a device name or anything else the
/// service sent, so nobody can put words in the prompt.
enum DeviceApprovalPromptReason {
    static let approve = "Approve the new device"
    static let cancel = "Cancel the device request"
    static let authorizeRemoval = "Remove the device now"
    static let replaceToken = "Replace the device's access token"
    static let cancelRemoval = "Cancel the device removal"
    static let vetoMerge = "Stop the account merge"
    static let removeThisPhone = "Remove this phone from your account"
    static let register = "Set up approvals on this phone"
}
