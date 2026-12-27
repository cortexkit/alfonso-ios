import ImageIO
import UIKit

extension TranscriptSpokenMessage.Media {
    var webURL: URL? {
        guard kind == "link", let url, let address = URL(string: url), let scheme = address.scheme?.lowercased(),
              ["http", "https"].contains(scheme), address.host != nil else { return nil }
        return address
    }

    var chip: (title: String, icon: String)? {
        let title = title.flatMap { $0.isEmpty ? nil : $0 }
        switch kind {
        case "video": return (title ?? String(localized: .Chat.messageVideo), "play.rectangle")
        case "file": return (name ?? String(localized: .Chat.fileUnnamed), "doc")
        case "link":
            guard let host = webURL?.host else { return nil }
            return (title ?? host, "link")
        case "diff":
            guard let diff, artifact?.isEmpty == false else { return nil }
            return (diff.title, "plus.forwardslash.minus")
        default: return nil
        }
    }

    var videoName: String {
        [name, title].compactMap { $0 }.first { !$0.isEmpty } ?? String(localized: .Chat.messageVideo)
    }

    @MainActor func height(at width: CGFloat) -> CGFloat? {
        if videoArtifact != nil, let video {
            return TranscriptRowView.previewLayout(for: [video.size], width: width)?.size.height
        }
        if kind == "image", artifact != nil, let widthInPixels = self.width, widthInPixels > 0,
           let heightInPixels = self.height, heightInPixels > 0 {
            return min(TranscriptRowView.singlePreviewMaxSide,
                       max(1, ceil(width * CGFloat(heightInPixels) / CGFloat(widthInPixels))))
        }
        if let diff { return TranscriptChangeSetCard.height(for: diff) }
        guard chip != nil else { return nil }
        return 44
    }
}

extension TranscriptSpokenMessage.Diff {
    var title: String {
        switch changes {
        case let .pullRequest(number, _): "\(String(localized: .Chat.diffPullRequest(number: String(number)))) · \(repository.displayName)"
        case let .commit(sha): "\(String(localized: .Chat.diffCommit(commit: String(sha.prefix(7))))) · \(repository.displayName)"
        case .range: String(localized: .Chat.diffInRepository(repository: repository.displayName))
        }
    }

    private var fileCount: String { String(localized: .Chat.diffFiles(number: String(files.count), count: files.count)) }

    var subtitle: String {
        let counts = [added.map { "+\($0)" }, removed.map { "−\($0)" }].compactMap { $0 }
        return counts.isEmpty ? fileCount : "\(fileCount) · \(counts.joined(separator: " "))"
    }

    var spokenLabel: String {
        let identity: String
        switch changes {
        case let .pullRequest(number, _): identity = String(localized: .Chat.diffPullRequestIn(number: String(number), repository: repository.displayName))
        case let .commit(sha): identity = String(localized: .Chat.diffCommitIn(commit: String(sha.prefix(7)), repository: repository.displayName))
        case .range: identity = title
        }
        let facts = [identity, fileCount, added.map { String(localized: .Chat.diffAdded(number: String($0), count: $0)) },
                     removed.map { String(localized: .Chat.diffRemoved(number: String($0), count: $0)) }]
        return "\(facts.compactMap { $0 }.joined(separator: ", ")). \(String(localized: .Chat.diffOpens))"
    }
}

@MainActor
final class TranscriptSpokenQuoteView: UIButton {
    private let label: UILabel

