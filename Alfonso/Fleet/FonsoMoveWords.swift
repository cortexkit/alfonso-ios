import Foundation

/// What the app says when something can't change because its Fonso is moving
/// to another computer or has moved there. A refusal because of it means that
/// nothing was saved. Most moves take well under a minute, but one to a
/// computer that is off waits until that computer is there.
enum FonsoMoveWords {
    static func moving(_ name: String?) -> String {
        String(localized: .Fleet.fonsoMoving(name: named(name)))
    }

    /// The Fonso's line on its pages.
    static func state(_ move: AgentComputerMove) -> String {
        move.waits ? String(localized: .Fleet.fonsoWaitsFor(computer: move.computer)) : String(localized: .Fleet.fonsoMovingTo(computer: move.computer))
    }

    static func sentence(_ move: AgentComputerMove, of name: String) -> String {
        move.waits ? String(localized: .Fleet.fonsoMoveNotTaken(name: name, computer: move.computer))
            : String(localized: .Fleet.fonsoIsMovingTo(name: name, computer: move.computer))
    }

    static func moved(_ name: String?) -> String {
        String(localized: .Fleet.fonsoMoved(name: named(name)))
    }

    private static func named(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        return name
    }
}
