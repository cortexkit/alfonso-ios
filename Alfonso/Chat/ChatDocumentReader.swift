import AVFoundation
import Observation
import UIKit

/// Reads the file or artifact a chat link opened, through the client of the
/// paired computer running that conversation (`ChatLinkScope.client`), and
/// says how the reader page (`DocumentReaderPage`) draws it.
@MainActor
@Observable
final class ChatDocumentReaderModel {
    let document: ChatDocument
    @ObservationIgnored private let scope: ChatLinkScope
    private(set) var reading: DocumentReading = .loading
    private(set) var fileChanged = false
    private(set) var fileLineCount: Int?
    @ObservationIgnored private var isLoading = false
    /// The player for a stored video, which streams instead of downloading
    /// whole; nil for every other document.
    @ObservationIgnored let video: VideoPlayerModel?
    /// Notes on a markdown file, once it's read, when the link came from an
    /// agent's chat or board on a paired computer, or on a markdown
    /// attachment opened from a question; nil otherwise.
    private(set) var review: ReviewReaderModel?
    /// The page of an HTML file, once it's read as text, when the link came
    /// from an agent's chat or board and so names a session to bundle it
    /// under; nil otherwise, which shows the file as source only.
    private(set) var page: PageViewModel?

    init(document: ChatDocument, scope: ChatLinkScope) {
        self.document = document
        self.scope = scope
        if case let .artifact(summary) = document, VideoPlayerModel.isVideo(mime: summary.mime, title: summary.title) {
            video = VideoPlayerModel(address: .artifact(summary.id), client: scope.client,
                                     title: summary.title, computerName: scope.computerName)
        } else {
            video = nil
        }
    }

    /// The MIME type that picks the icon in the reader page's top bar
    /// (`AskDetailView.attachmentIcon`).
    var mime: String {
        switch document {
        case let .file(path, _, _):
            Self.fileMIME(path)
        case let .toolFile(file):
            Self.fileMIME(file.path)
        case let .artifact(summary):
            Self.artifactMIME(summary)
        }
    }

    private static func fileMIME(_ path: String) -> String {
        if imageExtensions.contains(ComputerPath(path).fileExtension.lowercased()) { "image/*" }
        else if PDFReading.isNamed(path) { "application/pdf" }
        else { "text/plain" }
    }

    /// An untyped artifact can still name a known image format. The regular
    /// image reader validates the bytes before it shows them.
    private static func artifactMIME(_ summary: ArtifactSummary) -> String {
        let declared = summary.mime.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        guard declared.isEmpty || declared == "application/octet-stream",
              AgentArtifactKind.ofFile(named: summary.title) == .image else { return summary.mime }
        return "image/*"
    }

    /// The line under the title: a file's folder and size, or an artifact's
    /// type and size.
    var digest: String {
        switch document {
        case let .file(path, _, size):
            return "\(Self.folder(of: path)) • \(AskDetailView.byteCountText(size))"
        case let .toolFile(file):
            let folder = Self.folder(of: file.path)
            guard let count = fileLineCount else { return folder }
            let lines = String(localized: .RichUI.stepLines(count: String(count), amount: count))
            return "\(folder) • \(lines)"
        case let .artifact(summary):
            guard let size = summary.byteCount else { return summary.mime }
            return "\(summary.mime) • \(AskDetailView.byteCountText(size))"
        }
    }

    /// Whether the reader page's notices call the document a file, as in
    /// "Couldn't fetch this file."
    var isFile: Bool {
        switch document {
        case .file, .toolFile: true
        case .artifact: false
        }
    }

    var isToolFile: Bool { if case .toolFile = document { true } else { false } }

