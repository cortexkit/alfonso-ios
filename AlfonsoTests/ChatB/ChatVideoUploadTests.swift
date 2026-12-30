import AVFoundation
import PhotosUI
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoBase
@testable import AlfonsoTestSupport

private enum VideoSamples {
    static let root = TestFolders.fixtures
        .appendingPathComponent("phone-uploads-video-v2")
    static let movie = root.appendingPathComponent("IMG_0042.MOV")

    static func json(_ name: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent(name + ".json"))
    }

    static func params(_ request: String) throws -> [String: Any] {
        let envelope = try #require(JSONSerialization.jsonObject(with: json(request + ".request")) as? [String: Any])
        return try #require(envelope["params"] as? [String: Any])
    }

    static func reply(_ name: String) throws -> PretendSendingComputer.Answer {
        let envelope = try #require(JSONSerialization.jsonObject(with: json(name)) as? [String: Any])
        let result = try #require(envelope["result"])
        return .body(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
    }

    static func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}


@MainActor
@Suite(.serialized)
struct ChatVideoUploadTests: AsyncPredicateTestWaits {
    @Test func systemPickerOffersPhotosAndOriginalVideos() {
        let configuration = AlfonChatViewController.attachmentPickerConfiguration(selectionLimit: 8)
        #expect(configuration.filter == .any(of: [.images, .videos]))
        #expect(configuration.preferredAssetRepresentationMode == .current)
    }

