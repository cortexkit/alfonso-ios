import Photos
import PhotosUI
import UIKit

// The composer's own photo grid: a card that rises over the lower part of the
// conversation, three columns of the photo library's pictures, a numbered
// badge on each chosen one, and a pill that reads "All Photos" until something
// is chosen and "Add N photos" after.
//
// It exists for speed as much as for looks. A picture chosen here has already
// been drawn in its cell, so the composer can show that same image the moment
// the grid closes; the system picker hands back an item provider that has to
// be read before anything can be drawn.

// MARK: Permission

/// What the Photos control does, given the photo library permission.
///
/// Never a dead end: a reader who refused access, or whose access is
/// restricted, still gets the system picker, which needs no permission because
/// it runs outside this app. Asking happens only when the question has never
/// been answered, so a refusal is never asked about again.
enum PhotoLibraryRoute: Equatable {
    /// Show the in-app grid.
    case grid
    /// Ask for access first, then route by the answer.
    case askFirst
    /// Open the system picker directly.
    case systemPicker

    init(_ status: PHAuthorizationStatus) {
        switch status {
        case .authorized, .limited: self = .grid
        case .notDetermined: self = .askFirst
        case .denied, .restricted: self = .systemPicker
        @unknown default: self = .systemPicker
        }
    }
}

/// Reads and requests photo library access. A seam so tests can play each
/// answer without the system's prompt.
@MainActor
protocol PhotoLibraryAuthorizing: AnyObject {
    func status() -> PHAuthorizationStatus
    func request() async -> PHAuthorizationStatus
    /// Opens the system's sheet for choosing which photos the app may see,
    /// over `controller`, and returns when it closes. Offered only while the
    /// app may see some photos and not all (`.limited`).
    func chooseLimitedPhotos(from controller: UIViewController) async
}

@MainActor
final class SystemPhotoLibraryAuthorization: PhotoLibraryAuthorizing {
    func status() -> PHAuthorizationStatus {
        PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func request() async -> PHAuthorizationStatus {
        await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    func chooseLimitedPhotos(from controller: UIViewController) async {
        _ = await PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller)
    }
}

// MARK: Library

/// The full bytes of a chosen photo, as the library stores them.
struct PhotoGridFullImage: Sendable {
    let data: Data
    let filename: String
    var libraryReference: SentPhotoLibraryReference? = nil
}

typealias PhotoGridFullImageLoader = @Sendable () async -> PhotoGridFullImage?

/// One picture the reader chose in the grid, handed to the composer.
struct PhotoGridPick {
    let identifier: String
    /// The picture the grid's cell was showing when Add was tapped. Nil only
    /// when the cell had not received any image yet.
    let image: UIImage?
    /// Whether that picture is the library's quick low-resolution stand-in
    /// rather than the cell-sized one it sends after it.
    let isDegraded: Bool
    let loadFullImage: PhotoGridFullImageLoader
}

/// Cancels one outstanding cell-image request.
struct PhotoGridImageRequest: Hashable {
    let id: Int32
}

/// What the grid needs from a photo library: how many pictures there are,
/// a cell-sized image for each, and the full bytes of the chosen ones.
@MainActor
protocol PhotoGridLibrary: AnyObject {
    var count: Int { get }
    func identifier(at index: Int) -> String
    /// Delivers the image for one cell, possibly twice: a quick degraded one
    /// and then the sharp one. `handler` receives the image and whether it is
    /// the degraded one.
    func requestImage(
        at index: Int, targetSize: CGSize,
        handler: @escaping @MainActor (UIImage?, Bool) -> Void
    ) -> PhotoGridImageRequest?
    func cancel(_ request: PhotoGridImageRequest)
    func startCaching(indexes: [Int], targetSize: CGSize)
    func stopCaching(indexes: [Int], targetSize: CGSize)
    func fullImageLoader(for identifier: String) -> PhotoGridFullImageLoader
    /// Reads the library again, after the reader changed which photos the
    /// app may see.
    func reload()
}

/// The device's photo library, newest pictures first, images only.
///
/// Cell images come from a caching image manager asked for opportunistic
/// delivery: a small image at once, then the cell-sized one. Network access is
/// allowed so a picture kept only in iCloud still arrives after its stand-in.
@MainActor
final class SystemPhotoGridLibrary: PhotoGridLibrary {
    private var assets: PHFetchResult<PHAsset>
    private let manager = PHCachingImageManager()
    private let cellOptions: PHImageRequestOptions = {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return options
    }()

