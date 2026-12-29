import UIKit

/// A value captured before measuring prose. Registry updates cannot change the
/// attachments in a row that has already been measured.
struct MentionDisplaySnapshot: Hashable, @unchecked Sendable {
    struct Item: Hashable {
        let target: MentionTarget
        let agentID: String?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.target == rhs.target && lhs.agentID == rhs.agentID
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(target.name)
            hasher.combine(agentID)
            hasher.combine(target.creature.map(ObjectIdentifier.init))
        }
    }

    var items: [Item] = []

    func item(named name: String) -> Item? {
        items.first { $0.target.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// The library finds `@Ada` in any text, but `@Tax Help` only when it's told that somebody has that name.
    var namesOfSeveralWords: [String] {
        items.map(\.target.name).filter { $0.contains(where: \.isWhitespace) }
    }

    @MainActor static func drawn(in string: NSAttributedString) -> Self {
        var items: [Item] = []
        string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard let chip = value as? MentionChipAttachment else { return }
            let url = string.attribute(.link, at: range.location, effectiveRange: nil) as? URL
            let id = url?.scheme == "cortexkit-mention-agent" ? String(url!.path.dropFirst()).removingPercentEncoding : nil
            items.append(Item(target: chip.target, agentID: id))
        }
        return Self(items: items)
    }

    @MainActor static func fleet(directory: AgentCreatureDirectory = .shared, personName: String? = nil) -> Self {
        var seen = Set<String>()
        var items = directory.entries.values.sorted { $0.agentID < $1.agentID }
            .filter { seen.insert($0.name.lowercased()).inserted }
            .map { Item(target: .agent($0.name, detail: "", creature: $0.creature, tint: $0.tint), agentID: $0.agentID) }
        if let personName = personName ?? MentionDisplay.personName, !personName.isEmpty {
            items.insert(Item(target: .person(personName, detail: ""), agentID: nil), at: 0)
        }
        return Self(items: items)
    }

    @MainActor static func room(members: [MentionTarget], agents: Self? = nil) -> Self {
        let fleet = agents ?? .fleet()
        var items = members.filter { $0.name.lowercased() != "all" }.map { target in
            Item(target: target, agentID: target.kind == .agent ? fleet.item(named: target.name)?.agentID : nil)
        }
        items.append(Item(target: .everyone(), agentID: nil))
        // Agents outside the room do not wake on a mention, so remain words.
        return Self(items: items)
    }
}

enum MentionDisplay {
    @TaskLocal static var snapshot: MentionDisplaySnapshot?
    @MainActor static var current: MentionDisplaySnapshot { snapshot ?? .fleet() }
    @MainActor final class State {
        /// Learned only from room snapshots during this launch, never persisted.
        var personName: String?
        var openAgent: ((String) -> Void)?
    }

    @MainActor static var personName: String? {
        get { AppStores.current.mentionDisplay.personName }
        set { AppStores.current.mentionDisplay.personName = newValue }
    }

    @MainActor static var openAgent: ((String) -> Void)? {
        get { AppStores.current.mentionDisplay.openAgent }
        set { AppStores.current.mentionDisplay.openAgent = newValue }
    }

    @MainActor @discardableResult static func open(_ url: URL) -> Bool {
        guard url.scheme == "cortexkit-mention-agent" else { return false }
        let id = String(url.path.dropFirst()).removingPercentEncoding ?? ""
        if !id.isEmpty { openAgent?(id) }
        return true
    }

    /// Temporary links let the Markdown parser carry byte-indexed mention spans
    /// through emphasis and escapes. Only library spans get these markers.
    static func marked(_ source: String, snapshot: MentionDisplaySnapshot) -> String {
        let spans = TextReferenceLinks.mentions(in: source, names: snapshot.namesOfSeveralWords).compactMap { span -> TextReferenceLinks.Reference? in
            guard snapshot.item(named: span.target) != nil,
                  let encoded = span.target.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            else { return nil }
            return .init(start: span.start, end: span.end, kind: span.kind, target: "cortexkit-mention:///" + encoded)
        }
        return TextReferenceLinks.injecting(spans, into: source)
    }

    static func chip(for url: URL, font: UIFont, attributes: [NSAttributedString.Key: Any],
                     snapshot: MentionDisplaySnapshot, deferImage: Bool = false) -> NSAttributedString? {
        guard url.scheme == "cortexkit-mention",
              let item = snapshot.item(named: String(url.path.dropFirst()).removingPercentEncoding ?? "")
        else { return nil }
        var attributes = attributes
        attributes[.link] = item.agentID.flatMap(agentURL)
        if deferImage {
            let text = NSMutableAttributedString(attachment: DeferredMentionChip(target: item.target, font: font))
            text.addAttributes(attributes, range: NSRange(location: 0, length: 1))
            return text
        }
        return MentionChip.attributed(item.target, font: font, attributes: attributes)
    }

    static func agentURL(_ id: String) -> URL? {
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "cortexkit-mention-agent:///" + encoded)
    }
}

extension AppStores {
    @MainActor var mentionDisplay: MentionDisplay.State { mainStore { MentionDisplay.State() } }
}

/// A transcript keeps the snapshot paired with its exact height, including
/// while a cell is off screen. A different width or content measures afresh.
@MainActor
final class TranscriptMentionSnapshots {
    private var width: CGFloat?
    private var values: [String: (String, MentionDisplaySnapshot)] = [:]
    private let capture: () -> MentionDisplaySnapshot

    init(capture: @escaping () -> MentionDisplaySnapshot = { MentionDisplay.current }) {
        self.capture = capture
    }

    func snapshot(for entry: AlfonChatEntry, width: CGFloat) -> MentionDisplaySnapshot {
        if self.width != width {
            self.width = width
            values.removeAll()
        }
        let source: String
        switch entry {
        case let .sent(message), let .heldSend(message, _): source = message.text
        case let .turn(message): source = message.text + "\n" + message.reasoningText
        case let .display(_, display): source = display.text
        default: source = entry.id
        }
        if let kept = values[entry.id], kept.0 == source { return kept.1 }
        let next = capture()
        values[entry.id] = (source, next)
        return next
    }

    func retain(ids: Set<String>) {
        values = values.filter { ids.contains($0.key) }
    }
}
