import SubcChatAskSupport
import UIKit

struct HirePageInput: Equatable {
    let decision: HireDecision?
    let refusal: HireRetireRefusal?
    let head: String?
    let place: HireProposalPlace
    let retire: RetireProposalFacts?
    let creature: UIImage?
    let computerName: String?
    let canChange: Bool
    let declining: Bool
}

extension AskDetailView {
    var isHireDecision: Bool { HireDecision.isProposal(ask) }

    func hirePageInput(_ ask: AskRequest) -> HirePageInput {
        let proposal = model.hireDecision(for: ask)
        let head = referenceDirectory.entry(agentID: ask.askerAgentID) ?? referenceDirectory.entry(session: ask.askerSessionID)
        var place = hireProposalPlace ?? .init()
        if let placement = proposal?.placement {
            if let id = placement.projectId, place.project == nil {
                place.project = referenceProject.flatMap { $0.id == id ? $0.name : nil }
                    ?? referenceDirectory.projectsByAgentID.values.first(where: { $0.id == id })?.name
            }
            if place.supervisor == nil {
                place.supervisor = referenceDirectory.entry(agentID: placement.reportsTo)?.name
                    ?? (placement.hire == true && head?.projectInformation?.id == placement.projectId ? head?.name : nil)
            }
        }
        let facts = retireProposalFacts
        return HirePageInput(decision: proposal, refusal: model.retireRefusal(for: ask.requestID), head: head?.name,
            place: place, retire: facts, creature: facts == nil ? nil : referenceDirectory.entry(agentID: proposal?.agentId)?.creature,
            computerName: model.computerName(for: ask.requestID, in: computerNames),
            canChange: changeHireProposal != nil, declining: hireDeclining)
    }

    func makeHiringRows(_ input: HirePageInput, ask: AskRequest, isOpen: Bool) -> [AskPageColumn.Row] {
        let layout = HireDecisionLayout(traits: traitCollection)
        guard let proposal = input.decision, proposal.action == "hire" || proposal.action == "retire" else {
            let unavailable = layout.callout(AskRecordScreen.unavailableTitle)
            pageSections = [(.opening, unavailable)]
            return [.init(view: unavailable)]
        }
        let head = input.head
        let retiring = proposal.action == "retire"
        let title = String(localized: retiring ? .Asks.retireProposes(name: head, who: proposal.name) : .Asks.hireProposes(name: head))
        var sections: [PageSectionRow] = [(.opening, layout.callout(title))]
        if let recipient = recipientFacts(ask) {
            sections.append((.recipient, recipientSection(recipient, isPending: ask.isPending)))
        }
        if retiring {
            sections.append((.hireFacts, layout.retireFacts(proposal.name, facts: input.retire, creature: input.creature)))
        } else {
            // The computer that filed the proposal runs the hire even if the proposer has moved.
            sections.append((.hireFacts, layout.hireFacts(proposal, place: input.place, head: head, computer: input.computerName,
                files: OpenAskAttachment.files(in: ask.attachments ?? []), open: { [weak self] item, row in
                    self?.openAttachment(item, source: row)
                })))
        }
        if let reason = ask.whyItMatters, !reason.isEmpty {
            sections.append((.hireReason, layout.facts([layout.fact(String(localized: .Asks.hireReason(name: head)), layout.text(reason))])))
        }
        if retiring { sections.append((.hireNote, layout.note(layout.retireNote(proposal.name)))) }

        let outcome = HireDecisionOutcome(ask: ask, proposal: proposal, refusal: input.refusal)
        if let sentence = outcome.sentence(name: proposal.name, hireFailure: hireFailureSentence) {
            var ending: [UIView] = []
            switch outcome {
            case .retireRefused, .hireStopped, .notRetired:
                ending.append(ApprovalUI.warning(sentence))
            default:
                ending.append(layout.text(sentence))
            }
            if case let .hireStopped(code, resultAgentId) = outcome, resultAgentId != nil,
               ["runner_unsupported", "rootless_workspace_unavailable", "start_failed"].contains(code ?? "") {
                ending.append(layout.note(String(localized: .Asks.hireExistsNoChat(name: proposal.name))))
            }
            if case .declined = outcome, let reply = proposal.reply, !reply.isEmpty { ending.append(layout.text(reply)) }
            ending.append(layout.capsule(String(localized: .Asks.hireClose)) { [weak self] in self?.finishClose() })
            sections.append((.hireActions, ApprovalUI.column(ending, gap: 16)))
        } else if isOpen {
            let labels = Set(ask.options?.map(\.label) ?? [])
            if !retiring && proposal.undisplayedChangeCount > 0 {
                sections.append((.hireNote, layout.note(String(localized: .Asks.hireReviewAllChanges))))
            }
            if input.declining && labels.contains("Decline") {
                sections.append((.hireActions, makeHireReply(ask, head: input.head, layout: layout)))
            } else {
                var controls: [UIView] = []
                let decline = labels.contains("Decline") ? layout.capsule(String(localized: .Asks.hireDecline), enabled: canSend) { [weak self] in
                    self?.showHireReply()
                } : nil
                if proposal.canApprove && labels.contains("Approve") {
                    if retiring {
                        let hold = HireDecisionHold(String(localized: .Asks.retireHold(name: proposal.name)), traits: layout.traits, enabled: canSend,
                            accessibleConfirmation: { [weak self] in self?.confirmAccessibleRetirement(ask, name: proposal.name) },
                            approved: { [weak self] in self?.sendHireAnswer("Approve", ask: ask) })
                        controls.append(hold)
                    } else {
                        controls.append(layout.capsule(String(localized: .Asks.hireButton(name: proposal.name)), kind: .primary, enabled: canSend) { [weak self] in
                            self?.sendHireAnswer("Approve", ask: ask)
                        })
                    }
                }
                if !retiring && proposal.canApprove && input.canChange {
                    let edit = layout.capsule(String(localized: .Asks.hireChangeFirst), enabled: canSend) { [weak self] in self?.changeHireProposal?(ask, proposal) }
                    controls.append(decline.map { layout.pair(edit, $0) } ?? edit)
                } else if let decline { controls.append(decline) }
                sections += controls.map { (.hireActions, $0) }
            }
        } else if let notice = model.actionNotice, notice.requestID == ask.requestID {
            sections.append((.hireActions, layout.note(notice.text)))
        }
        if let message = model.status(for: ask.requestID).message { sections.append((.status, ApprovalUI.warning(message))) }
        pageSections = sections
        var rows = AskPageUI.rows(sections.map(\.view), gap: 16)
        if !retiring, let index = sections.lastIndex(where: { $0.id == .hireActions }),
           index > 0, sections[index - 1].id == .hireActions {
            rows[index].before = 8
        }
        return rows
    }

