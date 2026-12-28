import Photos
import PhotosUI
import Testing
import UIKit
import UniformTypeIdentifiers
import ImageIO
import PaperKit
@testable import Alfonso
@testable import AlfonsoTestSupport

// The composer's own photo grid, the thumbnail it hands the composer, and the
// permission routing in front of it.

@MainActor
private func solidImage(_ color: UIColor, side: CGFloat = 60) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        .image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
}

@MainActor
private func descendants<T: UIView>(of type: T.Type, in root: UIView) -> [T] {
    root.subviews.flatMap { child -> [T] in
        ((child as? T).map { [$0] } ?? []) + descendants(of: type, in: child)
    }
}

@MainActor
private func spin(_ seconds: Double) async {
    try? await Task.sleep(for: .milliseconds(Int(seconds * 1000)))
}

@MainActor
private func eventually(
    timeout: Double = 30, _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        await spin(0.02)
    }
    return condition()
}

/// A library of solid-colour pictures that answers every cell at once.
@MainActor
private final class FakePhotoGridLibrary: PhotoGridLibrary {
    private(set) var images: [UIImage]
    private var identifiers: [String]
    /// Bytes each loader returns; nil makes every full load fail.
    var fullImage: PhotoGridFullImage?
    /// How many times the grid asked to read the library again.
    private(set) var reloads = 0

    init(count: Int) {
        let colors: [UIColor] = [.systemRed, .systemGreen, .systemBlue, .systemOrange,
                                 .systemPurple, .systemTeal, .systemPink, .systemYellow]
        images = (0..<count).map { solidImage(colors[$0 % colors.count]) }
        identifiers = (0..<count).map { "photo-\($0)" }
    }

    /// Stops offering one picture, as when the reader stops sharing it.
    func remove(at index: Int) {
        images.remove(at: index)
        identifiers.remove(at: index)
    }

    func reload() { reloads += 1 }

    var count: Int { images.count }
    func identifier(at index: Int) -> String { identifiers[index] }

    func requestImage(
        at index: Int, targetSize: CGSize,
        handler: @escaping @MainActor (UIImage?, Bool) -> Void
    ) -> PhotoGridImageRequest? {
        handler(images[index], false)
        return nil
    }

    func cancel(_ request: PhotoGridImageRequest) {}
    func startCaching(indexes: [Int], targetSize: CGSize) {}
    func stopCaching(indexes: [Int], targetSize: CGSize) {}

    func fullImageLoader(for identifier: String) -> PhotoGridFullImageLoader {
        let full = fullImage
        return { full }
    }
}

/// Plays one permission answer and counts how often it was asked.
@MainActor
private final class FakeAuthorization: PhotoLibraryAuthorizing {
    var current: PHAuthorizationStatus
    let answer: PHAuthorizationStatus
    private(set) var requests = 0

    init(_ current: PHAuthorizationStatus, answer: PHAuthorizationStatus = .denied) {
        self.current = current
        self.answer = answer
    }

    func status() -> PHAuthorizationStatus { current }

    func request() async -> PHAuthorizationStatus {
        requests += 1
        current = answer
        return answer
    }

    /// How many times the system's sheet for choosing shared photos opened.
    private(set) var limitedChoices = 0
    /// What the reader does in that sheet.
    var onChooseLimited: (() -> Void)?

    func chooseLimitedPhotos(from controller: UIViewController) async {
        limitedChoices += 1
        onChooseLimited?()
    }
}

private actor AcceptingSender: AlfonChatSender {
    func availability() async -> AlfonChatAvailability { .available }
    func send(
        _ message: String, _ attachments: [MessageAttachment], clientMessageID _: String
    ) async throws -> EnqueueMessageOutcome { .delivered }
}

@MainActor
private struct GridScreen {
    let window: UIWindow
    let controller: AlfonChatViewController
    let bar: ScreenComposerContainer

    func tiles() -> [AttachmentTrayChip] {
        descendants(of: AttachmentTrayChip.self, in: bar)
    }

    /// The height the screen has given the bar in its page, before any
    /// layout pass applies it.
    var barHeight: CGFloat? { ComposerPageBarTestsHelpers.heightConstant(of: bar) }

    func finish() {
        controller.presentedViewController?.dismiss(animated: false)
        controller.viewWillDisappear(false)
        window.isHidden = true
        window.rootViewController = nil
    }
}

@MainActor
private func openScreen(
    acceptedMimeTypes: [String] = ["image/png", "image/jpeg"],
    photoPreparation: @escaping PhotoAttachmentPreparation = { data, filename, capability in
        AttachmentPreparer.prepare(data: data, filename: filename, capability: capability)
    }
) async throws -> GridScreen {
    let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let controller = AlfonChatViewController(
        agentLabel: "Grid", session: "ses_photo_grid_\(UUID().uuidString)",
        sender: AcceptingSender(), client: occipitalTestReader(ChatListComputer([
            .chat(isWorking: false, ["acceptsAttachments": true, "acceptedMimeTypes": acceptedMimeTypes]),
        ])),
        harness: ConversationHarness.chat, levelWiring: .fixture(),
        store: SentMessageStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)),
        copies: ChatListCopies(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)),
        photoPreparation: photoPreparation, sessionRoute: .occipital)
    let window = UIWindow(windowScene: scene)
    window.frame = scene.screen.bounds
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.loadViewIfNeeded()
    controller.viewWillAppear(false)
    controller.viewDidAppear(false)
    let bar = try #require(
        descendants(of: ScreenComposerContainer.self, in: controller.view).first,
        "the bar isn't in the screen's page")
    return GridScreen(window: window, controller: controller, bar: bar)
}

@MainActor
@Suite(.serialized)
struct ComposerPhotoPreviewTests {
    @Test(arguments: [["image/png"], ["image/jpeg"], ["text/plain"], ["application/pdf"], []])
    func drawIsOfferedExactlyWherePhotoIs(acceptedMimeTypes: [String]) async throws {
        let screen = try await openScreen(acceptedMimeTypes: acceptedMimeTypes)
        defer { screen.finish() }
        #expect(await eventually { screen.controller.isReadyForSubmitTesting })
        let tiles = screen.controller.creaturePanelTiles
        #expect(tiles.contains(.draw) == tiles.contains(.photo))
        #expect(tiles.contains(.photo), "Occipital project uploads always offer Photos")
        #expect(tiles.contains(.draw), "Occipital project uploads always offer Draw")
    }

