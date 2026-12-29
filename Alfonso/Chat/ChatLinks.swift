import SignedKit
import UIKit

/// Where a link in an agent's message leads.
///
/// Agents write references as markdown links with a human label:
/// `[the question](ask_00000001)` for an ask, `[report](art_12ab34cd)` for an
/// artifact, `[File.swift](/abs/path/File.swift:12)` for a file on their
/// computer. The markdown parser keeps the part in parentheses as the link's
/// URL, and `init(_:)` sorts that URL into one of the cases below by what it
/// names.
enum ChatLinkTarget: Hashable, Sendable {
    /// A web page, opened in Safari.
    case web(URL)
    /// An ask, by its request id.
    case ask(requestID: String)
    /// Something an agent saved, such as a report, by its artifact id.
    case artifact(id: String)
    /// A stored artifact attached to the question `ask`, opened as that
    /// question's attachment so notes on it go into that question's review.
    /// No link in a message names one; an agent's Artifacts tab opens a
    /// review of an attachment this way.
    case attachment(id: String, ask: String)
    /// A file on the computer running the conversation, by its absolute path,
    /// with the line the link points at when it names one.
    case file(path: String, line: Int?)
    /// Anything the phone has nowhere to open: a work item, a relative path,
    /// a path the phone may not ask the computer about
    /// (`ComputerPath.mayBeRead`), or a link of any other scheme.
    case other

    init(_ url: URL) {
        let reference = url.relativeString
        let path = reference.removingPercentEncoding.map { ComputerPath(Self.restoringLinuxServer($0)) }
        // The drive that begins a Windows path parses as the link's scheme.
        if let scheme = url.scheme?.lowercased(), path?.isWindows != true {
            self = scheme == "http" || scheme == "https" ? .web(url) : .other
            return
        }
        if reference.wholeMatch(of: #/ask_[0-9a-f]{8,}/#) != nil {
            self = .ask(requestID: reference)
        } else if reference.wholeMatch(of: #/art_[0-9a-f]{8,}/#) != nil {
            self = .artifact(id: reference)
        } else if let path, path.isAbsolute, path.mayBeRead, path.text != path.root {
            // `File.swift:12` names line 12, and `File.swift:12:4` names a
            // column too, which the reader doesn't use.
            if let named = path.text.wholeMatch(of: #/(.+?):([0-9]+)(?::[0-9]+)?/#) {
                self = .file(path: String(named.1), line: Int(named.2).flatMap { $0 > 0 ? $0 : nil })
            } else {
                self = .file(path: path.text, line: nil)
            }
        } else {
            self = .other
        }
    }
}

extension ChatLinkTarget {
    /// Markdown reads `\\` as one escaped backslash, so a link written as
    /// `\\wsl$\Ubuntu\notes.md` arrives with only one in front. Puts the other
    /// back for the two servers whose files a link may open.
    private static func restoringLinuxServer(_ path: String) -> String {
        guard path.hasPrefix("\\"), !path.hasPrefix("\\\\") else { return path }
        let restored = "\\" + path
        return ComputerPath(restored).mayBeRead ? restored : path
    }
}

/// Decides which links in agent messages open, and opens them.
///
/// A link opens only where it leads to something the phone can show, so a tap
/// never ends at nothing. A web page can open when browsing is available. An ask does while it still
/// waits for the phone's user to answer it. The home screen's coordinator
/// (`HomeShellLiveCoordinator`) supplies both halves of that: it sets
/// `openAsk` to push the ask's page, and each time it polls the computer it
/// calls `setWaitingAsks` with the asks still waiting for an answer. An ask
/// not in that set, such as one already answered, reads as plain text. A file
/// or an artifact opens only inside a conversation, once the conversation's
/// `ChatLinkScope` has confirmed it on the computer running the conversation.
/// Each chat text view registers here once it shows a link, and styles its
/// links again when the waiting asks or its scope's answers change.
@MainActor
final class ChatLinks {
    /// The app's instance, kept current by the home screen.
    static var shared: ChatLinks { AppStores.current.chatLinks }

    /// The request ids of the asks waiting on the reader.
    private(set) var waitingAsks: Set<String> = []
    /// Opens an ask's page. Until a screen that can show one sets it, no ask
    /// link opens.
    var openAsk: ((String) -> Void)?
    /// Opens a web page in Safari; tests replace it. For a link that a Fonso has written use `openPage`.
    var openWeb: (URL) -> Void
    let canOpenWeb: Bool
    /// Asks before a link opens whose words name another site; tests replace it.
    var askAboutLink: (LinkWords, UIView?, @escaping () -> Void) -> Void = { link, source, open in
        guard let presenter = ChatLinks.presenter(for: source) else { return }
        PageConfirmationController(.misled(link), onConfirm: open).present(from: presenter)
    }

