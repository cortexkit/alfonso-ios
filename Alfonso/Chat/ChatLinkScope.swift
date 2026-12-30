import Observation
import UIKit

/// SwiftUI notice chips and UIKit links share the results of chat-link checks.
@MainActor @Observable private final class ChatLinkChecks<Key: Hashable, Value> {
    private var answers: [Key: Value] = [:]

    subscript(key: Key) -> Value? {
        get { answers[key] }
        set { answers[key] = newValue }
    }
}

/// A document a chat link opens in the reader.
enum ChatDocument: Equatable, Sendable {
    /// A file on the conversation's computer, at the line its link named,
    /// with the size the computer reported when it confirmed the file.
    case file(path: String, line: Int?, size: Int)
    /// A result's file hasn't been confirmed yet. Its status and contents are
    /// read inside the reader so a missing file still gives the tap an answer.
    case toolFile(ToolPageFile)
    /// An artifact (something an agent saved, such as a report), as the
    /// computer running the conversation described it in its reply to
    /// `artifact.get`.
    case artifact(ArtifactSummary)

    /// The name the reader shows: the file's name, or the artifact's title.
    var title: String {
        switch self {
        case let .file(path, _, _): ComputerPath(path).name
        case let .toolFile(file): ComputerPath(file.path).name
        case let .artifact(summary): summary.title
        }
    }
}

/// What one conversation's file and artifact links lead to, on the computer
/// running the conversation: the paired computer whose agent the
/// conversation belongs to, reached through `client`.
///
/// A file link opens only after that computer confirms a regular file
/// exists at its path; the phone asks with the computer's file status
/// operation (`operator.file_status`). An artifact link opens only after the
/// computer describes the artifact (`artifact.get`) and the description
/// shows something the phone can display. So a tap never ends at nothing.
/// Until a check answers, and when its answer is no, the link reads as plain
/// text.
///
/// Each chat screen holds one scope, built with the client of its computer.
/// The screen's text views pass the links they show to `check(_:)`. When
/// answers arrive, the scope calls `ChatLinks.restyle(for:)`, which has each
/// of those views style its links again.
@MainActor
final class ChatLinkScope {
    /// The drawing owner supplies the repository independently of link checks.
    var projectInformation: ProjectInformation?
    /// How long a link that didn't open stays plain before it is checked
    /// again, when the computer answered: the file was missing, say, and an
    /// agent may write it later.
    static let recheckAfter: TimeInterval = 5 * 60
    /// How long after a check that failed to reach the computer the link is
    /// checked again.
    static let retryAfter: TimeInterval = 30
    /// How many files the reader keeps read for this conversation, so opening
    /// one again only asks whether it changed.
    static let heldFileLimit = 6

    private enum CheckKey: Hashable {
        case file(String)
        case artifact(String)

        init?(_ target: ChatLinkTarget) {
            switch target {
            case let .file(path, _): self = .file(path)
            case let .artifact(id), let .attachment(id, _): self = .artifact(id)
            case .web, .ask, .other: return nil
            }
        }
    }

    private enum Check {
        case checking
        case opens(ChatDocument)
        /// Plain text until `until`, then checked again when shown.
        case plain(until: Date)
    }

    let client: any ManagementClient
    private let links: ChatLinks
    private let now: () -> Date
    /// Shows a document, opening out of the view its link was tapped in. Set
    /// by the chat screen.
    var openDocument: ((ChatDocument, UIView?) -> Void)?
    var openSentVideo: ((SentAttachment) -> Void)?
    var openTranscriptVideo: ((AgentMessageFile, UIView) -> Void)?
    /// Set only by a conversation with a message bar, and handed only to its
    /// transcript text views, never to document readers sharing the link scope.
    var quoteSelection: ((String) -> Void)?
    /// Tells CortexKit about words that the Fonso of this chat wrote. Set only
    /// by a chat, whose Fonso's words are the ones drawn as selectable prose.
    var reportWords: ((String) -> Void)?
    /// The agent notes on a file opened from here go to: the agent whose chat
    /// or board this scope serves, or, for an attachment opened from a
    /// question, the agent that asked. Nil leaves documents without notes.
    var reviewTarget: ReviewTarget?
    var computerName: String?
    var openReplyError: ((AgentTranscriptError) -> Void)?
    var openPeerThread: ((ReceivedPeerMessage) -> Void)?
    var wakeRoomTitle: ((String) -> String?)?
    var requestWakeRoomList: (() -> Void)?
    var openWakeRoom: ((RoomRoute) -> Void)?
    var openWakeWorkItem: ((String) -> Void)?
    var openNoticePage: ((NoticeCardSource) -> Void)?
    var scrollToQuotedMessage: ((String) -> Void)?
    var openSpokenDiff: ((TranscriptSpokenMessage.Diff, String) -> Void)?
    var openWaitingMessage: ((TranscriptLastRun.Awaits.Message, String) -> Void)?
    weak var transcriptAskEngine: AskListViewModel?
    var transcriptToolDisplay: ToolDisplayStore?
    var openTranscriptAsk: ((String) -> Void)?
    /// What a reply's outcome line is worded with. Rows are measured and drawn
    /// from it, so both use the same computer name.
    var runOutcomeContext: TranscriptRunOutcomeView.ReportingContext? {
        get {
            var context = givenRunOutcomeContext ?? .init(now: .now, calendar: .current, locale: .current)
            context.computerName = context.computerName ?? computerName
            return context
        }
        set { givenRunOutcomeContext = newValue }
    }
    private var givenRunOutcomeContext: TranscriptRunOutcomeView.ReportingContext?
    /// The agent session an HTML file opened from here is bundled under, so
    /// its page can reach only what that session's agent could read: the
    /// chat's session, or the session the board's agent runs in. Nil shows
    /// HTML files as source only.
    var pageSession: PageSession?