    private func openDrawing(_ screen: GridScreen) async throws -> ComposerPhotoMarkupViewController {
        #expect(await eventually { screen.controller.creaturePanelTiles.contains(.draw) })
        screen.controller.openCreaturePanelTile(.draw)
        let editor = try #require(screen.controller.presentedViewController as? ComposerPhotoMarkupViewController)
        #expect(await eventually { !editor.isBeingPresented })
        return editor
    }

    @Test func doneOnAnEmptyDrawingDiscardsThePage() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let editor = try await openDrawing(screen)
        #expect(editor.canvas.markup?.contentsRenderFrame.isEmpty == true)
        editor.doneButton.sendActions(for: .touchUpInside)
        #expect(await eventually { screen.controller.presentedViewController == nil })
        #expect(screen.tiles().isEmpty)
    }

    @Test func cancellingADrawingDiscardsItsContents() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let editor = try await openDrawing(screen)
        try addBlueRectangle(editor)
        editor.cancelButton.sendActions(for: .touchUpInside)
        #expect(await eventually { screen.controller.presentedViewController == nil })
        #expect(screen.tiles().isEmpty)
    }

    @Test func doneOnADrawingStagesOneScreenSizedPhotoThroughPhotoPreparation() async throws {
        let inputs = PreparedInputs()
        let screen = try await openScreen { data, filename, capability in
            await inputs.record(data)
            return await Task.detached {
                AttachmentPreparer.prepare(data: data, filename: filename, capability: capability)
            }.value
        }
        defer { screen.finish() }
        let editor = try await openDrawing(screen)
        let display = screen.window.windowScene!.screen
        let pixelSize = CGSize(width: display.bounds.width * display.scale,
                               height: display.bounds.height * display.scale)
        #expect(editor.canvas.markup?.bounds.size == display.bounds.size)
        try addBlueRectangle(editor, photoWidth: pixelSize.width)
        editor.doneButton.sendActions(for: .touchUpInside)
        #expect(await eventually {
            screen.controller.presentedViewController == nil
                && screen.tiles().first?.attachment.preparedAttachment != nil
        })
        #expect(screen.tiles().count == 1)
        let attachment = try #require(screen.tiles().first?.attachment)
        let flattened = try #require(attachment.sourceImageData)
        let image = try #require(UIImage(data: flattened)?.cgImage)
        #expect(image.width == Int(pixelSize.width))
        #expect(image.height == Int(pixelSize.height))
        #expect(try pixel(image, x: 200, y: 200) == [0, 0, 255, 255])
        #expect(try pixel(image, x: 20, y: 20) == [255, 255, 255, 255])
        #expect(attachment.preview != nil)
        #expect(attachment.transcriptThumbnail == attachment.preview)
        #expect(screen.tiles().first?.displayedImage != nil)
        #expect(attachment.preparedAttachment?.filename == "drawing.png")
        #expect(await inputs.data == [flattened])
    }

    @Test func blankPaperIsWhiteInBothAppearances() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var lightPixels: Data?
        for style in [UIUserInterfaceStyle.light, .dark] {
            let window = UIWindow(windowScene: scene)
            window.frame = scene.screen.bounds
            window.overrideUserInterfaceStyle = style
            defer { window.isHidden = true; window.rootViewController = nil }
            let editor = try #require(ComposerPhotoMarkupViewController(
                blankPage: scene.screen.bounds.size, scale: scene.screen.scale))
            window.rootViewController = editor
            window.makeKeyAndVisible()
            editor.view.layoutIfNeeded()
            await spin(0.5)
            let data = try #require(await editor.flattenedImageData())
            let image = try #require(UIImage(data: data)?.cgImage)
            #expect(try pixel(image, x: image.width / 2, y: image.height / 2) == [255, 255, 255, 255])
            if style == .light { lightPixels = data } else { #expect(data == lightPixels) }
            #expect(editor.areSystemToolsVisible)
            try export(window, name: "draw-blank-\(style == .dark ? "dark" : "light")")
        }
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func renderCreaturePanelWithDraw(style: UIUserInterfaceStyle) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = style
        defer { window.isHidden = true; window.rootViewController = nil }
        let controller = CreaturePanelMockViewController(head: .runner, state: .panel)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        #expect(await eventually { controller.isReady })
        #expect(descendants(of: CreaturePanelTileControl.self, in: controller.view).contains { $0.tile == .draw })
        await spin(0.5)
        try export(window, name: "draw-panel-\(style == .dark ? "dark" : "light")")
    }

    @Test(arguments: ["Add Text", "Add Shape", "Add Sticker"])
    func insertionMenuAddsContentThatFlattensAtPhotoSize(title: String) async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // A patterned photo makes inserted content distinguishable from the background.
        let data = UIGraphicsImageRenderer(size: CGSize(width: 4200, height: 1200), format: format).pngData { context in
            for y in stride(from: 0, to: 1200, by: 100) {
                for x in stride(from: 0, to: 4200, by: 100) {
                    ((x + y) % 200 == 0 ? UIColor.orange : UIColor.white).setFill()
                    context.fill(CGRect(x: x, y: y, width: 100, height: 100))
                }
            }
        }
        let chip = try await stage(screen, data: data)
        let preview = try await open(screen, chip: chip)
        preview.markupButton.sendActions(for: .touchUpInside)
        let editor = try #require(preview.presentedViewController as? ComposerPhotoMarkupViewController)
        #expect(await eventually { !editor.isBeingPresented })
        let before = try #require(await editor.flattenedImageData())
        editor.showShapes()
        #expect(await eventually { editor.presentedViewController is MarkupEditViewController })
        let menu = try #require(editor.presentedViewController as? MarkupEditViewController)
        let label = try #require(descendants(of: UILabel.self, in: menu.view).first { $0.text == title })
        let row = try #require(label.superview?.superview as? UIControl)
        row.sendActions(for: .touchUpInside)
        switch title {
        case "Add Text":
            #expect(await eventually { editor.canvas.markup?.featureSet.contains(.text) == true })
        case "Add Shape":
            #expect(await eventually { editor.presentedViewController != nil && editor.presentedViewController !== menu })
            let shapes = try #require(editor.presentedViewController)
            let rectangle = try #require(descendants(of: UIControl.self, in: shapes.view).first {
                $0.accessibilityLabel == "Rectangle"
            })
            rectangle.sendActions(for: .touchUpInside)
            #expect(await eventually { editor.canvas.markup?.featureSet.shapes.contains(.rectangle) == true })
        default:
            #expect(await eventually { editor.presentedViewController != nil && editor.presentedViewController !== menu })
            // Sticker selection is hosted by a system service. Insert an image through
            // PaperKit's public API, standing in for the picker returning a sticker,
            // so the test doesn't depend on a user's sticker library.
            editor.presentedViewController?.dismiss(animated: false)
            var sticker = PaperMarkup(bounds: CGRect(x: 0, y: 0, width: 128, height: 128))
            sticker.insertNewImage(try #require(solidImage(.magenta, side: 128).cgImage),
                                   frame: CGRect(x: 0, y: 0, width: 128, height: 128))
            editor.canvas.markupEditViewController(menu, insertNewContents: sticker)
            #expect(editor.canvas.markup?.featureSet.contains(.images) == true)
        }
        let flattened = try #require(await editor.flattenedImageData())
        let image = try #require(UIImage(data: flattened)?.cgImage)
        #expect(image.width == 4200)
        #expect(image.height == 1200)
        #expect(flattened != before, "the inserted content must be in the exported pixels")
        editor.dismiss(animated: false)
    }

    /// A shape added from the menu must cover a usable part of the photo however
    /// many pixels the photo has. PaperKit inserts shapes at a fixed size in the
    /// canvas's own units, so a canvas measured in a large photo's pixels made
    /// every new shape a speck.
    @Test func anAddedShapeIsSizedForTheScreenNotThePhotosPixels() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 4032, height: 3024), format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4032, height: 3024))
        }
        let chip = try await stage(screen, data: data)
        let preview = try await open(screen, chip: chip)
        preview.markupButton.sendActions(for: .touchUpInside)
        let editor = try #require(preview.presentedViewController as? ComposerPhotoMarkupViewController)
        #expect(await eventually { !editor.isBeingPresented })
        editor.showShapes()
        #expect(await eventually { editor.presentedViewController is MarkupEditViewController })
        let menu = try #require(editor.presentedViewController as? MarkupEditViewController)
        let label = try #require(descendants(of: UILabel.self, in: menu.view).first { $0.text == "Add Shape" })
        let row = try #require(label.superview?.superview as? UIControl)
        row.sendActions(for: .touchUpInside)
        #expect(await eventually { editor.presentedViewController != nil && editor.presentedViewController !== menu })
        let shapes = try #require(editor.presentedViewController)
        let rectangle = try #require(descendants(of: UIControl.self, in: shapes.view).first {
            $0.accessibilityLabel == "Rectangle"
        })
        rectangle.sendActions(for: .touchUpInside)
        #expect(await eventually { editor.canvas.markup?.featureSet.shapes.contains(.rectangle) == true })
        let markup = try #require(editor.canvas.markup)
        let shape = markup.contentsRenderFrame
        #expect(!shape.isEmpty)
        // A tenth of the photo's width or more reads as a shape to drag and resize.
        #expect(shape.width / markup.bounds.width >= 0.1,
                "shape \(shape) on a canvas of \(markup.bounds)")
        editor.dismiss(animated: false)
    }

    private actor PreparedInputs {
        var data: [Data] = []
        func record(_ input: Data) { data.append(input) }
    }

    private func photoData() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 4200, height: 1200), format: format).pngData {
            UIColor.orange.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 4200, height: 600))
            UIColor.green.setFill()
            $0.fill(CGRect(x: 0, y: 600, width: 4200, height: 600))
        }
    }

    /// Adds a filled blue rectangle that lands on photo pixels 100...500 across
    /// and 100...300 down. The canvas is in screen points, so the frame is scaled
    /// from the photo's pixels by the canvas's width over `photoWidth`.
    private func addBlueRectangle(_ editor: ComposerPhotoMarkupViewController, photoWidth: CGFloat = 4200) throws {
        var markup = try #require(editor.canvas.markup)
        let scale = markup.bounds.width / photoWidth
        markup.insertNewShape(
            configuration: ShapeConfiguration(type: .rectangle, fillColor: UIColor.blue.cgColor),
            frame: CGRect(x: 100 * scale, y: 100 * scale, width: 400 * scale, height: 200 * scale))
        editor.canvas.markup = markup
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes
    }
    private func stage(_ screen: GridScreen, data: Data) async throws -> AttachmentTrayChip {
        let ready = await eventually {
            screen.controller.isReadyForSubmitTesting
                && descendants(of: UIButton.self, in: screen.bar).contains {
                    $0.accessibilityIdentifier == "message-composer-attach" && $0.isEnabled && !$0.isHidden
                }
        }
        try #require(ready, "the fake transcript never made attachments available")
        #expect(screen.controller.stagePickedPhotoData(data) == nil)
        #expect(await eventually { screen.tiles().last?.attachment.preparedAttachment != nil })
        return try #require(screen.tiles().last)
    }

    private func open(_ screen: GridScreen, chip: AttachmentTrayChip) async throws
        -> ComposerPhotoPreviewViewController {
        #expect(chip.photoSourceView.gestureRecognizers?.contains { $0 is UITapGestureRecognizer } == true)
        chip.openPhoto()
        let preview = try #require(screen.controller.presentedViewController as? ComposerPhotoPreviewViewController)
        #expect(await eventually { !preview.isBeingPresented })
        return preview
    }

    @Test func tappingATrayPhotoOpensWithTheSharedInterruptibleTransitionAndPhotoZoom() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let chip = try await stage(screen, data: solidImage(.orange).pngData()!)
        let preview = try await open(screen, chip: chip)
        #expect(preview.attachment.id == chip.attachment.id)
        #expect(preview.modalPresentationStyle == .custom)
        #expect(preview.preferredTransition == nil)
        #expect(preview.zoomSourceView() === chip.photoSourceView)
        #expect(preview.transitioningDelegate?.animationController?(
            forPresented: preview, presenting: screen.controller, source: screen.controller) is TranscriptImageTransition)
        #expect(preview.scrollView.maximumZoomScale > 1)
        #expect(preview.scrollView.gestureRecognizers?.contains {
            ($0 as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
        } == true)
        #expect(preview.markupButton.isEnabled)
        preview.closeButton.sendActions(for: .touchUpInside)
        #expect(await eventually { screen.controller.presentedViewController == nil })
        #expect(screen.tiles().count == 1)
    }

    @Test func previewRemoveUsesTheSameRemovalAsTheTrayAndCloses() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let first = try await stage(screen, data: solidImage(.orange).pngData()!)
        let second = try await stage(screen, data: solidImage(.blue).pngData()!)
        let preview = try await open(screen, chip: first)
        preview.removeButton.sendActions(for: .touchUpInside)
        #expect(await eventually { screen.controller.presentedViewController == nil })
        #expect(screen.tiles().map(\.attachment.id) == [second.attachment.id])
        screen.tiles()[0].removeButton.sendActions(for: .touchUpInside)
        #expect(screen.tiles().isEmpty)
    }

    @Test func cancelMarkupLeavesEveryAttachmentFieldUnchanged() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let chip = try await stage(screen, data: solidImage(.orange).pngData()!)
        let original = chip.attachment
        let preview = try await open(screen, chip: chip)
        preview.markupButton.sendActions(for: .touchUpInside)
        let editor = try #require(preview.presentedViewController as? ComposerPhotoMarkupViewController)
        #expect(await eventually { !editor.isBeingPresented })
        try addBlueRectangle(editor)
        editor.cancelButton.sendActions(for: .touchUpInside)
        #expect(await eventually { preview.presentedViewController == nil })
        #expect(screen.tiles().first?.attachment == original)
        #expect(preview.attachment == original)
    }

    @Test func doneReplacesBytesAndPreviewAtSourcePixelsThenPreparesAndMarksEdited() async throws {
        let inputs = PreparedInputs()
        let screen = try await openScreen { data, filename, capability in
            await inputs.record(data)
            return await Task.detached {
                AttachmentPreparer.prepare(data: data, filename: filename, capability: capability)
            }.value
        }
        defer { screen.finish() }
        let original = photoData()
        let chip = try await stage(screen, data: original)
        #expect(chip.attachment.isEdited == false)
        #expect(UIImage(data: chip.attachment.preparedAttachment!.data)?.cgImage?.width == 4096)
        let preview = try await open(screen, chip: chip)
        preview.markupButton.sendActions(for: .touchUpInside)
        let editor = try #require(preview.presentedViewController as? ComposerPhotoMarkupViewController)
        #expect(await eventually { !editor.isBeingPresented })
        try addBlueRectangle(editor)
        editor.doneButton.sendActions(for: .touchUpInside)
        #expect(await eventually {
            screen.tiles().first?.attachment.isEdited == true
                && screen.tiles().first?.attachment.preparedAttachment != nil
                && preview.presentedViewController == nil
        })
        let edited = try #require(screen.tiles().first?.attachment)
        let flattened = try #require(edited.sourceImageData)
        let image = try #require(UIImage(data: flattened)?.cgImage)
        #expect(image.width == 4200)
        #expect(image.height == 1200)
        #expect(try pixel(image, x: 200, y: 200) == [0, 0, 255, 255])
        #expect(try pixel(image, x: 200, y: 1000) == [0, 255, 0, 255])
        #expect(flattened != original)
        #expect(edited.id == chip.attachment.id)
        #expect(edited.preview != chip.attachment.preview)
        #expect(edited.transcriptThumbnail == edited.preview)
        #expect(edited.displayImage == nil)
        #expect(screen.tiles().first?.displayedImage != nil)
        #expect(edited.preparedAttachment?.data != chip.attachment.preparedAttachment?.data)
        #expect(UIImage(data: edited.preparedAttachment!.data)?.cgImage?.width == 4096)
        #expect(await inputs.data == [original, flattened])
        #expect(preview.attachment == edited)
    }

    @Test func rotatedSourceIsFlattenedAtItsOrientedPixelSize() async throws {
        let source = try #require(UIImage(data: photoData())?.cgImage)
        let encoded = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            encoded, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, source, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let editor = try #require(ComposerPhotoMarkupViewController(data: encoded as Data))
        let data = try #require(await editor.flattenedImageData())
        let image = try #require(UIImage(data: data)?.cgImage)
        #expect(image.width == 1200)
        #expect(image.height == 4200)
    }

    @Test(arguments: [CGImagePropertyOrientation.up, .right])
    func markupStaysInTheTopLeftOfOrientedSourcePixels(orientation: CGImagePropertyOrientation) async throws {
        let source = try #require(UIImage(data: photoData())?.cgImage)
        let encoded = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            encoded, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, source,
                                  [kCGImagePropertyOrientation: orientation.rawValue] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let editor = try #require(ComposerPhotoMarkupViewController(data: encoded as Data))
        try addBlueRectangle(editor, photoWidth: orientation == .right ? 1200 : 4200)
        let data = try #require(await editor.flattenedImageData())
        let image = try #require(UIImage(data: data)?.cgImage)
        #expect(image.width == (orientation == .right ? 1200 : 4200))
        #expect(image.height == (orientation == .right ? 4200 : 1200))
        #expect(try pixel(image, x: 200, y: 200) == [0, 0, 255, 255])
        #expect(try pixel(image, x: image.width - 200, y: 200)[2] < 20)
        #expect(try pixel(image, x: 200, y: image.height - 200)[2] < 20)
        #expect(try pixel(image, x: image.width - 200, y: image.height - 200)[2] < 20)
        // Check the photo as well as the annotation: a right-oriented source has
        // its green lower half on the left and its orange upper half on the right.
        let green = try pixel(image, x: 50, y: image.height - 50)
        let orange = try pixel(image, x: image.width - 50, y: 50)
        #expect(green[0] < 20 && green[1] > 235 && green[2] < 20)
        #expect(orange[0] > 235 && orange[1] > 100 && orange[1] < 200 && orange[2] < 20)
    }

    @Test func screenRebuildRetainsSourcePixelsAndEditedIdentity() throws {
        let session = "ses_markup_cache_\(UUID().uuidString)"
        var edited = StagedComposerAttachment(attachment: MessageAttachment(
            mime: "image/png", filename: "image.png", data: solidImage(.blue).pngData()!))
        edited.sourceImageData = photoData()
        edited.isEdited = true
        ChatCompositionCache.shared.setStagedAttachments([edited], for: session)
        defer { ChatCompositionCache.shared.removeComposition(for: session) }
        let controller = AlfonChatViewController(
            agentLabel: "Draft", session: session, sender: AcceptingSender(), client: ChatListComputer(),
            harness: ConversationHarness.chat, levelWiring: .fixture())
        controller.loadViewIfNeeded()
        let chip = try #require(descendants(of: AttachmentTrayChip.self, in: controller.view).first)
        #expect(chip.attachment == edited)
        #expect(UIImage(data: chip.attachment.photoData!)?.cgImage?.width == 4200)
        let composition = ChatCompositionCache.shared.composition(for: session)
        #expect(composition.attachments == [edited.preparedAttachment!])
        controller.viewWillDisappear(false)
    }

    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func renderPreviewAndSystemMarkup(style: UIUserInterfaceStyle) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = style
        defer { window.isHidden = true; window.rootViewController = nil }
        let data = photoData()
        let preview = ComposerPhotoPreviewViewController(attachment: StagedComposerAttachment(
            attachment: MessageAttachment(mime: "image/png", filename: "Landscape.png", data: data)))
        window.rootViewController = preview
        window.makeKeyAndVisible()
        preview.view.layoutIfNeeded()
        await spin(0.5)
        let name = style == .dark ? "dark" : "light"
        try export(window, name: "preview-\(name)")
        preview.markupButton.sendActions(for: .touchUpInside)
        let editor = try #require(preview.presentedViewController as? ComposerPhotoMarkupViewController)
        #expect(await eventually { !editor.isBeingPresented })
        try addBlueRectangle(editor)
        await spin(0.5)
        #expect(editor.areSystemToolsVisible)
        let doneFrame = editor.doneButton.convert(editor.doneButton.bounds, to: editor.view)
        let cancelFrame = editor.cancelButton.convert(editor.cancelButton.bounds, to: editor.view)
        #expect(doneFrame.minY == cancelFrame.minY)
        #expect(doneFrame.maxY < editor.canvas.view.frame.minY)
        try export(window, name: "markup-\(name)")
        editor.showShapes()
        #expect(await eventually { editor.presentedViewController is MarkupEditViewController })
        await spin(0.5)
        try export(window, name: "markup-shapes-\(name)")
        let menu = try #require(editor.presentedViewController as? MarkupEditViewController)
        #expect(!editor.canvas.supportedFeatureSet.contains(.loupes))
        #expect(menu.supportedFeatureSet == editor.canvas.supportedFeatureSet)
        #expect(!descendants(of: UILabel.self, in: menu.view).contains { $0.text == "Add Loupe" })
        let popover = try #require(menu.popoverPresentationController)
        #expect(popover.delegate?.adaptivePresentationStyle?(for: popover,
            traitCollection: UITraitCollection(horizontalSizeClass: .compact)) == UIModalPresentationStyle.none)
        let menuFrame = menu.view.convert(menu.view.bounds, to: window)
        #expect(menuFrame.height < window.bounds.height / 2)
        let anchor: CGRect
        if let item = popover.sourceItem as? UIBarButtonItem, let button = item.customView {
            anchor = button.convert(button.bounds, to: window)
        } else {
            let source = try #require(popover.sourceView)
            anchor = source.convert(popover.sourceRect, to: window)
        }
        // UIKit rounds the menu edge and cross-window button frame to pixels separately.
        #expect(menuFrame.maxY <= anchor.minY + 1)
        // The palette draws in PencilKit's own window above the editor's, so a
        // menu reaching below the palette's top edge hides its last rows.
        let palette = editor.view.convert(editor.toolPaletteFrame, to: window)
        #expect(!palette.isNull)
        #expect(menuFrame.maxY <= palette.minY + 1)
        for title in ["Add Sticker", "Add Text", "Add Shape"] {
            let label = try #require(descendants(of: UILabel.self, in: menu.view).first { $0.text == title })
            let row = try #require(label.superview?.superview as? UIControl)
            let point = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: menu.view)
            // The menu's rows take taps once its presentation settles.
            let tapLandsOnRow = await eventually {
                guard let hit = menu.view.hitTest(point, with: nil) else { return false }
                return hit === row || hit.isDescendant(of: row)
            }
            #expect(tapLandsOnRow, "\(title)")
            #expect(row.isEnabled)
        }
        editor.presentedViewController?.dismiss(animated: false)
        editor.dismiss(animated: false)
    }

    private func export(_ window: UIWindow, name: String) throws {
        let data = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let directory = URL(fileURLWithPath: "/private/tmp/composer-photo-fix", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(name).png")
        try data.write(to: url)
        print("composer render: \(url.path)")
    }
}

