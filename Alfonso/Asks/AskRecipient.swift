import SubcChatAskSupport
import UIKit

/// The Fonso that a question lies with, when it isn't the person's to answer.
///
/// A Fonso that another Fonso hired puts its questions to that one. The person
/// may read such a question but never answer it. The reply that has it names
/// this recipient beside the fields of `AskRequest`, which knows none.
struct AskRecipient: Decodable, Equatable, Sendable {
    let agentID: String
    let name: String?

    private enum CodingKeys: String, CodingKey { case agentId, name }

    init(agentID: String, name: String?) {
        self.agentID = agentID
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Never fails, and doesn't look at `kind`: whatever a newer computer names
    /// here isn't the person. A recipient that can't be read must not turn the
    /// question into one the person can answer.
    init(from decoder: any Decoder) {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        self.init(agentID: (try? fields?.decode(String.self, forKey: .agentId)) ?? "",
                  name: try? fields?.decode(String.self, forKey: .name))
    }
}

/// What the page of a question that lies with another Fonso says about it.
struct AskRecipientFacts: Equatable {
    let recipient: AskRecipient
    /// The Fonso that asked. Nil when the phone doesn't know it.
    let askerID: String?
    let askerName: String?
    /// The recipient's name, as the computer gave it or as this phone knows it.
    let name: String?
    /// The name of the Fonso that answered, usually the recipient's.
    let answerer: String?
    /// The pictures of the two Fonsos, by their ids.
    let pictures: [String: UIImage]

    @MainActor
    init(recipient: AskRecipient, answeredBy: String?, ask: AskRequest, directory: AgentCreatureDirectory) {
        self.recipient = recipient
        name = recipient.name ?? directory.entry(agentID: recipient.agentID)?.name
        let head = directory.entry(agentID: ask.askerAgentID) ?? directory.entry(session: ask.askerSessionID)
        // A worker's question can carry its lead's id, and then the Fonso found
        // is the recipient itself, which didn't ask.
        let asking = head.flatMap { $0.agentID == recipient.agentID ? nil : $0 }
        askerID = asking?.agentID
        askerName = asking?.name
        let isRecipient = answeredBy == nil || answeredBy == recipient.agentID
        answerer = isRecipient ? name : directory.entry(agentID: answeredBy)?.name
        pictures = [recipient.agentID, asking?.agentID].compactMap(\.self).reduce(into: [:]) {
            $0[$1] = directory.entry(agentID: $1)?.creature
        }
    }

    /// Says whose question it is, and while it's open, who answers it.
    func line(isPending: Bool) -> AgentNameLine {
        AgentNameLine.write { names in
            let asking = askerName.map { names.mark($0, as: askerID) }
            let resource: LocalizedStringResource
            if let name {
                let marked = names.mark(name, as: recipient.agentID)
                switch (asking, isPending) {
                case let (asking?, true): resource = .Asks.recipientAskedPending(asker: asking, recipient: marked, name: name)
                case (nil, true): resource = .Asks.recipientAskedPendingAFonso(recipient: marked, name: name)
                case let (asking?, false): resource = .Asks.recipientAsked(asker: asking, recipient: marked)
                case (nil, false): resource = .Asks.recipientAskedAFonso(recipient: marked)
                }
            } else {
                resource = .Asks.recipientAskedUnknown(asker: asking)
            }
            return String(localized: resource)
        }
    }

    /// Heads the outcome. A question that ended without an answer says so in
    /// the words of any other.
    @MainActor
    func outcome(_ ask: AskRequest) -> String {
        guard AskDetailView.terminalOutcome(ask) == .answered else { return AskDetailView.outcomeState(ask) }
        return String(localized: .Asks.recipientAnswered(name: answerer))
    }
}

private typealias UI = AskPageUI
private typealias Pal = AskPageUI.Palette
private typealias Font = AskPageFonts

extension AskDetailView {
    /// Nil for a question that is the person's own.
    func recipientFacts(_ ask: AskRequest) -> AskRecipientFacts? {
        model.recipient(of: ask.requestID).map {
            AskRecipientFacts(recipient: $0, answeredBy: model.answererID(of: ask.requestID), ask: ask, directory: referenceDirectory)
        }
    }

