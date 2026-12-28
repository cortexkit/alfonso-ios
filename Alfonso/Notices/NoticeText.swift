import Foundation
import SignedKit

/// The texts of a notice in the app's language, for its row and for its alert. The app and the notification extension both have this file.
///
/// A computer files a notice in English and calls itself "this computer" in it. That's wrong on a phone, so this phone's name for the
/// computer stands there. The texts come from the words that the notice brought along. Without them, from an older computer, or with some
/// that can't all be read, there is nothing here and the notice stays as it came.
struct NoticeText: Equatable {
    /// Nil where somebody's own words stand, which stay as they came.
    let title: String?
    let body: String?
    /// How it ended, once it's over.
    let resolution: String?

    /// - Parameters:
    ///   - notice: The JSON object with `title`, `body`, `resolution` and `words` as they came.
    ///   - senderKind: Whose notice it is. A Fonso's or an automation's has no words of CortexKit.
    ///   - computer: What this phone calls the computer that sent it, or nil without a name.
    init?(_ notice: Data, senderKind: String, senderID: String, computer: String?, languages: [String]) {
        // The id of the part of CortexKit that wrote it.
        let module: String
        switch senderKind {
        case "system": module = "prefrontal"
        case "module": module = senderID
        default: return nil
        }
        guard let words = NoticeWords.read(notice, module: module, computer: computer, languages: languages) else { return nil }
        func text(_ paragraphs: [NoticeWords.Paragraph]) -> String {
            paragraphs.map { $0.map { CauseText().string($0) }.joined(separator: "\n") }.joined(separator: "\n\n")
        }
        title = words.title.map(text)
        body = words.body.map(text)
        resolution = words.resolution.map(text)
    }
}
