import SubcChatAskSupport
import UIKit

private typealias UI = AskPageUI
private typealias Pal = AskPageUI.Palette
private typealias Font = AskPageFonts

extension AskDetailView {
    func parkedBand(_ mark: AskParkMark, ask: AskRequest) -> UIView {
        let status = UI.caption(mark.title(now: now()), symbol: "bookmark", color: Pal.inkSoft)
        var summary = [status]
        if let note = mark.note, !note.isEmpty { summary.append(UI.text(note, Font.meta, Pal.inkSoft)) }
        let unpark: AskPageButton? = model.canChangeParking(requestID: ask.requestID)
            ? AskPageButton(String(localized: .Asks.parkBack), content: UI.text(String(localized: .Asks.parkBack), Font.action, Pal.ink), enabled: canSend) { [weak self] in
                self?.send(.unpark) { [weak self] in await self?.model.changeParking(.unpark, for: ask) }
            } : nil
        let line = AskPageLine(body: UI.column(summary, gap: 5), trailing: unpark, gap: 12)
        return AskPageCard(line, radius: 16, fill: Pal.inkSoft.withAlphaComponent(0.08), stroke: .clear,
                           inset: 12, castsShadow: false)
    }

    func actionCard(_ ask: AskRequest, canPark: Bool, dismiss: UIView) -> UIView {
        var rows: [AskPageColumn.Row] = []
        if canPark {
            rows.append(.init(view: parkDraft.map { parkForm(ask, draft: $0) } ?? parkRow(ask)))
            let divider = UIView()
            divider.backgroundColor = Pal.hairline
            rows.append(.init(view: AskPageFixedView(divider, height: 1 / max(view.traitCollection.displayScale, 1)), before: 12))
        }
        rows.append(.init(view: dismiss, before: rows.isEmpty ? 0 : 12))
        return AskPageCard(AskPageColumn(rows), radius: 18)
    }

    func actionRow(symbol: String, title: String, detail: String, color: UIColor, detailColor: UIColor = Pal.inkFaint,
                   sending: Bool = false) -> UIView {
        // The icon shares the title line's height, not that of the wrapped explanation.
        let icon = AskPageFixedView(UI.mark(symbol, font: Font.action, color: color, sending: sending),
                                    width: 22, height: Font.action.lineHeight)
        let text = UI.column([UI.text(title, Font.action, color), UI.text(detail, Font.meta, detailColor)], gap: 3)
        return AskPageLine(leading: icon, body: text, gap: 10, topAligned: true)
    }

    private func parkRow(_ ask: AskRequest) -> AskPageButton {
        let title = String(localized: .Asks.park)
        let asker = AskAsker.clarificationRecipient(ask, in: referenceDirectory)
        let explanation = String(localized: asker.parkingExplanation)
        let row = AskPageButton(title, content: actionRow(symbol: "bookmark", title: title, detail: explanation, color: Pal.ink),
                                enabled: canSend) { [weak self] in self?.parkDraft = "" }
        row.accessibilityHint = explanation
        return row
    }

    private func parkForm(_ ask: AskRequest, draft: String) -> UIView {
        let input = editor(key: "park-note", placeholder: String(localized: .Asks.parkNote), text: draft, identifier: "ask-park-note")
        input.editor.isEditable = canSend
        input.onChange = { [weak self, weak input] text in
            let trimmed = AskParkingChange.limitedNote(text)
            if trimmed != text { input?.text = trimmed }
            self?.parkDraft = trimmed
        }
        let asker = AskAsker.clarificationRecipient(ask, in: referenceDirectory)
        let explanation = UI.text(String(localized: asker.parkingFormExplanation),
                                  Font.meta, Pal.inkFaint)
        let park = UI.capsule(String(localized: .Asks.park), enabled: canSend, sending: isSending(.park), showsSendingLabel: true) { [weak self, weak input] in
            guard let self else { return }
            let change = AskParkingChange.park(draft: input?.text ?? "")
            input?.editor.resignFirstResponder()
            send(.park) { [weak self] in
                guard let self else { return }
                if await model.changeParking(change, for: ask) { parkDraft = nil }
            }
        }
        let cancel = AskPageButton(String(localized: .Asks.cancel), content: UI.text(String(localized: .Asks.cancel), Font.action, Pal.inkSoft), enabled: canSend) { [weak self, weak input] in
            input?.editor.resignFirstResponder()
            self?.parkDraft = nil
        }
        let controls = AskPageLine(leading: cancel, body: UIView(), trailing: park, gap: 0)
        return AskPageColumn([.init(view: input), .init(view: explanation, before: 10, fillsWidth: false), .init(view: controls, before: 20)])
    }
}

private extension AskClarificationRecipient {
    var parkingExplanation: LocalizedStringResource {
        switch self {
        case let .fonso(name): .Asks.parkExplained(name: name)
        case let .workerOf(name): .Asks.parkExplainedWorkerOf(lead: name)
        case .unnamedWorker: .Asks.parkExplainedTheWorker
        case .unnamedFonso: .Asks.parkExplainedTheFonso
        }
    }

    var parkingFormExplanation: LocalizedStringResource {
        switch self {
        case let .fonso(name): .Asks.parkFormExplained(name: name)
        case let .workerOf(name): .Asks.parkFormExplainedWorkerOf(lead: name)
        case .unnamedWorker: .Asks.parkFormExplainedTheWorker
        case .unnamedFonso: .Asks.parkFormExplainedTheFonso
        }
    }
}
