import AVFoundation
import PhotosUI
import SubcChatAskSupport
import UIKit
import UniformTypeIdentifiers

extension AlfonChatViewController {
    func openPeerThread(_ message: ReceivedPeerMessage) {
        guard let pushPeerThread else { return }
        letKeyboardGoForCoveringScreen()
        pushPeerThread(PeerThreadRoute(message: message, computerKey: client.computerID, agentName: agentLabel))
    }

    /// Whether the creature offers Photos and Files. Never when this phone
    /// can't send, since an attachment travels in a message.
    var composerAttachmentCapability: AttachmentCapability {
        .projectUploads
    }

    var composerAttachmentLimits: ChatAttachmentLimits {
        sessionStop.attachmentLimits
    }

    func attachmentCapacity(for mime: String, stages: [StagedComposerAttachment]? = nil) -> Int {
        composerAttachmentLimits.capacity(for: mime, stagedMIMEs: (stages ?? stagedAttachments).map {
            $0.preparedAttachment?.allowanceMIME ?? ($0.isPhoto ? "image/selected" : "application/octet-stream")
        })
    }

    var composerModelName: String? {
        guard let content = creaturePanelModel?.content else { return nil }
        let pick: HeadModelPick? = switch content.topRow {
        case let .switchable(current): current
        case let .readOnly(current): current
        }
        return pick.map {
            HeadModelPresentation.modelName(provider: $0.provider, model: $0.model, answer: content.names[$0.modelID])
        }
    }

    private func fileBudgetMessage(adding attachment: MessageAttachment, to stages: [StagedComposerAttachment]) -> String? {
        composerAttachmentLimits.fileBudgetRefusal(adding: attachment, to: stages.compactMap(\.preparedAttachment))?
            .message(modelName: composerModelName)
    }

    private var canStageFiles: Bool {
        sessionRoute != nil && takesFromPhone
    }

    var attachOffered: Bool {
        sessionRoute != nil && takesFromPhone && availability.canSend
    }

    /// What a tap on the agent's creature in the message bar says when the
    /// chat can't take photos or files (`attachUnavailableReason(agentLabel:...)`
    /// words that case). When this phone can't send at all, as when its
    /// computer doesn't let it send messages, the tap shows that whole
    /// explanation (`availability.explanation`) instead: the field's
    /// placeholder shortens it to "Can't send from this phone".
    var attachUnavailableReason: String? {
        if routeIsRetrying { return SessionRoutePending().localizedDescription }
        if let explanation = availability.explanation(computerName: computerName) { return explanation }
        let capability = composerAttachmentCapability
        return Self.attachUnavailableReason(
            agentLabel: agentLabel,
            conversationTakesAttachments: capability.isOffered
                ? true : (capability.acceptsAttachments == nil ? nil : false),
            phoneMaySendAttachments: canStageFiles,
            conversationIsKnown: list.hasAnswered, computerName: computerName)
    }

    /// The message shown when the reader taps the agent's creature at the
    /// leading edge of the message bar, where an attach button would be, and
    /// nothing can be attached; nil when attaching works. Nil too before the
    /// chat's first read, which is what says whether this conversation takes
    /// attachments: saying no before then could be wrong a moment later.
    ///
    /// `conversationTakesAttachments` is nil when the computer couldn't say,
    /// as for a new chat that hasn't used a model yet. That case gets its own
    /// message, so the reader isn't told no on a guess.
    static func attachUnavailableReason(
        agentLabel: String,
        conversationTakesAttachments: Bool?,
        phoneMaySendAttachments: Bool,
        conversationIsKnown: Bool,
        computerName: String? = nil
    ) -> String? {
        guard conversationIsKnown else { return nil }
        switch conversationTakesAttachments {
        case nil:
            return String(localized: .Projects.chatAttachUnsure(computer: computerName, name: agentLabel))
        case false?:
            return String(localized: .Projects.chatAttachNever(name: agentLabel))
        case true?:
            break
        }
        guard phoneMaySendAttachments else {
            return String(localized: .Projects.chatAttachNotAllowed(computer: computerName))
        }
        return nil
    }
}

extension AlfonChatViewController {
    /// Opens a file or artifact an agent linked to in the full-screen reader.
    /// The reader grows out of the tapped link (a zoom transition from
    /// `source`). The keyboard goes as the reader opens, as it does for a
    /// photo, since it is drawn above every screen; the message bar is part
    /// of the page the reader covers.
    func presentDocument(_ document: ChatDocument, from source: UIView?) {
        guard presentedViewController == nil else { return }
        letKeyboardGoForCoveringScreen()
        ChatDocumentReaderController.open(document, scope: linkScope, from: source, over: self)
    }

    func presentToolDetail(_ detail: ToolCallDetailViewController) {
        // Presented as a sheet rather than pushed: pushing would tear the
        // conversation down and rebuild it on return, losing the reader's
        // place and re-running the opening scroll.
        detail.openNoticePage = { [weak self] source, presenter in
            self?.selectNoticeCard(source, from: presenter)
        }
        letKeyboardGoForCoveringScreen()
        present(UINavigationController(rootViewController: detail), animated: true)
    }

    /// Opens the whole system prompt over the conversation, as a sheet for the
    /// same reason as a tool call's detail.
    func presentSystemPrompt(_ message: AgentTranscriptMessage) {
        guard presentedViewController == nil else { return }
        letKeyboardGoForCoveringScreen()
        present(SystemPromptReader(text: message.text), animated: true)
    }