// MARK: Permission

struct PhotoLibraryRouteTests {
    @Test func grantedOrLimitedAccessOpensTheGrid() {
        #expect(PhotoLibraryRoute(.authorized) == .grid)
        #expect(PhotoLibraryRoute(.limited) == .grid)
    }

    @Test func anUnansweredQuestionIsAskedFirst() {
        #expect(PhotoLibraryRoute(.notDetermined) == .askFirst)
    }

    /// A refusal is never asked about again, and never leaves the reader
    /// without a way to a photo.
    @Test func refusedOrRestrictedAccessOpensTheSystemPicker() {
        #expect(PhotoLibraryRoute(.denied) == .systemPicker)
        #expect(PhotoLibraryRoute(.restricted) == .systemPicker)
    }
}

@MainActor
@Suite(.serialized)
struct PhotoSourceRoutingTests {
    private func route(
        _ authorization: FakeAuthorization
    ) async throws -> (GridScreen, UIViewController?) {
        let screen = try await openScreen()
        screen.controller.photoLibraryAuthorization = authorization
        screen.controller.makePhotoGridLibrary = { FakePhotoGridLibrary(count: 6) }
        screen.controller.presentPhotoSource()
        _ = await eventually { screen.controller.presentedViewController?.isBeingPresented == false }
        return (screen, screen.controller.presentedViewController)
    }

