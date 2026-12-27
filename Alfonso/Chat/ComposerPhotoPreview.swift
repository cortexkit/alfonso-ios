import UIKit
import ImageIO
import PaperKit
import PencilKit
import UniformTypeIdentifiers

/// A local draft photo, separate from the transcript's sent-photo viewer.
@MainActor
final class ComposerPhotoPreviewViewController: UIViewController, UIScrollViewDelegate, TranscriptImageTransitionParticipant {
    private(set) var attachment: StagedComposerAttachment
    var onRemove: (() -> Void)?
    var onEditedImage: ((Data) -> Void)?
    var sourceView: () -> UIView? = { nil }

    let closeButton = UIButton(configuration: .glass())
    let markupButton = UIButton(configuration: .glass())
    let removeButton = UIButton(configuration: .glass())
    let scrollView = UIScrollView()
    let card = UIView()
    let cardMask = UIView()
    let dimmingView = UIView()
    let cardShadow = UIView()
    var openingAnimations: [UIViewPropertyAnimator] = []
    private var dragDismissal: TranscriptImageDragDismissal?
    private var viewportSize = CGSize.zero
    private var fittedImageSize = CGSize.zero
    private let imageView = UIImageView()
    private let topShade = PhotoControlShade(top: true)
    private let bottomShade = PhotoControlShade(top: false)
    private let actions = UIStackView()

    init(attachment: StagedComposerAttachment) {
        self.attachment = attachment
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .custom
        modalPresentationCapturesStatusBarAppearance = true
        transitioningDelegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        dimmingView.backgroundColor = .black
        dimmingView.isUserInteractionEnabled = false
        view.addSubview(dimmingView)
        cardShadow.isUserInteractionEnabled = false
        cardShadow.layer.shadowColor = UIColor.black.cgColor
        cardShadow.layer.shadowRadius = 20
        cardShadow.layer.shadowOpacity = 0.35
        cardShadow.layer.shadowOffset = CGSize(width: 0, height: 8)
        view.addSubview(cardShadow)
        view.addSubview(card)
        cardMask.backgroundColor = .black
        card.mask = cardMask
        dragDismissal = TranscriptImageDragDismissal(viewer: self)
        let view = card
        view.backgroundColor = .black
        scrollView.delegate = self
        scrollView.maximumZoomScale = 6
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.setFrameKeepingBounce(view.bounds)
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scrollView)
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = attachment.filename
        scrollView.addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        for shade in [topShade, bottomShade] {
            shade.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(shade)
        }
        configure(closeButton, symbol: "xmark", label: String(localized: .Chat.photoClose), diameter: 44)
        configure(markupButton, symbol: "pencil.tip.crop.circle", label: String(localized: .Chat.photoMarkup), diameter: 56)
        configure(removeButton, symbol: "trash", label: String(localized: .Chat.photoTakeOut), diameter: 56)
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        markupButton.addTarget(self, action: #selector(openMarkup), for: .touchUpInside)
        removeButton.addTarget(self, action: #selector(remove), for: .touchUpInside)
        view.addSubview(closeButton)
        actions.addArrangedSubview(labelled(markupButton, String(localized: .Chat.photoMarkup)))
        actions.addArrangedSubview(labelled(removeButton, String(localized: .Chat.photoTakeOut)))
        actions.spacing = 36
        actions.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(actions)
        NSLayoutConstraint.activate([
            topShade.topAnchor.constraint(equalTo: view.topAnchor),
            topShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topShade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topShade.bottomAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 50),
            bottomShade.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomShade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomShade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomShade.topAnchor.constraint(equalTo: actions.topAnchor, constant: -50),
            closeButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            actions.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            actions.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
        ])
        update(attachment)
    }

    func update(_ attachment: StagedComposerAttachment) {
        self.attachment = attachment
        guard isViewLoaded else { return }
        imageView.image = attachment.photoData.flatMap(UIImage.init(data:))
            ?? attachment.displayImage ?? attachment.preview.flatMap(UIImage.init(data:))
        scrollView.zoomScale = 1
        fittedImageSize = .zero
        markupButton.isEnabled = attachment.photoData != nil && !attachment.isPreparing
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if viewportSize != view.bounds.size {
            viewportSize = view.bounds.size
            dimmingView.frame = view.bounds
            card.bounds = view.bounds
            card.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            cardMask.frame = card.bounds
            syncShadow()
        }
        card.layoutIfNeeded()
        let fitted = TranscriptImageViewerViewController.aspectFitSize(
            source: imageView.image?.size ?? .zero, viewport: scrollView.bounds.size)
        guard fitted != fittedImageSize else { return }
        fittedImageSize = fitted
        scrollView.zoomScale = 1
        imageView.frame = CGRect(origin: .zero, size: fitted)
        scrollView.contentSize = fitted
        scrollViewDidZoom(scrollView)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let horizontal = max(0, (scrollView.bounds.width - imageView.frame.width) / 2)
        let vertical = max(0, (scrollView.bounds.height - imageView.frame.height) / 2)
        scrollView.contentInset = UIEdgeInsets(
            top: vertical, left: horizontal, bottom: vertical, right: horizontal)
        let pinchState = scrollView.pinchGestureRecognizer?.state
        updateGestureOwnership(pinchIsActive: pinchState == .began || pinchState == .changed)
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        updateGestureOwnership(pinchIsActive: true)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        updateGestureOwnership()
    }

