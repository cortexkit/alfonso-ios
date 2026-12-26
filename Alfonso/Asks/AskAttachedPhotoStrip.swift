import SubcChatAskSupport
import UIKit

/// Photos attached to one answer or one turn. Visible thumbnails and the
/// reader reuse the files fetched for this ask.
final class AskAttachedPhotoStrip: UIView, UIScrollViewDelegate {
    private static let side: CGFloat = 96
    private static let gap: CGFloat = 8
    private let model: AskListViewModel
    private let requestID: String
    private let files: [OpenAskAttachment]
    private let scroll = UIScrollView()
    private var buttons: [AskPageButton] = []
    private var images: [UIImageView] = []
    private var decodedPreviews: [AskAttachmentRef: Data] = [:]
    private var decoding: [AskAttachmentRef: (Data, Task<Void, Never>)] = [:]
    private var fetches: [AskAttachmentRef: Task<Void, Never>] = [:]
    private var attempted: Set<AskAttachmentRef> = []

    init(model: AskListViewModel, requestID: String, attachments: [AskAttachment],
         open: @escaping (OpenAskAttachment, UIView) -> Void) {
        self.model = model
        self.requestID = requestID
        files = AskPhotos.imageFiles(in: attachments)
        super.init(frame: .zero)
        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        addSubview(scroll)
        buttons = files.map { file in
            let image = AskPageUI.symbol("photo", font: .preferredFont(forTextStyle: .body), color: AskPageUI.Palette.inkSoft)
            image.clipsToBounds = true
            image.layer.cornerRadius = 12
            image.backgroundColor = AskPageUI.Palette.hairline
            images.append(image)
            let button = AskPageButton(file.title, content: image) { [weak image] in
                if let source = image?.superview { open(file, source) }
            }
            scroll.addSubview(button)
            return button
        }
        scroll.accessibilityElements = buttons
        updatePreviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: files.isEmpty ? 0 : Self.side)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.setFrameKeepingBounce(bounds)
        for (i, button) in buttons.enumerated() {
            button.frame = CGRect(x: CGFloat(i) * (Self.side + Self.gap), y: 0, width: Self.side, height: Self.side)
        }
        scroll.contentSize = CGSize(width: max(0, CGFloat(buttons.count) * (Self.side + Self.gap) - Self.gap), height: Self.side)
        fetchVisiblePhotos()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { fetchVisiblePhotos() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            // A reconfiguration can move a live strip between two cards.
            // Wait until the move finishes before treating it as closed.
            Task { @MainActor [self] in
                guard window == nil else { return }
                fetches.values.forEach { $0.cancel() }
                decoding.values.forEach { $0.1.cancel() }
                attempted.subtract(fetches.keys)
                fetches.removeAll()
                decoding.removeAll()
            }
        } else { fetchVisiblePhotos() }
    }

    func updatePreviews() {
        let current = model.attachmentPhotoPreviews[requestID] ?? [:]
        for (file, image) in zip(files, images) where current[file.ref] == nil && decodedPreviews[file.ref] != nil {
            decodedPreviews[file.ref] = nil
            image.image = UIImage(systemName: "photo", withConfiguration: UIImage.SymbolConfiguration(font: .preferredFont(forTextStyle: .body)))
            image.contentMode = .center
        }
        fetchVisiblePhotos()
    }

    private func decode(_ bytes: Data, for ref: AskAttachmentRef, in image: UIImageView) {
        guard decodedPreviews[ref] != bytes, decoding[ref]?.0 != bytes else { return }
        decoding[ref]?.1.cancel()
        let task = Task { [weak self, weak image] in
            let raster = await Task.detached(priority: .utility) {
                UIImage(data: bytes)?.preparingForDisplay()
            }.value
            guard !Task.isCancelled, let self else { return }
            self.decoding[ref] = nil
            guard self.model.attachmentPhotoPreviews[self.requestID]?[ref] == bytes else { return }
            self.decodedPreviews[ref] = bytes
            if let raster {
                image?.image = raster
                image?.contentMode = .scaleAspectFill
            }
        }
        decoding[ref] = (bytes, task)
    }

    func fetchVisiblePhotos() {
        guard let window, window.bounds.intersects(convert(bounds, to: window)) else {
            cancelInvisibleDecodes(keeping: [])
            return
        }
        var ancestor = superview
        while let view = ancestor {
            if let enclosing = view as? UIScrollView,
               !enclosing.bounds.inset(by: enclosing.adjustedContentInset).intersects(convert(bounds, to: enclosing)) {
                cancelInvisibleDecodes(keeping: [])
                return
            }
            ancestor = view.superview
        }
        let visible = buttons.indices.filter { scroll.bounds.intersects(buttons[$0].frame) }
        cancelInvisibleDecodes(keeping: Set(visible.map { files[$0].ref }))
        let previews = model.attachmentPhotoPreviews[requestID] ?? [:]
        for index in visible {
            let file = files[index]
            if let data = previews[file.ref] {
                decode(data, for: file.ref, in: images[index])
                continue
            }
            guard attempted.insert(file.ref).inserted else { continue }
            fetches[file.ref] = Task { [weak self, model, requestID] in
                await model.fetchAttachment(requestID: requestID, ref: file.ref)
                self?.fetches[file.ref] = nil
            }
        }
    }

    private func cancelInvisibleDecodes(keeping refs: Set<AskAttachmentRef>) {
        for ref in decoding.keys.filter({ !refs.contains($0) }) { decoding.removeValue(forKey: ref)?.1.cancel() }
    }
}