    private func showHireReply() {
        hireDeclining = true
        view.layoutIfNeeded()
        let end = max(0, scroll.contentSize.height - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: end), animated: true)
    }

    private func makeHireReply(_ ask: AskRequest, head: String?, layout: HireDecisionLayout) -> UIView {
        let prompt = String(localized: .Asks.hireTellWhy(name: head))
        let editor = mentionEditors[hireReplyKey] ?? MentionTextBoxView(placeholder: "", text: freeText,
            font: PaperText.font(.subheadline, category: layout.traits.preferredContentSizeCategory),
            accessibilityIdentifier: hireReplyKey, source: mentionSource)
        registerEditor(editor, key: hireReplyKey)
        editor.text = freeText
        editor.editor.accessibilityLabel = prompt
        let voice = voiceInput(for: editor, key: hireReplyKey, ask: ask)
        let row = VoiceInputEditorRow(editor: editor, voice: voice) { [weak editor] width in
            editor?.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height ?? 0
        }
        let card = AskPageCard(ApprovalUI.padded(row, horizontally: 2), radius: 18, castsShadow: false)
        let back = layout.capsule(String(localized: .Asks.hireBack), enabled: canSend) { [weak self, weak editor] in
            editor?.editor.resignFirstResponder()
            self?.hireDeclining = false
        }
        let decline = layout.capsule(String(localized: .Asks.actDecline), kind: .destructive, enabled: canSend && replyFits(freeText)) { [weak self] in
            guard let self else { return }
            sendHireAnswer("Decline", ask: ask, reply: freeText)
        }
        let controls = ApprovalUI.column([layout.fact(prompt, card), layout.pair(back, decline)], gap: 12)
        editor.onHeightChange = { [weak self, weak editor] in
            if let editor { self?.relayoutContent(from: editor) }
        }
        editor.onChange = { [weak self, weak voice, weak decline] text in
            guard let self else { return }
            editFreeText(text)
            voice?.fieldDidChange()
            decline?.setEnabled(canSend && replyFits(text))
        }
        editor.onFocus = { [weak self, weak controls] focused in
            if focused, let controls { self?.revealCard(controls) }
        }
        return controls
    }

    private func replyFits(_ reply: String) -> Bool {
        reply.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count <= 2_000
    }

    private func sendHireAnswer(_ answer: String, ask: AskRequest, reply: String? = nil) {
        send(.hireDecision) { [weak self] in
            guard let self, let updated = await model.submitHireDecision(answer, ask: ask, reply: reply) else { return }
            if answer == "Decline" {
                voiceInputs[hireReplyKey]?.textSent()
                mentionEditors[hireReplyKey]?.editor.resignFirstResponder()
                editFreeText("")
                model.clearDraftField(\.answer, requestID: ask.requestID)
            }
            didUpdateRecord(updated)
        }
    }

    private func confirmAccessibleRetirement(_ ask: AskRequest, name: String) {
        let words = HireDecisionLayout(traits: traitCollection)
        let alert = UIAlertController(title: String(localized: .Asks.retireConfirm(name: name)), message: words.retireNote(name), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: .Asks.hireBack), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: .Asks.retireAction(name: name)), style: .destructive) { [weak self] _ in
            self?.sendHireAnswer("Approve", ask: ask)
        })
        present(alert, animated: true)
    }
}
