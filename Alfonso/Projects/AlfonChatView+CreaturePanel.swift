import Observation
import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

// MARK: - Creature panel

extension AlfonChatViewController: UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    /// Offers the creature panel for this chat's agent, or withdraws it.
    func wireCreaturePanel() {
        creaturePanel?.close(animated: false)
        creaturePanel = nil
        guard let agentID = creaturePanelAgentID, !isReadOnly else {
            creaturePanelModel = nil
            composerContainer.onCreatureTap = nil
            return
        }
        let model = CreaturePanelModel(
            client: client, agentID: agentID, harness: harness, session: session,
            runner: { [weak self] in self?.sessionRunner }, modelNames: ModelNamesStore.shared(client: client),
            choicesStore: HeadModelChoicesStore.shared(client: client), computerName: computerName)
        model.nextSendModel = seenState?.nextSendModel
        model.onChange = { [weak self] in self?.showCreaturePanelData() }
        creaturePanelModel = model
        composerContainer.onCreatureTap = { [weak self] in self?.toggleCreaturePanel() }
    }

    private func toggleCreaturePanel() {
        guard let model = creaturePanelModel else { return }
        if creaturePanel == nil {
            let presenter = CreaturePanelPresenter(
                page: view, composer: composerContainer, content: creaturePanelContent(model), choices: model.choices)
            presenter.onTile = { [weak self] tile in self?.openCreaturePanelTile(tile) }
            presenter.onNextPlan = { [weak self] in self?.openNextPlan() }
            if openAgentContext != nil {
                presenter.onContext = { [weak self] in self?.openChatDetailsFromPanel() }
            }
            presenter.onPick = { [weak model] pick in Task { await model?.pick(pick) } }
            presenter.onOpened = { [weak model] in Task { await model?.panelOpened() } }
            presenter.onPickerOpened = { [weak self, weak model] in
                Task { await model?.pickerOpened { self?.creaturePanel?.isPickerOpen == true } }
            }
            creaturePanel = presenter
        }
        model.tiles = creaturePanelTiles
        model.seedContext(searchAvailability.context)
        showCreaturePanelData()
        creaturePanel?.toggle(animated: true)
    }

    func showCreaturePanelData() {
        guard let model = creaturePanelModel, let creaturePanel else { return }
        creaturePanel.pickerPlaceholder = switch model.choicesStatus {
        case .notRead, .reading: "Reading the models this Fonso can use…"
        case .failed: "Couldn't read the models this Fonso can use. Open the list again to retry."
        case .read: model.emptyChoicesSentence
        }
        creaturePanel.update(content: creaturePanelContent(model), choices: model.choices)
    }

    /// The agent list reports the waiting plan. The chat reports which model
    /// is answering, independently of the model selected in the picker.
    private func creaturePanelContent(_ model: CreaturePanelModel) -> CreaturePanelContent {
        var content = model.content
        content.fallbackLine = routeLifetime?.readPresentation.fallback?.words(names: fallbackNames).line
        content.nextPlan = nextPlan?.rowValue
        return content
    }

    /// Redraws the panel whenever the New plan row's value changes, for as
    /// long as `model` is this chat's waiting plan.
    func followNextPlan() {
        guard let model = nextPlan else {
            showCreaturePanelData()
            return
        }
        withObservationTracking {
            _ = model.rowValue
        } onChange: { [weak self, weak model] in
            Task { @MainActor in
                guard let self, let model, self.nextPlan === model else { return }
                self.followNextPlan()
            }
        }
        showCreaturePanelData()
    }

    /// The New plan row closes the panel and opens the plan's sheet, the
    /// same sheet Details → Setup opens.
    private func openNextPlan() {
        creaturePanel?.close(animated: true)
        guard let nextPlan, nextPlan.rowValue != nil, presentedViewController == nil else { return }
        present(NextPlanSheet(model: nextPlan), animated: true)
    }

    /// Photo and Draw follow photo support; Camera also needs a camera,
    /// and File follows file support.
    var creaturePanelTiles: [CreaturePanelTile] {
        let sources = ComposerAttachmentSources(
            acceptedMimeTypes: composerAttachmentCapability.acceptedMimeTypes,
            allowsProjectFiles: true)
        let photos = sources == .photos || sources == .photosAndFiles
        let files = sources == .files || sources == .photosAndFiles
        return CreaturePanelTile.allCases.filter { tile in
            switch tile {
            case .photo, .draw: photos
            case .camera: photos && UIImagePickerController.isSourceTypeAvailable(.camera)
            case .file: files
            }
        }
    }

    /// The context section closes the panel and opens Details, which
    /// shows the chat's context use in full, part by part.
    private func openChatDetailsFromPanel() {
        creaturePanel?.close(animated: true)
        openAgentContext?()
    }

    /// A tile closes the panel and takes the same path the attachment menu
    /// took, or for Camera, the system camera.
    func openCreaturePanelTile(_ tile: CreaturePanelTile) {
        creaturePanel?.close(animated: true)
        switch tile {
        case .photo: openAttachmentSource(.photos)
        case .file: openAttachmentSource(.files)
        case .camera: presentCamera()
        case .draw: presentDrawing()
        }
    }

    private func presentDrawing() {
        guard creaturePanelTiles.contains(.draw) else { return }
        guard attachmentCapacity(for: "image/selected") > 0 else {
            sendError = composerAttachmentLimits.fullMessage(for: "image/selected")
            updateComposerBanner()
            return
        }
        guard let screen = view.window?.windowScene?.screen else { return }
        guard let editor = ComposerPhotoMarkupViewController(
            blankPage: screen.bounds.size, scale: screen.scale)
        else { return }
        rememberComposerFocusForAttachmentFlow()
        resignComposerForFullScreenAttachmentPicker()
        editor.onDismiss = { [weak self] in
            self?.restoreComposerFocusAfterAttachmentFlow()
        }
        editor.onDone = { [weak self] data in
            guard let self else { return }
            if let full = stagePickedPhotoData(data, filename: "drawing.png") {
                sendError = full
                updateComposerBanner()
            }
        }
        present(editor, animated: true)
    }

    /// Takes one photo with the system camera. The photo joins the message
    /// as a library photo does (`stagePickedPhotoData`), with the same
    /// encoding and size rules on its way to the outbox.
    private func presentCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return }
        guard attachmentCapacity(for: "image/selected") > 0 else {
            sendError = composerAttachmentLimits.fullMessage(for: "image/selected")
            updateComposerBanner()
            return
        }
        rememberComposerFocusForAttachmentFlow()
        resignComposerForFullScreenAttachmentPicker()
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.mediaTypes = [UTType.image.identifier]
        camera.delegate = self
        present(camera, animated: true)
    }

    func imagePickerController(
        _ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
    ) {
        let photo = (info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.92)
        picker.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            restoreComposerFocusAfterAttachmentFlow()
            guard let photo else { return }
            if let full = stagePickedPhotoData(photo, filename: "photo.jpg") {
                sendError = full
                updateComposerBanner()
            }
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true) { [weak self] in
            self?.restoreComposerFocusAfterAttachmentFlow()
        }
    }
}
