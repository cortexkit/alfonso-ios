import Foundation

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
    func sentence(program: String, computer: String) -> String {
        switch self {
        case .starting: "\(program) is still starting. Its models show in a few minutes."
        case .noLogin: "No sign-in or key on \(computer) works with \(program). Add one there, or sign in again."
        case .switchedOff: "The model settings on \(computer) leave no model for \(program). Change them there."
        }
    }
}

extension HeadModelChoicesStore {
    /// What to say instead of a list, or nil if there are models or nobody knows why there are none.
    func emptySentence(for key: Key, computer: String) -> String? {
        guard choices(for: key)?.isEmpty == true, let why = whyEmpty(for: key),
              let program = HarnessMoveWords.Harness(rawValue: key.harness ?? key.runnerModule)?.title else { return nil }
        // Routing also finds no sign-in that fits when the program itself is missing, and no sign-in would help then.
        return missingProgram(for: key, on: computer)?.words ?? why.sentence(program: program, computer: computer)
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
