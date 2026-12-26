import Foundation

/// What the app says when something can't change because its Fonso is moving
/// to another computer or has moved there. A refusal because of it means that
/// nothing was saved. Most moves take well under a minute, but one to a
/// computer that is off waits until that computer is there.
enum FonsoMoveWords {
    static func moving(_ name: String?) -> String {
        "\(named(name)) is moving to another computer. Try again once the move is done."
    }

    /// The Fonso's line on its pages.
    static func state(_ move: AgentComputerMove) -> String {
        move.waits ? "Waiting for \(move.computer ?? "the other computer")" : "Moving to \(move.computer ?? "another computer")"
    }

    static func sentence(_ move: AgentComputerMove, of name: String) -> String {
        let moving = "\(name) is moving to \(move.computer ?? "another computer")"
        return move.waits ? "\(moving), which hasn't taken over yet." : "\(moving)."
    }

    static func moved(_ name: String?) -> String {
        "\(named(name)) has moved to another computer."
    }

    /// `undone` says what didn't happen, as the end of a sentence without its
    /// full stop, such as "your answer wasn't recorded".
    static func moving(_ name: String?, undone: String) -> String {
        "\(named(name)) is moving to another computer, so \(undone). Try again once the move is done."
    }

    /// For a question its computer no longer has, while another computer that
    /// may have it can't be read.
    static func mayHaveMoved(_ name: String?, undone: String) -> String {
        "\(named(name)) may have moved to a computer that can't be reached right now. "
            + "\(undone.prefix(1).uppercased() + undone.dropFirst())."
    }

    private static func named(_ name: String?) -> String {
        guard let name, !name.isEmpty else { return "The Fonso" }
        return name
    }
}
