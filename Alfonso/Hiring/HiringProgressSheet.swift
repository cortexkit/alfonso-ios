import SignedKit
import UIKit

@MainActor
final class HiringProgressSheet: HiringSheet {
    enum Mark: Equatable { case waiting, running, done, failed(String) }

    private let ordinaryProgress: HiringProgress?
    private let registration: HiringRegistration?
    private var progress: HiringProgress? { ordinaryProgress ?? registration?.hire }
    private let words: HiringWords.Context
    private let close: () -> Void
    private let back: () -> Void
    private let problem: (HiringWire.Register.Problem) -> Void

    init(progress: HiringProgress? = nil, registration: HiringRegistration? = nil, words: HiringWords.Context,
         close: @escaping () -> Void, back: @escaping () -> Void, problem: @escaping (HiringWire.Register.Problem) -> Void = { _ in }) {
        ordinaryProgress = progress
        self.registration = registration
        self.words = words
        self.close = close
        self.back = back
        self.problem = problem
        super.init(title: String(localized: .Hiring.hireUnderWay(name: words.name)))
        progress?.onChange = { [weak self] in self?.redraw() }
        registration?.onChange = { [weak self] in self?.registrationChanged() }
    }

    private func registrationChanged() {
        if case .problem(let line)? = registration?.end {
            guard !isBeingDismissed, presentingViewController != nil else { return }
            problem(line)
            goBack()
        } else {
            redraw()
        }
    }

    private func goBack() {
        registration?.close()
        back()
        dismiss(animated: true)
    }

    /// The form comes back only while surely nobody has been hired. Otherwise a changed form could hire a second Fonso.
    private func leave() {
        let isNobodyHired = switch progress?.state {
        case nil, .notSent, .refused: true
        default: false
        }
        if isNobodyHired { goBack() } else { close() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed || presentingViewController?.isBeingDismissed == true { registration?.close() }
    }

    static func marks(_ state: HiringProgress.State, words: HiringWords.Context) -> [Mark] {
        switch state {
        case .pending: return [.running, .waiting, .waiting, .waiting]
        case .started: return Array(repeating: .done, count: 4)
        case .failed(let reply):
            guard let index = HiringWords.failedRow(reply.step) else { return [] }
            return (0..<4).map { row in
                if row < index { return .done }
                if row > index { return .waiting }
                return .failed(HiringWords.refusal(reply.code, detail: reply.detailText, in: words))
            }
        default: return []
        }
    }

    private func rows(_ titles: [String], marks: [Mark], layout: HiringLayout) -> [MenuBox] {
        zip(titles, marks).map { title, mark in
            let icon: MenuBox = switch mark {
            case .waiting: .icon("circle", size: 16, color: PaperPalette.inkFaint)
            case .running: .spinner(PaperPalette.amber, category: layout.category)
            case .done: .icon("checkmark.circle.fill", size: 16, color: PaperPalette.moss)
            case .failed: .icon("exclamationmark.circle.fill", size: 16, color: PaperPalette.brick)
            }
            return layout.row(leading: icon) { available in
                let waiting = mark == .waiting
                let heading = layout.words(title, width: available, weight: waiting ? .regular : .semibold,
                                           color: waiting ? PaperPalette.inkSoft : PaperPalette.ink)
                if case .failed(let cause) = mark {
                    return .column([heading, layout.note(cause, width: available, color: PaperPalette.brick)], gap: 4)
                }
                return heading
            }
        }
    }

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        let state = progress?.state ?? .pending
        let titles = [String(localized: .Hiring.hireStepMake(name: words.name)), String(localized: .Hiring.hireStepPersona),
                      String(localized: .Hiring.hireStepStart(harness: words.harness)), String(localized: .Hiring.hireStepTell)]
        let close = HiringLayout.Action(title: String(localized: .Hiring.verifyClose)) { [weak self] in self?.leave() }
        let retry = HiringLayout.Action(title: String(localized: .Hiring.tryAgain), kind: .primary) { [weak self] in
            guard let self else { return }
            if let registration { registration.attempt() } else { progress?.attempt() }
        }
        let back = HiringLayout.Action(title: String(localized: .Hiring.hireBack)) { [weak self] in self?.goBack() }
        var first: [MenuBox] = []
        if let registration {
            let making = NewFonsoPlaces.making(withWorkspace: registration.request.makesWorkspace, languages: HiringWords.languages)
                .map { CauseText(now: .now).string($0) } ?? ""
            let waiting = rows(titles, marks: Array(repeating: .waiting, count: titles.count), layout: layout)
            let mark: Mark
            let footer: MenuBox
            switch registration.end {
            case .made: mark = .done; footer = .empty(0)
            case nil: mark = .running; footer = layout.button(close)
            case .unsure:
                mark = .failed(HiringWords.placeProblem(.maybeMade, name: registration.request.name))
                footer = layout.actions(close, retry)
            case .notSent:
                mark = .failed(PermissionSigningWords.notSent(words.computer))
                footer = layout.actions(close, retry)
            case .refused(let code):
                mark = .failed(HiringWords.refusal(code, in: words))
                footer = layout.button(back)
            case .problem(let line):
                mark = .failed(HiringWords.placeProblem(line.kind, name: line.name))
                footer = layout.button(back)
            }
            first = rows([making], marks: [mark], layout: layout)
            if mark != .done { return (layout.group(first + waiting), footer) }
        }
        let hireRows = rows(titles, marks: Self.marks(state, words: words), layout: layout)
        let states: [MenuBox]
        let offersRetry: Bool
        switch state {
        case .pending:
            // After a new project, closing this stops a hire that hasn't left yet.
            states = registration == nil ? [layout.note(String(localized: .Hiring.hireClosingFine))] : []
            offersRetry = false
        case .started:
            states = []
            offersRetry = false
        case .failed(let reply):
            states = (hireRows.isEmpty ? [layout.note(HiringWords.refusal(reply.code, detail: reply.detailText, in: words), color: PaperPalette.brick)] : [])
                + (HiringWords.remainingState(reply, name: words.name).map { [layout.note($0)] } ?? [])
            offersRetry = true
        case .refused(let code, let detail, _):
            var notes: [MenuBox] = []
            if case .made(let made)? = registration?.end {
                notes = [layout.group(first), layout.note(HiringWords.placeProblem(.madeNotHired, name: made.name))]
            }
            notes.append(layout.note(HiringWords.refusal(code, detail: detail, in: words), color: PaperPalette.brick))
            return (.column(notes, gap: 6, width: layout.width), layout.button(back))
        case .abandoned(let code):
            states = [layout.note(HiringWords.refusal(code, in: words), color: PaperPalette.brick)]
            offersRetry = false
        case .lostReply:
            states = [layout.note(HiringWords.lost, color: PaperPalette.brick)]
            offersRetry = true
        case .notSent:
            states = [layout.note(PermissionSigningWords.notSent(words.computer), color: PaperPalette.brick)]
            offersRetry = true
        case .unknown:
            states = [layout.note(HiringWords.unknown, color: PaperPalette.brick)]
            offersRetry = true
        }
        let steps = first + hireRows
        let content = MenuBox.column((steps.isEmpty ? [] : [layout.group(steps)]) + states, gap: 6, width: layout.width)
        let footer = offersRetry ? layout.actions(close, retry) : layout.button(close)
        return (content, footer)
    }
}
