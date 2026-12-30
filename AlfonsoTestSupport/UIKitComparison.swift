import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Commit only accessibility references. Render the before PNGs from the commit
/// the UIKit port starts from; keep them and the pixel diffs as review artifacts.
@MainActor
enum UIKitComparison {
    static let renderScale: CGFloat = 2

    /// Width of the dark glyph in a light button, in points. Checking the
    /// reserved image frame alone would miss a symbol drawn outside it.
    static func darkInkWidth(of button: UIView, in window: UIWindow) throws -> CGFloat {
        let capture = try Self.capture(window)
        let rect = button.convert(button.bounds, to: window)
            .applying(CGAffineTransform(scaleX: renderScale, y: renderScale)).integral
        guard let image = UIImage(data: capture.png)?.cgImage,
              let crop = image.cropping(to: rect),
              let context = CGContext(data: nil, width: crop.width, height: crop.height,
                bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pointer = context.data else { throw Failure.invalidImage }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let data = pointer.assumingMemoryBound(to: UInt8.self)
        let columns = withExtendedLifetime(context) {
            (0..<crop.width).filter { x in
                (0..<crop.height).contains { y in data[(y * crop.width + x) * 4] < 110 }
            }
        }
        guard let first = columns.first, let last = columns.last else { throw Failure.incompleteRender }
        return CGFloat(last - first + 1) / renderScale
    }

    struct Element: Codable, Equatable {
        var label: String?
        var value: String?
        var traits: UInt64
        var customActions: [String]
        var accessibilityIdentifier: String?
        var frame: CGRect?
        var readingOrder: Int

        func differences(from reference: Self) -> [String] {
            var fields: [String] = []
            if label != reference.label { fields.append("label") }
            if value != reference.value { fields.append("value") }
            if traits != reference.traits { fields.append("traits") }
            if customActions != reference.customActions { fields.append("customActions") }
            if accessibilityIdentifier != reference.accessibilityIdentifier { fields.append("accessibilityIdentifier") }
            if readingOrder != reference.readingOrder { fields.append("readingOrder") }
            switch (frame, reference.frame) {
            case let (a?, b?):
                if [a.minX - b.minX, a.minY - b.minY, a.width - b.width, a.height - b.height]
                    .contains(where: { abs($0) > 1 }) { fields.append("frame") }
            case (nil, nil): break
            default: fields.append("frame")
            }
            return fields
        }
    }

    struct Capture {
        let png: Data
        let accessibility: [Element]

        func writeAccessibility(to folder: URL, named name: String) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            var dump = try encoder.encode(accessibility)
            dump.append(0x0a)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try dump.write(to: Self.accessibilityURL(in: folder, named: name), options: .atomic)
        }

        fileprivate static func accessibilityURL(in folder: URL, named name: String) -> URL {
            folder.appendingPathComponent("\(name).ax.json")
        }
    }

    struct Truncation: Codable, Equatable {
        let text: String
        let visibleFrame: CGRect
        let lineLimit: Int
        let viewClass: String

        var description: String {
            "Truncated native text \(String(reflecting: text)) (\(viewClass), \(lineLimit == 0 ? "unlimited" : String(lineLimit)) lines, \(visibleFrame))"
        }
    }

    struct ReviewArtifacts {
        let folder: URL
        private let referencePNGFolder: URL?

        init(folder: URL, referencePNGFolder: URL? = nil) {
            self.folder = folder
            self.referencePNGFolder = referencePNGFolder
        }

        init(area: String) {
            let root = TestFolders.repository
            let folder = root.appendingPathComponent(".cortexkit/internal-docs/uikit-port", isDirectory: true)
                .appendingPathComponent(area, isDirectory: true)
            let override = ProcessInfo.processInfo.environment["ALFONSO_UIKIT_PORT_REFERENCE_PNG_DIR"]
                .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            self.init(folder: folder, referencePNGFolder: override)
        }

