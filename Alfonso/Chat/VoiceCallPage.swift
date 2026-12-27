import UIKit

/// The whole conversation of a voice call, opened from its card in the chat.
/// The words are shown as they were spoken: nothing in them is read as markup.
final class VoiceCallPage: ChatSidePage {
    private let route: VoiceCallRoute
    private let navigator: ScreenNavigator?
    private let now: Date

    init(route: VoiceCallRoute, navigator: ScreenNavigator? = nil, now: Date = Date()) {
        self.route = route
        self.navigator = navigator
        self.now = now
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let creature = route.agentID.flatMap { AgentCreatureDirectory.shared.entry(agentID: $0)?.creature }
        bar = PaperPageTopBar(title: String(localized: .Chat.callWith(name: route.agentName)), titleImage: creature) { [weak self] in self?.close() }
        list.gap = 8
        topPadding = 4
        bottomPadding = 24
    }

    private func close() {
        if let navigator { navigator.close() } else { navigationController?.popViewController(animated: true) }
    }

    /// "Today, 14:06 · 6 min · Camera on". Nothing about the camera when it
    /// was off or nobody knows.
    static func facts(of call: VoiceCallRecord, now: Date, locale: Locale = .current) -> String {
        let calendar = Calendar.current, values = SentenceValues(now: now, locale: locale)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: call.startedAt),
                                           to: calendar.startOfDay(for: now)).day
        let day = days == 0 ? String(localized: .Chat.callToday) : days == 1 ? String(localized: .Chat.callYesterday)
            : values.day(call.startedAt, month: .abbreviated, year: .always)
        let start = "\(day), \(values.time(call.startedAt))"
        return ([start, call.length] + (call.camera == true ? [String(localized: .Chat.callCameraOn)] : [])).joined(separator: " \u{b7} ")
    }

    private struct Spoken: Sendable {
        let index: Int
        let line: VoiceCallRecord.Line
        /// Whether somebody else spoke before this line.
        let changesSpeaker: Bool
    }

    override func placeRows(width: CGFloat, category: UIContentSizeCategory, geometryChanged: Bool) {
        let inner = max(1, width - Self.side * 2)
        let quiet = PaperText.font(.footnote, category: category)
        var before = [Self.note("facts", Self.facts(of: route.call, now: now), font: quiet, width: inner, alignment: .center, below: 10)]
        if route.call.omittedLines > 0 {
            before.append(Self.note("beginning", String(localized: .Chat.callBeginning),
                                    font: quiet, width: inner, alignment: .center, below: 8))
        }
        let lines = route.call.lines
        let spoken = lines.enumerated().map { index, line in
            Spoken(index: index, line: line, changesSpeaker: index > 0 && lines[index - 1].isPersons != line.isPersons)
        }
        let body = PaperText.font(.body, category: category)
        let name = route.agentName
        placeMeasuredRows(before: before, inputs: spoken, after: passedOn(width: inner, category: category),
                          id: { "line-\($0.index)" }, estimate: 60, startingAt: geometryChanged ? .top : nil,
                          measurement: .batched { Self.bubble($0.line, width: inner, font: body) }) { spoken, bubble in
            let above: CGFloat = spoken.changesSpeaker ? 6 : 0
            return ChatSideRow(id: "line-\(spoken.index)", height: bubble.size.height + above) {
                let view = UIView()
                let drawn = bubble.make()
                drawn.frame = CGRect(x: Self.side + (spoken.line.isPersons ? inner - bubble.size.width : 0), y: above,
                                     width: bubble.size.width, height: bubble.size.height)
                drawn.accessibilityContainerType = .semanticGroup
                drawn.accessibilityLabel = spoken.line.isPersons ? String(localized: .Chat.callYou) : name
                view.addSubview(drawn)
                return view
            }
        }
    }

    private static let side: CGFloat = 18

    private static func note(_ id: String, _ text: String, font: UIFont, width: CGFloat, alignment: NSTextAlignment = .left,
                             above: CGFloat = 0, below: CGFloat = 0) -> ChatSideRow {
        let words = ChatSideText(text: text, font: font, color: AgentPagePalette.UIColors.inkSoft)
        return ChatSideRow(id: id, height: above + words.size(width).height + below) {
            let view = UIView()
            words.add(to: view, x: side, y: above, width: width, alignment: alignment)
            return view
        }
    }

    private static func bubble(_ line: VoiceCallRecord.Line, width: CGFloat, font: UIFont) -> MenuBox {
        // The other side keeps a little room free, so it's clear who speaks.
        let words = MenuBox.text(line.text, font, AgentPagePalette.UIColors.ink, width: width * 0.86 - 24, selectable: true)
        return MenuBox(size: CGSize(width: words.size.width + 24, height: words.size.height + 20)) {
            let surface = UIView()
            surface.backgroundColor = line.isPersons ? AgentPagePalette.UIColors.bubble : AgentPagePalette.UIColors.transcriptCard
            surface.layer.cornerRadius = 16
            surface.layer.cornerCurve = .continuous
            let text = words.make()
            text.frame = CGRect(x: 12, y: 10, width: words.size.width, height: words.size.height)
            surface.addSubview(text)
            return surface
        }
    }

    /// The messages that the call passed on, each a way to its place in the
    /// chat. The record doesn't say at which line one was passed on, so they
    /// stand below the talk.
    private func passedOn(width: CGFloat, category: UIContentSizeCategory) -> [ChatSideRow] {
        guard !route.passedOn.isEmpty else { return [] }
        let title = Self.note("passed-on", String(localized: .Chat.callPassedOn(name: route.agentName)), font: PaperText.font(.footnote, category: category, weight: .semibold),
                              width: width, above: 16)
        let body = PaperText.font(.subheadline, category: category)
        let rows = route.passedOn.map { message in
            MenuBox.text(message.words.map { "\u{ab}\($0)\u{bb}" } ?? String(localized: .Chat.callFrom), body, PaperPalette.ink, width: width - 32 - 24)
                .inset(top: 13, bottom: 13, width: width - 32)
                .action(message.words ?? String(localized: .Chat.callFrom)) { [weak self] in self?.show(message) }
        }
        let card = MenuBox.scrollGroup(rows, width: width, top: 0, style: .paper)
        return [title, ChatSideRow(id: "passed-on-messages", height: card.size.height) {
            let view = UIView()
            let drawn = card.make()
            drawn.frame = CGRect(origin: CGPoint(x: Self.side, y: 0), size: card.size)
            view.addSubview(drawn)
            return view
        }]
    }

    private func show(_ message: VoiceCallRoute.PassedOn) {
        close()
        route.chat?.screen?.showPassedOn(message.name)
    }
}