    init() {
        assets = Self.fetchImages()
    }

    private static func fetchImages() -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        return PHAsset.fetchAssets(with: .image, options: options)
    }

    func reload() {
        // Images cached for the old set are keyed by assets that may no
        // longer be offered.
        manager.stopCachingImagesForAllAssets()
        assets = Self.fetchImages()
    }

    var count: Int { assets.count }

    func identifier(at index: Int) -> String {
        assets.object(at: index).localIdentifier
    }

    func requestImage(
        at index: Int, targetSize: CGSize,
        handler: @escaping @MainActor (UIImage?, Bool) -> Void
    ) -> PhotoGridImageRequest? {
        let id = manager.requestImage(
            for: assets.object(at: index), targetSize: targetSize,
            contentMode: .aspectFill, options: cellOptions
        ) { image, info in
            let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
            // The image manager answers asynchronous requests on the main
            // thread, but its documentation does not promise that for every
            // delivery, so any answer from another thread is moved to the main
            // thread instead of being assumed away.
            if Thread.isMainThread {
                MainActor.assumeIsolated { handler(image, degraded) }
            } else {
                DispatchQueue.main.async { handler(image, degraded) }
            }
        }
        return PhotoGridImageRequest(id: id)
    }

    func cancel(_ request: PhotoGridImageRequest) {
        manager.cancelImageRequest(request.id)
    }

    func startCaching(indexes: [Int], targetSize: CGSize) {
        manager.startCachingImages(
            for: indexes.filter { $0 < assets.count }.map { assets.object(at: $0) },
            targetSize: targetSize, contentMode: .aspectFill, options: cellOptions)
    }

    func stopCaching(indexes: [Int], targetSize: CGSize) {
        manager.stopCachingImages(
            for: indexes.filter { $0 < assets.count }.map { assets.object(at: $0) },
            targetSize: targetSize, contentMode: .aspectFill, options: cellOptions)
    }

    func fullImageLoader(for identifier: String) -> PhotoGridFullImageLoader {
        { await Self.loadFullImage(identifier: identifier) }
    }

    /// The photo's current bytes in whatever format the library holds them
    /// (often HEIC). The composer's preparation re-encodes them to a type the
    /// session accepts, exactly as it does for a system-picker result.
    nonisolated private static func loadFullImage(identifier: String) async -> PhotoGridFullImage? {
        guard let asset = PHAsset.fetchAssets(
            withLocalIdentifiers: [identifier], options: nil).firstObject
        else { return nil }
        let filename = PHAssetResource.assetResources(for: asset)
            .first { $0.type == .photo }?.originalFilename ?? "image.jpg"
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.version = .current
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(
                for: asset, options: options
            ) { data, _, _, _ in
                continuation.resume(returning: data.map {
                    PhotoGridFullImage(data: $0, filename: filename, libraryReference:
                        SentPhotoLibraryReference(localIdentifier: asset.localIdentifier,
                                                  modificationDate: asset.modificationDate))
                })
            }
        }
    }
}

// MARK: Selection

/// Which pictures are chosen, in the order they were chosen.
///
/// Holds no views, so the badge numbers, the pill's words and the refusal at
/// the cap are testable as plain values.
struct PhotoGridSelection: Equatable {
    /// How many more pictures this message has room for.
    let capacity: Int
    let maximumPhotos: Int
    let fullMessage: String
    private(set) var order: [String] = []

    enum Outcome: Equatable {
        /// Chosen, with the number its badge shows.
        case selected(Int)
        case deselected
        /// Refused because the message is full.
        case refused
    }

    init(capacity: Int, maximumPhotos: Int = 4, fullMessage: String? = nil) {
        self.capacity = max(0, capacity)
        self.maximumPhotos = maximumPhotos
        self.fullMessage = fullMessage ?? String(localized: .Chat.photosFull(count: maximumPhotos))
    }

