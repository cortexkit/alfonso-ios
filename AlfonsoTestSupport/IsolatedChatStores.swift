import Foundation
@testable import Alfonso
@testable import AlfonsoBase

/// A navigation controller makes its own chat, so swap the default stores while it does.
@MainActor
func withIsolatedChatStores<T>(_ make: () -> T) -> T {
    StoresInUse.$injected.withValue(StoresInUse()) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        AppStores.use(AppStores(temporaryFolder: folder))
        return make()
    }
}
