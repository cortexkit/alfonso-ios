import UIKit
import UniformTypeIdentifiers

/// Count source lines before wrapping or Markdown formatting changes the layout.
struct ToolFileContent: Equatable, Sendable {
    enum Kind: Sendable { case markdown, code, plain }
    let path: String
    let kind: Kind
    let text: String
    let lineCount: Int
    var showsSource = false

    private static let codeExtensions: Set<String> = [
        "c", "cc", "cpp", "css", "go", "h", "hpp", "html", "java", "js", "json", "jsx", "kt",
        "lua", "m", "mm", "php", "py", "rb", "rs", "sh", "sql", "swift", "toml", "ts", "tsx", "xml", "yaml", "yml",
    ]

    init(path: String, text: String) {
        self.path = path
        let ext = ComputerPath(path).fileExtension.lowercased()
        if ["md", "markdown"].contains(ext) {
            kind = .markdown
        } else if Self.codeExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .sourceCode) == true {
            kind = .code
        } else {
            kind = .plain
        }
        let lines = ToolPageSource.lines(text)
        self.text = lines.map(\.text).joined(separator: "\n")
        lineCount = lines.count
    }

    static let switchHeight: CGFloat = 44
    var switchSpace: CGFloat { kind == .markdown ? Self.switchHeight + RichLayout.gapS : 0 }
    var plainText: RichTextSpec {
        // TextKit's trailing insertion line is not drawn. End the last blank
        // source line explicitly so it takes the same space as an interior one.
        let trailingBlank = lineCount > 0 && (text.isEmpty || text.hasSuffix("\n"))
        return .init(text: trailingBlank ? text + "\n" : text, style: .body, tone: RichPalette.ink, typography: .tool)
    }

    func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        guard width > 0 else { return 0 }
        let body: CGFloat
        switch kind {
        case .markdown where !showsSource:
            body = MarkdownProseView.height(markdown: text, width: width, category: category)
        case .markdown, .code:
            body = lineCount > 0 ? 2 * RichLayout.codePad + CGFloat(lineCount) * RichLayout.lineHeight(.mono) : 0
        case .plain:
            body = RichTextMeasurer().measure(plainText, width: width).height
        }
        return switchSpace + body
    }
}

@MainActor
final class ToolFileContentView: ToolMeasuredView {
    let file: ToolFileContent
    let faceSwitch: UISegmentedControl?
    let bodyView: UIView

    init(box: CGSize, file: ToolFileContent, context: ToolComponentContext) {
        self.file = file
        if file.kind == .markdown {
            let control = UISegmentedControl(items: [String(localized: .RichUI.fileFormatted), String(localized: .RichUI.documentSource)])
            control.selectedSegmentIndex = file.showsSource ? 1 : 0
            control.frame = CGRect(x: 0, y: 0, width: box.width, height: ToolFileContent.switchHeight)
            control.addAction(UIAction { [weak control] _ in
                guard let control else { return }
                context.selectFileSource(file.path, control.selectedSegmentIndex == 1)
                // The selected segment and its measured body change together.
                control.selectedSegmentIndex = file.showsSource ? 1 : 0
            }, for: .valueChanged)
            faceSwitch = control
        } else {
            faceSwitch = nil
        }

        let bodySize = CGSize(width: box.width, height: max(0, box.height - file.switchSpace))
        switch file.kind {
        case .markdown where !file.showsSource:
            // The text comes from the call's own input, so this is a local
            // preview. Switching between Formatted and Source redraws it on the
            // phone and must never read link targets from the paired computer.
            bodyView = MarkdownProseView(markdown: file.text)
        case .markdown, .code:
            bodyView = file.lineCount > 0
                ? ToolCodeBlockView(box: bodySize, code: file.text + "\n", language: nil)
                : UIView()
        case .plain:
            let plain = RichTextView(spec: file.plainText)
            plain.isAccessibilityElement = true
            plain.accessibilityLabel = file.text
            bodyView = plain
        }
        super.init(box: box)
        accessibilityIdentifier = "tool-page-FileContent"
        if let faceSwitch { addSubview(faceSwitch) }
        bodyView.frame = CGRect(origin: CGPoint(x: 0, y: file.switchSpace), size: bodySize)
        addSubview(bodyView)
    }
}