    func recipientSection(_ facts: AskRecipientFacts, isPending: Bool) -> UIView {
        let label = UI.text("", Font.body, Pal.inkSoft)
        InlineCreature.show(facts.line(isPending: isPending), in: label, side: InlineCreature.side) { facts.pictures[$0] }
        label.accessibilityIdentifier = "ask-recipient"
        return AskPageColumn([.init(view: label, inset: 4, fillsWidth: false)])
    }

    /// The choices that the other Fonso has, to be read only: nothing in here
    /// takes a tap. Nil for a question that is answered in free words.
    func readOnlyChoices(_ ask: AskRequest) -> UIView? {
        guard AskForm.isForm(ask) else {
            guard let options = ask.options, !options.isEmpty else { return nil }
            return choiceList(String(localized: .Asks.recipientOptionsHeading), options.map {
                choice($0.label, recommended: $0.recommended == true, detail: $0.description, tradeoff: $0.tradeoff)
            })
        }
        guard let round = AskForm.currentRound(of: ask), !round.questions.isEmpty else { return nil }
        let questions = choiceList(String(localized: .Asks.recipientQuestionsHeading(count: round.questions.count)), round.questions.map(readOnlyQuestion))
        let earlier = AskForm.earlierRounds(of: ask)
        guard !earlier.isEmpty else { return questions }
        let answers = AskFormAnswerList(rounds: earlier, project: referenceProject, mentions: .fleet(directory: referenceDirectory),
                                        linkScope: linkScope, ownAnswer: String(localized: .Asks.ownAnswerHeading))
        return UI.column([UI.block(String(localized: .Asks.recipientEarlierAnswers), [answers]), questions], gap: 22)
    }

    private func choiceList(_ title: String, _ cards: [UIView]) -> UIView {
        AskPageColumn([.init(view: UI.section(title), inset: 2, fillsWidth: false)] + cards.map { .init(view: $0, before: 8) })
    }

    private func choice(_ title: String, recommended: Bool, detail: String?, tradeoff: String? = nil) -> UIView {
        var lines: [UIView] = [AskPageLine(body: UI.text(title, Font.option),
            trailing: recommended ? UI.text(String(localized: .Asks.askRecommended), Font.meta, Pal.amber) : nil, topAligned: true, alignsTextBaseline: true)]
        if let detail, !detail.isEmpty { lines.append(inline(detail, color: Pal.inkSoft)) }
        if let tradeoff, !tradeoff.isEmpty { lines.append(UI.text(tradeoff, Font.meta, Pal.inkFaint)) }
        // An option that can be tapped casts a shadow. These lie flat.
        return AskPageCard(UI.column(lines, gap: 4), radius: 16, castsShadow: false)
    }

    private func readOnlyQuestion(_ question: AskFormQuestion) -> UIView {
        var rows = [inline(question.title, font: AgentBoardRow.Font.question.ui)]
        if let subtitle = question.subtitle, !subtitle.isEmpty { rows.append(inline(subtitle, color: Pal.inkSoft)) }
        if let options = question.options, !options.isEmpty {
            rows += options.map { option in
                let recommended = switch question.recommended {
                case let .string(value)?: value == option.id
                case let .array(items)?: items.contains(.string(option.id))
                default: false
                }
                return choice(option.label, recommended: recommended, detail: option.detail)
            }
        } else if let recommended = question.recommended, recommended != .null {
            // For a text or a number, the answer that the asking Fonso proposes.
            rows.append(choice(AskForm.answerText(recommended, for: question, own: String(localized: .Asks.ownAnswerHeading)), recommended: true, detail: nil))
        }
        return AskPageCard(UI.column(rows, gap: 8), radius: 18)
    }
}