    private let views = NSHashTable<SelectableMarkdownTextView>.weakObjects()

    init(canOpenWeb: Bool = true) {
        self.canOpenWeb = canOpenWeb
        openWeb = { url in if canOpenWeb { UIApplication.shared.open(url) } }
    }

    func setWaitingAsks(_ requestIDs: Set<String>) {
        guard requestIDs != waitingAsks else { return }
        waitingAsks = requestIDs
        for view in views.allObjects { view.restyleLinks() }
    }

    /// Has `view` style its links again whenever the waiting asks change.
    func register(_ view: SelectableMarkdownTextView) {
        views.add(view)
    }

    /// Has every view in `scope`'s conversation style its links again, after
    /// the scope's checks answered whether files or artifacts can be shown.
    func restyle(for scope: ChatLinkScope) {
        for view in views.allObjects where view.linkScope === scope { view.restyleLinks() }
    }

    /// Whether a link to `target` opens, and so is drawn as a link. `scope`
    /// is the conversation the link is in; a file or artifact opens only in
    /// one.
    func opens(_ target: ChatLinkTarget, scope: ChatLinkScope? = nil) -> Bool {
        switch target {
        case .web: canOpenWeb
        case let .ask(requestID): openAsk != nil && waitingAsks.contains(requestID)
        case .artifact, .attachment, .file:
            (scope?.opens(target) ?? false) && (canOpenWeb || scope?.webPage(of: target) == nil)
        case .other: false
        }
    }

    /// Opens a link. A file or artifact opens in the reader, out of `source`,
    /// the view the link was tapped in; an artifact that only names a web page
    /// opens that page in Safari. `words` are what the person sees of the link.
    func open(_ target: ChatLinkTarget, words: String, scope: ChatLinkScope? = nil, source: UIView? = nil) {
        guard opens(target, scope: scope) else { return }
        switch target {
        case let .web(url): openPage(url, words: words, source: source)
        case let .ask(requestID): openAsk?(requestID)
        case .artifact, .attachment, .file:
            if let page = scope?.webPage(of: target) {
                openPage(page, words: words, source: source)
            } else {
                scope?.openDocument(for: target, from: source)
            }
        case .other: break
        }
    }

    /// The one way to the browser for a link that a Fonso has written. Its words can name another site than the one it leads to; then the
    /// person decides first.
    func openPage(_ url: URL, words: String, source: UIView? = nil) {
        guard canOpenWeb else { return }
        guard let link = LinkWords.misled(words, address: url) else { return openWeb(url) }
        askAboutLink(link, source) { [openWeb] in openWeb(url) }
    }

    /// The screen in front, over which the question comes.
    private static func presenter(for source: UIView?) -> UIViewController? {
        let window = source?.window ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        var front = window?.rootViewController
        while let next = front?.presentedViewController, !next.isBeingDismissed { front = next }
        return front
    }

    /// Every link target in `text`, in order.
    static func targets(in text: NSAttributedString) -> [ChatLinkTarget] {
        var found: [ChatLinkTarget] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let url = value as? URL { found.append(ChatLinkTarget(url)) }
        }
        return found
    }

    /// A message's text as shown, with the ranges to draw as chips.
    ///
    /// A web link keeps the text's own colour and is underlined. An ask link
    /// that opens keeps the text's colour too and is drawn on an amber chip
    /// (`chips`), the colour the app gives everything waiting for the phone's
    /// user. A file or artifact link that opens keeps the text's colour and is
    /// drawn on a plain card chip (`documentChips`). A link that doesn't open
    /// loses its link, so it reads and behaves as plain text. Fonts never
    /// change, and an underline is drawn within its line, so the shown text
    /// lays out exactly like the text its row was measured from.
    func shown(
        _ text: NSAttributedString, scope: ChatLinkScope? = nil
    ) -> (text: NSAttributedString, chips: [NSRange], documentChips: [NSRange]) {
        var styled: NSMutableAttributedString?
        var chips: [NSRange] = []
        var documentChips: [NSRange] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let value else { return }
            // Mention attachments carry their own pixels; link restyling must
            // neither underline them nor remove their local navigation route.
            if let url = value as? URL, url.scheme == "cortexkit-mention-agent" { return }
            let target = (value as? URL).map { ChatLinkTarget($0) } ?? .other
            let copy = styled ?? NSMutableAttributedString(attributedString: text)
            styled = copy
            guard opens(target, scope: scope) else {
                copy.removeAttribute(.link, range: range)
                return
            }
            switch target {
            case .web: copy.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case .ask: chips.append(range)
            case .artifact, .attachment, .file: documentChips.append(range)
            case .other: break
            }
        }
        return (styled ?? text, chips, documentChips)
    }
}
