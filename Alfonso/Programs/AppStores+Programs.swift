import Foundation

extension AppStores {
    /// The programs each computer has or can install (`ComputerPrograms.shared`), by the computer's key.
    @MainActor var computerPrograms: [String: ComputerPrograms] {
        get { mainStore { ByComputer<ComputerPrograms>() }.values }
        set { mainStore { ByComputer<ComputerPrograms>() }.values = newValue }
    }
}
