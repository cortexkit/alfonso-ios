import Foundation
import SignedCore

/// What went wrong in a part of CortexKit, in the person's language. A part sends a code for the exact cause and the values that a sentence
/// needs; the sentences are shared by all Alfonso apps (the crate `cause-words`).
///
/// **Never beside a button that allows something.** What a request for a yes says comes only from facts that the app has checked.
public enum CauseWords {
    /// What the app itself calls things, each by its id. These names win over the shared ones.
    public struct Names: Encodable, Equatable, Sendable {
        public var computers: [String: String], fonsos: [String: String], projects: [String: String]
        public var providers: [String: String], modules: [String: String]

        public init(computers: [String: String] = [:], fonsos: [String: String] = [:], projects: [String: String] = [:],
                    providers: [String: String] = [:], modules: [String: String] = [:]) {
            (self.computers, self.fonsos, self.projects) = (computers, fonsos, projects)
            (self.providers, self.modules) = (providers, modules)
        }
    }

    public struct Asked: Encodable, Sendable {
        struct Computer: Encodable { let name: String, id: String? }

        let module: String, changes: Bool, sameAgain: Bool, computer: Computer, languages: [String], names: Names, message: String?

        /// - Parameters:
        ///   - module: The id of the part of CortexKit that has answered.
        ///   - changes: Whether the request could cost or change something.
        ///   - sameAgain: Whether exactly this request can go out once more and is never done twice, because it has an id that the part
        ///     still knows. Only for as long as the part's contract says.
        ///   - computer: What the person calls the computer that this is about, or nil without a name.
        ///   - languages: The app's languages, the wanted one first.
        ///   - message: The part's own message, which only stands in ``Line/details``.
        public init(module: String, changes: Bool, sameAgain: Bool = false, computer: String?, languages: [String], names: Names = .init(),
                    message: String? = nil) {
            (self.module, self.changes, self.sameAgain, self.languages) = (module, changes, sameAgain, languages)
            (self.computer, self.names, self.message) = (Computer(name: computer ?? "", id: nil), names, message)
        }
    }

    /// One cause in words. Two of them are never joined into one sentence.
    public struct Line: Decodable, Equatable, Sendable {
        /// Whose code it is, and the code as it came.
        public let module: String, code: String
        public let group: String
        /// Whether the words are for this very code. If not, they're the general ones of its group, and the code belongs beside them.
        public let isKnown: Bool
        public let says: Sentence
        /// The same for a small place.
        public let short: Sentence?
        /// What the person can do.
        public let help: Sentence?
        /// What somebody types to do that, below ``help``. It's the same in every language.
        public let command: Command?
        /// A web page that helps, below the sentence. Its address is the shared words' own for this code and never came with the cause.
        public let link: Link?
        /// What somebody else has said about it and none of the sentences has.
        public let quotes: [Quote]
        /// What a button can do about it.
        public let step: Step?
        /// Where ``Step/openProvider`` leads, and only that one. The address is the shared words' own and never came with the cause.
        public let page: String?
        /// The id of the part of CortexKit that ``step`` is about. It isn't always ``module``: the CortexKit service also says that another
        /// part has stopped.
        public let about: String
        /// Whether the same request can go out again without any harm.
        public let canTryAgain: Bool
        /// That it may have happened all the same.
        public let doubt: Sentence?
        /// Everything about it for whoever repairs it, in English, to be copied. It isn't for the page.
        public let details: String
    }

    public struct Command: Decodable, Equatable, Sendable {
        /// On which computer it's typed. It stands above it.
        public let title: Sentence
        public let text: String
    }

    public struct Link: Decodable, Equatable, Sendable {
        /// What stands on its button.
        public let title: Sentence
        /// The address, which the person's browser opens.
        public let text: String
    }

    public struct Quote: Decodable, Equatable, Sendable {
        public let text: String
        public let from: String?
    }

    public enum Step: String, Decodable, CaseIterable, Sendable {
        /// Signing in once more to the provider that the cause names.
        case signInAgain = "sign_in_again"
        /// The page with all sign-ins and keys.
        case openSignIns = "open_sign_ins"
        case unlockVault = "unlock_vault"
        /// Saving another key in the place of this one.
        case replaceKey = "replace_key"
        /// Choosing which of two keys goes.
        case removeOneKey = "remove_one_key"
        /// The settings or the permissions of the part in ``Line/about``.
        case openSettings = "open_settings"
        case openPermissions = "open_permissions"
        /// The updates of CortexKit on that computer.
        case openUpdates = "open_updates"
        /// Starting the part in ``Line/about`` anew.
        case restartModule = "restart_module"
        /// Installing the program that the cause names.
        case installProgram = "install_program"
        case chooseModel = "choose_model"
        /// The page with the limit that is used up.
        case raiseLimit = "raise_limit"
        /// The provider's own page on the web.
        case openProvider = "open_provider"
        /// The requests that wait for the person's yes.
        case openApprovals = "open_approvals"
        case signInToCortexKit = "sign_in_to_cortexkit"
        /// This app's own update.
        case updateApp = "update_app"
        case downloadModel = "download_model"
        /// The list of the person's Fonsos on that computer.
        case openFonsos = "open_fonsos"
        case repairRoom = "repair_room"
        /// The page with the person's automations, where a restore has left some of them paused.
        case openAutomations = "open_automations"
    }

    /// A sentence in the pieces that an app draws one behind the other, with nothing added between.
    public struct Sentence: Decodable, Equatable, Sendable {
        /// It isn't always the one that was asked for, so VoiceOver's voice and the form of numbers and times go by this.
        public let language: String
        public let pieces: [Piece]
    }

    public enum Piece: Decodable, Equatable, Sendable {
        /// The app's own words, with their spaces and marks.
        case words(text: String)
        /// `id` is as it came, to look something up, and never shown.
        case name(text: String, of: Whose, id: String?)
        /// Words from outside. The marks around them stand in the words beside them.
        case quote(text: String, from: String?)
        case count(count: UInt64)
        case size(bytes: UInt64)
        /// Billionths of the unit of a currency such as `USD`.
        case money(nanos: UInt64, currency: String)
        /// Milliseconds since 1970.
        case time(at: Int64, form: TimeForm)
        case duration(milliseconds: Int64)
    }

    public enum Whose: String, Decodable, Sendable { case fonso, computer, project, provider, program, module, model, other }

    public enum TimeForm: String, Decodable, Sendable {
        /// The time of day, with the day if it isn't today.
        case moment
        case day
        /// How long it is from now until then. The app counts it down.
        case left
    }

    private struct Told: Decodable { let told: [Line] }

    /// One line for each cause in `object`, in their order. `object` is the JSON that has the member `causes`: a refusal's detail, a row of a
    /// list or an answer. Without causes, from an older program, or with unreadable ones it's empty, and the app says what it said before.
    public static func tell(_ object: Data, _ asked: Asked) -> [Line] {
        guard let rest = try? Bridge.encode(asked), rest.count > 2 else { return [] }
        // The object goes in as it came, so that no number or name in it changes on the way.
        let request = Data(#"{"object":"#.utf8) + object + Data(",".utf8) + rest.dropFirst()
        let answer: Result<Told, Refusal> = Bridge.call { reply in
            Bridge.withBytes(request) { rules_causes($0, $1, reply) }
        }.1
        return (try? answer.get().told) ?? []
    }
}
