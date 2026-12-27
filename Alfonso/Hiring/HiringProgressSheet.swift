import UIKit

@MainActor
final class HiringProgressSheet: HiringSheet {
    enum Mark: Equatable { case waiting, running, done, failed(String) }

    private let progress: HiringProgress
    private let words: HiringWords.Context
    private let close: () -> Void
    private let back: () -> Void

    init(progress: HiringProgress, words: HiringWords.Context, close: @escaping () -> Void, back: @escaping () -> Void) {
        self.progress = progress
        self.words = words
        self.close = close
        self.back = back
        super.init(title: String(localized: .Hiring.hireUnderWay(name: words.name)))
        progress.onChange = { [weak self] in self?.redraw() }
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

    override func boxes(_ layout: HiringLayout) -> (content: MenuBox, footer: MenuBox) {
        let state = progress.state
        let titles = [String(localized: .Hiring.hireStepMake(name: words.name)), String(localized: .Hiring.hireStepPersona),
                      String(localized: .Hiring.hireStepStart(harness: words.harness)), String(localized: .Hiring.hireStepTell)]
        let rows = zip(titles, Self.marks(state, words: words)).map { title, mark in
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
        let states: [MenuBox]
        let retry: Bool
        switch state {
        case .pending:
            states = [layout.note(String(localized: .Hiring.hireClosingFine))]
            retry = false
        case .started:
            states = []
            retry = false
        case .failed(let reply):
            states = (rows.isEmpty ? [layout.note(HiringWords.refusal(reply.code, detail: reply.detailText, in: words), color: PaperPalette.brick)] : [])
                + (HiringWords.remainingState(reply, name: words.name).map { [layout.note($0)] } ?? [])
            retry = true
        case .refused(let code, let detail, _):
            return (layout.note(HiringWords.refusal(code, detail: detail, in: words), color: PaperPalette.brick),
                    layout.button(String(localized: .Hiring.hireBack)) { [weak self] in
                        self?.back()
                        self?.dismiss(animated: true)
                    })
        case .abandoned(let code):
            states = [layout.note(HiringWords.refusal(code, in: words), color: PaperPalette.brick)]
            retry = false
        case .lostReply:
            states = [layout.note(HiringWords.lost, color: PaperPalette.brick)]
            retry = true
        case .unknown:
            states = [layout.note(HiringWords.unknown, color: PaperPalette.brick)]
            retry = true
        }
        let content = MenuBox.column((rows.isEmpty ? [] : [layout.group(rows)]) + states, gap: 6, width: layout.width)
        let footer = retry ? layout.actions(.init(title: String(localized: .Hiring.verifyClose), perform: close),
            .init(title: String(localized: .Hiring.tryAgain), kind: .primary) { [weak progress] in progress?.attempt() })
            : layout.button(String(localized: .Hiring.verifyClose), perform: close)
        return (content, footer)
    }
}
