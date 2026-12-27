import AVFoundation
import AVKit
import Observation
import UIKit

/// What the video page shows: the check of the file before playing, the
/// player, or why the video can't play.
enum VideoPlayback: Equatable {
    case checking
    case playing
    /// The file isn't finished, so its length and contents can still change
    /// under a seek. It plays once the agent has finished writing it.
    case stillBeingWritten
    /// A refusal that the same request always gets.
    case refused(String)
    /// A failure worth trying again.
    case failed(String?)
}

/// Plays Photos videos, streams sealed artifacts, and verifies a transcript
/// attachment before playing it from a temporary file.
@MainActor
@Observable
final class VideoPlayerModel {
    private enum Source {
        case remote(ArtifactAddress, any ManagementClient)
        case local(AVAsset?, ChatAttachmentFile?)
        case transcript(digest: String, harness: String, session: String, client: any ManagementClient, directory: URL)
    }

    var address: ArtifactAddress? {
        if case let .remote(address, _) = source { return address }
        return nil
    }
    let computerName: String?
    @ObservationIgnored private let source: Source
    private let title: String?
    private(set) var playback: VideoPlayback = .checking
    private(set) var player: AVPlayer?
    @ObservationIgnored private var loader: ArtifactResourceLoader?
    @ObservationIgnored private var transcriptFile: ChatAttachmentFile?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?

    init(address: ArtifactAddress, client: any ManagementClient, title: String? = nil, computerName: String? = nil) {
        source = .remote(address, client)
        self.computerName = computerName
        self.title = title
    }

    init(local asset: AVAsset?, holding file: ChatAttachmentFile? = nil) {
        source = .local(asset, file)
        computerName = nil
        title = nil
    }

    init(transcriptDigest: String, harness: String, session: String, client: any ManagementClient,
         title: String, computerName: String? = nil,
         directory: URL = AppStores.current.places.transcriptVideos) {
        source = .transcript(digest: transcriptDigest, harness: harness, session: session, client: client, directory: directory)
        self.title = title
        self.computerName = computerName
    }

    /// Checks the file, then starts the player. A computer without range reads
    /// can't stream, and a file still being written isn't played.
    func load() async {
        guard playback != .playing else { return }
        playback = .checking
        switch source {
        case let .local(asset, _):
            guard let asset, (try? await asset.load(.isPlayable)) == true else {
                playback = .failed(String(localized: .Artifacts.docVideoStopped))
                return
            }
            guard !Task.isCancelled else { return }
            start(asset)
        case let .remote(address, client): await loadRemote(address: address, client: client)
        case let .transcript(digest, harness, session, client, directory):
            do {
                let file = try await OccipitalMedia.videoFile(client: client, harness: harness, session: session,
                                                              sha256: digest, title: title ?? "", directory: directory)
                let asset = AVURLAsset(url: file.url)
                guard try await asset.load(.isPlayable) else {
                    if !Task.isCancelled { playback = .failed(String(localized: .Artifacts.docVideoStopped)) }
                    return
                }
                try Task.checkCancellation()
                transcriptFile = file
                start(asset)
            } catch {
                if !Task.isCancelled { playback = .failed(String(localized: .Artifacts.docVideoStopped)) }
            }
        }
    }

    private func loadRemote(address: ArtifactAddress, client: any ManagementClient) async {
        guard await client.isOperationAvailable(FedOperation.artifactReadRange.rawValue) else {
            playback = .refused(String(localized: .Artifacts.videoNotStreamed(computer: computerName)))
            return
        }
        do {
            let loader = ArtifactResourceLoader(address: address, client: client, title: title)
            try (try await loader.fileStat()).requireSealed()
            self.loader = loader
            start(loader.asset)
        } catch let error as ArtifactReadError {
            playback = Self.playback(for: error, computerName: computerName)
        } catch {
            playback = .failed(error.managementCode == nil ? error.reasonSentence : nil)
        }
    }

    /// Stops playback and every range read still running.
    func stop() {
        player?.pause()
        statusObservation = nil
        loader?.cancel()
        loader = nil
        player = nil
        transcriptFile = nil
    }