    /// Opens what was said on the voice call that ended with this message.
    func openVoiceCall(_ message: AgentTranscriptMessage) {
        guard let pushVoiceCall, let call = message.endedCall else { return }
        let held = Dictionary(list.drawing.entries.filter { $0.kind == .handOff }.map { ($0.name, $0.message.wakeResolution?.handOffWords) },
                              uniquingKeysWith: { first, _ in first })
        letKeyboardGoForCoveringScreen()
        pushVoiceCall(VoiceCallRoute(
            call: call, agentName: agentLabel, agentID: linkScope.reviewTarget?.agentID,
            passedOn: (message.wakeResolution?.passedOn ?? []).map { .init(name: $0, words: held[$0] ?? nil) },
            chat: .init(self)))
    }

    /// Shows a message that a voice call passed on.
    func showPassedOn(_ name: String) {
        Task { await goTo(.message(name)) }
    }

    /// Lets the keyboard go before a screen or card that covers the
    /// conversation opens. The keyboard is drawn above every screen, so it
    /// would stay on top of an opening photo or file. The message bar is part
    /// of this page, and whatever covers the page covers the bar too.
    func letKeyboardGoForCoveringScreen() {
        if composerField.isFirstResponder { composerField.resignFirstResponder() }
    }

    func presentComposerPhoto(_ attachment: StagedComposerAttachment) {
        if attachment.preparedAttachment?.libraryVideo != nil,
           let file = attachment.preparedAttachment?.file,
           let mime = attachment.preparedAttachment?.mime {
            presentLocalVideo(AVURLAsset(url: file.url), title: attachment.filename, mime: mime, holding: file)
            return
        }
        guard attachment.isPhoto, presentedViewController == nil else { return }
        let preview = ComposerPhotoPreviewViewController(attachment: attachment)
        let id = attachment.id
        preview.sourceView = { [weak self] in
            self?.composerContainer.photoSourceView(id: id)
        }
        preview.onRemove = { [weak self] in self?.removeStagedAttachment(id: id) }
        preview.onEditedImage = { [weak self] data in self?.replaceComposerPhoto(id: id, data: data) }
        composerPhotoPreview = preview
        letKeyboardGoForCoveringScreen()
        present(preview, animated: true)
    }

    func openSentVideo(_ attachment: SentAttachment) {
        guard let video = attachment.libraryVideo, presentedViewController == nil else { return }
        Task { @MainActor [weak self] in
            let asset = await video.playableAsset()
            guard let self else { return }
            guard video.asset != nil else {
                refreshLibraryVideoAvailability()
                refreshScreen()
                return
            }
            presentLocalVideo(asset, title: attachment.filename, mime: attachment.mime)
        }
    }

    func openTranscriptVideo(_ file: AgentMessageFile, from source: UIView) {
        guard let digest = file.sha256, presentedViewController == nil else { return }
        letKeyboardGoForCoveringScreen()
        let model = VideoPlayerModel(transcriptDigest: digest, harness: harness, session: session,
                                     client: client, title: file.displayName, computerName: computerName)
        ChatDocumentReaderController.openVideo(model, title: file.displayName, mime: file.mime ?? "video/*",
                                               from: source, over: self)
    }

    private func presentLocalVideo(_ asset: AVAsset?, title: String, mime: String,
                                   holding file: ChatAttachmentFile? = nil) {
        guard presentedViewController == nil else { return }
        letKeyboardGoForCoveringScreen()
        ChatDocumentReaderController.openVideo(asset, title: title, mime: mime, holding: file, over: self)
    }

