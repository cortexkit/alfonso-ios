import Foundation
import SignedKit

/// Reasons that came through the shared rules. The rules have a sentence for what isn't known or didn't work. The reason that a computer
/// sent with it they pass on as it came, and here it's put into words.
extension TroubleNote {
    /// One for each reason that has words here. Each stands below the sentence that it explains.
    /// - Parameters:
    ///   - changes: Whether they are about something that the person wanted to change.
    ///   - naming: Whether each begins with its computer. Without a word that's so when several stand together.
    static func of(_ reasons: [PermissionRules.Reason], changes: Bool = false, naming: Bool? = nil) -> [TroubleNote] {
        let named = naming ?? (reasons.count > 1)
        return reasons.compactMap {
            of($0.causes, module: $0.module ?? PermissionNotes.module, on: $0.computer, changes: changes, lead: named ? "\($0.computer) · " : nil)
        }
    }

    /// Nil without a reason, or with one that this version has no words for: the rules' own sentence says as much then.
    /// - Parameter causes: The JSON list `causes` of an answer.
    static func of(_ causes: String?, module: String, on computer: String, changes: Bool, lead: String? = nil) -> TroubleNote? {
        guard let causes else { return nil }
        let note = TroubleNote("", .init(causes: .init(object: Data(#"{"causes":\#(causes)}"#.utf8)), module: module, computer: computer,
                                         changes: changes, lead: lead))
        return note.trouble()?.first.isKnown == true ? note : nil
    }
}
