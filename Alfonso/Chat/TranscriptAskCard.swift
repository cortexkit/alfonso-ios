import Observation
import SubcChatAskSupport
import UIKit

struct TranscriptAskQuestion: Equatable {
    let text: String
    let questionCount: Int?

    init?(_ call: AgentToolCall) {
        guard call.name == "ask" else { return nil }
        let input = Self.input(call) ?? [:]
        guard input["action"] == nil || input["action"] as? String == "create" else { return nil }
        let form = input["form"] as? [String: Any] ?? input
        if let count = (form["questions"] as? [Any])?.count ?? (form["questionCount"] as? Int), count > 0,
           let title = (form["title"] ?? input["question"]) as? String, !title.isEmpty {
            text = title
            questionCount = count
        } else if let question = input["question"] as? String, !question.isEmpty {
            text = question
            questionCount = nil
        } else {
            return nil
        }
    }

    var formDetail: String? { questionCount.map { String(localized: .Chat.askCardQuestions(count: $0)) } }

    private static func input(_ call: AgentToolCall) -> [String: Any]? {
        let projected = call.input.flatMap(ToolCallJSON.decode) as? [String: Any]
        let arguments = ToolCallJSON.decode(call.argumentsJSON) as? [String: Any]
        guard projected != nil || arguments != nil else { return nil }
        return (arguments ?? [:]).merging(projected ?? [:]) { _, projected in projected }
    }
}

enum TranscriptAskRecord: Equatable {
    case checking
    case notFiled
    case closed
    case filed(String)