    mutating func toggle(_ identifier: String) -> Outcome {
        if let index = order.firstIndex(of: identifier) {
            order.remove(at: index)
            return .deselected
        }
        guard order.count < capacity else { return .refused }
        order.append(identifier)
        return .selected(order.count)
    }

    /// Drops chosen pictures that aren't among `identifiers`, as after the
    /// reader stops sharing them with the app, keeping the rest in order.
    mutating func keep(only identifiers: Set<String>) {
        order.removeAll { !identifiers.contains($0) }
    }

    /// The badge number for a picture, or nil when it is not chosen.
    func badge(for identifier: String) -> Int? {
        order.firstIndex(of: identifier).map { $0 + 1 }
    }

    /// The pill's words: the way to every photo until something is chosen,
    /// then the count that Add will bring in.
    var actionTitle: String {
        switch order.count {
        case 0: String(localized: .Chat.photosAll)
        default: String(localized: .Chat.photosAdd(count: order.count))
        }
    }

    /// What a tap past the cap tells the reader.
    var refusalText: String {
        if capacity == 0 {
            return fullMessage
        }
        if capacity >= maximumPhotos {
            return String(localized: .Chat.photosLimit(count: capacity))
        }
        return String(localized: .Chat.photosRoom(count: capacity))
    }
}

// MARK: Geometry

/// The grid card's geometry. Every number the card and its controls are
/// placed by lives here.
enum PhotoGridMetrics {
    static let columns = 3
    static let cellSpacing: CGFloat = 2
    /// How much of the screen's height the card covers, from the bottom.
    static let heightFraction: CGFloat = 0.6
    /// Between the card and the screen's side and bottom edges.
    static let cardInset: CGFloat = 8
    /// The card's corner radius at its top. The bottom corners follow the
    /// display's own rounding where the system can resolve it.
    static let cardCornerRadius: CGFloat = 32
    /// The back button's diameter and the pill's height.
    static let controlHeight: CGFloat = 44
    /// Between the controls and the card's side and bottom edges.
    static let controlsSideInset: CGFloat = 20
    static let controlsBottomInset: CGFloat = 24
    /// The numbered badge on a chosen cell, and its inset from the cell's
    /// bottom-trailing corner.
    static let badgeDiameter: CGFloat = 22
    static let badgeInset: CGFloat = 6
    /// How long a refusal stays on screen.
    static let refusalDuration: Duration = .milliseconds(1600)
    /// The height of the row above the photos that offers Choose photos while
    /// the app may see only some of them.
    static let limitedAccessRowHeight: CGFloat = 64

    /// The square side of one cell for a grid this wide.
    ///
    /// Rounded down only to a hundredth of a point. A flow layout spreads any
    /// width the cells leave over into the gaps between them, so cells rounded
    /// to whole points drew visibly wider gaps; an unrounded side can instead
    /// overflow the row by a rounding error and drop a column.
    static func cellSide(forWidth width: CGFloat) -> CGFloat {
        let gaps = cellSpacing * CGFloat(columns - 1)
        return max(1, floor((width - gaps) / CGFloat(columns) * 100) / 100)
    }

    /// The card's frame inside the container it is presented in.
    static func cardFrame(in container: CGRect) -> CGRect {
        let height = floor(container.height * heightFraction)
        return CGRect(
            x: container.minX + cardInset,
            y: container.maxY - cardInset - height,
            width: container.width - cardInset * 2,
            height: height)
    }
}

// MARK: Cell

@MainActor
final class PhotoGridCell: UICollectionViewCell {
    static let reuseIdentifier = "photo-grid-cell"

    let imageView = UIImageView()
    private let badge = UILabel()
    private(set) var identifier: String?
    private(set) var isDegraded = false
    var request: PhotoGridImageRequest?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .secondarySystemFill
        contentView.clipsToBounds = true
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(imageView)

