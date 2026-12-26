import Foundation
import Testing
import UIKit
@testable import Alfonso

/// Renders views under a chosen appearance and compares images against
/// committed PNGs, pixel by pixel, without any snapshot library.
///
/// A reference is recorded when it is missing, or for every image when the
/// test runner's environment sets `RICH_UI_RECORD_SNAPSHOTS` (pass
/// `TEST_RUNNER_RICH_UI_RECORD_SNAPSHOTS=1` to `xcodebuild`). Outside
/// recording, a missing reference is written and still fails the test, so
/// an ordinary run can't pass by writing its own expectations; while
/// recording, references are written without failing.
@MainActor
enum ComponentSnapshots {
    static let referenceFolder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .appendingPathComponent("Snapshots", isDirectory: true)
    static let reviewFolder = URL(fileURLWithPath: "/private/tmp/rich-ui-renders", isDirectory: true)

    /// Channel values may differ by this much (of 255) and still match, which
    /// absorbs antialiasing noise without hiding a moved edge or a changed
    /// colour.
    nonisolated static let channelTolerance = 8
    /// The share of pixels allowed past the channel tolerance.
    nonisolated static let pixelTolerance = 0.001

    static var recording: Bool {
        ProcessInfo.processInfo.environment["RICH_UI_RECORD_SNAPSHOTS"] != nil
    }

    private static var window: UIWindow?

    private static func hostWindow() -> UIWindow {
        if let window { return window }
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            fatalError("no window scene to draw in")
        }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1200, height: 1600)
        window.rootViewController = UIViewController()
        window.isHidden = false
        Self.window = window
        return window
    }

    /// Draws `view` on the chat's paper with `margin` around it, under the
    /// given appearance, the way a transcript row would realise it.
    static func render(_ view: UIView, style: UIUserInterfaceStyle, margin: CGFloat, scale: CGFloat) -> UIImage {
        let window = hostWindow()
        window.overrideUserInterfaceStyle = style
        let size = view.bounds.size
        let canvas = UIView(frame: CGRect(x: 0, y: 0, width: size.width + 2 * margin, height: size.height + 2 * margin))
        canvas.backgroundColor = AgentPagePalette.UIColors.paper
        view.frame.origin = CGPoint(x: margin, y: margin)
        canvas.addSubview(view)
        window.rootViewController?.view.addSubview(canvas)
        canvas.layoutIfNeeded()
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: canvas.bounds, format: format).image { _ in
            canvas.drawHierarchy(in: canvas.bounds, afterScreenUpdates: true)
        }
        canvas.removeFromSuperview()
        view.removeFromSuperview()
        return image
    }

    /// Stacks images in a grid: one row per entry, its images left to right.
    static func grid(_ rows: [[UIImage]], scale: CGFloat, gap: CGFloat = 0) -> UIImage {
        let columns = rows.map(\.count).max() ?? 0
        let columnWidths = (0..<columns).map { column in rows.compactMap { $0.indices.contains(column) ? $0[column].size.width : nil }.max() ?? 0 }
        let rowHeights = rows.map { $0.map(\.size.height).max() ?? 0 }
        let size = CGSize(width: columnWidths.reduce(0, +) + gap * CGFloat(max(columns - 1, 0)),
                          height: rowHeights.reduce(0, +) + gap * CGFloat(max(rows.count - 1, 0)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            var y: CGFloat = 0
            for (rowIndex, row) in rows.enumerated() {
                var x: CGFloat = 0
                for (column, image) in row.enumerated() {
                    image.draw(at: CGPoint(x: x, y: y))
                    x += columnWidths[column] + gap
                }
                y += rowHeights[rowIndex] + gap
            }
        }
    }

    /// The image's pixels as RGBA bytes at its own pixel size.
    static func pixels(_ image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    struct Difference: Equatable {
        var sizeMatches: Bool
        var mismatchedPixels: Int
        var totalPixels: Int

        var matches: Bool {
            sizeMatches && Double(mismatchedPixels) <= Double(totalPixels) * ComponentSnapshots.pixelTolerance
        }
    }

    static func compare(_ actual: CGImage, _ reference: CGImage) -> Difference {
        guard actual.width == reference.width, actual.height == reference.height else {
            return Difference(sizeMatches: false, mismatchedPixels: 0, totalPixels: 0)
        }
        let a = pixels(actual), b = pixels(reference)
        var mismatched = 0
        for pixel in stride(from: 0, to: a.count, by: 4) {
            for channel in 0..<4 where abs(Int(a[pixel + channel]) - Int(b[pixel + channel])) > channelTolerance {
                mismatched += 1
                break
            }
        }
        return Difference(sizeMatches: true, mismatchedPixels: mismatched, totalPixels: a.count / 4)
    }

    /// Compares `image` with the committed reference `name`.png, recording
    /// an issue for a mismatch or a missing reference. A mismatch also
    /// writes what was drawn beside the review renders, for a person to look at.
    static func assertMatches(_ image: UIImage, named name: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let url = referenceFolder.appendingPathComponent("\(name).png")
        let data = try #require(image.pngData())
        let exists = FileManager.default.fileExists(atPath: url.path)
        if recording || !exists {
            try FileManager.default.createDirectory(at: referenceFolder, withIntermediateDirectories: true)
            try data.write(to: url)
            if !exists && !recording {
                Issue.record("recorded a missing reference \(name).png; run again to compare", sourceLocation: sourceLocation)
            }
            return
        }
        let reference = try #require(UIImage(contentsOfFile: url.path)?.cgImage, "unreadable reference \(name).png")
        let actual = try #require(UIImage(data: data)?.cgImage)
        let difference = compare(actual, reference)
        if !difference.matches {
            let failures = try TestRenders.folder("snapshot-mismatches")
                ?? reviewFolder.appendingPathComponent("failures", isDirectory: true)
            try? FileManager.default.createDirectory(at: failures, withIntermediateDirectories: true)
            try? data.write(to: failures.appendingPathComponent("\(name).png"))
            Issue.record(
                "\(name).png differs: size matches \(difference.sizeMatches), \(difference.mismatchedPixels) of \(difference.totalPixels) pixels",
                sourceLocation: sourceLocation
            )
        }
    }

    static func writeReview(_ image: UIImage, named name: String) throws {
        let reviewFolder = try TestRenders.folder("rich-components") ?? Self.reviewFolder
        try FileManager.default.createDirectory(at: reviewFolder, withIntermediateDirectories: true)
        let data = try #require(image.pngData())
        try data.write(to: reviewFolder.appendingPathComponent("\(name).png"))
    }
}
