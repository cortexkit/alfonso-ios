import Foundation

extension AppStores {
    /// The signed answers that a vault hasn't settled yet.
    var vaultAnswers: VaultAnswerStore { VaultAnswerStore(folder: places.vaultAnswers) }
}
