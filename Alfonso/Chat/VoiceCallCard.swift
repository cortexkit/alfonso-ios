import UIKit

/// What a voice call leaves in the chat when it ends: when it was, how long
/// it took, and what was said. Voice and Media records it.
struct VoiceCallRecord: Codable, Hashable, Sendable {
    struct Line: Codable, Hashable, Sendable {
        /// Spoken by the person, and otherwise by the voice of the Fonso.
        let isPersons: Bool
        let text: String
    }

    /// A number, not a `Date`: a message holds this record, and Foundation's
    /// type would make every message slower to pass around.
    let startedAtMs: Int64
    let duration: TimeInterval
    /// Whether the camera was on; nil when nobody knows.
    let camera: Bool?
    /// Empty when the words of the call were lost.
    let lines: [Line]
    /// How many lines are missing at the beginning. A record has room for
    /// about a quarter of an hour of talk.
    let omittedLines: Int

    var startedAt: Date { Date(timeIntervalSince1970: Double(startedAtMs) / 1000) }
    var wasKept: Bool { !lines.isEmpty }

    /// "45 s", "6 min", "1 h 5 min".
    var length: String {
        duration < 60 ? ShellsWording.duration(duration) : ShellsWording.minutes(duration)
    }
}

extension VoiceCallRecord {
    private struct Wire: Decodable {
        struct Line: Decodable {
            let who: String
            let text: String
        }

        let startedAtMs: Int64
        let durationMs: Int64
        let camera: Bool?
        let lines: [Line]
        let omittedLines: Int

        enum CodingKeys: String, CodingKey {
            case startedAtMs = "started_at_ms", durationMs = "duration_ms", camera, lines, omittedLines = "omitted_lines"
        }
    }

    /// Nil for a record of another view or version, and for one that can't be read.
    init?(_ record: NoticeRecord) {
        let view = record.view.split(separator: ":", omittingEmptySubsequences: false)
        guard view.count == 4, view[0] == "nv1", !view[1].isEmpty, view[2] == "call", view[3] == "1",
              let bytes = try? JSONEncoder().encode(record.data),
              let wire = try? JSONDecoder().decode(Wire.self, from: bytes) else { return nil }
        startedAtMs = wire.startedAtMs
        duration = Double(max(0, wire.durationMs)) / 1000
        camera = wire.camera
        lines = wire.lines.filter { !$0.text.allSatisfy(\.isWhitespace) }.map { Line(isPersons: $0.who == "person", text: $0.text) }
        omittedLines = max(0, wire.omittedLines)
    }
}

/// The card where a call ended, "Call · 6 min". It opens what was said.
///
/// Its height is fixed, so the chat knows it before the card is there.
@MainActor
final class VoiceCallCard: UIControl {
    static let height: CGFloat = 56
    static let accessibilityID = "transcript-voice-call"

    private let onOpen: () -> Void

    init(call: VoiceCallRecord, onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.transcriptCard
        layer.cornerRadius = 12
        layer.cornerCurve = .continuous
        isEnabled = call.wasKept

        // The phone that lies on its back, as on the button that ends a call.
        let icon = UIImageView(image: UIImage(systemName: "phone.down.fill"))
        icon.tintColor = AgentPagePalette.UIColors.inkSoft
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)

        let title = UILabel()
        title.text = "\(String(localized: .Chat.callTitle)) \u{b7} \(call.length)"
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = AgentPagePalette.UIColors.ink

        let time = SentenceValues().time(call.startedAt)
        let offer = call.wasKept ? String(localized: .Chat.callRead) : String(localized: .Chat.callNotKept)
        let detail = UILabel()
        detail.text = "\(time) \u{b7} \(offer)"
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = AgentPagePalette.UIColors.inkSoft

        let words = UIStackView(arrangedSubviews: [title, detail])
        words.axis = .vertical
        words.spacing = 1

        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.tintColor = AgentPagePalette.UIColors.inkSoft
        chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.isHidden = !call.wasKept

        let row = UIStackView(arrangedSubviews: [icon, words, chevron])
        row.alignment = .center
        row.spacing = 12
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        isAccessibilityElement = true
        accessibilityIdentifier = Self.accessibilityID
        accessibilityLabel = "\(String(localized: .Chat.callTitle)), \(call.length), \(time). \(offer)"
        accessibilityTraits = call.wasKept ? .button : .staticText
        addTarget(self, action: #selector(open), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }

    @objc private func open() { onOpen() }
}