    /// Editing replaces the draft, never the library asset. Send still waits for
    /// the same size/type preparation used by a newly selected photo.
    private func replaceComposerPhoto(id: UUID, data: Data) {
        guard let index = stagedAttachments.firstIndex(where: { $0.id == id }) else { return }
        photoPreparationTasks.removeValue(forKey: id)?.cancel()
        stagedAttachments[index].isEdited = true
        stagedAttachments[index].sourceImageData = data
        stagedAttachments[index].preparation = .preparing
        stagedAttachments[index].displayImage = nil
        stagedAttachments[index].preview = nil
        stagedAttachments[index].transcriptThumbnail = nil
        // The saved thumbnail shows the photo before this edit.
        stagedAttachments[index].savedThumbnail = nil
        stagedAttachments[index].isRestored = false
        synchronizePreparedAttachmentCache()
        updateComposer()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await preparePickedPhotoData(
                data, filename: "image.png", id: id, displayGeneratedThumbnail: true)
        }
        photoPreparationTasks[id] = task
    }

    @discardableResult
    func presentImageViewer(
        _ selection: TranscriptImageSelection
    ) -> TranscriptImageViewerViewController? {
        let capturedChrome = view.window.flatMap {
            ConversationNavigationChromeGeometry.captured(by: self, in: $0)
        }
        let viewerSelection = TranscriptImageSelection(
            source: imageSourceForViewer(selection.source),
            sourceView: selection.sourceView,
            navigationChrome: capturedChrome ?? selection.navigationChrome)
        guard presentedViewController == nil,
              let viewer = TranscriptImageViewerViewController(selection: viewerSelection)
        else { return nil }
        // The transcript's own thumbnail stays hidden for as long as the
        // viewer is open, through both transitions, so the image is never on
        // screen twice. It shows again when the viewer has finished closing.
        // The transcript isn't scrolled back to where it was at the tap: the
        // collapse lands on the thumbnail wherever it is when closing starts.
        let identity = selection.source.identity
        collectionController?.hiddenImageIdentity = identity
        viewer.onDismiss = { [weak self] in
            guard let controller = self?.collectionController,
                  controller.hiddenImageIdentity == identity
            else { return }
            controller.hiddenImageIdentity = nil
        }
        letKeyboardGoForCoveringScreen()
        present(viewer, animated: true)
        return viewer
    }

    func imageSourceForViewer(
        _ source: any TranscriptImageSourceProviding
    ) -> any TranscriptImageSourceProviding {
        let photoStore = photoStore
        switch source.identity {
        case .spokenMessage:
            // Nothing is left to load when the row drew the whole file.
            guard let wholeFile = (source as? TranscriptImageSource)?.wholeFile else { return source }
            return TranscriptKeptPhotoSource(source: source, kept: wholeFile, fallback: nil)
        case .diagram, .toolResult:
            return source
        case .attachment(let reference):
            let fromComputer: (any TranscriptImageSourceProviding)? =
                fullImageRefusals.contains(reference) ? nil
                : TranscriptAttachmentFullImageSource(
                    source: source,
                    harness: harness,
                    session: session,
                    reference: reference,
                    client: client,
                    recordRefusal: { [weak self] in
                        self?.fullImageRefusals.insert(reference)
                    })
            // A photo this phone sent opens from the phone's own copy; the
            // computer is asked only when that copy is gone.
            if let key = source.keptPhotoKey {
                return TranscriptKeptPhotoSource(source: source,
                    kept: { await photoStore.bytes(message: key.message, index: key.index) },
                    fallback: fromComputer)
            }
            return TranscriptKeptPhotoSource(source: source, kept: { nil }, fallback: fromComputer)
        case let .localSent(messageID, attachmentIndex):
            // Not yet in the conversation, so the computer can't be asked for
            // it; the phone's copy is the only full-size one.
            let readiness = sentPhotoReadiness[messageID]
            return TranscriptKeptPhotoSource(
                source: source,
                kept: {
                    await readiness?.wait()
                    guard !Task.isCancelled else { return nil }
                    return await photoStore.bytes(message: messageID, index: attachmentIndex)
                },
                fallback: nil)
        case let .localTurn(messageID, previewIndex):
            let key = source.keptPhotoKey ?? SentPhotoKey(message: messageID, index: previewIndex)
            return TranscriptKeptPhotoSource(source: source,
                kept: { await photoStore.bytes(message: key.message, index: key.index) }, fallback: nil)
        }
    }

    func openAttachmentSource(_ source: ComposerAttachmentSource) {
        rememberComposerFocusForAttachmentFlow()
        switch source {
        case .photos:
            presentPhotoSource()
        case .files:
            presentFileImporter()
        }
    }

    /// Opens the composer's own photo grid when the library may be read, and
    /// the system picker otherwise.
    ///
    /// Permission is asked for only the first time, when it has never been
    /// answered. A refusal, or access restricted by the device's owner, opens
    /// the system picker straight away and is never asked about again: the
    /// system picker runs outside this app and needs no permission, so the
    /// reader can always reach a photo.
    func presentPhotoSource() {
        switch PhotoLibraryRoute(photoLibraryAuthorization.status()) {
        case .grid:
            presentPhotoGrid()
        case .systemPicker:
            presentPhotoPicker()
        case .askFirst:
            let authorization = photoLibraryAuthorization
            Task { @MainActor [weak self] in
                let answer = await authorization.request()
                guard let self else { return }
                if PhotoLibraryRoute(answer) == .grid {
                    presentPhotoGrid()
                } else {
                    presentPhotoPicker()
                }
            }
        }
    }

    /// Shows the photo grid as a card over the lower part of the screen.
    ///
    /// The composer and the keyboard leave while it is up, as they do for the
    /// system picker: the grid covers where they sit. Every way out of the
    /// grid brings them back with the field focused, ready for a caption.
    func presentPhotoGrid() {
        guard presentedViewController == nil else { return }
        let grid = PhotoGridViewController(
            library: makePhotoGridLibrary(),
            capacity: attachmentCapacity(for: "image/selected"),
            maximumPhotos: composerAttachmentLimits.maxImages,
            fullMessage: composerAttachmentLimits.fullMessage(for: "image/selected"))
        let close: () -> Void = { [weak self, weak grid] in
            guard let self, let grid else { return }
            closePhotoGrid(grid)
        }
        grid.onBack = close
        grid.transitioning.onTapOutside = close
        grid.onAllPhotos = { [weak self, weak grid] in
            guard let self, let grid else { return }
            shouldRestoreComposerFocusAfterAttachmentFlow = true
            grid.dismiss(animated: true) { [weak self] in
                self?.presentPhotoPicker()
            }
        }
        grid.onAdd = { [weak self, weak grid] picks in
            guard let self, let grid else { return }
            // Staged before the grid starts to leave, so the thumbnails are in
            // the composer on the first frame it is visible again.
            stageGridPhotos(picks)
            closePhotoGrid(grid)
        }
        // While the app may see only some photos, the grid offers the system's
        // sheet for choosing them (see `PhotoGridViewController.onChoosePhotos`).
        if photoLibraryAuthorization.status() == .limited {
            let authorization = photoLibraryAuthorization
            grid.onChoosePhotos = { [weak grid] in
                guard let grid else { return }
                Task { @MainActor in
                    await authorization.chooseLimitedPhotos(from: grid)
                    grid.libraryDidChange()
                }
            }
        }
        grid.modalPresentationStyle = .custom
        grid.transitioningDelegate = grid.transitioning
        // The keyboard goes while the grid is up: it is drawn above every
        // screen, so it would cover the card.
        if composerField.isFirstResponder { composerField.resignFirstResponder() }
        present(grid, animated: true)
    }

    /// The grid on screen, if any. Exposed for tests.
    var presentedPhotoGrid: PhotoGridViewController? {
        presentedViewController as? PhotoGridViewController
    }

    private func closePhotoGrid(_ grid: PhotoGridViewController) {
        shouldRestoreComposerFocusAfterAttachmentFlow = true
        grid.dismiss(animated: true)
        // Focus is taken back as the card starts to leave rather than after it
        // has gone, so the keyboard and the composer rise while it goes.
        restoreComposerFocusAfterAttachmentFlow()
    }

    static func attachmentPickerConfiguration(selectionLimit: Int) -> PHPickerConfiguration {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .any(of: [.images, .videos])
        configuration.preferredAssetRepresentationMode = .current
        configuration.selectionLimit = selectionLimit
        return configuration
    }

    private func presentPhotoPicker() {
        resignComposerForFullScreenAttachmentPicker()
        let capacity = attachmentCapacity(for: "image/selected") + attachmentCapacity(for: "video/quicktime")
        guard capacity > 0 else {
            sendError = composerAttachmentLimits.fullMessage(for: "image/selected")
            updateComposerBanner()
            restoreComposerFocusAfterAttachmentFlow()
            return
        }
        let configuration = Self.attachmentPickerConfiguration(selectionLimit: capacity)
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func presentFileImporter() {
        resignComposerForFullScreenAttachmentPicker()
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.item],
            asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
    }

    func rememberComposerFocusForAttachmentFlow() {
        shouldRestoreComposerFocusAfterAttachmentFlow = composerIsFocused
    }

    /// Gives a full-screen picker a real responder transition. Some presentations
    /// detach the keyboard while leaving the text view reporting first responder;
    /// explicitly resigning means the post-dismissal request cannot be a no-op.
    func resignComposerForFullScreenAttachmentPicker() {
        if shouldRestoreComposerFocusAfterAttachmentFlow {
            composerField.resignFirstResponder()
        }
    }

    /// Gives the field its focus back, if it had focus, once the photo grid or
    /// a system picker has gone. The bar stands in this page, so it is on
    /// screen whenever the page is, and the field in it can take focus
    /// directly.
    func restoreComposerFocusAfterAttachmentFlow() {
        let shouldRestore = shouldRestoreComposerFocusAfterAttachmentFlow
        shouldRestoreComposerFocusAfterAttachmentFlow = false
        if shouldRestore, composerField.isEditable {
            composerField.becomeFirstResponder()
        }
        // Presentation can resign the field without another layout pass. Reading
        // the responder now keeps the bar's appearance aligned even when no focus
        // is being restored.
        updateComposer()
    }

    // MARK: Staging

    func canPasteImage(of type: UTType) -> Bool {
        guard attachmentCapacity(for: "image/selected") > 0,
              canStageFiles,
              type.conforms(to: .image)
        else { return false }
        return AttachmentPreparer.canPrepareImage(for: composerAttachmentCapability)
    }

    /// Sends pasted image bytes into the picked-photo pipeline after applying the
    /// same session and message limits that decide whether Paste is offered.
    /// Nil bytes mean the pasteboard advertised the type but could not supply it;
    /// that is reported as an unreadable photo, not staged as an empty one.
    func stagePastedImage(_ data: Data?, type: UTType) {
        let capability = composerAttachmentCapability
        let describedMime = type.preferredMIMEType ?? type.identifier
        let refusal: AttachmentRefusal?
        if attachmentCapacity(for: "image/selected") == 0 {
            refusal = .allowanceFull(composerAttachmentLimits.fullMessage(for: "image/selected"))
        } else if !canStageFiles || !capability.isOffered {
            refusal = .notSupported
        } else if !type.conforms(to: .image) {
            refusal = .wrongType(describedMime)
        } else if !AttachmentPreparer.canPrepareImage(for: capability) {
            refusal = .wrongType(describedMime)
        } else {
            refusal = nil
        }

        guard let refusal else {
            guard let data else {
                sendError = String(localized: .Projects.chatPhotoUnread)
                updateComposer()
                refreshScreen()
                return
            }
            let filename = "image." + (type.preferredFilenameExtension ?? "img")
            stagePickedPhotoData(data, filename: filename)
            return
        }
        sendError = refusal.message
        updateComposer()
        refreshScreen()
        Task {
            await AttachmentRefusalLog.shared.record(
                refusal, mime: describedMime,
                acceptedTypes: capability.acceptedMimeTypes)
        }
    }

    /// Inserts every selected photo before asking an item provider for any bytes.
    /// Preview and full-data requests then update or settle those same staged ids
    /// independently, so one slow/iCloud-backed result cannot delay another chip.
    private func stagePickedPhotos(_ results: [PHPickerResult]) {
        stagePickedProviders(results.map { ($0.itemProvider, $0.assetIdentifier) })
    }

    /// Inserts placeholders for picked providers as one synchronous operation, then
    /// starts the provider work only after the tray reflects the whole selection.
    func stagePickedPhotoProviders(_ providers: [NSItemProvider]) {
        stagePickedProviders(providers.map { ($0, nil) })
    }

    private func stagePickedProviders(_ providers: [(NSItemProvider, String?)]) {
        sendError = nil
        updateComposerBanner()
        var work: [(provider: NSItemProvider, identifier: String?, videoType: UTType?, stage: StagedComposerAttachment)] = []
        for (provider, identifier) in providers {
            let videoTypes = provider.registeredTypeIdentifiers.compactMap { UTType($0) }.filter { $0.conforms(to: .movie) }
            let videoType = videoTypes.first { $0.preferredMIMEType?.hasPrefix("video/") == true } ?? videoTypes.first
            let mime = videoType == nil ? "image/selected" : "video/quicktime"
            guard attachmentCapacity(for: mime) > 0 else {
                sendError = composerAttachmentLimits.fullMessage(for: mime)
                continue
            }
            let stage = StagedComposerAttachment(
                provisionalFilename: provider.suggestedName ?? (videoType == nil ? "image.png" : "video.mov"),
                isPhoto: videoType == nil)
            stagedAttachments.append(stage)
            work.append((provider, identifier, videoType, stage))
        }
        updateComposer()
        refreshScreen()

        for item in work {
            let provider = item.provider
            let id = item.stage.id
            let task = Task { @MainActor [weak self, provider] in
                guard let self else { return }
                if let type = item.videoType {
                    await preparePickedVideo(from: provider, type: type, identifier: item.identifier, stage: item.stage)
                    return
                }
                guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
                      let loaded = await loadPickedPhotoFile(from: provider, id: id)
                else {
                    finishPickedPhotoDataLoadFailure(id: id)
                    return
                }
                guard !Task.isCancelled else { return }
                await preparePickedPhotoData(
                    loaded.data, filename: item.stage.provisionalFilename, id: id,
                    displayGeneratedThumbnail: !loaded.thumbnailIsSharp)
            }
            photoPreparationTasks[id] = task
        }
    }

    private func preparePickedVideo(from provider: NSItemProvider, type: UTType, identifier: String?,
                                    stage: StagedComposerAttachment) async {
        do {
            let loaded: (ChatAttachmentFile, String, String) = try await withCheckedThrowingContinuation { continuation in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                    guard let url else {
                        continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                        return
                    }
                    do {
                        // Photos revokes this URL as soon as its callback returns.
                        let file = try StagedFiles.standard.copy(from: url)
                        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                            ?? type.preferredMIMEType ?? "video/quicktime"
                        let suggested = stage.provisionalFilename
                        let name = (suggested as NSString).pathExtension.isEmpty && !url.pathExtension.isEmpty
                            ? suggested + "." + url.pathExtension : suggested
                        continuation.resume(returning: (file, name, mime))
                    } catch { continuation.resume(throwing: error) }
                }
            }
            var prepared = MessageAttachment(mime: loaded.2, filename: loaded.1, file: loaded.0)
            let poster = await ChatLibraryVideo.poster(at: loaded.0.url, assetIdentifier: identifier)
            prepared.libraryVideo = poster.video
            guard !Task.isCancelled, let stages = preparationStages(holding: stage.id) else { return }
            photoPreparationTasks[stage.id] = nil
            if let message = fileBudgetMessage(adding: prepared, to: stages) {
                failPhotoPreparation(id: stage.id, message: message)
                return
            }
            updatePreparationStage(id: stage.id) {
                $0.preview = poster.image
                $0.transcriptThumbnail = poster.image
                $0.preparation = .ready(prepared)
            }
            synchronizePreparedAttachmentCache()
            updateComposer()
            refreshScreen()
        } catch {
            guard !Task.isCancelled else { return }
            photoPreparationTasks[stage.id] = nil
            failPhotoPreparation(id: stage.id, message: (error as? ChatAttachmentFile.Refusal)?.localizedDescription
                                 ?? String(localized: .Projects.chatFileUnread(file: stage.filename)))
        }
    }

    /// Stages photos chosen in the composer's grid, drawing each thumbnail from
    /// the image the grid's cell already holds.
    ///
    /// Nothing is loaded or decoded before the thumbnails are in the composer,
    /// so they appear in the same turn as this call. The full-resolution bytes
    /// are read afterwards and go through the same preparation as a
    /// system-picker result; network dispatch waits for that preparation.
    func stageGridPhotos(_ picks: [PhotoGridPick]) {
        sendError = nil
        let remaining = attachmentCapacity(for: "image/selected")
        if picks.count > remaining {
            sendError = composerAttachmentLimits.fullMessage(for: "image/selected")
        }
        let work = picks.prefix(remaining).map { pick in
            (pick: pick, staged: StagedComposerAttachment(
                provisionalFilename: "image.jpg", displayImage: pick.image))
        }
        stagedAttachments.append(contentsOf: work.map(\.staged))
        updateComposer()
        refreshScreen()

        for item in work {
            let id = item.staged.id
            let pick = item.pick
            // The cell's quick stand-in is blurry, so a pick made before the
            // sharp image arrived is redrawn from the prepared thumbnail.
            let needsSharperThumbnail = pick.image == nil || pick.isDegraded
            let task = Task { @MainActor [weak self] in
                let full = await pick.loadFullImage()
                guard let self, !Task.isCancelled else { return }
                guard let full else {
                    finishPickedPhotoDataLoadFailure(id: id)
                    return
                }
                await preparePickedPhotoData(
                    full.data, filename: full.filename, id: id,
                    displayGeneratedThumbnail: needsSharperThumbnail,
                    libraryReference: full.libraryReference)
            }
            photoPreparationTasks[id] = task
        }
    }

    /// A picked photo's bytes, and whether the thumbnail already shown for it
    /// is sharp enough to keep.
    private struct PickedPhotoFile: Sendable {
        let data: Data
        let thumbnailIsSharp: Bool
    }

    /// Reads a system-picker result through its file representation, showing a
    /// thumbnail for it before the full bytes are read.
    ///
    /// The thumbnail comes from `CGImageSourceCreateThumbnailAtIndex` on the
    /// file, which uses the small image a camera embeds in the file when there
    /// is one, so it costs a fraction of decoding the photo. It is on screen
    /// while the bytes are still being read and long before they are prepared.
    private func loadPickedPhotoFile(
        from provider: NSItemProvider, id: UUID
    ) async -> PickedPhotoFile? {
        let imageIdentifiers = provider.registeredTypeIdentifiers.filter {
            UTType($0)?.conforms(to: .image) == true
        }
        let identifier = imageIdentifiers.first {
            UTType($0)?.preferredMIMEType != nil
        } ?? imageIdentifiers.first ?? UTType.image.identifier
        #if DEBUG
        // The load is a round trip to whichever process holds the bytes
        // (Photos, for a pick). When a test that waits on it times out, nothing
        // in this process has failed to read; the elapsed time is the fact that
        // separates a slow daemon from a callback that never came.
        let startedAt = CFAbsoluteTimeGetCurrent()
        defer {
            NSLog("photo-load %@ took %.0f ms", identifier,
                  (CFAbsoluteTimeGetCurrent() - startedAt) * 1000)
        }
        #endif
        let sharpPixels = ComposerMetrics.photoThumbnailSide * max(1, traitCollection.displayScale)
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) {
                [weak self] url, _ in
                // The file exists only until this handler returns, so both
                // reads happen here.
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let thumbnail = AttachmentPreparer.quickThumbnail(
                    at: url, maxPixelSize: sharpPixels)
                if let thumbnail {
                    Task { @MainActor [weak self] in
                        self?.showPickedPhotoThumbnail(thumbnail, id: id)
                    }
                }
                let data = try? Data(contentsOf: url)
                let sharp = thumbnail.map {
                    min($0.size.width, $0.size.height) * $0.scale >= sharpPixels - 1
                } ?? false
                continuation.resume(returning: data.map {
                    PickedPhotoFile(data: $0, thumbnailIsSharp: sharp)
                })
            }
        }
    }

    /// Puts a quick thumbnail in the composer, unless one is already there.
    private func showPickedPhotoThumbnail(_ image: UIImage, id: UUID) {
        guard let stage = preparationStages(holding: id)?.first(where: { $0.id == id }),
              stage.displayImage == nil,
              stage.preview == nil
        else { return }
        updatePreparationStage(id: id) { $0.displayImage = image }
        updateComposer()
        refreshScreen()
    }

    /// Replaces the composer's thumbnail with the prepared one, which is also
    /// the copy kept with the sent message.
    private func applyPickedPhotoPreview(_ preview: Data, id: UUID) {
        let isStaged = updatePreparationStage(id: id) {
            $0.preview = preview
            $0.transcriptThumbnail = preview
            // The preview is sharper than the picture it replaces, so the tile
            // decodes it instead.
            $0.displayImage = nil
        }
        guard isStaged else { return }
        updateComposer()
        refreshScreen()
    }

    private func finishPickedPhotoDataLoadFailure(id: UUID) {
        photoPreparationTasks[id] = nil
        failPhotoPreparation(id: id, message: String(localized: .Projects.chatPhotoUnread))
    }

    private func failPhotoPreparation(id: UUID, message: String) {
        if let index = submittingAttachmentStages?.firstIndex(where: { $0.id == id }) {
            submittingAttachmentStages?[index].preparation = .failed
        } else if let index = stagedAttachments.firstIndex(where: { $0.id == id }) {
            stagedAttachments.remove(at: index)
        } else {
            return
        }
        synchronizePreparedAttachmentCache()
        if sendError == nil { sendError = message }
        updateComposer()
        refreshScreen()
    }

    /// Test/support entry point for bytes that do not come from an item provider.
    /// The placeholder is still inserted first; deriving a display thumbnail happens
    /// in detached work so this path cannot decode a full-resolution image on UIKit's
    /// actor.
    @discardableResult
    func stagePickedPhotoData(
        _ data: Data,
        filename: String = "image.png"
    ) -> String? {
        guard attachmentCapacity(for: "image/selected") > 0 else {
            return composerAttachmentLimits.fullMessage(for: "image/selected")
        }

        let staged = StagedComposerAttachment(provisionalFilename: filename)
        stagedAttachments.append(staged)
        updateComposer()
        refreshScreen()

        let id = staged.id
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await preparePickedPhotoData(
                data, filename: filename, id: id, displayGeneratedThumbnail: true)
        }
        photoPreparationTasks[id] = task
        return nil
    }

    private func preparePickedPhotoData(
        _ data: Data,
        filename: String,
        id: UUID,
        displayGeneratedThumbnail: Bool,
        libraryReference: SentPhotoLibraryReference? = nil
    ) async {
        guard updatePreparationStage(id: id, { $0.sourceImageData = data }) else { return }
        updateComposer()
        let capability = composerAttachmentCapability
        let preparation = photoPreparation
        let thumbnailTask = Task.detached(priority: .utility) {
            AttachmentPreparer.thumbnail(for: data, mime: "image/selected")
        }
        async let prepared = preparation(data, filename, capability)
        let generatedThumbnail = await thumbnailTask.value
        if displayGeneratedThumbnail, let generatedThumbnail {
            applyPickedPhotoPreview(generatedThumbnail, id: id)
        }
        var result = await prepared
        result?.libraryReference = libraryReference
        guard !Task.isCancelled else { return }
        await finishPhotoPreparation(
            id: id, prepared: result, transcriptThumbnail: generatedThumbnail)
    }

    /// Settles only an id that is still staged, so a late preparation cannot
    /// recreate a chip the reader removed while its bytes were being made.
    private func finishPhotoPreparation(
        id: UUID,
        prepared: MessageAttachment?,
        transcriptThumbnail: Data?
    ) async {
        defer { if !Task.isCancelled { photoPreparationTasks[id] = nil } }
        guard preparationStages(holding: id) != nil else { return }
        guard let prepared else {
            failPhotoPreparation(id: id, message: String(localized: .Projects.chatPhotoTooLarge))
            return
        }

        if let refusal = AttachmentPolicy.refusal(
            for: prepared,
            capability: composerAttachmentCapability
        ) {
            failPhotoPreparation(id: id, message: refusal.message)
            await AttachmentRefusalLog.shared.record(
                refusal, mime: prepared.mime,
                acceptedTypes: composerAttachmentCapability.acceptedMimeTypes)
            return
        }

        let backed: MessageAttachment
        do { backed = try await Task.detached(priority: .userInitiated) { try StagedFiles.standard.keep(prepared) }.value }
        catch {
            guard !Task.isCancelled else { return }
            failPhotoPreparation(id: id, message: (error as? ChatAttachmentFile.Refusal)?.localizedDescription
                                 ?? String(localized: .Projects.chatPhotoUnread))
            return
        }
        guard !Task.isCancelled else { return }
        let isStaged = updatePreparationStage(id: id) {
            if $0.transcriptThumbnail == nil { $0.transcriptThumbnail = transcriptThumbnail }
            $0.preparation = .ready(backed)
        }
        guard isStaged else { return }
        synchronizePreparedAttachmentCache()
        updateComposer()
        refreshScreen()
    }

    func removeStagedAttachment(id: UUID) {
        photoPreparationTasks.removeValue(forKey: id)?.cancel()
        stagedAttachments.removeAll { $0.id == id }
        synchronizePreparedAttachmentCache()
        updateComposer()
        refreshScreen()
    }

    func synchronizePreparedAttachmentCache() {
        compositions.setStagedAttachments(
            stagedAttachments, for: session, on: client.computerID)
        if let submittingAttachmentStages { compositions.updateSending(submittingAttachmentStages) }
    }

    // MARK: Attachments from an earlier run of the app

    /// Says that a photo or file of the saved draft is gone. The home screen
    /// first builds a chat before its route is known and then builds it again,
    /// so only a chat that can attach files marks this as said. Otherwise the
    /// notice would go away with the first one.
    func showLostAttachmentNotice() {
        guard compositions.hasLostAttachments(for: session, on: client.computerID) else { return }
        sendError = String(localized: .Projects.chatAttachmentLost)
        guard sessionRoute != nil else { return }
        compositions.forgetLostAttachments(for: session, on: client.computerID)
    }

    /// Fills in the thumbnails of restored photos and videos, which are read
    /// off the main thread so that they don't hold up the opening of the chat.
    func loadRestoredThumbnails() {
        let waiting = stagedAttachments.filter { $0.isRestored && $0.isMediaTile && $0.transcriptThumbnail == nil }
        guard !waiting.isEmpty else { return }
        Task { @MainActor [weak self] in
            for stage in waiting {
                guard let thumbnail = await stage.thumbnailData() else { continue }
                guard let self else { return }
                updatePreparationStage(id: stage.id) {
                    // The person may have edited the photo meanwhile.
                    guard $0.isRestored else { return }
                    $0.preview = thumbnail
                    $0.transcriptThumbnail = thumbnail
                }
                synchronizePreparedAttachmentCache()
                updateComposer()
            }
        }
    }

    /// Waits for the captured chips, including ones now represented by a bubble.
    /// No transport is attempted unless every selected file has prepared bytes.
    func attachmentsReadyForSend() async -> [MessageAttachment]? {
        let selectedIDs = (submittingAttachmentStages ?? stagedAttachments).map(\.id)
        for id in selectedIDs {
            if let task = photoPreparationTasks[id] { await task.value }
        }

        let selected = selectedIDs.compactMap { id in
            (submittingAttachmentStages ?? stagedAttachments).first(where: { $0.id == id })
        }
        guard selected.count == selectedIDs.count,
              selected.allSatisfy({ $0.preparedAttachment != nil })
        else {
            if sendError == nil {
                sendError = String(localized: .Projects.chatPhotoUnfinished)
            }
            updateComposer()
            updateComposerBanner()
            return nil
        }
        return selected.compactMap(\.preparedAttachment)
    }

    /// Builds local sent-message descriptions without decoding attachment bytes on
    /// the main actor. A provider preview normally supplies the thumbnail; attachments
    /// restored from a saved composition may lack one, so the fallback derives it
    /// off the main actor.
    func sentAttachmentRecords(
        for stages: [StagedComposerAttachment]
    ) async -> [SentAttachment] {
        var records: [SentAttachment] = []
        records.reserveCapacity(stages.count)
        for staged in stages {
            guard let attachment = staged.preparedAttachment else { continue }
            records.append(SentAttachment(attachment, thumbnail: await staged.thumbnailData()))
        }
        return records
    }

    /// Reads picked documents and stages the ones this session accepts.
    ///
    /// Each file is read and judged on its own: one refusal should cost the reader
    /// that file, not the whole selection. The bytes are passed through unchanged,
    /// so what the host receives is what was picked.
    func stageFiles(_ urls: [URL]) async {
        let capability = composerAttachmentCapability
        for url in urls {
            let mime = UTType(filenameExtension: url.pathExtension)
                .flatMap(\.preferredMIMEType) ?? "application/octet-stream"
            do {
                let file = try await Task.detached(priority: .utility) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try StagedFiles.standard.copy(from: url)
                }.value
                let attachment = MessageAttachment.pickedDocument(mime: mime, filename: url.lastPathComponent, file: file)
                if let refusal = AttachmentPolicy.refusal(for: attachment, capability: capability) {
                    sendError = refusal.message
                    await AttachmentRefusalLog.shared.record(
                        refusal, mime: mime, acceptedTypes: capability.acceptedMimeTypes)
                    continue
                }
                guard attachmentCapacity(for: attachment.allowanceMIME) > 0 else {
                    sendError = composerAttachmentLimits.fullMessage(for: attachment.allowanceMIME)
                    continue
                }
                if let message = fileBudgetMessage(adding: attachment, to: stagedAttachments) {
                    sendError = message
                    continue
                }
                stagedAttachments.append(StagedComposerAttachment(attachment: attachment))
                synchronizePreparedAttachmentCache()
            } catch {
                sendError = (error as? ChatAttachmentFile.Refusal)?.localizedDescription
                    ?? String(localized: .Projects.chatFileUnread(file: url.lastPathComponent))
            }
        }
        updateComposer()
        refreshScreen()
    }
}

