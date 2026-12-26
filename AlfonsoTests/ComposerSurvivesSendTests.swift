import Foundation
import ImageIO
import Intents
import PhotosUI
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import Alfonso

extension ProcessPasteboardTests {
    /// The composer still accepts writing after a message send settles.
    @Suite("composer survives send", .serialized)
    struct ComposerSurvivesSendTests {
        private actor FailingAttachmentSender: AlfonChatSender {
            private var availabilityCalls = 0
            private var recheckContinuation: CheckedContinuation<AlfonChatAvailability, Never>?
            private var recheckWaiters: [CheckedContinuation<Void, Never>] = []
            private(set) var sentAttachmentCount = 0

            func availability() async -> AlfonChatAvailability {
                availabilityCalls += 1
                guard availabilityCalls > 1 else { return .available }
                return await withCheckedContinuation { continuation in
                    recheckContinuation = continuation
                    let waiters = recheckWaiters
                    recheckWaiters.removeAll()
                    waiters.forEach { $0.resume() }
                }
            }

            func send(
                _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
            ) async throws -> EnqueueMessageOutcome {
                sentAttachmentCount = attachments.count
                throw ManagementCallError(
                    message: "session.enqueue_user_message: invalid_request: text or attachment was refused",
                    code: "invalid_request")
            }

            func waitForAvailabilityRecheck() async {
                guard availabilityCalls < 2 else { return }
                await withCheckedContinuation { continuation in
                    recheckWaiters.append(continuation)
                }
            }

            func finishAvailabilityRecheck() {
                recheckContinuation?.resume(returning: .available)
                recheckContinuation = nil
            }
        }

        private actor RecordingSender: AlfonChatSender {
            private var sent: [[MessageAttachment]] = []
            private var sendWaiters: [CheckedContinuation<Void, Never>] = []

            func availability() async -> AlfonChatAvailability { .available }

            func send(
                _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
            ) async throws -> EnqueueMessageOutcome {
                sent.append(attachments)
                let waiters = sendWaiters
                sendWaiters.removeAll()
                waiters.forEach { $0.resume() }
                return .delivered
            }

            func waitForSend() async {
                guard sent.isEmpty else { return }
                await withCheckedContinuation { sendWaiters.append($0) }
            }

            var sendCount: Int { sent.count }
            var lastAttachments: [MessageAttachment] { sent.last ?? [] }
        }

        private actor PreparationGate {
            private var continuation: CheckedContinuation<MessageAttachment?, Never>?
            private var started = false
            private var startWaiters: [CheckedContinuation<Void, Never>] = []

            func prepare() async -> MessageAttachment? {
                started = true
                let waiters = startWaiters
                startWaiters.removeAll()
                waiters.forEach { $0.resume() }
                return await withCheckedContinuation { continuation = $0 }
            }

            func waitUntilStarted() async {
                guard !started else { return }
                await withCheckedContinuation { startWaiters.append($0) }
            }

            var hasStarted: Bool { started }

            func finish(with attachment: MessageAttachment?) {
                continuation?.resume(returning: attachment)
                continuation = nil
            }
        }

        private actor TranscriptClient: ManagementClient {
            let acceptedMimeTypes: [String]

            init(acceptedMimeTypes: [String] = ["image/jpeg"]) { self.acceptedMimeTypes = acceptedMimeTypes }

            func call(method: String, params: [String: any Sendable]) async throws -> Data {
                try JSONSerialization.data(withJSONObject: [
                    "messages": [[String: Any]](),
                    "emptyReason": "empty",
                    "acceptsAttachments": true,
                    "acceptedMimeTypes": acceptedMimeTypes,
                ])
            }

            func isOperationAvailable(_ method: String) async -> Bool { true }
        }

        /// An item provider whose registered bytes remain unavailable until a test
        /// explicitly releases them.
        private final class SuspendedPhotoRepresentation: @unchecked Sendable {
            let provider = NSItemProvider()
            private let lock = NSLock()
            private var completions: [(Data?, Error?) -> Void] = []

            init() {
                provider.registerDataRepresentation(
                    forTypeIdentifier: UTType.image.identifier,
                    visibility: .all
                ) { [weak self] completion in
                    self?.lock.withLock { self?.completions.append(completion) }
                    return Progress(totalUnitCount: 1)
                }
            }

            var wasRequested: Bool {
                lock.withLock { !completions.isEmpty }
            }

            func finish(with data: Data?) {
                let pending = lock.withLock {
                    let pending = completions
                    completions.removeAll()
                    return pending
                }
                pending.forEach { $0(data, nil) }
            }
        }

        @MainActor
        private final class ImmediateDismissDocumentPicker: UIDocumentPickerViewController {
            private(set) var dismissCalls = 0

            override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
                dismissCalls += 1
                completion?()
            }
        }

        @MainActor
        private struct FailureScreen {
            let window: UIWindow
            let controller: AlfonChatViewController
            let sender: FailingAttachmentSender
            /// The screen's own outbox, so a refused message is never left in the
            /// shared one.
            let outbox: MessageOutbox
            let session: String
            let field: ComposerTextField
            let sendButton: UIButton
            let collectionView: TranscriptCollectionView
            let banner: ComposerBannerView
        }

        @MainActor
        private struct LifecycleScreen {
            let window: UIWindow
            let controller: AlfonChatViewController
            let sender: RecordingSender
            let gate: PreparationGate
            let session: String
            let field: ComposerTextField
            let sendButton: UIButton
            let attachButton: UIButton
            let bar: ScreenComposerContainer
            /// The pasteboard the field reads image items from: private to this
            /// screen, so the simulator's host-sync daemon never rewrites it
            /// under a test that has just placed an item and reads it back.
            let pasteboard: UIPasteboard
        }

        @MainActor
        private func descendant<T: UIView>(
            of type: T.Type, identifiedBy identifier: String, in root: UIView
        ) -> T? {
            if let match = root as? T, match.accessibilityIdentifier == identifier {
                return match
            }
            for child in root.subviews {
                if let match = descendant(of: type, identifiedBy: identifier, in: child) {
                    return match
                }
            }
            return nil
        }

        @MainActor
        private func descendant<T: UIView>(of type: T.Type, in root: UIView) -> T? {
            if let match = root as? T { return match }
            for child in root.subviews {
                if let match = descendant(of: type, in: child) { return match }
            }
            return nil
        }