    /// Fetches the document. For a file this conversation has read before,
    /// the first request sends the SHA-256 digest of that read; when the file
    /// on the computer still has that digest, the computer sends no bytes and
    /// the earlier copy is shown.
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        reading = .loading
        fileChanged = false
        do {
            switch document {
            case let .file(path, line, size):
                try await loadFile(path: path, line: line, size: size)
            case let .toolFile(file):
                // Confirm on each tap: the call can outlive the file it found.
                switch try await scope.client.fileStatuses(paths: [file.path]).first {
                case let .exists(size, _):
                    try await loadFile(path: file.path, line: file.line, size: size, found: file)
                case .missing:
                    reading = .refused(String(localized: .Chat.documentMissing))
                case .notARegularFile:
                    reading = .refused(String(localized: .Chat.documentNotFile))
                case let .refused(code):
                    reading = Self.refusal(ManagementCallError(message: "operator.file_status", code: code),
                                           computerName: scope.computerName) ?? .failed(nil)
                case .unrecognised, nil:
                    reading = .failed(nil)
                }
            case let .artifact(summary):
                if let size = summary.byteCount, size > DocumentRead.largestShown {
                    reading = .refused(Self.tooLarge(size))
                    return
                }
                let read = try await DocumentRead.verifiedArtifact(id: summary.id, client: scope.client)
                reading = .of(mime: mime, title: summary.title, data: read.data, digest: digest)
                if page == nil, let ask = summary.ask, !ask.isEmpty,
                   PageViewModel.isHTML(mime: summary.mime, title: summary.title) {
                    let opened = PageViewModel(ask: ask, attachment: .artifact(summary.id), client: scope.client,
                                               computerName: scope.computerName)
                    page = opened
                    opened.showPage()
                } else if page == nil, summary.opensAsListedPage, summary.ask == nil,
                          PageViewModel.isHTML(mime: summary.mime, title: summary.title) {
                    // A sealed HTML file opened from the Artifacts list opens on
                    // its page, bundled by the artifact's id alone.
                    let opened = PageViewModel(listedArtifact: summary.id, client: scope.client,
                                               computerName: scope.computerName)
                    page = opened
                    opened.showPage()
                }
                // An attachment opened from a question takes notes, on the
                // checksum the read confirmed. Without a confirmed one the
                // notes would name a version the phone only guessed, so none
                // are offered.
                if let text = reading.attachmentReviewText, let ask = summary.ask, !ask.isEmpty,
                   let sha256 = read.sha256, let target = scope.reviewTarget,
                   let computer = scope.client.computerID,
                   review?.sha256 != sha256 {
                    review = ReviewReaderModel(
                        document: .attachment(artifact: summary.id, ask: ask), file: text, sha256: sha256,
                        computerID: computer, target: target, client: scope.client, computerName: scope.computerName)
                }
            }
        } catch let stop as DocumentRead.Stop {
            switch stop {
            case let .tooLarge(size): reading = .refused(Self.tooLarge(size))
            case .keptChanging: reading = .failed(String(localized: .Chat.documentKeptChanging))
            case .stalled: reading = .failed(String(localized: .Chat.documentStalled(computer: scope.computerName)))
            }
        } catch let error as ManagementCallError where error.code != nil {
            reading = Self.refusal(error, computerName: scope.computerName) ?? .failed(nil)
        } catch {
            reading = .failed(error.managementCode == nil ? error.reasonSentence : nil)
        }
    }

    private func loadFile(path: String, line: Int?, size: Int, found: ToolPageFile? = nil) async throws {
        guard size <= DocumentRead.largestShown else {
            reading = .refused(Self.tooLarge(size))
            return
        }
        let file = try await DocumentRead.file(at: path, held: scope.heldFile(at: path), client: scope.client)
        scope.hold(file, at: path)
        reading = Self.reading(ofFileAt: path, data: file.data, line: line, digest: digest, toolSource: found != nil)
        if let found, case let .source(text, _) = reading {
            let location = SourceWindow.locate(in: text, line: found.line, foundText: found.foundText)
            reading = .source(text, line: location.line)
            fileChanged = location.changed
            fileLineCount = location.count
        }
        if page == nil, case .source = reading, PageViewModel.isHTML(path: path), let session = scope.pageSession {
            let opened = PageViewModel(path: path, session: session, client: scope.client, computerName: scope.computerName)
            page = opened
            // A line always points into the source, not the rendered page.
            if line == nil { opened.showPage() }
        }
        if case let .markdown(text) = reading, let target = scope.reviewTarget,
           let computer = scope.client.computerID, review?.sha256 != file.sha256 {
            review = ReviewReaderModel(path: path, file: text, sha256: file.sha256, computerID: computer,
                target: target, client: scope.client, computerName: scope.computerName)
        }
    }

    // MARK: Rules

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "bmp", "tif", "tiff",
    ]

    /// How a file is drawn, judged from its name and bytes: an image by its
    /// extension; a PDF by its extension when its bytes start like one
    /// (`PDFReading`); text, which is UTF-8 with no zero byte near its start, as
    /// source opened at `line`, or rendered when it is markdown and no line
    /// was named; anything else named by its folder and size.
    static func reading(ofFileAt path: String, data: Data, line: Int?, digest: String,
                        toolSource: Bool = false) -> DocumentReading {
        let fileExtension = ComputerPath(path).fileExtension.lowercased()
        if imageExtensions.contains(fileExtension) {
            return UIImage(data: data) == nil ? .undecodableImage : .image(data)
        }
        if PDFReading.isNamed(path), let reading = PDFReading.reading(of: data) {
            return reading
        }
        let text = toolSource && line != nil ? String(decoding: data, as: UTF8.self) : String(data: data, encoding: .utf8)
        guard !data.prefix(8192).contains(0), let text else {
            return .unknown(digest: digest)
        }
        if line == nil, fileExtension == "md" || fileExtension == "markdown" {
            return .markdown(text)
        }
        return .source(text, line: line)
    }

    /// A refusal the same read always gets, in the reader's words. Nil for a
    /// code this build doesn't know, which is shown as a failure to retry.
    static func refusal(_ error: ManagementCallError, computerName: String? = nil) -> DocumentReading? {
        switch error.code {
        case "file_missing": .refused(String(localized: .Chat.documentMissing))
        case "not_a_regular_file": .refused(String(localized: .Chat.documentNotFile))
        case "path_denied": .refused(String(localized: .Chat.documentDenied(computer: computerName)))
        case "file_too_large": .refused(String(localized: .Chat.documentTooLarge))
        case "caller_not_phone": .refused(String(localized: .Chat.documentPairedOnly(computer: computerName)))
        case "artifact_not_byte_backed": .refused(String(localized: .Chat.documentLink))
        case "artifact_unknown": .refused(String(localized: .Chat.documentGone(computer: computerName)))
        case "artifact_foreign_project": .refused(String(localized: .Chat.docNotOffered(computer: computerName)))
        default: nil
        }
    }

    private static func tooLarge(_ size: Int) -> String {
        String(localized: .Chat.docTooLargeAt(size: AskDetailView.byteCountText(size)))
    }

    /// A path's folder, with the home folder written as `~`. A Windows folder
    /// is written in full: `~` isn't how paths are written there.
    static func folder(of path: String) -> String {
        let computerPath = ComputerPath(path)
        let folder = computerPath.folder
        guard !computerPath.isWindows else { return folder }
        let parts = folder.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Users" || parts[0] == "home" else { return folder }
        return (["~"] + parts.dropFirst(2)).joined(separator: "/")
    }
}

