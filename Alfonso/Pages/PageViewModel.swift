import Foundation
import Observation

/// The agent session an HTML page is bundled under: the session whose file
/// tools read the page and its files, so the page reaches only what that
/// session's agent could read.
struct PageSession: Equatable, Sendable {
    let harness: String
    let session: String

    init(harness: String, session: String) {
        self.harness = harness
        self.session = session
    }

    /// The session an agent runs in now, or nil when it has none.
    init?(residence: AgentFleetResidence?) {
        guard let residence, let session = residence.session else { return nil }
        self.init(harness: residence.harness, session: session)
    }
}

/// An HTML file in the reader: its source, as any text file shows, and its
/// page, drawn from a bundle the agent's computer seals when the reader first
/// asks for the page.
///
/// The bundle is made only on that first request. The chat's reader asks as it
/// opens the file, unless the link names a line, so a file opened on its source
/// and read only there costs the computer nothing. Each request for the page
/// after a failure makes it again; an unchanged file comes back as the same
/// bundle.
@MainActor
@Observable
final class PageViewModel {
    enum Mode: Equatable { case source, page }

    enum Phase: Equatable {
        /// The page hasn't been asked for.
        case idle
        /// The computer is making the bundle, or the phone is reading it.
        case preparing
        case ready
        /// The computer or the phone won't show this page; asking again gets
        /// the same answer.
        case refused(String)
        /// Asking again may work.
        case failed(String?)
        /// The page's web content stopped (WebKit ended its process). Shown
        /// with a button to show it again, never reloaded by itself.
        case stopped
    }

    let request: PageBundleRequest
    var path: String? {
        guard case let .file(path, _) = request else { return nil }
        return path
    }
    var session: PageSession? {
        guard case let .file(_, session) = request else { return nil }
        return session
    }
    private(set) var mode: Mode = .source
    private(set) var phase: Phase = .idle
    /// The files the computer left out of the bundle that the page will be
    /// missing, with why, for the line under the page
    /// (`PageManifest.omissionsToShow`).
    private(set) var omitted: [PageOmission] = []
    /// Serves the open page's files. A new one comes with each bundle, so a
    /// page shown again never reads through an earlier page's loader.
    private(set) var loader: PageResourceLoader?
    /// The computer the page comes from, named in what the reader is told.
    let computerName: String?
    /// Whether the open page runs fully, without Lockdown Mode: the reader
    /// chose it for this bundle, now or earlier.
    private(set) var runsFully = false
    /// The open bundle's key in the run-fully store.
    @ObservationIgnored private var bundleKey: String?
    @ObservationIgnored private let client: any ManagementClient
    @ObservationIgnored private let runFullyStore: PageRunFullyStore
    @ObservationIgnored private let phoneLockedDown: Bool
    @ObservationIgnored private var preparation: Task<Void, Never>?

    /// `runFully` and `phoneLockedDown` stand in for the app's store and the
    /// phone's own setting in tests.
    init(path: String, session: PageSession, client: any ManagementClient, computerName: String? = nil,
         runFully: PageRunFullyStore? = nil, phoneLockedDown: Bool? = nil) {
        request = .file(path: path, session: session)
        self.client = client
        self.computerName = computerName
        runFullyStore = runFully ?? .shared
        self.phoneLockedDown = phoneLockedDown ?? PageLockdown.phoneIsLockedDown
    }

    /// An attachment is bundled under its question, not a guessed file path
    /// or the asking agent's current session.
    init(ask: String, attachment: AskAttachmentRef, client: any ManagementClient, computerName: String? = nil,
         runFully: PageRunFullyStore? = nil, phoneLockedDown: Bool? = nil) {
        request = .attachment(ask: ask, ref: attachment)
        mode = .page
        self.client = client
        self.computerName = computerName
        runFullyStore = runFully ?? .shared
        self.phoneLockedDown = phoneLockedDown ?? PageLockdown.phoneIsLockedDown
    }

    /// An HTML artifact opened from the Artifacts list, bundled by its id
    /// alone. It opens on its page, like an attachment.
    init(listedArtifact id: String, client: any ManagementClient, computerName: String? = nil,
         runFully: PageRunFullyStore? = nil, phoneLockedDown: Bool? = nil) {
        request = .listedArtifact(id: id)
        mode = .page
        self.client = client
        self.computerName = computerName
        runFullyStore = runFully ?? .shared
        self.phoneLockedDown = phoneLockedDown ?? PageLockdown.phoneIsLockedDown
    }