        let diameter = PhotoGridMetrics.badgeDiameter
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.font = .systemFont(ofSize: 12, weight: .semibold)
        badge.textColor = .white
        badge.textAlignment = .center
        badge.backgroundColor = .black
        badge.layer.cornerRadius = diameter / 2
        badge.layer.borderWidth = 1.5
        badge.layer.borderColor = UIColor.white.cgColor
        badge.clipsToBounds = true
        badge.isHidden = true
        contentView.addSubview(badge)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            badge.widthAnchor.constraint(equalToConstant: diameter),
            badge.heightAnchor.constraint(equalToConstant: diameter),
            badge.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -PhotoGridMetrics.badgeInset),
            badge.bottomAnchor.constraint(
                equalTo: contentView.bottomAnchor, constant: -PhotoGridMetrics.badgeInset),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func prepare(identifier: String, index: Int) {
        self.identifier = identifier
        imageView.image = nil
        isDegraded = false
        accessibilityIdentifier = "photo-grid-cell-\(index)"
        accessibilityLabel = String(localized: .Chat.photoNumber(number: String(index + 1)))
    }

    func show(_ image: UIImage?, degraded: Bool) {
        imageView.image = image
        isDegraded = degraded
    }

    /// The number shown on the cell, or nil when it is not chosen.
    var badgeNumber: Int? {
        badge.isHidden ? nil : Int(badge.text ?? "")
    }

    func setBadge(_ number: Int?) {
        badge.text = number.map(String.init)
        badge.isHidden = number == nil
        accessibilityValue = number.map { String(localized: .Chat.photoSelected(number: String($0))) }
        if number == nil {
            accessibilityTraits.remove(.selected)
        } else {
            accessibilityTraits.insert(.selected)
        }
    }
}

// MARK: Grid

@MainActor
final class PhotoGridViewController: UIViewController {
    var onBack: (() -> Void)?
    var onAllPhotos: (() -> Void)?
    var onAdd: (([PhotoGridPick]) -> Void)?
    /// Set only while the app may see some photos and not all. The grid then
    /// shows a row above the photos with a Choose photos button that calls
    /// this. It stands in for the system's own prompt to share more photos,
    /// which the app turns off (`PHPhotoLibraryPreventAutomaticLimitedAccessAlert`
    /// in its Info.plist) because that prompt came up the first time the grid
    /// opened after every launch. Set it before the grid is shown.
    var onChoosePhotos: (() -> Void)?
    /// Supplies the card presentation. Kept here because UIKit holds a
    /// transitioning delegate only weakly.
    let transitioning = PhotoGridTransitioning()

    private let library: any PhotoGridLibrary
    private(set) var selection: PhotoGridSelection
    /// The newest image each chosen cell has drawn, kept so a chosen picture
    /// scrolled off screen still has something to hand to the composer.
    private var chosenImages: [String: (image: UIImage, degraded: Bool)] = [:]

