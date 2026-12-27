import Foundation
import SignedKit

/// The one sentence about a trouble in a row of a list. What the person can do stands on the page behind the row.
struct TroubleLine {
    let text: String
    /// The same for VoiceOver.
    let spoken: NSAttributedString

    /// `lead` is what the row says before the sentence, such as "Last reading 3 h ago".
    init(_ trouble: Trouble, after lead: String? = nil, text: CauseText = CauseText()) {
        let line = NSMutableAttributedString(string: lead.map { "\($0) · " } ?? "")
        line.append(text.attributed(trouble.short))
        spoken = line
        self.text = line.string
    }
}
