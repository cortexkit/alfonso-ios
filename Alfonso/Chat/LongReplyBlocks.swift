import MermaidKit
import UIKit

/// How much of a very long code block or table a reply shows. The rest is one
/// press away, so a pasted log can't push the conversation out of reach, and
/// measuring a reply never lays out thousands of lines.
enum LongReplyBlock {
    static let shownLines = 200
    static let shownRows = 100

    /// The part of a code block that a reply shows and how many lines it has in
    /// all, or nil when it shows all of it.
    static func cut(_ code: String) -> (shown: String, lines: Int)? {
        var lines = 1
        var end: String.Index?
        for index in code.utf8.indices where code.utf8[index] == UInt8(ascii: "\n") {
            if lines == shownLines { end = index }
            lines += 1
        }
        return end.map { (String(code[..<$0]), lines) }
    }
}

/// The colors of code. Each reads at 4.5 to 1 or better on a code block's ground.
@MainActor
enum CodeInk {
    static func color(of kind: CodeColors.Kind) -> UIColor {
        switch kind {
        case .keyword: keyword
        case .string, .added: string
        case .number: number
        case .name: name
        case .comment: comment
        case .removed: removed
        }
    }

    private static let keyword = UIColor(light: rgb(0.49, 0.22, 0.50), dark: rgb(0.83, 0.65, 0.88))
    private static let string = UIColor(light: rgb(0.23, 0.42, 0.17), dark: rgb(0.63, 0.80, 0.52))
    private static let number = UIColor(light: rgb(0.59, 0.30, 0.05), dark: rgb(0.95, 0.70, 0.42))
    /// The page's soft ink, a little darker by day: a code block's ground is darker than the page.
    private static let comment = UIColor(light: rgb(0.395, 0.375, 0.35), dark: rgb(0.690, 0.667, 0.635))
    private static let name = UIColor(light: rgb(0.17, 0.36, 0.56), dark: rgb(0.56, 0.74, 0.93))
    private static let removed = UIColor(light: rgb(0.68, 0.21, 0.17), dark: rgb(0.96, 0.58, 0.53))

    private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: 1)
    }

    /// Colors code in place. Only the ink changes, so its size stays what it was.
    /// Something as long as a packed script stays plain: it would hold up the
    /// row, and nobody reads it by its colors.
    static func color(_ code: NSMutableAttributedString, language: String?, limit: Int = 1 << 16) {
        guard let language, code.length <= limit else { return }
        code.beginEditing()
        for part in CodeColors.parts(of: code.string, language: language) where NSMaxRange(part.range) <= code.length {
            code.addAttribute(.foregroundColor, value: color(of: part.kind), range: part.range)
        }
        code.endEditing()
    }
}

/// The last line of a block that shows only its beginning.
final class ShowAllButton: UIButton {
    static let height: CGFloat = 44
    let title: String

    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
        var look = UIButton.Configuration.plain()
        look.attributedTitle = AttributedString(title, attributes: .init([.font: UIFont.systemFont(ofSize: 14, weight: .semibold)]))
        look.baseForegroundColor = AgentPagePalette.UIColors.ink
        configuration = look
        let line = UIView()
        line.backgroundColor = AgentPagePalette.UIColors.hairline
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor), line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor), line.heightAnchor.constraint(equalToConstant: 0.5),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

extension UIView {
    /// The screen this view is on.
    var presentingController: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}

/// A whole code block on a page of its own.
final class LongCodePage: DocumentPageController {
    private let scroll: AskAttachmentLiteralScroll

    init(code: String, language: String?) {
        scroll = AskAttachmentLiteralScroll(text: code, kind: .columnar, layout: .chat, language: language)
        weak var page: LongCodePage?
        let lines = code.utf8.count(where: { $0 == UInt8(ascii: "\n") }) + 1
        super.init(title: language ?? String(localized: .Chat.codePageTitle), mime: "text/plain", digest: String(localized: .Chat.codeLines(count: lines))) {
            page?.dismiss(animated: true)
        }
        page = self
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        show(scroll, extendingScrollToBottom: true)
    }
}