    /// Whether `path` names an HTML file, by its extension.
    nonisolated static func isHTML(path: String) -> Bool {
        ["html", "htm"].contains(ComputerPath(path).fileExtension.lowercased())
    }

    nonisolated static func isHTML(mime: String, title: String) -> Bool {
        let type = mime.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return type == "text/html" || type == "application/xhtml+xml" || isHTML(path: title)
    }

    let allowsWebAccess = AppStores.current.reachesOutside

    func showSource() {
        mode = .source
    }

    /// Shows the page, asking the computer for its bundle unless one is
    /// already open.
    func showPage() {
        mode = .page
        switch phase {
        case .idle, .failed, .stopped: prepare()
        case .preparing, .ready, .refused: break
        }
    }

    /// Asks the computer to bundle the page, then reads and checks the bundle.
    func prepare() {
        preparation?.cancel()
        loader?.close()
        loader = nil
        bundleKey = nil
        runsFully = false
        phase = .preparing
        let request = request, client = client
        preparation = Task { [weak self] in
            do {
                let reply = try await client.pageBundle(request)
                let manifest = try await PageManifest.load(reply, client: client)
                guard !Task.isCancelled, let self else { return }
                self.omitted = manifest.omissionsToShow
                let key = PageRunFullyStore.pageKey(computer: client.computerID, bundle: reply.bundle)
                self.bundleKey = key
                self.runsFully = self.allowsWebAccess && manifest.allowsNetwork && !self.phoneLockedDown && self.runFullyStore.contains(key)
                self.loader = PageResourceLoader(manifest: manifest, client: client)
                self.phase = .ready
            } catch is CancellationError {
                return
            } catch let refusal as PageBundleRefusal {
                guard let self else { return }
                let sentence = if case .listedArtifact = request {
                    refusal.listedSentence(computer: self.computerName)
                } else {
                    refusal.sentence(computer: self.computerName)
                }
                self.phase = refusal.isTemporary ? .failed(sentence) : .refused(sentence)
            } catch let refusal as PageManifest.Refusal {
                guard let self else { return }
                let sentence = switch refusal {
                case .fileTooLarge, .totalTooLarge: PageBundleRefusal.entryTooLarge.sentence(computer: self.computerName)
                default: String(localized: .Pages.webNotAccepted(computer: self.computerName))
                }
                self.phase = .refused(sentence)
            } catch {
                guard !Task.isCancelled else { return }
                self?.phase = .failed(error.managementCode == nil ? error.reasonSentence : nil)
            }
        }
    }

    /// The line under a page whose scripts run in Lockdown Mode, or nil: a page
    /// without network runs no scripts, so Lockdown Mode changes nothing for
    /// it, and a page running fully needs no line.
    var lockdownLine: PageLockdown.Line? {
        guard allowsWebAccess, phase == .ready, let loader, loader.manifest.allowsNetwork, !runsFully else { return nil }
        return phoneLockedDown ? .phoneLockedDown : .offer
    }

    /// Runs the open page fully and remembers that for its bundle. Does
    /// nothing unless the page offers it.
    func runFully() {
        guard lockdownLine == .offer, let bundleKey else { return }
        runFullyStore.remember(bundleKey)
        runsFully = true
    }

    /// The page's web content stopped. The page stays stopped until the reader
    /// asks for it again.
    func webContentStopped() {
        loader?.close()
        loader = nil
        phase = .stopped
    }

    /// Stops every read for the page. Called when the reader closes.
    func close() {
        preparation?.cancel()
        loader?.close()
        loader = nil
    }

    /// The line naming what the page is missing, or nil when nothing was
    /// left out: "styles.css was left out: the agent isn't allowed to read it."
    var omittedLine: String? { Self.omittedLine(omitted) }

    static func omittedLine(_ omitted: [PageOmission]) -> String? {
        switch omitted.count {
        case 0:
            return nil
        case 1:
            return String(localized: .Pages.pageFileLeftOut(file: omitted[0].path, why: omitted[0].reason.phrase))
        default:
            let named = omitted.prefix(3).map { "\($0.path) (\($0.reason.phrase))" }.joined(separator: ", ")
            let count = String(omitted.count)
            return omitted.count > 3
                ? String(localized: .Pages.leftOutMore(count: count, files: named, more: String(omitted.count - 3)))
                : String(localized: .Pages.leftOutMany(count: count, files: named))
        }
    }
}