    private func updateGestureOwnership(pinchIsActive: Bool = false) {
        scrollView.panGestureRecognizer.isEnabled = scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 || pinchIsActive
    }

    func imageFrame(in view: UIView) -> CGRect { imageView.convert(imageView.bounds, to: view) }
    func zoomSourceView() -> UIView? { sourceView() }

    func setChromeAlpha(_ alpha: CGFloat) {
        for control in [closeButton, actions, topShade, bottomShade] { control.alpha = alpha }
    }

    func dismissViewer() {
        interruptOpening()
        dismiss(animated: true)
    }

    // The tray remains live underneath the preview; no transcript row needs revealing.
    func reportDismissal() {}

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1 {
            scrollView.setZoomScale(1, animated: true)
        } else {
            let point = recognizer.location(in: imageView)
            let size = CGSize(width: scrollView.bounds.width / 2.5, height: scrollView.bounds.height / 2.5)
            scrollView.zoom(to: CGRect(
                x: point.x - size.width / 2, y: point.y - size.height / 2,
                width: size.width, height: size.height), animated: true)
        }
    }

    @objc private func close() { dismissViewer() }

    @objc private func remove() {
        onRemove?()
        dismissViewer()
    }

    @objc private func openMarkup() {
        interruptOpening()
        restoreCard()
        guard let data = attachment.photoData,
              let editor = ComposerPhotoMarkupViewController(data: data, fitting: view.bounds.size)
        else { return }
        editor.onDone = { [weak self] data in self?.onEditedImage?(data) }
        present(editor, animated: true)
    }

    private func configure(_ button: UIButton, symbol: String, label: String, diameter: CGFloat) {
        var configuration = UIButton.Configuration.glass()
        configuration.image = UIImage(systemName: symbol, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 21, weight: .medium))
        configuration.baseForegroundColor = .white
        configuration.background.cornerRadius = diameter / 2
        configuration.contentInsets = .zero
        button.configuration = configuration
        button.accessibilityLabel = label
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: diameter),
            button.heightAnchor.constraint(equalToConstant: diameter),
        ])
    }

    private func labelled(_ button: UIButton, _ title: String) -> UIView {
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        let column = UIStackView(arrangedSubviews: [button, label])
        column.axis = .vertical
        column.alignment = .center
        column.spacing = 8
        return column
    }
}

extension ComposerPhotoPreviewViewController: UIViewControllerTransitioningDelegate {
    func animationController(forPresented presented: UIViewController, presenting: UIViewController,
                             source: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        TranscriptImageTransition(viewer: self, presenting: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
        TranscriptImageTransition(viewer: self, presenting: false)
    }
}

@MainActor
private final class PhotoControlShade: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    init(top: Bool) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        let gradient = layer as! CAGradientLayer
        let colors = [UIColor.black.withAlphaComponent(0.7).cgColor, UIColor.clear.cgColor]
        gradient.colors = top ? colors : Array(colors.reversed())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }
}

/// PaperKit supplies the canvas and shape editor. The app adds Undo and chooses
/// whether to discard or flatten the working markup into the draft.
@MainActor
final class ComposerPhotoMarkupViewController: UIViewController, UIPopoverPresentationControllerDelegate {
    let canvas: PaperMarkupViewController
    let cancelButton = UIButton(configuration: .glass())
    let doneButton = UIButton(configuration: .glass())
    private let undoButton = UIButton(configuration: .glass())
    private let toolPicker = PKToolPicker()
    private let insertButton = UIButton(type: .system)
    private lazy var insertItem = UIBarButtonItem(customView: insertButton)
    private let image: CGImage
    /// The photo in its own pixels, which is the size of the saved image.
    private let imageBounds: CGRect
    /// The canvas, in screen points. PaperKit adds shapes, text and stickers
    /// at a fixed size in the canvas's units, so a canvas measured in a large
    /// photo's pixels would make each one a speck on screen. The markup is
    /// scaled up to `imageBounds` when it's saved.
    private let markupBounds: CGRect
    private let requiresMarkup: Bool
    private var hasFittedImage = false
    private var isFinishing = false
    let saveNotice = UIStackView()
    var onDone: ((Data) -> Void)?
    var onDismiss: (() -> Void)?
    var areSystemToolsVisible: Bool { toolPicker.isVisible }
    /// The area the tool palette covers in this screen, or null while it's hidden.
    var toolPaletteFrame: CGRect { toolPicker.frameObscured(in: view) }
    override var canBecomeFirstResponder: Bool { true }

