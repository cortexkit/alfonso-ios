import Foundation
import UIKit

/// Whether a scroll view on screen follows a finger or decelerates, and a way
/// to wait until none does.
///
/// UIKit runs the main run loop in its tracking mode for exactly that time: a
/// dock being scrubbed or flicked, a pager being swiped, a board or chat being
/// scrolled. Work that redraws something off to the side, or something about
/// to be replaced, waits for the loop's default mode instead, so it never
/// takes a frame from the scroll. Measured on the home screen: a chat redraw
/// or the agent list's refresh took 20 to 120 ms of the main thread, and each
/// one that landed during a scrub of the dock made it stutter.
@MainActor
enum ScrollQuiet {
    /// Whether a scroll view follows a finger or decelerates now.
    static var isScrolling: Bool { RunLoop.main.currentMode == .tracking }

    /// Returns at once when nothing scrolls; otherwise once the scroll stops,
    /// when the main run loop next runs in its default mode.
    static func wait() async {
        guard isScrolling else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            RunLoop.main.perform(inModes: [.default]) { continuation.resume() }
        }
    }
}