    private func start(_ asset: AVAsset) {
        let item = AVPlayerItem(asset: asset)
        // A range that fails mid-play fails the item; the page then says so
        // and offers to try again, rather than leaving a frozen frame.
        statusObservation = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.itemFailed() }
        }
        let player = AVPlayer(playerItem: item)
        self.player = player
        // Sound plays with the ringer switch silenced, as video does elsewhere.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        playback = .playing
        player.play()
    }

    private func itemFailed() {
        stop()
        playback = .failed(String(localized: .Artifacts.docVideoStopped))
    }

    static func playback(for error: ArtifactReadError, computerName: String? = nil) -> VideoPlayback {
        switch error {
        case .stillBeingWritten: .stillBeingWritten
        case let .refused(code, _) where error.isPermanent: .refused(ArtifactReadError.refusalSentence(code, computerName: computerName))
        default: .failed(error.errorDescription ?? String(localized: .Artifacts.videoNotLoaded))
        }
    }

    /// Whether a document's type is a video. Only a stored artifact or an
    /// ask's attachment can be streamed: a file opened by its path has no range
    /// read, so it stays with the document reader.
    static func isVideo(mime: String, title: String? = nil) -> Bool {
        mime.lowercased().hasPrefix("video/")
            || ArtifactVideoType.binaryFallback(mime: mime, title: title) != nil
    }
}

/// The video reader keeps the system player and its controls below the reader bar.
final class VideoPlayerPage: DocumentPageController {
    private struct Input: Equatable {
        let playback: VideoPlayback
        let player: AVPlayer?
    }

    private let model: VideoPlayerModel
    private var input: Input?
    private var loadTask: Task<Void, Never>?

    init(title: String, mime: String, digest: String, model: VideoPlayerModel, close: @escaping () -> Void) {
        self.model = model
        super.init(title: title, mime: mime, digest: digest, close: close)
    }

    required init?(coder: NSCoder) { nil }

    deinit { loadTask?.cancel() }

    // The system player hides the top status bar on an iPad while the video is shown.
    override var prefersStatusBarHidden: Bool {
        traitCollection.userInterfaceIdiom == .pad && input?.playback == .playing
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startLoad()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        loadTask?.cancel()
        model.stop()
    }

    func refresh() {
        let next = withObservationTracking {
            Input(playback: model.playback, player: model.player)
        } onChange: { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        guard next != input else { return }
        let wasPlaying = input?.playback == .playing
        input = next
        let retry = { [weak self] in self?.startLoad() ?? () }
        switch next.playback {
        case .checking:
            show(AskAttachmentMessage(loading: String(localized: .Artifacts.videoFetching(computer: model.computerName))))
        case .playing:
            guard let player = next.player else { show(nil as UIView?); return }
            let systemPlayer = AVPlayerViewController()
            systemPlayer.player = player
            systemPlayer.view.backgroundColor = .black
            show(systemPlayer, bottomColor: .black)
        case .stillBeingWritten:
            show(AskAttachmentMessage(symbol: "hourglass", symbolLabel: String(localized: .Artifacts.symbolWaiting),
                title: String(localized: .Artifacts.videoStillWritten), detail: String(localized: .Artifacts.videoPlaysLater), retry: retry))
        case .refused(let message):
            show(AskAttachmentMessage(symbol: "nosign", symbolLabel: String(localized: .Artifacts.symbolStop),
                title: String(localized: .Artifacts.videoCannotPlay), detail: message))
        case .failed(let message):
            show(AskAttachmentMessage(symbol: "exclamationmark.triangle", symbolLabel: String(localized: .Artifacts.symbolWarning),
                title: String(localized: .Artifacts.videoFailed), detail: message, retry: retry))
        }
        if wasPlaying != (next.playback == .playing) {
            setNeedsStatusBarAppearanceUpdate()
            parent?.setNeedsStatusBarAppearanceUpdate()
        }
    }

    private func startLoad() {
        loadTask?.cancel()
        loadTask = Task { [model] in await model.load() }
    }
}
