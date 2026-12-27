import UIKit

/// The thumbnail of a restored attachment, not read yet. It has a link of its
/// own, so it can be read, or saved with another draft, after the draft it
/// came from is deleted.
final class SavedThumbnail: Sendable, Equatable {
    let url: URL

    init(linking source: URL, in root: URL) throws {
        url = try ChatAttachmentFile.draftLink(to: source, in: root, pathExtension: "")
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func read() -> Data? { try? Data(contentsOf: url) }

    static func == (lhs: SavedThumbnail, rhs: SavedThumbnail) -> Bool { lhs === rhs }
}

/// One composer attachment from selection until its sendable bytes are ready.
///
/// The preview is independent of the source bytes, so drawing the tray does not
/// decode a camera-sized image. Source bytes stay local for full-resolution markup.
struct StagedComposerAttachment: Equatable, Identifiable, Sendable {
    enum Preparation: Equatable, Sendable {
        case preparing
        case failed
        case ready(MessageAttachment)
    }

    let id: UUID
    let provisionalFilename: String
    /// Whether this is a picture, drawn as a large thumbnail, rather than a
    /// document drawn as a named chip. A photo pick or paste is a picture from
    /// the start, before any byte has arrived; a prepared file is one when its
    /// type is an image.
    let isPhoto: Bool
    /// A picture already decoded by whatever chose it: the photo grid's own
    /// cell image, or the thumbnail read from a picked file. The composer
    /// draws this directly, so a thumbnail can be on screen in the same frame
    /// the attachment is staged, with no decode in between.
    var displayImage: UIImage?
    var preview: Data?
    /// The small copy retained with a sent-message record. Kept separately so a
    /// provider without a fast preview never makes the tray decode the full pick.
    var transcriptThumbnail: Data?
    var preparation: Preparation

    /// Kept before send-size preparation so markup never starts from a resized copy.
    var sourceImageData: Data?
    /// An edited photo must not later resolve to its unedited library asset.
    var isEdited = false
    /// Brought back from a saved draft. Its thumbnail is read after the chat
    /// is on screen.
    var isRestored = false
    var savedThumbnail: SavedThumbnail?

    var photoData: Data? { sourceImageData ?? preparedAttachment?.data }

    init(
        id: UUID = UUID(),
        provisionalFilename: String = "image.png",
        isPhoto: Bool = true,
        displayImage: UIImage? = nil,
        preview: Data? = nil,
        transcriptThumbnail: Data? = nil,
        preparation: Preparation = .preparing
    ) {
        self.id = id
        self.provisionalFilename = provisionalFilename
        self.isPhoto = isPhoto
        self.displayImage = displayImage
        self.preview = preview
        self.transcriptThumbnail = transcriptThumbnail ?? preview
        self.preparation = preparation
    }

    init(attachment: MessageAttachment, preview: Data? = nil) {
        id = attachment.id
        provisionalFilename = attachment.filename
        isPhoto = attachment.isChatPhoto
        displayImage = nil
        self.preview = preview
        transcriptThumbnail = preview
        preparation = .ready(attachment)
    }

    /// An attachment that an earlier run of the app saved with its draft.
    init(restoring attachment: MessageAttachment, id: UUID, thumbnail: SavedThumbnail?) {
        self.init(id: id, provisionalFilename: attachment.filename, isPhoto: attachment.isChatPhoto,
                  preparation: .ready(attachment))
        isRestored = true
        savedThumbnail = thumbnail
    }

    var hasThumbnail: Bool { transcriptThumbnail != nil || savedThumbnail != nil }

    /// The small picture for the tray and the sent message, read or made off
    /// the main thread. Nil for a file that has none.
    func thumbnailData() async -> Data? {
        if let known = transcriptThumbnail ?? preview { return known }
        guard let attachment = preparedAttachment else { return nil }
        let saved = savedThumbnail
        return await Task.detached(priority: .utility) {
            if let data = saved?.read() { return data }
            guard attachment.isChatPhoto else { return nil }
            return AttachmentPreparer.thumbnail(for: attachment.data, mime: attachment.mime)
        }.value
    }

    var preparedAttachment: MessageAttachment? {
        guard case let .ready(attachment) = preparation else { return nil }
        return attachment
    }

    var libraryVideo: ChatLibraryVideo? { preparedAttachment?.libraryVideo }
    var isMediaTile: Bool { isPhoto || libraryVideo != nil }

    var filename: String {
        preparedAttachment?.filename ?? provisionalFilename
    }

