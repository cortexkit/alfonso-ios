import Foundation
import SignedKit
import SubcFed
import UIKit

/// What a page says when something didn't work: its own sentence, or in its place the reason that a part of CortexKit gives.
///
/// Whoever sends the request keeps this. The page asks for the words each time it draws, so they follow the language.
struct TroubleNote: Equatable, Sendable {
    /// The page's own sentence. It stands there when the computer gives no reason, or none that can be read.
    let text: String
    private(set) var reason: Reason?

    struct Reason: Equatable, Sendable {
        let causes: Trouble.Causes
        /// The id of the part of CortexKit that has answered.
        let module: String
        /// What this phone calls the computer that it's about.
        let computer: String?
        /// Whether the request could change something.
        var changes = false
        /// What stands before the reason on the same line, with the space or mark after it: what became of the request, or which
        /// computer it's about where the page is about several. A reason only says why.
        var lead: String?
        /// What the page itself still has to say after the reason.
        var tail: String?
        var names = CauseWords.Names()
    }

    init(_ text: String, _ reason: Reason? = nil) { (self.text, self.reason) = (text, reason) }

    /// Nil when the page's own sentence stands.
    func trouble(languages: [String] = Bundle.main.preferredLocalizations) -> Trouble? {
        reason.flatMap {
            Trouble($0.causes, module: $0.module, on: $0.computer, changes: $0.changes, names: $0.names, languages: languages)
        }
    }

    /// One text for a row with room for no more: the short sentence, or the page's own.
    var short: String { trouble().map { (reason?.lead ?? "") + CauseText().string($0.short) } ?? text }

    /// Draws the reason in the page's font and color, or the page's own sentence as `own` draws it.
    /// - Parameter places: Which places of the app the page can open. A reason has no button for any other place.
    @MainActor
    func box(_ style: UIFont.TextStyle, _ color: UIColor, weight: UIFont.Weight = .regular, isCentered: Bool = false,
             width: CGFloat, category: UIContentSizeCategory, places: [TroublePlace: () -> Void] = [:],
             own: (String) -> MenuBox) -> MenuBox {
        guard let trouble = trouble() else { return own(text) }
        let go = trouble.first.step?.place.flatMap { places[$0] }
        let box = TroubleView.box(trouble, look: .line(style, color, weight, isCentered: isCentered), after: reason?.lead, width: width,
                                  category: category, open: go.map { go in { _ in go() } })
        return reason?.tail.map { MenuBox.column([box, own($0)], gap: 4, centered: isCentered, width: width) } ?? box
    }
}

extension Trouble.Causes {
    /// The member `causes` of an object that was read already. Nil when it has none.
    init?(in object: [String: Any]?, message: String? = nil) {
        guard let causes = object?["causes"], JSONSerialization.isValidJSONObject(["causes": causes]),
              let data = try? JSONSerialization.data(withJSONObject: ["causes": causes]) else { return nil }
        self.init(object: data, message: message)
    }

    /// The reasons that came with a refused request. Nil when it wasn't refused, or without a reason.
    init?(refusal error: any Error) {
        guard case let .object(detail)? = error.managementDetail, let causes = detail["causes"],
              let data = try? FedJSONValue.object(["causes": causes]).jsonData() else { return nil }
        let refusal = error.unwrappingUndispatched
        let message: String? = if case let .moduleError(_, said, _, _) = refusal.managementFedFailure { said }
            else { (refusal as? ManagementCallError)?.message }
        self.init(object: data, message: message)
    }
}
