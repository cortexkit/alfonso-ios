import Foundation

/// What a computer's page says while that computer takes over from a lost one, and what is left to do afterwards.
///
/// Every sentence comes finished, in the person's language, from the Rust rules that all Alfonso apps share (SignedKit). The page
/// decides only where it stands.
struct ComputerReturn: Equatable {
    /// The restore itself. It's nil once only the list of what is left remains.
    struct Run: Equatable {
        let heading: String
        /// What it does at the moment, why it stopped, or what has already changed.
        let lines: [String]
        /// Where the person goes on with it. The phone itself has no button for that.
        let wayOn: String?
        /// How far the download is, from 0 to 1. It's nil when there's nothing to measure, and then there's no bar.
        let progress: Double?
        /// It doesn't go on by itself.
        let hasStopped: Bool
        /// What the sheet says above the parts.
        let partsLead: String?
        let parts: [Part]
    }

    struct Part: Equatable, Identifiable {
        let id: String
        let name: String
        /// Nil for a state this version of the app doesn't know. The part is listed all the same.
        let state: String?
        let isBack: Bool
        /// The bytes so far, or why it stays behind.
        let detail: String?
    }

    struct Task: Equatable, Identifiable {
        let id: String
        let title: String
        let isDone: Bool
        /// A tick is on its way or can't be changed any more.
        let canTick: Bool
        /// Where in this app the person can do it.
        let place: TroublePlace?
        /// Goes back to the rules with a tick. It counts only for the list that the person sees.
        var key: UInt64?
    }

    let run: Run?
    /// The heading of the list below, such as "What's left to do".
    let tasksTitle: String
    let tasks: [Task]
    /// Why the computer didn't take the last tick, which has gone back to what it was.
    let refusedTick: String?
}
