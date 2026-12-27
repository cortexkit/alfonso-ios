import Foundation
import SignedKit

/// Why a computer's routing offers no model for a program. It says so beside an empty list, in `empty.reason`; without a
/// reason, or with one this build doesn't know, nobody knows why.
enum EmptyModelList: String, Equatable, Sendable {
    /// The program has just started and hasn't said yet what it can run.
    case starting = "list_pending"
    /// No sign-in or key on the computer reaches a model of this program, or the one that does has to be signed in to again.
    case noLogin = "no_login_fits"
    /// The computer's own settings leave no model.
    case switchedOff = "switched_off"

    /// `computer` is where it has to be changed: the phone can do neither.
    func sentence(program: String, computer: String?) -> String {
        switch self {
        case .starting: String(localized: .Composer.modelsStarting(program: program))
        case .noLogin: String(localized: .Composer.modelsNoSignIn(computer: computer, program: program))
        case .switchedOff: String(localized: .Composer.modelsAllOff(computer: computer, program: program))
        }
    }
}

extension HeadModelChoicesStore {
    /// What to say instead of a list, or nil if there are models or nobody knows why there are none.
    func emptySentence(for key: Key, computer: String?) -> String? {
        guard choices(for: key)?.isEmpty == true, let why = whyEmpty(for: key),
              let program = HarnessMoveWords.Harness(rawValue: key.harness ?? key.runnerModule)?.title else { return nil }
        // Routing also finds no sign-in that fits when the program itself is missing, and no sign-in would help then.
        return missingProgram(for: key, on: computer ?? HiringWords.unnamedComputer)?.words
            ?? why.sentence(program: program, computer: computer)
    }

    /// The program of an empty list, if it isn't ready on the computer. Nil if it is, or if nobody knows.
    func missingProgram(for key: Key, on computer: String) -> ProgramLine? {
        guard choices(for: key)?.isEmpty == true, let program = key.harness.flatMap(HarnessProgram.init(chatHarness:)) else { return nil }
        let programs = ComputerPrograms.shared(by: client)
        return programs.rows[program].flatMap {
            ProgramLine($0, isSending: programs.isSending(program), on: computer, namesComputer: false)
        }
    }

    /// Waits until the list of a program that is still starting is worth another read. False if there's nothing to wait for, or
    /// if nobody looks at the list any more.
    func waitsForStart(_ key: Key, while isShown: @MainActor () -> Bool) async -> Bool {
        guard choices(for: key)?.isEmpty == true, whyEmpty(for: key) == .starting, isShown() else { return false }
        guard (try? await pause()) != nil, !Task.isCancelled else { return false }
        return isShown()
    }
}

/// Why the computer refused to list the models.
struct RefusedModelList: Equatable, Sendable {
    let causes: Trouble.Causes
    let computer: String?

    /// Nil when it wasn't refused, or without a reason.
    init?(_ error: any Error, computer: String?) {
        guard let causes = Trouble.Causes(refusal: error) else { return nil }
        (self.causes, self.computer) = (causes, computer)
    }

    /// The reason in the place of the list's own sentence. The list draws only plain text, so everything stands in one.
    ///
    /// General words say less than `own` does. They follow it on a line of their own.
    func sentence(insteadOf own: String, languages: [String] = Bundle.main.preferredLocalizations) -> String {
        guard let trouble = Trouble(causes, module: VoiceWire.routingModule, on: computer, languages: languages) else { return own }
        let text = CauseText()
        guard trouble.first.isKnown else { return own + "\n" + text.string(trouble.first.says) }
        return [trouble.first.says, trouble.first.help, trouble.reason?.says].compactMap(\.self).map(text.string).joined(separator: " ")
    }
}