    /// The session this conversation's transcript is read from, which a read of
    /// a sent picture's small version names. Nil outside a chat; a picture is
    /// then drawn from its whole file.
    var transcriptSession: String?
    /// The pictures this conversation's rows fetched, kept until it closes.
    /// Tests replace it with one that has its own place on disk.
    lazy var spokenPictures = TranscriptSpokenPictureCache()

    private let checks = ChatLinkChecks<CheckKey, Check>()
    private var pendingPaths: [String] = []
    private var pendingArtifacts: [String] = []
    private var flushTask: Task<Void, Never>?
    /// Files read for this conversation, newest last.
    private var heldFiles: [(path: String, file: DocumentRead.HeldFile)] = []

    init(client: any ManagementClient, links: ChatLinks = .shared, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.links = links
        self.now = now
    }

    /// Whether a file or artifact link opens: its check was answered by the
    /// computer confirming a regular file at the path, or describing an
    /// artifact that can be shown.
    func opens(_ target: ChatLinkTarget) -> Bool {
        guard let key = CheckKey(target), case .opens = checks[key] else { return false }
        return true
    }

    /// The title the computer described, once its artifact check succeeds.
    func artifactTitle(for target: ChatLinkTarget) -> String? {
        guard let key = CheckKey(target), case let .opens(.artifact(summary)) = checks[key] else { return nil }
        return summary.title
    }

    /// The web page an artifact link opens, when the artifact only names one.
    func webPage(of target: ChatLinkTarget) -> URL? {
        guard let key = CheckKey(target), case let .opens(.artifact(summary)) = checks[key],
              summary.kind == "link"
        else { return nil }
        return summary.url
    }

    /// Opens a confirmed link's document, at the line the link names.
    /// `asPage` opens a confirmed HTML artifact on its page
    /// (`ArtifactSummary.opensAsListedPage`); the Artifacts tab sets it for a
    /// sealed HTML file its list named.
    func openDocument(for target: ChatLinkTarget, from source: UIView?, asPage: Bool = false) {
        guard let key = CheckKey(target), case let .opens(document) = checks[key] else { return }
        if case let .file(_, line) = target, case let .file(path, _, size) = document {
            openDocument?(.file(path: path, line: line, size: size), source)
        } else if case let .attachment(_, ask) = target, case var .artifact(summary) = document {
            // The artifact's check is shared by every way it opens; the
            // question it opens from here is this open's alone.
            summary.ask = ask
            openDocument?(.artifact(summary), source)
        } else if asPage, case .artifact = target, case var .artifact(summary) = document {
            // Likewise, opening it on its page is this open's alone.
            summary.opensAsListedPage = true
            openDocument?(.artifact(summary), source)
        } else {
            openDocument?(document, source)
        }
    }

    /// Checks, on the computer running the conversation, every file and
    /// artifact among `targets` that hasn't been checked, or whose answer is
    /// old enough to check again. The checks start on the main actor's next
    /// turn, so the links of every row drawn in the same layout pass are
    /// checked together, in `operator.file_status` calls of up to
    /// `DocumentRead.fileStatusLimit` paths each.
    func check(_ targets: [ChatLinkTarget]) {
        let date = now()
        for target in targets {
            guard let key = CheckKey(target) else { continue }
            switch checks[key] {
            case .checking, .opens: continue
            case let .plain(until) where date < until: continue
            case .plain, .none: break
            }
            checks[key] = .checking
            switch key {
            case let .file(path): pendingPaths.append(path)
            case let .artifact(id): pendingArtifacts.append(id)
            }
        }
        guard flushTask == nil, !pendingPaths.isEmpty || !pendingArtifacts.isEmpty else { return }
        flushTask = Task { [weak self] in
            // Yields once, so the other rows drawn in the same layout pass
            // add their links before the pending checks are sent.
            await Task.yield()
            await self?.flush()
        }
    }

