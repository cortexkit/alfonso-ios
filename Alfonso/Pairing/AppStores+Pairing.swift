import Foundation

extension AppStores {
    @MainActor var spentPairingCodes: SpentPairingCodes { mainStore { SpentPairingCodes(defaults: settings) } }
}
