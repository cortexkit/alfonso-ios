import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

@MainActor @Suite(.serialized)
struct UIKitComparisonTests {
    @Test func dumpsExplicitReadingOrderAndPublicTraits() throws {
        let window = try Self.window()
        let view = try #require(window.rootViewController?.view)
        let first = UILabel(frame: CGRect(x: 0, y: 0, width: 50, height: 25))
        first.isAccessibilityElement = true
        first.accessibilityLabel = "First"
        first.accessibilityIdentifier = "first-row"
        first.accessibilityValue = "The value"
        first.accessibilityTraits = [.button, UIAccessibilityTraits(rawValue: 1 << 63)]
        first.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Open") { _ in true }]
        view.addSubview(first)
        let second = UIAccessibilityElement(accessibilityContainer: view)
        second.accessibilityLabel = "Second"
        second.accessibilityIdentifier = "virtual-row"
        second.accessibilityFrameInContainerSpace = CGRect(x: 0, y: 25, width: 50, height: 25)
        view.accessibilityElements = [second, first]

        let capture = try UIKitComparison.capture(window)
        #expect(capture.png.starts(with: [137, 80, 78, 71]))
        #expect(capture.accessibility.map(\.label) == ["Second", "First"])
        #expect(capture.accessibility.map(\.readingOrder) == [0, 1])
        #expect(capture.accessibility.first?.accessibilityIdentifier == "virtual-row")
        let element = try #require(capture.accessibility.last)
        #expect(element.frame == first.frame)
        #expect(element.traits == UIAccessibilityTraits.button.rawValue)
        #expect(element.value == "The value")
        #expect(element.customActions == ["Open"])
        #expect(element.accessibilityIdentifier == "first-row")

        var moved = element
        moved.frame = first.frame.offsetBy(dx: 1, dy: -1)
        #expect(moved.differences(from: element).isEmpty)
        moved.frame = first.frame.offsetBy(dx: 0, dy: -1.01)
        moved.value = "Changed"
        #expect(moved.differences(from: element) == ["value", "frame"])
    }