    @Test func libraryVideoStreamsOriginalBytesAndUsesTheRecordedFolderReply() async throws {
        let rig = SendingRig()
        // Use the date of the recorded reply so its upload has not expired.
        let recordedDay: Int64 = 1_767_225_600_000
        rig.clock.turn(by: recordedDay - TurnedClock.begin)
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: "broca", session: "s"))
        rig.studio.answers("upload.begin", try VideoSamples.reply("01-begin-video"))
        rig.studio.answers("upload.status", .body(#"{"committed":0}"#), try VideoSamples.reply("02-status"))
        rig.studio.answers("upload.chunk", .body(#"{"committed":1846}"#))
        rig.studio.answers("upload.finish", try VideoSamples.reply("03-finish"))
        rig.studio.comes(.init(serial: 1, wakesSleeping: true, pieceBytes: 1_048_576))
        let file = try ChatAttachmentFile.measure(VideoSamples.movie)
        let attachment = MessageAttachment(mime: "video/quicktime", filename: "IMG_0042.MOV", file: file)
        let files = await MessageAttachment.toStore([attachment])
        let letter = SendingRig.letter("Watch this", files: files.map(\.rules), written: recordedDay)
        try #require(await rig.driver.send(letter, from: .init(files: files.map(\.new))) == .done(id: letter.id))
        try #require(await rig.eventually { rig.studio.asked(InstantSendTests.enqueue).count == 1 })
        let begin = try #require(rig.studio.asked("upload.begin").first)
        let expected = try VideoSamples.params("01-begin-video")
        for field in ["session", "name", "sha256", "mime"] {
            #expect(begin[field] as? String == expected[field] as? String, "\(field)")
        }
        #expect(begin["size"] as? Int == expected["size"] as? Int)
        let original = try Data(contentsOf: VideoSamples.movie)
        #expect(rig.studio.asked("upload.chunk").compactMap(\.piece).reduce(Data(), +) == original)
        let request = try #require(rig.studio.asked(InstantSendTests.enqueue).first)
        #expect(request["text"] as? String == "Watch this\n\nUploaded file: /path/to/project/.cortexkit/uploads/2026-01-01/IMG_0042.MOV")
    }

    @Test func legacyOutboxBytesMigrateOnlyWhenTheNewRecordCanBeWritten() async throws {
        let root = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = OutboxFromBefore(messages: root.appending(path: "Outbox"), posts: root.appending(path: "Posts"),
                                   shares: root.appending(path: "shares.json"))
        let directory = old.messages.appending(path: "old")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let record = directory.appending(path: "entry.json")
        let file = directory.appending(path: "0.bin")
        let original = Data(#"{"recordID":"old","session":"ses_1","agentID":"mila","computer":"studio","text":"Do not lose this","createdAt":"2026-09-01T00:00:00Z","attachments":[{"filename":"clip.mov","mime":"video/quicktime"}],"phase":"pending"}"#.utf8)
        try original.write(to: record)
        try FileManager.default.copyItem(at: VideoSamples.movie, to: file)

        let rig = SendingRig()
        let storage = WrittenStore(directory: rig.folder) { step in
            if case .beforeCommit = step { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let readOnly = OutboxDriver(store: storage, drafts: UnsentDraftStore(storage: storage), computers: rig.computers)
        await old.bring(to: readOnly, chat: { _ in ("mila", "opencode2") }, putBack: { _, _ in false })
        #expect(readOnly.message("old") == nil)
        #expect(try Data(contentsOf: record) == original)
        let bytes = try Data(contentsOf: VideoSamples.movie)
        #expect(try Data(contentsOf: file) == bytes)
        await readOnly.stop()

        await old.bring(to: rig.driver, chat: { _ in ("mila", "opencode2") }, putBack: { _, _ in false })
        guard case let .value(files) = await rig.store.files(ofMessages: ["old"]) else {
            Issue.record("Couldn't read the migrated attachment")
            return
        }
        let migrated = try #require(files["old"]?.first)
        #expect(rig.driver.message("old")?.files == [migrated.id])
        #expect(migrated.size == 1846)
        #expect(migrated.sha256 == "61811e37a8ec94a1e83d1ef024c902cd7d1ae1538e74848207ff9d76b1e8367c")
        #expect(try Data(contentsOf: rig.store.url(for: migrated.storedAs)) == bytes)
        #expect(!FileManager.default.fileExists(atPath: record.path))
    }

    @MainActor private struct UploadScreen {
        let rig: SendingRig
        let screen: ChatScreenSupport.Screen
        let id: String

        var chat: AlfonChatViewController { screen.controller }
        var tile: UIView? {
            func photo(in view: UIView) -> UIView? {
                if view.accessibilityIdentifier == "message-attachment-preview" { return view }
                return view.subviews.lazy.compactMap { photo(in: $0) }.first
            }
            return chat.collectionView.visibleCells.lazy.compactMap { photo(in: $0) }.first
        }

        func close() {
            chat.invalidateSessionRoute()
            screen.window.isHidden = true
            screen.window.rootViewController = nil
            rig.studio.letGo()
            Task { await rig.driver.stop() }
        }
    }

    private func startUpload() async throws -> UploadScreen {
        let rig = SendingRig()
        rig.fonsos["mila"] = .at(chat: .init(computer: "studio", harness: ConversationHarness.chat, session: "ses_1"))
        rig.studio.chat = ChatListComputer([.passage("Earlier reply", message: 1), .chat(isWorking: false)])
        rig.studio.answers("upload.begin", .body(#"{"upload_id":"photo","chunk_bytes":4,"destination":"prompt"}"#))
        rig.studio.answers("upload.chunk", .held(then: #"{"committed":4}"#), .held(then: #"{"committed":8}"#), .body(#"{"committed":10}"#))
        rig.studio.answers("upload.finish", .body(#"{"attachment_id":"photo","size":10}"#))
        rig.studio.comes(.init(serial: 1, wakesSleeping: true, pieceBytes: 4, photos: .pieces(maxBytes: 100)))
        let screen = try ChatScreenSupport.makeScreen(client: rig.studio, session: "ses_1", fonso: "mila", outbox: rig.driver)
        let chat = screen.controller
        try #require(await eventually { chat.list.hasAnswered && !chat.isPreparingRows })
        let thumbnail = UIGraphicsImageRenderer(size: CGSize(width: 80, height: 60)).jpegData(withCompressionQuality: 0.8) {
            UIColor.blue.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        }
        let record = SentMessage(text: "Progress", attachments: [
            SentAttachment(filename: "sea.jpg", mime: "image/jpeg", encodedByteCount: 10, thumbnail: thumbnail),
        ])
        let photo = SendingRig.photo(Data(repeating: 27, count: 10))
        let look = try JSONEncoder().encode(SentLook(attachments: record.attachments))
        let letter = SendingRig.letter(record.text, id: record.id, files: [photo.file])
        try #require(await rig.driver.send(letter, from: .init(files: [photo.new], about: look)) == .done(id: record.id))
        let upload = UploadScreen(rig: rig, screen: screen, id: record.id)
        try #require(await eventually {
            rig.studio.asked("upload.chunk").count == 1 && upload.tile?.accessibilityValue == "Uploading, 0 percent"
        })
        return upload
    }

    @Test func acknowledgedChunkUpdatesOnlyItsVisibleBubble() async throws {
        let upload = try await startUpload()
        defer { upload.close() }
        let chat = upload.chat
        let original = try #require(upload.tile)
        let drawing = chat.list.drawing.number
        let version = chat.drawnVersion
        var snapshots = 0
        chat.collectionController.didApplySnapshotForTesting = { _ in snapshots += 1 }
        defer { chat.collectionController.didApplySnapshotForTesting = nil }
        try #require(await eventually {
            if upload.rig.studio.asked("upload.chunk").count == 1 { upload.rig.studio.letGo() }
            return upload.tile?.accessibilityValue == "Uploading, 40 percent"
        })
        #expect(upload.tile === original)
        #expect(chat.list.drawing.number == drawing)
        #expect(chat.drawnVersion == version)
        #expect(snapshots == 0)
    }

    @Test func aDelayedProgressRedrawDoesNotBlockTheUploadOrRestoreProgressAfterDelivery() async throws {
        let upload = try await startUpload()
        defer { upload.close() }
        let redraw = upload.chat.own.onProgress
        var delayed: [String] = []
        // Nothing is drawn while the files are on their way, as if the screen had no time for it.
        upload.chat.own.onProgress = { delayed.append($0) }
        defer { upload.chat.own.onProgress = redraw }
        try #require(await eventually {
            upload.rig.studio.letGo()
            return upload.rig.studio.asked("upload.chunk").count == 3 && delayed.contains(upload.id)
        })
        try #require(await eventually {
            if case .taken? = upload.rig.driver.message(upload.id)?.state { true } else { false }
        })
        let tile = try #require(upload.tile)
        for id in delayed { redraw(id) }
        #expect(upload.tile === tile)
        #expect(tile.accessibilityValue == nil)
    }
}

@MainActor
@Suite(.serialized)
struct ChatVideoUploadRenderTests {
    private let width: CGFloat = 402
    private let progress = AttachmentUploadProgress(fraction: 3_200_000.0 / 7_100_000, bytes: 7_100_000)

    @Test func videoKeepsPhotoGeometryAndProgressDoesNotChangeRowHeight() async throws {
        let folder = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = try await writeMovie(in: folder)
        let poster = await ChatLibraryVideo.poster(at: movie, assetIdentifier: nil)
        #expect(poster.video.durationLabel == "0:02")
        #expect(poster.image.flatMap(UIImage.init(data:))?.size == CGSize(width: 640, height: 360))
        let video = videoRecord(poster)
        let photo = SentAttachment(filename: "photo.jpg", mime: "image/jpeg", encodedByteCount: 0, thumbnail: poster.image)
        let file = SentAttachment(filename: "Architecture review.pdf", mime: "application/pdf", encodedByteCount: 0, thumbnail: nil)

        let tray = AttachmentTrayView()
        tray.configure(attachments: [try trayVideo(poster, movie: movie)])
        let videoHeight = tray.height(for: width)
        #expect(tray.chips.first?.showsImageThumbnail == true)
        tray.configure(attachments: [StagedComposerAttachment(preview: poster.image)])
        #expect(videoHeight == tray.height(for: width))

        #expect(height(message(video)) == height(message(photo)))
        for attachment in [video, photo, file] {
            var record = message(attachment)
            let measured = height(record)
            let row = sentRow(record)
            record.standing = .init(progress: [0: progress])
            #expect(height(record) == measured)
            row.render(entry: .sent(record), onSelectCall: { _ in })
            row.layoutIfNeeded()
            let accessible = try #require(subviews(row).first { $0.accessibilityValue == "Uploading, 45 percent" })
            #expect(row.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height == measured)
            record.standing = nil
            row.render(entry: .sent(record), onSelectCall: { _ in })
            #expect(subviews(row).contains { $0 === accessible }, "Finishing should fade the existing overlay, not rebuild the row")
            #expect(accessible.accessibilityValue == nil)
        }

        var missing = video
        missing.libraryVideoAvailable = false
        let missingRow = sentRow(message(missing))
        #expect(subviews(missingRow).contains { $0 is SentAttachmentFileLine })
        #expect(!subviews(missingRow).contains { $0.accessibilityIdentifier == "message-attachment-preview" })
    }

    @Test func undecodableMovieKeepsItsDurationAndAnOpenableTile() async throws {
        let poster = await ChatLibraryVideo.poster(at: VideoSamples.movie, assetIdentifier: nil)
        #expect(poster.video.durationLabel == "0:01")
        #expect(poster.image == nil, "the simulator cannot render this original Motion JPEG frame")
        let trayChip = AttachmentTrayChip(attachment: try trayVideo(poster, movie: VideoSamples.movie))
        #expect(trayChip.isPhotoTile)
        #expect(!trayChip.showsImageThumbnail)
        let row = sentRow(message(videoRecord(poster)))
        let button = try #require(subviews(row).compactMap { $0 as? UIControl }.first {
            $0.accessibilityIdentifier == "message-attachment-preview"
        })
        #expect(button.isEnabled)
        #expect(button.accessibilityLabel?.contains("0:01") == true)
    }

    @Test func aTrayVideoOpensInTheSharedFullScreenReader() async throws {
        let folder = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = ChatListComputer()
        let chat = AlfonChatViewController(agentLabel: "Review", session: "video-review-\(UUID())",
            client: host,
            harness: "broca", levelWiring: .fixture(), store: SentMessageStore(directory: folder.appendingPathComponent("Sent")),
            outbox: .scratch(), copies: ChatListCopies(directory: folder.appendingPathComponent("Conversations")),
            sessionRoute: .occipital)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = chat
        window.makeKeyAndVisible()
        defer {
            chat.dismiss(animated: false)
            window.isHidden = true
            previous?.makeKey()
        }
        let poster = await ChatLibraryVideo.poster(at: VideoSamples.movie, assetIdentifier: nil)
        chat.presentComposerPhoto(try trayVideo(poster, movie: VideoSamples.movie))
        let reader = try #require(chat.presentedViewController as? ChatDocumentReaderController)
        #expect(reader.modalPresentationStyle == .fullScreen)
        guard case let .video(title, mime, _, model) = reader.content else {
            Issue.record("The shared reader did not open a video.")
            return
        }
        #expect(title == "IMG_0042.MOV")
        #expect(mime == "video/quicktime")
        #expect(model.address == nil)
    }

    @Test func attachmentsAtPhoneWidthInLightAndDark() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MOCK_RENDER_DIR"] ?? env["TEST_RUNNER_MOCK_RENDER_DIR"], !path.isEmpty else { return }
        let destination = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let scratch = try VideoSamples.scratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let movie = try await writeMovie(in: scratch)
        let poster = await ChatLibraryVideo.poster(at: movie, assetIdentifier: nil)
        try #require(poster.image != nil)
        let file = SentAttachment(filename: "Architecture review — delivery notes and appendices.pdf",
                                  mime: "application/pdf", encodedByteCount: 7_100_000, thumbnail: nil)
        let photo = SentAttachment(filename: "Ridge.jpg", mime: "image/jpeg", encodedByteCount: 7_100_000,
                                   thumbnail: landscape().jpegData(compressionQuality: 0.9))
        let video = videoRecord(poster)

        for style in [UIUserInterfaceStyle.light, .dark] {
            let tray = AttachmentTrayView()
            tray.configure(attachments: [try trayVideo(poster, movie: movie)])
            tray.frame = CGRect(x: 16, y: 16, width: width - 32, height: tray.height(for: width))
            try capture(tray, name: "video-tray", style: style, at: destination)

            for (name, attachment, active) in [("video-uploading", video, true), ("video-done", video, false),
                                                 ("file-uploading", file, true), ("photo-uploading", photo, true)] {
                var record = message(attachment)
                if active { record.standing = .init(progress: [0: progress]) }
                let row = sentRow(record)
                row.frame.origin.y = 16
                try capture(row, name: name, style: style, at: destination)
            }
        }
    }

    private func trayVideo(_ poster: (video: ChatLibraryVideo, image: Data?), movie: URL) throws -> StagedComposerAttachment {
        var attachment = MessageAttachment(mime: "video/quicktime", filename: "IMG_0042.MOV",
                                           file: try ChatAttachmentFile.measure(movie))
        attachment.libraryVideo = poster.video
        return StagedComposerAttachment(attachment: attachment, preview: poster.image)
    }

    private func videoRecord(_ poster: (video: ChatLibraryVideo, image: Data?)) -> SentAttachment {
        var video = SentAttachment(filename: "IMG_0042.MOV", mime: "video/quicktime", encodedByteCount: 7_100_000,
                                   thumbnail: poster.image)
        video.libraryVideo = poster.video
        video.libraryVideoAvailable = true
        return video
    }

    private func message(_ attachment: SentAttachment) -> SentMessage {
        SentMessage(text: "For the review", attachments: [attachment])
    }

    private func height(_ message: SentMessage) -> CGFloat {
        TranscriptRowView.height(entry: .sent(message), width: width)
    }

    private func sentRow(_ message: SentMessage) -> TranscriptRowView {
        let row = TranscriptRowView(frame: CGRect(x: 0, y: 0, width: width, height: height(message)))
        row.render(entry: .sent(message), onSelectCall: { _ in })
        row.layoutIfNeeded()
        return row
    }

    private func subviews(_ view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + subviews($0) } }

    private func writeMovie(in directory: URL) async throws -> URL {
        let url = directory.appendingPathComponent("poster.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let size = CGSize(width: 640, height: 360)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<4 {
            var pixels: CVPixelBuffer?
            try #require(CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height),
                         kCVPixelFormatType_32ARGB, nil, &pixels) == kCVReturnSuccess)
            let frame = try #require(pixels)
            CVPixelBufferLockBaseAddress(frame, [])
            let canvas = CGContext(data: CVPixelBufferGetBaseAddress(frame), width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(frame),
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
            if let image = landscape().cgImage {
                let height = size.width * CGFloat(image.height) / CGFloat(image.width)
                canvas?.draw(image, in: CGRect(x: 0, y: (size.height - height) / 2, width: size.width, height: height))
            }
            canvas?.setFillColor(UIColor(red: 0.95, green: 0.81, blue: 0.53, alpha: 1).cgColor)
            canvas?.fill(CGRect(x: 74 + 24 * index, y: 32, width: 24, height: 5))
            CVPixelBufferUnlockBaseAddress(frame, [])
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while !input.isReadyForMoreMediaData, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try #require(input.isReadyForMoreMediaData)
            try #require(adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: 2)))
        }
        writer.endSession(atSourceTime: CMTime(seconds: 2, preferredTimescale: 2))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed, "\(String(describing: writer.error))")
        return url
    }

    private func capture(_ view: UIView, name: String, style: UIUserInterfaceStyle, at directory: URL) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let size = CGSize(width: width, height: view.frame.maxY + 16)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = style
        let host = UIViewController()
        window.rootViewController = host
        host.view.backgroundColor = AgentPagePalette.UIColors.paper
        host.view.addSubview(view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKey() }
        window.layoutIfNeeded()
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let bounds = CGRect(origin: .zero, size: size)
        let png = UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let theme = style == .dark ? "dark" : "light"
        try png.write(to: directory.appendingPathComponent("\(name)-\(theme).png"), options: .atomic)
    }

    // A deterministic landscape keeps the progress scrim legible without
    // depending on the simulator's photo library or on a network image.
    private func landscape() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 420, height: 300)).image { renderer in
            let context = renderer.cgContext
            let tones = [UIColor(red: 0.22, green: 0.42, blue: 0.56, alpha: 1),
                         UIColor(red: 0.94, green: 0.79, blue: 0.57, alpha: 1)]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: tones.map(\.cgColor) as CFArray, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 240), options: [.drawsAfterEndLocation])
            }
            for (offset, tone) in [UIColor(red: 0.30, green: 0.36, blue: 0.33, alpha: 1),
                                   UIColor(red: 0.17, green: 0.27, blue: 0.25, alpha: 1)].enumerated() {
                let y = CGFloat(20 * offset)
                context.move(to: CGPoint(x: 0, y: 195 + y))
                context.addLines(between: [CGPoint(x: 88, y: 176 + y), CGPoint(x: 161, y: 133 + y),
                    CGPoint(x: 226, y: 185 + y), CGPoint(x: 310, y: 151 + y), CGPoint(x: 420, y: 217 + y),
                    CGPoint(x: 420, y: 300), CGPoint(x: 0, y: 300)])
                context.closePath()
                context.setFillColor(tone.cgColor)
                context.fillPath()
            }
        }
    }
}