    @Test func deniedAccessOpensTheSystemPickerWithoutAsking() async throws {
        let authorization = FakeAuthorization(.denied)
        let (screen, presented) = try await route(authorization)
        defer { screen.finish() }
        #expect(presented is PHPickerViewController,
            "denied access presented \(String(describing: presented)) instead of the system picker")
        #expect(authorization.requests == 0, "a refusal was asked about again")
    }

    @Test func aFirstAskThatIsRefusedFallsBackToTheSystemPicker() async throws {
        let authorization = FakeAuthorization(.notDetermined, answer: .denied)
        let (screen, presented) = try await route(authorization)
        defer { screen.finish() }
        #expect(authorization.requests == 1)
        #expect(presented is PHPickerViewController,
            "a refusal left \(String(describing: presented)) on screen")
    }

    @Test func aFirstAskThatIsGrantedLimitedOpensTheGrid() async throws {
        let authorization = FakeAuthorization(.notDetermined, answer: .limited)
        let (screen, presented) = try await route(authorization)
        defer { screen.finish() }
        #expect(authorization.requests == 1)
        #expect(presented is PhotoGridViewController)
    }
}

// MARK: Selection

struct PhotoGridSelectionTests {
    @Test func badgesNumberPicturesInTheOrderTheyWereChosen() {
        var selection = PhotoGridSelection(capacity: 4)
        #expect(selection.toggle("b") == .selected(1))
        #expect(selection.toggle("a") == .selected(2))
        #expect(selection.badge(for: "b") == 1)
        #expect(selection.badge(for: "a") == 2)
        #expect(selection.badge(for: "c") == nil)
        // Un-choosing the first renumbers the rest.
        #expect(selection.toggle("b") == .deselected)
        #expect(selection.badge(for: "a") == 1)
    }

