import Darwin
import UIKit

/// A field that leaves paste to the system's explicit Paste action.
@MainActor final class CatalogKeyTextField: UITextField, UITextFieldDelegate {
    init(_ label: String, secure: Bool = false, placeholder: String? = nil) {
        super.init(frame: .zero)
        accessibilityLabel = label
        self.placeholder = placeholder
        isSecureTextEntry = secure
        textContentType = .init(rawValue: "")
        keyboardType = .asciiCapable
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        inlinePredictionType = .no
        smartDashesType = .no
        smartQuotesType = .no
        smartInsertDeleteType = .no
        writingToolsBehavior = .none
        textColor = PaperPalette.ink
        delegate = self
        textDragInteraction?.isEnabled = false
        if let drop = textDropInteraction { drop.view?.removeInteraction(drop) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override var undoManager: UndoManager? { nil }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(paste(_:)), #selector(select(_:)), #selector(selectAll(_:)):
            super.canPerformAction(action, withSender: sender)
        default: false
        }
    }

    override func copy(_ sender: Any?) {}
    override func cut(_ sender: Any?) {}
    override func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {}
    func textField(_ textField: UITextField, insertInputSuggestion inputSuggestion: UIInputSuggestion) {}
}

@MainActor final class CatalogKeyFields {
    let apiKey = CatalogKeyTextField(String(localized: .Catalog.secretKindKey), secure: true)
    let issuerID = CatalogKeyTextField(String(localized: .Catalog.keyIssuerId))
    let keyID = CatalogKeyTextField(String(localized: .Catalog.keyKeyId))
    let label = CatalogKeyTextField(String(localized: .Catalog.keyLabel), placeholder: String(localized: .Catalog.keyLabelExample))
    let form: CatalogSignIns.KeyForm
    let keyPage: URL?
    let note: String?
    private let waitsForMediaChoice: Bool
    var file: String?
    /// The latest file selection couldn't be read, so no file is ready to send.
    var fileUnreadable = false
    /// The label's problem as it is on screen. The page updates it only when
    /// no editor is focused, because a redraw takes the editors out of the
    /// window.
    private(set) var shownLabelProblem: String?
    /// Only a flow's form sets these. A Catalog save that finds an existing key ends instead.
    private(set) var refusedNames = RefusedKeyNames()
    private var providerName = ""

    static let labelRequirement = String(localized: .Catalog.keyLabelLetters)
    static let unreadableFile = String(localized: .Catalog.keyFileUnreadable(
        size: ByteCountFormatter.string(fromByteCount: Int64(CatalogSignIns.KeyForm.privateKey.maxBytes), countStyle: .binary)))

    init(form: CatalogSignIns.KeyForm, provider: CatalogSignIns.Provider? = nil) {
        self.form = form
        keyPage = provider?.keyPage
        note = provider?.keyNote
        waitsForMediaChoice = provider?.waitsForMediaChoice == true
    }

    /// Names the site, so the person knows where the tap leads.
    static func keyPageTitle(_ page: URL) -> String {
        let host = page.host() ?? ""
        return String(localized: .Catalog.keyGetOn(site: host.hasPrefix("www.") ? String(host.dropFirst(4)) : host))
    }

    var editors: [CatalogKeyTextField] {
        switch form {
        case .apiKey: [apiKey, label]
        case .appStoreConnect: [issuerID, keyID, label]
        }
    }

    /// Why the label can't be sent as typed, or nil when it can.
    var labelProblem: String? {
        let name = label.text ?? ""
        if refusedNames.contains(name), !name.isEmpty { return String(localized: .Catalog.keyNameTaken(name: name)) }
        if !refusedNames.allow(name) { return String(localized: .Catalog.keyNeedsName(provider: providerName)) }
        return CatalogKeyDeposit.isValidLabel(name) ? nil : Self.labelRequirement
    }

