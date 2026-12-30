import Foundation
@testable import Alfonso
@testable import AlfonsoBase

/// A conversation screen owns the outbox it was initialized with. Give it a
/// temporary set of app stores because its initializer doesn't take an outbox.
@MainActor
func makeIsolatedConversationScreen(_ make: () -> ConversationScreenController) -> ConversationScreenController {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("conversation-screen-\(UUID())", isDirectory: true)
    return StoresInUse.$injected.withValue(StoresInUse()) {
        AppStores.use(AppStores(temporaryFolder: folder))
        return make()
    }
}
