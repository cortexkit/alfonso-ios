import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The Rooms list cards with their unread and mention pills, exported as
/// PNGs so the drawing can be looked at, with a pixel probe that the pills
/// draw in the colours they claim.
///
/// Each card is realised in a window the way the list draws it, snapshotted
/// in the light appearance and again in dark, and written to
/// `/private/tmp/room-counts-renders` (and the test sandbox). The probe then
/// checks the image itself: the mention pill draws in amber, a card with only
/// unread posts draws no amber (its pill is a quiet grey), no pill draws in
/// brick, and a card with no counts draws no pill.
@MainActor
struct RoomCountsRenderTests {
    /// Keeps the realised hierarchy alive while it is snapshotted.
    private static var window: UIWindow?

    private static func card(unread: Int?, mention: Int?, title: String = "Release planning") -> RoomCardView {
        RoomCardView(row: RoomsListRow(
            room: RoomInfo(roomId: "rm_counts_render", title: title, state: "active", mode: "channel"),
            headSeq: 8, unreadCount: unread, mentionCount: mention))
    }

    private func realise(_ view: RoomCardView, style: UIUserInterfaceStyle, width: CGFloat = 390) -> UIView {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            fatalError("no window scene: a realised hierarchy cannot be inspected without one")
        }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        let controller = UIViewController()
        controller.view.backgroundColor = AgentPagePalette.UIColors.paper
        view.frame = CGRect(x: 0, y: 67, width: width, height: 66)
        controller.view.addSubview(view)
        window.rootViewController = controller
        window.isHidden = false
        Self.window = window
        controller.view.layoutIfNeeded()
        return controller.view
    }

    private func snapshot(_ view: UIView) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // Standard range, so the snapshot's bytes are 8-bit sRGB the probe
        // below reads directly: the default automatic range keeps the
        // display's wider gamut in 16-bit floats, whose bytes match no
        // 8-bit colour the palette names.
        format.preferredRange = .standard
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        return renderer.image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
    }

    private func export(_ image: UIImage, name: String) {
        guard let data = image.pngData() else { return }
        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("room-counts-renders", isDirectory: true)
        try? FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        try? data.write(to: sandbox.appendingPathComponent("\(name).png"))
        print("room counts render: \(sandbox.appendingPathComponent("\(name).png").path)")
        let shared = URL(fileURLWithPath: "/private/tmp/room-counts-renders", isDirectory: true)
        if (try? FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)) != nil {
            try? data.write(to: shared.appendingPathComponent("\(name).png"))
            print("room counts render: \(shared.appendingPathComponent("\(name).png").path)")
        }
    }

    /// Whether the image holds a pixel close to the colour in either channel
    /// order, which says the pill that draws in it is on screen. Both orders
    /// are tried because the snapshot's byte order is not part of any
    /// contract this test can name. Only the card's trailing end is read,
    /// where the pills stand: the badge's own tint at the leading end must
    /// not stand in for them. The tolerance covers the snapshot's wider
    /// gamut, which moves each channel a little from the values named
    /// in the palette.
    private func holds(
        _ image: UIImage, colour: (CGFloat, CGFloat, CGFloat), in region: CGRect? = nil
    ) -> Bool {
        guard let cgImage = image.cgImage,
              let cfData = cgImage.dataProvider?.data
        else { return false }
        let data = cfData as Data
        let bytesPerPixel = cgImage.bitsPerPixel / 8
        guard bytesPerPixel >= 3 else { return false }
        let bytesPerRow = cgImage.bytesPerRow
        let bounds = region ?? CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let minX = max(0, Int(bounds.minX)), maxX = min(cgImage.width, Int(bounds.maxX))
        let minY = max(0, Int(bounds.minY)), maxY = min(cgImage.height, Int(bounds.maxY))
        func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.09 }
        for y in stride(from: minY, to: maxY, by: 2) {
            for x in stride(from: minX, to: maxX, by: 2) {
                let offset = y * bytesPerRow + x * bytesPerPixel
                guard offset + 2 < data.count else { continue }
                let first = CGFloat(data[offset]) / 255
                let second = CGFloat(data[offset + 1]) / 255
                let third = CGFloat(data[offset + 2]) / 255
                if close(first, colour.0), close(second, colour.1), close(third, colour.2) { return true }
                if close(first, colour.2), close(second, colour.1), close(third, colour.0) { return true }
            }
        }
        return false
    }

    /// Where the pills stand: the card's trailing end, clear of the badge.
    private static let pillRegion = CGRect(x: 270, y: 100, width: 120, height: 60)

    /// Amber by day: the mention pill's colour, reserved for what waits on the
    /// reader. Brick marks overdue work, so no room pill may use it.
    private static let amber: (CGFloat, CGFloat, CGFloat) = (0.84, 0.50, 0.15)
    private static let brick: (CGFloat, CGFloat, CGFloat) = (0.76, 0.27, 0.22)

    @Test func exportsRoomCardsWithUnreadAndMentionCounts() throws {
        let cases: [(String, RoomCardView)] = [
            ("unread-and-mentions", Self.card(unread: 3, mention: 1)),
            ("mentions-only", Self.card(unread: 0, mention: 2)),
            ("unread-only", Self.card(unread: 5, mention: 0)),
            ("quiet", Self.card(unread: 0, mention: 0)),
            ("many", Self.card(unread: 120, mention: 150)),
        ]
        // Each card is snapshotted once: the same image is exported for
        // looking and probed below, so the probe can never disagree with
        // the picture for want of a second snapshot.
        var shots: [String: UIImage] = [:]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let appearance = style == .light ? "light" : "dark"
            for (name, card) in cases {
                let view = realise(card, style: style)
                let image = snapshot(view)
                #expect(image.size.width > 0 && image.size.height > 0, "\(name) rendered nothing")
                export(image, name: "\(name)-\(appearance)")
                shots["\(name)-\(appearance)"] = image
            }
        }

        let both = try #require(shots["unread-and-mentions-light"])
        #expect(holds(both, colour: Self.amber, in: Self.pillRegion), "the mention pill didn't draw in amber")
        #expect(!holds(both, colour: Self.brick, in: Self.pillRegion), "a room pill drew in brick, the overdue colour")
        let unreadOnly = try #require(shots["unread-only-light"])
        #expect(!holds(unreadOnly, colour: Self.amber, in: Self.pillRegion), "unread posts that don't name the reader drew in amber")
        let quiet = try #require(shots["quiet-light"])
        #expect(!holds(quiet, colour: Self.amber, in: Self.pillRegion), "a room with nothing unread drew a pill")
    }
}
