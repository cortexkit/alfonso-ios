import Foundation

/// Which Fonsos could be called when their computers last said so.
///
/// Whether a Fonso can be called comes from its computer, and only once its chat has opened. Over a mobile connection that takes long enough
/// to see the call button jump into the title. So the button goes by the last answer until there's a new one.
@MainActor
final class CallableFonsos {
    private static let key = "calls.callableFonsos"

    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// `answer` is what the computer has said since the chat was opened. Nil until it has.
    func offers(_ agentID: String, answer: Bool?) -> Bool {
        let kept = defaults.stringArray(forKey: Self.key) ?? []
        let last = kept.contains(agentID)
        guard let answer, answer != last else { return last }
        defaults.set(answer ? kept + [agentID] : kept.filter { $0 != agentID }, forKey: Self.key)
        return answer
    }
}

extension AppStores {
    @MainActor var callableFonsos: CallableFonsos { mainStore { CallableFonsos(defaults: settings) } }
}