    init(reply: TranscriptSpokenMessage.Reply, open: @escaping (String) -> Void) {
        label = Self.makeLabel(reply.quote ?? "")
        super.init(frame: .zero)
        backgroundColor = RoomStyle.mineFillUIColor
        layer.cornerRadius = 10
        clipsToBounds = true
        let stripe = UIView()
        stripe.backgroundColor = RoomStyle.tint(for: "reader").accentColor
        stripe.isUserInteractionEnabled = false
        stripe.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stripe)
        addSubview(label)
        NSLayoutConstraint.activate([
            stripe.leadingAnchor.constraint(equalTo: leadingAnchor), stripe.widthAnchor.constraint(equalToConstant: 2),
            stripe.topAnchor.constraint(equalTo: topAnchor), stripe.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = reply.quote
        accessibilityIdentifier = "transcript-message-quote"
        addAction(UIAction { _ in open(reply.messageID) }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { nil }

    static func height(for quote: String, width: CGFloat) -> CGFloat {
        ceil(makeLabel(quote).sizeThatFits(CGSize(width: max(1, width - 24), height: .greatestFiniteMagnitude)).height) + 20
    }

    private static func makeLabel(_ quote: String) -> UILabel {
        let label = UILabel()
        label.font = RoomStyle.prose.font
        label.textColor = AgentPagePalette.UIColors.ink
        label.text = quote
        label.numberOfLines = 3
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}

/// A picture sent with a message, as the transcript page describes it before
/// anything is loaded.
struct TranscriptSpokenPicture: Hashable {
    /// Below this size the whole file is read at once: a first read for the
    /// small version would only make the person wait for two.
    static let smallFileBytes = 150_000

    let computer: String?
    let artifact: String
    /// The session and message a read of the small version names.
    let session: String?
    let messageID: String?
    let byteCount: Int?
    /// The whole picture's size in pixels.
    let pixelSize: CGSize?

    init(artifact: String, item: TranscriptSpokenMessage.Media, computer: String?, session: String?, messageID: String?) {
        self.computer = computer
        self.artifact = artifact
        self.session = session
        self.messageID = messageID
        byteCount = item.byteCount
        pixelSize = item.width.flatMap { width in item.height.map { CGSize(width: width, height: $0) } }
    }

    var wholeKey: TranscriptSpokenPictureCache.Key { .init(computer: computer, artifact: artifact, small: nil) }

    /// Nil when the small version isn't worth asking for, or can't be named.
    var smallKey: TranscriptSpokenPictureCache.Key? {
        guard let session, let messageID, !messageID.isEmpty, byteCount.map({ $0 >= Self.smallFileBytes }) ?? true
        else { return nil }
        return .init(computer: computer, artifact: artifact, small: .init(session: session, messageID: messageID))
    }
}

/// The pictures one open chat has fetched for its spoken messages, so a row that
/// scrolls back draws what the phone already has. It keeps the bytes as they
/// were served, a small version's or the whole file's, and one copy of each
/// scaled to the row.
@MainActor
final class TranscriptSpokenPictureCache: NSObject {
    struct Key: Hashable {
        /// The message a small version is read through. A computer that serves
        /// it for one message can refuse it for another, so each has its own.
        struct Small: Hashable {
            let session: String
            let messageID: String
        }

        let computer: String?
        let artifact: String
        /// Nil for the whole file.
        let small: Small?
    }

    /// What a row draws, or why it draws nothing.
    enum Loaded {
        case picture(Data, key: Key)
        /// Nothing to draw. A row that comes back on screen may try again.
        case nothing
        /// The computer couldn't answer just now, so ask again after a while.
        case askAgain
    }

    private struct Picture {
        let bytes: Data
        var copy: UIImage?
        /// The longer side the copy was scaled to, in pixels.
        var copySide = 0
        var lastUse = 0

        var cost: Int { bytes.count + (copy?.cgImage.map { $0.bytesPerRow * $0.height } ?? 0) }
    }

    /// Room for the largest picture a computer serves (20 MiB) with its scaled
    /// copy, or many of ordinary size. Home keeps several chats open, and each
    /// has a cache of its own, so the limit stays close to that.
    private static let byteLimit = 26 * 1_048_576

    /// How long a row on screen waits before it asks again for a picture its
    /// computer couldn't read. Each further wait is twice as long, up to
    /// `longestRetryDelay`.
    var firstRetryDelay: Duration = .seconds(5)
    static let longestRetryDelay: Duration = .seconds(60)

    private let thumbnails: OccipitalThumbnailStore
    private var pictures: [Key: Picture] = [:]
    private var downloads: [Key: Task<Data?, Never>] = [:]
    private var smallReads: [Key: Task<Loaded, Never>] = [:]
    /// Small versions the computer refused for good. A row that comes back
    /// must not ask for them again.
    private var onlyWholeFile = Set<Key>()
    private var unknown = Set<Key>()
    private var uses = 0

    init(thumbnails: OccipitalThumbnailStore = .shared) {
        self.thumbnails = thumbnails
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(clear),
            name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    deinit {
        for download in downloads.values { download.cancel() }
        for read in smallReads.values { read.cancel() }
    }

    /// What a row can draw at once: the whole file when the chat already holds
    /// it, or else the small version.
    func held(_ picture: TranscriptSpokenPicture) -> (bytes: Data, key: Key)? {
        for key in [picture.wholeKey, picture.smallKey].compactMap({ $0 }) {
            if let bytes = bytes(for: key) { return (bytes, key) }
        }
        return nil
    }

    /// Reads what a row draws: the small version, and the whole file only when
    /// the computer has no small one. Rows that want the same picture share the
    /// read, and it runs on when a row scrolls away.
    ///
    /// As with `download`, await the returned task without holding the cache.
    func load(_ picture: TranscriptSpokenPicture, client: any ManagementClient) -> Task<Loaded, Never> {
        guard let key = picture.smallKey, let small = key.small, !onlyWholeFile.contains(key) else {
            return loadWholeFile(picture, client: client)
        }
        if unknown.contains(key) { return Task { .nothing } }
        if let running = smallReads[key] { return running }
        let thumbnails = thumbnails
        let task = Task { [weak self] () -> Loaded in
            let reply = await OccipitalMedia.spokenPicture(client: client, session: small.session, artifact: key.artifact,
                                                           messageID: small.messageID, cache: thumbnails)
            guard let wholeFile = self?.finishSmall(picture, key: key, reply: reply, client: client) else {
                switch reply {
                case .small(let thumbnail): return .picture(thumbnail.bytes, key: key)
                case .askAgain: return .askAgain
                case .onlyWholeFile, .unknown: return .nothing
                }
            }
            return await wholeFile.value
        }
        smallReads[key] = task
        return task
    }

    /// Keeps what the small read said, and returns the read of the whole file
    /// when that is the only way to draw the picture.
    private func finishSmall(_ picture: TranscriptSpokenPicture, key: Key, reply: OccipitalMedia.SpokenPictureReply,
                             client: any ManagementClient) -> Task<Loaded, Never>? {
        smallReads[key] = nil
        switch reply {
        case .small(let thumbnail): keep(thumbnail.bytes, for: key)
        case .askAgain: break
        case .unknown: unknown.insert(key)
        case .onlyWholeFile:
            onlyWholeFile.insert(key)
            return loadWholeFile(picture, client: client)
        }
        return nil
    }

    private func loadWholeFile(_ picture: TranscriptSpokenPicture, client: any ManagementClient) -> Task<Loaded, Never> {
        let key = picture.wholeKey
        if let held = bytes(for: key) { return Task { .picture(held, key: key) } }
        let download = download(key, client: client)
        return Task {
            guard let bytes = await download.value else { return .nothing }
            return .picture(bytes, key: key)
        }
    }

    /// The whole file for the full-screen viewer, kept for the row and the next
    /// time the picture is opened. Unlike a row's download it stops when the
    /// viewer closes: the row already has something to draw, so the rest of a
    /// large file would be loaded for nobody.
    func wholeFile(_ picture: TranscriptSpokenPicture, client: any ManagementClient) async -> Data? {
        let key = picture.wholeKey
        if let held = bytes(for: key) { return held }
        if let running = downloads[key] { return await running.value }
        guard let data = try? await DocumentRead.artifact(id: key.artifact, client: client) else { return nil }
        keep(data, for: key)
        return data
    }

    func bytes(for key: Key) -> Data? {
        guard pictures[key] != nil else { return nil }
        touch(key)
        return pictures[key]?.bytes
    }

    /// The download of a picture the cache doesn't hold, shared by every row
    /// that wants it. It runs on when a row scrolls away, so the row finds the
    /// picture when it returns, and stops when the chat closes.
    ///
    /// Await the returned task without holding the cache. A wait that held it
    /// would keep a closed chat's downloads running.
    func download(_ key: Key, client: any ManagementClient) -> Task<Data?, Never> {
        if let running = downloads[key] { return running }
        let task = Task { [weak self] in
            let data = try? await DocumentRead.artifact(id: key.artifact, client: client)
            self?.finish(key, with: data)
            return data
        }
        downloads[key] = task
        return task
    }

    func heldCopy(for key: Key, side: Int) -> UIImage? {
        guard let picture = pictures[key], picture.copySide == side else { return nil }
        touch(key)
        return picture.copy
    }

    func keepCopy(_ copy: UIImage, side: Int, for key: Key) {
        guard pictures[key] != nil else { return }
        pictures[key]?.copy = copy
        pictures[key]?.copySide = side
        touch(key)
        trim()
    }

    /// `bytes` decoded so that its longer side is at most `side` pixels, off the
    /// main thread.
    nonisolated static func scaled(_ bytes: Data, side: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: side,
            ]
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: image)
        }.value
    }

    private func finish(_ key: Key, with data: Data?) {
        downloads[key] = nil
        guard let data else { return }
        keep(data, for: key)
    }

    private func keep(_ data: Data, for key: Key) {
        pictures[key] = Picture(bytes: data)
        touch(key)
        trim()
    }

    private func touch(_ key: Key) {
        uses += 1
        pictures[key]?.lastUse = uses
    }

    private func trim() {
        var total = pictures.values.reduce(0) { $0 + $1.cost }
        for (key, picture) in pictures.sorted(by: { $0.value.lastUse < $1.value.lastUse }) {
            guard total > Self.byteLimit else { return }
            pictures[key] = nil
            total -= picture.cost
        }
    }

    @objc private func clear() { pictures.removeAll() }
}

@MainActor
final class TranscriptSpokenImageView: UIButton {
    let identity: TranscriptImageSource.Identity
    let pictureView = UIImageView()
    private let picture: TranscriptSpokenPicture
    private let client: (any ManagementClient)?
    private let pictures: TranscriptSpokenPictureCache?
    private var load: Task<Void, Never>?
    private var scaling: Task<Void, Never>?
    private var imageSource: TranscriptImageSource?
    /// What `imageSource` was made from: the small version or the whole file.
    private var shownKey: TranscriptSpokenPictureCache.Key?
    /// The longer side the drawn copy was asked for, in pixels.
    private var drawnSide = 0

    init(picture: TranscriptSpokenPicture, identity: TranscriptImageSource.Identity, title: String?,
         client: (any ManagementClient)?, pictures: TranscriptSpokenPictureCache?,
         open: @escaping (TranscriptImageSource, UIView) -> Void) {
        self.picture = picture
        self.identity = identity
        self.client = client
        self.pictures = pictures
        super.init(frame: .zero)
        backgroundColor = .secondarySystemFill
        layer.cornerRadius = TranscriptRowView.previewCornerRadius
        clipsToBounds = true
        pictureView.contentMode = .scaleAspectFit
        pictureView.isUserInteractionEnabled = false
        addSubview(pictureView)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title ?? String(localized: .Chat.messagePicture)
        accessibilityIdentifier = "transcript-message-image"
        isEnabled = false
        addAction(UIAction { [weak self] _ in
            guard let self, let source = sourceForViewer() else { return }
            open(source, self)
        }, for: .primaryActionTriggered)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        pictureView.frame = bounds
        drawPicture()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else {
            load?.cancel()
            load = nil
            return
        }
        guard load == nil, imageSource == nil, let client, let pictures else { return }
        if let held = pictures.held(picture) {
            show(held.bytes, key: held.key)
            return
        }
        load = Task { [weak self, weak pictures, picture] in
            guard var delay = pictures?.firstRetryDelay else { return }
            while let read = pictures?.load(picture, client: client) {
                let loaded = await read.value
                guard !Task.isCancelled else { return }
                switch loaded {
                case .picture(let bytes, let key):
                    self?.show(bytes, key: key)
                    return
                case .nothing: return
                case .askAgain:
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled else { return }
                    delay = min(delay * 2, TranscriptSpokenPictureCache.longestRetryDelay)
                }
            }
        }
    }

    private func show(_ data: Data, key: TranscriptSpokenPictureCache.Key) {
        guard let source = TranscriptImageSource(identity: identity, bytes: data) else { return }
        imageSource = source
        shownKey = key
        drawPicture()
    }

    /// The viewer opens on the whole file when the phone holds it. Otherwise it
    /// opens on the small version this row draws and loads the whole file itself.
    private func sourceForViewer() -> TranscriptImageSource? {
        guard let imageSource, let pictures, let client else { return nil }
        guard shownKey != picture.wholeKey else { return imageSource }
        if let whole = pictures.bytes(for: picture.wholeKey),
           let source = TranscriptImageSource(identity: identity, bytes: whole) { return source }
        return TranscriptImageSource(identity: identity, bytes: imageSource.bytes,
            pixelSize: Self.viewerSize(small: imageSource.pixelSize, whole: picture.pixelSize),
            wholeFile: { [pictures, picture] in await pictures.wholeFile(picture, client: client) })
    }

    /// The whole picture's size from the page, so that the viewer is laid out
    /// for it from the start and nothing moves when its pixels arrive. A size
    /// whose shape isn't the small version's, such as one that ignores a
    /// photo's rotation, would stretch the picture and isn't used.
    static func viewerSize(small: CGSize, whole: CGSize?) -> CGSize {
        guard let whole, whole.width > 0, whole.height > 0 else { return small }
        // The small version's sides are rounded to whole pixels, so its shape
        // can be off by one pixel on either side.
        let scale = max(small.width, small.height) / max(whole.width, whole.height)
        let matches = abs(whole.width * scale - small.width) <= 1 && abs(whole.height * scale - small.height) <= 1
        return matches ? whole : small
    }

    /// Draws a copy no larger than this view shows, and asks for another when
    /// the row's size changes.
    private func drawPicture() {
        guard let imageSource, let key = shownKey, let pictures else { return }
        let original = imageSource.pixelSize
        let shown = TranscriptImageViewerViewController.aspectFitSize(source: original, viewport: bounds.size)
        let wanted = max(shown.width, shown.height) * max(1, traitCollection.displayScale)
        let side = Int(min(wanted.rounded(.up), max(original.width, original.height)))
        guard side > 0, side != drawnSide else { return }
        drawnSide = side
        scaling?.cancel()
        if let copy = pictures.heldCopy(for: key, side: side) {
            install(copy)
            return
        }
        scaling = Task { [weak self, weak pictures] in
            let copy = await TranscriptSpokenPictureCache.scaled(imageSource.bytes, side: side)
            if let copy { pictures?.keepCopy(copy, side: side, for: key) }
            guard !Task.isCancelled, let self else { return }
            install(copy ?? UIImage(data: imageSource.bytes))
        }
    }

    private func install(_ picture: UIImage?) {
        pictureView.image = picture
        isEnabled = true
    }
}