        func writeReferencePNG(_ png: Data, named name: String) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: pngURL(in: folder, named: name), options: .atomic)
        }

        fileprivate func referencePNG(named name: String) -> URL? {
            [referencePNGFolder, folder].compactMap { $0 }.lazy.map { pngURL(in: $0, named: name) }
                .first { FileManager.default.fileExists(atPath: $0.path) }
        }

        fileprivate func write(_ diff: PixelDiff, named name: String) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try diff.png.write(to: folder.appendingPathComponent("\(name).diff.png"), options: .atomic)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(diff.regions).write(to: folder.appendingPathComponent("\(name).diff.json"), options: .atomic)
        }

        @MainActor fileprivate func writeTruncations(_ issues: [Truncation], after: Data, named name: String) throws {
            let directory = folder.appendingPathComponent("truncation/\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(issues).write(to: directory.appendingPathComponent("labels.json"), options: .atomic)
            let before = referencePNG(named: name).flatMap { try? Data(contentsOf: $0) }
            let images = [("before", before), ("after", after)].compactMap { side, data in
                data.flatMap(UIImage.init(data:)).flatMap(\.cgImage).map { (side, $0) }
            }
            for (index, issue) in issues.enumerated() {
                let rect = issue.visibleFrame.insetBy(dx: -8, dy: -6)
                    .applying(CGAffineTransform(scaleX: renderScale, y: renderScale)).integral
                for (side, image) in images {
                    let imageBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                    guard let crop = image.cropping(to: rect.intersection(imageBounds)),
                          let png = UIImage(cgImage: crop).pngData() else { continue }
                    try png.write(to: directory.appendingPathComponent("\(index + 1)-\(side).png"), options: .atomic)
                }
            }
        }

        private func pngURL(in folder: URL, named name: String) -> URL {
            folder.appendingPathComponent("\(name).png")
        }
    }

    static func readAccessibility(from folder: URL, named name: String) throws -> [Element] {
        let data = try Data(contentsOf: Capture.accessibilityURL(in: folder, named: name))
        return try JSONDecoder().decode([Element].self, from: data)
    }

    /// Compares accessibility even if the optional picture is missing or unreadable.
    /// `select` filters both captures and can be supplied as an unlabeled trailing closure.
    /// `adjustReference` transforms only the recorded capture, before selection.
    static func compare(
        _ window: UIWindow, referenceIn folder: URL, named name: String, review: ReviewArtifacts? = nil,
        capture: Capture? = nil, allowTruncationOf: Set<String> = [],
        select: (([Element]) -> [Element])? = nil, adjustReference: (([Element]) -> [Element])? = nil
    ) throws -> [String] {
        let recorded = try readAccessibility(from: folder, named: name)
        let reference = adjustReference?(recorded) ?? recorded
        if capture == nil { window.layoutIfNeeded() }
        let actual = capture?.accessibility ?? accessibility(in: window)
        var differences = accessibilityDifferences(actual: select?(actual) ?? actual, reference: select?(reference) ?? reference)
        let review = review ?? ReviewArtifacts(area: folder.lastPathComponent)
        let cut = truncations(in: window).filter { !allowTruncationOf.contains($0.text) }
        if !cut.isEmpty {
            differences += cut.map(\.description)
            print("Native truncation in \(name): \(cut.count) label(s)")
            do { try review.writeTruncations(cut, after: capture?.png ?? renderPNG(window), named: name) }
            catch { print("Could not write truncation crops for \(name): \(error)") }
        }
        if let referencePNG = review.referencePNG(named: name) {
            do {
                let diff = try pixelDiff(from: Data(contentsOf: referencePNG), to: capture?.png ?? renderPNG(window))
                try review.write(diff, named: name)
            } catch {
                print("Could not write pixel review for \(name): \(error)")
            }
        }
        if !differences.isEmpty { keepChanged(capture, of: window, area: folder.lastPathComponent, named: name) }
        return differences
    }

    /// Keeps what a page that differs looks like now, when ALFONSO_CHANGED_PAGES names a folder. The full check on GitHub
    /// keeps it with its logs, so a page that changed on purpose needs no recording run of its own.
    static func keepChanged(_ capture: Capture? = nil, of window: UIWindow, area: String, named name: String) {
        guard let path = ProcessInfo.processInfo.environment["ALFONSO_CHANGED_PAGES"], !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(area, isDirectory: true)
        do {
            let seen = try capture ?? self.capture(window)
            try ReviewArtifacts(folder: folder).writeReferencePNG(seen.png, named: name)
            try seen.writeAccessibility(to: folder, named: name)
        } catch {
            print("Could not keep the changed page \(name): \(error)")
        }
    }

    /// UILabels hidden from VoiceOver (including a button's drawn title) can
    /// still be clipped. Inspect the drawn view tree, not the accessibility dump.
    static func truncations(in window: UIWindow) -> [Truncation] {
        var issues: [Truncation] = []
        var checked = Set<ObjectIdentifier>()
        let covers = presentedViews(in: window)
        func exposed(_ frame: CGRect, for view: UIView) -> Bool {
            let front = covers.lastIndex { view.isDescendant(of: $0) } ?? -1
            return !covers.dropFirst(front + 1).contains { cover in
                cover.convert(cover.bounds, to: window).contains(frame)
            }
        }
        func inspect(_ label: UILabel, size: CGSize, visible: CGRect) {
            guard !label.isHidden, label.alpha > 0.01, !visible.isEmpty,
                  exposed(visible, for: label),
                  checked.insert(ObjectIdentifier(label)).inserted,
                  let text = label.text, !text.isEmpty, textDoesNotFit(label, drawingSize: size) else { return }
            issues.append(Truncation(text: text, visibleFrame: visible, lineLimit: label.numberOfLines,
                viewClass: String(describing: type(of: label))))
        }
        func visit(_ view: UIView, clip: CGRect) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let frame = view.convert(view.bounds, to: window)
            let visible = frame.intersection(clip)
            let bounds = view.clipsToBounds ? visible : clip
            guard !bounds.isEmpty else { return }
            if let button = view as? UIButton, let title = button.titleLabel, title.window === window {
                // Use the title view's laid-out rectangle, not the control's
                // intrinsic title size or an estimate based on its insets.
                let titleFrame = title.convert(title.bounds, to: window)
                let drawing = button.clipsToBounds ? title.convert(button.bounds, from: button).intersection(title.bounds) : title.bounds
                inspect(title, size: drawing.size, visible: titleFrame.intersection(bounds))
            }
            if let label = view as? UILabel { inspect(label, size: label.bounds.size, visible: visible) }
            for child in view.subviews { visit(child, clip: bounds) }
        }
        visit(window, clip: window.bounds)
        return issues
    }

    private static func presentedViews(in window: UIWindow) -> [UIView] {
        var seen = Set<ObjectIdentifier>()
        var presented: [UIView] = []
        func visit(_ controller: UIViewController) {
            guard seen.insert(ObjectIdentifier(controller)).inserted else { return }
            for child in controller.children { visit(child) }
            if let sheet = controller.presentedViewController, !seen.contains(ObjectIdentifier(sheet)) {
                if let view = sheet.presentationController?.presentedView ?? sheet.viewIfLoaded,
                   view.window === window, !view.isHidden, view.alpha > 0.01,
                   sheet.presentationController is UISheetPresentationController
                    || (view.backgroundColor?.resolvedColor(with: view.traitCollection).cgColor.alpha ?? 0) >= 0.99 {
                    presented.append(view)
                }
                visit(sheet)
            }
        }
        if let root = window.rootViewController { visit(root) }
        return presented
    }

    private static func textDoesNotFit(_ label: UILabel, drawingSize: CGSize) -> Bool {
        guard let plain = label.text, let font = label.font else { return false }
        guard drawingSize.width > 0, drawingSize.height > 0 else { return true }
        var lacksNativeHeight = false
        if label.numberOfLines != 1 {
            // UILabel needs the full wrapped height at the drawing width.
            // Even a fraction of a point can cost the entire last line.
            let needed = label.sizeThatFits(CGSize(width: drawingSize.width, height: .greatestFiniteMagnitude)).height
            if needed > drawingSize.height + 0.001,
               !sameWrappedLabelInk(label, at: drawingSize, tallerHeight: needed) {
                lacksNativeHeight = true
            }
        }
        let content = NSMutableAttributedString(attributedString: label.attributedText ?? NSAttributedString(string: plain))
        let range = NSRange(location: 0, length: content.length)
        let wrapping: NSLineBreakMode = label.lineBreakMode == .byCharWrapping ? .byCharWrapping : .byWordWrapping
        // An unstyled run uses the displayed label font; keep explicit fonts,
        // kerning and paragraph breaks from an attributed button title.
        content.enumerateAttribute(.font, in: range) { value, run, _ in
            if value == nil { content.addAttribute(.font, value: font, range: run) }
        }
        // Lay out the original text without an ellipsis, then ask how much
        // fits. TextKit treats a truncation mode as a one-line paragraph;
        // UILabel instead wraps until it reaches the label's line limit.
        content.enumerateAttribute(.paragraphStyle, in: range) { value, run, _ in
            let paragraph = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            paragraph.lineBreakMode = wrapping
            content.addAttribute(.paragraphStyle, value: paragraph, range: run)
        }
        let storage = NSTextStorage(attributedString: content)
        let layout = NSLayoutManager()
        // UIKit can align a fractional baseline within the physical pixel.
        // Give the line-fragment height that same allowance, never the width.
        let pixel = 1 / max(1, label.traitCollection.displayScale)
        let container = NSTextContainer(size: CGSize(width: drawingSize.width, height: drawingSize.height + pixel))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = label.numberOfLines
        container.lineBreakMode = wrapping
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        func fits() -> Bool {
            layout.ensureLayout(for: container)
            let glyphs = layout.glyphRange(for: container)
            let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            guard NSMaxRange(chars) == storage.length else { return false }
            var truncated = false
            layout.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, glyphRange, stop in
                if layout.truncatedGlyphRange(inLineFragmentForGlyphAt: glyphRange.location).location != NSNotFound
                    || used.width > container.size.width + 0.001 {
                    truncated = true
                    stop.pointee = true
                }
            }
            return !truncated
        }
        if fits(), !lacksNativeHeight { return false }
        // TextKit and UILabel can disagree by a fraction of a point where
        // the last glyph lands. Ask UILabel to draw both ways before treating
        // a small difference in the layout estimate as a visible cut.
        let larger = CGSize(width: drawingSize.width + 1, height: drawingSize.height + 1)
        container.size = CGSize(width: larger.width, height: larger.height + pixel)
        if !lacksNativeHeight, fits(), sameLabelInk(label, at: drawingSize, and: larger) { return false }
        if label.numberOfLines != 1, !isButtonTitle(label),
           sameWrappedLabelInk(label, at: drawingSize, tallerHeight: drawingSize.height, allLines: true) {
            // TextKit and UILabel choose line fragments differently after font
            // leading and pixel rounding. Compare UILabel's clipped rectangle
            // with all its ink at the same width, so lost lines still fail.
            return false
        }
        if lacksNativeHeight { return true }
        container.size = CGSize(width: drawingSize.width, height: drawingSize.height + pixel)
        guard label.adjustsFontSizeToFitWidth, label.numberOfLines == 1 else { return true }
        let factor = label.minimumScaleFactor > 0 ? label.minimumScaleFactor : 1 / font.pointSize
        storage.enumerateAttribute(.font, in: range) { value, run, _ in
            if let font = value as? UIFont { storage.addAttribute(.font, value: font.withSize(font.pointSize * factor), range: run) }
        }
        return !fits()
    }

    private static func isButtonTitle(_ label: UILabel) -> Bool {
        var container = label.superview
        while let view = container {
            if view is UIControl { return true }
            container = view.superview
        }
        return false
    }

    private static func sameWrappedLabelInk(_ label: UILabel, at size: CGSize, tallerHeight: CGFloat, allLines: Bool = false) -> Bool {
        let scale = max(1, label.traitCollection.displayScale)
        func makeLabel(frame: CGRect, lines: Int) -> UILabel {
            let copy = UILabel(frame: frame)
            copy.layer.contentsScale = scale
            copy.font = label.font
            copy.textColor = label.textColor
            copy.textAlignment = label.textAlignment
            copy.numberOfLines = lines
            copy.lineBreakMode = label.lineBreakMode
            copy.lineBreakStrategy = label.lineBreakStrategy
            copy.adjustsFontSizeToFitWidth = label.adjustsFontSizeToFitWidth
            copy.minimumScaleFactor = label.minimumScaleFactor
            copy.allowsDefaultTighteningForTruncation = label.allowsDefaultTighteningForTruncation
            copy.baselineAdjustment = label.baselineAdjustment
            if let styled = label.attributedText { copy.attributedText = styled }
            else { copy.text = label.text }
            return copy
        }
        var completeHeight = tallerHeight
        if allLines {
            label.traitCollection.performAsCurrent {
                let unlimited = makeLabel(frame: .zero, lines: 0)
                let natural = unlimited.sizeThatFits(CGSize(width: size.width, height: .greatestFiniteMagnitude)).height
                completeHeight = max(tallerHeight, natural) + label.font.lineHeight
            }
        }
        guard size.width * completeHeight * scale * scale <= 2_000_000 else { return false }
        // The native-scale layer draw includes the layout and pixel rounding
        // UILabel applies before painting. Drawing text into a higher-scale
        // rect can drop a line the actual label still paints at screen scale.
        func draw(height: CGFloat, lines: Int) -> InkMask? {
            let bounds = CGRect(x: 0, y: 0, width: size.width, height: height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = false
            format.preferredRange = .standard
            var mask: InkMask?
            label.traitCollection.performAsCurrent {
                let copy = makeLabel(frame: bounds, lines: lines)
                let png = UIGraphicsImageRenderer(size: bounds.size, format: format).pngData { context in
                    copy.layer.displayIfNeeded()
                    copy.layer.render(in: context.cgContext)
                }
                if let raster = try? Raster(png: png) { mask = InkMask(raster) }
            }
            return mask
        }
        guard let actual = draw(height: size.height, lines: label.numberOfLines),
              let taller = draw(height: completeHeight, lines: allLines ? 0 : label.numberOfLines) else { return false }
        return actual.matches(taller, tolerance: 1)
    }

    private static func sameLabelInk(_ label: UILabel, at size: CGSize, and larger: CGSize) -> Bool {
        let scale: CGFloat = 6
        guard larger.width * larger.height * scale * scale <= 2_000_000 else { return false }
        // Render only the label's glyphs, at higher resolution to allow for
        // a subpixel shift from left/center/right alignment in the wider rect.
        func draw(_ size: CGSize) -> InkMask? {
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = false
            format.preferredRange = .standard
            let png = UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
                label.traitCollection.performAsCurrent { label.drawText(in: CGRect(origin: .zero, size: size)) }
            }
            guard let raster = try? Raster(png: png) else { return nil }
            return InkMask(raster)
        }
        guard let actual = draw(size), let wider = draw(larger) else { return false }
        return actual.matches(wider)
    }

    private struct InkMask {
        let pixels: Set<Pixel>
        struct Pixel: Hashable { let x: Int; let y: Int }

        init?(_ raster: Raster) {
            var ink: [Pixel] = []
            var left = raster.width, top = raster.height
            let threshold = (stride(from: 3, to: raster.bytes.count, by: 4).map { raster.bytes[$0] }.max() ?? 0) / 2
            for y in 0..<raster.height {
                for x in 0..<raster.width where raster.bytes[(y * raster.width + x) * 4 + 3] > threshold {
                    ink.append(Pixel(x: x, y: y))
                    left = min(left, x)
                    top = min(top, y)
                }
            }
            guard !ink.isEmpty else { return nil }
            pixels = Set(ink.map { Pixel(x: $0.x - left, y: $0.y - top) })
        }

        func matches(_ other: Self, tolerance: Int = 2) -> Bool {
            // Check in both directions so a missing glyph can't be hidden
            // by text farther to its left or above it.
            func covered(_ a: Set<Pixel>, by b: Set<Pixel>) -> Bool {
                a.allSatisfy { pixel in
                    if b.contains(pixel) { return true }
                    for dx in -tolerance...tolerance {
                        for dy in -tolerance...tolerance where b.contains(Pixel(x: pixel.x + dx, y: pixel.y + dy)) { return true }
                    }
                    return false
                }
            }
            return covered(pixels, by: other.pixels) && covered(other.pixels, by: pixels)
        }
    }

    private static func accessibilityDifferences(actual: [Element], reference: [Element]) -> [String] {
        var differences: [String] = []
        if actual.count != reference.count {
            differences.append("Element count: expected \(reference.count), got \(actual.count)")
        }
        for (index, pair) in zip(actual, reference).enumerated() {
            let fields = pair.0.differences(from: pair.1)
            if !fields.isEmpty {
                differences.append("Element \(index) (\(pair.1.label ?? pair.1.accessibilityIdentifier ?? "unlabelled")): \(fields.joined(separator: ", "))")
            }
        }
        return differences
    }

    enum Failure: Error {
        case incompleteRender, invalidImage, unequalImageDimensions
    }

    static func capture(_ window: UIWindow) throws -> Capture {
        window.layoutIfNeeded()
        return try Capture(png: renderPNG(window), accessibility: accessibility(in: window))
    }

    private static func renderPNG(_ window: UIWindow) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = renderScale
        format.preferredRange = .standard
        format.opaque = true
        var drawn = false
        let png = UIGraphicsImageRenderer(bounds: window.bounds, format: format).pngData { _ in
            drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard drawn else { throw Failure.incompleteRender }
        return png
    }

    static func visibleTexts(in view: UIView) -> [String] {
        guard !view.isHidden else { return [] }
        let texts = [(view as? UILabel)?.text, (view as? UITextView)?.text, view.accessibilityLabel]
        return texts.compactMap { $0 } + view.subviews.flatMap { visibleTexts(in: $0) }
    }

    /// Waits for an approval's details and opens them where they're a closed row, as on an automation's page.
    static func waitForApprovalDetails(in window: UIWindow) async throws {
        try #require(await WatchTestSupport.eventually {
            window.layoutIfNeeded()
            return accessibility(in: window).contains { $0.label?.caseInsensitiveCompare("Details") == .orderedSame }
        })
        func row(in view: UIView) -> UIControl? {
            if let control = view as? UIControl, control.accessibilityLabel == "Details" { return control }
            return view.subviews.lazy.compactMap(row).first
        }
        row(in: window)?.sendActions(for: .touchUpInside)
        window.layoutIfNeeded()
    }

    static func accessibility(in window: UIWindow) -> [Element] {
        WindowAccessibilityTree.elements(in: window).enumerated().map { order, object in
            let frame = window.screen.coordinateSpace.convert(object.accessibilityFrame, to: window)
            let validFrame = [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite)
            let actions = (object.accessibilityCustomActions ?? []).map(\.name)
            return Element(label: object.accessibilityLabel, value: object.accessibilityValue,
                           traits: object.accessibilityTraits.intersection(publicTraits).rawValue,
                           customActions: actions,
                           accessibilityIdentifier: identifier(of: object),
                           frame: validFrame ? frame : nil, readingOrder: order)
        }
    }

    private static func identifier(of object: NSObject) -> String? {
        // UIKit adds the identifier to UIView in an Objective-C category;
        // not all views report the category's protocol conformance at runtime.
        if let view = object as? UIView { return view.accessibilityIdentifier }
        if let element = object as? UIAccessibilityElement { return element.accessibilityIdentifier }
        return (object as? any UIAccessibilityIdentification)?.accessibilityIdentifier
    }

    private static let publicTraits: UIAccessibilityTraits = [
        .button, .link, .header, .searchField, .image, .selected, .playsSound, .keyboardKey,
        .staticText, .summaryElement, .notEnabled, .updatesFrequently, .startsMediaSession,
        .adjustable, .allowsDirectInteraction, .causesPageTurn, .tabBar, .toggleButton, .supportsZoom,
    ]

    struct PixelRegion: Codable, Equatable {
        let bounds: CGRect
        let pixelCount: Int
    }

    struct PixelDiff {
        let png: Data
        let regions: [PixelRegion]
    }

    static func pixelDiff(from reference: Data, to actual: Data, scale: CGFloat = renderScale) throws -> PixelDiff {
        let lhs = try Raster(png: reference), rhs = try Raster(png: actual)
        guard lhs.width == rhs.width, lhs.height == rhs.height else { throw Failure.unequalImageDimensions }
        let width = lhs.width, height = lhs.height
        let tolerance = 4
        var changed = [Bool](repeating: false, count: width * height)
        var overlay = [UInt8](repeating: 0, count: lhs.bytes.count)
        for pixel in changed.indices {
            let i = 4 * pixel
            let a = lhs.bytes[i + 3], b = rhs.bytes[i + 3]
            if abs(Int(a) - Int(b)) > tolerance || (0..<3).contains(where: { channel in
                abs(straight(lhs.bytes[i + channel], alpha: a) - straight(rhs.bytes[i + channel], alpha: b)) > tolerance
            }) {
                changed[pixel] = true
                overlay[i] = 255
                overlay[i + 2] = 255
                overlay[i + 3] = 255
            }
        }

        var regions: [PixelRegion] = []
        var queue: [Int] = []
        for seed in changed.indices where changed[seed] {
            queue.removeAll(keepingCapacity: true)
            queue.append(seed)
            changed[seed] = false
            var next = 0
            var left = seed % width, right = left, top = seed / width, bottom = top
            while next < queue.count {
                let i = queue[next], x = i % width, y = i / width
                next += 1
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = max(bottom, y)
                for row in max(0, y - 1)...min(height - 1, y + 1) {
                    for column in max(0, x - 1)...min(width - 1, x + 1) {
                        let neighbor = row * width + column
                        if changed[neighbor] {
                            changed[neighbor] = false
                            queue.append(neighbor)
                        }
                    }
                }
            }
            let bounds = CGRect(x: CGFloat(left) / scale, y: CGFloat(top) / scale,
                                width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale)
            if bounds.width > 4 || bounds.height > 4 { regions.append(PixelRegion(bounds: bounds, pixelCount: next)) }
        }
        return PixelDiff(png: try Raster.png(width: width, height: height, bytes: &overlay), regions: regions)
    }

    private static func straight(_ value: UInt8, alpha: UInt8) -> Int {
        guard alpha != 0 else { return 0 }
        return (Int(value) * 255 + Int(alpha) / 2) / Int(alpha)
    }

    private struct Raster {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(png: Data) throws {
            guard let image = UIImage(data: png)?.cgImage else { throw Failure.invalidImage }
            width = image.width
            height = image.height
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            try Self.withContext(width: width, height: height, bytes: &rgba) { context in
                context.setBlendMode(.copy)
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            bytes = rgba
        }

        static func png(width: Int, height: Int, bytes: inout [UInt8]) throws -> Data {
            try withContext(width: width, height: height, bytes: &bytes) { context in
                guard let image = context.makeImage(), let png = UIImage(cgImage: image).pngData() else {
                    throw Failure.invalidImage
                }
                return png
            }
        }

        private static func withContext<T>(
            width: Int, height: Int, bytes: inout [UInt8], use: (CGContext) throws -> T
        ) throws -> T {
            try bytes.withUnsafeMutableBytes { buffer in
                guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width * 4, space: sRGB,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                CGBitmapInfo.byteOrder32Big.rawValue) else { throw Failure.invalidImage }
                return try use(context)
            }
        }
    }
}