    /// - Parameter box: the size the canvas is shown in, normally the screen's.
    convenience init?(data: Data, fitting box: CGSize = CGSize(width: 390, height: 640)) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height),
              ] as CFDictionary)
        else { return nil }
        self.init(image: image, fitting: box, requiresMarkup: false)
    }

    /// Paper stays white in either appearance, and exports at the screen's
    /// pixel size while PaperKit works in the screen's points.
    convenience init?(blankPage size: CGSize, scale: CGFloat) {
        guard size.width > 0, size.height > 0, scale > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let paper = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        guard let image = paper.cgImage else { return nil }
        self.init(image: image, fitting: size, requiresMarkup: true)
    }

    private init(image: CGImage, fitting box: CGSize, requiresMarkup: Bool) {
        self.image = image
        self.requiresMarkup = requiresMarkup
        imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        markupBounds = Self.markupBounds(forPixels: imageBounds.size, fitting: box)
        // The iOS 26 bitmap exporter drops loupes. Do not offer an edit that
        // disappears when the photo is saved and sent.
        var features = FeatureSet.version1
        features.remove(.loupes)
        canvas = PaperMarkupViewController(
            markup: PaperMarkup(bounds: markupBounds), supportedFeatureSet: features)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        isModalInPresentation = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        addChild(canvas)
        canvas.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(canvas.view)
        canvas.didMove(toParent: self)
        let photo = UIImageView(image: UIImage(cgImage: image))
        photo.frame = markupBounds
        canvas.contentView = photo
        canvas.isEditable = true
        canvas.zoomRange = 0.01...8
        canvas.directTouchMode = .drawing
        canvas.toolPickerSelectedToolItemDidChange(toolPicker)
        toolPicker.addObserver(canvas)
        toolPicker.accessoryItem = insertItem
        insertItem.accessibilityLabel = String(localized: .Chat.markupShapes)
        insertButton.setImage(UIImage(systemName: "plus"), for: .normal)
        insertButton.accessibilityLabel = String(localized: .Chat.markupShapes)
        insertButton.addTarget(self, action: #selector(showShapes), for: .touchUpInside)
        insertButton.frame.size = CGSize(width: 44, height: 44)

        setButton(cancelButton, symbol: "chevron.left", label: String(localized: .Chat.markupCancel))
        setButton(undoButton, symbol: "arrow.uturn.backward", label: String(localized: .Chat.noteUndo))
        setButton(doneButton, symbol: "checkmark", label: String(localized: .Chat.markupDone))
        // Done is drawn in ink like its neighbours and stands out by a heavier
        // stroke, not by a coloured fill.
        doneButton.configuration?.image = UIImage(
            systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))
        doneButton.tintColor = AgentPagePalette.UIColors.ink
        cancelButton.addTarget(self, action: #selector(cancel), for: .touchUpInside)
        undoButton.addTarget(self, action: #selector(undo), for: .touchUpInside)
        doneButton.addTarget(self, action: #selector(done), for: .touchUpInside)
        let bar = UIStackView(arrangedSubviews: [cancelButton, UIView(), undoButton, doneButton])
        bar.spacing = 12
        configureSaveNotice()
        let header = UIStackView(arrangedSubviews: [bar, saveNotice])
        header.axis = .vertical
        header.spacing = 12
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            canvas.view.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            canvas.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvas.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            canvas.view.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !hasFittedImage, canvas.view.bounds.width > 0 {
            canvas.setContentVisibleFrame(markupBounds, animated: false)
            hasFittedImage = true
        }
    }

    private func configureSaveNotice() {
        saveNotice.axis = .vertical
        saveNotice.spacing = 6
        saveNotice.isLayoutMarginsRelativeArrangement = true
        saveNotice.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
        saveNotice.backgroundColor = AgentPagePalette.UIColors.card
        saveNotice.layer.cornerRadius = 18
        saveNotice.isHidden = true
        for (text, style) in [(String(localized: .Chat.markupNotSaved), UIFont.TextStyle.headline),
                              (String(localized: .Chat.markupPhotoSame), .subheadline)] {
            let label = UILabel()
            label.text = text
            label.font = .preferredFont(forTextStyle: style)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = AgentPagePalette.UIColors.ink
            label.numberOfLines = 0
            saveNotice.addArrangedSubview(label)
        }
        saveNotice.isAccessibilityElement = true
        saveNotice.accessibilityLabel = String(localized: .Chat.markupNotSavedSaid)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
        pencilKitResponderState.activeToolPicker = toolPicker
        pencilKitResponderState.toolPickerVisibility = .visible
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pencilKitResponderState.toolPickerVisibility = .hidden
    }

    func adaptivePresentationStyle(for controller: UIPresentationController,
                                   traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        // The insertion menu must leave the photo visible even in compact width.
        .none
    }

    @objc func showShapes() {
        let shapes = MarkupEditViewController(supportedFeatureSet: canvas.supportedFeatureSet)
        shapes.delegate = canvas
        shapes.modalPresentationStyle = .popover
        if let popover = shapes.popoverPresentationController {
            popover.delegate = self
            popover.sourceView = view
            popover.sourceRect = insertionMenuAnchor()
            popover.permittedArrowDirections = .down
        }
        present(shapes, animated: true)
    }

    /// Where the insertion menu points. The tool palette draws in PencilKit's own
    /// window, above this screen's, so a menu pointing at the plus button would
    /// reach under the palette and hide its last rows. It points at the
    /// palette's top edge instead, at the plus button's horizontal position.
    private func insertionMenuAnchor() -> CGRect {
        let button = insertButton.convert(insertButton.bounds, to: view)
        let palette = toolPaletteFrame
        guard !palette.isNull, !palette.isEmpty else { return button }
        let x = button.isEmpty ? palette.maxX - 32 : button.midX
        return CGRect(x: x - 1, y: palette.minY, width: 2, height: 1)
    }

    @objc private func undo() { canvas.undoManager?.undo() }

    @objc private func cancel() {
        guard !isFinishing else { return }
        dismiss(animated: true, completion: onDismiss)
    }

    @objc private func done() {
        guard !isFinishing else { return }
        // An empty drawing is a discarded sheet, not a white photo attachment.
        if requiresMarkup, canvas.markup?.contentsRenderFrame.isEmpty ?? true {
            cancel()
            return
        }
        isFinishing = true
        saveNotice.isHidden = true
        doneButton.isEnabled = false
        canvas.isEditable = false
        cancelButton.isEnabled = false
        Task { @MainActor in
            finishSaving(await flattenedImageData())
        }
    }

    /// A failed export keeps the working canvas open and editable. The notice
    /// occupies its own space above the photo rather than covering any markup.
    func finishSaving(_ data: Data?) {
        if let data {
            onDone?(data)
            dismiss(animated: true, completion: onDismiss)
        } else {
            isFinishing = false
            doneButton.isEnabled = true
            canvas.isEditable = true
            cancelButton.isEnabled = true
            saveNotice.isHidden = false
            UIAccessibility.post(notification: .announcement, argument: saveNotice.accessibilityLabel)
        }
    }

    func flattenedImageData() async -> Data? {
        return await Task<Data?, Never>.detached(priority: .userInitiated) {
            [image, imageBounds, markupBounds, markup = canvas.markup] in
            // The photo is drawn at its own pixels, and the markup is scaled up
            // from the canvas's points to match. A screen snapshot would bake
            // the zoom level and device scale into the attachment.
            guard let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.draw(image, in: imageBounds)
            // PaperKit draws in the same top-left coordinate system as UIKit.
            context.translateBy(x: 0, y: imageBounds.height)
            context.scaleBy(x: 1, y: -1)
            context.scaleBy(x: imageBounds.width / markupBounds.width,
                            y: imageBounds.height / markupBounds.height)
            if let markup {
                await markup.draw(in: context, frame: markupBounds)
            }
            guard let rendered = context.makeImage() else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data, UTType.png.identifier as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, rendered, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return data as Data
        }.value
    }

    /// The photo fitted inside `box`, keeping its shape, so the canvas starts
    /// near a zoom of one. An empty box falls back to a phone-sized one.
    static func markupBounds(forPixels size: CGSize, fitting box: CGSize) -> CGRect {
        let box = box.width > 0 && box.height > 0 ? box : CGSize(width: 390, height: 640)
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: box) }
        let scale = min(box.width / size.width, box.height / size.height)
        return CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
    }

    private func setButton(_ button: UIButton, symbol: String, label: String) {
        button.configuration?.image = UIImage(systemName: symbol)
        button.configuration?.contentInsets = .zero
        button.configuration?.background.cornerRadius = 22
        button.accessibilityLabel = label
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
    }
}