    /// Opens `target` from a tap that isn't on a drawn link, such as a row on
    /// an agent's Artifacts tab: asks the computer about it first, unless a
    /// confirmation is already held, then opens it as a confirmed link opens.
    /// A tap means the reader wants it now, so an earlier "no" doesn't stop
    /// the check. Returns false when nothing opened: the computer didn't
    /// confirm it, or it describes nothing the phone can show, or `target` is
    /// not a file or an artifact. `asPage` opens a confirmed HTML artifact on
    /// its page (`openDocument(for:from:asPage:)`).
    func confirmAndOpen(_ target: ChatLinkTarget, from source: UIView?, asPage: Bool = false) async -> Bool {
        guard let key = CheckKey(target) else { return false }
        if !opens(target) {
            checks[key] = .checking
            switch key {
            case let .file(path): await checkFiles([path])
            case let .artifact(id): await checkArtifact(id)
            }
        }
        guard opens(target) else { return false }
        if let page = webPage(of: target) {
            // What the person has tapped is a row with the artifact's title.
            links.openPage(page, words: artifactTitle(for: target) ?? "", source: source)
        } else {
            openDocument(for: target, from: source, asPage: asPage)
        }
        return true
    }

    private func flush() async {
        while !pendingPaths.isEmpty || !pendingArtifacts.isEmpty {
            let paths = Array(pendingPaths.prefix(DocumentRead.fileStatusLimit))
            pendingPaths.removeFirst(paths.count)
            if !paths.isEmpty { await checkFiles(paths) }
            let ids = pendingArtifacts
            pendingArtifacts = []
            for id in ids { await checkArtifact(id) }
        }
        flushTask = nil
    }

    private func checkFiles(_ paths: [String]) async {
        guard await client.isOperationAvailable(FedOperation.operatorFileStatus.rawValue) else {
            settle(paths.map { (CheckKey.file($0), .plain(until: now() + Self.recheckAfter)) })
            return
        }
        do {
            let statuses = try await client.fileStatuses(paths: paths)
            settle(zip(paths, statuses).map { path, status in
                guard case let .exists(size, _) = status else {
                    return (.file(path), .plain(until: now() + Self.recheckAfter))
                }
                return (.file(path), .opens(.file(path: path, line: nil, size: size)))
            })
        } catch let error as ManagementCallError where error.code != nil {
            // The computer refused the whole check with a code, as one running
            // a version that doesn't serve the operation yet does. A refusal
            // is an answer, so the links wait as long as after any other no.
            settle(paths.map { (CheckKey.file($0), .plain(until: now() + Self.recheckAfter)) })
        } catch {
            settle(paths.map { (CheckKey.file($0), .plain(until: now() + Self.retryAfter)) })
        }
    }

    private func checkArtifact(_ id: String) async {
        guard await client.isOperationAvailable(FedOperation.artifactGet.rawValue) else {
            settle([(.artifact(id), .plain(until: now() + Self.recheckAfter))])
            return
        }
        do {
            let summary = try await client.artifactSummary(id: id)
            settle([(.artifact(id), Self.opensArtifact(summary)
                ? .opens(.artifact(summary)) : .plain(until: now() + Self.recheckAfter))])
        } catch let error as ManagementCallError where error.code != nil {
            // The computer answered with a refusal, such as an unknown id.
            settle([(.artifact(id), .plain(until: now() + Self.recheckAfter))])
        } catch {
            settle([(.artifact(id), .plain(until: now() + Self.retryAfter))])
        }
    }

    private func settle(_ answers: [(CheckKey, Check)]) {
        for (key, check) in answers { checks[key] = check }
        links.restyle(for: self)
    }

    /// Whether an artifact can be shown: it has bytes, or it is a link to a
    /// web page. A link to anything else, such as a file path or an app's own
    /// scheme, never opens from the phone.
    static func opensArtifact(_ summary: ArtifactSummary) -> Bool {
        switch summary.kind {
        case "file": return true
        case "link":
            guard let scheme = summary.url?.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https"
        default: return false
        }
    }

    // MARK: Files held for the reader

    /// The file as last read for this conversation, if it was.
    func heldFile(at path: String) -> DocumentRead.HeldFile? {
        heldFiles.last { $0.path == path }?.file
    }

    /// Keeps a file the reader read, dropping the oldest beyond
    /// `heldFileLimit`.
    func hold(_ file: DocumentRead.HeldFile, at path: String) {
        heldFiles.removeAll { $0.path == path }
        heldFiles.append((path, file))
        if heldFiles.count > Self.heldFileLimit { heldFiles.removeFirst(heldFiles.count - Self.heldFileLimit) }
    }
}
