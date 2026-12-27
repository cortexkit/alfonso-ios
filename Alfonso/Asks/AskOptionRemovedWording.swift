import Foundation

extension AskOptionRemovedError: LocalizedError {
    var errorDescription: String? { String(localized: .Asks.askOptionRemoved) }
}