        @MainActor
        private func descendants<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
            var matches = (root as? T).map { [$0] } ?? []
            for child in root.subviews {
                matches.append(contentsOf: descendants(of: type, in: child))
            }
            return matches
        }

        @MainActor
        private func eventually(_ predicate: @MainActor () async -> Bool) async -> Bool {
            // Ten seconds of wall clock, not an iteration count. Every caller waits
            // for work that WILL finish (image transcoding, preparation hops), so a
            // passing run returns in milliseconds and the budget only shapes failing
            // ones. The old one-second budget converted machine load into flakes:
            // HEIC-to-JPEG transcoding overran it twice in one day when concurrent
            // test suites saturated the CPU, failing runs whose behaviour was
            // correct but slow.
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while ContinuousClock.now < deadline {
                if await predicate() { return true }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return false
        }

        @MainActor
        private func makeFailureScreen(attachmentBytes: Int = 1_048_576) async throws -> FailureScreen {
            let session = "ses_attachment_failure_\(UUID().uuidString)"
            let attachment = MessageAttachment(
                mime: "image/jpeg", filename: "large.jpg", data: Data(count: attachmentBytes))
            ChatCompositionCache.shared.setDraft("caption", for: session)
            ChatCompositionCache.shared.setAttachments([attachment], for: session)

            let sender = FailingAttachmentSender()
            let outbox = MessageOutbox(retryInterval: .seconds(3600))
            let rows = (1...14).map { message -> ChatListSample in
                let text = "Transcript row \(message) remains readable above the composer."
                return message.isMultiple(of: 3) ? .person(text, message: message) : .passage(text, message: message)
            }
            let controller = AlfonChatViewController(
                agentLabel: "Test agent", session: session, sender: sender,
                client: ChatListHost(chat: ChatListComputer(rows + [.chat(isWorking: false)]), other: TranscriptClient()),
                harness: ConversationHarness.chat, levelWiring: .fixture(),
                store: SentMessageStore(
                    directory: FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString)),
                outbox: outbox)
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                "no window scene to attach the composer fixture to")
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.loadViewIfNeeded()
            controller.viewDidAppear(false)
            controller.view.layoutIfNeeded()

            let ready = await eventually {
                guard let field = descendant(
                    of: ComposerTextField.self, identifiedBy: "message-composer-field", in: controller.composerSearchRoot),
                      let send = descendant(
                        of: UIButton.self, identifiedBy: "message-composer-send", in: controller.composerSearchRoot),
                      let attach = descendant(
                        of: UIButton.self, identifiedBy: "message-composer-attach", in: controller.composerSearchRoot),
                      let collectionView = descendant(of: TranscriptCollectionView.self, in: window)
                else { return false }
                return field.isEditable && send.isEnabled && attach.isEnabled && !attach.isHidden
                    && !collectionView.isHidden
            }
            #expect(ready, "the fixture conversation never made its composer ready")
            let field = try #require(descendant(
                of: ComposerTextField.self, identifiedBy: "message-composer-field", in: controller.composerSearchRoot))
            let sendButton = try #require(descendant(
                of: UIButton.self, identifiedBy: "message-composer-send", in: controller.composerSearchRoot))
            let collectionView = try #require(descendant(of: TranscriptCollectionView.self, in: window))
            let banner = try #require(descendant(of: ComposerBannerView.self, in: window))
            return FailureScreen(
                window: window, controller: controller, sender: sender, outbox: outbox,
                session: session, field: field, sendButton: sendButton,
                collectionView: collectionView, banner: banner)
        }

        @MainActor
        private func selectedPhoto() -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(
                size: CGSize(width: 1200, height: 800), format: format
            ).image { context in
                UIColor.systemOrange.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 1200, height: 800))
            }
        }

        @MainActor
        private func selectedPhotoData() -> Data {
            selectedPhoto().pngData() ?? Data()
        }

        @MainActor
        private func selectedPhotoHEICData() throws -> Data {
            let image = selectedPhoto()
            let cgImage = try #require(image.cgImage)
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(
                data, UTType.heic.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, cgImage, nil)
            try #require(CGImageDestinationFinalize(destination))
            return data as Data
        }

        @MainActor
        private func makeLifecycleScreen(
            cachedAttachment: MessageAttachment? = nil,
            acceptedMimeTypes: [String] = ["image/jpeg"],
            computer: String? = nil,
            outbox: MessageOutbox = .shared,
            compositions: ChatCompositionCache = .shared,
            photoPreparation: PhotoAttachmentPreparation? = nil
        ) async throws -> LifecycleScreen {
            let session = "ses_attachment_lifecycle_\(UUID().uuidString)"
            compositions.setDraft("caption", for: session, on: computer)
            if let cachedAttachment {
                ChatCompositionCache.shared.setAttachments([cachedAttachment], for: session)
            }
            let sender = RecordingSender()
            let gate = PreparationGate()
            let preparation: PhotoAttachmentPreparation = photoPreparation
                ?? { _, _, _ in await gate.prepare() }
            let reader = occipitalTestReader(TranscriptClient(acceptedMimeTypes: acceptedMimeTypes))
            let controller = AlfonChatViewController(
                agentLabel: "Test agent", session: session, sender: sender,
                client: SessionRouteClient(base: reader, lifetime: SessionRouteLifetime(), computerID: computer),
                harness: ConversationHarness.chat, levelWiring: .fixture(),
                store: SentMessageStore(directory: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)),
                outbox: outbox, compositions: compositions,
                photoPreparation: preparation, sessionRoute: .occipital)
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                "no window scene to attach the composer fixture to")
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.loadViewIfNeeded()
            // Appearing hands the bar, with the field in it, to the system's
            // keyboard host; until then the field is in no window and cannot
            // take focus.
            controller.viewDidAppear(false)
            window.layoutIfNeeded()

            let ready = await eventually {
                guard let field = descendant(
                    of: ComposerTextField.self, identifiedBy: "message-composer-field", in: controller.composerSearchRoot),
                      let send = descendant(
                        of: UIButton.self, identifiedBy: "message-composer-send", in: controller.composerSearchRoot),
                      let attach = descendant(
                        of: UIButton.self, identifiedBy: "message-composer-attach", in: controller.composerSearchRoot)
                else { return false }
                let attachmentIsReady = acceptedMimeTypes.isEmpty
                    ? attach.isHidden
                    : attach.isEnabled && !attach.isHidden
                // In a window only once the system has taken the bar in.
                return field.isEditable && send.isEnabled && attachmentIsReady
                    && field.window != nil
            }
            #expect(ready, "the lifecycle fixture never made its composer ready")
            let field = try #require(descendant(
                of: ComposerTextField.self, identifiedBy: "message-composer-field", in: controller.composerSearchRoot))
            let sendButton = try #require(descendant(
                of: UIButton.self, identifiedBy: "message-composer-send", in: controller.composerSearchRoot))
            let attachButton = try #require(descendant(
                of: UIButton.self, identifiedBy: "message-composer-attach", in: controller.composerSearchRoot))
            let bar = try #require(descendant(
                of: ScreenComposerContainer.self, identifiedBy: "message-composer-bar", in: controller.composerSearchRoot))
            let pasteboard = try #require(UIPasteboard(
                name: UIPasteboard.Name("io.cortexkit.alfonso.tests.\(session)"), create: true))
            field.pasteboard = pasteboard
            return LifecycleScreen(
                window: window, controller: controller, sender: sender, gate: gate,
                session: session, field: field, sendButton: sendButton,
                attachButton: attachButton, bar: bar,
                pasteboard: pasteboard)
        }

        @MainActor
        private func finish(_ screen: LifecycleScreen) {
            UIPasteboard.remove(withName: screen.pasteboard.name)
            ChatCompositionCache.shared.removeComposition(for: screen.session)
            screen.controller.viewWillDisappear(false)
            screen.window.isHidden = true
            screen.window.rootViewController = nil
        }

        @MainActor
        private func reachBlockedAvailabilityRecheck() async throws -> FailureScreen {
            let screen = try await makeFailureScreen()
            screen.sendButton.sendActions(for: .touchUpInside)
            await screen.sender.waitForAvailabilityRecheck()
            #expect(await screen.sender.sentAttachmentCount == 1,
                    "the forced failure did not exercise the attachment send path")
            return screen
        }

        @MainActor
        private func finish(_ screen: FailureScreen) async {
            await screen.sender.finishAvailabilityRecheck()
            _ = await eventually { screen.field.isEditable }
            screen.outbox.stop()
            ChatCompositionCache.shared.removeComposition(for: screen.session)
            screen.controller.viewWillDisappear(false)
            screen.window.isHidden = true
            screen.window.rootViewController = nil
        }

        @MainActor

        /// The deferred cleanup still clears the flag AND draws the composer.
        ///
        /// Restored after a rewrite of this file replaced it: the behavioural tests
        /// beside it drive the ATTACHMENT failure path, while this covers the plain
        /// send — clearing the flag without a redraw leaves the field carrying the
        /// disabled state it was given mid-send, refusing every tap until the reader
        /// leaves the conversation and returns. The two paths reach the same
        /// deferred block by different routes, so covering one is not covering both.
        @Test func clearingTheInFlightFlagRedrawsTheComposer() throws {
            let source = try AlfonChatSource.read()
            let submit = try #require(source.range(of: "private func completeSubmission(message: String, optimistic: SentMessage) async {"))
            // The function has more than one deferred block; the one that matters
            // is the multi-line block that clears the in-flight flag.
            let flag = try #require(
                source.range(of: "defer {\n", range: submit.upperBound..<source.endIndex))
            let close = try #require(
                source.range(of: "}", range: flag.upperBound..<source.endIndex))
            let body = source[flag.upperBound..<close.lowerBound]

            #expect(body.contains("isSending = false"), """
                the deferred block no longer clears the in-flight flag
                """)
            #expect(body.contains("updateComposer()"), """
                the in-flight flag is cleared without drawing the composer, so the \
                field keeps the disabled state it was given while the send was in \
                flight and refuses every tap afterwards
                """)
        }

        @MainActor
        @Test func anUploadFailureReenablesWritingBeforeAvailabilityRefreshes() async throws {
            let screen = try await reachBlockedAvailabilityRecheck()
            #expect(screen.field.isEditable, """
                the failed upload has settled, but the composer remains disabled while an \
                unrelated availability refresh waits
                """)
            await finish(screen)
        }

        /// A refused message is marked in its row as soon as the refusal comes
        /// back, without waiting for the availability read that follows it.
        @MainActor
        @Test func aRefusalIsMarkedBeforeAvailabilityRefreshes() async throws {
            let screen = try await reachBlockedAvailabilityRecheck()
            let marked = await eventually {
                descendant(
                    of: SendProblemMarkButton.self,
                    identifiedBy: SendProblemMarkButton.accessibilityID,
                    in: screen.window) != nil
            }
            #expect(marked, """
                the refusal is known but its message is not marked until a second \
                network request finishes
                """)
            await finish(screen)
        }

        /// Folding in a multi-line error moves the collection by the banner's exact
        /// realized height and the stack spacing that the overlay paints above it.
        ///
        /// The banner carries what the phone refuses before sending: here a file
        /// over the size limit, whose notice takes two lines.
        @MainActor
        @Test func amultilineSendErrorAddsItsRealizedHeightToCollectionClearance() async throws {
            let screen = try await makeFailureScreen(
                attachmentBytes: AttachmentPolicy.maximumBytes + 1_048_576)
            let clearanceWithoutBanner = screen.collectionView.contentInset.bottom

            screen.sendButton.sendActions(for: .touchUpInside)
            let applied = await eventually {
                screen.window.layoutIfNeeded()
                return !screen.banner.isHidden
                    && screen.collectionView.contentInset.bottom > clearanceWithoutBanner
            }
            #expect(applied, "the send error never reached the transcript clearance")

            screen.window.layoutIfNeeded()
            let clearanceDelta = screen.collectionView.contentInset.bottom - clearanceWithoutBanner
            let statusLaneBridge = ComposerMetrics.topGap
            #expect(screen.banner.bounds.height == screen.banner.requiredHeight)
            #expect(screen.banner.requiredHeight
                > UIFont.preferredFont(forTextStyle: .caption1).lineHeight * 2)
            #expect(clearanceDelta - statusLaneBridge
                == screen.banner.requiredHeight + ComposerMetrics.overlaySpacing, """
                the banner contributed \(clearanceDelta - statusLaneBridge) points of clearance, \
                but its realized height and spacing occupy \
                \(screen.banner.requiredHeight + ComposerMetrics.overlaySpacing)
                """)

            let itemCount = screen.collectionView.numberOfItems(inSection: 0)
            try #require(itemCount > 0)
            let attributes = try #require(screen.collectionView.layoutAttributesForItem(
                at: IndexPath(item: itemCount - 1, section: 0)))
            let lastRowFrame = screen.collectionView.convert(attributes.frame, to: screen.window)
            let bannerFrame = screen.banner.convert(screen.banner.bounds, to: screen.window)
            #expect(lastRowFrame.maxY <= bannerFrame.minY, """
                the last transcript row ends at \(lastRowFrame.maxY), under a banner that starts at \
                \(bannerFrame.minY)
                """)
            await finish(screen)
        }

        /// Every selected result has a chip while all item-provider byte loads are suspended.
        @MainActor
        @Test func allPickedPhotosAppearBeforeAnyBytesArrive() async throws {
            let screen = try await makeLifecycleScreen()
            let first = SuspendedPhotoRepresentation()
            let second = SuspendedPhotoRepresentation()

            screen.controller.stagePickedPhotoProviders([first.provider, second.provider])
            screen.window.layoutIfNeeded()

            #expect(descendants(of: AttachmentTrayChip.self, in: screen.bar).count == 2, """
                the tray did not synchronously insert one chip per selected photo
                """)
            let requestsStarted = await eventually { first.wasRequested && second.wasRequested }
            #expect(requestsStarted, "the controlled full-byte loads never started")
            #expect(descendants(of: AttachmentTrayChip.self, in: screen.bar).count == 2, """
                suspended byte loading changed the number of selected-photo chips
                """)

            first.finish(with: nil)
            second.finish(with: nil)
            _ = await eventually {
                descendants(of: AttachmentTrayChip.self, in: screen.bar).isEmpty
            }
            finish(screen)
        }

        /// Selection draws a thumbnail without doing the full-image decode on the main actor.
        @MainActor
        @Test func apickedPhotoAppearsPreparingThenSettles() async throws {
            let screen = try await makeLifecycleScreen()
            let problem = screen.controller.stagePickedPhotoData(selectedPhotoData())
            screen.window.layoutIfNeeded()

            #expect(problem == nil)
            #expect(descendant(of: AttachmentTrayChip.self, in: screen.bar)?.attachment.isPreparing == true)
            await screen.gate.waitUntilStarted()
            let previewArrived = await eventually {
                descendant(of: AttachmentTrayChip.self, in: screen.bar)?.showsImageThumbnail == true
            }
            #expect(previewArrived, "the detached thumbnail work never filled the preparing chip")
            let prepared = MessageAttachment(
                mime: "image/jpeg", filename: "image.jpg", data: Data(repeating: 7, count: 321))
            await screen.gate.finish(with: prepared)
            let settled = await eventually {
                descendant(of: AttachmentTrayChip.self, in: screen.bar)?.detail
                    == AgentTranscriptDecoder.byteLabel(Int64(prepared.data.count))
            }
            #expect(settled, "the prepared byte count never replaced the preparation state")
            finish(screen)
        }

        /// Image paste enters the same injected preparation path as a picked photo.
        @MainActor
        @Test func pastingAnAcceptedImageStagesExactlyOnePreparingAttachment() async throws {
            let screen = try await makeLifecycleScreen(acceptedMimeTypes: ["image/png"])
            #expect(screen.field.isImagePasteOffered(for: .png),
                    "an accepted image is not offered by Paste")
            screen.field.pasteImage(selectedPhotoData(), type: .png)
            screen.window.layoutIfNeeded()

            let chips = descendants(of: AttachmentTrayChip.self, in: screen.bar)
            #expect(chips.count == 1, "image paste staged \(chips.count) attachments instead of one")
            #expect(chips.first?.attachment.isPreparing == true, "pasting blocked until image preparation finished")
            await screen.gate.waitUntilStarted()
            await screen.gate.finish(with: MessageAttachment(
                mime: "image/png", filename: "image.png", data: Data([1, 2, 3])))
            _ = await eventually {
                descendant(of: AttachmentTrayChip.self, in: screen.bar)?.attachment.isPreparing == false
            }
            finish(screen)
        }

        /// A provider's HEIC input is decoded and re-encoded to a type the session accepts.
        @MainActor
        @Test func heicImageOnlyPasteboardOffersPasteAndStagesATranscodedImage() async throws {
            // How far preparation got, for the failure message below: a chip
            // left preparing means the preparation was never called, the
            // conversion never returned, or it returned and the chip never
            // heard. The trace says which.
            let trace = PreparationTrace()
            let screen = try await makeLifecycleScreen(
                acceptedMimeTypes: ["image/jpeg"],
                photoPreparation: { data, filename, capability in
                    trace.mark("called")
                    #expect(capability.acceptedMimeTypes == ["image/png", "image/jpeg"])
                    #expect(capability.allowsProjectFiles == true)
                    let prepared = await Task.detached(priority: .userInitiated) {
                        trace.mark("converting")
                        return AttachmentPreparer.prepare(
                            data: data, filename: filename, capability: capability)
                    }.value
                    trace.mark(prepared == nil ? "returned nothing" : "returned")
                    return prepared
                })
            let heicData = try selectedPhotoHEICData()
            screen.pasteboard.items = [[UTType.heic.identifier: heicData]]
            defer {
                screen.pasteboard.items = []
                finish(screen)
            }

            let provider = try #require(screen.pasteboard.itemProviders.first)
            #expect(provider.registeredTypeIdentifiers.contains(UTType.heic.identifier))
            #expect(!screen.pasteboard.hasStrings)
            #expect(screen.field.canPerformAction(
                #selector(ComposerTextField.paste(_:)), withSender: nil),
                "a transcodable HEIC image is not offered by Paste")

            let pastedAt = ContinuousClock.now
            screen.field.paste(nil)
            let prepared = await eventually {
                ChatCompositionCache.shared.composition(for: screen.session).attachments.count == 1
            }
            // The fixture is a 1200x800 flat colour, which transcodes in well under a
            // second, so a miss here is not the transcode being slow. The message
            // records what the next miss needs to tell a stalled preparation from
            // one that never started: how long was waited, and whether the pasted
            // item was still on the pasteboard when the wait gave up.
            // The chip's state separates the two remaining causes: a chip still
            // preparing is a stall, and no chip at all is a preparation that
            // failed and was withdrawn. For a stall, the trace says where.
            // "unrecognised property key" printed beside a failure is Apple's
            // HEVC codec writing to stderr; it also appears in passing runs.
            let chip = descendant(of: AttachmentTrayChip.self, in: screen.bar)
            #expect(prepared, """
                the pasted HEIC image never completed preparation after \
                \(ContinuousClock.now - pastedAt); pasteboard items still held: \
                \(screen.pasteboard.items.count); chip: \
                \(chip.map { $0.attachment.isPreparing ? "still preparing" : "prepared" } ?? "withdrawn"); \
                preparation: \(trace.summary(since: pastedAt))
                """)
            let attachment = try #require(
                ChatCompositionCache.shared.composition(for: screen.session).attachments.first)
            #expect(attachment.mime == "image/png")
            #expect(attachment.filename == "image.heic")
            #expect(attachment.data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
            #expect(UIImage(data: attachment.data) != nil)
        }

        /// Text and image representations on one item are one rich-text copy, not a file.
        @MainActor
        @Test func imageAndStringOnTheSameItemPasteAsText() async throws {
            let screen = try await makeLifecycleScreen(acceptedMimeTypes: ["image/png"])
            #expect(screen.field.becomeFirstResponder())
            screen.field.selectedRange = NSRange(
                location: screen.field.text.utf16.count, length: 0)
            let richItem: [String: Any] = [
                UTType.png.identifier: selectedPhotoData(),
                UTType.utf8PlainText.identifier: " rich text",
            ]
            screen.pasteboard.items = [richItem]
            defer {
                screen.pasteboard.items = []
                finish(screen)
            }

            let provider = try #require(screen.pasteboard.itemProviders.first)
            #expect(screen.pasteboard.itemProviders.count == 1)
            #expect(provider.hasItemConformingToTypeIdentifier(UTType.image.identifier))
            #expect(provider.hasItemConformingToTypeIdentifier(UTType.text.identifier))
            let sender = NSObject()
            var ordinaryPasteCount = 0
            var ordinaryPasteSender: Any?
            screen.field.ordinaryPaste = {
                ordinaryPasteCount += 1
                ordinaryPasteSender = $0
            }
            screen.field.paste(sender)

            #expect(ordinaryPasteCount == 1, "a rich-text item must forward to ordinary paste exactly once")
            #expect(ordinaryPasteSender as? NSObject === sender)
            #expect(screen.field.text == "caption", "the image branch changed the field's text")
            #expect(descendants(of: AttachmentTrayChip.self, in: screen.bar).isEmpty,
                    "a rich-text image rendition became an attachment chip")
            #expect(ChatCompositionCache.shared.composition(
                for: screen.session).attachments.isEmpty)
        }

        /// Separate pasteboard items represent separate copied values. An image-only item
        /// remains an image even when a sibling item supplies text, unlike one rich-text item.
        @MainActor
        @Test func separateImageAndStringItemsPasteTheImage() async throws {
            let screen = try await makeLifecycleScreen(acceptedMimeTypes: ["image/png"])
            screen.pasteboard.items = [
                [UTType.png.identifier: selectedPhotoData()],
                [UTType.utf8PlainText.identifier: "separate text"],
            ]
            defer {
                screen.pasteboard.items = []
                finish(screen)
            }

            #expect(screen.pasteboard.itemProviders.count == 2)
            #expect(screen.pasteboard.hasStrings)
            #expect(screen.field.canPerformAction(
                #selector(ComposerTextField.paste(_:)), withSender: nil))

            screen.field.paste(nil)
            screen.window.layoutIfNeeded()

            #expect(screen.field.text == "caption",
                    "a sibling string displaced the image-only pasteboard item")
            #expect(descendants(of: AttachmentTrayChip.self, in: screen.bar).count == 1,
                    "the image-only pasteboard item did not stage an attachment")
            let started = await eventually { await screen.gate.hasStarted }
            #expect(started, "the image-only pasteboard item never entered preparation")
            if started {
                await screen.gate.finish(with: MessageAttachment(
                    mime: "image/png", filename: "image.png", data: Data([1, 2, 3])))
            }
        }


        /// Plain text never enters the custom image branch.
        @MainActor
        @Test func pastingTextStillForwardsToUITextViewsOrdinaryPaste() async throws {
            let screen = try await makeLifecycleScreen()
            defer { finish(screen) }
            #expect(screen.field.becomeFirstResponder())
            screen.field.selectedRange = NSRange(
                location: screen.field.text.utf16.count, length: 0)
            var imagePasteCount = 0
            let imageHandler = screen.field.onPasteImage
            screen.field.onPasteImage = { data, type in
                imagePasteCount += 1
                imageHandler?(data, type)
            }
            screen.pasteboard.items = [
                [UTType.utf8PlainText.identifier: " after"],
            ]
            #expect(screen.pasteboard.hasStrings, "the text fixture did not reach the pasteboard")
            let sender = NSObject()
            var ordinaryPasteCount = 0
            var ordinaryPasteSender: Any?
            screen.field.ordinaryPaste = {
                ordinaryPasteCount += 1
                ordinaryPasteSender = $0
            }

            screen.field.paste(sender)

            #expect(ordinaryPasteCount == 1, "text paste must forward to ordinary paste exactly once")
            #expect(ordinaryPasteSender as? NSObject === sender)
            #expect(screen.field.text == "caption", "the image branch changed the field's text")
            #expect(descendants(of: AttachmentTrayChip.self, in: screen.bar).isEmpty)
            #expect(ChatCompositionCache.shared.composition(
                for: screen.session).attachments.isEmpty)

            #expect(imagePasteCount == 0, "text paste was mistaken for an image attachment")
            let source = try String(
                contentsOf: URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("Alfonso/Chat/KeyboardAttachedComposer.swift"),
                encoding: .utf8)
            let overrideStart = try #require(source.range(of: "override func paste(_ sender: Any?)"))
            let routeStart = try #require(source.range(
                of: "func isImagePasteOffered", range: overrideStart.upperBound..<source.endIndex))
            let overrideBody = source[overrideStart.lowerBound..<routeStart.lowerBound]
            #expect(overrideBody.contains("super.paste(sender)"), """
                the ordinary UITextView paste path was removed while adding image paste
                """)
        }


        /// Cancelling Photos restores exactly the focus that opening it displaced.
        @MainActor
        @Test func cancellingThePhotoPickerRestoresComposerFocus() async throws {
            let screen = try await makeLifecycleScreen()
            #expect(screen.field.becomeFirstResponder())
            screen.controller.rememberComposerFocusForAttachmentFlow()
            screen.field.resignFirstResponder()

            screen.controller.restoreComposerFocusAfterAttachmentFlow()

            #expect(screen.field.isFirstResponder, "Photos cancellation did not restore focus")
            let source = try AlfonChatSource.read()
            let delegateStart = try #require(source.range(
                of: "extension AlfonChatViewController: PHPickerViewControllerDelegate"))
            let delegateEnd = try #require(source.range(
                of: "extension AlfonChatViewController: UIDocumentPickerDelegate",
                range: delegateStart.upperBound..<source.endIndex))
            let delegate = source[delegateStart.lowerBound..<delegateEnd.lowerBound]
            #expect(delegate.contains("picker.dismiss(animated: true) {"))
            #expect(delegate.contains("restoreComposerFocusAfterAttachmentFlow()"), """
                the Photos cancellation path no longer restores from its dismissal completion
                """)
            finish(screen)
        }

        /// A completed Files flow restores focus from the picker's dismissal completion.
        @MainActor
        @Test func theDocumentPickerRestoresComposerFocus() async throws {
            let screen = try await makeLifecycleScreen()
            #expect(screen.field.becomeFirstResponder())
            screen.controller.rememberComposerFocusForAttachmentFlow()
            screen.field.resignFirstResponder()
            let picker = ImmediateDismissDocumentPicker(
                forOpeningContentTypes: [.pdf], asCopy: true)

            screen.controller.documentPicker(picker, didPickDocumentsAt: [])

            #expect(picker.dismissCalls == 1, "the document delegate did not dismiss its picker")
            #expect(screen.field.isFirstResponder, "Files dismissal did not restore composer focus")
            finish(screen)
        }

        /// Dismissing a picker must not manufacture focus the composer did not have.
        @MainActor
        @Test func cancellingWithoutPriorFocusDoesNotOpenTheKeyboard() async throws {
            let screen = try await makeLifecycleScreen()
            #expect(!screen.field.isFirstResponder)

            screen.controller.rememberComposerFocusForAttachmentFlow()
            screen.controller.restoreComposerFocusAfterAttachmentFlow()

            #expect(!screen.field.isFirstResponder, "a previously unfocused composer was focused")
            finish(screen)
        }

        @MainActor
        @Test func bothAttachmentSourcesInstallAPrimaryMenu() async throws {
            let screen = try await makeLifecycleScreen(
                acceptedMimeTypes: ["image/jpeg", "application/pdf"])
            let menu = try #require(screen.attachButton.menu)

            #expect(screen.attachButton.showsMenuAsPrimaryAction)
            #expect(menu.children.compactMap { ($0 as? UIAction)?.title } == ["Photos", "Files"])
            finish(screen)
        }


        @MainActor
        @Test func changingCapabilityFromBothToOneClearsTheMenu() throws {
            let field = ComposerTextField()
            let container = ScreenComposerContainer(field: field)
            let button = try #require(descendant(
                of: UIButton.self, identifiedBy: "message-composer-attach", in: container))

            container.setChrome(
                attachOffered: true, attachEnabled: true,
                attachmentSources: .photosAndFiles, hasSendControl: false,
                isSending: false, attachments: [])
            #expect(button.menu != nil)
            #expect(button.showsMenuAsPrimaryAction)

            container.setChrome(
                attachOffered: true, attachEnabled: true,
                attachmentSources: .photos, hasSendControl: false,
                isSending: false, attachments: [])
            #expect(button.menu == nil, "the photo-only capability retained the two-source menu")
            #expect(!button.showsMenuAsPrimaryAction)
        }


        /// Menu choices enter the same focus-restoring flow as direct picker taps.
        @Test func menuChoicesRememberFocusBeforePresentingPickers() throws {
            let source = try AlfonChatSource.read()
            let start = try #require(source.range(
                of: "func openAttachmentSource(_ source: ComposerAttachmentSource)"))
            let end = try #require(source.range(
                of: "private func presentPhotoPicker()", range: start.upperBound..<source.endIndex))
            let flow = source[start.lowerBound..<end.lowerBound]
            let remembers = try #require(flow.range(of: "rememberComposerFocusForAttachmentFlow()"))
            let photoPicker = try #require(flow.range(of: "presentPhotoPicker()"))
            let filePicker = try #require(flow.range(of: "presentFileImporter()"))

            #expect(remembers.lowerBound < photoPicker.lowerBound)
            #expect(remembers.lowerBound < filePicker.lowerBound)
        }

        /// The bar's appearance follows the field's own editing callbacks and
        /// nothing else: no flag derived from the keyboard's comings and goings.
        ///
        /// It used to read the field's first-responder state directly. That
        /// answer can still say "focused" after editing has ended, which left the
        /// bar wide once the keyboard had gone; the begin- and end-editing
        /// callbacks are sent once per edit whatever closes it.
        @Test func composerAppearanceFollowsTheFieldsEditingCallbacks() throws {
            let source = try AlfonChatSource.read()

            #expect(source.contains(
                "var composerIsFocused: Bool { composer.isEditing }"))
            #expect(source.contains("composer.isEditing = true"))
            #expect(source.contains("composer.isEditing = false"))
            #expect(!source.contains("keyboardIsUp"), """
                composer appearance regained a focus flag separate from the field's responder state
                """)
        }

        /// Send waits for every visible chip and forwards the resulting bytes.
        ///
        /// The zero-send assertion is the race fence: an implementation that snapshots
        /// only ready attachments proceeds here with an empty array and fails this test.
        @MainActor
        @Test func asendWaitsForPhotoPreparation() async throws {
            let screen = try await makeLifecycleScreen()
            #expect(screen.controller.stagePickedPhotoData(selectedPhotoData()) == nil)
            await screen.gate.waitUntilStarted()

            screen.sendButton.sendActions(for: .touchUpInside)
            // The SEND BUTTON is the control that reflects a send in flight, not the
            // field: the field stays editable throughout on purpose, because a
            // photograph's upload runs for seconds while its message is already on
            // screen and a reader must be able to type the next one.
            let waiting = await eventually { !screen.sendButton.isEnabled }
            #expect(waiting, "the send never entered its wait for preparation")
            #expect(await screen.sender.sendCount == 0, "the sender ran before photo bytes existed")

            let prepared = MessageAttachment(
                mime: "image/jpeg", filename: "image.jpg", data: Data([1, 2, 3, 4]))
            await screen.gate.finish(with: prepared)
            await screen.sender.waitForSend()

            #expect(await screen.sender.lastAttachments.map(\.data) == [prepared.data])
            #expect(screen.field.isEditable, "the field was closed by a send in flight")
            finish(screen)
        }

        /// Removing a preparing chip prevents its late completion from recreating it.
        @MainActor
        @Test func aremovedPreparingPhotoDoesNotReturn() async throws {
            let screen = try await makeLifecycleScreen()
            #expect(screen.controller.stagePickedPhotoData(selectedPhotoData()) == nil)
            await screen.gate.waitUntilStarted()
            let chip = try #require(descendant(of: AttachmentTrayChip.self, in: screen.bar))

            chip.removeButton.sendActions(for: .touchUpInside)
            #expect(descendant(of: AttachmentTrayChip.self, in: screen.bar) == nil)
            await screen.gate.finish(with: MessageAttachment(
                mime: "image/jpeg", filename: "image.jpg", data: Data([9, 8, 7])))
            try? await Task.sleep(for: .milliseconds(30))

            #expect(descendant(of: AttachmentTrayChip.self, in: screen.bar) == nil, """
                preparation completion recreated a chip the reader had removed
                """)
            finish(screen)
        }


        /// Removing the staged row moves the capsule without replacing its anchors.
        @MainActor
        @Test func sendingPhotoKeepsCapsuleAnchorAndClearsItsHeightInTheTap() async throws {
            let attachment = MessageAttachment(
                mime: "image/jpeg", filename: "image.jpg", data: selectedPhotoData())
            let screen = try await makeLifecycleScreen(cachedAttachment: attachment)
            defer { finish(screen) }
            try await SendEffectSettingsTests.withSharedSettings(isOn: false) {
                screen.window.layoutIfNeeded()
                let constraint = try #require(screen.bar.capsuleTopConstraintForTesting)
                let before = screen.bar.capsuleFrame(in: screen.window)
                let height = screen.bar.bounds.height

                screen.sendButton.sendActions(for: .touchUpInside)

                #expect(screen.bar.capsuleTopConstraintForTesting === constraint)
                #expect(screen.field.text.isEmpty)
                #expect(descendant(of: AttachmentTrayChip.self, in: screen.bar) == nil)
                let removedHeight = ComposerMetrics.attachmentRowHeight(for: .photos)
                #expect(abs(screen.bar.bounds.height - (height - removedHeight)) <= 0.5)
                let after = screen.bar.capsuleFrame(in: screen.window)
                #expect(abs(after.maxY - before.maxY) <= 0.5)
                #expect(abs(after.minY - (before.minY + removedHeight)) <= 0.5)
            }
            await screen.sender.waitForSend()
        }

        /// A successful attachment send shrinks the live bar and keeps tap routing on the field.
        @MainActor
        @Test func asuccessfulAttachmentSendRecomputesLiveGeometry() async throws {
            let attachment = MessageAttachment(
                mime: "image/jpeg", filename: "image.jpg", data: selectedPhotoData())
            let screen = try await makeLifecycleScreen(cachedAttachment: attachment)
            screen.window.layoutIfNeeded()

            let fieldBefore = screen.field.convert(screen.field.bounds, to: screen.window)
            let barBefore = screen.bar.bounds.height
            let tapBefore = screen.bar.convert(
                screen.bar.currentTapRedirectRegion, to: screen.window)
            screen.sendButton.sendActions(for: .touchUpInside)
            await screen.sender.waitForSend()
            let settled = await eventually {
                screen.field.isEditable
                    && descendant(of: AttachmentTrayChip.self, in: screen.bar) == nil
            }
            #expect(settled, "the successful attachment send did not settle the composer")
            screen.window.layoutIfNeeded()

            let fieldAfter = screen.field.convert(screen.field.bounds, to: screen.window)
            let barAfter = screen.bar.bounds.height
            let tapAfter = screen.bar.convert(
                screen.bar.currentTapRedirectRegion, to: screen.window)
            print("attachment success geometry: before field=\(fieldBefore), bar=\(barBefore), tap=\(tapBefore); after field=\(fieldAfter), bar=\(barAfter), tap=\(tapAfter)")

            // The staged file is a photo, so it sat in the photo thumbnail row.
            let rowHeight = ComposerMetrics.attachmentRowHeight(for: .photos)
            #expect(abs((barBefore - barAfter) - rowHeight) <= 0.5, """
                removing the tray left the bar at \(barAfter)pt after it began at \(barBefore)pt
                """)
            let fieldCenter = screen.field.convert(
                CGPoint(x: screen.field.bounds.midX, y: screen.field.bounds.midY),
                to: screen.bar)
            #expect(screen.bar.currentTapRedirectRegion.contains(fieldCenter))
            #expect(screen.bar.hitTest(fieldCenter, with: nil) === screen.field)
            finish(screen)
        }
    }
}

/// Timestamped steps a test's preparation closure reached, read from the
/// test's own failure message. Steps are recorded from the main actor and from
/// a detached task, so the record is guarded by a lock.
final class PreparationTrace: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [(name: String, at: ContinuousClock.Instant)] = []

    func mark(_ name: String) {
        lock.withLock { steps.append((name, ContinuousClock.now)) }
    }

    /// "called +0.012 s, converting +0.013 s", or "never called" when the
    /// closure was not reached.
    func summary(since start: ContinuousClock.Instant) -> String {
        let steps = lock.withLock { self.steps }
        guard !steps.isEmpty else { return "never called" }
        return steps.map { step in
            let seconds = Double((step.at - start).components.attoseconds) / 1e18
                + Double((step.at - start).components.seconds)
            return "\(step.name) +\(String(format: "%.3f", seconds)) s"
        }.joined(separator: ", ")
    }
}


extension ProcessPasteboardTests.ComposerSurvivesSendTests {
    /// The newer draft stays, and the words of the message that wasn't sent
    /// come back in front of it: its bubble, their only other copy, is gone.
    @MainActor @Test func failedPhotoPreparationPreservesTheNewerDraft() async throws {
        let screen = try await makeLifecycleScreen()
        defer { finish(screen) }
        #expect(screen.controller.stagePickedPhotoData(selectedPhotoData()) == nil)
        await screen.gate.waitUntilStarted()
        screen.sendButton.sendActions(for: .touchUpInside)
        #expect(await eventually { screen.controller.isSending && screen.field.text.isEmpty })
        #expect(screen.field.isEditable)

        let nextDraft = "The next message 🧭\nkeeps its words."
        let quote = "A line from the transcript"
        screen.field.text = nextDraft
        screen.controller.textViewDidChange(screen.field)
        screen.field.appendQuoteBlock(quote)
        #expect(screen.field.quoteParts == [.text(nextDraft), .quote(quote)])
        screen.field.selectedRange = NSRange(location: 3, length: 0)

        await screen.gate.finish(with: nil)
        try #require(await eventually { !screen.controller.isSending })
        let expected: [ChatComposerPart] = [.text("caption\n\n" + nextDraft), .quote(quote)]
        #expect(screen.field.selectedRange == NSRange(location: "caption\n\n".utf16.count + 3, length: 0),
                "the caret left the words the person was writing")
        #expect(screen.field.quoteParts == expected)
        #expect(ChatCompositionCache.shared.composition(for: screen.session).quoteDocument == expected)
        let notice = try #require(descendant(of: UILabel.self, identifiedBy: "message-composer-error", in: screen.window))
        #expect(notice.text == "That image is too large to send, even after resizing.")
        #expect(!screen.controller.composerBanner.isHidden)
        let chip = try #require(descendant(of: AttachmentTrayChip.self, in: screen.bar))
        #expect(chip.attachment.preparation == .failed)
        #expect(chip.removeButton.isEnabled)
        #expect(await screen.sender.sendCount == 0)

        chip.removeButton.sendActions(for: .touchUpInside)
        #expect(screen.controller.stagedAttachments.isEmpty)
        #expect(screen.field.quoteParts == expected)
    }

    /// The words of a photo message leave the field at the tap, and reach the
    /// outbox only when the photo is ready. The app can close in between.
    @MainActor @Test(arguments: ["", "The next message"])
    func anInterruptedPhotoSendKeepsItsWordsUntilTheOutboxHasThem(_ newer: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "photo-send-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = directory.appending(path: "Drafts")
        let drafts = UnsentDraftStore(directory: folder)
        let compositions = ChatCompositionCache(savedDrafts: drafts)
        let outbox = MessageOutbox(persistence: OutboxPersistence(directory: directory.appending(path: "Outbox")))
        defer { outbox.stop() }
        let screen = try await makeLifecycleScreen(computer: "mac", outbox: outbox, compositions: compositions)
        defer { finish(screen) }
        func afterARestart() -> String {
            ChatCompositionCache(savedDrafts: UnsentDraftStore(directory: folder))
                .composition(for: screen.session, on: "mac").draft
        }
        #expect(screen.controller.stagePickedPhotoData(selectedPhotoData()) == nil)
        await screen.gate.waitUntilStarted()
        screen.sendButton.sendActions(for: .touchUpInside)
        try #require(await eventually { screen.controller.isSending && screen.field.text.isEmpty })
        if !newer.isEmpty {
            screen.field.text = newer
            screen.controller.textViewDidChange(screen.field)
        }
        await drafts.settledForTesting()
        #expect(afterARestart() == (newer.isEmpty ? "caption" : "caption\n\n" + newer))
        #expect(compositions.composition(for: screen.session, on: "mac").draft == newer,
                "reopening the chat would show the sent words again")

        await screen.gate.finish(with: MessageAttachment(mime: "image/jpeg", filename: "image.jpg", data: Data([1, 2, 3])))
        try #require(await eventually { !screen.controller.isSending })
        try #require(await eventually { afterARestart() == newer }, "a finished send left its words behind")
        #expect(screen.field.text == newer)
    }

    /// A newer draft that starts with a quote is a block of its own, so the
    /// unsent words stand above it, and what is sent has one blank line
    /// between them.
    @MainActor @Test func failedPhotoWordsGoAboveANewerQuote() async throws {
        let screen = try await makeLifecycleScreen()
        defer { finish(screen) }
        #expect(screen.controller.stagePickedPhotoData(selectedPhotoData()) == nil)
        await screen.gate.waitUntilStarted()
        screen.sendButton.sendActions(for: .touchUpInside)
        try #require(await eventually { screen.controller.isSending && screen.field.text.isEmpty })
        screen.field.appendQuoteBlock("A line from the transcript")

        await screen.gate.finish(with: nil)
        try #require(await eventually { !screen.controller.isSending })
        let expected: [ChatComposerPart] = [.text("caption"), .quote("A line from the transcript")]
        #expect(screen.field.quoteParts == expected)
        #expect(ChatCompositionCache.shared.composition(for: screen.session).quoteDocument == expected)
        #expect(ChatQuotes.message(parts: screen.field.quoteParts) == "caption\n\n> A line from the transcript")
        #expect(screen.controller.stagedAttachments.map(\.preparation) == [.failed])
    }

    /// An image pasted for the next message while an earlier photo message
    /// still prepares gets ready by itself, and the earlier message still
    /// waits for its own photo and sends only that one.
    @MainActor @Test func anImagePastedWhileAPhotoMessagePreparesBecomesReady() async throws {
        let sent = MessageAttachment(mime: "image/jpeg", filename: "first.jpg", data: Data([1, 2, 3]))
        let next = MessageAttachment(mime: "image/png", filename: "next.png", data: Data([4, 5, 6, 7]))
        let gate = SecretTestGate()
        let screen = try await makeLifecycleScreen(photoPreparation: { _, filename, _ in
            guard filename == "first.png" else { return next }
            await gate.wait()
            return sent
        })
        defer { finish(screen) }
        #expect(screen.controller.stagePickedPhotoData(selectedPhotoData(), filename: "first.png") == nil)
        await gate.waitUntilEntered()
        screen.sendButton.sendActions(for: .touchUpInside)
        try #require(await eventually { screen.controller.isSending && screen.controller.stagedAttachments.isEmpty })

        screen.field.pasteImage(selectedPhotoData(), type: .png)
        try #require(screen.controller.stagedAttachments.count == 1)
        let ready = await eventually {
            screen.controller.stagedAttachments.first?.preparedAttachment?.data == next.data
        }
        #expect(ready, "the pasted image never became ready")
        #expect(screen.controller.isSending, "the earlier message no longer waited for its photo")

        await gate.release()
        await screen.sender.waitForSend()
        #expect(await screen.sender.lastAttachments.map(\.data) == [sent.data])
        #expect(screen.controller.stagedAttachments.compactMap(\.preparedAttachment).map(\.data) == [next.data])
        #expect(screen.controller.sendError == nil)
    }

    @MainActor @Test func anAgentChatSubmissionDonatesOnceWithoutItsContents() async throws {
        let screen = try await makeLifecycleScreen()
        defer { finish(screen) }
        var donations: [INInteraction] = []
        screen.controller.linkScope.reviewTarget = ReviewTarget(agentID: "agt_test", agentName: "Test agent")
        screen.controller.agentInteractions = AgentInteractions(
            picture: { _ in nil }, donate: { donations.append($0) })

        let send = try #require(screen.controller.submit(startedAt: CACurrentMediaTime()))
        await send.value
        await screen.sender.waitForSend()

        #expect(donations.count == 1)
        let intent = try #require(donations.first?.intent as? INSendMessageIntent)
        #expect(intent.conversationIdentifier == "agt_test")
        #expect(intent.content == nil)
        #expect(intent.attachments == nil)
    }

    /// A failed conversion keeps the draft and failed chip, without sending.
    @MainActor @Test func failedPhotoPreparationKeepsTheDraftAndNeverSends() async throws {
        let screen = try await makeLifecycleScreen()
        defer { finish(screen) }
        #expect(screen.controller.stagePickedPhotoData(selectedPhotoData()) == nil)
        await screen.gate.waitUntilStarted()
        screen.sendButton.sendActions(for: .touchUpInside)
        #expect(await eventually { !screen.sendButton.isEnabled })
        await screen.gate.finish(with: nil)
        #expect(await eventually {
            let error = descendant(of: UILabel.self, identifiedBy: "message-composer-error", in: screen.window)
            return error?.text == "That image is too large to send, even after resizing."
                && descendant(of: AttachmentTrayChip.self, in: screen.bar)?.attachment.preparation == .failed
                && screen.field.text == "caption"
        })
        #expect(await screen.sender.sendCount == 0)
        #expect(await eventually { screen.field.isEditable })
    }
}
