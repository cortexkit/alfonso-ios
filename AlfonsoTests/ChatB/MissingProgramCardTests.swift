import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The card of a message whose chat needs a program that its computer lacks.
@MainActor
struct MissingProgramCardTests: AsyncPredicateTestWaits {
    private let refused = SendProblem(
        kind: .triesEnded, title: "Claude Code isn't installed", explanation: "Install it there.", detail: nil, since: .now,
        reason: "harness_missing", harness: "claude-code", isHarnessBroken: false)
    private let missing = MissingProgram(program: .claudeCode, isBroken: false, computer: "studio")

    @MainActor private final class Seen { var stands: [MissingProgram.Stand] = [] }

    @Test func theCardFollowsTheInstallation() async throws {
        let computer = ProgramComputer(), seconds = SecondHand(), seen = Seen()
        let programs = ComputerPrograms(client: computer) { _ in try await seconds.sleep() }
        let watch = MissingProgramWatch(missing, programs: programs)
        watch.start(in: nil) { seen.stands.append($0.stand) }
        #expect(await eventually { seen.stands == [.offered] })
        await programs.install(.claudeCode)?.value
        #expect(await eventually { seen.stands == [.offered, .installing] })
        await computer.set(["state": "ready"])
        #expect(await eventually {
            seconds.tick()
            return seen.stands == [.offered, .installing, .ready]
        })
        #expect(await computer.installs == ["claude-code"], "the card itself installs nothing")
    }

    /// An older computer, one that doesn't let a phone install programs, and
    /// one without a list to install from: the refusal's own words stay.
    @Test func whereNothingCanBeInstalledTheCardStaysAsItIs() async throws {
        let older = ProgramComputer(offered: []), closed = ProgramComputer(), listless = ProgramComputer()
        await closed.refuseStatus("caller_forbidden")
        await listless.set(["can_install": false])
        for computer in [older, closed, listless] {
            let seen = Seen(), watch = MissingProgramWatch(missing, programs: ComputerPrograms(client: computer))
            watch.start(in: nil) { seen.stands.append($0.stand) }
            try await Task.sleep(for: .milliseconds(100))
            #expect(seen.stands.isEmpty && watch.missing.stand == .asRefused)
        }
        #expect(missing.problem(refused) == refused)
    }

    @Test func wordsAndButtonsFitWhatCanBeDoneNow() {
        let buttons = ["again", "delete"].map { id in
            SendProblemCard.Action(id: id, title: id == "again" ? "Send again" : "Delete", role: nil, isProminent: false) {}
        }
        func shown(_ stand: MissingProgram.Stand, broken: Bool = false) -> [String] {
            let now = MissingProgram(program: .claudeCode, isBroken: broken, computer: "studio", stand: stand), problem = now.problem(refused)
            return [problem.title, problem.explanation] + now.actions(buttons) {}.map(\.title)
        }
        #expect(shown(.asRefused) == ["Claude Code isn't installed", "Install it there.", "Send again", "Delete"])
        #expect(shown(.offered) == ["Claude Code isn't installed",
                                    "This chat needs Claude Code, and studio doesn't have it. Your message stays here.", "Install…", "Delete"])
        #expect(shown(.offered, broken: true)[1] == "The copy of Claude Code on studio doesn't work. Your message stays here.")
        #expect(shown(.installing) == ["Installing Claude Code on studio…", "Your message stays here.", "Show progress", "Delete"])
        let own = MissingProgram(program: .pi, isBroken: false, computer: "studio", stand: .offered, setsUp: true)
        #expect(own.problem(refused).title == "Pi isn't set up" && own.actions(buttons) {}.first?.title == "Set up…")
        #expect(own.problem(refused).explanation
            == "This chat needs Pi, and yours on studio isn't set up for CortexKit yet. Your message stays here.")
        #expect(shown(.ready) == ["Claude Code is ready", "Your message can go now.", "Send again", "Delete"])
    }

    @Test func anOpenCardChangesInPlace() throws {
        let card = SendProblemCard(problem: refused, note: nil, actions: [])
        var heights = 0
        card.onHeightChange = { heights += 1 }
        let ready = MissingProgram(program: .claudeCode, isBroken: false, computer: "studio", stand: .ready)
        var pressed = 0
        card.show(problem: ready.problem(refused), note: nil,
                  actions: [.init(id: "again", title: "Send again", role: nil, isProminent: true) { pressed += 1 }])
        card.frame.size = card.sizeThatFits(CGSize(width: SendProblemCard.width, height: .greatestFiniteMagnitude))
        card.layoutIfNeeded()
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        #expect(heights == 1 && all(card).contains { ($0 as? UILabel)?.text == "Claude Code is ready" })
        let button = try #require(all(card).compactMap { $0 as? PaperButton }.first)
        #expect(all(card).compactMap { $0 as? PaperButton }.count == 1 && card.bounds.contains(button.convert(button.bounds, to: card)))
        button.sendActions(for: .touchUpInside)
        #expect(pressed == 1)
    }
}
