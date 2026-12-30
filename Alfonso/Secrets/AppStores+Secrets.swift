import Foundation

extension AppStores {
    /// The signed answers that a vault hasn't settled yet.
    var vaultAnswers: VaultAnswerStore { VaultAnswerStore(folder: places.vaultAnswers) }
    /// The recovery keys that this phone has said yes to and whose end it doesn't know yet.
    var recoveryKeys: RecoveryKeyLog { RecoveryKeyLog(folder: places.recoveryKeys) }
}