    @Test func thePillReadsAllPhotosUntilSomethingIsChosen() {
        var selection = PhotoGridSelection(capacity: 4)
        #expect(selection.actionTitle == "All Photos")
        _ = selection.toggle("a")
        #expect(selection.actionTitle == "Add 1 photo")
        _ = selection.toggle("b")
        #expect(selection.actionTitle == "Add 2 photos")
    }

    /// Choosing stops at the room the message has left.
    @Test func aChoicePastTheRemainingRoomIsRefused() {
        var selection = PhotoGridSelection(capacity: 2)
        _ = selection.toggle("a")
        _ = selection.toggle("b")
        #expect(selection.toggle("c") == .refused)
        #expect(selection.order == ["a", "b"])
        #expect(selection.refusalText == "There is room for 2 more photos.")
        #expect(PhotoGridSelection(capacity: 0).refusalText.isEmpty == false)
    }
}

// MARK: The grid

@MainActor
@Suite(.serialized)
struct PhotoGridViewTests {
    private func showGrid(capacity: Int) async throws -> (UIWindow, PhotoGridViewController) {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let grid = PhotoGridViewController(library: FakePhotoGridLibrary(count: 12), capacity: capacity)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 386, height: 520)
        window.rootViewController = grid
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        grid.collectionView.layoutIfNeeded()
        return (window, grid)
    }

    private func cell(_ grid: PhotoGridViewController, _ index: Int) -> PhotoGridCell? {
        grid.collectionView.cellForItem(at: IndexPath(item: index, section: 0)) as? PhotoGridCell
    }

    @Test func threeSquareColumnsWithThinGaps() async throws {
        let (window, grid) = try await showGrid(capacity: 4)
        defer { window.isHidden = true }
        let first = try #require(cell(grid, 0))
        let second = try #require(cell(grid, 1))
        let fourth = try #require(cell(grid, 3))
        #expect(first.frame.width == first.frame.height)
        #expect(abs(second.frame.minX - first.frame.maxX - PhotoGridMetrics.cellSpacing) < 0.5)
        // The fourth picture starts the second row.
        #expect(abs(fourth.frame.minX - first.frame.minX) < 0.5)
        #expect(abs(fourth.frame.minY - first.frame.maxY - PhotoGridMetrics.cellSpacing) < 0.5)
    }

    @Test func choosingPutsANumberedBadgeOnTheCellAndRenamesThePill() async throws {
        let (window, grid) = try await showGrid(capacity: 4)
        defer { window.isHidden = true }
        #expect(grid.actionButton.accessibilityLabel == "All Photos")
        grid.toggle(itemAt: 2)
        grid.toggle(itemAt: 0)
        #expect(cell(grid, 2)?.badgeNumber == 1)
        #expect(cell(grid, 0)?.badgeNumber == 2)
        #expect(cell(grid, 1)?.badgeNumber == nil)
        #expect(grid.actionButton.accessibilityLabel == "Add 2 photos")
    }

    /// A tap past the cap changes nothing but shows the reader why.
    @Test func aTapPastTheCapShowsARefusalAndChoosesNothing() async throws {
        let (window, grid) = try await showGrid(capacity: 1)
        defer { window.isHidden = true }
        grid.toggle(itemAt: 0)
        #expect(grid.refusalLabel.alpha == 0)
        grid.toggle(itemAt: 1)
        #expect(cell(grid, 1)?.badgeNumber == nil)
        #expect(grid.selection.order == ["photo-0"])
        #expect(grid.actionButton.accessibilityLabel == "Add 1 photo")
        let shown = await eventually(timeout: 1) { grid.refusalLabel.alpha > 0.9 }
        #expect(shown, "the refusal was never shown")
        #expect(grid.refusalLabel.text == grid.selection.refusalText)
    }

    /// Add hands over the very image each chosen cell drew.
    @Test func addHandsOverTheImagesTheCellsDrew() async throws {
        let (window, grid) = try await showGrid(capacity: 4)
        defer { window.isHidden = true }
        var handed: [PhotoGridPick] = []
        grid.onAdd = { handed = $0 }
        grid.toggle(itemAt: 3)
        grid.toggle(itemAt: 1)
        grid.actionButton.sendActions(for: .touchUpInside)
        #expect(handed.map(\.identifier) == ["photo-3", "photo-1"])
        #expect(handed.first?.image === cell(grid, 3)?.imageView.image)
        #expect(handed.last?.image === cell(grid, 1)?.imageView.image)
        #expect(handed.allSatisfy { !$0.isDegraded })
    }

    @Test func allPhotosIsOfferedUntilSomethingIsChosen() async throws {
        let (window, grid) = try await showGrid(capacity: 4)
        defer { window.isHidden = true }
        var allPhotos = 0
        grid.onAllPhotos = { allPhotos += 1 }
        grid.actionButton.sendActions(for: .touchUpInside)
        #expect(allPhotos == 1)
    }

    @Test func theCardCoversTheLowerPartOfTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
        let card = PhotoGridMetrics.cardFrame(in: screen)
        #expect(abs(card.maxY - (screen.maxY - PhotoGridMetrics.cardInset)) < 0.5)
        #expect(abs(card.height / screen.height - PhotoGridMetrics.heightFraction) < 0.01)
        #expect(card.minX == PhotoGridMetrics.cardInset)
    }
}