    static func askID(in record: String) -> String? {
        guard let object = ToolCallJSON.decode(record) as? [String: Any],
              let id = object["askId"] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// The Fonso that the question went to instead of the person.
    static func recipientID(in record: String) -> String? {
        let id = (ToolCallJSON.decode(record) as? [String: Any])?["recipientAgent"] as? String
        return id?.isEmpty == false ? id : nil
    }
}

/// The Fonso that a card's question went to. The person can only read it.
struct TranscriptAskRecipient: Equatable {
    let id: String
    var name: String?
    /// Who answered, usually the recipient.
    var answerer: String?
    var creature: UIImage?
}

@MainActor
final class TranscriptAskCard: UIControl {
    private static let inset: CGFloat = 12
    private static let vertical: CGFloat = 10
    private static let gap: CGFloat = 6
    private static let line: CGFloat = 16
    private static let questionFont: UIFont = {
        let font = UIFont.systemFont(ofSize: 16)
        return font.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: 16) } ?? font
    }()

    private let question: TranscriptAskQuestion
    private let glyph = UIImageView(image: UIImage(systemName: "arrow.right", withConfiguration:
        UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
    private let caption = UILabel()
    private let title: UILabel
    private let detail = UILabel()
    private let statusLabel = UILabel()
    private var askID: String?
    private let open: ((String) -> Void)?
    typealias State = (record: TranscriptAskRecord, ask: AskRequest?, isOpen: Bool, recipient: TranscriptAskRecipient?)
    private var readState: (@MainActor () -> State)?
    private var fetch: (@MainActor (String) async -> Void)?
    private var fetched: Set<String> = []

    init(question: TranscriptAskQuestion, open: ((String) -> Void)? = nil) {
        self.question = question
        self.open = open
        title = Self.questionLabel(for: question)
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.transcriptCard
        layer.cornerRadius = 12
        layer.borderWidth = 0.5
        glyph.tintColor = AgentPagePalette.UIColors.inkFaint
        glyph.contentMode = .center
        caption.text = String(localized: .Chat.askAsksYou)
        detail.text = question.formDetail
        for label in [caption, detail, statusLabel] {
            label.font = .systemFont(ofSize: 12)
            label.textColor = AgentPagePalette.UIColors.inkFaint
            label.lineBreakMode = .byTruncatingTail
        }
        [glyph, caption, title, detail, statusLabel].forEach(addSubview)
        isAccessibilityElement = true
        accessibilityIdentifier = "transcript-ask-card"
        addAction(UIAction { [weak self] _ in
            guard let self, let askID else { return }
            self.open?(askID)
        }, for: .touchUpInside)
        apply(.checking)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func observe(
        _ state: @escaping @MainActor () -> State,
        fetch: @escaping @MainActor (String) async -> Void
    ) {
        readState = state
        self.fetch = fetch
        updateFromStore()
    }

    private func updateFromStore() {
        guard let readState else { return }
        let state = withObservationTracking { readState() } onChange: { [weak self] in
            Task { @MainActor in self?.updateFromStore() }
        }
        apply(state.record, ask: state.ask, isOpen: state.isOpen, recipient: state.recipient)
        // Nothing tells when another Fonso has answered, so each card reads its open question once more.
        let mayBeOld = state.ask == nil || state.recipient != nil && state.ask?.isPending == true
        if case .filed(let id) = state.record, mayBeOld, fetched.insert(id).inserted, let fetch {
            Task { await fetch(id) }
        }
    }

    func apply(_ record: TranscriptAskRecord, ask: AskRequest? = nil, isOpen: Bool = false,
               recipient: TranscriptAskRecipient? = nil) {
        let status: String
        var waiting = false
        switch record {
        case .checking:
            askID = nil
            status = String(localized: .Chat.askChecking)
        case .notFiled:
            askID = nil
            status = String(localized: .Chat.askNotFiled)
        case .closed:
            askID = nil
            // An older computer doesn't let the person read another Fonso's
            // question, so the phone can't know whether it's over.
            status = recipient.map { String(localized: .Chat.askNotYours(name: $0.name)) } ?? String(localized: .Chat.askCardClosed)
        case .filed(let id):
            askID = id
            if isOpen {
                waiting = true
                status = String(localized: .Chat.askWaitingYou)
            } else if let recipient, ask?.isPending == true {
                status = String(localized: .Chat.askWaitingFor(name: recipient.name))
            } else if let ask {
                let isForm = question.questionCount != nil || AskForm.isForm(ask)
                switch AskDetailView.terminalOutcome(ask) {
                case .answered:
                    let answered = recipient.map { String(localized: .Chat.askCardAnswered(name: $0.answerer)) }
                        ?? String(localized: .Chat.askYouAnswered)
                    if !isForm, let answer = ask.answer, let option = ask.options?.first(where: { $0.label == answer }) {
                        status = "\(answered) · \(option.label)"
                    } else {
                        status = answered
                    }
                case .proceeded:
                    let answer: WakeAskAnswer.Answer
                    if isForm { answer = .form(answered: 0, total: 0, followUp: false) }
                    else if let option = ask.answer, !option.isEmpty { answer = .option(option) }
                    else { answer = .text("") }
                    status = WakeAskAnswer(askID: id, question: question.text, answer: answer, by: .default).headline
                case .cancelled, .dismissed:
                    status = AskDetailView.outcomeState(ask)
                case .other:
                    status = ask.state.flatMap { $0.lowercased() == "answered" ? nil : $0 } ?? String(localized: .Chat.askResolved)
                }
            } else {
                status = String(localized: .Chat.askChecking)
            }
        }
        statusLabel.text = status
        statusLabel.textColor = waiting ? AgentPagePalette.UIColors.amber : AgentPagePalette.UIColors.inkFaint
        // As the desktop: an ask that is over says "Asked you" and quiets
        // its mark; one still open, or not read yet, says "Asks you".
        var settled = !waiting
        if case .checking = record { settled = false }
        if settled, case .filed = record, ask == nil || recipient != nil && ask?.isPending == true { settled = false }
        if let recipient {
            let line = AgentNameLine.write { names in
                let name = recipient.name.map { names.mark($0, as: recipient.id) }
                return String(localized: settled ? .Chat.askAsked(name: name) : .Chat.askAsks(name: name))
            }
            InlineCreature.show(line, in: caption, side: 14) { _ in recipient.creature }
        } else {
            caption.text = String(localized: settled ? .Chat.askAskedYou : .Chat.askAsksYou)
        }
        glyph.alpha = settled ? 0.5 : 1
        let tappable = askID != nil && open != nil
        isUserInteractionEnabled = tappable
        accessibilityTraits = tappable ? .button : .staticText
        let ending = status.last.map { ".?!…".contains($0) } == true ? "" : "."
        let asked = question.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = recipient.map { String(localized: .Chat.askSaidTo(name: $0.name, question: asked)) }
            ?? String(localized: .Chat.askSaid(question: asked))
        accessibilityLabel = "\(spoken) \(status)\(ending)"
        accessibilityHint = tappable ? String(localized: .Chat.askOpenHint) : nil
    }

    override func accessibilityActivate() -> Bool {
        guard let askID, let open else { return false }
        open(askID)
        return true
    }

    private static func questionLabel(for question: TranscriptAskQuestion) -> UILabel {
        let label = UILabel()
        label.text = question.text
        label.font = questionFont
        label.textColor = AgentPagePalette.UIColors.ink
        label.numberOfLines = 4
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    private static func questionHeight(_ label: UILabel, width: CGFloat) -> CGFloat {
        ceil(label.sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude)).height)
    }

    static func height(for question: TranscriptAskQuestion, width: CGFloat) -> CGFloat {
        vertical * 2 + line * 2 + gap * 2 + (question.questionCount == nil ? 0 : line)
            + questionHeight(questionLabel(for: question), width: width - inset * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.borderColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: traitCollection).cgColor
        let x = Self.inset, width = max(1, bounds.width - x * 2), line = Self.line, gap = Self.gap
        var y = Self.vertical
        glyph.frame = CGRect(x: x, y: y, width: line, height: line)
        caption.frame = CGRect(x: x + line + gap, y: y, width: max(0, width - line - gap), height: line)
        y += line + gap
        let height = Self.questionHeight(title, width: width)
        title.frame = CGRect(x: x, y: y, width: width, height: height)
        y += height
        if question.questionCount != nil {
            detail.frame = CGRect(x: x, y: y, width: width, height: line)
            y += line
        }
        statusLabel.frame = CGRect(x: x, y: y + gap, width: width, height: line)
    }
}
