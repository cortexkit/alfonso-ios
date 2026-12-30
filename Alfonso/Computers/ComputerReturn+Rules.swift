import Foundation
import SignedKit

extension ComputerReturn {
    /// Nil when this computer has nothing to say about a return.
    init?(_ page: ReturnRules.Page, text: CauseText = CauseText()) {
        guard page.run != nil || page.checklist != nil else { return nil }
        self.init(run: page.run.map { Run($0, text: text) },
                  tasksTitle: page.checklist.map { text.string($0.heading) } ?? "",
                  tasks: (page.checklist?.rows ?? []).enumerated().map { Task($1, at: $0, text: text) },
                  refusedTick: page.notice.map { $0.words.string(text) })
    }
}

private extension ComputerReturn.Run {
    init(_ run: ReturnRules.Run, text: CauseText) {
        // These don't go on by themselves. The sentence about what the person can do then stands apart from the others.
        let hasStopped = switch run.state {
        case .stopped, .partial, .expired, .undone: true
        case .running, .done, .other, nil: false
        }
        let step = [run.phase, run.progress?.text].compactMap { $0.map(text.string) }.joined(separator: " · ")
        let said = run.causes.map { $0.string(text) } + [run.unchanged, run.lostRemoved].compactMap { $0.map(text.string) }
        let continuation = run.continuation.map(text.string)
        self.init(heading: text.string(run.heading),
                  lines: (step.isEmpty ? [] : [step]) + (hasStopped ? [] : [continuation].compactMap(\.self)) + said,
                  wayOn: hasStopped ? continuation : nil,
                  progress: run.progress.flatMap { $0.bytes.total > 0 ? Double($0.bytes.done) / Double($0.bytes.total) : nil },
                  hasStopped: hasStopped,
                  partsLead: run.parts?.chats.map(text.string),
                  parts: (run.parts?.rows ?? []).enumerated().map { ComputerReturn.Part($1, at: $0, text: text) })
    }
}

private extension ComputerReturn.Part {
    init(_ part: ReturnRules.Part, at index: Int, text: CauseText) {
        let isBack = part.stateFact == .back
        // How much was fetched says nothing any more once the part is back.
        let detail = (isBack ? [] : [part.progress.map { text.string($0.text) }].compactMap(\.self)) + part.causes.map { $0.string(text) }
        self.init(id: part.id ?? "\(index)", name: text.string(part.title), state: part.state.map(text.string), isBack: isBack,
                  detail: detail.isEmpty ? nil : detail.joined(separator: "\n"))
    }
}

private extension ComputerReturn.Task {
    init(_ task: ReturnRules.Task, at index: Int, text: CauseText) {
        self.init(id: task.id ?? "\(index)", title: task.causes.map { $0.string(text) }.joined(separator: " "),
                  isDone: task.done == true, canTick: task.canTick && task.key != nil,
                  place: task.causes.lazy.compactMap { $0.step?.step.place }.first, key: task.key)
    }
}

extension RestoreCause {
    func string(_ text: CauseText) -> String { [self.text, advice].compactMap { $0.map(text.string) }.joined(separator: " ") }
}

extension RestoreNotice {
    func string(_ text: CauseText) -> String { ([text.string(self.text)] + causes.map { $0.string(text) }).joined(separator: " ") }
}

extension RestoreCause.Action {
    /// Where in this app the person can do this. Without a place there's no link, and the sentence says it already.
    var place: TroublePlace? {
        switch self {
        case let .cause(step): step.place
        case .other: nil
        }
    }
}