// MARK: The composer's thumbnail

@MainActor
struct ComposerPhotoTileTests {
    private let pngBytes = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    @Test func aStagedPhotoMakesAPhotoRowAndAFileKeepsTheFileRow() {
        let photo = StagedComposerAttachment(provisionalFilename: "a.jpg")
        let file = StagedComposerAttachment(attachment: MessageAttachment(
            mime: "text/plain", filename: "notes.txt", data: Data("x".utf8)))
        #expect(ComposerAttachmentRow([]) == .none)
        #expect(ComposerAttachmentRow([file]) == .files)
        #expect(ComposerAttachmentRow([file, photo]) == .photos)
        #expect(ComposerMetrics.attachmentRowHeight(for: .files) == ComposerMetrics.attachmentRowHeight)
        #expect(ComposerMetrics.attachmentRowHeight(for: .photos)
            == ComposerMetrics.photoThumbnailInset - ComposerMetrics.capsuleVerticalInset
                + ComposerMetrics.photoThumbnailSide + ComposerMetrics.photoRowSpacing)
    }

    /// The thumbnail's corner shares a centre with the capsule's.
    @Test func theThumbnailCornerIsConcentricWithTheCapsule() {
        #expect(ComposerMetrics.photoThumbnailInset + ComposerMetrics.photoThumbnailCornerRadius
            == ComposerMetrics.capsuleMaximumCornerRadius)
    }

    @Test func aPhotoIsDrawnAsALargeTileFromItsDisplayImage() {
        let image = solidImage(.systemBlue)
        let chip = AttachmentTrayChip(attachment: StagedComposerAttachment(
            provisionalFilename: "a.jpg", displayImage: image))
        chip.layoutIfNeeded()
        #expect(chip.isPhotoTile)
        #expect(chip.displayedImage === image, "the tile did not draw the image it was handed")
        let size = chip.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        #expect(size.width == ComposerMetrics.photoThumbnailSide)
        #expect(size.height == ComposerMetrics.photoThumbnailSide)
        #expect(chip.removeButton is PhotoRemoveBadge)
    }

    @Test func aDocumentKeepsItsNamedChip() {
        let chip = AttachmentTrayChip(attachment: StagedComposerAttachment(
            attachment: MessageAttachment(mime: "text/plain", filename: "notes.txt", data: Data("x".utf8))))
        #expect(!chip.isPhotoTile)
        #expect(!(chip.removeButton is PhotoRemoveBadge))
        let size = chip.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        #expect(size.height == AttachmentTrayChip.height)
    }

    @Test func theBadgeRemovesItsOwnPhoto() {
        let tray = AttachmentTrayView()
        var removed: [UUID] = []
        tray.onRemove = { removed.append($0.id) }
        let first = StagedComposerAttachment(provisionalFilename: "a.jpg", preview: pngBytes)
        let second = StagedComposerAttachment(provisionalFilename: "b.jpg", preview: pngBytes)
        tray.configure(attachments: [first, second])
        tray.chips[1].removeButton.sendActions(for: .touchUpInside)
        #expect(removed == [second.id])
        #expect(tray.height(for: 300) == ComposerMetrics.photoThumbnailSide)
    }

    /// The bar places the photo row from `ComposerMetrics` alone: the tile's
    /// corner inset from the capsule, and the capsule as tall as the metrics say.
    @Test func theBarPlacesThePhotoRowFromTheMetrics() throws {
        let width: CGFloat = 402
        let field = ComposerTextField()
        field.font = .systemFont(ofSize: ComposerMetrics.pointSize)
        let bar = ScreenComposerContainer(field: field)
        let image = solidImage(.systemGreen)
        bar.setChrome(
            attachOffered: true, attachEnabled: true, attachmentSources: .photos,
            hasSendControl: true, isSending: false,
            attachments: [StagedComposerAttachment(provisionalFilename: "a.jpg", displayImage: image)])
        bar.setLayout(editing: true, stacked: false, hasSendControl: true, attachmentRow: .photos)
        bar.setTextHeight(ComposerMetrics.singleLineTextHeight)
        #expect(bar.requiredHeight == ComposerMetrics.capsuleBandHeight(
            textHeight: ComposerMetrics.singleLineTextHeight, editing: true, stacked: false,
            attachmentRow: .photos))
        bar.frame = CGRect(x: 0, y: 0, width: width, height: bar.requiredHeight)
        bar.layoutIfNeeded()
        let capsule = try #require(field.superview?.superview)
        let tile = try #require(descendants(of: AttachmentTrayChip.self, in: bar).first)
        let capsuleFrame = capsule.convert(capsule.bounds, to: bar)
        let tileFrame = tile.convert(tile.bounds, to: bar)
        let fieldFrame = field.convert(field.bounds, to: bar)
        #expect(abs(tileFrame.minY - capsuleFrame.minY - ComposerMetrics.photoThumbnailInset) < 0.5)
        #expect(abs(tileFrame.minX - capsuleFrame.minX - ComposerMetrics.photoThumbnailInset) < 0.5)
        #expect(abs(tileFrame.height - ComposerMetrics.photoThumbnailSide) < 0.5)
        #expect(fieldFrame.minY >= tileFrame.maxY + ComposerMetrics.photoRowSpacing - 0.5,
            "the text overlaps the thumbnail row")
        let expectedCapsule = ComposerMetrics.capsuleBandHeight(
            textHeight: ComposerMetrics.singleLineTextHeight, editing: true, stacked: false,
            attachmentRow: .photos) - ComposerMetrics.topGap - ComposerMetrics.bottomGap
        #expect(abs(capsuleFrame.height - expectedCapsule) < 0.5)
    }
}

