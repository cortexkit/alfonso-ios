import Observation
import UIKit

/// How a message stands that its chat's computer can't run, because a program
/// is missing there or doesn't start.
struct MissingProgram: Equatable {
    enum Stand: Equatable {
        /// Nothing is known yet, the computer doesn't answer, or it doesn't let
        /// a phone install programs. The card says what the refusal said.
        case asRefused
        case offered, installing, ready
    }

    let program: HarnessProgram
    let isBroken: Bool
    /// The computer's name, where it's known.
    let computer: String?
    var stand = Stand.asRefused
    /// The program is there, the person's own, and only what CortexKit adds to it is missing.
    var setsUp = false

    /// The computer in the sentences about installing, which ask for a name.
    var place: String { computer ?? "the computer" }

    /// What the message's card says about it.
    func problem(_ refused: SendProblem) -> SendProblem {
        let name = ProgramWords.name(program)
        func says(_ title: String, _ explanation: String) -> SendProblem {
            SendProblem(kind: refused.kind, title: title, explanation: explanation, detail: refused.detail,
                        since: refused.since, reason: refused.reason, harness: refused.harness, isHarnessBroken: refused.isHarnessBroken)
        }
        return switch stand {
        case .asRefused: refused
        case .offered where setsUp:
            says(String(localized: .Projects.programNotSetUp(program: name)), String(localized: .Projects.programNeedsSetup(program: name, computer: computer)) + " "
                + String(localized: .Projects.chatMessageStays))
        case .offered:
            says(refused.title, (isBroken ? String(localized: .Projects.programIsBroken(program: name, computer: computer))
                : String(localized: .Projects.programIsMissing(program: name, computer: computer))) + " " + String(localized: .Projects.chatMessageStays))
        case .installing: says(ProgramWords.installs(program, on: place, setsUp: setsUp), String(localized: .Projects.chatMessageStays))
        case .ready: says(String(localized: .Projects.programIsReady(program: name)), String(localized: .Projects.chatMessageCanGo))
        }
    }

    /// The card's buttons: those for a refused message, with the one that helps
    /// now in front.
    func actions(_ refused: [SendProblemCard.Action], opensSheet: @escaping @MainActor () -> Void) -> [SendProblemCard.Action] {
        switch stand {
        case .asRefused: refused
        case .ready:
            refused.map { $0.id == "again" ? .init(id: $0.id, title: $0.title, role: nil, isProminent: true, perform: $0.perform) : $0 }
        case .offered, .installing:
            // Sent again now, the message would be refused again.
            [.init(id: "install", title: stand == .installing ? String(localized: .Projects.programShowProgress) : setsUp ? ProgramWords.setUpMore : ProgramWords.installMore, role: nil,
                   isProminent: true, perform: opensSheet)] + refused.filter { $0.id != "again" }
        }
    }
}

/// Follows that program while the card of such a message is open.
@MainActor
final class MissingProgramWatch {
    let programs: ComputerPrograms
    private(set) var missing: MissingProgram
    private let watch: ProgramWatch
    private var changes: Task<Void, Never>?

    init(_ missing: MissingProgram, programs: ComputerPrograms) {
        self.missing = missing
        self.programs = programs
        watch = ProgramWatch(programs, missing.program)
    }

    isolated deinit {
        changes?.cancel()
        watch.stop()
    }

    func start(in scene: UIWindowScene?, changed: @escaping @MainActor (MissingProgram) -> Void) {
        watch.start(in: scene)
        let (watch, programs, program) = (watch, programs, missing.program)
        changes = Task { [weak self] in
            for await (stand, setsUp) in Observations({ @MainActor in (Self.stand(of: program, watch, programs), programs.setsUp(program)) }) {
                guard let self, !Task.isCancelled else { return }
                var now = missing
                (now.stand, now.setsUp) = (stand, setsUp)
                guard now != missing, stand != .asRefused || missing.stand != .asRefused else { continue }
                missing = now
                changed(now)
            }
        }
    }

    private static func stand(of program: HarnessProgram, _ watch: ProgramWatch, _ programs: ComputerPrograms) -> MissingProgram.Stand {
        if programs.isSending(program) { return .installing }
        guard let state = watch.state, programs.offersInstalling == true, programs.rows[program]?.isSwitchedOff != true else { return .asRefused }
        return switch state {
        case .installing: .installing
        case .ready: .ready
        case .notInstalled, .needsUpdate, .failed: programs.rows[program]?.isInstallable == true ? .offered : .asRefused
        case .unknown: .asRefused
        }
    }
}

extension AlfonChatViewController {
    /// Keeps the card of `record` up to date with the program its chat needs,
    /// and offers to install it.
    func followMissingProgram(of record: SentMessage, _ refused: SendProblem, on card: SendProblemCard, mark: UIView) {
        guard let program = refused.missingProgram else { return }
        let missing = MissingProgram(program: program, isBroken: refused.isHarnessBroken == true, computer: computerName)
        let follower = MissingProgramWatch(missing, programs: .shared(by: client))
        missingProgramWatch = follower
        follower.start(in: view.window?.windowScene) { [weak self, weak card, weak mark] missing in
            guard let self, let card else { return }
            card.show(problem: missing.problem(refused), note: nil,
                      actions: programActions(for: record, refused, missing, mark: mark))
        }
    }

    private func programActions(for record: SentMessage, _ refused: SendProblem, _ missing: MissingProgram,
                                mark: UIView?) -> [SendProblemCard.Action] {
        missing.actions(sendProblemActions(for: record, problem: refused)) { [weak self, weak mark] in
            self?.openInstalling(missing.program, on: missing.place) {
                // Whoever waited for it finds "Send again" where they were.
                if let mark, mark.window != nil { self?.presentSendProblem(for: record, from: mark) }
            }
        }
    }

    private func openInstalling(_ program: HarnessProgram, on computer: String, whenReady: @escaping @MainActor () -> Void) {
        let programs = ComputerPrograms.shared(by: client)
        missingProgramWatch = nil
        dismiss(animated: true) { [weak self] in
            guard let self else { return }
            let sheet = ProgramInstallSheet.present(program, of: programs, on: computer, from: self)
            sheet?.onClosed = { if programs.rows[program]?.state == .ready { whenReady() } }
        }
    }
}