    /// Matches what is shown to the label as typed. Returns whether it changed.
    @discardableResult
    func settleLabelProblem() -> Bool {
        let problem = labelProblem
        guard shownLabelProblem != problem else { return false }
        shownLabelProblem = problem
        if !refusedNames.isEmpty { label.accessibilityHint = problem }
        return true
    }

    /// Asks for another name after the computer refused the one just sent.
    func requireName(besides refused: RefusedKeyNames, providerName: String, typed: String?) {
        refusedNames = refused
        self.providerName = providerName
        label.text = typed
        label.accessibilityLabel = labelTitle
        settleLabelProblem()
    }

    private var labelTitle: String { refusedNames.isEmpty ? String(localized: .Catalog.keyLabel) : String(localized: .Catalog.secretName) }

    var canSubmit: Bool {
        func filled(_ field: CatalogKeyTextField) -> Bool {
            CatalogJSON.isNotBlank(field.text ?? "")
        }
        guard labelProblem == nil else { return false }
        switch form {
        case .apiKey: return filled(apiKey)
        case .appStoreConnect: return filled(issuerID) && filled(keyID) && file != nil
        }
    }

    func material() -> CatalogKeyDeposit.Material? {
        guard canSubmit else { return nil }
        switch form {
        case .apiKey: return .apiKey(apiKey.text ?? "")
        case .appStoreConnect:
            guard let file else { return nil }
            return .appStoreConnect(issuerID: issuerID.text ?? "", keyID: keyID.text ?? "", privateKey: file)
        }
    }

    func clear() {
        file = nil
        for field in [apiKey, issuerID, keyID, label] {
            field.unmarkText()
            field.resignFirstResponder()
            field.text = nil
        }
        fileUnreadable = false
        settleLabelProblem()
    }

    func rows(_ layout: HiringLayout, computerName: String, openKeyPage: @escaping (URL) -> Void, choose: @escaping () -> Void) -> [MenuBox] {
        let inset = layout.cardInset
        let width = layout.width
        let inner = width - 2 * inset
        func editor(_ field: CatalogKeyTextField, width: CGFloat, minimum: CGFloat = 44) -> MenuBox {
            let font = PaperText.font(.subheadline, category: layout.category)
            field.font = font
            return layout.box(field, width: width, height: max(minimum, ceil(font.lineHeight) + 10))
        }
        func caption(_ title: String, width: CGFloat) -> MenuBox { layout.note(title, width: width) }
        func standalone(_ field: CatalogKeyTextField, title: String) -> [MenuBox] {
            [caption(title, width: width).inset(x: 6, top: 0, bottom: 0, width: width),
             Self.card(editor(field, width: inner).inset(x: inset, top: 6, bottom: 6, width: width))]
        }
        var rows: [MenuBox]
        switch form {
        case .apiKey:
            rows = standalone(apiKey, title: String(localized: .Catalog.secretKindKey))
            if let keyPage, let field = rows.popLast() {
                let title = Self.keyPageTitle(keyPage)
                let words = layout.words(title, width: width - 12, weight: .medium, color: PaperPalette.info)
                let padding = max(6, (44 - words.size.height) / 2)
                rows.append(.column([field, words.inset(x: 6, top: padding, bottom: padding, width: words.size.width + 12)
                    .action(title) { openKeyPage(keyPage) }], gap: 0, width: width))
            }
        case .appStoreConnect:
            let title = file == nil ? String(localized: .Catalog.keyChooseFile) : String(localized: .Catalog.keyChangeFile)
            let fileLabel = String(localized: .Catalog.keyPrivateKey)
            let fileRow: MenuBox
            if layout.category.isAccessibilityCategory {
                let words = layout.words(title, width: inner, color: PaperPalette.info)
                let padding = max(6, (44 - words.size.height) / 2)
                let pick = words.inset(top: padding, bottom: padding, width: inner).action(title, perform: choose)
                fileRow = .column([layout.words(fileLabel, width: inner), pick], gap: 2, width: inner)
            } else {
                let words = layout.words(title, width: inner * 0.46, color: PaperPalette.info)
                let label = layout.words(fileLabel, width: inner * 0.49)
                let height = max(44, label.size.height + 12, words.size.height + 12)
                let edge = (height - words.size.height) / 2
                let pick = words.inset(x: 0, top: edge, bottom: edge, width: max(44, words.size.width)).action(title, perform: choose)
                fileRow = .positioned([(label, CGPoint(x: 0, y: (height - label.size.height) / 2)),
                                       (pick, CGPoint(x: inner - pick.size.width, y: 0))], width: inner, height: height)
            }
            let details = MenuBox.column([
                caption(String(localized: .Catalog.keyIssuerId), width: inner), editor(issuerID, width: inner),
                MenuFurnitureLayout.rule(inner).inset(bottom: 6),
                caption(String(localized: .Catalog.keyKeyId), width: inner), editor(keyID, width: inner),
                MenuFurnitureLayout.rule(inner),
                fileRow,
            ], gap: 2, width: inner)
            rows = [caption(String(localized: .Catalog.keyDetails), width: width).inset(x: 6, top: 0, bottom: 0, width: width),
                    Self.card(details.inset(x: inset, top: 10, bottom: 6, width: width))]
            if file != nil {
                let check = MenuBox.icon("checkmark.circle", size: 15, color: PaperPalette.moss)
                let status = layout.words(String(localized: .Catalog.keyFileSelected), width: width - check.size.width - 6, color: PaperPalette.moss)
                rows.append(.line([check, status], gap: 6))
            } else if fileUnreadable {
                rows.append(layout.note(Self.unreadableFile, width: width))
            }
        }
        var labelRows = standalone(label, title: labelTitle)
        if let shownLabelProblem {
            labelRows.append(layout.note(shownLabelProblem, width: width - 12).inset(x: 6, top: 0, bottom: 0, width: width))
        }
        let media = waitsForMediaChoice ? String(localized: .Catalog.keyMediaWaits(computer: computerName)) : nil
        let notes = [note, media].compactMap(\.self).map {
            layout.note($0, width: width - 12).inset(x: 6, top: 0, bottom: 4, width: width)
        }
        return notes + rows + labelRows
    }

