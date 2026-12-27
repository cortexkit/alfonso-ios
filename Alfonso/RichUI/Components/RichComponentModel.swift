import Foundation

/// A JSON value that keeps object members in their written order.
///
/// The library's tree JSON carries meaning in member order: a Table with no
/// `columns` shows the first row's keys in the order they were written, and
/// Foundation's JSON decoders hand objects back as unordered dictionaries.
indirect enum RichJSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(String)
    case string(String)
    case array([RichJSON])
    case object([(key: String, value: RichJSON)])

    static func == (lhs: RichJSON, rhs: RichJSON) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.number(a), .number(b)): return a == b
        case let (.string(a), .string(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.object(a), .object(b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.key == $1.key && $0.value == $1.value }
        default: return false
        }
    }

    subscript(key: String) -> RichJSON? {
        guard case .object(let members) = self else { return nil }
        return members.first { $0.key == key }?.value
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var array: [RichJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var members: [(key: String, value: RichJSON)]? {
        if case .object(let value) = self { return value }
        return nil
    }

    static func parse(_ text: String) -> RichJSON? {
        var parser = Parser(bytes: Array(text.utf8))
        guard let value = parser.value() else { return nil }
        parser.skipSpace()
        return parser.index == parser.bytes.count ? value : nil
    }

    /// A small recursive-descent reader for the library's own output. It
    /// refuses anything malformed rather than guessing, and it bounds
    /// nesting the way the library's decoder does.
    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        var depth = 0

        mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func literal(_ word: String, _ result: RichJSON) -> RichJSON? {
            let utf8 = Array(word.utf8)
            guard bytes.count - index >= utf8.count, Array(bytes[index..<index + utf8.count]) == utf8 else { return nil }
            index += utf8.count
            return result
        }

        mutating func value() -> RichJSON? {
            skipSpace()
            guard index < bytes.count, depth < 128 else { return nil }
            switch bytes[index] {
            case UInt8(ascii: "{"): return object()
            case UInt8(ascii: "["): return list()
            case UInt8(ascii: "\""): return string().map(RichJSON.string)
            case UInt8(ascii: "t"): return literal("true", .bool(true))
            case UInt8(ascii: "f"): return literal("false", .bool(false))
            case UInt8(ascii: "n"): return literal("null", .null)
            default: return number()
            }
        }

        mutating func object() -> RichJSON? {
            index += 1
            depth += 1
            defer { depth -= 1 }
            var members: [(key: String, value: RichJSON)] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object(members) }
            while true {
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: "\""), let key = string() else { return nil }
                skipSpace()
                guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { return nil }
                index += 1
                guard let value = value() else { return nil }
                members.append((key, value))
                skipSpace()
                guard index < bytes.count else { return nil }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                if bytes[index] == UInt8(ascii: "}") { index += 1; return .object(members) }
                return nil
            }
        }

        mutating func list() -> RichJSON? {
            index += 1
            depth += 1
            defer { depth -= 1 }
            var items: [RichJSON] = []
            skipSpace()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
            while true {
                guard let item = value() else { return nil }
                items.append(item)
                skipSpace()
                guard index < bytes.count else { return nil }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                if bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
                return nil
            }
        }

        mutating func number() -> RichJSON? {
            let start = index
            while index < bytes.count, "+-0123456789.eE".utf8.contains(bytes[index]) { index += 1 }
            guard index > start, let text = String(bytes: bytes[start..<index], encoding: .utf8), Double(text) != nil else { return nil }
            return .number(text)
        }

        mutating func hex4() -> UInt32? {
            guard bytes.count - index >= 4, let text = String(bytes: bytes[index..<index + 4], encoding: .ascii),
                  let value = UInt32(text, radix: 16) else { return nil }
            index += 4
            return value
        }

        mutating func string() -> String? {
            index += 1
            var out: [UInt8] = []
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                switch byte {
                case UInt8(ascii: "\""):
                    return String(bytes: out, encoding: .utf8)
                case UInt8(ascii: "\\"):
                    guard index < bytes.count else { return nil }
                    let escape = bytes[index]
                    index += 1
                    switch escape {
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "u"):
                        guard var code = hex4() else { return nil }
                        if (0xD800..<0xDC00).contains(code) {
                            guard bytes.count - index >= 6, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") else { return nil }
                            index += 2
                            guard let low = hex4(), (0xDC00..<0xE000).contains(low) else { return nil }
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                        }
                        guard let scalar = Unicode.Scalar(code) else { return nil }
                        out.append(contentsOf: Array(String(Character(scalar)).utf8))
                    default: return nil
                    }
                default:
                    out.append(byte)
                }
            }
            return nil
        }
    }
}

/// What a component box shows. The library reports the first five for a
/// measured box; `over` and `text` are the app's own decisions (an account
/// with no room, or a component the renderer cannot draw). Every state
/// draws inside the same measured box (catalog `states.sameBox`).
enum RichComponentState: Equatable, Hashable, Sendable {
    case ready
    case loading
    case held
    case unavailable
    case error(code: String)
    case over
    case text

