import Foundation
import SignedKit

/// Another model for this chat's Fonso, from the pick to the moment that it's sent, by the rules that all Alfonso apps share
/// (`ModelChoosing`): in the middle of a turn a change can cost something, and then the person says from when it counts.
///
/// It reads the costs, hands every new fact to the rules, and says when a sheet is open. `CreaturePanelModel` sends the change.
@MainActor
final class ModelChange {
    typealias Facts = ModelChoosing.Facts

    /// What goes out when the person has chosen. Without a moment, the computer counts the change from the next turn.
    struct Sent: Equatable {
        let pick: HeadModelPick
        var from: String? = nil
        /// What the costs were read for, so that "now" can't reach another turn than the one the person saw.
        var basis: String? = nil
    }

    private let rules = ModelChoosing()
    private let readCosts: @MainActor (HeadModelPick) async -> ModelChoosing.CostsAnswer
    private let send: @MainActor (Sent) -> Void
    /// The pick that the open choice is about. Nil while there is none.
    private var picked: HeadModelPick?
    private var told: Facts?
    private var slow: Task<Void, Never>?
    private(set) var sheet: ModelChoosing.Sheet? {
        didSet { if sheet != oldValue { onSheet?(sheet) } }
    }
    /// Called whenever the sheet opens, says something else, or closes with nil.
    var onSheet: ((ModelChoosing.Sheet?) -> Void)?

    init(readCosts: @escaping @MainActor (HeadModelPick) async -> ModelChoosing.CostsAnswer, send: @escaping @MainActor (Sent) -> Void) {
        self.readCosts = readCosts
        self.send = send
    }

    deinit { slow?.cancel() }

    /// The person picked a model.
    func pick(_ pick: HeadModelPick, facts: (HeadModelPick) -> Facts) {
        begin(pick, facts: facts(pick)) { .pick(facts: $0) }
        guard picked != nil else { return }
        slow = Task { [weak self] in
            try? await Task.sleep(for: ModelChoosing.opensAfter)
            guard !Task.isCancelled else { return }
            self?.take(.slow)
        }
    }

    /// The person tapped the row of a change that waits. `pick` is the model that waits.
    func open(_ change: WaitingModelChange, pick: HeadModelPick, facts: (HeadModelPick) -> Facts) {
        begin(pick, facts: facts(pick)) { .waiting(change: change.raw, facts: $0) }
    }

    /// Something that the facts are made of has changed.
    func factsMayHaveChanged(_ facts: (HeadModelPick) -> Facts) {
        guard let picked else { return }
        let now = facts(picked)
        guard now != told else { return }
        told = now
        take(.facts(facts: now))
    }

    func press(_ button: ModelChoosing.Button.ID) { take(.press(button: button)) }

    /// Ends an open choice by the button that changes nothing.
    func leave() {
        if let way = sheet?.wayOut { press(way) }
    }

    private func begin(_ pick: HeadModelPick, facts: Facts, _ event: (Facts) -> ModelChoosing.Event) {
        slow?.cancel()
        (picked, told) = (pick, facts)
        take(event(facts))
    }

    private func take(_ event: ModelChoosing.Event) {
        guard let turn = rules.handle(event) else { return }
        switch turn.does {
        case let .read(id)?:
            guard let picked else { break }
            Task { [weak self, readCosts] in
                // If another choice has begun meanwhile, the rules pass the answer over by its id.
                let answer = await readCosts(picked)
                self?.take(.costs(id: id, answer: answer))
            }
        case let .send(model, from, basis)?:
            finish()
            send(Sent(pick: HeadModelPick(model), from: from, basis: basis))
        case .close?: finish()
        case nil: break
        }
        sheet = turn.sheet
    }

    private func finish() {
        slow?.cancel()
        (picked, told) = (nil, nil)
    }
}

extension ModelChoosing.Sheet {
    /// `cancel` for a change that hasn't been sent, `close` for one that waits already.
    var wayOut: ModelChoosing.Button.ID? { buttons.first { [.cancel, .close].contains($0.id) }?.id }
}

extension HeadModelPick {
    init(_ selection: ModelChoosing.Selection) {
        self.init(provider: selection.provider, model: selection.model, variant: selection.variant, serviceTier: selection.serviceTier)
    }

    var selection: ModelChoosing.Selection { .init(provider: provider, model: model, variant: variant, serviceTier: serviceTier) }
}

/// A change that the computer has taken and that doesn't count yet, or that was tried and didn't happen, as Chat Views says it in the
/// chat's own state (`modelChange`).
struct WaitingModelChange: Equatable, Sendable {
    /// The model that still answers.
    let running: HeadModelPick
    /// As it came, for the shared rules.
    let raw: Data

    init?(_ value: Any?) {
        guard let value = value as? [String: Any], let running = value["running"] as? [String: Any],
              let provider = running["provider"] as? String, let model = running["model"] as? String,
              let raw = try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys) else { return nil }
        self.running = HeadModelPick(provider: provider, model: model, variant: running["variant"] as? String,
                                     serviceTier: (running["serviceTier"] ?? running["service_tier"]) as? String)
        self.raw = raw
    }
}

extension ChatListState {
    /// The turn that a change of the model would meet: whether one runs, and whether it waits until its model's limit is over.
    var turnToChange: ModelChoosing.Facts.Turn {
        let open = lastRun.flatMap { ["active", "paused"].contains($0.state) ? $0 : nil }
        guard activity == .busy || open != nil else { return .none }
        guard let open else { return .running(runID: nil) }
        guard [open.reason, open.awaits?.reason].contains("account_limit") else { return .running(runID: open.runID) }
        return .waitingForLimit(runID: open.runID, resetsAtMs: open.resumeNotBeforeMs ?? open.awaits?.nextMs)
    }
}
