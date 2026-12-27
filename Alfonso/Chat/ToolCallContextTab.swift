import UIKit

@MainActor
final class ToolCallContextTab: UIScrollView {
    typealias Read = @MainActor () async throws -> RequestContextReply

    private enum CallID: Hashable {
        case key(String)
        case position(Int64, Int)
        case runnerID(String)
        case unkeyed(AgentToolCall)

        init(_ call: AgentToolCall) {
            if let key = call.callKey { self = .key(key) }
            else if let ordinal = call.messageOrdinal { self = .position(ordinal, call.partIndex ?? call.index) }
            else if let id = call.callID { self = .runnerID(id) }
            else { self = .unkeyed(call) }
        }
    }

    private enum Answer {
        case reply(RequestContextReply)
        case failed
    }

    private enum Trigger: Equatable {
        case shown, transcript
    }

    private struct Flight {
        let generation: UInt64
        let task: Task<Void, Never>
    }

    private let read: Read
    private let computer: String?
    private let stack = UIStackView()
    private var callID: CallID
    private var name: String
    private var shown = false
    private var generation: UInt64 = 0
    private var visibleGeneration: UInt64?
    private var flights: [CallID: Flight] = [:]
    private var terminal: [CallID: RequestContextReply] = [:]
    private var followUp: Trigger?
    private var answer: Answer?

    init(call: AgentToolCall, computerName: String?, read: @escaping Read) {
        self.read = read
        computer = computerName
        callID = CallID(call)
        name = call.name
        super.init(frame: .zero)
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: frameLayoutGuide.widthAnchor, constant: -40),
        ])
        draw()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { for flight in flights.values { flight.task.cancel() } }

    func setCall(_ call: AgentToolCall) {
        invalidateRead()
        callID = CallID(call)
        name = call.name
        answer = terminal[callID].map(Answer.reply)
        setContentOffset(.zero, animated: false)
        draw()
        request(.shown)
    }

    func setShown(_ isShown: Bool) {
        guard shown != isShown else { return }
        shown = isShown
        if shown { request(.shown) }
        else { invalidateRead() }
    }

    func transcriptChanged() { request(.transcript) }

    private func invalidateRead() {
        visibleGeneration = nil
        followUp = nil
        // A cancelled client may still return a reply. Keep the slot until it
        // returns so stepping back cannot start a second read for the same call.
        flights[callID]?.task.cancel()
    }

    private func request(_ trigger: Trigger) {
        guard shown else { return }
        if flights[callID] != nil {
            if followUp != .shown { followUp = trigger }
            return
        }
        switch answer {
        case nil, .reply(.contextNotReady): break
        case .failed where trigger == .shown: break
        default: return
        }

        generation &+= 1
        let generation = generation, id = callID
        visibleGeneration = generation
        let task = Task { [weak self, read] in
            let result: Answer?
            do {
                try Task.checkCancellation()
                result = .reply(try await read())
            } catch {
                result = Task.isCancelled ? nil : .failed
            }
            self?.finish(id: id, generation: generation, answer: result)
        }
        flights[id] = Flight(generation: generation, task: task)
    }

    private func finish(id: CallID, generation: UInt64, answer result: Answer?) {
        guard flights[id]?.generation == generation else { return }
        flights[id] = nil
        guard shown, id == callID else { return }
        let next = followUp
        followUp = nil
        if visibleGeneration == generation, let result {
            visibleGeneration = nil
            answer = result
            switch result {
            case .reply(let reply) where reply.isFinalRefusal: terminal[id] = reply
            default: break
            }
            draw()
        }
        if let next { request(next) }
    }
}

private extension ToolCallContextTab {
    func draw() {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        stack.addArrangedSubview(label(name, style: .headline, code: true, header: true))
        switch answer {
        case .reply(.plan(let plan)):
            if let tool = plan.tools.first(where: { $0.name == name }) {
                drawTool(tool)
            } else {
                status(String(localized: .Chat.toolNotThere))
            }
        case .reply(.noPlan): status(String(localized: .Chat.toolNoList))
        case .reply(.contextNotReady): status(String(localized: .Chat.toolListNotReady))
        case .reply(.unsupported): status(String(localized: .Chat.toolListUnsupported))
        case .reply(.tooLarge): status(String(localized: .Chat.toolListTooLarge))
        case .reply(.missingOperation): status(String(localized: .Chat.toolListMissing(computer: computer)))
        case .failed: status(String(localized: .Chat.toolListFailed))
        case nil: status(String(localized: .Chat.toolListReading))
        }
    }

    func status(_ text: String) {
        let line = label(text, style: .footnote, muted: true)
        line.accessibilityIdentifier = "call-page-tool-status"
        stack.addArrangedSubview(line)
    }

    func drawTool(_ tool: RequestContextReply.Tool) {
        let count = ChatFold.thousands(UInt64(max(tool.tokens.count, 0)))
        let estimate = tool.tokens.exact ? "" : "~"
        stack.addArrangedSubview(label([
            String(localized: .Chat.toolFrom(provider: tool.provider)),
            String(localized: .Chat.toolTokensEach(number: "\(estimate)\(count)", count: Int(clamping: tool.tokens.count))),
        ].joined(separator: " · "),
                                       style: .footnote, muted: true))
        stack.addArrangedSubview(label(String(localized: .Chat.toolNow),
                                       style: .footnote, muted: true))
        addSection(String(localized: .Chat.toolTold))
        stack.addArrangedSubview(label(tool.description.isEmpty ? String(localized: .Chat.notReported) : tool.description, style: .body))

        let parameters = tool.parameters
        guard !parameters.isEmpty else { return }
        addSection(String(localized: .Chat.toolParameters))
        let card = UIStackView()
        card.axis = .vertical
        card.spacing = 6
        card.backgroundColor = AgentPagePalette.UIColors.card
        card.layer.cornerRadius = 16
        card.layer.cornerCurve = .continuous
        card.isLayoutMarginsRelativeArrangement = true
        card.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        for parameter in parameters {
            let words = [parameter.name, parameter.type, parameter.required ? String(localized: .Chat.toolRequired) : nil]
                .compactMap { $0 }.joined(separator: " · ")
            let term = label(words, style: .subheadline, code: true)
            card.addArrangedSubview(term)
            if let description = parameter.description {
                card.setCustomSpacing(3, after: term)
                card.addArrangedSubview(label(description, style: .footnote, muted: true))
            }
        }
        stack.addArrangedSubview(card)
    }

    func addSection(_ title: String) {
        let rule = UIView()
        rule.backgroundColor = AgentPagePalette.UIColors.hairline
        rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
        stack.addArrangedSubview(rule)
        stack.addArrangedSubview(label(title, style: .headline, header: true))
    }

    func label(_ text: String, style: UIFont.TextStyle, muted: Bool = false,
               code: Bool = false, header: Bool = false) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = muted ? AgentPagePalette.UIColors.inkSoft : AgentPagePalette.UIColors.ink
        if code {
            let base = UIFontDescriptor.preferredFontDescriptor(withTextStyle: style,
                compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
            label.font = UIFontMetrics(forTextStyle: style).scaledFont(
                for: .monospacedSystemFont(ofSize: base, weight: header ? .semibold : .regular),
                compatibleWith: traitCollection)
        } else {
            label.font = .preferredFont(forTextStyle: style, compatibleWith: traitCollection)
        }
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        if header { label.accessibilityTraits.insert(.header) }
        return label
    }
}
