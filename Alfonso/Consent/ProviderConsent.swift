import Foundation

/// What the person has agreed to about an AI provider getting their words or
/// their voice.
///
/// Each answer is kept with the number of the text that was shown. When a text
/// promises something else than before (another kind of data, or somebody new
/// who gets it), its number goes up, and the person is asked again. The answers
/// go with the account, like the app's other settings.
@MainActor
struct ProviderConsent {
    enum Question: Hashable {
        /// Before the phone connects to its first computer.
        case words
        /// Before the first call whose sound goes to this provider, without
        /// passing a computer of the person's.
        case call(to: VoiceProvider)

        var text: Int { 1 }
        fileprivate var name: String {
            switch self {
            case .words: "words"
            case let .call(provider): "call.\(provider.id)"
            }
        }
    }

    static var current: ProviderConsent { ProviderConsent(settings: AppStores.current.settings) }

    let settings: UserDefaults
    private static let texts = "consent.provider.texts", dates = "consent.provider.dates"

    private var given: [String: Int] { settings.dictionary(forKey: Self.texts) as? [String: Int] ?? [:] }

    func isGiven(_ question: Question) -> Bool { given[question.name, default: 0] >= question.text }

    /// Whether some provider may hear a call. Until then the phone finds out
    /// which one it would be before a call begins.
    var hasVoiceProvider: Bool { given.keys.contains { $0.hasPrefix("call.") } }

    func give(_ question: Question, at date: Date = .now) {
        var dates = settings.dictionary(forKey: Self.dates) ?? [:]
        dates[question.name] = date
        settings.set(dates, forKey: Self.dates)
        settings.set(given.merging([question.name: question.text]) { $1 }, forKey: Self.texts)
    }
}

/// The company whose model speaks in a call. Two kinds of account at the same
/// company are one provider.
struct VoiceProvider: Hashable, Sendable {
    let id: String

    /// `route` is the provider's name in the computer's answer to `route.select`.
    init(route: String) { id = ProviderLogo.vendor(of: route) }

    var name: String { HeadModelPresentation.captionProviderName(id, answer: nil) }
}

extension ProviderConsent {
    /// Asked once for each provider, because the person sets on the computer
    /// whose voice a Fonso has. It names everything that the call shares.
    static func callQuestion(for call: CallSelection) -> PaperConfirmationContent.Prompt {
        let name = call.provider.name
        var more = String(localized: .Consent.callSharesMore)
        if call.route.sendsUpdates { more += " " + String(localized: .Consent.callSharesUpdates(provider: name)) }
        return .init(title: String(localized: .Consent.callGoesTitle(provider: name)),
                     message: [String(localized: .Consent.callSharesVoice(provider: name)), more, String(localized: .Consent.callSharesKept)]
                         .joined(separator: "\n\n"),
                     confirmTitle: String(localized: .Consent.callGoesAgree), cancelTitle: String(localized: .Consent.notNow), kind: .primary)
    }
}