// MARK: Instant thumbnails on the screen

@MainActor
private final class LoadCounter {
    var value = 0
}

@MainActor
@Suite(.serialized)
struct GridPhotoStagingTests {
    /// Staging from the grid puts the grid's own image in the composer before
    /// this call returns: before any frame is drawn, and before a single byte
    /// of the photo is read.
    @Test func theGridsImageIsInTheComposerBeforeTheCallReturns() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let image = solidImage(.systemPurple)
        let baseBand = try #require(screen.barHeight, "the bar has no height constraint")
        let loads = LoadCounter()
        let pick = PhotoGridPick(
            identifier: "photo-0", image: image, isDegraded: false,
            loadFullImage: { @MainActor in
                loads.value += 1
                try? await Task.sleep(for: .seconds(30))
                return nil
            })

        screen.controller.stageGridPhotos([pick])

        let tile = try #require(screen.tiles().first, "no thumbnail was staged")
        #expect(tile.isPhotoTile)
        #expect(tile.displayedImage === image, "the composer did not draw the grid's own image")
        #expect(loads.value == 0, "the full image was read before the thumbnail was shown")
        // The bar was told its new height in the same call.
        let expectedGrowth = ComposerMetrics.attachmentRowHeight(for: .photos)
        let band = try #require(screen.barHeight)
        #expect(abs(band - baseBand - expectedGrowth) < 0.5,
            "the bar grew by \(band - baseBand), not by the photo row's \(expectedGrowth)")
        #expect(abs(screen.bar.requiredHeight - band) < 0.5)
    }

    /// Add in the grid puts the chosen cells' images into the composer before
    /// the grid starts to leave, and gives the field focus back.
    @Test func addingFromTheGridStagesTheCellsImages() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let library = FakePhotoGridLibrary(count: 9)
        screen.controller.photoLibraryAuthorization = FakeAuthorization(.authorized)
        screen.controller.makePhotoGridLibrary = { library }
        screen.controller.presentPhotoSource()
        let presented = await eventually {
            screen.controller.presentedPhotoGrid?.isBeingPresented == false
        }
        let grid = try #require(screen.controller.presentedPhotoGrid, "the grid was not presented")
        #expect(presented)
        grid.toggle(itemAt: 4)
        grid.toggle(itemAt: 2)

        grid.actionButton.sendActions(for: .touchUpInside)

        let tiles = screen.tiles()
        #expect(tiles.count == 2)
        #expect(tiles.first?.displayedImage === library.images[4])
        #expect(tiles.last?.displayedImage === library.images[2])
        let dismissed = await eventually { screen.controller.presentedViewController == nil }
        #expect(dismissed, "the grid did not close after Add")
    }

    /// A photo from the system picker is drawn from the thumbnail read out of
    /// its file, without waiting for its preparation, which here never ends.
    ///
    /// The photo is square, so that quick thumbnail is already sharp enough to
    /// keep and nothing else is asked to draw one: a picture in the tile can
    /// only have come from the file's thumbnail.
    @Test func aSystemPickerPhotoIsDrawnBeforeItIsPrepared() async throws {
        let screen = try await openScreen(photoPreparation: { _, _, _ in
            try? await Task.sleep(for: .seconds(60))
            return nil
        })
        defer { screen.finish() }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".jpg")
        let jpeg = try #require(solidImage(.systemTeal, side: 1200).jpegData(compressionQuality: 0.8))
        try jpeg.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let provider = NSItemProvider()
        provider.registerFileRepresentation(
            forTypeIdentifier: UTType.jpeg.identifier, fileOptions: [], visibility: .all
        ) { completion in
            completion(url, false, nil)
            return nil
        }

        screen.controller.stagePickedPhotoProviders([provider])
        #expect(screen.tiles().count == 1, "the pick was not staged at once")

        let drawn = await eventually { screen.tiles().first?.displayedImage != nil }
        #expect(drawn, "the tile stayed blank while the photo was being prepared")
        #expect(screen.tiles().first?.attachment.isPreparing == true,
            "the test's preparation finished, so it cannot tell who drew the tile")
    }
}