extension AlfonChatViewController: UIDropInteractionDelegate {
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        !isReadOnly && attachOffered
            && session.items.contains { Self.isDroppedPhoto($0.itemProvider) || Self.isDroppedFile($0.itemProvider) }
    }

    func dropInteraction(
        _ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession
    ) -> UIDropProposal {
        UIDropProposal(operation: dropInteraction(interaction, canHandle: session) ? .copy : .cancel)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        stageDroppedProviders(session.items.map(\.itemProvider))
    }

    private static func isDroppedPhoto(_ provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    }

    private static func isDroppedFile(_ provider: NSItemProvider) -> Bool {
        guard !isDroppedPhoto(provider) else { return false }
        // A file URL also distinguishes a text file from a dragged text
        // selection. Content-only providers need their concrete data type.
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) { return true }
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        guard !types.contains(where: { $0.conforms(to: .text) }),
              !types.contains(where: { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) })
        else { return false }
        return types.contains {
            $0.conforms(to: .data) && !$0.conforms(to: .text) && !$0.conforms(to: .url)
        }
    }

    /// A dropped picture enters at the system photo picker's provider entry
    /// point, so its placeholder, preparation, resizing and count limit are the
    /// picker's. Other files finish at the Files picker's URL entry point.
    func stageDroppedProviders(_ providers: [NSItemProvider]) {
        let photos = providers.filter(Self.isDroppedPhoto)
        if !photos.isEmpty { stagePickedPhotoProviders(photos) }
        let files = providers.filter(Self.isDroppedFile)
        guard !files.isEmpty else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            var urls: [URL] = []
            var temporaryDirectories: [URL] = []
            for provider in files {
                if let dropped = await Self.loadDroppedFile(from: provider) {
                    urls.append(dropped.url)
                    temporaryDirectories.append(dropped.directory)
                } else {
                    sendError = String(localized: .Projects.chatFileUnread(file: provider.suggestedName))
                }
            }
            await stageFiles(urls)
            // stageFiles has copied every staged URL into a file of its own,
            // so the provider copies are no longer needed by the attachments.
            for directory in temporaryDirectories {
                try? FileManager.default.removeItem(at: directory)
            }
            updateComposer()
            refreshScreen()
        }
    }

    /// A file representation is valid only for the duration of its callback.
    /// Copy it before leaving that callback rather than retaining another app's
    /// sandbox URL. The Files pipeline makes its own draft copy before the
    /// temporary directory is removed.
    private static func loadDroppedFile(
        from provider: NSItemProvider
    ) async -> (url: URL, directory: URL)? {
        let identifier = provider.registeredTypeIdentifiers.first { raw in
            guard let type = UTType(raw) else { return false }
            return type != .fileURL && type != .url
        } ?? UTType.data.identifier
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: nil)
                    return
                }
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("composer-drop-\(UUID().uuidString)", isDirectory: true)
                let name = URL(fileURLWithPath: provider.suggestedName ?? url.lastPathComponent)
                    .lastPathComponent
                let destination = directory.appendingPathComponent(name)
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: (destination, directory))
                } catch {
                    try? FileManager.default.removeItem(at: directory)
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

extension AlfonChatViewController: PHPickerViewControllerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        if !results.isEmpty { stagePickedPhotos(results) }
        picker.dismiss(animated: true) { [weak self] in
            self?.restoreComposerFocusAfterAttachmentFlow()
        }
    }
}

extension AlfonChatViewController: UIDocumentPickerDelegate {
    func documentPicker(
        _ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]
    ) {
        controller.dismiss(animated: true) { [weak self] in
            guard let self else { return }
            restoreComposerFocusAfterAttachmentFlow()
            guard !urls.isEmpty else { return }
            Task { await stageFiles(urls) }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        controller.dismiss(animated: true) { [weak self] in
            self?.restoreComposerFocusAfterAttachmentFlow()
        }
    }
}
