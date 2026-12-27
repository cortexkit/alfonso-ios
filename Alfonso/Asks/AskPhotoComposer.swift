import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

/// Presents the ask's photo grid and its system fallback. One instance per
/// composer keeps a picker delegate alive while the page updates its rows.
@MainActor final class AskPhotoComposer: NSObject, PHPickerViewControllerDelegate {
    private let model: AskListViewModel
    private let requestID: String
    private let clarification: Bool
    private weak var presenter: UIViewController?

    init(model: AskListViewModel, requestID: String, clarification: Bool, presenter: UIViewController?) {
        self.model = model
        self.requestID = requestID
        self.clarification = clarification
        self.presenter = presenter
    }

    private var photos: [MessageAttachment] {
        (clarification ? model.clarificationPhotos : model.answerPhotos)[requestID] ?? []
    }

    func row(for ask: AskRequest, send: UIView) -> UIView {
        guard AskPhotos.permitsPicking(ask, clarification: clarification) else {
            return AskPageColumn([.init(view: send, alignment: .right, fillsWidth: false)])
        }
        let photos = self.photos
        let capacity = AskPhotos.remainingCapacity(for: photos.count)
        let waiting = model.isAwaitingOutcome(requestID)
        let enabled = !model.isSubmitting && !waiting
        let icon = AskPageUI.symbol("photo.on.rectangle.angled", font: .systemFont(ofSize: 15, weight: .medium),
                                   color: AskPageUI.Palette.ink)
        let button = AskPageButton(String(localized: .Asks.photosAdd), content: AskPageCard(icon, radius: 18,
            stroke: AskPageUI.Palette.inkFaint.withAlphaComponent(0.6), inset: 0, castsShadow: false), size: CGSize(width: 36, height: 36),
             enabled: capacity > 0 && enabled && !model.isPreparingPhotos, disabledOpacity: 0.35) { [weak self] in
                Task { await self?.openPicker() }
            }
        let spinner: UIView?
        if model.isPreparingPhotos {
            let indicator = UIActivityIndicatorView(style: .medium)
            indicator.startAnimating()
            spinner = AskPageLine(leading: button, body: AskPageFixedView(indicator, width: 20, height: 20),
                                  gap: 10, fitsContent: true)
        } else { spinner = nil }
        let controls = AskPageLine(leading: spinner ?? button, body: UIView(), trailing: send, gap: 0, topAligned: true)
        if photos.isEmpty { return AskPageColumn([.init(view: controls, before: 10)]) }
        let tray = AskPickedPhotoStrip(photos: photos, previews: model.photoPreviews, removalEnabled: enabled) { [weak self] id in
            guard let self else { return }
            model.setPhotos(self.photos.filter { $0.id != id }, requestID: requestID, clarification: clarification)
        }
        return AskPageColumn([.init(view: tray), .init(view: controls, before: 10)])
    }

    private func openPicker() async {
        let authorization = SystemPhotoLibraryAuthorization()
        var route = PhotoLibraryRoute(authorization.status())
        if route == .askFirst { route = PhotoLibraryRoute(await authorization.request()) }
        guard let presenter, presenter.viewIfLoaded?.window != nil else { return }
        let capacity = AskPhotos.remainingCapacity(for: photos.count)
        guard capacity > 0 else { return }
        if route == .grid {
            let grid = PhotoGridViewController(library: SystemPhotoGridLibrary(), capacity: capacity)
            grid.modalPresentationStyle = .pageSheet
            grid.sheetPresentationController?.detents = [.medium(), .large()]
            grid.onBack = { [weak grid] in grid?.dismiss(animated: true) }
            grid.onAllPhotos = { [weak self, weak grid] in
                grid?.dismiss(animated: true) { self?.showSystemPicker() }
            }
            grid.onAdd = { [weak self, weak grid] picks in
                grid?.dismiss(animated: true)
                self?.prepare(picks.map { pick in { await pick.loadFullImage() } })
            }
            if authorization.status() == .limited {
                grid.onChoosePhotos = { [weak grid] in
                    guard let grid else { return }
                    Task {
                        await authorization.chooseLimitedPhotos(from: grid)
                        grid.libraryDidChange()
                    }
                }
            }
            presenter.present(grid, animated: true)
        } else {
            showSystemPicker()
        }
    }

    private func showSystemPicker() {
        let capacity = AskPhotos.remainingCapacity(for: photos.count)
        guard capacity > 0, let presenter, presenter.viewIfLoaded?.window != nil else { return }
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.selectionLimit = capacity
        configuration.selection = .ordered
        configuration.filter = .images
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        presenter.present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        prepare(results.map { result in {
            let provider = result.itemProvider
            let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
            guard let type else { return nil }
            let data = await withCheckedContinuation { continuation in
                _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in continuation.resume(returning: data) }
            }
            return data.map { PhotoGridFullImage(data: $0, filename: "photo.jpg") }
        } })
    }

    private func prepare(_ loaders: [@MainActor () async -> PhotoGridFullImage?]) {
        guard !loaders.isEmpty, model.beginPhotoPreparation(requestID: requestID) else { return }
        Task {
            defer { model.endPhotoPreparation() }
            var prepared: [MessageAttachment] = []
            for load in loaders {
                guard let full = await load(), let photo = await Task.detached(operation: {
                    AttachmentPreparer.prepare(data: full.data, filename: full.filename,
                        capability: AttachmentCapability(acceptsAttachments: true, acceptedMimeTypes: ["image/jpeg"]))
                }).value else {
                    model.photoPreparationFailed(requestID: requestID, clarification: clarification)
                    return
                }
                prepared.append(photo)
            }
            model.setPhotos(photos + prepared, requestID: requestID, clarification: clarification)
        }
    }
}

/// Uses the chat tray's existing thumbnails, dimensions and removal actions.
@MainActor func AskPickedPhotoStrip(photos: [MessageAttachment], previews: [UUID: Data], removalEnabled: Bool = true,
                                   remove: ((UUID) -> Void)? = nil) -> UIView {
    let tray = AttachmentTrayView()
    tray.configure(attachments: photos.map { StagedComposerAttachment(attachment: $0, preview: previews[$0.id]) },
                   removalEnabled: removalEnabled && remove != nil)
    tray.onRemove = { remove?($0.id) }
    return AskPageFixedView(tray, height: photos.isEmpty ? 0 : ComposerMetrics.photoThumbnailSide)
}