    var isPreparing: Bool {
        if case .preparing = preparation { return true }
        return false
    }
}

@MainActor
final class AttachmentTrayChip: UIView {
    /// The document chip's fixed height: the thumbnail plus the vertical padding.
    ///
    /// Width grows with the filename — a name truncated to fit a row names no
    /// file — but the height is the same for every file, which is what lets the
    /// tray promise its height before it is on screen.
    static let height: CGFloat = 40
    static let thumbnailSize: CGFloat = 28

    let attachment: StagedComposerAttachment
    let removeButton: UIButton
    /// Whether the chip has a selected-image preview, determining whether it
    /// renders a thumbnail or document glyph. Exposed so tests can verify that
    /// the rendered state matches this value.
    let showsImageThumbnail: Bool
    /// Whether the chip is drawn as a large photo thumbnail rather than as a
    /// named document chip.
    var isPhotoTile: Bool { attachment.isMediaTile }
    /// The picture the chip draws, for tests that check which image reached
    /// the screen.
    var displayedImage: UIImage? { thumbnailView.image.flatMap { showsImageThumbnail ? $0 : nil } }
    /// The attachment's name. A document chip shows it; a photo thumbnail
    /// carries it only in its accessibility label, as the reference does.
    var filename: String { attachment.filename }
    /// The prepared byte count; empty until the bytes exist. A document chip
    /// shows it under the name, and both kinds report it to VoiceOver.
    var detail: String {
        if attachment.preparation == .failed { return String(localized: .Chat.attachmentFailed) }
        return attachment.preparedAttachment.map {
            AgentTranscriptDecoder.byteLabel(Int64($0.byteCount))
        } ?? ""
    }
    /// Reports the removal once the button fires.
    ///
    /// Set by the tray per chip. The button's target is the CHIP rather than the
    /// tray: a control hands ITSELF to its action, so an action aimed at the tray
    /// would receive the button and read the chip's fields from the wrong object.
    var onRemove: (() -> Void)?
    var onOpenPhoto: (() -> Void)?
    var photoSourceView: UIView { thumbnailView }

    private let thumbnailView = UIImageView()