    @Test func pixelDiffUsesStrictChannelAndPointThresholdsAndDiagonalNeighbors() throws {
        let width = 30, height = 22
        func png(paint: (CGContext) -> Void) -> Data {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            format.opaque = true
            return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).pngData { image in
                image.cgContext.setFillColor(UIColor.black.cgColor)
                image.cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
                paint(image.cgContext)
            }
        }
        let reference = png { _ in }
        let actual = png { context in
            context.setFillColor(UIColor(red: 5 / 255, green: 0, blue: 0, alpha: 1).cgColor)
            for i in 0..<9 { context.fill(CGRect(x: i + 1, y: i + 2, width: 1, height: 1)) }
            // One pixel tall still counts; 8 pixels at 2x do not.
            context.fill(CGRect(x: 16, y: 3, width: 9, height: 1))
            context.fill(CGRect(x: 16, y: 6, width: 8, height: 1))
            context.setFillColor(UIColor(red: 0, green: 0, blue: 4 / 255, alpha: 1).cgColor)
            context.fill(CGRect(x: 3, y: 16, width: 20, height: 2))
        }
        let diff = try UIKitComparison.pixelDiff(from: reference, to: actual, scale: 2)
        #expect(diff.regions == [
            .init(bounds: CGRect(x: 0.5, y: 1, width: 4.5, height: 4.5), pixelCount: 9),
            .init(bounds: CGRect(x: 8, y: 1.5, width: 4.5, height: 0.5), pixelCount: 9),
        ])
        #expect(!diff.png.isEmpty)
    }

    @Test func comparesDrawnLabelsAndButtonTitlesEvenWithMatchingAccessibility() throws {
        let window = try Self.window()
        let root = try #require(window.rootViewController?.view)
        let long = UILabel(frame: CGRect(x: 10, y: 10, width: 52, height: 30))
        long.text = "One line cannot hold this title"
        long.accessibilityLabel = long.text
        let control = UIButton(type: .system)
        control.setTitle("Long button title", for: .normal)
        control.titleLabel?.lineBreakMode = .byTruncatingTail
        control.clipsToBounds = true
        control.frame = CGRect(x: 10, y: 45, width: 44, height: 32)
        let unlimited = UILabel(frame: CGRect(x: 10, y: 82, width: 125, height: 70))
        unlimited.numberOfLines = 0
        unlimited.text = "These words wrap but all fit."
        let limited = UILabel(frame: CGRect(x: 10, y: 156, width: 110, height: 60))
        limited.numberOfLines = 2
        limited.text = "These words cannot possibly be shown in the two lines allowed."
        let hidden = UILabel(frame: CGRect(x: 64, y: 10, width: 24, height: 30))
        hidden.text = "Hidden views are not drawn"
        hidden.isHidden = true
        [long, control, unlimited, limited, hidden].forEach(root.addSubview)
        window.layoutIfNeeded()

        let expected = Set([try #require(long.text), "Long button title", try #require(limited.text)])
        #expect(Set(UIKitComparison.truncations(in: window).map(\.text)) == expected)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let capture = try UIKitComparison.capture(window)
        try capture.writeAccessibility(to: folder, named: "visible")
        let review = UIKitComparison.ReviewArtifacts(folder: folder)
        let differences = try UIKitComparison.compare(window, referenceIn: folder, named: "visible", review: review, capture: capture)
        #expect(differences.count == expected.count)
        let allowed = try UIKitComparison.compare(window, referenceIn: folder, named: "visible", review: review,
            capture: capture, allowTruncationOf: [try #require(long.text)])
        #expect(allowed.count == expected.count - 1)
        #expect(allowed.allSatisfy { !$0.contains("One line cannot hold this title") })
    }

    @Test func truncationOnlyChecksVisibleLabelsInFrontOfPresentedContent() async throws {
        let window = try Self.window()
        let host = try #require(window.rootViewController)
        func clipped(_ text: String, at y: CGFloat) -> UILabel {
            let label = UILabel(frame: CGRect(x: 25, y: y, width: 32, height: 27))
            label.text = text
            return label
        }
        host.view.addSubview(clipped("The covered label does not show", at: 150))
        let faded = clipped("The transparent label does not show", at: 180)
        faded.alpha = 0
        host.view.addSubview(faded)
        host.view.addSubview(clipped("The offscreen label does not show", at: -40))
        let modal = UIViewController()
        modal.modalPresentationStyle = .overFullScreen
        modal.view.backgroundColor = .white
        let visible = clipped("This title is drawn on the modal", at: 150)
        modal.view.addSubview(visible)
        await withCheckedContinuation { continuation in
            host.present(modal, animated: false) { continuation.resume() }
        }
        defer { modal.dismiss(animated: false) }
        window.layoutIfNeeded()
        let expected = try #require(visible.text)
        #expect(UIKitComparison.truncations(in: window).map(\.text) == [expected])
    }

    @Test(arguments: [0, 2])
    func wrappingLabelNeedsTheFullNativeHeight(_ lineLimit: Int) throws {
        let window = try Self.window()
        let root = try #require(window.rootViewController?.view)
        let label = UILabel()
        label.font = .systemFont(ofSize: 33)
        label.numberOfLines = lineLimit
        label.text = "Only invited members can join."
        let width: CGFloat = 315
        let measured = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        try #require(measured > label.font.lineHeight)
        label.frame = CGRect(x: 20, y: 100, width: width, height: measured - 1 / 3)
        root.addSubview(label)
        let text = try #require(label.text)
        #expect(UIKitComparison.truncations(in: window).map(\.text) == [text])
        label.frame.size.height = measured
        #expect(UIKitComparison.truncations(in: window).isEmpty)
    }

    @Test func versionHeadingWithAllThreeLinesDrawnIsNotTruncated() throws {
        let window = try Self.window()
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
        let root = try #require(window.rootViewController?.view)
        let title = UILabel(frame: CGRect(x: 20, y: 80, width: 219, height: 157.5234375))
        title.text = "Your notes · Oct 30 at 23:40"
        title.font = PaperSheetStyle.titleFont(.accessibilityExtraLarge)
        title.numberOfLines = 0
        root.addSubview(title)
        window.layoutIfNeeded()
        #expect(UIKitComparison.truncations(in: window).isEmpty)
    }

    @Test func threeLineLimitDoesNotHideAMissingFourthLine() throws {
        let window = try Self.window()
        let root = try #require(window.rootViewController?.view)
        let text = "First row\nSecond row\nThird row\nMissing fourth row"
        let label = UILabel(frame: CGRect(x: 20, y: 80, width: 220, height: 64))
        label.font = .systemFont(ofSize: 17)
        label.text = text
        label.numberOfLines = 3
        label.lineBreakMode = .byTruncatingTail
        root.addSubview(label)
        window.layoutIfNeeded()
        #expect(UIKitComparison.truncations(in: window).map(\.text) == [text])
    }

    @Test func aFractionallyNarrowSingleLineStillReportsTheCut() throws {
        let window = try Self.window()
        let root = try #require(window.rootViewController?.view)
        let text = "Report complete"
        let label = UILabel()
        label.font = .systemFont(ofSize: 26, weight: .semibold)
        label.text = text
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        let width = (text as NSString).size(withAttributes: [.font: label.font as UIFont]).width
        label.frame = CGRect(x: 20, y: 80, width: width - 0.35, height: 34)
        root.addSubview(label)
        window.layoutIfNeeded()
        #expect(UIKitComparison.truncations(in: window).map(\.text) == [text])
    }

    @Test(arguments: [false, true])
    func accessibilityComparisonDoesNotRequirePicturesAndWritesAvailablePixelReviews(useOverride: Bool) throws {
        let window = try Self.window()
        let view = try #require(window.rootViewController?.view)
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 50, height: 25))
        label.isAccessibilityElement = true
        label.accessibilityLabel = "Before"
        view.addSubview(label)

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let references = scratch.appendingPathComponent("references", isDirectory: true)
        let output = scratch.appendingPathComponent("review", isDirectory: true)
        let override = scratch.appendingPathComponent("override", isDirectory: true)
        let review = UIKitComparison.ReviewArtifacts(folder: output, referencePNGFolder: override)
        let name = "reference"
        let before = try UIKitComparison.capture(window)
        try before.writeAccessibility(to: references, named: name)
        label.accessibilityLabel = "After"
        view.backgroundColor = .black

        let expected = ["Element 0 (Before): label"]
        let differencesWithoutPicture = try UIKitComparison.compare(window, referenceIn: references, named: name, review: review)
        #expect(differencesWithoutPicture == expected)
        #expect(!FileManager.default.fileExists(atPath: output.path))

        let source = useOverride ? UIKitComparison.ReviewArtifacts(folder: override) : review
        try source.writeReferencePNG(before.png, named: name)
        let differencesWithPicture = try UIKitComparison.compare(window, referenceIn: references, named: name, review: review)
        #expect(differencesWithPicture == expected)
        let diffPNG = try Data(contentsOf: output.appendingPathComponent("\(name).diff.png"))
        let regionData = try Data(contentsOf: output.appendingPathComponent("\(name).diff.json"))
        let regions = try JSONDecoder().decode([UIKitComparison.PixelRegion].self, from: regionData)
        #expect(diffPNG.starts(with: [137, 80, 78, 71]))
        #expect(regions.contains { $0.bounds.width > 4 && $0.bounds.height > 4 })
    }

    @Test func speedProbeFindsContentInstalledByChildLayout() async throws {
        let window = try Self.window()
        let root = try #require(window.rootViewController?.view)
        let child = DelayedContent(frame: CGRect(x: 10, y: 10, width: 180, height: 32))
        root.addSubview(child)
        #expect(WindowAccessibilityTree.contains(label: "Loading", in: window))
        var continuedAfterContent = false
        let measurement = try await ScreenOpenProbe.measure(in: window, contentLabel: "First fixture row") {
            Task { @MainActor in
                try await Task.sleep(for: .milliseconds(80))
                child.ready = true
                child.setNeedsLayout()
                try await Task.sleep(for: .milliseconds(200))
                continuedAfterContent = true
            }
        }
        #expect(child.didLayoutContent)
        #expect(continuedAfterContent)
        #expect(measurement.iterationDurations.count > 1)
        #expect(measurement.contentShows > 0)
    }

    @Test func speedProbeDoesNotCountLoadingOrEmpty() async throws {
        let window = try Self.window()
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 100, height: 25))
        label.text = "Loading"
        label.isAccessibilityElement = true
        label.accessibilityLabel = "Loading"
        window.rootViewController?.view.addSubview(label)
        await #expect(throws: ScreenOpenProbe.Failure.self) {
            try await ScreenOpenProbe.measure(in: window, contentLabel: "First fixture row", timeout: .milliseconds(100)) {
                label.text = "No rows"
                label.accessibilityLabel = "No rows"
            }
        }
    }

    @Test func presentedContentWinsOverItsEmptyModalDimmerAndBackground() throws {
        let window = try Self.window()
        let root = try #require(window.rootViewController?.view)
        let background = UILabel(frame: root.bounds)
        background.text = "Behind the sheet"
        background.isAccessibilityElement = true
        background.accessibilityLabel = "Behind the sheet"
        root.addSubview(background)
        let presentation = UIView(frame: root.bounds)
        presentation.accessibilityViewIsModal = true
        root.addSubview(presentation)
        let title = UILabel(frame: CGRect(x: 0, y: 0, width: 80, height: 25))
        title.text = "Sheet content"
        title.isAccessibilityElement = true
        title.accessibilityLabel = "Sheet content"
        presentation.addSubview(title)
        let dimmer = UIView(frame: presentation.bounds)
        dimmer.accessibilityViewIsModal = true
        presentation.addSubview(dimmer)
        #expect(WindowAccessibilityTree.contains(label: "Sheet content", in: window))
        #expect(!WindowAccessibilityTree.contains(label: "Behind the sheet", in: window))
    }

    private static func window() throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view.backgroundColor = .white
        window.rootViewController = controller
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private final class DelayedContent: UIView {
        var ready = false
        private(set) var didLayoutContent = false
        private let label = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            label.text = "Loading"
            label.isAccessibilityElement = true
            label.accessibilityLabel = "Loading"
            addSubview(label)
        }

        required init?(coder: NSCoder) { fatalError("Use init(frame:).") }

        override func layoutSubviews() {
            super.layoutSubviews()
            label.frame = bounds
            if ready {
                label.text = "First fixture row"
                label.accessibilityLabel = "First fixture row"
                didLayoutContent = true
            }
        }
    }
}
