import UIKit

/// Copy actions use the system pasteboard unless a caller supplies a private one.
@MainActor
package struct TextCopyDestination {
    package let pasteboard: UIPasteboard

    package init(pasteboard: UIPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    package func copy(_ text: String) {
        pasteboard.string = text
    }
}
