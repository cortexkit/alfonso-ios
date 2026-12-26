import Foundation

/// Waiting for the computer's catalog to offer an operation again.
///
/// A module that restarts leaves the catalog for a moment and can come back
/// with its operations one after another. A call the person starts in that
/// moment waits for the next catalog instead of failing at once.
enum CatalogWait {
    /// The longest a person's request waits for the catalog.
    static let window: Duration = .seconds(10)

    /// The first answer of `find`, asked now and again at every change, or
    /// nil once `expiry` returns or the changes end.
    static func first<T: Sendable>(
        in changes: AsyncStream<Void>, until expiry: @escaping @MainActor @Sendable () async -> Void,
        find: @escaping @Sendable () async -> T?
    ) async -> T? {
        if let value = await find() { return value }
        return await withTaskGroup(of: T?.self) { group in
            group.addTask {
                for await _ in changes {
                    if let value = await find() { return value }
                }
                return nil
            }
            group.addTask {
                await expiry()
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }
}
