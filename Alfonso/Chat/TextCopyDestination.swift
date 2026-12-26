import UIKit

/// Copy actions use the system pasteboard unless a caller supplies a private one.
@MainActor
struct TextCopyDestination {
    let pasteboard: UIPasteboard

    init(pasteboard: UIPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    func copy(_ text: String) {
        pasteboard.string = text
    }
}