/// The Choose photos row of the photo grid. While the app may see only some
/// photos, iOS's own prompt to share more is turned off, because it came up
/// the first time the grid opened after every launch, and the grid offers
/// the system's sheet for choosing them in a row above the photos instead.
@MainActor
@Suite(.serialized)
struct PhotoGridLimitedAccessTests {
    /// The prompt is turned off in the app's Info.plist.
    @Test func theSystemPromptToShareMorePhotosIsTurnedOff() {
        #expect(Bundle.main.object(
            forInfoDictionaryKey: "PHPhotoLibraryPreventAutomaticLimitedAccessAlert") as? Bool == true)
    }

    /// With access to some photos, the grid shows the row, and its button
    /// opens the system's sheet and then reads the library again.
    @Test func limitedAccessOffersChoosePhotosAboveThePhotos() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let library = FakePhotoGridLibrary(count: 9)
        let authorization = FakeAuthorization(.limited)
        let grid = try await presentGrid(on: screen, library: library, authorization: authorization)

        let row = try #require(Self.choosePhotosRow(in: grid), "no Choose photos row above a limited library")
        row.chooseButton.sendActions(for: .touchUpInside)

        let chose = await eventually { authorization.limitedChoices == 1 && library.reloads == 1 }
        #expect(chose, "Choose photos didn't open the system's sheet and read the library again")
    }

    /// With access to every photo, there is nothing to choose, so no row.
    @Test func fullAccessOffersNoChoosePhotosRow() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let grid = try await presentGrid(
            on: screen, library: FakePhotoGridLibrary(count: 9), authorization: FakeAuthorization(.authorized))

        #expect(grid.onChoosePhotos == nil)
        #expect(Self.choosePhotosRow(in: grid) == nil, "a library shared in full shows the Choose photos row")
    }

    /// A chosen picture the reader stops sharing is no longer chosen, and the
    /// grid shows the photos still shared.
    @Test func aPhotoNoLongerSharedLeavesTheChoice() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let library = FakePhotoGridLibrary(count: 9)
        let authorization = FakeAuthorization(.limited)
        let grid = try await presentGrid(on: screen, library: library, authorization: authorization)
        grid.toggle(itemAt: 4)
        grid.toggle(itemAt: 2)
        #expect(grid.selection.order == ["photo-4", "photo-2"])
        authorization.onChooseLimited = { library.remove(at: 4) }

        let row = try #require(Self.choosePhotosRow(in: grid))
        row.chooseButton.sendActions(for: .touchUpInside)
        let reloaded = await eventually { library.reloads == 1 }
        #expect(reloaded, "the grid didn't read the library again")

        #expect(grid.selection.order == ["photo-2"], "a photo no longer shared stayed chosen")
        grid.collectionView.layoutIfNeeded()
        #expect(grid.collectionView.numberOfItems(inSection: 0) == 8)
        #expect(grid.actionButton.accessibilityLabel == "Add 1 photo")
    }

    private func presentGrid(
        on screen: GridScreen, library: FakePhotoGridLibrary, authorization: FakeAuthorization
    ) async throws -> PhotoGridViewController {
        screen.controller.photoLibraryAuthorization = authorization
        screen.controller.makePhotoGridLibrary = { library }
        screen.controller.presentPhotoSource()
        let presented = await eventually {
            screen.controller.presentedPhotoGrid?.isBeingPresented == false
        }
        #expect(presented, "the grid wasn't presented")
        return try #require(screen.controller.presentedPhotoGrid)
    }

    private static func choosePhotosRow(in grid: PhotoGridViewController) -> PhotoGridLimitedAccessRow? {
        grid.collectionView.layoutIfNeeded()
        return grid.collectionView.visibleSupplementaryViews(
            ofKind: UICollectionView.elementKindSectionHeader).first as? PhotoGridLimitedAccessRow
    }
}

extension GridPhotoStagingTests {
    @Test func gridPreparationPreservesTheAssetVersionForTheViewer() async throws {
        let screen = try await openScreen()
        defer { screen.finish() }
        let loaded = await eventually { screen.controller.isReadyForSubmitTesting }
        try #require(loaded)
        let image = solidImage(.systemBlue)
        let bytes = try #require(image.pngData())
        let reference = SentPhotoLibraryReference(localIdentifier: "chosen-asset",
                                                   modificationDate: Date(timeIntervalSince1970: 123))
        screen.controller.stageGridPhotos([PhotoGridPick(
            identifier: reference.localIdentifier, image: image, isDegraded: false,
            loadFullImage: { PhotoGridFullImage(data: bytes, filename: "chosen.png", libraryReference: reference) })])
        let ready = await eventually { screen.tiles().first?.attachment.preparedAttachment != nil }
        #expect(ready)
        #expect(screen.tiles().first?.attachment.preparedAttachment?.libraryReference == reference)
    }
}