    var name: String {
        switch self {
        case .ready: "ready"
        case .loading: "loading"
        case .held: "held"
        case .unavailable: "unavailable"
        case .error: "error"
        case .over: "over"
        case .text: "text"
        }
    }

    /// Every state, with an error code the person gets an explanation for,
    /// so renders show both lines of the error face.
    static let all: [RichComponentState] = [.ready, .loading, .held, .unavailable, .error(code: "E_RENDER_LIMIT"), .over, .text]
}

/// The words a person sees for each state. They follow the catalog
/// (catalog `states`) except in one deliberate way: the catalog puts the
/// diagnostic code inside the box (`states.error`, `host.ErrorCell`), and
/// the phone never shows a code.
/// Codes are for the agent, which receives the diagnostics; the person gets
/// a plain sentence, plus a second line only for the few codes that mean
/// something to them.
enum RichStateWording {
    static let held = String(localized: .RichUI.partHeld)
    static let unavailable = String(localized: .RichUI.cardUnavailable)
    static let over = String(localized: .RichUI.partNotShown)
    static let loading = String(localized: .RichUI.partLoading)
    static let replyShortened = String(localized: .RichUI.replyShortened)
    /// An inline error marker, without its diagnostic code.
    static let errorCell = "—"

    /// A component's catalog name as lowercase words: "LinkCard" is
    /// "link card".
    static func noun(_ component: String) -> String {
        var words = ""
        for character in component {
            if character.isUppercase, !words.isEmpty { words.append(" ") }
            words.append(character)
        }
        return words.lowercased()
    }

    /// A component that this app has no words for shows by its catalog name.
    static func couldNotShow(_ component: String) -> String {
        let words: LocalizedStringResource = switch component {
        case "Badge": .RichUI.cantShowBadge
        case "Callout": .RichUI.cantShowCallout
        case "LinkCard": .RichUI.cantShowLinkCard
        case "ReferenceChip": .RichUI.cantShowReference
        case "Citation": .RichUI.cantShowCitation
        case "Image": .RichUI.cantShowImage
        case "ImageGroup": .RichUI.cantShowImageGroup
        case "Map": .RichUI.cantShowMap
        case "Chart": .RichUI.cantShowChart
        default: .RichUI.cantShowOther(part: noun(component))
        }
        return String(localized: words)
    }

    /// The text form of a component that couldn't be drawn.
    static func couldNotShowText(_ component: String) -> String {
        let words: LocalizedStringResource = switch component {
        case "Badge": .RichUI.textLostBadge
        case "Callout": .RichUI.textLostCallout
        case "LinkCard": .RichUI.textLostLinkCard
        case "ReferenceChip": .RichUI.textLostReference
        case "Citation": .RichUI.textLostCitation
        case "Image": .RichUI.textLostImage
        case "ImageGroup": .RichUI.textLostImageGroup
        case "Map": .RichUI.textLostMap
        case "Chart": .RichUI.textLostChart
        default: .RichUI.textLostOther(part: noun(component))
        }
        return String(localized: words)
    }

    /// A quiet second line for the codes a person can do something with or
    /// at least understand; nil for every other code, which gets only the
    /// generic sentence.
    static func explanation(code: String) -> String? {
        switch code {
        case "E_RENDER_LIMIT", "E_DATA_LIMIT": String(localized: .RichUI.partTooMuch)
        case "E_JSON_SYNTAX", "E_CSV_SYNTAX", "E_DATA_ENCODING": String(localized: .RichUI.partUnreadable)
        default: nil
        }
    }
}

/// Whether the agent had network access, as recorded when its reply was
/// stored (`yes`, `no` or `unknown`). It changes how a link draws, so every
/// measurement carries it.
enum RichNetwork: String, Sendable {
    case yes, no, unknown
}

/// One component of a reply, read from the library's tree JSON. It holds
/// only what the views draw; heights always come from the library.
enum RichComponent: Equatable, Sendable {
    case badge(tone: RichTone, label: String)
    case styled(tone: RichTone, text: String)
    /// `description` is nil when the callout has Markdown children instead,
    /// which the caller draws and measures with the prose measurer.
    case callout(tone: RichTone, title: String?, description: String?)
    case linkCard(href: String, title: String, description: String?)
    case referenceChip(label: String)
    case citation(index: Int)
    case image(aspect: CGFloat, alt: String?, caption: String?)
    case imageGroup(count: Int, aspect: CGFloat, caption: String?)
    case map(aspect: CGFloat, caption: String?)
    /// `points` is nil when the chart's data list wasn't readable here.
    case chart(kind: String, aspect: CGFloat, points: Int?)
    case errorCell(component: String, code: String)
    case replyShortened

    /// The catalog's name for the component, as drawn in an ErrorCell.
    var name: String {
        switch self {
        case .badge: "Badge"
        case .styled: "Styled"
        case .callout: "Callout"
        case .linkCard: "LinkCard"
        case .referenceChip: "ReferenceChip"
        case .citation: "Citation"
        case .image: "Image"
        case .imageGroup: "ImageGroup"
        case .map: "Map"
        case .chart: "Chart"
        case .errorCell: "ErrorCell"
        case .replyShortened: "ReplyShortened"
        }
    }

