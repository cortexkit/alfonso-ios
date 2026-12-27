import Foundation
import SignedKit
import SubcFed

/// Why a part of CortexKit refused something, as it came with the refusal, not yet in words. Whoever has asked keeps it, and the page
/// makes the words each time it draws, so that they follow the language and the computer's name.
///
/// **It never decides anything.** What the app does goes by the refusal's code and its other members.
struct RefusalReason: Equatable, Sendable {
    let causes: Trouble.Causes
    /// The id of the part of CortexKit that has refused.
    let module: String

    init(causes: Trouble.Causes, module: String) { (self.causes, self.module) = (causes, module) }

    /// Nil when the refusal gives no reason, as from an older computer, and when `error` is no refusal.
    /// - Parameter module: Who has answered, where the error itself doesn't know.
    init?(_ error: any Error, from module: String) {
        if let tracked = error as? ManagementTrackedCallError {
            self.init(tracked.underlying, from: module)
            return
        }
        let causes: Trouble.Causes?
        if let end = error.unwrappingUndispatched as? ManagementWatchEnd {
            causes = Trouble.Causes(detail: end.moduleErrorDetail, message: end.moduleErrorMessage)
        } else {
            causes = Trouble.Causes(refusal: error)
        }
        guard let causes else { return nil }
        self.init(causes: causes, module: error.managementModuleSource?.moduleID ?? module)
    }

    /// Nil with causes that can't be read. Then the page says what it says without a reason.
    /// - Parameter changes: Whether the request could cost or change something.
    func trouble(on computer: String?, changes: Bool = false, names: CauseWords.Names = .init(),
                 languages: [String] = Bundle.main.preferredLocalizations) -> Trouble? {
        Trouble(causes, module: module, on: computer, changes: changes, names: names, languages: languages)
    }
}

extension Trouble.Causes {
    /// The reasons in the member `causes` of a refusal's detail.
    init?(detail: FedJSONValue?, message: String?) {
        guard case let .object(members)? = detail, let causes = members["causes"],
              let data = try? FedJSONValue.object(["causes": causes]).jsonData() else { return nil }
        self.init(object: data, message: message)
    }
}

/// For a message that waits on this phone: its reason is kept with it, across a restart of the app.
extension RefusalReason: Codable {
    private enum CodingKeys: String, CodingKey { case causes, message, module }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        causes = Trouble.Causes(object: try fields.decode(Data.self, forKey: .causes),
                                message: try fields.decodeIfPresent(String.self, forKey: .message))
        module = try fields.decode(String.self, forKey: .module)
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(causes.object, forKey: .causes)
        try fields.encodeIfPresent(causes.message, forKey: .message)
        try fields.encode(module, forKey: .module)
    }
}