    private(set) var collectionView: UICollectionView!
    let backButton: UIButton = {
        var configuration = UIButton.Configuration.glass()
        configuration.image = UIImage(
            systemName: "chevron.left",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        configuration.cornerStyle = .capsule
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = String(localized: .Chat.photosBack)
        button.accessibilityIdentifier = "photo-grid-back"
        return button
    }()
    let actionButton: UIButton = {
        var configuration = UIButton.Configuration.glass()
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(
            top: 0, leading: 18, bottom: 0, trailing: 18)
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "photo-grid-action"
        return button
    }()
    /// The brief note a tap past the cap shows.
    let refusalLabel: UILabel = {
        let label = PaddedLabel()
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.layer.cornerRadius = 16
        label.layer.cornerCurve = .continuous
        label.clipsToBounds = true
        label.alpha = 0
        label.accessibilityIdentifier = "photo-grid-refusal"
        return label
    }()
    private var refusalTask: Task<Void, Never>?
    private var cellTargetSize: CGSize = .zero

    init(library: any PhotoGridLibrary, capacity: Int, maximumPhotos: Int = 4, fullMessage: String? = nil) {
        self.library = library
        selection = PhotoGridSelection(capacity: capacity, maximumPhotos: maximumPhotos, fullMessage: fullMessage)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityIdentifier = "photo-grid"
        // The card lifts off the conversation behind it by a soft shadow; the
        // grid inside is what is clipped to the rounded shape, since a clipped
        // view cannot cast a shadow.
        view.layer.shadowColor = UIColor.black.cgColor
        view.layer.shadowOpacity = 0.18
        view.layer.shadowRadius = 24
        view.layer.shadowOffset = CGSize(width: 0, height: 4)

        let layout = UICollectionViewFlowLayout()
        layout.minimumInteritemSpacing = PhotoGridMetrics.cellSpacing
        layout.minimumLineSpacing = PhotoGridMetrics.cellSpacing
        let collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .systemBackground
        collectionView.clipsToBounds = true
        // Concentric with the display's corners where the system can resolve
        // them, never tighter than the card's own radius.
        collectionView.cornerConfiguration = .uniformCorners(
            radius: .containerConcentric(minimum: PhotoGridMetrics.cardCornerRadius))
        collectionView.register(PhotoGridCell.self, forCellWithReuseIdentifier: PhotoGridCell.reuseIdentifier)
        collectionView.register(
            PhotoGridLimitedAccessRow.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: PhotoGridLimitedAccessRow.reuseIdentifier)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.contentInsetAdjustmentBehavior = .never
        // The last row can scroll clear of the controls floating over it.
        collectionView.contentInset.bottom = PhotoGridMetrics.controlHeight
            + PhotoGridMetrics.controlsBottomInset * 2
        collectionView.accessibilityIdentifier = "photo-grid-collection"
        view.addSubview(collectionView)
        self.collectionView = collectionView

        for control in [backButton, actionButton] as [UIView] {
            control.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(control)
        }
        refusalLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(refusalLabel)
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)

        let side = PhotoGridMetrics.controlsSideInset
        let bottom = PhotoGridMetrics.controlsBottomInset
        let height = PhotoGridMetrics.controlHeight
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: side),
            backButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -bottom),
            backButton.widthAnchor.constraint(equalToConstant: height),
            backButton.heightAnchor.constraint(equalToConstant: height),
            actionButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -side),
            actionButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -bottom),
            actionButton.heightAnchor.constraint(equalToConstant: height),
            refusalLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            refusalLabel.bottomAnchor.constraint(
                equalTo: actionButton.topAnchor, constant: -12),
            refusalLabel.widthAnchor.constraint(
                lessThanOrEqualTo: view.widthAnchor, constant: -side * 2),
        ])
        updateActionTitle()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let cellSide = PhotoGridMetrics.cellSide(forWidth: view.bounds.width)
        guard let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout,
              layout.itemSize.width != cellSide
        else { return }
        layout.itemSize = CGSize(width: cellSide, height: cellSide)
        let scale = view.window?.screen.scale ?? traitCollection.displayScale
        cellTargetSize = CGSize(width: cellSide * scale, height: cellSide * scale)
        layout.invalidateLayout()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Holding focus keeps the conversation's composer, and the keyboard
        // that carries it, off screen while the grid is up.
        becomeFirstResponder()
    }

    /// Chooses or un-chooses one cell, as a tap on it does. Exposed for tests
    /// that drive the grid without touches.
    func toggle(itemAt index: Int) {
        let identifier = library.identifier(at: index)
        let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? PhotoGridCell
        switch selection.toggle(identifier) {
        case .selected:
            if let cell, let image = cell.imageView.image {
                chosenImages[identifier] = (image, cell.isDegraded)
            }
        case .deselected:
            chosenImages[identifier] = nil
        case .refused:
            showRefusal(on: cell)
        }
        refreshBadges()
        updateActionTitle()
    }

    /// Reads the library again after the reader changed which photos the app
    /// may see, and lets go of chosen pictures that are no longer shared.
    func libraryDidChange() {
        library.reload()
        let shared = Set((0..<library.count).map { library.identifier(at: $0) })
        selection.keep(only: shared)
        chosenImages = chosenImages.filter { shared.contains($0.key) }
        collectionView.reloadData()
        updateActionTitle()
    }

    /// The pictures chosen so far, in the order they were chosen, each with
    /// the image its cell has drawn.
    func picks() -> [PhotoGridPick] {
        selection.order.map { identifier in
            let drawn = chosenImages[identifier]
            return PhotoGridPick(
                identifier: identifier, image: drawn?.image,
                isDegraded: drawn?.degraded ?? true,
                loadFullImage: library.fullImageLoader(for: identifier))
        }
    }

    private func refreshBadges() {
        for case let cell as PhotoGridCell in collectionView.visibleCells {
            cell.setBadge(cell.identifier.flatMap(selection.badge(for:)))
        }
    }

    private func updateActionTitle() {
        // Plain glass while it leads to every photo; solid once it adds the
        // chosen ones, as the reference darkens it, so the step that commits
        // the choice reads as the primary one.
        let adds = !selection.order.isEmpty
        var configuration: UIButton.Configuration = adds ? .filled() : .glass()
        configuration.cornerStyle = .capsule
        configuration.contentInsets = NSDirectionalEdgeInsets(
            top: 0, leading: 18, bottom: 0, trailing: 18)
        if adds {
            configuration.baseBackgroundColor = .label
            configuration.baseForegroundColor = .systemBackground
        } else {
            configuration.baseForegroundColor = .label
        }
        var title = AttributedString(selection.actionTitle)
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        configuration.attributedTitle = title
        actionButton.configuration = configuration
        actionButton.accessibilityLabel = selection.actionTitle
    }

    private func showRefusal(on cell: PhotoGridCell?) {
        refusalLabel.text = selection.refusalText
        Haptics.play(.warning)
        UIAccessibility.post(notification: .announcement, argument: selection.refusalText)
        if let cell {
            let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
            shake.preferredFrameRateRange = AppFrameRate.standard
            shake.values = [0, -6, 6, -4, 4, 0]
            shake.duration = 0.3
            cell.layer.add(shake, forKey: "refusal")
        }
        UIView.animate(withDuration: 0.15) { self.refusalLabel.alpha = 1 }
        refusalTask?.cancel()
        refusalTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: PhotoGridMetrics.refusalDuration)
            guard !Task.isCancelled, let self else { return }
            UIView.animate(withDuration: 0.3) { self.refusalLabel.alpha = 0 }
        }
    }

    @objc private func backTapped() { onBack?() }

    @objc private func actionTapped() {
        if selection.order.isEmpty {
            onAllPhotos?()
        } else {
            onAdd?(picks())
        }
    }
}