    static func card(_ box: MenuBox) -> MenuBox {
        box.card(.warm(radius: 16, border: .init(width: 0, color: .clear)))
    }
}

enum CatalogKeyFile {
    static let maximumBytes = 4_096

    nonisolated static func read(_ url: URL) async -> String? {
        await Task.detached(priority: .userInitiated) { readInPlace(url) }.value
    }

    nonisolated static func readInPlace(
        _ url: URL,
        start: (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        stop: (URL) -> Void = { $0.stopAccessingSecurityScopedResource() },
        read: (Int32, UnsafeMutableRawBufferPointer) -> Int = { Darwin.read($0, $1.baseAddress, $1.count) }
    ) -> String? {
        guard url.isFileURL else { return nil }
        let scoped = start(url)
        defer { if scoped { stop(url) } }
        var result: String?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { url in
            result = readRegularFile(url, read: read)
        }
        return error == nil ? result : nil
    }

    nonisolated private static func readRegularFile(
        _ url: URL, read: (Int32, UnsafeMutableRawBufferPointer) -> Int
    ) -> String? {
        // Check the opened descriptor; a path can be replaced between inspection and open.
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard descriptor >= 0 else { return nil }
        defer { _ = close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }

        var bytes = Data(count: maximumBytes + 1)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let length = bytes.withUnsafeMutableBytes { buffer -> Int? in
            var readCount = 0
            while readCount < buffer.count {
                let count = read(descriptor, .init(rebasing: buffer[readCount...]))
                if count < 0, errno == EINTR { continue }
                guard count >= 0 else { return nil }
                if count == 0 { break }
                readCount += count
            }
            return readCount
        }
        guard let length, length <= maximumBytes,
              let value = String(bytes: bytes.prefix(length), encoding: .utf8), CatalogJSON.isNotBlank(value) else { return nil }
        return value
    }
}