struct LongTable: Equatable {
    let header: [String]
    let rows: [[String]]
    let alignments: [MarkdownTableAlignment]
}

/// A whole table on a page of its own. Its rows are made as they come into
/// sight, and it scrolls sideways when its columns don't fit.
final class LongTablePage: DocumentPageController, UITableViewDataSource, UITableViewDelegate {
    private static let pointSize: CGFloat = 15
    private static let lineSpacing: CGFloat = 2
    private static let margin: CGFloat = 16

    private let table: LongTable
    private let widths: [CGFloat]
    private let width: CGFloat
    private let list = UITableView(frame: .zero, style: .plain)
    private lazy var sideways = SidewaysTable(list: list, width: width + 2 * Self.margin)

    init(_ table: LongTable) {
        self.table = table
        // As the reply measures them, so the columns look the same here.
        widths = AgentTableBlockScrollView.columnWidths(
            header: table.header, rows: Array(table.rows.prefix(LongReplyBlock.shownRows)),
            pointSize: Self.pointSize, lineSpacing: Self.lineSpacing)
        width = widths.reduce(0, +) + AgentTableBlockScrollView.columnSpacing * CGFloat(max(widths.count - 1, 0))
        weak var page: LongTablePage?
        super.init(title: String(localized: .Chat.tablePageTitle), mime: "text/plain", digest: String(localized: .Chat.tableRows(count: table.rows.count))) {
            page?.dismiss(animated: true)
        }
        page = self
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        list.backgroundColor = .clear
        list.separatorInset = UIEdgeInsets(top: 0, left: Self.margin, bottom: 0, right: Self.margin)
        list.allowsSelection = false
        list.sectionHeaderTopPadding = 0
        list.estimatedRowHeight = AgentTableBlockScrollView.minimumRowHeight
        list.dataSource = self
        list.delegate = self
        show(sideways)
    }

    private func font(isHeader: Bool) -> UIFont { .systemFont(ofSize: Self.pointSize, weight: isHeader ? .semibold : .regular) }

    private func row(_ cells: [String], isHeader: Bool) -> UIView {
        let holder = UIView()
        let row = AgentTableBlockScrollView.RowView(cells: cells, widths: widths, alignments: table.alignments,
                                                    font: font(isHeader: isHeader), lineSpacing: Self.lineSpacing)
        row.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: holder.topAnchor), row.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: Self.margin),
            row.widthAnchor.constraint(equalToConstant: width),
        ])
        holder.isAccessibilityElement = true
        holder.accessibilityLabel = cells.enumerated().map { index, cell in
            isHeader || !table.header.indices.contains(index) ? cell : "\(table.header[index]): \(cell)"
        }.joined(separator: ", ")
        if isHeader { holder.accessibilityTraits = .header }
        return holder
    }

    private func height(_ cells: [String], isHeader: Bool) -> CGFloat {
        AgentTableBlockScrollView.rowHeight(cells: cells, widths: widths, font: font(isHeader: isHeader), lineSpacing: Self.lineSpacing)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { table.rows.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row") ?? UITableViewCell(style: .default, reuseIdentifier: "row")
        cell.backgroundColor = .clear
        cell.contentView.subviews.forEach { $0.removeFromSuperview() }
        let row = row(table.rows[indexPath.row], isHeader: false)
        row.frame = cell.contentView.bounds
        row.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cell.contentView.addSubview(row)
        return cell
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        height(table.rows[indexPath.row], isHeader: false)
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let header = row(table.header, isHeader: true)
        header.backgroundColor = AgentPagePalette.UIColors.paper
        return header
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        height(table.header, isHeader: true)
    }
}

/// Moves a list sideways when it is wider than the screen. The list itself
/// scrolls up and down.
private final class SidewaysTable: UIScrollView {
    private let list: UITableView
    private let width: CGFloat

    init(list: UITableView, width: CGFloat) {
        self.list = list
        self.width = width
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        isDirectionalLockEnabled = true
        addSubview(list)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: max(bounds.width, width), height: bounds.height)
        guard contentSize != size else { return }
        contentSize = size
        list.frame = CGRect(origin: .zero, size: size)
    }
}