extension PhotoGridViewController: UICollectionViewDataSource, UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching
{
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        library.count
    }

    func collectionView(
        _ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath
    ) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: PhotoGridCell.reuseIdentifier, for: indexPath)
        guard let cell = cell as? PhotoGridCell else { return cell }
        if let previous = cell.request { library.cancel(previous) }
        let identifier = library.identifier(at: indexPath.item)
        cell.prepare(identifier: identifier, index: indexPath.item)
        cell.setBadge(selection.badge(for: identifier))
        let size = cellTargetSize == .zero
            ? CGSize(width: 300, height: 300)
            : cellTargetSize
        cell.request = library.requestImage(at: indexPath.item, targetSize: size) {
            [weak self, weak cell] image, degraded in
            guard let cell, cell.identifier == identifier else { return }
            cell.show(image, degraded: degraded)
            // A chosen picture keeps the sharpest image its cell has drawn.
            if let self, let image, self.selection.badge(for: identifier) != nil,
               self.chosenImages[identifier]?.degraded ?? true {
                self.chosenImages[identifier] = (image, degraded)
            }
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        toggle(itemAt: indexPath.item)
    }

    /// The Choose photos row above the photos. Asked for only when the layout
    /// gives the header a height, which it does only while `onChoosePhotos`
    /// is set.
    func collectionView(
        _ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String,
        at indexPath: IndexPath
    ) -> UICollectionReusableView {
        let view = collectionView.dequeueReusableSupplementaryView(
            ofKind: kind, withReuseIdentifier: PhotoGridLimitedAccessRow.reuseIdentifier, for: indexPath)
        (view as? PhotoGridLimitedAccessRow)?.onChoose = { [weak self] in self?.onChoosePhotos?() }
        return view
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard cellTargetSize != .zero else { return }
        library.startCaching(indexes: indexPaths.map(\.item), targetSize: cellTargetSize)
    }

    func collectionView(
        _ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]
    ) {
        guard cellTargetSize != .zero else { return }
        library.stopCaching(indexes: indexPaths.map(\.item), targetSize: cellTargetSize)
    }
}

