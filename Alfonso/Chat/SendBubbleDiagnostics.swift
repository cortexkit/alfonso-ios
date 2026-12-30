import Observation
import UIKit

/// How soon the latest message sent here showed its bubble, retained only
/// for this launch so a phone can explain a delay without a debugger or logs.
@MainActor
@Observable
final class SendBubbleDiagnostics {
    struct Sample: Equatable {
        let id: String
        var milliseconds: Double?
    }

    static let shared = SendBubbleDiagnostics()
    private(set) var latest: Sample?

    func begin(id: String) {
        latest = Sample(id: id)
    }

    func bubbleBecameVisible(id: String, milliseconds: Double) {
        guard latest?.id == id else { return }
        latest?.milliseconds = milliseconds
    }
}