/// The reader a chat link opens, presented full screen over its caller.
final class ChatDocumentReaderController: UIViewController {
    enum Content {
        case document(ChatDocumentReaderModel)
        case video(title: String, mime: String, digest: String, model: VideoPlayerModel)
    }

    let content: Content

    init(content: Content) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var childForStatusBarHidden: UIViewController? { children.first }

    override func viewDidLoad() {
        super.viewDidLoad()
        let close = { [weak self] in self?.dismiss(animated: true) ?? () }
        let reader: DocumentPageController = switch content {
        case let .video(title, mime, digest, model):
            VideoPlayerPage(title: title, mime: mime, digest: digest, model: model, close: close)
        case let .document(model):
            DocumentReaderPage(model: model, close: close)
        }
        addChild(reader)
        reader.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        reader.view.frame = view.bounds
        view.addSubview(reader.view)
        reader.didMove(toParent: self)
    }

    /// Opens `document` in the reader over `presenter`, growing out of `link`
    /// (a zoom transition) while that view is on screen. Does nothing while
    /// `presenter` already shows another screen.
    static func open(
        _ document: ChatDocument, scope: ChatLinkScope, from link: UIView?, over presenter: UIViewController
    ) {
        let model = ChatDocumentReaderModel(document: document, scope: scope)
        let content: Content = if let video = model.video {
            .video(title: document.title, mime: model.mime, digest: model.digest, model: video)
        } else {
            .document(model)
        }
        open(content, from: link, over: presenter)
    }

    /// Opens a video already on the phone. A draft file stays alive for playback
    /// even if its composer chip goes away.
    static func openVideo(_ asset: AVAsset?, title: String, mime: String, holding file: ChatAttachmentFile? = nil,
                          over presenter: UIViewController) {
        let model = VideoPlayerModel(local: asset, holding: file)
        open(.video(title: title, mime: mime, digest: "", model: model), from: nil, over: presenter)
    }

    static func openVideo(_ model: VideoPlayerModel, title: String, mime: String,
                          from source: UIView, over presenter: UIViewController) {
        open(.video(title: title, mime: mime, digest: "", model: model), from: source, over: presenter)
    }

    private static func open(_ content: Content, from link: UIView?, over presenter: UIViewController) {
        guard presenter.presentedViewController == nil else { return }
        let reader = ChatDocumentReaderController(content: content)
        if let link, link.window != nil {
            reader.preferredTransition = .zoom { _ in link.window != nil ? link : nil }
        }
        presenter.present(reader, animated: true)
    }
}