    init(attachment: StagedComposerAttachment, removalEnabled: Bool = true) {
        self.attachment = attachment
        // The grid's or the file's already-decoded picture wins: it is what
        // makes a thumbnail appear in the frame the photo is staged. Decoding
        // stored bytes is the fallback for attachments that arrived without one.
        // A restored photo waits for its thumbnail instead: decoding the whole
        // photo here would hold up the opening of its chat.
        let decoded = attachment.displayImage
            ?? attachment.preview.flatMap(UIImage.init(data:))
            ?? (attachment.isPhoto && !attachment.isRestored
                ? attachment.preparedAttachment.flatMap { UIImage(data: $0.data) } : nil)
        showsImageThumbnail = decoded != nil
        removeButton = attachment.isMediaTile ? PhotoRemoveBadge() : UIButton(type: .system)
        super.init(frame: .zero)

        accessibilityIdentifier = "message-composer-attachment-\(attachment.id.uuidString)"
        translatesAutoresizingMaskIntoConstraints = false
        // Named for a reader who navigates by voice rather than by sight, where
        // an unlabelled glyph is unreachable.
        removeButton.accessibilityLabel = String(localized: .Chat.writingRemove(name: attachment.filename))
        removeButton.isEnabled = removalEnabled
        removeButton.addTarget(self, action: #selector(removeTapped), for: .touchUpInside)
        if attachment.isMediaTile {
            buildPhotoTile(image: decoded)
        } else {
            buildDocumentChip(image: decoded)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// A large rounded-square picture with a round remove badge on its
    /// top-trailing corner. The picture fills the square and is cropped, as a
    /// photo library's own grid is; no name or size is drawn over it.
    private func buildPhotoTile(image: UIImage?) {
        let side = ComposerMetrics.photoThumbnailSide
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.contentMode = .scaleAspectFill
        thumbnailView.clipsToBounds = true
        thumbnailView.layer.cornerRadius = ComposerMetrics.photoThumbnailCornerRadius
        thumbnailView.layer.cornerCurve = .continuous
        // A tile whose picture has not arrived still shows where it will be,
        // so the row never appears empty while a slow photo loads.
        thumbnailView.backgroundColor = .secondarySystemFill
        thumbnailView.image = image
        if let video = attachment.libraryVideo {
            AttachmentMediaOverlays.addDuration(video.durationLabel, to: thumbnailView)
        }
        addSubview(thumbnailView)

        removeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(removeButton)

        isAccessibilityElement = false
        thumbnailView.isAccessibilityElement = true
        thumbnailView.accessibilityLabel = attachment.libraryVideo == nil
            ? String(localized: .Chat.attachmentPhoto(name: attachment.filename))
            : String(localized: .Chat.attachmentVideo(name: attachment.filename))
        thumbnailView.accessibilityValue = attachment.isPreparing ? String(localized: .Chat.attachmentPreparing) : detail
        thumbnailView.accessibilityTraits = .button
        thumbnailView.isUserInteractionEnabled = true
        thumbnailView.addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(openPhoto)))
        accessibilityValue = thumbnailView.accessibilityValue

        let hit = ComposerMetrics.photoRemoveHitSide
        // The badge's centre, measured from the tile's top-trailing corner.
        let badgeCentre = ComposerMetrics.photoRemoveBadgeInset
            + ComposerMetrics.photoRemoveBadgeDiameter / 2
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: side),
            heightAnchor.constraint(equalToConstant: side),
            thumbnailView.topAnchor.constraint(equalTo: topAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: trailingAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: bottomAnchor),
            removeButton.widthAnchor.constraint(equalToConstant: hit),
            removeButton.heightAnchor.constraint(equalToConstant: hit),
            removeButton.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -badgeCentre),
            removeButton.centerYAnchor.constraint(equalTo: topAnchor, constant: badgeCentre),
        ])
    }

    /// A pill with a small thumbnail or document glyph, the filename, its size
    /// once prepared, and a remove control.
    private func buildDocumentChip(image: UIImage?) {
        let stack = UIStackView()
        let thumbnailSlot = UIView()
        let nameLabel = UILabel()
        let sizeLabel = UILabel()
        layer.cornerRadius = 10
        layer.backgroundColor = UIColor.gray.withAlphaComponent(0.12).cgColor

        if let image {
            thumbnailView.image = image
            thumbnailView.contentMode = .scaleAspectFill
            thumbnailView.clipsToBounds = true
            thumbnailView.layer.cornerRadius = 4
        } else {
            // A file whose bytes will not render as an image. Shown as a document
            // rather than hidden: it is still going to be sent, and an attachment
            // with no chip is one the reader cannot remove.
            thumbnailView.image = UIImage(systemName: "doc")
            thumbnailView.contentMode = .center
            thumbnailView.tintColor = .secondaryLabel
        }
        // The image sits in a plain sizing view, because an image view's own
        // size is the one thing a stack will renegotiate behind its back: the
        // slot holds 28x28 and the image fills it.
        thumbnailSlot.translatesAutoresizingMaskIntoConstraints = false
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        thumbnailSlot.addSubview(thumbnailView)

        nameLabel.text = attachment.filename
        nameLabel.font = .systemFont(ofSize: 11)
        nameLabel.textColor = .label
        nameLabel.numberOfLines = 1
        nameLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        // Preparation is not shown: it takes a second or two, the thumbnail
        // already says which picture was chosen, and Send waits for it anyway.
        // The size appears once the bytes exist, in a line whose height is held
        // from the start so the filename does not shift when it fills in.
        sizeLabel.text = detail
        sizeLabel.font = .systemFont(ofSize: 11)
        sizeLabel.textColor = .secondaryLabel
        sizeLabel.numberOfLines = 1
        sizeLabel.heightAnchor.constraint(
            equalToConstant: ceil(sizeLabel.font.lineHeight)).isActive = true

        let labels = UIStackView(arrangedSubviews: [nameLabel, sizeLabel])
        labels.axis = .vertical
        labels.spacing = 1

        removeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        removeButton.tintColor = .secondaryLabel

        accessibilityValue = attachment.isPreparing ? String(localized: .Chat.attachmentPreparing) : detail
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.addArrangedSubview(thumbnailSlot)
        stack.addArrangedSubview(labels)
        stack.addArrangedSubview(removeButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            // Padding lives in these insets rather than in the stack's own
            // margins: a margin-relative arrangement collapses its content's
            // height once the chip's height is fixed from outside.
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            thumbnailSlot.widthAnchor.constraint(equalToConstant: Self.thumbnailSize),
            thumbnailSlot.heightAnchor.constraint(equalToConstant: Self.thumbnailSize),
            thumbnailView.topAnchor.constraint(equalTo: thumbnailSlot.topAnchor),
            thumbnailView.leadingAnchor.constraint(equalTo: thumbnailSlot.leadingAnchor),
            thumbnailView.trailingAnchor.constraint(equalTo: thumbnailSlot.trailingAnchor),
            thumbnailView.bottomAnchor.constraint(equalTo: thumbnailSlot.bottomAnchor),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
    }

    @objc private func removeTapped() {
        onRemove?()
    }

    @objc func openPhoto() {
        guard attachment.isMediaTile else { return }
        onOpenPhoto?()
    }
}