extension PhotoGridViewController: UICollectionViewDelegateFlowLayout {
    func collectionView(
        _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
        referenceSizeForHeaderInSection section: Int
    ) -> CGSize {
        onChoosePhotos == nil
            ? .zero
            : CGSize(width: collectionView.bounds.width, height: PhotoGridMetrics.limitedAccessRowHeight)
    }
}

/// The row above the photos while the app may see only some of them: a note
/// saying so, and a button that opens the system's sheet for choosing them.
@MainActor
final class PhotoGridLimitedAccessRow: UICollectionReusableView {
    static let reuseIdentifier = "photo-grid-limited-access"

    var onChoose: (() -> Void)?

    let note: UILabel = {
        let label = UILabel()
        label.text = String(localized: .Chat.photosOnlyChosen)
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.numberOfLines = 2
        return label
    }()

    let chooseButton: UIButton = {
        var configuration = UIButton.Configuration.glass()
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .label
        configuration.contentInsets = NSDirectionalEdgeInsets(
            top: 0, leading: 14, bottom: 0, trailing: 14)
        var title = AttributedString(String(localized: .Chat.photosChoose))
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        configuration.attributedTitle = title
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "photo-grid-choose-photos"
        return button
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for view in [note, chooseButton] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        chooseButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        chooseButton.addTarget(self, action: #selector(chooseTapped), for: .touchUpInside)
        // Inset from the card's rounded top corners, which the row sits under.
        NSLayoutConstraint.activate([
            note.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            note.centerYAnchor.constraint(equalTo: centerYAnchor),
            note.trailingAnchor.constraint(lessThanOrEqualTo: chooseButton.leadingAnchor, constant: -12),
            chooseButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            chooseButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            chooseButton.heightAnchor.constraint(equalToConstant: 36),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    @objc private func chooseTapped() { onChoose?() }
}

/// A label with room around its text, for the refusal note.
private final class PaddedLabel: UILabel {
    private let insets = UIEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(
            width: size.width + insets.left + insets.right,
            height: size.height + insets.top + insets.bottom)
    }
}

// MARK: Presentation

/// Presents the grid as a card over the lower part of the screen.
///
/// The conversation above stays visible and undimmed, as in the reference. A
/// tap there is the same as the back button.
@MainActor
final class PhotoGridPresentationController: UIPresentationController {
    var onTapOutside: (() -> Void)?
    private let backdrop = UIView()

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView else { return .zero }
        return PhotoGridMetrics.cardFrame(in: containerView.bounds)
    }

    override func presentationTransitionWillBegin() {
        super.presentationTransitionWillBegin()
        guard let containerView else { return }
        backdrop.frame = containerView.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.backgroundColor = .clear
        backdrop.addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(backdropTapped)))
        containerView.insertSubview(backdrop, at: 0)
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        super.dismissalTransitionDidEnd(completed)
        if completed { backdrop.removeFromSuperview() }
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        presentedView?.frame = frameOfPresentedViewInContainerView
    }

    @objc private func backdropTapped() { onTapOutside?() }
}

/// Supplies the card presentation. Held by the grid for as long as it is
/// presented, since a transitioning delegate is referenced weakly.
@MainActor
final class PhotoGridTransitioning: NSObject, UIViewControllerTransitioningDelegate {
    var onTapOutside: (() -> Void)?

    func presentationController(
        forPresented presented: UIViewController,
        presenting: UIViewController?,
        source: UIViewController
    ) -> UIPresentationController? {
        let controller = PhotoGridPresentationController(
            presentedViewController: presented, presenting: presenting)
        controller.onTapOutside = onTapOutside
        return controller
    }
}