    /// Inline components sit inside a line of prose as fixed-size boxes.
    var isInline: Bool {
        switch self {
        case .badge, .referenceChip, .citation: true
        default: false
        }
    }

    /// The plain-text form (catalog `states.text`), drawn clipped inside the
    /// box in the `text` state. `body` is a callout's prose children as plain
    /// text, when it has children instead of a description.
    func textForm(body: String? = nil) -> String {
        switch self {
        case .badge(_, let label): return "[\(label)]"
        case .styled(_, let text): return text
        case .callout(_, let title, let description):
            let text = description ?? body ?? ""
            guard let title else { return text }
            return "\(title): \(text)"
        case .linkCard(let href, let title, _): return "\(title) (\(href))"
        case .referenceChip(let label): return "[\(label)]"
        case .citation(let index): return "[\(index)]"
        case .image(_, let alt, _): return String(localized: .RichUI.textImage(alt: alt ?? ""))
        case .imageGroup(let count, _, let caption): return String(localized: .RichUI.textImages(count: count, caption: caption ?? ""))
        // The phone never resolves a map's places, and an unreadable chart
        // list says nothing about its size: neither may read as zero.
        case .map: return String(localized: .RichUI.textMap)
        case .chart(let kind, _, let points?): return String(localized: .RichUI.textChart(kind: kind, number: String(points), count: points))
        case .chart(let kind, _, nil): return String(localized: .RichUI.textChartUnread(kind: kind))
        case .errorCell(let component, _): return RichStateWording.couldNotShowText(component)
        case .replyShortened: return RichStateWording.replyShortened
        }
    }

    /// Reads one node of the tree JSON (`{"c":…,"p":…,"k":…}`, an error cell
    /// `{"c":…,"e":…}` or a reference chip `{"r":…}`). Prop strings are
    /// clipped where the catalog clips them, exactly as the library clips
    /// them before measuring. `citationIndex` is the citation's position
    /// among the reply's distinct sources, which only the whole tree knows.
    init?(node: RichJSON, citationIndex: Int = 1) {
        if let label = node["r"]?.string {
            self = .referenceChip(label: RichLayout.clip(label, RichLayout.clipChip))
            return
        }
        guard let name = node["c"]?.string else { return nil }
        if let code = node["e"]?.string {
            self = .errorCell(component: name, code: code)
            return
        }
        let props = node["p"] ?? .object([])
        let children = node["k"]?.array ?? []
        func text(_ key: String, clip: Int? = nil) -> String? {
            guard let value = props[key]?.string else { return nil }
            return clip.map { RichLayout.clip(value, $0) } ?? value
        }
        func tone(_ fallback: RichTone) -> RichTone {
            text("tone").flatMap(RichTone.init(rawValue:)) ?? fallback
        }
        func aspect(_ fallback: String) -> CGFloat {
            switch text("aspect") ?? fallback {
            case "1:1": 1
            case "4:3": 0.75
            default: 0.5625
            }
        }
        let childText = children.compactMap { $0["t"]?.string }.joined()
        switch name {
        case "Badge":
            self = .badge(tone: tone(.neutral), label: RichLayout.clip(text("text") ?? childText, RichLayout.clipBadge))
        case "Styled":
            self = .styled(tone: tone(.muted), text: Self.plainText(children))
        case "Callout":
            self = .callout(tone: tone(.info), title: text("title", clip: RichLayout.clipTitle), description: text("description"))
        case "LinkCard":
            self = .linkCard(
                href: text("href") ?? "",
                title: text("title", clip: RichLayout.clipTitle) ?? "",
                description: text("description", clip: RichLayout.clipBody)
            )
        case "ReferenceChip":
            self = .referenceChip(label: text("label", clip: RichLayout.clipChip) ?? "")
        case "Citation":
            self = .citation(index: citationIndex)
        case "Image":
            self = .image(aspect: aspect("4:3"), alt: text("alt", clip: RichLayout.clipBody), caption: text("caption", clip: RichLayout.clipBody))
        case "ImageGroup":
            self = .imageGroup(count: props["images"]?.array?.count ?? 0, aspect: aspect("4:3"), caption: text("caption", clip: RichLayout.clipBody))
        case "Map":
            self = .map(aspect: aspect("16:9"), caption: text("caption", clip: RichLayout.clipBody))
        case "Chart":
            let points = Self.snapshotValue(props["data"])?.array?.count ?? props["data"]?.array?.count
            self = .chart(kind: text("kind") ?? "line", aspect: aspect("16:9"), points: points)
        case "ReplyShortened":
            self = .replyShortened
        default:
            return nil
        }
    }

    /// The text of inline children: text runs and code spans, in order.
    private static func plainText(_ nodes: [RichJSON]) -> String {
        nodes.map { node in
            if let text = node["t"]?.string { return text }
            if let code = node["text"]?.string { return code }
            return plainText(node["k"]?.array ?? [])
        }.joined()
    }

    /// The value a snapshot prop resolved to, when it resolved to one.
    private static func snapshotValue(_ value: RichJSON?) -> RichJSON? {
        value?["snapshot"]?["value"]
    }
}