/// The round × on a photo thumbnail's corner.
///
/// Drawn at the badge's diameter in the middle of a larger, invisible touch
/// area, so the small mark is still easy to hit.
@MainActor
final class PhotoRemoveBadge: UIButton {
    private let disc = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let diameter = ComposerMetrics.photoRemoveBadgeDiameter
        disc.isUserInteractionEnabled = false
        disc.translatesAutoresizingMaskIntoConstraints = false
        // Dark and translucent so the mark reads on a light photo and a dark one.
        disc.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        disc.layer.cornerRadius = diameter / 2
        disc.layer.borderWidth = 0.5
        disc.layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        let mark = UIImageView(image: UIImage(
            systemName: "xmark",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold)))
        mark.tintColor = .white
        mark.translatesAutoresizingMaskIntoConstraints = false
        disc.addSubview(mark)
        addSubview(disc)
        NSLayoutConstraint.activate([
            disc.widthAnchor.constraint(equalToConstant: diameter),
            disc.heightAnchor.constraint(equalToConstant: diameter),
            disc.centerXAnchor.constraint(equalTo: centerXAnchor),
            disc.centerYAnchor.constraint(equalTo: centerYAnchor),
            mark.centerXAnchor.constraint(equalTo: disc.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var isEnabled: Bool {
        didSet { disc.alpha = isEnabled ? 1 : 0.4 }
    }
}

/// The files waiting to be sent with a message.
///
/// Shown above the composer so an attachment is visible before it travels: the
/// common mistake is picking the wrong screenshot, and a file with no visible
/// representation cannot be checked or taken back.
///
/// The tray scrolls sideways rather than wrapping, so its height is the chip
/// height however many files are staged: a document chip's, or a photo
/// thumbnail's once any photo is staged. That fixed arithmetic lets the composer
/// reserve the row before UIKit performs a layout pass.
@MainActor
final class AttachmentTrayView: UIView {
    private let scroller = UIScrollView()
    private let stack = UIStackView()
    private(set) var chips: [AttachmentTrayChip] = []
    /// Removes one attachment, identified by value rather than by position.
    ///
    /// By value because a position captured when the row was drawn can be stale
    /// when the tap arrives: removing one file shifts every later index, so a
    /// second tap already in flight would remove the wrong file — or, past the
    /// new end, trap on an out-of-range index.
    var onRemove: ((StagedComposerAttachment) -> Void)?
    var onOpenPhoto: ((StagedComposerAttachment) -> Void)?

    func photoSourceView(id: UUID) -> UIView? {
        chips.first { $0.attachment.id == id }?.photoSourceView
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroller.showsHorizontalScrollIndicator = false
        scroller.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroller)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroller.addSubview(stack)

        NSLayoutConstraint.activate([
            scroller.topAnchor.constraint(equalTo: topAnchor),
            scroller.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroller.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroller.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor),
            // One scroll axis: the chips are as tall as the tray, and only their
            // row overflows.
            stack.heightAnchor.constraint(equalTo: scroller.frameLayoutGuide.heightAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Builds one chip per staged file, in staging order.
    func configure(
        attachments: [StagedComposerAttachment],
        removalEnabled: Bool = true
    ) {
        for chip in chips {
            stack.removeArrangedSubview(chip)
            chip.removeFromSuperview()
        }
        row = ComposerAttachmentRow(attachments)
        stack.spacing = row == .photos ? ComposerMetrics.photoThumbnailSpacing : 8
        chips = attachments.map {
            AttachmentTrayChip(attachment: $0, removalEnabled: removalEnabled)
        }
        for chip in chips {
            // The attachment travels into the closure as a VALUE, so the report
            // cannot depend on the chip still existing when the tap lands.
            chip.onRemove = { [weak self, attachment = chip.attachment] in
                self?.onRemove?(attachment)
            }
            chip.onOpenPhoto = { [weak self, attachment = chip.attachment] in
                self?.onOpenPhoto?(attachment)
            }
            stack.addArrangedSubview(chip)
        }
    }

    /// The height the tray needs at the offered width.
    ///
    /// Width-independent: the chips scroll sideways rather than wrapping, so the
    /// tray is as tall for one file as for five, and as tall at a narrow width
    /// as at a wide one. Empty when nothing is staged, where a tray that still
    /// occupied a row would be chrome around nothing.
    func height(for width: CGFloat) -> CGFloat {
        ComposerMetrics.attachmentTrayHeight(for: row)
    }

    /// The kind of row the staged items make, from the last `configure`.
    private(set) var row = ComposerAttachmentRow.none
}
